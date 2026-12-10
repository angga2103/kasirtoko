import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/customer_credit.dart';
import '../models/inventory_movement.dart';
import '../models/return_item.dart';
import '../models/return_order.dart';
import '../services/secret_vault.dart';
import '../utils/relay_url_validator.dart';
import 'db_helper.dart';
import '../models/user.dart';

/// Konfigurasi koneksi Admin Toko (`KasirToko`) ke Server Relay Sales
/// (Cloudflare Worker + D1 atau server lokal).
class SalesRelayConfig {
  final String storeId;
  final String storeName;
  final String relayUrl;
  final String relayToken;
  final String relayHmacSecret;
  final DateTime? lastSyncedAt;
  final int lastSnapshotVersion;
  final bool tokenStorageMigrated;
  final String tokenRecoveryStatus;

  const SalesRelayConfig({
    this.storeId = 'TOKO-UTAMA',
    this.storeName = 'Toko Utama',
    this.relayUrl = '',
    this.relayToken = '',
    this.relayHmacSecret = '',
    this.lastSyncedAt,
    this.lastSnapshotVersion = 0,
    this.tokenStorageMigrated = false,
    this.tokenRecoveryStatus = '',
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
    String? relayHmacSecret,
    DateTime? lastSyncedAt,
    int? lastSnapshotVersion,
    bool? tokenStorageMigrated,
    String? tokenRecoveryStatus,
  }) {
    return SalesRelayConfig(
      storeId: storeId ?? this.storeId,
      storeName: storeName ?? this.storeName,
      relayUrl: relayUrl ?? this.relayUrl,
      relayToken: relayToken ?? this.relayToken,
      relayHmacSecret: relayHmacSecret ?? this.relayHmacSecret,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastSnapshotVersion: lastSnapshotVersion ?? this.lastSnapshotVersion,
      tokenStorageMigrated: tokenStorageMigrated ?? this.tokenStorageMigrated,
      tokenRecoveryStatus: tokenRecoveryStatus ?? this.tokenRecoveryStatus,
    );
  }
}

/// Jenis mutasi kartu stok kendaraan/tas Sales (`sales_van_movements`).
class SalesVanMovementTypes {
  static const String dispatchIn = 'van_dispatch_in';
  static const String saleOut = 'van_sale_out';
  static const String exchangeOut = 'van_exchange_out';
  static const String transferOut = 'van_transfer_out';
  static const String transferIn = 'van_transfer_in';
  static const String damagedOut = 'van_damaged_out';
  static const String lostOut = 'van_lost_out';
  static const String settleOut = 'van_settle_out';
  static const String returnHandoverGood = 'van_return_handover_good';
  static const String returnHandoverDamaged = 'van_return_handover_damaged';
  static const String legacyOpening = 'van_legacy_opening';
  static const String legacyReassignOut = 'van_legacy_reassign_out';
  static const String legacyReassignIn = 'van_legacy_reassign_in';

  static String label(String type) {
    switch (type) {
      case dispatchIn:
        return 'Muat Gudang ke Van';
      case saleOut:
        return 'Penjualan Sales';
      case exchangeOut:
        return 'Tukar Barang Keluar';
      case transferOut:
        return 'Transfer Keluar Antar-Sales';
      case transferIn:
        return 'Transfer Masuk Antar-Sales';
      case damagedOut:
        return 'Rusak di Perjalanan';
      case lostOut:
        return 'Hilang / Selisih Van';
      case settleOut:
        return 'Kembali ke Gudang';
      case returnHandoverGood:
        return 'Serah Fisik Retur Layak';
      case returnHandoverDamaged:
        return 'Serah Fisik Retur Rusak';
      case legacyOpening:
        return 'Saldo Awal Legacy';
      case legacyReassignOut:
        return 'Pindah Legacy Keluar';
      case legacyReassignIn:
        return 'Pindah Legacy Masuk';
      default:
        return type;
    }
  }
}

/// Jenis selisih fisik non-penjualan di kendaraan Sales.
enum VanDiscrepancyType {
  damaged(SalesVanMovementTypes.damagedOut, 'Rusak di Perjalanan'),
  lost(SalesVanMovementTypes.lostOut, 'Hilang di Perjalanan');

  final String movementType;
  final String label;
  const VanDiscrepancyType(this.movementType, this.label);
}

/// Alokasi stok yang sedang dibawa di kendaraan/tas per Sales Lapangan (`sales_van_loads_v2`).
class SalesVanLoadRow {
  final int salesUserId;
  final String salespersonName;
  final int productId;
  final String productCode;
  final String productName;
  final String unit;
  final double price;
  final double costPrice;
  final int loadedQty;
  final int remainingQty;
  final int returnedGoodPendingQty;
  final int returnedDamagedPendingQty;
  final DateTime updatedAt;

  const SalesVanLoadRow({
    this.salesUserId = 0,
    this.salespersonName = 'Tim Sales',
    required this.productId,
    required this.productCode,
    required this.productName,
    required this.unit,
    required this.price,
    this.costPrice = 0.0,
    required this.loadedQty,
    required this.remainingQty,
    this.returnedGoodPendingQty = 0,
    this.returnedDamagedPendingQty = 0,
    required this.updatedAt,
  });

  int get soldQty => max(0, loadedQty - remainingQty);
  bool get hasPendingHandover =>
      returnedGoodPendingQty > 0 || returnedDamagedPendingQty > 0;

