import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../models/inventory_movement.dart';
import 'db_helper.dart';

/// Konfigurasi koneksi Admin Toko (`KasirToko`) ke Server Relay Sales
/// (Cloudflare Worker + D1 atau server lokal).
class SalesRelayConfig {
  final String storeId;
  final String storeName;
  final String relayUrl;
  final String relayToken;
  final DateTime? lastSyncedAt;
  final int lastSnapshotVersion;

  const SalesRelayConfig({
    this.storeId = 'TOKO-UTAMA',
    this.storeName = 'Toko Utama',
    this.relayUrl = '',
    this.relayToken = '',
    this.lastSyncedAt,
    this.lastSnapshotVersion = 0,
  });

  bool get isConfigured =>
      storeId.trim().isNotEmpty &&
      relayUrl.trim().isNotEmpty &&
      relayToken.trim().isNotEmpty;

  SalesRelayConfig copyWith({
    String? storeId,
    String? storeName,
    String? relayUrl,
    String? relayToken,
    DateTime? lastSyncedAt,
    int? lastSnapshotVersion,
  }) {
    return SalesRelayConfig(
      storeId: storeId ?? this.storeId,
      storeName: storeName ?? this.storeName,
      relayUrl: relayUrl ?? this.relayUrl,
      relayToken: relayToken ?? this.relayToken,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastSnapshotVersion: lastSnapshotVersion ?? this.lastSnapshotVersion,
    );
  }
}

/// Alokasi stok yang sedang dibawa di kendaraan/tas tim Sales Lapangan.
class SalesVanLoadRow {
  final int productId;
  final String productCode;
  final String productName;
  final String unit;
  final double price;
  final int loadedQty;
  final int remainingQty;
  final DateTime updatedAt;

  const SalesVanLoadRow({
    required this.productId,
    required this.productCode,
    required this.productName,
    required this.unit,
    required this.price,
    required this.loadedQty,
    required this.remainingQty,
    required this.updatedAt,
  });

  int get soldQty => loadedQty - remainingQty;