  factory SalesVanLoadRow.fromMap(Map<String, dynamic> map) {
    return SalesVanLoadRow(
      salesUserId: (map['sales_user_id'] as num?)?.toInt() ?? 0,
      salespersonName: (map['salesperson_name'] ?? 'Tim Sales').toString(),
      productId: (map['product_id'] as num).toInt(),
      productCode: (map['product_code'] ?? '').toString(),
      productName: (map['product_name'] ?? '').toString(),
      unit: (map['unit'] ?? 'Pcs').toString(),
      price: (map['price'] as num).toDouble(),
      costPrice: (map['cost_price'] as num?)?.toDouble() ?? 0.0,
      loadedQty: (map['loaded_qty'] as num).toInt(),
      remainingQty: (map['remaining_qty'] as num).toInt(),
      returnedGoodPendingQty:
          (map['returned_good_pending_qty'] as num?)?.toInt() ?? 0,
      returnedDamagedPendingQty:
          (map['returned_damaged_pending_qty'] as num?)?.toInt() ?? 0,
      updatedAt:
          DateTime.tryParse((map['updated_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }

  /// Snapshot dikirim ke perangkat Sales TANPA `costPrice` agar harga modal (HPP)
  /// tetap rahasia di sisi Admin sesuai kebijakan keamanan multi-perangkat.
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

/// Baris mutasi kartu stok kendaraan per Sales (`sales_van_movements`).
class SalesVanMovementRow {
  final int id;
  final int salesUserId;
  final String salespersonName;
  final int productId;
  final String productCode;
  final String productName;
  final String movementType;
  final int qtyDelta;
  final int balanceAfter;
  final double unitCostPrice;
  final String referenceType;
  final String referenceNumber;
  final int? counterpartySalesUserId;
  final int actorUserId;
  final String actorName;
  final String note;
  final DateTime createdAt;

  const SalesVanMovementRow({
    required this.id,
    required this.salesUserId,
    required this.salespersonName,
    required this.productId,
    required this.productCode,
    required this.productName,
    required this.movementType,
    required this.qtyDelta,
    required this.balanceAfter,
    required this.unitCostPrice,
    required this.referenceType,
    required this.referenceNumber,
    this.counterpartySalesUserId,
    required this.actorUserId,
    required this.actorName,
    required this.note,
    required this.createdAt,
  });

  factory SalesVanMovementRow.fromMap(Map<String, dynamic> map) {
    return SalesVanMovementRow(
      id: (map['id'] as num).toInt(),
      salesUserId: (map['sales_user_id'] as num).toInt(),
      salespersonName: (map['salesperson_name'] ?? '').toString(),
      productId: (map['product_id'] as num).toInt(),
      productCode: (map['product_code'] ?? '').toString(),
      productName: (map['product_name'] ?? '').toString(),
      movementType: (map['movement_type'] ?? '').toString(),
      qtyDelta: (map['qty_delta'] as num).toInt(),
      balanceAfter: (map['balance_after'] as num).toInt(),
      unitCostPrice: (map['unit_cost_price'] as num?)?.toDouble() ?? 0.0,
      referenceType: (map['reference_type'] ?? '').toString(),
      referenceNumber: (map['reference_number'] ?? '').toString(),
      counterpartySalesUserId: (map['counterparty_sales_user_id'] as num?)?.toInt(),
      actorUserId: (map['actor_user_id'] as num?)?.toInt() ?? 1,
      actorName: (map['actor_name'] ?? 'Admin').toString(),
      note: (map['note'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((map['created_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Data perangkat HP Sales terdaftar di sisi Admin (`sales_devices`).
class SalesDeviceRow {
  final String deviceId;
  final String deviceCode;
  final int salesUserId;
  final String salespersonName;
  final String deviceName;
  final String status;
  final String? replacedByDeviceId;
  final DateTime pairedAt;
  final DateTime? revokedAt;
  final DateTime? lastSeenAt;

  const SalesDeviceRow({
    required this.deviceId,
    required this.deviceCode,
    required this.salesUserId,
    this.salespersonName = '',
    required this.deviceName,
    required this.status,
    this.replacedByDeviceId,
    required this.pairedAt,
    this.revokedAt,
    this.lastSeenAt,
  });

  bool get isActive => status == 'active';

  factory SalesDeviceRow.fromMap(Map<String, dynamic> map) {
    return SalesDeviceRow(
      deviceId: (map['device_id'] ?? '').toString(),
      deviceCode: (map['device_code'] ?? '').toString(),
      salesUserId: (map['sales_user_id'] as num).toInt(),
      salespersonName: (map['salesperson_name'] ?? '').toString(),
      deviceName: (map['device_name'] ?? '').toString(),
      status: (map['status'] ?? 'active').toString(),
      replacedByDeviceId: map['replaced_by_device_id']?.toString(),
      pairedAt:
          DateTime.tryParse((map['paired_at'] ?? '').toString()) ??
          DateTime.now(),
      revokedAt: map['revoked_at'] != null
          ? DateTime.tryParse(map['revoked_at'].toString())
          : null,
      lastSeenAt: map['last_seen_at'] != null
          ? DateTime.tryParse(map['last_seen_at'].toString())
          : null,
    );
  }
}

/// Hasil rekonsiliasi saldo per `(salesUserId, productId)`.
class SalesVanReconciliationRow {
  final int salesUserId;
  final String salespersonName;
  final int productId;
  final String productCode;
  final String productName;
  final int recordedRemainingQty;
  final int ledgerNetQty;
  final int dispatchedQty;
  final int transferInQty;
  final int transferOutQty;
  final int soldQty;
  final int exchangeOutQty;
  final int damagedOutQty;
  final int lostOutQty;
  final int settledOutQty;
  final int legacyOpeningQty;
  final int legacyReassignInQty;
  final int legacyReassignOutQty;
  final int pendingGoodHandoverQty;
  final int pendingDamagedHandoverQty;
  final double currentWeightedCostPrice;

  const SalesVanReconciliationRow({
    required this.salesUserId,
    required this.salespersonName,
    required this.productId,
    required this.productCode,
    required this.productName,
    required this.recordedRemainingQty,
    required this.ledgerNetQty,
    required this.dispatchedQty,
    required this.transferInQty,
    required this.transferOutQty,
    required this.soldQty,
    required this.exchangeOutQty,
    required this.damagedOutQty,
    required this.lostOutQty,
    required this.settledOutQty,
    required this.legacyOpeningQty,
    required this.legacyReassignInQty,
    required this.legacyReassignOutQty,
    required this.pendingGoodHandoverQty,
    required this.pendingDamagedHandoverQty,
    required this.currentWeightedCostPrice,
  });

  bool get isBalanced =>
      recordedRemainingQty >= 0 && recordedRemainingQty == ledgerNetQty;
  int get discrepancyDelta => recordedRemainingQty - ledgerNetQty;
}

/// Laporan rekonsiliasi global stok gudang + seluruh van sales.
class SalesGlobalReconciliationReport {
  final List<SalesVanReconciliationRow> vanEntries;
  final Map<int, double> warehouseSellableStockByProduct;
  final Map<int, int> totalVanRemainingByProduct;
  final Map<int, double> totalSellableStockByProduct;
  final DateTime generatedAt;

  const SalesGlobalReconciliationReport({
    required this.vanEntries,
    required this.warehouseSellableStockByProduct,
    required this.totalVanRemainingByProduct,
    required this.totalSellableStockByProduct,
    required this.generatedAt,
  });

  bool get allBalanced => vanEntries.every((e) => e.isBalanced);
  List<SalesVanReconciliationRow> get unbalancedEntries =>
      vanEntries.where((e) => !e.isBalanced).toList();
}

/// Informasi karyawan ber-role Sales Lapangan di DB Admin.
class SalesUserSummary {
  final int id;
  final String name;
  final String username;
  final String phone;
  final bool isActive;

  const SalesUserSummary({
    required this.id,
    required this.name,
    required this.username,
    required this.phone,
    required this.isActive,
  });

  factory SalesUserSummary.fromMap(Map<String, dynamic> map) {
    return SalesUserSummary(
      id: (map['id'] as num).toInt(),
      name: (map['name'] ?? '').toString(),
      username: (map['username'] ?? '').toString(),
      phone: (map['phone'] ?? '').toString(),
      isActive: ((map['is_active'] as num?)?.toInt() ?? 0) == 1,
    );
  }
}

/// Catatan setoran uang tunai/transfer dari Sales Lapangan ke Admin toko
/// (terisolasi dari shift kasir LAN dan tidak menggandakan omzet penjualan).
class SalesCashDepositRow {
  final int id;
  final int salesUserId;
  final String salespersonName;
  final double amount;
  final String paymentMethod;
  final String referenceNumber;
  final String receivedByName;
  final String note;
  final DateTime depositedAt;

  const SalesCashDepositRow({
    required this.id,
    required this.salesUserId,
    required this.salespersonName,
    required this.amount,
    required this.paymentMethod,
    required this.referenceNumber,
    required this.receivedByName,
    required this.note,
    required this.depositedAt,
  });

  factory SalesCashDepositRow.fromMap(Map<String, dynamic> map) {
    return SalesCashDepositRow(
      id: (map['id'] as num).toInt(),
      salesUserId: (map['sales_user_id'] as num).toInt(),
      salespersonName: (map['salesperson_name'] ?? '').toString(),
      amount: (map['amount'] as num).toDouble(),
      paymentMethod: (map['payment_method'] ?? 'tunai').toString(),
      referenceNumber: (map['reference_number'] ?? '').toString(),
      receivedByName: (map['received_by_name'] ?? 'Admin').toString(),
      note: (map['note'] ?? '').toString(),
      depositedAt:
          DateTime.tryParse((map['deposited_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Ringkasan KPI operasional, nilai muatan, rekonsiliasi stok, dan setoran uang
/// terpisah per akun Sales.
class SalespersonKpiSummary {
  final int salesUserId;
  final String salespersonName;
  final bool isLegacyBucket;
  final int activeSkuCount;
  final int totalLoadedUnits;
  final int totalRemainingUnits;
  final double vanValueSelling;
  final double vanValueCost;
  final int pendingGoodHandoverUnits;
  final int pendingDamagedHandoverUnits;
  final int soldUnits;
  final double totalSalesAmount;
  final double cashSalesAmount;
  final double transferSalesAmount;
  final double creditSalesAmount;
  final double debtCollectedCash;
  final double debtCollectedTransfer;
  final double totalReturnAmount;
  final double returnCashRefund;
  final double depositedCashAmount;
  final double depositedTransferAmount;
  final int reconciliationDeltaUnits;
  final int damagedUnits;
  final int lostUnits;

  const SalespersonKpiSummary({
    required this.salesUserId,
    required this.salespersonName,
    this.isLegacyBucket = false,
    required this.activeSkuCount,
    required this.totalLoadedUnits,
    required this.totalRemainingUnits,
    required this.vanValueSelling,
    required this.vanValueCost,
    required this.pendingGoodHandoverUnits,
    required this.pendingDamagedHandoverUnits,
    required this.soldUnits,
    required this.totalSalesAmount,
    required this.cashSalesAmount,
    required this.transferSalesAmount,
    required this.creditSalesAmount,
    required this.debtCollectedCash,
    required this.debtCollectedTransfer,
    this.totalReturnAmount = 0.0,
    required this.returnCashRefund,
    this.depositedCashAmount = 0.0,
    this.depositedTransferAmount = 0.0,
    this.reconciliationDeltaUnits = 0,
    required this.damagedUnits,
    required this.lostUnits,
  });

  double get cashAndTransferSalesReceived =>
      cashSalesAmount + transferSalesAmount;

  double get totalDebtCollected => debtCollectedCash + debtCollectedTransfer;

  double get estimatedCashDeposit =>
      cashSalesAmount + debtCollectedCash - returnCashRefund;

  double get totalDeposited => depositedCashAmount + depositedTransferAmount;

  double get cashHeldBySales => estimatedCashDeposit - depositedCashAmount;
}

/// Riwayat event outbox lapangan yang sudah diterapkan secara idempoten ke DB
/// Admin toko.
class SalesRelayAppliedEvent {
  final String eventId;
  final String eventType;
  final String salespersonName;
  final int salesUserId;
  final String deviceId;
  final String summary;
  final DateTime appliedAt;

  const SalesRelayAppliedEvent({
    required this.eventId,
    required this.eventType,
    required this.salespersonName,
    this.salesUserId = 0,
    this.deviceId = '',
    required this.summary,
    required this.appliedAt,
  });

  factory SalesRelayAppliedEvent.fromMap(Map<String, dynamic> map) {
    return SalesRelayAppliedEvent(
      eventId: (map['event_id'] ?? '').toString(),
      eventType: (map['event_type'] ?? '').toString(),
      salespersonName: (map['salesperson_name'] ?? '').toString(),
      salesUserId: (map['sales_user_id'] as num?)?.toInt() ?? 0,
      deviceId: (map['device_id'] ?? '').toString(),
      summary: (map['summary'] ?? '').toString(),
      appliedAt:
          DateTime.tryParse((map['applied_at'] ?? '').toString()) ??
          DateTime.now(),
    );
  }
}

/// Hasil penerapan batch event outbox Sales ke database Admin `KasirToko`.
class SalesRelayApplyResult {
  final int appliedCount;
  final int skippedDuplicateCount;
  final int skippedUnknownCount;
  final int skippedUnauthorizedCount;
  final int skippedShortfallCount;
  final List<String> rejectedReasons;
  final List<String> ackableEventIds;

  const SalesRelayApplyResult({
    required this.appliedCount,
    required this.skippedDuplicateCount,
    this.skippedUnknownCount = 0,
    this.skippedUnauthorizedCount = 0,
    this.skippedShortfallCount = 0,
    this.rejectedReasons = const [],
    required this.ackableEventIds,
  });
}

/// DAO jembatan sinkronisasi antara database `KasirToko` (Admin) dengan
/// aplikasi `KasirToko Sales` melalui Relay Worker.
class SalesRelayDao {
  static const String vaultRelayTokenKey = 'sales_relay_admin_token';
  static const String vaultRelayHmacSecretKey = 'sales_relay_admin_hmac_secret';

  final DatabaseHelper _dbHelper;
  final SecretVault Function() _vaultProvider;

  @visibleForTesting
  void Function()? debugBeforeDeleteLegacyTokenHook;

  @visibleForTesting
  Future<bool> Function(String token)? debugLegacyTokenValidatorHook;

  SalesRelayDao({
    DatabaseHelper? dbHelper,
    SecretVault Function()? vaultProvider,
  }) : _dbHelper = dbHelper ?? DatabaseHelper.instance,
       _vaultProvider = vaultProvider ?? (() => SecretVault.instance);

  static bool _isStructurallyValidToken(String raw) {
    final trimmed = raw.trim();
    if (trimmed.length < 3 || trimmed.length > 512) return false;
    return !RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(trimmed);
  }

  static String _redactTokenForLog(String? raw) {
    final clean = (raw ?? '').trim();
    if (clean.isEmpty) return '<empty>';
    return '[REDACTED:len=${clean.length}]';
  }

  static String _normalizePhone(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return '';
    if (digits.startsWith('0')) return '62${digits.substring(1)}';
    return digits;
  }

  static double _roundRupiah(double value) => value.roundToDouble();

  /// Membuat dan menyelaraskan tabel bantu Relay & Multi-Sales secara idempoten.
  Future<void> ensureTables(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_van_loads (
        product_id INTEGER PRIMARY KEY,
        product_code TEXT NOT NULL,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL,
        price REAL NOT NULL DEFAULT 0.0,
        cost_price REAL NOT NULL DEFAULT 0.0,
        loaded_qty INTEGER NOT NULL DEFAULT 0 CHECK(loaded_qty >= 0),
        remaining_qty INTEGER NOT NULL DEFAULT 0 CHECK(remaining_qty >= 0),
        updated_at TEXT NOT NULL
      )
    ''');
    final cols = await db.rawQuery('PRAGMA table_info(sales_van_loads)');
    if (cols.isNotEmpty && !cols.any((c) => c['name'] == 'cost_price')) {
      await db.execute(
        'ALTER TABLE sales_van_loads ADD COLUMN cost_price REAL NOT NULL DEFAULT 0.0',
      );
    }

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_van_loads_v2 (
        sales_user_id INTEGER NOT NULL DEFAULT 0,
        salesperson_name TEXT NOT NULL DEFAULT 'Tim Sales',
        product_id INTEGER NOT NULL,
        product_code TEXT NOT NULL,
        product_name TEXT NOT NULL,
        unit TEXT NOT NULL,
        price REAL NOT NULL DEFAULT 0.0,
        cost_price REAL NOT NULL DEFAULT 0.0,
        loaded_qty INTEGER NOT NULL DEFAULT 0 CHECK(loaded_qty >= 0),
        remaining_qty INTEGER NOT NULL DEFAULT 0 CHECK(remaining_qty >= 0),
        returned_good_pending_qty INTEGER NOT NULL DEFAULT 0 CHECK(returned_good_pending_qty >= 0),
        returned_damaged_pending_qty INTEGER NOT NULL DEFAULT 0 CHECK(returned_damaged_pending_qty >= 0),
        updated_at TEXT NOT NULL,
        PRIMARY KEY (sales_user_id, product_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_van_movements (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sales_user_id INTEGER NOT NULL,
        salesperson_name TEXT NOT NULL DEFAULT '',
        product_id INTEGER NOT NULL,
        product_code TEXT NOT NULL DEFAULT '',
        product_name TEXT NOT NULL DEFAULT '',
        movement_type TEXT NOT NULL,
        qty_delta INTEGER NOT NULL,
        balance_after INTEGER NOT NULL CHECK(balance_after >= 0),
        unit_cost_price REAL NOT NULL DEFAULT 0.0,
        reference_type TEXT NOT NULL DEFAULT '',
        reference_number TEXT NOT NULL DEFAULT '',
        counterparty_sales_user_id INTEGER,
        actor_user_id INTEGER NOT NULL DEFAULT 1,
        actor_name TEXT NOT NULL DEFAULT 'Admin',
        note TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_van_movements_sales_prod
      ON sales_van_movements (sales_user_id, product_id, id)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_devices (
        device_id TEXT PRIMARY KEY,
        device_code TEXT NOT NULL,
        sales_user_id INTEGER NOT NULL,
        device_name TEXT NOT NULL DEFAULT '',
        device_token_hash TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'active',
        replaced_by_device_id TEXT,
        paired_at TEXT NOT NULL,
        revoked_at TEXT,
        last_seen_at TEXT,
        FOREIGN KEY (sales_user_id) REFERENCES users (id)
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sales_devices_user_status
      ON sales_devices (sales_user_id, status)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_relay_applied_events (
        event_id TEXT PRIMARY KEY,
        event_type TEXT NOT NULL,
        salesperson_name TEXT NOT NULL,
        sales_user_id INTEGER NOT NULL DEFAULT 0,
        device_id TEXT NOT NULL DEFAULT '',
        summary TEXT NOT NULL DEFAULT '',
        applied_at TEXT NOT NULL
      )
    ''');
    final evtCols = await db.rawQuery(
      'PRAGMA table_info(sales_relay_applied_events)',
    );
    if (evtCols.isNotEmpty &&
        !evtCols.any((c) => c['name'] == 'sales_user_id')) {
      await db.execute(
        'ALTER TABLE sales_relay_applied_events ADD COLUMN sales_user_id INTEGER NOT NULL DEFAULT 0',
      );
    }
    if (evtCols.isNotEmpty && !evtCols.any((c) => c['name'] == 'device_id')) {
      await db.execute(
        "ALTER TABLE sales_relay_applied_events ADD COLUMN device_id TEXT NOT NULL DEFAULT ''",
      );
    }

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
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_sales_cust_map_kid
      ON sales_customer_map (kasirtoko_customer_id)
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS sales_cash_deposits (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        sales_user_id INTEGER NOT NULL,
        salesperson_name TEXT NOT NULL DEFAULT '',
        amount REAL NOT NULL CHECK(amount > 0),
        payment_method TEXT NOT NULL DEFAULT 'tunai',
        reference_number TEXT NOT NULL UNIQUE,
        received_by_user_id INTEGER NOT NULL DEFAULT 1,
        received_by_name TEXT NOT NULL DEFAULT 'Admin',
        note TEXT NOT NULL DEFAULT '',
        deposited_at TEXT NOT NULL
      )
    ''');
  }

  /// Mengambil daftar karyawan ber-role Sales Lapangan (`AppRoles.sales`).
  Future<List<SalesUserSummary>> getActiveSalesUsers({
    bool includeInactive = false,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'users',
      columns: ['id', 'name', 'username', 'phone', 'is_active'],
      where: includeInactive
          ? 'role = ?'
          : 'role = ? AND is_active = 1',
      whereArgs: [AppRoles.sales],
      orderBy: 'is_active DESC, name ASC',
    );
    return rows.map(SalesUserSummary.fromMap).toList();
  }

  /// Mencatat penerimaan setoran uang dari Sales ke Admin secara idempoten
  /// tanpa menggandakan total penjualan maupun mencampur shift kasir LAN.
  Future<void> recordSalesCashDeposit({
    required int salesUserId,
    required double amount,
    String paymentMethod = 'tunai',
    String? idempotencyKey,
    String note = '',
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final cleanAmount = _roundRupiah(amount);
    if (cleanAmount <= 0) {
      throw ArgumentError('Nominal setoran harus lebih dari 0.');
    }
    if (salesUserId <= 0) {
      throw ArgumentError('Pilih akun Sales terdaftar (salesUserId > 0).');
    }

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final cleanIdemp = idempotencyKey?.trim();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'STR-$cleanIdemp'
        : 'STR-${now.millisecondsSinceEpoch % 1000000}';
    final methodCode = paymentMethod.trim().toLowerCase() == 'transfer'
        ? 'transfer'
        : 'tunai';

    await db.transaction((txn) async {
      await ensureTables(txn);
      final existing = await txn.query(
        'sales_cash_deposits',
        columns: ['id'],
        where: 'reference_number = ?',
        whereArgs: [refNo],
        limit: 1,
      );
      if (existing.isNotEmpty) return;

      final salesName = await _validateSalesUserTxn(
        txn,
        salesUserId,
        allowLegacyZero: false,
      );

      await txn.insert('sales_cash_deposits', {
        'sales_user_id': salesUserId,
        'salesperson_name': salesName,
        'amount': cleanAmount,
        'payment_method': methodCode,
        'reference_number': refNo,
        'received_by_user_id': userId,
        'received_by_name': userName,
        'note': note.trim(),
        'deposited_at': nowIso,
      });

      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': userId,
        'user_name': userName,
        'user_role': 'Admin',
        'action_type': 'setoran_uang_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value': '',
        'after_value': '$salesName: $cleanAmount ($methodCode)',
        'details':
            'Terima setoran $methodCode dari $salesName sebesar $cleanAmount [$refNo] ${note.trim()}',
      });
    });
  }

  Future<List<SalesCashDepositRow>> getSalesCashDeposits({
    int? salesUserId,
    int limit = 50,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'sales_cash_deposits',
      where: salesUserId != null ? 'sales_user_id = ?' : null,
      whereArgs: salesUserId != null ? [salesUserId] : null,
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(SalesCashDepositRow.fromMap).toList();
  }

  /// Menyelaraskan status `sales_devices` lokal dari respons `/api/v1/relay/devices`
  /// Worker D1 agar Admin melihat `status` & `last_seen_at` terbaru.
  Future<void> syncDevicesFromRemoteRows(
    List<Map<String, dynamic>> remoteDevices,
  ) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    await db.transaction((txn) async {
      await ensureTables(txn);
      for (final d in remoteDevices) {
        final devId = (d['deviceId'] ?? '').toString().trim();
        final sId = (d['salesUserId'] as num?)?.toInt() ?? 0;
        if (devId.isEmpty || sId <= 0) continue;
        final userCheck = await txn.query(
          'users',
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [sId],
          limit: 1,
        );
        if (userCheck.isEmpty) continue;

        final code = (d['deviceCode'] ?? 'S$sId').toString();
        final devName = (d['deviceName'] ?? 'HP Sales').toString();
        final status = (d['status'] ?? 'active').toString();
        final replacedBy = d['replacedByDeviceId']?.toString();
        final pairedAt =
            (d['createdAt'] ?? DateTime.now().toIso8601String()).toString();
        final revokedAt = d['revokedAt']?.toString();
        final lastSeenAt = d['lastSeenAt']?.toString();

        await txn.insert(
          'sales_devices',
          {
            'device_id': devId,
            'device_code': code,
            'sales_user_id': sId,
            'device_name': devName,
            'device_token_hash': '',
            'status': status,
            'replaced_by_device_id': replacedBy,
            'paired_at': pairedAt,
            'revoked_at': revokedAt,
            'last_seen_at': lastSeenAt,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<void> _setStoreSetting(
    DatabaseExecutor db,
    String key,
    String value,
  ) async {
    await db.insert(
      'store_settings',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Migrasi aman & idempoten 9 langkah dari `store_settings['sales_relay_token']`
  /// plaintext ke `SecretVault` (Android Keystore) tanpa menyentuh data transaksi atau stok.
  Future<void> migrateLegacyTokenIfNeeded([Database? dbOverride]) async {
    final db = dbOverride ?? await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'store_settings',
      where:
          "key IN ('sales_relay_token', 'sales_relay_token_migrated', 'sales_relay_token_recovery_status')",
    );
    final map = <String, String>{
      for (final r in rows)
        (r['key'] ?? '').toString(): (r['value'] ?? '').toString(),
    };

    final legacyPlain = (map['sales_relay_token'] ?? '').trim();
    if (legacyPlain.isEmpty) return;

    var isValid = _isStructurallyValidToken(legacyPlain);
    if (isValid && debugLegacyTokenValidatorHook != null) {
      try {
        isValid = await debugLegacyTokenValidatorHook!(legacyPlain);
      } catch (_) {
        isValid = false;
      }
    }
    if (!isValid) {
      await _setStoreSetting(
        db,
        'sales_relay_token_recovery_status',
        'LEGACY_TOKEN_INVALID: Token Relay Admin lama tidak valid (${_redactTokenForLog(legacyPlain)}). Data toko tetap aman; masukkan ulang token valid.',
      );
      return;
    }

    final vault = _vaultProvider();
    try {
      await vault.putRecord(vaultRelayTokenKey, legacyPlain);
      final readBack = await vault.getRecord(vaultRelayTokenKey);
      if (readBack == null || readBack != legacyPlain) {
        throw StateError('Verifikasi baca ulang SecretVault gagal.');
      }
    } catch (_) {
      debugPrint(
        '[SalesRelayDao] Migrasi token ke SecretVault gagal untuk ${_redactTokenForLog(legacyPlain)}. Token lama dipertahankan.',
      );
      await _setStoreSetting(
        db,
        'sales_relay_token_recovery_status',
        'TOKEN_MIGRATION_FAILED: Gagal menyimpan token relay Admin ke Android Keystore. Token lama & seluruh data toko tetap aman.',
      );
      return;
    }

    debugBeforeDeleteLegacyTokenHook?.call();

    await db.transaction((txn) async {
      await _setStoreSetting(txn, 'sales_relay_token_migrated', 'true');
      await _setStoreSetting(
        txn,
        'sales_relay_token_migrated_at',
        DateTime.now().toIso8601String(),
      );
      await _setStoreSetting(txn, 'sales_relay_token_recovery_status', '');
      await txn.delete('store_settings', where: "key = 'sales_relay_token'");
    });
  }

  Future<SalesRelayConfig> getConfig() async {
    final db = await _dbHelper.database;
    await migrateLegacyTokenIfNeeded(db);
    final rows = await db.query('store_settings');
    final map = <String, String>{
      for (final row in rows)
        (row['key'] ?? '').toString(): (row['value'] ?? '').toString(),
    };

    final legacyRemaining = (map['sales_relay_token'] ?? '').trim();
    var migrated = map['sales_relay_token_migrated'] == 'true';
    var recoveryStatus =
        (map['sales_relay_token_recovery_status'] ?? '').trim();

    var resolvedToken = '';
    var resolvedHmacSecret = '';
    try {
      final fromVault = await _vaultProvider().getRecord(vaultRelayTokenKey);
      final hmacFromVault = await _vaultProvider().getRecord(
        vaultRelayHmacSecretKey,
      );
      if (hmacFromVault != null && hmacFromVault.trim().isNotEmpty) {
        resolvedHmacSecret = hmacFromVault.trim();
      }
      if (fromVault != null && fromVault.trim().isNotEmpty) {
        resolvedToken = fromVault.trim();
        if (legacyRemaining.isEmpty && !migrated) {
          migrated = true;
          await _setStoreSetting(db, 'sales_relay_token_migrated', 'true');
        }
      } else if (legacyRemaining.isNotEmpty) {
        resolvedToken = legacyRemaining;
      }
    } catch (_) {
      debugPrint('[SalesRelayDao] Gagal membaca token relay dari SecretVault.');
      recoveryStatus =
          'KEYSTORE_UNREADABLE: Kunci Android Keystore tidak dapat membaca token Relay Admin. Data toko aman; masukkan kembali token Admin.';
      if (legacyRemaining.isNotEmpty) {
        resolvedToken = legacyRemaining;
      }
    }

    return SalesRelayConfig(
      storeId: (map['sales_relay_store_id'] ?? '').isNotEmpty
          ? map['sales_relay_store_id']!
          : 'TOKO-UTAMA',
      storeName: (map['store_name'] ?? '').isNotEmpty
          ? map['store_name']!
          : 'Toko Utama',
      relayUrl: map['sales_relay_url'] ?? '',
      relayToken: resolvedToken,
      relayHmacSecret: resolvedHmacSecret,
      lastSyncedAt: map['sales_relay_last_sync_at'] != null
          ? DateTime.tryParse(map['sales_relay_last_sync_at']!)
          : null,
      lastSnapshotVersion:
          int.tryParse(map['sales_relay_snapshot_version'] ?? '') ?? 0,
      tokenStorageMigrated: migrated && legacyRemaining.isEmpty,
      tokenRecoveryStatus: recoveryStatus,
    );
  }

  Future<void> saveConfig(SalesRelayConfig config) async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    final cleanUrl = config.relayUrl.trim();
    if (cleanUrl.isNotEmpty) {
      RelayUrlValidator.requireHttpsUri(cleanUrl);
    }

    final cleanToken = config.relayToken.trim();
    final cleanHmacSecret = config.relayHmacSecret.trim();
    final vault = _vaultProvider();
    if (cleanToken.isNotEmpty) {
      await vault.putRecord(vaultRelayTokenKey, cleanToken);
      final readBack = await vault.getRecord(vaultRelayTokenKey);
      if (readBack == null || readBack != cleanToken) {
        throw StateError('Gagal memverifikasi token Relay Admin pada SecretVault.');
      }
    } else {
      await vault.deleteRecord(vaultRelayTokenKey);
    }

    if (cleanHmacSecret.isNotEmpty) {
      await vault.putRecord(vaultRelayHmacSecretKey, cleanHmacSecret);
      final readBackHmac = await vault.getRecord(vaultRelayHmacSecretKey);
      if (readBackHmac == null || readBackHmac != cleanHmacSecret) {
        throw StateError(
          'Gagal memverifikasi kunci HMAC Relay Admin pada SecretVault.',
        );
      }
    } else {
      await vault.deleteRecord(vaultRelayHmacSecretKey);
    }

    final entries = <String, String>{
      'sales_relay_store_id': config.storeId.trim().isEmpty
          ? 'TOKO-UTAMA'
          : config.storeId.trim(),
      'sales_relay_url': cleanUrl,
      'sales_relay_snapshot_version': config.lastSnapshotVersion.toString(),
      'sales_relay_token_migrated': cleanToken.isNotEmpty ? 'true' : 'false',
      'sales_relay_token_recovery_status': '',
      if (cleanToken.isNotEmpty)
        'sales_relay_token_migrated_at': DateTime.now().toIso8601String(),
      if (config.lastSyncedAt != null)
        'sales_relay_last_sync_at': config.lastSyncedAt!.toIso8601String(),
    };

    await db.transaction((txn) async {
      await txn.delete(
        'store_settings',
        where: "key IN ('sales_relay_token', 'sales_relay_hmac_secret')",
      );
      for (final entry in entries.entries) {
        await txn.insert(
          'store_settings',
          {'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<List<SalesVanLoadRow>> getVanLoads({
    int? salesUserId,
    bool includeZeroHandoverPending = true,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final activityCond = includeZeroHandoverPending
        ? '(loaded_qty > 0 OR remaining_qty > 0 OR returned_good_pending_qty > 0 OR returned_damaged_pending_qty > 0)'
        : '(loaded_qty > 0 OR remaining_qty > 0)';
    final rows = await db.query(
      'sales_van_loads_v2',
      where: salesUserId != null
          ? 'sales_user_id = ? AND $activityCond'
          : activityCond,
      whereArgs: salesUserId != null ? [salesUserId] : null,
      orderBy: 'sales_user_id ASC, product_name ASC',
    );
    return rows.map(SalesVanLoadRow.fromMap).toList();
  }

  Future<List<SalesVanMovementRow>> getVanMovements({
    int? salesUserId,
    int? productId,
    int limit = 100,
    bool descending = true,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final clauses = <String>[];
    final args = <Object?>[];
    if (salesUserId != null) {
      clauses.add('sales_user_id = ?');
      args.add(salesUserId);
    }
    if (productId != null) {
      clauses.add('product_id = ?');
      args.add(productId);
    }
    final rows = await db.query(
      'sales_van_movements',
      where: clauses.isNotEmpty ? clauses.join(' AND ') : null,
      whereArgs: args.isNotEmpty ? args : null,
      orderBy: descending ? 'id DESC' : 'id ASC',
      limit: limit,
    );
    return rows.map(SalesVanMovementRow.fromMap).toList();
  }

  Future<List<SalesDeviceRow>> getSalesDevices({
    int? salesUserId,
    bool activeOnly = false,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final clauses = <String>[];
    final args = <Object?>[];
    if (salesUserId != null) {
      clauses.add('d.sales_user_id = ?');
      args.add(salesUserId);
    }
    if (activeOnly) {
      clauses.add("d.status = 'active'");
    }
    final whereSql = clauses.isNotEmpty ? 'WHERE ${clauses.join(' AND ')}' : '';
    final rows = await db.rawQuery(
      '''
      SELECT d.*, COALESCE(u.name, '') AS salesperson_name
      FROM sales_devices d
      LEFT JOIN users u ON d.sales_user_id = u.id
      $whereSql
      ORDER BY CASE WHEN d.status = 'active' THEN 0 ELSE 1 END, d.paired_at DESC
      ''',
      args,
    );
    return rows.map(SalesDeviceRow.fromMap).toList();
  }

  /// Mendaftarkan atau mengganti perangkat HP milik Sales terdaftar secara atomik.
  /// Perangkat aktif sebelumnya milik sales tersebut otomatis dicabut (`revoked`).
  Future<SalesDeviceRow> registerOrBindSalesDevice({
    required String deviceId,
    required int salesUserId,
    required String deviceCode,
    String deviceName = '',
    String deviceTokenHash = '',
    int actorUserId = 1,
    String actorName = 'Admin',
  }) async {
    final cleanDeviceId = deviceId.trim();
    if (cleanDeviceId.isEmpty) {
      throw ArgumentError('deviceId wajib diisi.');
    }
    if (salesUserId <= 0) {
      throw ArgumentError('salesUserId harus merujuk ke akun Sales terdaftar.');
    }
    final sanitizedCode = deviceCode
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final cleanCode = sanitizedCode.isEmpty
        ? 'SL$salesUserId'
        : (sanitizedCode.length > 8
            ? sanitizedCode.substring(0, 8)
            : sanitizedCode);

    final db = await _dbHelper.database;
    await ensureTables(db);
    final nowIso = DateTime.now().toIso8601String();

    return db.transaction((txn) async {
      await ensureTables(txn);
      final salesName = await _validateSalesUserTxn(
        txn,
        salesUserId,
        allowLegacyZero: false,
      );

      await txn.update(
        'sales_devices',
        {
          'status': 'revoked',
          'replaced_by_device_id': cleanDeviceId,
          'revoked_at': nowIso,
        },
        where: "sales_user_id = ? AND status = 'active' AND device_id != ?",
        whereArgs: [salesUserId, cleanDeviceId],
      );

      await txn.insert(
        'sales_devices',
        {
          'device_id': cleanDeviceId,
          'device_code': cleanCode,
          'sales_user_id': salesUserId,
          'device_name': deviceName.trim(),
          'device_token_hash': deviceTokenHash.trim(),
          'status': 'active',
          'replaced_by_device_id': null,
          'paired_at': nowIso,
          'revoked_at': null,
          'last_seen_at': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': actorUserId,
        'user_name': actorName,
        'user_role': 'Admin',
        'action_type': 'registrasi_perangkat_sales',
        'module': 'sales_relay',
        'object_id': cleanDeviceId,
        'before_value': '',
        'after_value': '$salesName ($cleanCode)',
        'details':
            'Bind perangkat $cleanDeviceId [$cleanCode] ke $salesName (ID $salesUserId)',
      });

      return SalesDeviceRow(
        deviceId: cleanDeviceId,
        deviceCode: cleanCode,
        salesUserId: salesUserId,
        salespersonName: salesName,
        deviceName: deviceName.trim(),
        status: 'active',
        pairedAt: DateTime.parse(nowIso),
        lastSeenAt: DateTime.parse(nowIso),
      );
    });
  }

  /// Mencabut akses perangkat Sales tertentu di DB Admin secara atomik.
  Future<void> revokeSalesDevice(
    String deviceId, {
    int actorUserId = 1,
    String actorName = 'Admin',
  }) async {
    final cleanId = deviceId.trim();
    if (cleanId.isEmpty) return;
    final db = await _dbHelper.database;
    await ensureTables(db);
    final nowIso = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      await ensureTables(txn);
      final updated = await txn.update(
        'sales_devices',
        {
          'status': 'revoked',
          'revoked_at': nowIso,
        },
        where: "device_id = ? AND status = 'active'",
        whereArgs: [cleanId],
      );
      if (updated > 0) {
        await txn.insert('audit_logs', {
          'timestamp': nowIso,
          'user_id': actorUserId,
          'user_name': actorName,
          'user_role': 'Admin',
          'action_type': 'cabut_perangkat_sales',
          'module': 'sales_relay',
          'object_id': cleanId,
          'before_value': 'active',
          'after_value': 'revoked',
          'details': 'Cabut akses perangkat Sales $cleanId',
        });
      }
    });
  }

  Future<List<SalesRelayAppliedEvent>> getAppliedEvents({
    int limit = 50,
    int? salesUserId,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final rows = await db.query(
      'sales_relay_applied_events',
      where: salesUserId != null ? 'sales_user_id = ?' : null,
      whereArgs: salesUserId != null ? [salesUserId] : null,
      orderBy: 'applied_at DESC',
      limit: limit,
    );
    return rows.map(SalesRelayAppliedEvent.fromMap).toList();
  }

  Future<String> _validateSalesUserTxn(
    Transaction txn,
    int salesUserId, {
    required bool allowLegacyZero,
  }) async {
    if (salesUserId == 0) {
      if (!allowLegacyZero) {
        throw ArgumentError('Pilih akun Sales terdaftar (salesUserId > 0).');
      }
      return 'Muatan Legacy (Pra-Fase 2)';
    }
    if (salesUserId < 0) {
      throw ArgumentError('salesUserId tidak valid: $salesUserId');
    }
    final userRows = await txn.query(
      'users',
      columns: ['id', 'name', 'role', 'is_active'],
      where: 'id = ?',
      whereArgs: [salesUserId],
      limit: 1,
    );
    if (userRows.isEmpty) {
      throw StateError('Akun Sales ID $salesUserId tidak ditemukan.');
    }
    final u = userRows.first;
    final role = (u['role'] ?? '').toString();
    final isActive = ((u['is_active'] as num?)?.toInt() ?? 0) == 1;
    if (role != AppRoles.sales) {
      throw StateError(
        'Pengguna ID $salesUserId bukan ber-role Sales Lapangan ($role).',
      );
    }
    if (!isActive) {
      throw StateError('Akun Sales ID $salesUserId sedang nonaktif.');
    }
    return (u['name'] ?? 'Sales #$salesUserId').toString().trim();
  }

  static Map<int, int> _aggregateProductQty(
    List<({int productId, int qty})> items,
  ) {
    final aggregated = <int, int>{};
    for (final item in items) {
      if (item.qty <= 0) {
        if (item.qty < 0) {
          throw ArgumentError('Jumlah barang tidak boleh negatif (${item.qty}).');
        }
        continue;
      }
      aggregated[item.productId] =
          (aggregated[item.productId] ?? 0) + item.qty;
    }
    return aggregated;
  }

  Future<bool> _hasAppliedOperationKeyTxn(Transaction txn, String opKey) async {
    final rows = await txn.query(
      'sales_relay_applied_events',
      columns: ['event_id'],
      where: 'event_id = ?',
      whereArgs: [opKey],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<void> _recordAppliedOperationKeyTxn(
    Transaction txn, {
    required String opKey,
    required String eventType,
    required int salesUserId,
    required String salespersonName,
    required String summary,
    required String nowIso,
  }) async {
    await txn.insert(
      'sales_relay_applied_events',
      {
        'event_id': opKey,
        'event_type': eventType,
        'salesperson_name': salespersonName,
        'sales_user_id': salesUserId,
        'device_id': '',
        'summary': summary,
        'applied_at': nowIso,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> _appendVanMovementTxn(
    Transaction txn, {
    required int salesUserId,
    required String salespersonName,
    required int productId,
    required String productCode,
    required String productName,
    required String movementType,
    required int qtyDelta,
    required int balanceAfter,
    required double unitCostPrice,
    required String referenceType,
    required String referenceNumber,
    int? counterpartySalesUserId,
    int actorUserId = 1,
    String actorName = 'Admin',
    String note = '',
    required String createdAtIso,
  }) async {
    if (balanceAfter < 0) {
      throw StateError(
        'Saldo van negatif terdeteksi untuk sales=$salesUserId produk=$productId ($balanceAfter).',
      );
    }
    await txn.insert('sales_van_movements', {
      'sales_user_id': salesUserId,
      'salesperson_name': salespersonName,
      'product_id': productId,
      'product_code': productCode,
      'product_name': productName,
      'movement_type': movementType,
      'qty_delta': qtyDelta,
      'balance_after': balanceAfter,
      'unit_cost_price': unitCostPrice,
      'reference_type': referenceType,
      'reference_number': referenceNumber,
      'counterparty_sales_user_id': counterpartySalesUserId,
      'actor_user_id': actorUserId,
      'actor_name': actorName,
      'note': note,
      'created_at': createdAtIso,
    });
  }

  /// Menyisipkan saldo pembukaan idempoten di `sales_van_movements` untuk
  /// muatan Legacy (`sales_user_id = 0`) yang dimigrasi dari skema v11.
  Future<void> _ensureLegacyOpeningMovementsTxn(
    Transaction txn, {
    required String nowIso,
    int actorUserId = 1,
    String actorName = 'Sistem',
  }) async {
    final legacyRows = await txn.query(
      'sales_van_loads_v2',
      where: 'sales_user_id = 0 AND remaining_qty > 0',
    );
    for (final row in legacyRows) {
      final pid = (row['product_id'] as num).toInt();
      final existingMov = await txn.query(
        'sales_van_movements',
        columns: ['id'],
        where: 'sales_user_id = 0 AND product_id = ?',
        whereArgs: [pid],
        limit: 1,
      );
      if (existingMov.isNotEmpty) continue;
      final rem = (row['remaining_qty'] as num).toInt();
      final cost = (row['cost_price'] as num?)?.toDouble() ?? 0.0;
      await _appendVanMovementTxn(
        txn,
        salesUserId: 0,
        salespersonName:
            (row['salesperson_name'] ?? 'Muatan Legacy (Pra-Fase 2)')
                .toString(),
        productId: pid,
        productCode: (row['product_code'] ?? '').toString(),
        productName: (row['product_name'] ?? '').toString(),
        movementType: SalesVanMovementTypes.legacyOpening,
        qtyDelta: rem,
        balanceAfter: rem,
        unitCostPrice: cost,
        referenceType: 'legacy_migration',
        referenceNumber: 'LEGACY-V12',
        actorUserId: actorUserId,
        actorName: actorName,
        note: 'Saldo pembukaan muatan Legacy (pra-Fase 2)',
        createdAtIso: (row['updated_at'] ?? nowIso).toString(),
      );
    }
  }

  /// Memindahkan stok dari rak gudang toko ke muatan kendaraan/tas milik Sales
  /// tertentu (`sales_van_loads_v2`) agar stok toko dan masing-masing sales
  /// terisolasi serta mencatat weighted HPP dan kartu stok `sales_van_movements`.
  Future<void> dispatchLoadToSalesVan(
    List<({int productId, int qty})> items, {
    int salesUserId = 0,
    bool requireRegisteredSalesUser = false,
    String? idempotencyKey,
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final grouped = _aggregateProductQty(items);
    if (grouped.isEmpty) {
      throw ArgumentError('Pilih minimal 1 barang dengan jumlah > 0.');
    }

    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:dispatch:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo =
        cleanIdemp != null && cleanIdemp.isNotEmpty
            ? 'VAN-$cleanIdemp'
            : 'VAN-${now.millisecondsSinceEpoch % 1000000}';

    await db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return;
      }

      final salespersonName = await _validateSalesUserTxn(
        txn,
        salesUserId,
        allowLegacyZero: !requireRegisteredSalesUser,
      );
      if (salesUserId == 0) {
        await _ensureLegacyOpeningMovementsTxn(
          txn,
          nowIso: nowIso,
          actorUserId: userId,
          actorName: userName,
        );
      }

      for (final entry in grouped.entries) {
        final productId = entry.key;
        final qty = entry.value;
        final prodRows = await txn.query(
          'products',
          where: 'id = ?',
          whereArgs: [productId],
          limit: 1,
        );
        if (prodRows.isEmpty) {
          throw StateError('Produk ID $productId tidak ditemukan.');
        }
        final p = prodRows.first;
        final code = (p['code'] ?? '').toString();
        final name = (p['name'] ?? '').toString();
        final unit = (p['base_unit'] ?? 'Pcs').toString();
        final price = (p['selling_price'] as num?)?.toDouble() ?? 0.0;
        final currentProdCost = (p['cost_price'] as num?)?.toDouble() ?? 0.0;

        await _dbHelper.recordExternalStockMovementTxn(
          txn,
          productId: productId,
          movementType: MovementTypes.transferOut,
          bucket: 'sellable',
          qtyDelta: -qty.toDouble(),
          referenceType: 'sales_van_load',
          referenceNumber: refNo,
          userId: userId,
          userName: userName,
          note: 'Muat barang ke $salespersonName [$refNo]',
          enforceNonNegative: true,
        );

        final existingLoad = await txn.query(
          'sales_van_loads_v2',
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [salesUserId, productId],
          limit: 1,
        );
        final prevLoaded = existingLoad.isNotEmpty
            ? (existingLoad.first['loaded_qty'] as num).toInt()
            : 0;
        final prevRemaining = existingLoad.isNotEmpty
            ? (existingLoad.first['remaining_qty'] as num).toInt()
            : 0;
        final prevCost = existingLoad.isNotEmpty
            ? ((existingLoad.first['cost_price'] as num?)?.toDouble() ??
                  currentProdCost)
            : currentProdCost;
        final prevGoodPend = existingLoad.isNotEmpty
            ? ((existingLoad.first['returned_good_pending_qty'] as num?)
                      ?.toInt() ??
                  0)
            : 0;
        final prevDamagedPend = existingLoad.isNotEmpty
            ? ((existingLoad.first['returned_damaged_pending_qty'] as num?)
                      ?.toInt() ??
                  0)
            : 0;
        final nextRemaining = prevRemaining + qty;
        final weightedCost = (prevRemaining > 0 && nextRemaining > 0)
            ? ((prevRemaining * prevCost) + (qty * currentProdCost)) /
                  nextRemaining
            : currentProdCost;

        await txn.insert(
          'sales_van_loads_v2',
          {
            'sales_user_id': salesUserId,
            'salesperson_name': salespersonName,
            'product_id': productId,
            'product_code': code,
            'product_name': name,
            'unit': unit,
            'price': price,
            'cost_price': weightedCost,
            'loaded_qty': prevLoaded + qty,
            'remaining_qty': nextRemaining,
            'returned_good_pending_qty': prevGoodPend,
            'returned_damaged_pending_qty': prevDamagedPend,
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        await _appendVanMovementTxn(
          txn,
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          productId: productId,
          productCode: code,
          productName: name,
          movementType: SalesVanMovementTypes.dispatchIn,
          qtyDelta: qty,
          balanceAfter: nextRemaining,
          unitCostPrice: currentProdCost,
          referenceType: 'sales_van_load',
          referenceNumber: refNo,
          actorUserId: userId,
          actorName: userName,
          note: 'Muat dari gudang ke van $salespersonName',
          createdAtIso: nowIso,
        );
      }

      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: 'admin_dispatch',
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          summary: 'Muat ${grouped.length} SKU ke $salespersonName [$refNo]',
          nowIso: nowIso,
        );
      }

      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': userId,
        'user_name': userName,
        'user_role': 'Admin',
        'action_type': 'muat_barang_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value': '',
        'after_value': '${grouped.length} item dimuat -> $salespersonName',
        'details':
            'Muat ${grouped.length} SKU ke kendaraan $salespersonName ($refNo)',
      });
    });
  }

  /// Memindahkan muatan antar-sales secara atomik tanpa mengubah `products.stock`
  /// gudang, menjaga HPP tertimbang terbawa, serta mendukung idempotency key.
  Future<void> transferVanStockBetweenSales({
    required int fromSalesUserId,
    required int toSalesUserId,
    required List<({int productId, int qty})> items,
    String? idempotencyKey,
    String note = '',
    int userId = 1,
    String userName = 'Admin',
  }) async {
    if (fromSalesUserId == toSalesUserId) {
      throw ArgumentError('Sales asal dan Sales tujuan tidak boleh sama.');
    }
    if (toSalesUserId <= 0) {
      throw ArgumentError('Sales tujuan harus akun Sales terdaftar (> 0).');
    }
    final grouped = _aggregateProductQty(items);
    if (grouped.isEmpty) {
      throw ArgumentError('Pilih minimal 1 barang dengan jumlah > 0.');
    }

    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:transfer:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'VTR-$cleanIdemp'
        : 'VTR-${now.millisecondsSinceEpoch % 1000000}';

    await db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return;
      }

      final fromName = await _validateSalesUserTxn(
        txn,
        fromSalesUserId,
        allowLegacyZero: true,
      );
      final toName = await _validateSalesUserTxn(
        txn,
        toSalesUserId,
        allowLegacyZero: false,
      );
      if (fromSalesUserId == 0) {
        await _ensureLegacyOpeningMovementsTxn(
          txn,
          nowIso: nowIso,
          actorUserId: userId,
          actorName: userName,
        );
      }

      for (final entry in grouped.entries) {
        final productId = entry.key;
        final qty = entry.value;

        final fromRows = await txn.query(
          'sales_van_loads_v2',
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [fromSalesUserId, productId],
          limit: 1,
        );
        if (fromRows.isEmpty) {
          throw StateError(
            'Produk ID $productId tidak ditemukan di muatan $fromName.',
          );
        }
        final fromRow = SalesVanLoadRow.fromMap(fromRows.first);
        if (fromRow.remainingQty < qty) {
          throw StateError(
            'Stok ${fromRow.productName} milik $fromName tidak mencukupi (tersedia ${fromRow.remainingQty}, diminta $qty).',
          );
        }

        final nextFromRemaining = fromRow.remainingQty - qty;
        final nextFromLoaded = max(
          nextFromRemaining,
          fromRow.loadedQty - qty,
        );
        await txn.update(
          'sales_van_loads_v2',
          {
            'loaded_qty': nextFromLoaded,
            'remaining_qty': nextFromRemaining,
            'updated_at': nowIso,
          },
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [fromSalesUserId, productId],
        );

        final transferCost = fromRow.costPrice;
        await _appendVanMovementTxn(
          txn,
          salesUserId: fromSalesUserId,
          salespersonName: fromName,
          productId: productId,
          productCode: fromRow.productCode,
          productName: fromRow.productName,
          movementType: SalesVanMovementTypes.transferOut,
          qtyDelta: -qty,
          balanceAfter: nextFromRemaining,
          unitCostPrice: transferCost,
          referenceType: 'sales_van_transfer',
          referenceNumber: refNo,
          counterpartySalesUserId: toSalesUserId,
          actorUserId: userId,
          actorName: userName,
          note: note.trim().isNotEmpty
              ? note.trim()
              : 'Transfer ke $toName [$refNo]',
          createdAtIso: nowIso,
        );

        final toRows = await txn.query(
          'sales_van_loads_v2',
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [toSalesUserId, productId],
          limit: 1,
        );
        final prevToLoaded = toRows.isNotEmpty
            ? (toRows.first['loaded_qty'] as num).toInt()
            : 0;
        final prevToRemaining = toRows.isNotEmpty
            ? (toRows.first['remaining_qty'] as num).toInt()
            : 0;
        final prevToCost = toRows.isNotEmpty
            ? ((toRows.first['cost_price'] as num?)?.toDouble() ?? transferCost)
            : transferCost;
        final prevToGoodPend = toRows.isNotEmpty
            ? ((toRows.first['returned_good_pending_qty'] as num?)?.toInt() ??
                  0)
            : 0;
        final prevToDmgPend = toRows.isNotEmpty
            ? ((toRows.first['returned_damaged_pending_qty'] as num?)
                      ?.toInt() ??
                  0)
            : 0;
        final nextToRemaining = prevToRemaining + qty;
        final blendedCost = (prevToRemaining > 0 && nextToRemaining > 0)
            ? ((prevToRemaining * prevToCost) + (qty * transferCost)) /
                  nextToRemaining
            : transferCost;

        await txn.insert(
          'sales_van_loads_v2',
          {
            'sales_user_id': toSalesUserId,
            'salesperson_name': toName,
            'product_id': productId,
            'product_code': fromRow.productCode,
            'product_name': fromRow.productName,
            'unit': fromRow.unit,
            'price': fromRow.price,
            'cost_price': blendedCost,
            'loaded_qty': prevToLoaded + qty,
            'remaining_qty': nextToRemaining,
            'returned_good_pending_qty': prevToGoodPend,
            'returned_damaged_pending_qty': prevToDmgPend,
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        await _appendVanMovementTxn(
          txn,
          salesUserId: toSalesUserId,
          salespersonName: toName,
          productId: productId,
          productCode: fromRow.productCode,
          productName: fromRow.productName,
          movementType: SalesVanMovementTypes.transferIn,
          qtyDelta: qty,
          balanceAfter: nextToRemaining,
          unitCostPrice: transferCost,
          referenceType: 'sales_van_transfer',
          referenceNumber: refNo,
          counterpartySalesUserId: fromSalesUserId,
          actorUserId: userId,
          actorName: userName,
          note: note.trim().isNotEmpty
              ? note.trim()
              : 'Transfer masuk dari $fromName [$refNo]',
          createdAtIso: nowIso,
        );
      }

      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: 'van_transfer',
          salesUserId: toSalesUserId,
          salespersonName: '$fromName -> $toName',
          summary:
              'Transfer ${grouped.length} SKU: $fromName -> $toName [$refNo]',
          nowIso: nowIso,
        );
      }

      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': userId,
        'user_name': userName,
        'user_role': 'Admin',
        'action_type': 'transfer_stok_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value': fromName,
        'after_value': toName,
        'details':
            'Transfer ${grouped.length} SKU dari $fromName ke $toName [$refNo] (tanpa mutasi gudang)',
      });
    });
  }

  /// Mencatat barang rusak atau hilang di perjalanan sebagai mutasi terpisah dari
  /// penjualan maupun arus kas.
  Future<void> recordVanStockDiscrepancy({
    required int salesUserId,
    required int productId,
    required int qty,
    required VanDiscrepancyType type,
    bool moveDamagedPhysicalToWarehouse = true,
    String? idempotencyKey,
    String note = '',
    int userId = 1,
    String userName = 'Admin',
  }) async {
    if (qty <= 0) {
      throw ArgumentError('Jumlah barang selisih/rusak/hilang harus > 0.');
    }
    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:discrepancy:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'VDS-$cleanIdemp'
        : 'VDS-${now.millisecondsSinceEpoch % 1000000}';

    await db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return;
      }

      final salesName = await _validateSalesUserTxn(
        txn,
        salesUserId,
        allowLegacyZero: true,
      );
      if (salesUserId == 0) {
        await _ensureLegacyOpeningMovementsTxn(
          txn,
          nowIso: nowIso,
          actorUserId: userId,
          actorName: userName,
        );
      }

      final vanRows = await txn.query(
        'sales_van_loads_v2',
        where: 'sales_user_id = ? AND product_id = ?',
        whereArgs: [salesUserId, productId],
        limit: 1,
      );
      if (vanRows.isEmpty) {
        throw StateError(
          'Produk ID $productId tidak ditemukan di van $salesName.',
        );
      }
      final vanRow = SalesVanLoadRow.fromMap(vanRows.first);
      if (vanRow.remainingQty < qty) {
        throw StateError(
          'Saldo ${vanRow.productName} di van $salesName tidak mencukupi (tersedia ${vanRow.remainingQty}, dicatat $qty).',
        );
      }

      final nextRemaining = vanRow.remainingQty - qty;
      await txn.update(
        'sales_van_loads_v2',
        {
          'remaining_qty': nextRemaining,
          'updated_at': nowIso,
        },
        where: 'sales_user_id = ? AND product_id = ?',
        whereArgs: [salesUserId, productId],
      );

      final lossValue = _roundRupiah(qty * vanRow.costPrice);
      final cleanNote = note.trim().isNotEmpty
          ? note.trim()
          : '${type.label} (${vanRow.productName} x$qty, HPP $lossValue)';

      await _appendVanMovementTxn(
        txn,
        salesUserId: salesUserId,
        salespersonName: salesName,
        productId: productId,
        productCode: vanRow.productCode,
        productName: vanRow.productName,
        movementType: type.movementType,
        qtyDelta: -qty,
        balanceAfter: nextRemaining,
        unitCostPrice: vanRow.costPrice,
        referenceType: 'sales_van_writeoff',
        referenceNumber: refNo,
        actorUserId: userId,
        actorName: userName,
        note: cleanNote,
        createdAtIso: nowIso,
      );

      if (type == VanDiscrepancyType.damaged &&
          moveDamagedPhysicalToWarehouse) {
        await _dbHelper.recordExternalStockMovementTxn(
          txn,
          productId: productId,
          movementType: MovementTypes.damagedIn,
          bucket: 'damaged',
          qtyDelta: qty.toDouble(),
          referenceType: 'sales_van_writeoff',
          referenceNumber: refNo,
          userId: userId,
          userName: userName,
          note: 'Fisik barang rusak di jalan dari $salesName [$refNo]',
          enforceNonNegative: false,
        );
      }

      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: type.movementType,
          salesUserId: salesUserId,
          salespersonName: salesName,
          summary: '${type.label}: ${vanRow.productName} x$qty ($salesName)',
          nowIso: nowIso,
        );
      }

      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': userId,
        'user_name': userName,
        'user_role': 'Admin',
        'action_type': type == VanDiscrepancyType.damaged
            ? 'barang_rusak_van_sales'
            : 'barang_hilang_van_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value': 'remaining=${vanRow.remainingQty}',
        'after_value': 'remaining=$nextRemaining (-$qty, rugi HPP $lossValue)',
        'details':
            '${type.label} oleh $salesName: ${vanRow.productName} x$qty [$refNo] $cleanNote',
      });
    });
  }

  Future<({int goodConfirmed, int damagedConfirmed})>
  _confirmReturnHandoverTxn(
    Transaction txn, {
    required int salesUserId,
    required String refNo,
    required int actorUserId,
    required String actorName,
    required String nowIso,
  }) async {
    final pendingRows = await txn.query(
      'sales_van_loads_v2',
      where:
          'sales_user_id = ? AND (returned_good_pending_qty > 0 OR returned_damaged_pending_qty > 0)',
      whereArgs: [salesUserId],
    );
    var goodConfirmed = 0;
    var damagedConfirmed = 0;

    for (final raw in pendingRows) {
      final row = SalesVanLoadRow.fromMap(raw);
      if (row.returnedGoodPendingQty > 0) {
        goodConfirmed += row.returnedGoodPendingQty;
        await _appendVanMovementTxn(
          txn,
          salesUserId: salesUserId,
          salespersonName: row.salespersonName,
          productId: row.productId,
          productCode: row.productCode,
          productName: row.productName,
          movementType: SalesVanMovementTypes.returnHandoverGood,
          qtyDelta: 0,
          balanceAfter: row.remainingQty,
          unitCostPrice: row.costPrice,
          referenceType: 'sales_return_handover',
          referenceNumber: refNo,
          actorUserId: actorUserId,
          actorName: actorName,
          note:
              'Serah fisik ${row.returnedGoodPendingQty} unit retur layak jual ke gudang (tanpa duplikasi stok)',
          createdAtIso: nowIso,
        );
      }
      if (row.returnedDamagedPendingQty > 0) {
        damagedConfirmed += row.returnedDamagedPendingQty;
        await _appendVanMovementTxn(
          txn,
          salesUserId: salesUserId,
          salespersonName: row.salespersonName,
          productId: row.productId,
          productCode: row.productCode,
          productName: row.productName,
          movementType: SalesVanMovementTypes.returnHandoverDamaged,
          qtyDelta: 0,
          balanceAfter: row.remainingQty,
          unitCostPrice: row.costPrice,
          referenceType: 'sales_return_handover',
          referenceNumber: refNo,
          actorUserId: actorUserId,
          actorName: actorName,
          note:
              'Serah fisik ${row.returnedDamagedPendingQty} unit retur rusak ke gudang (tanpa duplikasi stok)',
          createdAtIso: nowIso,
        );
      }
    }

    if (goodConfirmed > 0 || damagedConfirmed > 0) {
      await txn.update(
        'sales_van_loads_v2',
        {
          'returned_good_pending_qty': 0,
          'returned_damaged_pending_qty': 0,
          'updated_at': nowIso,
        },
        where: 'sales_user_id = ?',
        whereArgs: [salesUserId],
      );
      await txn.insert('audit_logs', {
        'timestamp': nowIso,
        'user_id': actorUserId,
        'user_name': actorName,
        'user_role': 'Admin',
        'action_type': 'serah_terima_retur_sales',
        'module': 'sales_relay',
        'object_id': refNo,
        'before_value':
            'good=$goodConfirmed, damaged=$damagedConfirmed',
        'after_value': 'handover_confirmed (0 extra stock mutation)',
        'details':
            'Konfirmasi serah terima fisik retur Sales ID $salesUserId ($goodConfirmed layak, $damagedConfirmed rusak) [$refNo]',
      });
    }

    return (goodConfirmed: goodConfirmed, damagedConfirmed: damagedConfirmed);
  }

  /// Konfirmasi serah terima fisik barang retur dari mobil Sales ke gudang
  /// tanpa memutasi `products.stock` atau `products.damaged_stock` untuk kedua
  /// kalinya (stok retur sudah dicatat 1x saat `field_return` diterapkan).
  Future<({int goodConfirmed, int damagedConfirmed})> confirmReturnHandover({
    required int salesUserId,
    String? idempotencyKey,
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:handover:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'HND-$cleanIdemp'
        : 'HND-${now.millisecondsSinceEpoch % 1000000}';

    return db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return (goodConfirmed: 0, damagedConfirmed: 0);
      }
      final res = await _confirmReturnHandoverTxn(
        txn,
        salesUserId: salesUserId,
        refNo: refNo,
        actorUserId: userId,
        actorName: userName,
        nowIso: nowIso,
      );
      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: 'return_handover',
          salesUserId: salesUserId,
          salespersonName: 'Sales #$salesUserId',
          summary:
              'Handover retur: ${res.goodConfirmed} layak, ${res.damagedConfirmed} rusak [$refNo]',
          nowIso: nowIso,
        );
      }
      return res;
    });
  }

  /// Memindahkan muatan Legacy (`sales_user_id = 0`) secara eksplisit ke salah satu
  /// akun Sales terdaftar tanpa memutasi stok gudang.
  Future<int> reassignLegacyVanLoad({
    required int targetSalesUserId,
    List<int>? productIds,
    String? idempotencyKey,
    int userId = 1,
    String userName = 'Admin',
  }) async {
    if (targetSalesUserId <= 0) {
      throw ArgumentError('targetSalesUserId harus akun Sales terdaftar (> 0).');
    }
    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:legacy_reassign:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'LGR-$cleanIdemp'
        : 'LGR-${now.millisecondsSinceEpoch % 1000000}';

    return db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return 0;
      }
      final targetName = await _validateSalesUserTxn(
        txn,
        targetSalesUserId,
        allowLegacyZero: false,
      );
      await _ensureLegacyOpeningMovementsTxn(
        txn,
        nowIso: nowIso,
        actorUserId: userId,
        actorName: userName,
      );

      final legacyRows = await txn.query(
        'sales_van_loads_v2',
        where: 'sales_user_id = 0 AND remaining_qty > 0',
      );
      var movedUnits = 0;

      for (final raw in legacyRows) {
        final row = SalesVanLoadRow.fromMap(raw);
        if (productIds != null && !productIds.contains(row.productId)) {
          continue;
        }
        final qty = row.remainingQty;
        if (qty <= 0) continue;
        movedUnits += qty;

        await txn.update(
          'sales_van_loads_v2',
          {
            'loaded_qty': 0,
            'remaining_qty': 0,
            'cost_price': 0.0,
            'updated_at': nowIso,
          },
          where: 'sales_user_id = 0 AND product_id = ?',
          whereArgs: [row.productId],
        );

        await _appendVanMovementTxn(
          txn,
          salesUserId: 0,
          salespersonName: row.salespersonName,
          productId: row.productId,
          productCode: row.productCode,
          productName: row.productName,
          movementType: SalesVanMovementTypes.legacyReassignOut,
          qtyDelta: -qty,
          balanceAfter: 0,
          unitCostPrice: row.costPrice,
          referenceType: 'legacy_reassign',
          referenceNumber: refNo,
          counterpartySalesUserId: targetSalesUserId,
          actorUserId: userId,
          actorName: userName,
          note: 'Pindah muatan Legacy ke $targetName [$refNo]',
          createdAtIso: nowIso,
        );

        final destRows = await txn.query(
          'sales_van_loads_v2',
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [targetSalesUserId, row.productId],
          limit: 1,
        );
        final prevLoaded = destRows.isNotEmpty
            ? (destRows.first['loaded_qty'] as num).toInt()
            : 0;
        final prevRem = destRows.isNotEmpty
            ? (destRows.first['remaining_qty'] as num).toInt()
            : 0;
        final prevCost = destRows.isNotEmpty
            ? ((destRows.first['cost_price'] as num?)?.toDouble() ??
                  row.costPrice)
            : row.costPrice;
        final prevGoodPend = destRows.isNotEmpty
            ? ((destRows.first['returned_good_pending_qty'] as num?)?.toInt() ??
                  0)
            : 0;
        final prevDmgPend = destRows.isNotEmpty
            ? ((destRows.first['returned_damaged_pending_qty'] as num?)
                      ?.toInt() ??
                  0)
            : 0;
        final nextRem = prevRem + qty;
        final weighted = (prevRem > 0 && nextRem > 0)
            ? ((prevRem * prevCost) + (qty * row.costPrice)) / nextRem
            : row.costPrice;

        await txn.insert(
          'sales_van_loads_v2',
          {
            'sales_user_id': targetSalesUserId,
            'salesperson_name': targetName,
            'product_id': row.productId,
            'product_code': row.productCode,
            'product_name': row.productName,
            'unit': row.unit,
            'price': row.price,
            'cost_price': weighted,
            'loaded_qty': prevLoaded + qty,
            'remaining_qty': nextRem,
            'returned_good_pending_qty': prevGoodPend,
            'returned_damaged_pending_qty': prevDmgPend,
            'updated_at': nowIso,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );

        await _appendVanMovementTxn(
          txn,
          salesUserId: targetSalesUserId,
          salespersonName: targetName,
          productId: row.productId,
          productCode: row.productCode,
          productName: row.productName,
          movementType: SalesVanMovementTypes.legacyReassignIn,
          qtyDelta: qty,
          balanceAfter: nextRem,
          unitCostPrice: row.costPrice,
          referenceType: 'legacy_reassign',
          referenceNumber: refNo,
          counterpartySalesUserId: 0,
          actorUserId: userId,
          actorName: userName,
          note: 'Terima muatan Legacy ke van $targetName [$refNo]',
          createdAtIso: nowIso,
        );
      }

      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: 'legacy_reassign',
          salesUserId: targetSalesUserId,
          salespersonName: targetName,
          summary: 'Pindah $movedUnits unit Legacy ke $targetName [$refNo]',
          nowIso: nowIso,
        );
      }
      if (movedUnits > 0) {
        await txn.insert('audit_logs', {
          'timestamp': nowIso,
          'user_id': userId,
          'user_name': userName,
          'user_role': 'Admin',
          'action_type': 'pindah_muatan_legacy',
          'module': 'sales_relay',
          'object_id': refNo,
          'before_value': 'sales_user_id=0',
          'after_value': 'sales_user_id=$targetSalesUserId ($movedUnits unit)',
          'details':
              'Pemindahan $movedUnits unit muatan Legacy ke $targetName [$refNo]',
        });
      }
      return movedUnits;
    });
  }

  /// Mengembalikan seluruh sisa muatan kanvas milik `salesUserId` yang belum
  /// terjual kembali ke stok rak gudang toko pada akhir rute / tutup hari.
  Future<int> settleUnsoldVanLoadToShelf({
    int salesUserId = 0,
    bool confirmReturnedHandover = true,
    String? idempotencyKey,
    int userId = 1,
    String userName = 'Admin',
  }) async {
    final cleanIdemp = idempotencyKey?.trim();
    final opKey = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'op:settle:$cleanIdemp'
        : null;

    final db = await _dbHelper.database;
    await ensureTables(db);
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    final refNo = (cleanIdemp != null && cleanIdemp.isNotEmpty)
        ? 'VST-$cleanIdemp'
        : 'VST-${now.millisecondsSinceEpoch % 1000000}';
    var totalRestoredUnits = 0;

    await db.transaction((txn) async {
      await ensureTables(txn);
      if (opKey != null && await _hasAppliedOperationKeyTxn(txn, opKey)) {
        return;
      }
      final salesName = await _validateSalesUserTxn(
        txn,
        salesUserId,
        allowLegacyZero: true,
      );
      if (salesUserId == 0) {
        await _ensureLegacyOpeningMovementsTxn(
          txn,
          nowIso: nowIso,
          actorUserId: userId,
          actorName: userName,
        );
      }

      if (confirmReturnedHandover) {
        await _confirmReturnHandoverTxn(
          txn,
          salesUserId: salesUserId,
          refNo: refNo,
          actorUserId: userId,
          actorName: userName,
          nowIso: nowIso,
        );
      }

      final loads = await txn.query(
        'sales_van_loads_v2',
        where: 'sales_user_id = ?',
        whereArgs: [salesUserId],
      );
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
            note: 'Sisa muatan $salesName kembali ke rak [$refNo]',
            enforceNonNegative: false,
          );
          await _appendVanMovementTxn(
            txn,
            salesUserId: salesUserId,
            salespersonName: salesName,
            productId: load.productId,
            productCode: load.productCode,
            productName: load.productName,
            movementType: SalesVanMovementTypes.settleOut,
            qtyDelta: -load.remainingQty,
            balanceAfter: 0,
            unitCostPrice: load.costPrice,
            referenceType: 'sales_van_settle',
            referenceNumber: refNo,
            actorUserId: userId,
            actorName: userName,
            note: 'Sisa muatan kembali ke rak gudang',
            createdAtIso: nowIso,
          );
        }
      }

      await txn.update(
        'sales_van_loads_v2',
        {
          'loaded_qty': 0,
          'remaining_qty': 0,
          'cost_price': 0.0,
          'updated_at': nowIso,
        },
        where: 'sales_user_id = ?',
        whereArgs: [salesUserId],
      );

      if (opKey != null) {
        await _recordAppliedOperationKeyTxn(
          txn,
          opKey: opKey,
          eventType: 'van_settle',
          salesUserId: salesUserId,
          salespersonName: salesName,
          summary: 'Settle $totalRestoredUnits unit dari $salesName [$refNo]',
          nowIso: nowIso,
        );
      }

      if (totalRestoredUnits > 0) {
        await txn.insert('audit_logs', {
          'timestamp': nowIso,
          'user_id': userId,
          'user_name': userName,
          'user_role': 'Admin',
          'action_type': 'tutup_muatan_sales',
          'module': 'sales_relay',
          'object_id': refNo,
          'before_value': '',
          'after_value': '+$totalRestoredUnits unit kembali ($salesName)',
          'details':
              'Pengembalian $totalRestoredUnits unit sisa muatan $salesName ke rak toko [$refNo]',
        });
      }
    });

    return totalRestoredUnits;
  }

  /// Merekonsiliasi saldo setiap `(sales_user_id, product_id)` terhadap kartu
  /// stok `sales_van_movements` sekaligus menghitung total stok layak jual global
  /// (Gudang + semua Van).
  Future<SalesGlobalReconciliationReport> reconcileAllStockTotals({
    int? salesUserId,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);
    final nowIso = DateTime.now().toIso8601String();

    return db.transaction((txn) async {
      await ensureTables(txn);
      await _ensureLegacyOpeningMovementsTxn(txn, nowIso: nowIso);

      final v2Rows = await txn.query(
        'sales_van_loads_v2',
        where: salesUserId != null ? 'sales_user_id = ?' : null,
        whereArgs: salesUserId != null ? [salesUserId] : null,
      );
      final movRows = await txn.query(
        'sales_van_movements',
        where: salesUserId != null ? 'sales_user_id = ?' : null,
        whereArgs: salesUserId != null ? [salesUserId] : null,
        orderBy: 'id ASC',
      );

      final v2Map = <String, SalesVanLoadRow>{};
      for (final r in v2Rows) {
        final row = SalesVanLoadRow.fromMap(r);
        v2Map['${row.salesUserId}:${row.productId}'] = row;
      }

      final movBuckets = <String, List<SalesVanMovementRow>>{};
      for (final r in movRows) {
        final m = SalesVanMovementRow.fromMap(r);
        movBuckets.putIfAbsent('${m.salesUserId}:${m.productId}', () => []).add(m);
      }

      final allKeys = <String>{...v2Map.keys, ...movBuckets.keys}.toList()
        ..sort();
      final entries = <SalesVanReconciliationRow>[];

      for (final key in allKeys) {
        final vanRow = v2Map[key];
        final list = movBuckets[key] ?? const <SalesVanMovementRow>[];
        final sId = vanRow?.salesUserId ?? list.first.salesUserId;
        final sName = vanRow?.salespersonName ?? list.first.salespersonName;
        final pId = vanRow?.productId ?? list.first.productId;
        final pCode = vanRow?.productCode ?? list.first.productCode;
        final pName = vanRow?.productName ?? list.first.productName;

        var ledgerNet = 0;
        var dispatched = 0;
        var transferIn = 0;
        var transferOut = 0;
        var sold = 0;
        var exchangeOut = 0;
        var damagedOut = 0;
        var lostOut = 0;
        var settledOut = 0;
        var legacyOpen = 0;
        var legacyReassignIn = 0;
        var legacyReassignOut = 0;

        for (final m in list) {
          ledgerNet += m.qtyDelta;
          switch (m.movementType) {
            case SalesVanMovementTypes.dispatchIn:
              dispatched += m.qtyDelta;
              break;
            case SalesVanMovementTypes.transferIn:
              transferIn += m.qtyDelta;
              break;
            case SalesVanMovementTypes.transferOut:
              transferOut += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.saleOut:
              sold += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.exchangeOut:
              exchangeOut += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.damagedOut:
              damagedOut += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.lostOut:
              lostOut += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.settleOut:
              settledOut += -m.qtyDelta;
              break;
            case SalesVanMovementTypes.legacyOpening:
              legacyOpen += m.qtyDelta;
              break;
            case SalesVanMovementTypes.legacyReassignIn:
              legacyReassignIn += m.qtyDelta;
              break;
            case SalesVanMovementTypes.legacyReassignOut:
              legacyReassignOut += -m.qtyDelta;
              break;
          }
        }

        entries.add(
          SalesVanReconciliationRow(
            salesUserId: sId,
            salespersonName: sName,
            productId: pId,
            productCode: pCode,
            productName: pName,
            recordedRemainingQty: vanRow?.remainingQty ?? 0,
            ledgerNetQty: ledgerNet,
            dispatchedQty: dispatched,
            transferInQty: transferIn,
            transferOutQty: transferOut,
            soldQty: sold,
            exchangeOutQty: exchangeOut,
            damagedOutQty: damagedOut,
            lostOutQty: lostOut,
            settledOutQty: settledOut,
            legacyOpeningQty: legacyOpen,
            legacyReassignInQty: legacyReassignIn,
            legacyReassignOutQty: legacyReassignOut,
            pendingGoodHandoverQty: vanRow?.returnedGoodPendingQty ?? 0,
            pendingDamagedHandoverQty: vanRow?.returnedDamagedPendingQty ?? 0,
            currentWeightedCostPrice: vanRow?.costPrice ?? 0.0,
          ),
        );
      }

      final prodRows = await txn.query(
        'products',
        columns: ['id', 'stock'],
      );
      final warehouseMap = <int, double>{
        for (final p in prodRows)
          (p['id'] as num).toInt(): (p['stock'] as num).toDouble(),
      };
      final vanTotalsByProd = <int, int>{};
      final allV2 = await txn.query('sales_van_loads_v2');
      for (final raw in allV2) {
        final pid = (raw['product_id'] as num).toInt();
        final rem = (raw['remaining_qty'] as num).toInt();
        vanTotalsByProd[pid] = (vanTotalsByProd[pid] ?? 0) + rem;
      }
      final globalTotals = <int, double>{};
      for (final pid in {...warehouseMap.keys, ...vanTotalsByProd.keys}) {
        globalTotals[pid] =
            (warehouseMap[pid] ?? 0.0) + (vanTotalsByProd[pid] ?? 0);
      }

      return SalesGlobalReconciliationReport(
        vanEntries: entries,
        warehouseSellableStockByProduct: warehouseMap,
        totalVanRemainingByProduct: vanTotalsByProd,
        totalSellableStockByProduct: globalTotals,
        generatedAt: DateTime.parse(nowIso),
      );
    });
  }

  /// Ringkasan KPI operasional, nilai muatan, dan estimasi setoran tunai
  /// terpisah per akun Sales.
  Future<List<SalespersonKpiSummary>> getSalespersonPerformanceSummaries({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    final salesUsers = await db.query(
      'users',
      where: 'role = ?',
      whereArgs: [AppRoles.sales],
      orderBy: 'is_active DESC, name ASC',
    );

    final nameById = <int, String>{};
    for (final u in salesUsers) {
      nameById[(u['id'] as num).toInt()] = (u['name'] ?? '').toString();
    }
    final hasLegacyRows =
        (Sqflite.firstIntValue(
              await db.rawQuery(
                'SELECT COUNT(*) FROM sales_van_loads_v2 WHERE sales_user_id = 0 AND (loaded_qty > 0 OR remaining_qty > 0 OR returned_good_pending_qty > 0 OR returned_damaged_pending_qty > 0)',
              ),
            ) ??
            0) >
        0;
    if (hasLegacyRows) {
      nameById[0] = 'Muatan Legacy (Pra-Fase 2)';
    }

    final hasDateRange = startDate != null && endDate != null;
    final startIso = startDate?.toIso8601String();
    final endIso = endDate?.toIso8601String();

    final summaries = <SalespersonKpiSummary>[];
    for (final entry in nameById.entries) {
      final sId = entry.key;
      final loads = (await db.query(
        'sales_van_loads_v2',
        where: 'sales_user_id = ?',
        whereArgs: [sId],
      )).map(SalesVanLoadRow.fromMap).toList();

      var activeSkus = 0;
      var loadedUnits = 0;
      var remainingUnits = 0;
      var vanValueSell = 0.0;
      var vanValueCost = 0.0;
      var pendingGood = 0;
      var pendingDmg = 0;
      for (final l in loads) {
        if (l.loadedQty > 0 || l.remainingQty > 0) activeSkus++;
        loadedUnits += l.loadedQty;
        remainingUnits += l.remainingQty;
        vanValueSell += l.remainingQty * l.price;
        vanValueCost += l.remainingQty * l.costPrice;
        pendingGood += l.returnedGoodPendingQty;
        pendingDmg += l.returnedDamagedPendingQty;
      }

      final movArgs = <Object?>[sId];
      final movDateSql = hasDateRange
          ? ' AND created_at >= ? AND created_at <= ?'
          : '';
      if (hasDateRange) {
        movArgs.addAll([startIso, endIso]);
      }
      final movAgg = await db.rawQuery(
        '''
        SELECT movement_type, COALESCE(SUM(ABS(qty_delta)), 0) AS total_qty
        FROM sales_van_movements
        WHERE sales_user_id = ?$movDateSql
        GROUP BY movement_type
        ''',
        movArgs,
      );
      var soldUnits = 0;
      var damagedUnits = 0;
      var lostUnits = 0;
      for (final r in movAgg) {
        final t = (r['movement_type'] ?? '').toString();
        final q = (r['total_qty'] as num?)?.toInt() ?? 0;
        if (t == SalesVanMovementTypes.saleOut) soldUnits += q;
        if (t == SalesVanMovementTypes.damagedOut) damagedUnits += q;
        if (t == SalesVanMovementTypes.lostOut) lostUnits += q;
      }

      var totalSales = 0.0;
      var cashSales = 0.0;
      var transferSales = 0.0;
      var creditSales = 0.0;
      var debtCash = 0.0;
      var debtTransfer = 0.0;
      var totalReturnAmt = 0.0;
      var retCashRefund = 0.0;
      var depositedCash = 0.0;
      var depositedTransfer = 0.0;

      // Hitung selisih rekonsiliasi saldo van terhadap kartu stok sales_van_movements
      final ledgerSumRow = await db.rawQuery(
        'SELECT COALESCE(SUM(qty_delta), 0) AS net_qty FROM sales_van_movements WHERE sales_user_id = ?',
        [sId],
      );
      final ledgerNetUnits =
          (ledgerSumRow.first['net_qty'] as num?)?.toInt() ?? 0;
      final reconciliationDeltaUnits =
          (sId == 0 && ledgerNetUnits == 0 && remainingUnits > 0)
              ? 0
              : (remainingUnits - ledgerNetUnits);

      if (sId > 0) {
        final txArgs = <Object?>[sId];
        final txDateSql = hasDateRange ? ' AND date >= ? AND date <= ?' : '';
        if (hasDateRange) txArgs.addAll([startIso, endIso]);
        final txRows = await db.rawQuery(
          '''
          SELECT
            COALESCE(SUM(grand_total), 0) AS grand_total,
            COALESCE(SUM(cash_amount), 0) AS cash_amount,
            COALESCE(SUM(transfer_amount), 0) AS transfer_amount,
            COALESCE(SUM(kasbon_amount), 0) AS kasbon_amount
          FROM transactions
          WHERE cashier_id = ? AND terminal_id LIKE 'SALES%' AND status != 'voided'$txDateSql
          ''',
          txArgs,
        );
        if (txRows.isNotEmpty) {
          totalSales = (txRows.first['grand_total'] as num?)?.toDouble() ?? 0.0;
          cashSales = (txRows.first['cash_amount'] as num?)?.toDouble() ?? 0.0;
          transferSales =
              (txRows.first['transfer_amount'] as num?)?.toDouble() ?? 0.0;
          creditSales =
              (txRows.first['kasbon_amount'] as num?)?.toDouble() ?? 0.0;
        }

        final cfArgs = <Object?>[sId];
        if (hasDateRange) cfArgs.addAll([startIso, endIso]);
        final debtRows = await db.rawQuery(
          '''
          SELECT payment_method, COALESCE(SUM(amount), 0) AS amt
          FROM cash_flows
          WHERE cashier_id = ? AND source_type = 'sales_relay_debt'$txDateSql
          GROUP BY payment_method
          ''',
          cfArgs,
        );
        for (final dr in debtRows) {
          final method = (dr['payment_method'] ?? '').toString().toLowerCase();
          final amt = (dr['amt'] as num?)?.toDouble() ?? 0.0;
          if (method == 'transfer') {
            debtTransfer += amt;
          } else {
            debtCash += amt;
          }
        }

        final retArgs = <Object?>[sId];
        final retDateSql = hasDateRange
            ? ' AND ro.date >= ? AND ro.date <= ?'
            : '';
        if (hasDateRange) retArgs.addAll([startIso, endIso]);
        final totalRetRows = await db.rawQuery(
          '''
          SELECT COALESCE(SUM(ro.total_refund), 0) AS total_ret
          FROM return_orders ro
          WHERE ro.cashier_id = ? AND ro.source_channel = 'sales_field'
            AND COALESCE(ro.status, 'completed') != 'voided'$retDateSql
          ''',
          retArgs,
        );
        if (totalRetRows.isNotEmpty) {
          totalReturnAmt =
              (totalRetRows.first['total_ret'] as num?)?.toDouble() ?? 0.0;
        }
        final retRows = await db.rawQuery(
          '''
          SELECT COALESCE(SUM(rs.amount), 0) AS refund_amt
          FROM return_settlements rs
          JOIN return_orders ro ON rs.return_order_id = ro.id
          WHERE ro.cashier_id = ? AND ro.source_channel = 'sales_field'
            AND COALESCE(ro.status, 'completed') != 'voided'
            AND rs.settlement_type = 'refund_tunai'$retDateSql
          ''',
          retArgs,
        );
        if (retRows.isNotEmpty) {
          retCashRefund =
              (retRows.first['refund_amt'] as num?)?.toDouble() ?? 0.0;
        }

        final depArgs = <Object?>[sId];
        final depDateSql = hasDateRange
            ? ' AND deposited_at >= ? AND deposited_at <= ?'
            : '';
        if (hasDateRange) depArgs.addAll([startIso, endIso]);
        final depRows = await db.rawQuery(
          '''
          SELECT payment_method, COALESCE(SUM(amount), 0) AS amt
          FROM sales_cash_deposits
          WHERE sales_user_id = ?$depDateSql
          GROUP BY payment_method
          ''',
          depArgs,
        );
        for (final dr in depRows) {
          final m = (dr['payment_method'] ?? '').toString().toLowerCase();
          final a = (dr['amt'] as num?)?.toDouble() ?? 0.0;
          if (m == 'transfer') {
            depositedTransfer += a;
          } else {
            depositedCash += a;
          }
        }
      }

      summaries.add(
        SalespersonKpiSummary(
          salesUserId: sId,
          salespersonName: entry.value,
          isLegacyBucket: sId == 0,
          activeSkuCount: activeSkus,
          totalLoadedUnits: loadedUnits,
          totalRemainingUnits: remainingUnits,
          vanValueSelling: vanValueSell,
          vanValueCost: vanValueCost,
          pendingGoodHandoverUnits: pendingGood,
          pendingDamagedHandoverUnits: pendingDmg,
          soldUnits: soldUnits,
          totalSalesAmount: totalSales,
          cashSalesAmount: cashSales,
          transferSalesAmount: transferSales,
          creditSalesAmount: creditSales,
          debtCollectedCash: debtCash,
          debtCollectedTransfer: debtTransfer,
          totalReturnAmount: totalReturnAmt,
          returnCashRefund: retCashRefund,
          depositedCashAmount: depositedCash,
          depositedTransferAmount: depositedTransfer,
          reconciliationDeltaUnits: reconciliationDeltaUnits,
          damagedUnits: damagedUnits,
          lostUnits: lostUnits,
        ),
      );
    }
    return summaries;
  }

  /// Menyusun snapshot terbaru khusus untuk `salesUserId` terkait (muatan van
  /// milik sales tersebut tanpa membocorkan HPP + pelanggan beserta piutang).
  Future<Map<String, dynamic>> buildSnapshotPayload({
    int salesUserId = 0,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    final vanRows = await db.query(
      'sales_van_loads_v2',
      where:
          'sales_user_id = ? AND (loaded_qty > 0 OR remaining_qty > 0)',
      whereArgs: [salesUserId],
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
      if (salesUserId > 0) 'salesUserId': salesUserId,
      'loadItems': loadItems,
      'customers': customersPayload,
      'generatedAt': nowIso,
    };
  }

  static const Set<String> _supportedEventTypes = {
    'customer_upsert',
    'sale_visit',
    'debt_collection',
    'field_return',
    'van_discrepancy',
  };

  Future<
    ({
      bool authorized,
      int salesUserId,
      String salespersonName,
      String deviceId,
      String deviceCode,
      String? rejectCode,
      String? rejectReason,
    })
  >
  _resolveAuthoritativeSalesContextTxn(
    Transaction txn, {
    required Map<String, dynamic> rawEvent,
    required Map<String, dynamic> payload,
  }) async {
    final deviceId =
        (rawEvent['deviceId'] ?? payload['deviceId'] ?? '').toString().trim();
    final claimedSalesId =
        int.tryParse(
          '${rawEvent['salesUserId'] ?? payload['salesUserId'] ?? ''}',
        ) ??
        0;
    final rawName =
        (rawEvent['salespersonName'] ?? 'Sales Lapangan').toString().trim();

    if (deviceId.isNotEmpty) {
      final devRows = await txn.query(
        'sales_devices',
        where: 'device_id = ?',
        whereArgs: [deviceId],
        limit: 1,
      );
      if (devRows.isNotEmpty) {
        final dev = devRows.first;
        final status = (dev['status'] ?? 'active').toString();
        final ownerSalesId = (dev['sales_user_id'] as num).toInt();
        final deviceCode = (dev['device_code'] ?? '').toString();

        if (status != 'active') {
          return (
            authorized: false,
            salesUserId: ownerSalesId,
            salespersonName: rawName,
            deviceId: deviceId,
            deviceCode: deviceCode,
            rejectCode: 'DEVICE_REVOKED',
            rejectReason:
                'Perangkat $deviceId sudah dicabut (status=$status).',
          );
        }

        if (claimedSalesId > 0 && claimedSalesId != ownerSalesId) {
          return (
            authorized: false,
            salesUserId: ownerSalesId,
            salespersonName: rawName,
            deviceId: deviceId,
            deviceCode: deviceCode,
            rejectCode: 'SALES_SPOOF_MISMATCH',
            rejectReason:
                'Perangkat $deviceId milik sales=$ownerSalesId mencoba klaim salesUserId=$claimedSalesId.',
          );
        }

        final userRows = await txn.query(
          'users',
          columns: ['id', 'name', 'role', 'is_active'],
          where: 'id = ?',
          whereArgs: [ownerSalesId],
          limit: 1,
        );
        if (userRows.isEmpty ||
            (userRows.first['role'] ?? '') != AppRoles.sales ||
            ((userRows.first['is_active'] as num?)?.toInt() ?? 0) != 1) {
          return (
            authorized: false,
            salesUserId: ownerSalesId,
            salespersonName: rawName,
            deviceId: deviceId,
            deviceCode: deviceCode,
            rejectCode: 'SALES_USER_INACTIVE',
            rejectReason:
                'Pemilik perangkat $deviceId (user=$ownerSalesId) tidak aktif atau bukan Sales.',
          );
        }

        await txn.update(
          'sales_devices',
          {'last_seen_at': DateTime.now().toIso8601String()},
          where: 'device_id = ?',
          whereArgs: [deviceId],
        );

        final canonicalName =
            (userRows.first['name'] ?? rawName).toString().trim();
        return (
          authorized: true,
          salesUserId: ownerSalesId,
          salespersonName: canonicalName.isNotEmpty ? canonicalName : rawName,
          deviceId: deviceId,
          deviceCode: deviceCode,
          rejectCode: null,
          rejectReason: null,
        );
      }
    }

    // Perangkat tidak terdaftar di sales_devices namun mencoba mengklaim salesUserId:
    // Jangan pernah mempercayai sales_user_id payload tanpa verifikasi kepemilikan perangkat.
    if (claimedSalesId > 0) {
      return (
        authorized: false,
        salesUserId: 0,
        salespersonName: rawName,
        deviceId: deviceId,
        deviceCode: '',
        rejectCode: 'UNVERIFIED_DEVICE_CLAIM',
        rejectReason:
            'Klaim salesUserId=$claimedSalesId ditolak karena perangkat "$deviceId" belum terverifikasi di sales_devices.',
      );
    }

    // Kompatibilitas transisi Fase 1 / Muatan Legacy (sales_user_id = 0)
    return (
      authorized: true,
      salesUserId: 0,
      salespersonName: rawName.isNotEmpty ? rawName : 'Sales Lapangan',
      deviceId: deviceId,
      deviceCode: '',
      rejectCode: null,
      rejectReason: null,
    );
  }

  /// Menerapkan antrean event outbox dari aplikasi Sales secara idempoten ke
  /// tabel `transactions`, `transaction_payments`, `return_orders`,
  /// `cash_flows`, `customer_debts`, `inventory_movements`,
  /// `sales_van_loads_v2`, `sales_van_movements`, `customers`, dan `audit_logs`.
  Future<SalesRelayApplyResult> applyRelayOutboxEvents(
    List<Map<String, dynamic>> events, {
    int userId = 1,
    String userName = 'Admin',
    bool? allowShelfFallbackForShortfall,
  }) async {
    final db = await _dbHelper.database;
    await ensureTables(db);

    var appliedCount = 0;
    var skippedDuplicates = 0;
    var skippedUnknown = 0;
    var skippedUnauthorized = 0;
    var skippedShortfall = 0;
    final rejectedReasons = <String>[];
    final ackIds = <String>[];

    for (final rawEvent in events) {
      final eventId = (rawEvent['eventId'] ?? '').toString().trim();
      final eventType = (rawEvent['eventType'] ?? '').toString().trim();
      final rawPayload = rawEvent['payload'];
      final payload = rawPayload is Map<String, dynamic>
          ? rawPayload
          : (rawPayload is Map
                ? Map<String, dynamic>.from(rawPayload)
                : const <String, dynamic>{});
      if (eventId.isEmpty || eventType.isEmpty) continue;

      if (!_supportedEventTypes.contains(eventType)) {
        skippedUnknown += 1;
        continue;
      }

      try {
        final outcome = await db.transaction((txn) async {
          await ensureTables(txn);
          final already = await txn.query(
            'sales_relay_applied_events',
            where: 'event_id = ?',
            whereArgs: [eventId],
            limit: 1,
          );
          if (already.isNotEmpty) {
            return (
              status: 'duplicate',
              rejectReason: null as String?,
            );
          }

          final ctx = await _resolveAuthoritativeSalesContextTxn(
            txn,
            rawEvent: rawEvent,
            payload: payload,
          );
          if (!ctx.authorized) {
            await txn.insert('audit_logs', {
              'timestamp': DateTime.now().toIso8601String(),
              'user_id': userId,
              'user_name': userName,
              'user_role': 'Admin',
              'action_type': 'tolak_event_sales_ilegal',
              'module': 'sales_relay',
              'object_id': eventId,
              'before_value': '${ctx.deviceId} (${ctx.rejectCode})',
              'after_value': 'REJECTED',
              'details': ctx.rejectReason ?? 'Event sales ditolak',
            });
            return (
              status: 'unauthorized',
              rejectReason: ctx.rejectReason ?? 'Event tidak terotorisasi',
            );
          }

          final resolvedFallback =
              allowShelfFallbackForShortfall ?? (ctx.salesUserId == 0);

          final summary = await _applySingleEventTxn(
            txn,
            eventId: eventId,
            eventType: eventType,
            salesUserId: ctx.salesUserId,
            salespersonName: ctx.salespersonName,
            deviceId: ctx.deviceId,
            deviceCode: ctx.deviceCode,
            payload: payload,
            actorUserId: userId,
            actorName: userName,
            allowShelfFallbackForShortfall: resolvedFallback,
          );

          await txn.insert('sales_relay_applied_events', {
            'event_id': eventId,
            'event_type': eventType,
            'salesperson_name': ctx.salespersonName,
            'sales_user_id': ctx.salesUserId,
            'device_id': ctx.deviceId,
            'summary': summary,
            'applied_at': DateTime.now().toIso8601String(),
          });
          return (status: 'applied', rejectReason: null as String?);
        });

        if (outcome.status == 'applied') {
          appliedCount += 1;
          ackIds.add(eventId);
        } else if (outcome.status == 'duplicate') {
          skippedDuplicates += 1;
          ackIds.add(eventId);
        } else if (outcome.status == 'unauthorized') {
          skippedUnauthorized += 1;
          if (outcome.rejectReason != null) {
            rejectedReasons.add('$eventId: ${outcome.rejectReason}');
          }
        }
      } on _VanStockShortfallException catch (e) {
        skippedShortfall += 1;
        rejectedReasons.add('$eventId: ${e.message}');
      }
    }

    return SalesRelayApplyResult(
      appliedCount: appliedCount,
      skippedDuplicateCount: skippedDuplicates,
      skippedUnknownCount: skippedUnknown,
      skippedUnauthorizedCount: skippedUnauthorized,
      skippedShortfallCount: skippedShortfall,
      rejectedReasons: rejectedReasons,
      ackableEventIds: ackIds,
    );
  }

  Future<String> _applySingleEventTxn(
    Transaction txn, {
    required String eventId,
    required String eventType,
    required int salesUserId,
    required String salespersonName,
    required String deviceId,
    required String deviceCode,
    required Map<String, dynamic> payload,
    required int actorUserId,
    required String actorName,
    required bool allowShelfFallbackForShortfall,
  }) async {
    switch (eventType) {
      case 'customer_upsert':
        final cust = await _upsertMappedCustomerTxn(txn, payload);
        return 'Pelanggan ${cust.name} diperbarui';
      case 'sale_visit':
        return _applySaleVisitTxn(
          txn,
          eventId: eventId,
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          deviceCode: deviceCode,
          payload: payload,
          actorUserId: actorUserId,
          actorName: actorName,
          allowShelfFallbackForShortfall: allowShelfFallbackForShortfall,
        );
      case 'debt_collection':
        return _applyDebtCollectionTxn(
          txn,
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          payload: payload,
          actorUserId: actorUserId,
          actorName: actorName,
        );
      case 'field_return':
        return _applyFieldReturnTxn(
          txn,
          eventId: eventId,
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          payload: payload,
          actorUserId: actorUserId,
          actorName: actorName,
          allowShelfFallbackForShortfall: allowShelfFallbackForShortfall,
        );
      case 'van_discrepancy':
        return _applyVanDiscrepancyEventTxn(
          txn,
          eventId: eventId,
          salesUserId: salesUserId,
          salespersonName: salespersonName,
          payload: payload,
          actorUserId: actorUserId,
          actorName: actorName,
        );
      default:
        throw StateError('Event tidak dikenal ($eventType) tidak diproses.');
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
          await _dbHelper.bumpSyncVersionTxn(txn, customerId: kid);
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

    await _dbHelper.bumpSyncVersionTxn(txn, customerId: resolvedId);
    return (id: resolvedId, name: name, phone: phone);
  }

  Future<double> _resolveHistoricalCostTxn(
    Transaction txn,
    int productId,
    String eventIso,
  ) async {
    final purchaseRows = await txn.rawQuery(
      '''
      SELECT pi.cost_price, pi.conversion_factor
      FROM purchase_items pi
      JOIN purchases p ON pi.purchase_id = p.id
      WHERE pi.product_id = ? AND p.date <= ?
      ORDER BY p.date DESC, pi.id DESC
      LIMIT 1
      ''',
      [productId, eventIso],
    );
    if (purchaseRows.isNotEmpty) {
      final pCost = (purchaseRows.first['cost_price'] as num?)?.toDouble() ?? 0.0;
      final conv =
          (purchaseRows.first['conversion_factor'] as num?)?.toDouble() ?? 1.0;
      if (conv > 0 && pCost > 0) {
        return pCost / conv;
      }
    }
    final prodRows = await txn.query(
      'products',
      columns: ['cost_price'],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    if (prodRows.isEmpty) return 0.0;
    return (prodRows.first['cost_price'] as num?)?.toDouble() ?? 0.0;
  }

  Future<({String sku, double unitCostPrice})> _consumeVanOrShelfStockTxn(
    Transaction txn, {
    required int salesUserId,
    required int localProductId,
    required int qty,
    required String movementType,
    required String vanMovementType,
    required String referenceType,
    required int referenceId,
    required String referenceNumber,
    required String eventIso,
    required int actorUserId,
    required String actorName,
    required String salespersonName,
    required String note,
    required bool allowShelfFallbackForShortfall,
  }) async {
    final prodRows = await txn.query(
      'products',
      columns: ['code', 'name', 'cost_price'],
      where: 'id = ?',
      whereArgs: [localProductId],
      limit: 1,
    );
    final sku = prodRows.isNotEmpty
        ? (prodRows.first['code'] ?? '').toString()
        : '';
    final prodName = prodRows.isNotEmpty
        ? (prodRows.first['name'] ?? '').toString()
        : 'Produk #$localProductId';

    if (salesUserId == 0) {
      await _ensureLegacyOpeningMovementsTxn(
        txn,
        nowIso: eventIso,
        actorUserId: actorUserId,
        actorName: actorName,
      );
    }

    final loadRows = await txn.query(
      'sales_van_loads_v2',
      where: 'sales_user_id = ? AND product_id = ?',
      whereArgs: [salesUserId, localProductId],
      limit: 1,
    );
    final vanRemaining = loadRows.isNotEmpty
        ? (loadRows.first['remaining_qty'] as num).toInt()
        : 0;
    final rawVanCost = loadRows.isNotEmpty
        ? ((loadRows.first['cost_price'] as num?)?.toDouble() ?? 0.0)
        : 0.0;

    if (qty > vanRemaining && !allowShelfFallbackForShortfall) {
      throw _VanStockShortfallException(
        'Saldo van $salespersonName (user=$salesUserId) untuk $prodName tidak cukup (tersedia $vanRemaining, diminta $qty).',
      );
    }

    final coveredByVan = min(qty, vanRemaining);
    final uncoveredByVan = qty - coveredByVan;

    double vanCost = rawVanCost;
    if (coveredByVan > 0 && vanCost <= 0) {
      vanCost = await _resolveHistoricalCostTxn(txn, localProductId, eventIso);
    }

    if (coveredByVan > 0) {
      final nextRemaining = vanRemaining - coveredByVan;
      await txn.update(
        'sales_van_loads_v2',
        {
          'remaining_qty': nextRemaining,
          'updated_at': eventIso,
        },
        where: 'sales_user_id = ? AND product_id = ?',
        whereArgs: [salesUserId, localProductId],
      );

      await _appendVanMovementTxn(
        txn,
        salesUserId: salesUserId,
        salespersonName: salespersonName,
        productId: localProductId,
        productCode: sku,
        productName: prodName,
        movementType: vanMovementType,
        qtyDelta: -coveredByVan,
        balanceAfter: nextRemaining,
        unitCostPrice: vanCost,
        referenceType: referenceType,
        referenceNumber: referenceNumber,
        actorUserId: actorUserId,
        actorName: actorName,
        note: note,
        createdAtIso: eventIso,
      );
    }

    double shelfCost = 0.0;
    if (uncoveredByVan > 0) {
      shelfCost = await _resolveHistoricalCostTxn(txn, localProductId, eventIso);
      await _dbHelper.recordExternalStockMovementTxn(
        txn,
        productId: localProductId,
        movementType: movementType,
        bucket: 'sellable',
        qtyDelta: -uncoveredByVan.toDouble(),
        referenceType: referenceType,
        referenceId: referenceId,
        referenceNumber: referenceNumber,
        userId: salesUserId > 0 ? salesUserId : actorUserId,
        userName: salespersonName,
        note: note,
        enforceNonNegative: !allowShelfFallbackForShortfall,
      );
    }

    final totalCost = (coveredByVan * vanCost) + (uncoveredByVan * shelfCost);
    final unitCost = qty > 0 ? (totalCost / qty) : 0.0;
    return (sku: sku, unitCostPrice: unitCost);
  }

  Future<String> _ensureUniqueInvoiceNumberTxn(
    Transaction txn,
    String candidate,
    String fallbackSuffix,
  ) async {
    final clean = candidate.trim();
    final existing = await txn.query(
      'transactions',
      columns: ['id'],
      where: 'invoice_number = ?',
      whereArgs: [clean],
      limit: 1,
    );
    if (existing.isEmpty) return clean;
    return '$clean-$fallbackSuffix';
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
    required int salesUserId,
    required String salespersonName,
    required String deviceCode,
    required Map<String, dynamic> payload,
    required int actorUserId,
    required String actorName,
    required bool allowShelfFallbackForShortfall,
  }) async {
    final customer = await _upsertMappedCustomerTxn(txn, payload);
    final shortId = eventId.length > 8 ? eventId.substring(0, 8) : eventId;
    final rawInvoice =
        (payload['invoiceNumber'] ?? 'SLS-$shortId').toString().trim();
    final invoiceNumber = await _ensureUniqueInvoiceNumberTxn(
      txn,
      rawInvoice.isNotEmpty ? rawInvoice : 'SLS-$shortId',
      shortId,
    );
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
    final hasGap = (paidAmount + debtAdded - totalAmount).abs() > 0.01;
    final paymentMethod = paidAmount <= 0
        ? 'kasbon'
        : ((debtAdded > 0 || hasGap) ? 'campuran' : channelCode);
    final createdAtStr =
        (payload['createdAt'] ?? DateTime.now().toIso8601String()).toString();
    final rawItems = (payload['items'] as List?) ?? const [];
    final effectiveCashierId = salesUserId > 0 ? salesUserId : actorUserId;
    final terminalLabel =
        deviceCode.isNotEmpty ? 'SALES-$deviceCode' : 'SALES';

    final txId = await txn.insert('transactions', {
      'invoice_number': invoiceNumber,
      'date': createdAtStr,
      'cashier_id': effectiveCashierId,
      'cashier_name': salespersonName,
      'terminal_id': terminalLabel,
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

    if (paidAmount > 0) {
      await txn.insert('transaction_payments', {
        'transaction_id': txId,
        'payment_method': channelCode,
        'amount': paidAmount,
        'tendered_amount': paidAmount,
        'change_amount': 0.0,
        'reference_no': '',
        'created_at': createdAtStr,
      });
    }
    if (debtAdded > 0) {
      await txn.insert('transaction_payments', {
        'transaction_id': txId,
        'payment_method': 'kasbon',
        'amount': debtAdded,
        'tendered_amount': 0.0,
        'change_amount': 0.0,
        'reference_no': '',
        'created_at': createdAtStr,
      });
    }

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
      var itemCode = rawPid;
      var unitCostPrice = 0.0;
      if (localProductId != null) {
        final stockResult = await _consumeVanOrShelfStockTxn(
          txn,
          salesUserId: salesUserId,
          localProductId: localProductId,
          qty: qty,
          movementType: MovementTypes.saleOut,
          vanMovementType: SalesVanMovementTypes.saleOut,
          referenceType: 'sales_relay_sale',
          referenceId: txId,
          referenceNumber: invoiceNumber,
          eventIso: createdAtStr,
          actorUserId: actorUserId,
          actorName: actorName,
          salespersonName: salespersonName,
          note: 'Penjualan Sales Lapangan #$invoiceNumber ($salespersonName)',
          allowShelfFallbackForShortfall: allowShelfFallbackForShortfall,
        );
        if (stockResult.sku.isNotEmpty) {
          itemCode = stockResult.sku;
        }
        unitCostPrice = stockResult.unitCostPrice;
      }

      await txn.insert('transaction_items', {
        'transaction_id': txId,
        'product_id': localProductId ?? 0,
        'product_code': itemCode,
        'product_name': pName,
        'unit_name': (itemMap['unit'] ?? 'Pcs').toString(),
        'conversion_factor': 1.0,
        'qty': qty.toDouble(),
        'unit_price': unitPrice,
        'discount': 0.0,
        'subtotal': subtotal,
        'cost_price': unitCostPrice,
        'is_service': 0,
      });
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
      'user_id': actorUserId,
      'user_name': actorName,
      'user_role': 'Admin',
      'action_type': 'sinkron_penjualan_sales',
      'module': 'sales_relay',
      'object_id': invoiceNumber,
      'before_value': 'sales_user_id=$salesUserId',
      'after_value': 'Total $totalAmount, Bayar $paidAmount, Kasbon $debtAdded',
      'details':
          'Penjualan Sales $invoiceNumber ke ${customer.name} ($salespersonName)',
    });

    return 'Penjualan $invoiceNumber (${customer.name})';
  }

  Future<String> _applyDebtCollectionTxn(
    Transaction txn, {
    required int salesUserId,
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int actorUserId,
    required String actorName,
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
    final effectiveCashierId = salesUserId > 0 ? salesUserId : actorUserId;

    if (amountPaid > 0) {
      final debtRes = await _reduceCustomerDebtFifoTxn(
        txn,
        customerId: customer.id,
        customerName: customer.name,
        amountToReduce: amountPaid,
        paymentMethod: channelCode,
        actorName: salespersonName,
        note: 'Tagihan lapangan #$receiptNumber',
        dateIso: nowIso,
      );

      if (debtRes.unappliedExcess > 0) {
        await _dbHelper.appendExternalCustomerCreditLedgerTxn(
          txn,
          customerId: customer.id,
          customerName: customer.name,
          entryType: CustomerCreditTypes.creditIssued,
          amount: debtRes.unappliedExcess,
          referenceType: 'sales_relay_debt',
          referenceNumber: receiptNumber,
          userId: effectiveCashierId,
          userName: salespersonName,
          note:
              'Kelebihan bayar tagihan kasbon #$receiptNumber oleh $salespersonName',
        );
      }

      await _dbHelper.insertExternalCashFlowTxn(
        txn,
        cashierId: effectiveCashierId,
        type: 'in',
        category: 'Tagihan Kasbon Sales',
        amount: amountPaid,
        paymentMethod: channelCode,
        accountName:
            channelCode == 'tunai' ? 'Kas Sales Lapangan' : 'Rekening Bank',
        sourceType: 'sales_relay_debt',
        sourceId: receiptNumber,
        note:
            'Penagihan kasbon ${customer.name} oleh $salespersonName (#$receiptNumber)',
        cashierName: salespersonName,
      );

      await txn.insert('audit_logs', {
        'timestamp': DateTime.now().toIso8601String(),
        'user_id': actorUserId,
        'user_name': actorName,
        'user_role': 'Admin',
        'action_type': 'tagih_kasbon_sales',
        'module': 'sales_relay',
        'object_id': receiptNumber,
        'before_value': 'sales_user_id=$salesUserId',
        'after_value': 'Bayar $amountPaid ($channelCode)',
        'details':
            'Tagihan kasbon ${customer.name} #$receiptNumber ($salespersonName)',
      });
    }

    return 'Tagihan $receiptNumber (${customer.name}: $amountPaid)';
  }

  Future<String> _ensureUniqueReturnNumberTxn(
    Transaction txn,
    String candidate,
    String fallbackSuffix,
  ) async {
    final clean = candidate.trim();
    final existing = await txn.query(
      'return_orders',
      columns: ['id'],
      where: 'return_number = ?',
      whereArgs: [clean],
      limit: 1,
    );
    if (existing.isEmpty) return clean;
    return '$clean-$fallbackSuffix';
  }

  Future<double> _resolveReturnItemCostTxn(
    Transaction txn, {
    required int salesUserId,
    required int origTrxId,
    required int localProductId,
    required String nowIso,
  }) async {
    if (origTrxId > 0) {
      final origItems = await txn.query(
        'transaction_items',
        columns: ['cost_price', 'conversion_factor'],
        where: 'transaction_id = ? AND product_id = ?',
        whereArgs: [origTrxId, localProductId],
        limit: 1,
      );
      if (origItems.isNotEmpty) {
        final origCost =
            (origItems.first['cost_price'] as num?)?.toDouble() ?? 0.0;
        if (origCost > 0) return origCost;
      }
    }

    final vanRows = await txn.query(
      'sales_van_loads_v2',
      columns: ['cost_price'],
      where: 'sales_user_id = ? AND product_id = ?',
      whereArgs: [salesUserId, localProductId],
      limit: 1,
    );
    if (vanRows.isNotEmpty) {
      final vanCost = (vanRows.first['cost_price'] as num?)?.toDouble() ?? 0.0;
      if (vanCost > 0) return vanCost;
    }

    return _resolveHistoricalCostTxn(txn, localProductId, nowIso);
  }

  Future<String> _applyFieldReturnTxn(
    Transaction txn, {
    required String eventId,
    required int salesUserId,
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int actorUserId,
    required String actorName,
    required bool allowShelfFallbackForShortfall,
  }) async {
    final customer = await _upsertMappedCustomerTxn(txn, payload);
    final shortId = eventId.length > 8 ? eventId.substring(0, 8) : eventId;
    final rawReturnNumber =
        (payload['returnNumber'] ?? 'RTR-$shortId').toString().trim();
    final returnNumber = await _ensureUniqueReturnNumberTxn(
      txn,
      rawReturnNumber.isNotEmpty ? rawReturnNumber : 'RTR-$shortId',
      shortId,
    );
    final rawPid = (payload['productId'] ?? '').toString();
    final productName = (payload['productName'] ?? 'Produk Retur').toString();
    final qty = (payload['qty'] as num?)?.toInt() ?? 0;
    final unitPrice = (payload['unitPrice'] as num?)?.toDouble() ?? 0.0;
    final condition = (payload['condition'] ?? 'layak_jual').toString();
    final settlementModeRaw = (payload['settlementMode'] ?? '').toString();
    final creditAmount = _roundRupiah(
      ((payload['creditAmount'] ?? 0) as num).toDouble(),
    );
    final cashRefund = _roundRupiah(
      ((payload['cashRefundAmount'] ?? 0) as num).toDouble(),
    );
    final reason = (payload['reason'] ?? '').toString().trim();
    final nowIso =
        (payload['returnedAt'] ?? DateTime.now().toIso8601String()).toString();
    final rawOrigInvoice =
        (payload['originalInvoiceNumber'] ?? '').toString().trim();
    final rawExchangeItems = (payload['exchangeItems'] as List?) ?? const [];
    final effectiveCashierId = salesUserId > 0 ? salesUserId : actorUserId;

    int origTrxId = 0;
    String origInvoiceNumber =
        rawOrigInvoice.isNotEmpty ? rawOrigInvoice : 'SALES-LAPANGAN';
    if (rawOrigInvoice.isNotEmpty) {
      final trxRows = await txn.query(
        'transactions',
        columns: ['id', 'invoice_number'],
        where: 'invoice_number = ?',
        whereArgs: [rawOrigInvoice],
        limit: 1,
      );
      if (trxRows.isNotEmpty) {
        origTrxId = (trxRows.first['id'] as num).toInt();
        origInvoiceNumber = trxRows.first['invoice_number'].toString();
      }
    }

    final localProductId = await _resolveLocalProductIdTxn(
      txn,
      rawPid,
      productName,
    );
    var itemSku = rawPid;
    var itemCostPrice = 0.0;
    var itemUnit = 'Pcs';
    var itemSellPrice = unitPrice;
    if (localProductId != null) {
      final prodRows = await txn.query(
        'products',
        columns: ['code', 'base_unit', 'selling_price'],
        where: 'id = ?',
        whereArgs: [localProductId],
        limit: 1,
      );
      if (prodRows.isNotEmpty) {
        final code = (prodRows.first['code'] ?? '').toString();
        if (code.isNotEmpty) itemSku = code;
        itemUnit = (prodRows.first['base_unit'] ?? 'Pcs').toString();
        if (itemSellPrice <= 0) {
          itemSellPrice =
              (prodRows.first['selling_price'] as num?)?.toDouble() ?? 0.0;
        }
      }
      itemCostPrice = await _resolveReturnItemCostTxn(
        txn,
        salesUserId: salesUserId,
        origTrxId: origTrxId,
        localProductId: localProductId,
        nowIso: nowIso,
      );
    }

    final isExchangeWithItems = rawExchangeItems.isNotEmpty;
    final isExchangeMode =
        settlementModeRaw == 'tukar_barang' || isExchangeWithItems;
    final totalReturnValue = _roundRupiah(
      ((payload['totalReturnValue'] ?? (qty * unitPrice)) as num).toDouble(),
    );

    final parsedExchangeLines = <Map<String, dynamic>>[];
    double computedExchangeTotal = 0.0;
    if (isExchangeWithItems) {
      for (final rawEx in rawExchangeItems.whereType<Map>()) {
        final exMap = Map<String, dynamic>.from(rawEx);
        final exQty = (exMap['qty'] as num?)?.toInt() ?? 0;
        if (exQty <= 0) continue;
        final exRawPid = (exMap['productId'] ?? '').toString();
        final exName = (exMap['productName'] ?? 'Produk Pengganti').toString();
        final exUnit = (exMap['unit'] ?? 'Pcs').toString();
        final exUnitPrice = (exMap['unitPrice'] as num?)?.toDouble() ?? 0.0;
        final exSubtotal = _roundRupiah(
          (exMap['subtotal'] as num?)?.toDouble() ?? (exQty * exUnitPrice),
        );
        final exLocalPid = await _resolveLocalProductIdTxn(
          txn,
          exRawPid,
          exName,
        );
        parsedExchangeLines.add({
          'localProductId': exLocalPid,
          'rawPid': exRawPid,
          'name': exName,
          'unit': exUnit,
          'qty': exQty,
          'unitPrice': exUnitPrice,
          'subtotal': exSubtotal,
        });
        computedExchangeTotal += exSubtotal;
      }
    }

    final double totalRefund;
    final String refundMethod;
    if (isExchangeMode) {
      refundMethod = RefundMethods.tukarBarang;
      totalRefund = isExchangeWithItems
          ? totalReturnValue
          : _roundRupiah(creditAmount + cashRefund);
    } else {
      totalRefund = _roundRupiah(creditAmount + cashRefund);
      refundMethod = creditAmount > 0
          ? RefundMethods.potongPiutang
          : RefundMethods.tunai;
    }
    final double exchangeTotal =
        isExchangeWithItems ? _roundRupiah(computedExchangeTotal) : 0.0;
    final double differenceAmount = isExchangeWithItems
        ? _roundRupiah(exchangeTotal - totalRefund)
        : 0.0;

    final isGood = condition == 'layak_jual';
    final retCondition = isGood ? ReturnConditions.baik : ReturnConditions.rusak;
    final stockTreatment = isGood
        ? StockTreatments.restockSellable
        : StockTreatments.damaged;

    final retId = await txn.insert('return_orders', {
      'return_number': returnNumber,
      'transaction_id': origTrxId,
      'invoice_number': origInvoiceNumber,
      'date': nowIso,
      'cashier_id': effectiveCashierId,
      'cashier_name': salespersonName,
      'customer_id': customer.id,
      'customer_name': customer.name,
      'total_refund': totalRefund,
      'refund_method': refundMethod,
      'reason': reason,
      'note': 'Retur Sales Lapangan ($condition): $reason'.trim(),
      'status': 'completed',
      'exchange_total': exchangeTotal,
      'difference_amount': differenceAmount,
      'difference_payment_method': '',
      'idempotency_key': 'relay:$eventId',
      'source_channel': 'sales_field',
    });

    final itemRefundPrice =
        (totalRefund > 0 && qty > 0) ? (totalRefund / qty) : 0.0;
    await txn.insert('return_items', {
      'return_order_id': retId,
      'product_id': localProductId ?? 0,
      'sku': itemSku,
      'product_name': productName,
      'unit_name': itemUnit,
      'conversion_factor': 1.0,
      'purchased_qty': qty.toDouble(),
      'previously_returned_qty': 0.0,
      'return_qty': qty.toDouble(),
      'refund_price': itemRefundPrice,
      'cost_price': itemCostPrice,
      'subtotal': totalRefund,
      'condition': retCondition,
      'stock_treatment': stockTreatment,
    });

    // Mutasi stok gudang terjadi TEPAT 1X di sini (serah-terima fisik nanti
    // hanya mengkonfirmasi checklist tanpa menambah stok lagi).
    if (localProductId != null && qty > 0) {
      await _dbHelper.recordExternalStockMovementTxn(
        txn,
        productId: localProductId,
        movementType: isGood ? MovementTypes.returnIn : MovementTypes.damagedIn,
        bucket: isGood ? 'sellable' : 'damaged',
        qtyDelta: qty.toDouble(),
        referenceType: 'return_order',
        referenceId: retId,
        referenceNumber: returnNumber,
        userId: effectiveCashierId,
        userName: salespersonName,
        note:
            'Retur lapangan ($condition) dari ${customer.name} #$returnNumber',
        enforceNonNegative: false,
      );

      // Catat kewajiban serah-terima fisik retur di sales_van_loads_v2 milik sales
      final existingVan = await txn.query(
        'sales_van_loads_v2',
        where: 'sales_user_id = ? AND product_id = ?',
        whereArgs: [salesUserId, localProductId],
        limit: 1,
      );
      if (existingVan.isNotEmpty) {
        final col = isGood
            ? 'returned_good_pending_qty'
            : 'returned_damaged_pending_qty';
        final prevPend = (existingVan.first[col] as num?)?.toInt() ?? 0;
        await txn.update(
          'sales_van_loads_v2',
          {
            col: prevPend + qty,
            'updated_at': nowIso,
          },
          where: 'sales_user_id = ? AND product_id = ?',
          whereArgs: [salesUserId, localProductId],
        );
      } else {
        await txn.insert('sales_van_loads_v2', {
          'sales_user_id': salesUserId,
          'salesperson_name': salespersonName,
          'product_id': localProductId,
          'product_code': itemSku,
          'product_name': productName,
          'unit': itemUnit,
          'price': itemSellPrice,
          'cost_price': itemCostPrice,
          'loaded_qty': 0,
          'remaining_qty': 0,
          'returned_good_pending_qty': isGood ? qty : 0,
          'returned_damaged_pending_qty': isGood ? 0 : qty,
          'updated_at': nowIso,
        });
      }
    }

    if (isExchangeWithItems) {
      for (final ex in parsedExchangeLines) {
        final exLocalPid = ex['localProductId'] as int?;
        final exQty = ex['qty'] as int;
        var exSku = ex['rawPid'] as String;
        var exCost = 0.0;
        if (exLocalPid != null) {
          final consumed = await _consumeVanOrShelfStockTxn(
            txn,
            salesUserId: salesUserId,
            localProductId: exLocalPid,
            qty: exQty,
            movementType: MovementTypes.exchangeOut,
            vanMovementType: SalesVanMovementTypes.exchangeOut,
            referenceType: 'return_order',
            referenceId: retId,
            referenceNumber: returnNumber,
            eventIso: nowIso,
            actorUserId: actorUserId,
            actorName: actorName,
            salespersonName: salespersonName,
            note:
                'Tukar Barang Keluar Retur Sales #$returnNumber ($exQty ${ex['unit']})',
            allowShelfFallbackForShortfall: allowShelfFallbackForShortfall,
          );
          if (consumed.sku.isNotEmpty) exSku = consumed.sku;
          exCost = consumed.unitCostPrice;
        }
        await txn.insert('return_exchange_items', {
          'return_order_id': retId,
          'product_id': exLocalPid ?? 0,
          'sku': exSku,
          'product_name': ex['name'],
          'unit_name': ex['unit'],
          'conversion_factor': 1.0,
          'qty': exQty.toDouble(),
          'unit_price': ex['unitPrice'],
          'cost_price': exCost,
          'subtotal': ex['subtotal'],
        });
      }

      if (differenceAmount.abs() <= 0.01) {
        await txn.insert('return_settlements', {
          'return_order_id': retId,
          'settlement_type': 'tukar_sama',
          'direction': 'none',
          'method': RefundMethods.tukarBarang,
          'amount': 0.0,
          'customer_id': customer.id,
          'note': 'Tukar barang lapangan setara (#$returnNumber)',
          'created_at': nowIso,
        });
      }
    } else if (isExchangeMode && totalRefund <= 0) {
      await txn.insert('return_settlements', {
        'return_order_id': retId,
        'settlement_type': 'nota_retur_sales',
        'direction': 'none',
        'method': RefundMethods.tukarBarang,
        'amount': 0.0,
        'customer_id': customer.id,
        'note': 'Nota retur lapangan tanpa refund moneter (#$returnNumber)',
        'created_at': nowIso,
      });
    }

    if (creditAmount > 0) {
      final debtRes = await _reduceCustomerDebtFifoTxn(
        txn,
        customerId: customer.id,
        customerName: customer.name,
        amountToReduce: creditAmount,
        paymentMethod: 'potong_retur',
        actorName: salespersonName,
        note: 'Potong kasbon dari retur #$returnNumber ($productName x$qty)',
        dateIso: nowIso,
      );

      for (final alloc in debtRes.allocations) {
        await txn.insert('return_settlements', {
          'return_order_id': retId,
          'settlement_type': 'potong_piutang',
          'direction': 'debt_offset',
          'method': RefundMethods.potongPiutang,
          'amount': alloc.appliedAmount,
          'account_name': 'Buku Piutang Kasbon',
          'reference_number': alloc.invoiceNumber,
          'customer_id': customer.id,
          'note': 'Potong piutang Nota #${alloc.invoiceNumber} ($returnNumber)',
          'created_at': nowIso,
        });
      }

      if (debtRes.unappliedExcess > 0) {
        await _dbHelper.appendExternalCustomerCreditLedgerTxn(
          txn,
          customerId: customer.id,
          customerName: customer.name,
          entryType: CustomerCreditTypes.creditIssued,
          amount: debtRes.unappliedExcess,
          referenceType: 'return_order',
          referenceId: retId,
          referenceNumber: returnNumber,
          userId: effectiveCashierId,
          userName: salespersonName,
          note: 'Kelebihan potong piutang retur #$returnNumber -> Saldo Kredit',
        );
        await txn.insert('return_settlements', {
          'return_order_id': retId,
          'settlement_type': 'saldo_kredit',
          'direction': 'credit_issued',
          'method': RefundMethods.saldoKredit,
          'amount': debtRes.unappliedExcess,
          'account_name': 'Saldo Kredit Pelanggan',
          'customer_id': customer.id,
          'note': 'Sisa potongan retur masuk Saldo Kredit pelanggan',
          'created_at': nowIso,
        });
      }
    }

    if (cashRefund > 0) {
      final cfId = await _dbHelper.insertExternalCashFlowTxn(
        txn,
        cashierId: effectiveCashierId,
        type: 'out',
        category: 'Refund Retur Sales Lapangan',
        amount: cashRefund,
        paymentMethod: 'tunai',
        accountName: 'Kas Sales Lapangan',
        sourceType: 'retur',
        sourceId: returnNumber,
        note:
            'Refund tunai retur ${customer.name} oleh $salespersonName (#$returnNumber)',
        cashierName: salespersonName,
      );
      await txn.insert('return_settlements', {
        'return_order_id': retId,
        'settlement_type': 'refund_tunai',
        'direction': 'out_to_customer',
        'method': RefundMethods.tunai,
        'amount': cashRefund,
        'account_name': 'Kas Sales Lapangan',
        'customer_id': customer.id,
        'cash_flow_id': cfId,
        'note': 'Refund tunai retur lapangan #$returnNumber',
        'created_at': nowIso,
      });
    }

    if (origTrxId > 0) {
      final origItems = await txn.query(
        'transaction_items',
        where: 'transaction_id = ?',
        whereArgs: [origTrxId],
      );
      final purchasedMap = <int, double>{};
      for (final oi in origItems) {
        final pid = (oi['product_id'] as num?)?.toInt() ?? 0;
        purchasedMap[pid] =
            (purchasedMap[pid] ?? 0.0) + ((oi['qty'] as num).toDouble());
      }
      final retRows = await txn.rawQuery(
        '''
        SELECT ri.product_id, SUM(ri.return_qty) as total_ret
        FROM return_items ri
        JOIN return_orders ro ON ri.return_order_id = ro.id
        WHERE ro.transaction_id = ? AND COALESCE(ro.status, 'completed') != 'voided'
        GROUP BY ri.product_id
        ''',
        [origTrxId],
      );
      final retMap = <int, double>{
        for (final r in retRows)
          (r['product_id'] as num).toInt():
              (r['total_ret'] as num?)?.toDouble() ?? 0.0,
      };
      var allReturned = purchasedMap.isNotEmpty;
      for (final entry in purchasedMap.entries) {
        if ((retMap[entry.key] ?? 0.0) + 0.0001 < entry.value) {
          allReturned = false;
          break;
        }
      }
      await txn.update(
        'transactions',
        {'status': allReturned ? 'returned' : 'partial_return'},
        where: 'id = ?',
        whereArgs: [origTrxId],
      );
    }

    await txn.insert('audit_logs', {
      'timestamp': DateTime.now().toIso8601String(),
      'user_id': actorUserId,
      'user_name': actorName,
      'user_role': 'Admin',
      'action_type': 'retur_lapangan_sales',
      'module': 'sales_relay',
      'object_id': returnNumber,
      'before_value': 'sales_user_id=$salesUserId',
      'after_value':
          'Refund $totalRefund, Exchange $exchangeTotal ($stockTreatment)',
      'details':
          'Retur Sales $returnNumber dari ${customer.name} ($productName x$qty, $condition)',
    });

    return 'Retur $returnNumber ($productName x$qty, $condition)';
  }

  Future<String> _applyVanDiscrepancyEventTxn(
    Transaction txn, {
    required String eventId,
    required int salesUserId,
    required String salespersonName,
    required Map<String, dynamic> payload,
    required int actorUserId,
    required String actorName,
  }) async {
    final rawPid = (payload['productId'] ?? '').toString();
    final productName = (payload['productName'] ?? '').toString();
    final qty = (payload['qty'] as num?)?.toInt() ?? 0;
    if (qty <= 0) {
      throw ArgumentError('Qty van_discrepancy harus > 0.');
    }
    final typeRaw = (payload['discrepancyType'] ?? payload['type'] ?? 'damaged')
        .toString()
        .toLowerCase();
    final discType = typeRaw == 'lost' || typeRaw == 'hilang'
        ? VanDiscrepancyType.lost
        : VanDiscrepancyType.damaged;
    final moveToDamaged = payload['moveToDamagedBucket'] != false;
    final note = (payload['note'] ?? '').toString().trim();
    final nowIso =
        (payload['reportedAt'] ?? DateTime.now().toIso8601String()).toString();

    final localProductId =
        await _resolveLocalProductIdTxn(txn, rawPid, productName);
    if (localProductId == null) {
      throw StateError('Produk $rawPid/$productName tidak ditemukan.');
    }
    final vanRows = await txn.query(
      'sales_van_loads_v2',
      where: 'sales_user_id = ? AND product_id = ?',
      whereArgs: [salesUserId, localProductId],
      limit: 1,
    );
    final vanRow = vanRows.isNotEmpty ? SalesVanLoadRow.fromMap(vanRows.first) : null;
    final remaining = vanRow?.remainingQty ?? 0;
    if (remaining < qty) {
      throw _VanStockShortfallException(
        'Saldo van $salespersonName tidak mencukupi untuk selisih ${vanRow?.productName ?? productName} (tersedia $remaining, dilaporkan $qty).',
      );
    }

    final nextRemaining = remaining - qty;
    await txn.update(
      'sales_van_loads_v2',
      {
        'remaining_qty': nextRemaining,
        'updated_at': nowIso,
      },
      where: 'sales_user_id = ? AND product_id = ?',
      whereArgs: [salesUserId, localProductId],
    );

    final refNo = 'VDS-${eventId.length > 8 ? eventId.substring(0, 8) : eventId}';
    await _appendVanMovementTxn(
      txn,
      salesUserId: salesUserId,
      salespersonName: salespersonName,
      productId: localProductId,
      productCode: vanRow!.productCode,
      productName: vanRow.productName,
      movementType: discType.movementType,
      qtyDelta: -qty,
      balanceAfter: nextRemaining,
      unitCostPrice: vanRow.costPrice,
      referenceType: 'sales_van_writeoff',
      referenceNumber: refNo,
      actorUserId: actorUserId,
      actorName: actorName,
      note: note.isNotEmpty ? note : '${discType.label} (outbox)',
      createdAtIso: nowIso,
    );

    if (discType == VanDiscrepancyType.damaged && moveToDamaged) {
      await _dbHelper.recordExternalStockMovementTxn(
        txn,
        productId: localProductId,
        movementType: MovementTypes.damagedIn,
        bucket: 'damaged',
        qtyDelta: qty.toDouble(),
        referenceType: 'sales_van_writeoff',
        referenceNumber: refNo,
        userId: salesUserId > 0 ? salesUserId : actorUserId,
        userName: salespersonName,
        note: 'Barang rusak perjalanan dari $salespersonName [$refNo]',
        enforceNonNegative: false,
      );
    }

    await txn.insert('audit_logs', {
      'timestamp': nowIso,
      'user_id': actorUserId,
      'user_name': actorName,
      'user_role': 'Admin',
      'action_type': discType == VanDiscrepancyType.damaged
          ? 'barang_rusak_van_sales'
          : 'barang_hilang_van_sales',
      'module': 'sales_relay',
      'object_id': refNo,
      'before_value': 'remaining=$remaining',
      'after_value': 'remaining=$nextRemaining',
      'details':
          '${discType.label} ($salespersonName): ${vanRow.productName} x$qty [$refNo]',
    });

    return '${discType.label}: ${vanRow.productName} x$qty ($salespersonName)';
  }

  Future<
    ({
      List<({int debtId, String invoiceNumber, double appliedAmount})>
      allocations,
      double unappliedExcess,
    })
  >
  _reduceCustomerDebtFifoTxn(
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
    final allocations =
        <({int debtId, String invoiceNumber, double appliedAmount})>[];
    if (remaining <= 0) {
      return (allocations: allocations, unappliedExcess: 0.0);
    }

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
      final debtInv = (d['invoice_number'] ?? '').toString();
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

      allocations.add((
        debtId: debtId,
        invoiceNumber: debtInv,
        appliedAmount: applyAmt,
      ));
    }

    return (allocations: allocations, unappliedExcess: remaining);
  }
}

class _VanStockShortfallException implements Exception {
  final String message;
  const _VanStockShortfallException(this.message);
  @override
  String toString() => message;
}