  factory SalesVanLoadRow.fromMap(Map<String, dynamic> map) {
    return SalesVanLoadRow(
      productId: (map['product_id'] as num).toInt(),
      productCode: (map['product_code'] ?? '').toString(),
      productName: (map['product_name'] ?? '').toString(),
      unit: (map['unit'] ?? 'Pcs').toString(),
      price: (map['price'] as num).toDouble(),
      loadedQty: (map['loaded_qty'] as num).toInt(),
      remainingQty: (map['remaining_qty'] as num).toInt(),
      updatedAt: DateTime.tryParse((map['updated_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toSnapshotJson() {
    return {
      'productId': productId.toString(),
      'sku': productCode,
      'productName': productName,
      'unit': unit,
      'price': price,
      'loadedQty': loadedQty,
      'remainingQty': remainingQty,
    };
  }
}

/// Riwayat event outbox lapangan yang sudah diterapkan secara idempoten ke DB
/// Admin toko.
class SalesRelayAppliedEvent {
  final String eventId;
  final String eventType;
  final String salespersonName;
  final String summary;
  final DateTime appliedAt;

  const SalesRelayAppliedEvent({
    required this.eventId,
    required this.eventType,
    required this.salespersonName,
    required this.summary,
    required this.appliedAt,
  });

  factory SalesRelayAppliedEvent.fromMap(Map<String, dynamic> map) {
    return SalesRelayAppliedEvent(
      eventId: (map['event_id'] ?? '').toString(),
      eventType: (map['event_type'] ?? '').toString(),
      salespersonName: (map['salesperson_name'] ?? '').toString(),
      summary: (map['summary'] ?? '').toString(),
      appliedAt: DateTime.tryParse((map['applied_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Hasil penerapan batch event outbox Sales ke database Admin `KasirToko`.
class SalesRelayApplyResult {
  final int appliedCount;
  final int skippedDuplicateCount;
  final List<String> ackableEventIds;

  const SalesRelayApplyResult({
    required this.appliedCount,
    required this.skippedDuplicateCount,
    required this.ackableEventIds,
  });
}

/// DAO jembatan sinkronisasi antara database `KasirToko` (Admin) dengan
/// aplikasi `KasirToko Sales` melalui Relay Worker.
class SalesRelayDao {
  final DatabaseHelper _dbHelper;

  SalesRelayDao({DatabaseHelper? dbHelper})
    : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  static String _normalizePhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return '';
    if (digits.startsWith('0')) return '62${digits.substring(1)}';
    return digits;
  }

  static double _roundRupiah(double value) => value.roundToDouble();

  /// Membuat tabel bantu Relay Sales secara idempoten tanpa mengganggu versi
  /// migrasi skema inti `DatabaseHelper`.
  Future<void> ensureTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_van_loads (
        product_id INTEGER PRIMARY KEY,
        product_code TEXT NOT NULL,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL,
        price REAL NOT NULL DEFAULT 0.0,
        loaded_qty INTEGER NOT NULL DEFAULT 0 CHECK(loaded_qty >= 0),
        remaining_qty INTEGER NOT NULL DEFAULT 0 CHECK(remaining_qty >= 0),
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_relay_applied_events (
        event_id TEXT PRIMARY KEY,
        event_type TEXT NOT NULL,
        salesperson_name TEXT NOT NULL,
        summary TEXT NOT NULL DEFAULT '',
        applied_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_customer_map (
        sales_customer_uuid TEXT PRIMARY KEY,
        kasirtoko_customer_id INTEGER NOT NULL,
        latitude REAL,
        longitude REAL,
        location_notes TEXT NOT NULL DEFAULT '',
        updated_at TEXT NOT NULL
      )
    ''');
  }

  Future<SalesRelayConfig> getConfig() async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query('store_settings');
    final map = <String, String>{
      for (final row in rows)
        (row['key'] ?? '').toString(): (row['value'] ?? '').toString(),
    };
    return SalesRelayConfig(
      storeId: (map['sales_relay_store_id'] ?? '').isNotEmpty
          ? map['sales_relay_store_id']!
          : 'TOKO-UTAMA',
      storeName: (map['store_name'] ?? '').isNotEmpty
          ? map['store_name']!
          : 'Toko Utama',
      relayUrl: map['sales_relay_url'] ?? '',
      relayToken: map['sales_relay_token'] ?? '',
      lastSyncedAt: map['sales_relay_last_sync_at'] != null
          ? DateTime.tryParse(map['sales_relay_last_sync_at']!)
          : null,
      lastSnapshotVersion:
          int.tryParse(map['sales_relay_snapshot_version'] ?? '') ?? 0,
    );
  }

  Future<void> saveConfig(SalesRelayConfig config) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final entries = <String, String>{
      'sales_relay_store_id': config.storeId.trim().isEmpty
          ? 'TOKO-UTAMA'
          : config.storeId.trim(),
      'sales_relay_url': config.relayUrl.trim(),
      'sales_relay_token': config.relayToken.trim(),
      'sales_relay_snapshot_version': config.lastSnapshotVersion.toString(),
      if (config.lastSyncedAt != null)
        'sales_relay_last_sync_at': config.lastSyncedAt!.toIso8601String(),
    };

    await db.transaction((txn) async {
      for (final entry in entries.entries) {
        await txn.insert(
          'store_settings',
          {'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<List<SalesVanLoadRow>> getVanLoads() async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'sales_van_loads',
      where: 'loaded_qty > 0 OR remaining_qty > 0',
      orderBy: 'product_name ASC',
    );
    return rows.map(SalesVanLoadRow.fromMap).toList();
  }

  Future<List<SalesRelayAppliedEvent>> getAppliedEvents({int limit = 50}) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'sales_relay_applied_events',
      orderBy: 'applied_at DESC',
      limit: limit,
    );
    return rows.map(SalesRelayAppliedEvent.fromMap).toList();
  }

  /// Memindahkan stok dari rak toko ke muatan mobil/tas Sales (`sales_van_loads`)
  /// agar stok toko dan stok kanvas tidak saling bertabrakan atau terpotong dua kali.
  Future<void> dispatchLoadToSalesVan(
    List<({int productId, int qty})> items, {
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final validItems = items.where((e) => e.qty > 0).toList();
    if (validItems.isEmpty) {
      throw ArgumentError('Pilih minimal 1 barang dengan jumlah > 0.');
    }

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final refNo = 'VAN-${now.millisecondsSinceEpoch % 1000000}';

    await db.transaction((txn) async {
      await ensureTables(txn);
      for (final entry in validItems) {
        final prodRows = await txn.query(
          'products',
          where: 'id = ?',
          whereArgs: [entry.productId],
          limit: 1,
        );
        if (prodRows.isEmpty) {
          throw StateError('Produk ID ${entry.productId} tidak ditemukan.');
        }
        final p = prodRows.first;
        final code = (p['code'] ?? '').toString();
        final name = (p['name'] ?? '').toString();
        final unit = (p['base_unit'] ?? 'Pcs').toString();
        final price = (p['selling_price'] as num?)?.toDouble() ?? 0.0;

        await _dbHelper.recordExternalStockMovementTxn(
          txn,
          productId: entry.productId,
          movementType: MovementTypes.transferOut,
          bucket: 'sellable',
          qtyDelta: -entry.qty.toDouble(),
          referenceType: 'sales_van_load',
          referenceNumber: refNo,
          userId: userId,
          userName: userName,
          note: 'Muat barang ke tim Sales Lapangan [$refNo]',
          enforceNonNegative: true,
        );

        final existingLoad = await txn.query(
          'sales_van_loads',
          where: 'product_id = ?',
          whereArgs: [entry.productId],
          limit: 1,
        );
        final prevLoaded = existingLoad.isNotEmpty
            ? (existingLoad.first['loaded_qty'] as num).toInt()
            : 0;
        final prevRemaining = existingLoad.isNotEmpty
            ? (existingLoad.first['remaining_qty'] as num).toInt()
            : 0;

        await txn.insert(
          'sales_van_loads',
          {
            'product_id': entry.productId,
            'product_code': code,
            'product_name': name,
            'unit': unit,
            'price': price,
            'loaded_qty': prevLoaded + entry.qty,
            'remaining_qty': prevRemaining + entry.qty,
            'updated_at': now.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      await txn.insert('audit_logs', {
        'timestamp': now.toIso8601String(),
        'user_id': userId,
        'user_name': userName,
        'user_role': 'Admin',
        'action_type': 'muat_barang_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value': '',
        'after_value': '${validItems.length} item dimuat',
        'details': 'Muat ${validItems.length} SKU ke kendaraan Sales ($refNo)',
      });
    });
  }

  /// Mengembalikan seluruh sisa muatan kanvas yang belum terjual kembali ke
  /// stok rak toko pada akhir rute / tutup hari.
  Future<int> settleUnsoldVanLoadToShelf({
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final refNo = 'VST-${now.millisecondsSinceEpoch % 1000000}';
    var totalRestoredUnits = 0;

    await db.transaction((txn) async {
      await ensureTables(txn);
      final loads = await txn.query('sales_van_loads');
      for (final row in loads) {
        final load = SalesVanLoadRow.fromMap(row);
        if (load.remainingQty > 0) {
          totalRestoredUnits += load.remainingQty;
          await _dbHelper.recordExternalStockMovementTxn(
            txn,
            productId: load.productId,
            movementType: MovementTypes.transferIn,
            bucket: 'sellable',
            qtyDelta: load.remainingQty.toDouble(),
            referenceType: 'sales_van_settle',
            referenceNumber: refNo,
            userId: userId,
            userName: userName,
            note: 'Sisa muatan Sales kembali ke rak [$refNo]',
            enforceNonNegative: false,
          );
        }
      }

      await txn.update('sales_van_loads', {
        'loaded_qty': 0,
        'remaining_qty': 0,
        'updated_at': now.toIso8601String(),
      });

      if (totalRestoredUnits > 0) {
        await txn.insert('audit_logs', {
          'timestamp': now.toIso8601String(),
          'user_id': userId,
          'user_name': userName,
          'user_role': 'Admin',
          'action_type': 'tutup_muatan_sales',
          'module': 'sales_relay',
          'object_id': refNo,
          'before_value': '',
          'after_value': '+$totalRestoredUnits unit kembali',
          'details':
              'Pengembalian $totalRestoredUnits unit sisa muatan Sales ke rak toko [$refNo]',
        });
      }
    });

    return totalRestoredUnits;
  }

  /// Menyusun snapshot terbaru (daftar muatan kanvas aktif + seluruh pelanggan
  /// beserta sisa piutang dan koordinat Maps) untuk dikirim ke Worker Relay.
  Future<Map<String, dynamic>> buildSnapshotPayload() async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    final vanRows = await db.query(
      'sales_van_loads',
      where: 'loaded_qty > 0 OR remaining_qty > 0',
      orderBy: 'product_name ASC',
    );
    final loadItems =
        vanRows.map(SalesVanLoadRow.fromMap).map((e) => e.toSnapshotJson()).toList();

    final customerRows = await db.query('customers', orderBy: 'name ASC');
    final mapRows = await db.query('sales_customer_map');
    final mapByKasirId = <int, Map<String, dynamic>>{
      for (final r in mapRows)
        (r['kasirtoko_customer_id'] as num).toInt(): r,
    };

    final debtRows = await db.rawQuery('''
      SELECT customer_id, LOWER(customer_name) AS lname,
             COALESCE(SUM(MAX(0, total_debt - paid_debt)), 0) AS rem
      FROM customer_debts
      GROUP BY customer_id, LOWER(customer_name)
    ''');
    final debtById = <int, double>{};
    final debtByName = <String, double>{};
    for (final dr in debtRows) {
      final rem = (dr['rem'] as num?)?.toDouble() ?? 0.0;
      final cid = (dr['customer_id'] as num?)?.toInt();
      if (cid != null) {
        debtById[cid] = (debtById[cid] ?? 0.0) + rem;
      } else {
        final lname = (dr['lname'] ?? '').toString();
        if (lname.isNotEmpty) {
          debtByName[lname] = (debtByName[lname] ?? 0.0) + rem;
        }
      }
    }

    final customersPayload = <Map<String, dynamic>>[];
    final nowIso = DateTime.now().toIso8601String();

    await db.transaction((txn) async {
      await ensureTables(txn);
      for (final c in customerRows) {
        final cid = (c['id'] as num).toInt();
        final cname = (c['name'] ?? '').toString();
        final mapping = mapByKasirId[cid];
        final salesUuid =
            (mapping?['sales_customer_uuid']?.toString().isNotEmpty ?? false)
            ? mapping!['sales_customer_uuid'].toString()
            : 'CUST-$cid';

        if (mapping == null) {
          await txn.insert(
            'sales_customer_map',
            {
              'sales_customer_uuid': salesUuid,
              'kasirtoko_customer_id': cid,
              'location_notes': (c['notes'] ?? '').toString(),
              'updated_at': nowIso,
            },
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        }

        final debt =
            (debtById[cid] ?? 0.0) + (debtByName[cname.toLowerCase()] ?? 0.0);
        customersPayload.add({
          'id': salesUuid,
          'name': cname,
          'phone': (c['phone'] ?? '').toString(),
          'address': (c['address'] ?? '').toString(),
          'latitude': (mapping?['latitude'] as num?)?.toDouble(),
          'longitude': (mapping?['longitude'] as num?)?.toDouble(),
          'locationNotes': (mapping?['location_notes'] ?? c['notes'] ?? '')
              .toString(),
          'totalDebt': _roundRupiah(debt),
        });
      }
    });

    return {
      'loadItems': loadItems,
      'customers': customersPayload,
      'generatedAt': nowIso,
    };
  }

  /// Menerapkan antrean event outbox dari aplikasi Sales secara idempoten ke
  /// tabel `transactions`, `cash_flows`, `customer_debts`, `inventory_movements`,
  /// `sales_van_loads`, `customers`, dan `audit_logs`.
  Future<SalesRelayApplyResult> applyRelayOutboxEvents(
    List<Map<String, dynamic>> events, {
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    var appliedCount = 0;
    var skippedDuplicates = 0;
    final ackIds = <String>[];

    for (final rawEvent in events) {
      final eventId = (rawEvent['eventId'] ?? '').toString().trim();
      final eventType = (rawEvent['eventType'] ?? '').toString().trim();
      final salesperson =
          (rawEvent['salespersonName'] ?? 'Sales Lapangan').toString().trim();
      final payload =
          (rawEvent['payload'] as Map<String, dynamic>?) ?? const {};
      if (eventId.isEmpty || eventType.isEmpty) continue;

      final appliedNow = await db.transaction((txn) async {
        await ensureTables(txn);
        final already = await txn.query(
          'sales_relay_applied_events',
          where: 'event_id = ?',
          whereArgs: [eventId],
          limit: 1,
        );
        if (already.isNotEmpty) {
          return false;
        }

        final summary = await _applySingleEventTxn(
          txn,
          eventId: eventId,
          eventType: eventType,
          salespersonName: salesperson,
          payload: payload,
          userId: userId,
          userName: userName,
        );

        await txn.insert('sales_relay_applied_events', {
          'event_id': eventId,
          'event_type': eventType,
          'salesperson_name': salesperson,
          'summary': summary,
          'applied_at': DateTime.now().toIso8601String(),
        });
        return true;
      });

      if (appliedNow) {
        appliedCount += 1;
      } else {
        skippedDuplicates += 1;
      }
      ackIds.add(eventId);
    }

    return SalesRelayApplyResult(
      appliedCount: appliedCount,
      skippedDuplicateCount: skippedDuplicates,
      ackableEventIds: ackIds,
    );
  }

  Future<String> _applySingleEventTxn(
    Transaction txn, {
    required String eventId,
    required String eventType,
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int userId,
    required String userName,
  }) async {
    switch (eventType) {
      case 'customer_upsert':
        final cust = await _upsertMappedCustomerTxn(txn, payload);
        return 'Pelanggan ${cust.name} diperbarui';
      case 'sale_visit':
        return _applySaleVisitTxn(
          txn,
          eventId: eventId,
          salespersonName: salespersonName,
          payload: payload,
          userId: userId,
          userName: userName,
        );
      case 'debt_collection':
        return _applyDebtCollectionTxn(
          txn,
          salespersonName: salespersonName,
          payload: payload,
          userId: userId,
          userName: userName,
        );
      case 'field_return':
        return _applyFieldReturnTxn(
          txn,
          salespersonName: salespersonName,
          payload: payload,
          userId: userId,
          userName: userName,
        );
      default:
        return 'Event tidak dikenal ($eventType) dilewati';
    }
  }

  Future<({int id, String name, String phone})> _upsertMappedCustomerTxn(
    Transaction txn,
    Map<String, dynamic> payload,
  ) async {
    final salesUuid =
        (payload['id'] ?? payload['customerId'] ?? '').toString().trim();
    final name =
        (payload['name'] ?? payload['customerName'] ?? 'Pelanggan Sales')
            .toString()
            .trim();
    final phone = (payload['phone'] ?? '').toString().trim();
    final address = (payload['address'] ?? '').toString().trim();
    final lat = (payload['latitude'] as num?)?.toDouble();
    final lng = (payload['longitude'] as num?)?.toDouble();
    final locationNotes =
        (payload['locationNotes'] ?? payload['location_notes'] ?? '').toString();
    final nowIso = DateTime.now().toIso8601String();

    if (salesUuid.isNotEmpty) {
      final mapped = await txn.query(
        'sales_customer_map',
        where: 'sales_customer_uuid = ?',
        whereArgs: [salesUuid],
        limit: 1,
      );
      if (mapped.isNotEmpty) {
        final kid = (mapped.first['kasirtoko_customer_id'] as num).toInt();
        final custRows = await txn.query(
          'customers',
          where: 'id = ?',
          whereArgs: [kid],
          limit: 1,
        );
        if (custRows.isNotEmpty) {
          if (payload.containsKey('name')) {
            await txn.update(
              'customers',
              {
                'name': name,
                'phone': phone,
                'address': address,
                'notes': locationNotes,
                'updated_at': nowIso,
              },
              where: 'id = ?',
              whereArgs: [kid],
            );
          }
          await txn.update(
            'sales_customer_map',
            {
              'latitude': ?lat,
              'longitude': ?lng,
              if (locationNotes.isNotEmpty) 'location_notes': locationNotes,
              'updated_at': nowIso,
            },
            where: 'sales_customer_uuid = ?',
            whereArgs: [salesUuid],
          );
          return (
            id: kid,
            name: (custRows.first['name'] ?? name).toString(),
            phone: (custRows.first['phone'] ?? phone).toString(),
          );
        }
      }
    }

    int? matchedId;
    final normPhone = _normalizePhone(phone);
    if (normPhone.isNotEmpty) {
      final allCustomers = await txn.query('customers');
      for (final c in allCustomers) {
        if (_normalizePhone((c['phone'] ?? '').toString()) == normPhone) {
          matchedId = (c['id'] as num).toInt();
          break;
        }
      }
    }

    final resolvedId =
        matchedId ??
        await txn.insert('customers', {
          'name': name,
          'phone': phone,
          'address': address,
          'email': '',
          'notes': locationNotes,
          'points': 0,
          'created_at': nowIso,
        });

    if (salesUuid.isNotEmpty) {
      await txn.insert(
        'sales_customer_map',
        {
          'sales_customer_uuid': salesUuid,
          'kasirtoko_customer_id': resolvedId,
          'latitude': lat,
          'longitude': lng,
          'location_notes': locationNotes,
          'updated_at': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    return (id: resolvedId, name: name, phone: phone);
  }

  Future<int?> _resolveLocalProductIdTxn(
    Transaction txn,
    String rawProductId,
    String fallbackName,
  ) async {
    final parsed = int.tryParse(rawProductId.trim());
    if (parsed != null) {
      final rows = await txn.query(
        'products',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [parsed],
        limit: 1,
      );
      if (rows.isNotEmpty) return parsed;
    }
    final byCode = await txn.query(
      'products',
      columns: ['id'],
      where: 'LOWER(code) = ? OR LOWER(name) = ?',
      whereArgs: [rawProductId.toLowerCase(), fallbackName.toLowerCase()],
      limit: 1,
    );
    if (byCode.isNotEmpty) return (byCode.first['id'] as num).toInt();
    return null;
  }

  Future<String> _applySaleVisitTxn(
    Transaction txn, {
    required String eventId,
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int userId,
    required String userName,
  }) async {
    final customer = await _upsertMappedCustomerTxn(txn, payload);
    final invoiceNumber =
        (payload['invoiceNumber'] ?? 'SLS-${eventId.substring(0, 8)}')
            .toString();
    final totalAmount = _roundRupiah(
      ((payload['totalAmount'] ?? 0) as num).toDouble(),
    );
    final paidAmount = _roundRupiah(
      ((payload['paidAmount'] ?? 0) as num).toDouble(),
    );
    final debtAdded = _roundRupiah(
      ((payload['debtAdded'] ?? 0) as num).toDouble(),
    );
    final channelRaw =
        (payload['paymentChannel'] ?? 'Tunai').toString().toLowerCase();
    final channelCode = channelRaw == 'transfer' ? 'transfer' : 'tunai';
    final paymentModeRaw = (payload['paymentMode'] ?? 'cash').toString();
    final paymentMethod = paidAmount <= 0
        ? 'kasbon'
        : (debtAdded > 0 ? 'campuran' : channelCode);
    final createdAtStr =
        (payload['createdAt'] ?? DateTime.now().toIso8601String()).toString();
    final rawItems = (payload['items'] as List?) ?? const [];

    final txId = await txn.insert('transactions', {
      'invoice_number': invoiceNumber,
      'date': createdAtStr,
      'cashier_id': userId,
      'cashier_name': salespersonName,
      'terminal_id': 'SALES',
      'cash_register_id': 1,
      'idempotency_key': 'relay:$eventId',
      'customer_id': customer.id,
      'customer_name': customer.name,
      'customer_phone': customer.phone,
      'subtotal': totalAmount,
      'discount_total': 0.0,
      'promo_free_value': 0.0,
      'tax_amount': 0.0,
      'promo_name': '',
      'promo_snapshot_json': '',
      'grand_total': totalAmount,
      'payment_method': paymentMethod,
      'credit_used': 0.0,
      'cash_amount': channelCode == 'tunai' ? paidAmount : 0.0,
      'qris_amount': 0.0,
      'transfer_amount': channelCode == 'transfer' ? paidAmount : 0.0,
      'kasbon_amount': debtAdded,
      'payment_breakdown_json': jsonEncode([
        if (paidAmount > 0) {'method': channelCode, 'amount': paidAmount},
        if (debtAdded > 0) {'method': 'kasbon', 'amount': debtAdded},
      ]),
      'amount_paid': paidAmount,
      'change_amount': 0.0,
      'status': 'completed',
      'qr_code_payload': invoiceNumber,
      'note': 'Sales Lapangan ($paymentModeRaw): ${payload['notes'] ?? ''}'.trim(),
      'printer_snapshot_json': '',
    });

    for (final rawItem in rawItems.whereType<Map>()) {
      final itemMap = Map<String, dynamic>.from(rawItem);
      final rawPid = (itemMap['productId'] ?? '').toString();
      final pName = (itemMap['productName'] ?? 'Produk Sales').toString();
      final qty = (itemMap['qty'] as num?)?.toInt() ?? 0;
      final unitPrice = (itemMap['unitPrice'] as num?)?.toDouble() ?? 0.0;
      final subtotal = _roundRupiah(
        (itemMap['subtotal'] as num?)?.toDouble() ?? (qty * unitPrice),
      );
      if (qty <= 0) continue;

      final localProductId = await _resolveLocalProductIdTxn(txn, rawPid, pName);
      if (localProductId != null) {
        final loadRows = await txn.query(
          'sales_van_loads',
          where: 'product_id = ?',
          whereArgs: [localProductId],
          limit: 1,
        );
        final vanRemaining = loadRows.isNotEmpty
            ? (loadRows.first['remaining_qty'] as num).toInt()
            : 0;
        final coveredByVan = min(qty, vanRemaining);
        final uncoveredByVan = qty - coveredByVan;

        if (coveredByVan > 0) {
          await txn.update(
            'sales_van_loads',
            {
              'remaining_qty': vanRemaining - coveredByVan,
              'updated_at': DateTime.now().toIso8601String(),
            },
            where: 'product_id = ?',
            whereArgs: [localProductId],
          );
        }
        if (uncoveredByVan > 0) {
          await _dbHelper.recordExternalStockMovementTxn(
            txn,
            productId: localProductId,
            movementType: MovementTypes.saleOut,
            bucket: 'sellable',
            qtyDelta: -uncoveredByVan.toDouble(),
            referenceType: 'sales_relay_sale',
            referenceId: txId,
            referenceNumber: invoiceNumber,
            userId: userId,
            userName: salespersonName,
            note: 'Penjualan Sales Lapangan #$invoiceNumber ($salespersonName)',
            enforceNonNegative: false,
          );
        }
      }

      await txn.insert('transaction_items', {
        'transaction_id': txId,
        'product_id': localProductId ?? 0,
        'product_code': rawPid,
        'product_name': pName,
        'unit_name': (itemMap['unit'] ?? 'Pcs').toString(),
        'conversion_factor': 1.0,
        'qty': qty.toDouble(),
        'unit_price': unitPrice,
        'discount': 0.0,
        'subtotal': subtotal,
        'cost_price': 0.0,
        'is_service': 0,
      });
    }

    if (paidAmount > 0) {
      await _dbHelper.insertExternalCashFlowTxn(
        txn,
        cashierId: userId,
        type: 'in',
        category: 'Penjualan Sales Lapangan',
        amount: paidAmount,
        paymentMethod: channelCode,
        accountName: channelCode == 'tunai' ? 'Kas Sales Lapangan' : 'Rekening Bank',
        sourceType: 'sales_relay_sale',
        sourceId: invoiceNumber,
        note: 'Setoran kiriman ${customer.name} oleh $salespersonName (#$invoiceNumber)',
        cashierName: salespersonName,
      );
    }

    if (debtAdded > 0) {
      final txDate = DateTime.tryParse(createdAtStr) ?? DateTime.now();
      await txn.insert('customer_debts', {
        'customer_id': customer.id,
        'customer_name': customer.name,
        'customer_phone': customer.phone,
        'invoice_number': invoiceNumber,
        'total_debt': debtAdded,
        'paid_debt': 0.0,
        'transaction_date': txDate.toIso8601String(),
        'due_date': txDate.add(const Duration(days: 14)).toIso8601String(),
        'note': 'Kasbon Sales Lapangan ($salespersonName)',
      });
    }

    await txn.insert('audit_logs', {
      'timestamp': DateTime.now().toIso8601String(),
      'user_id': userId,
      'user_name': userName,
      'user_role': 'Admin',
      'action_type': 'sinkron_penjualan_sales',
      'module': 'sales_relay',
      'object_id': invoiceNumber,
      'before_value': '',
      'after_value': 'Total $totalAmount, Bayar $paidAmount, Kasbon $debtAdded',
      'details': 'Penjualan Sales $invoiceNumber ke ${customer.name} ($salespersonName)',
    });

    return 'Penjualan $invoiceNumber (${customer.name})';
  }

  Future<String> _applyDebtCollectionTxn(
    Transaction txn, {
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int userId,
    required String userName,
  }) async {
    final customer = await _upsertMappedCustomerTxn(txn, payload);
    final receiptNumber =
        (payload['receiptNumber'] ?? 'TGH-SALES').toString();
    final amountPaid = _roundRupiah(
      ((payload['amountPaid'] ?? 0) as num).toDouble(),
    );
    final methodRaw =
        (payload['paymentMethod'] ?? 'Tunai').toString().toLowerCase();
    final channelCode = methodRaw == 'transfer' ? 'transfer' : 'tunai';
    final nowIso =
        (payload['collectedAt'] ?? DateTime.now().toIso8601String()).toString();

    if (amountPaid > 0) {
      await _reduceCustomerDebtFifoTxn(
        txn,
        customerId: customer.id,
        customerName: customer.name,
        amountToReduce: amountPaid,
        paymentMethod: channelCode,
        actorName: salespersonName,
        note: 'Tagihan lapangan #$receiptNumber',
        dateIso: nowIso,
      );

      await _dbHelper.insertExternalCashFlowTxn(
        txn,
        cashierId: userId,
        type: 'in',
        category: 'Tagihan Kasbon Sales',
        amount: amountPaid,
        paymentMethod: channelCode,
        accountName: channelCode == 'tunai' ? 'Kas Sales Lapangan' : 'Rekening Bank',
        sourceType: 'sales_relay_debt',
        sourceId: receiptNumber,
        note: 'Penagihan kasbon ${customer.name} oleh $salespersonName (#$receiptNumber)',
        cashierName: salespersonName,
      );
    }

    return 'Tagihan $receiptNumber (${customer.name}: $amountPaid)';
  }

  Future<String> _applyFieldReturnTxn(
    Transaction txn, {
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int userId,
    required String userName,
  }) async {
    final customer = await _upsertMappedCustomerTxn(txn, payload);
    final returnNumber = (payload['returnNumber'] ?? 'RTR-SALES').toString();
    final rawPid = (payload['productId'] ?? '').toString();
    final productName = (payload['productName'] ?? 'Produk Retur').toString();
    final qty = (payload['qty'] as num?)?.toInt() ?? 0;
    final condition = (payload['condition'] ?? 'layak_jual').toString();
    final creditAmount = _roundRupiah(
      ((payload['creditAmount'] ?? 0) as num).toDouble(),
    );
    final cashRefund = _roundRupiah(
      ((payload['cashRefundAmount'] ?? 0) as num).toDouble(),
    );
    final nowIso =
        (payload['returnedAt'] ?? DateTime.now().toIso8601String()).toString();

    final localProductId = await _resolveLocalProductIdTxn(
      txn,
      rawPid,
      productName,
    );
    if (localProductId != null && qty > 0) {
      final isGood = condition == 'layak_jual';
      await _dbHelper.recordExternalStockMovementTxn(
        txn,
        productId: localProductId,
        movementType: isGood ? MovementTypes.returnIn : MovementTypes.damagedIn,
        bucket: isGood ? 'sellable' : 'damaged',
        qtyDelta: qty.toDouble(),
        referenceType: 'sales_field_return',
        referenceNumber: returnNumber,
        userId: userId,
        userName: salespersonName,
        note:
            'Retur lapangan ($condition) dari ${customer.name} #$returnNumber',
        enforceNonNegative: false,
      );
    }

    if (creditAmount > 0) {
      await _reduceCustomerDebtFifoTxn(
        txn,
        customerId: customer.id,
        customerName: customer.name,
        amountToReduce: creditAmount,
        paymentMethod: 'potong_retur',
        actorName: salespersonName,
        note: 'Potong kasbon dari retur #$returnNumber ($productName x$qty)',
        dateIso: nowIso,
      );
    }

    if (cashRefund > 0) {
      await _dbHelper.insertExternalCashFlowTxn(
        txn,
        cashierId: userId,
        type: 'out',
        category: 'Refund Retur Sales Lapangan',
        amount: cashRefund,
        paymentMethod: 'tunai',
        accountName: 'Kas Sales Lapangan',
        sourceType: 'sales_field_return',
        sourceId: returnNumber,
        note:
            'Refund tunai retur ${customer.name} oleh $salespersonName (#$returnNumber)',
        cashierName: salespersonName,
      );
    }

    return 'Retur $returnNumber ($productName x$qty, $condition)';
  }

  Future<void> _reduceCustomerDebtFifoTxn(
    Transaction txn, {
    required int customerId,
    required String customerName,
    required double amountToReduce,
    required String paymentMethod,
    required String actorName,
    required String note,
    required String dateIso,
  }) async {
    var remaining = _roundRupiah(amountToReduce);
    if (remaining <= 0) return;

    final debts = await txn.query(
      'customer_debts',
      where:
          '(customer_id = ? OR (customer_id IS NULL AND LOWER(customer_name) = LOWER(?))) AND (total_debt - paid_debt) > 0',
      whereArgs: [customerId, customerName],
      orderBy: 'transaction_date ASC, id ASC',
    );

    for (final d in debts) {
      if (remaining <= 0) break;
      final debtId = (d['id'] as num).toInt();
      final total = (d['total_debt'] as num).toDouble();
      final paid = (d['paid_debt'] as num).toDouble();
      final open = max(0.0, total - paid);
      if (open <= 0) continue;

      final applyAmt = _roundRupiah(min(remaining, open));
      remaining = _roundRupiah(remaining - applyAmt);

      await txn.update(
        'customer_debts',
        {
          'paid_debt': paid + applyAmt,
          'last_payment_date': dateIso,
        },
        where: 'id = ?',
        whereArgs: [debtId],
      );

      await txn.insert('customer_debt_payments', {
        'debt_id': debtId,
        'customer_id': customerId,
        'amount': applyAmt,
        'payment_method': paymentMethod,
        'cashier_name': actorName,
        'date': dateIso,
        'note': note,
      });
    }
  }
}
