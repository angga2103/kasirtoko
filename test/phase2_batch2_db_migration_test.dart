import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/utils/security_helper.dart';

Future<void> _deleteDbArtifacts(String dbPath, String backupName) async {
  final dir = p.dirname(dbPath);
  for (final target in [
    dbPath,
    '$dbPath-wal',
    '$dbPath-shm',
    p.join(dir, backupName),
    '${p.join(dir, backupName)}-wal',
    '${p.join(dir, backupName)}-shm',
  ]) {
    final f = File(target);
    if (await f.exists()) {
      await f.delete();
    }
  }
}

Future<void> _seedLegacyV11Database(String dbPath, {bool includeSalesPolicy = false}) async {
  final v11 = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 11,
      singleInstance: false,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE users (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            username TEXT,
            password_hash TEXT NOT NULL DEFAULT '',
            password_salt TEXT NOT NULL DEFAULT '',
            pin TEXT NOT NULL DEFAULT '',
            pin_hash TEXT NOT NULL DEFAULT '',
            pin_salt TEXT NOT NULL DEFAULT '',
            hash_version TEXT NOT NULL DEFAULT '${SecurityHelper.hashVersionV2Pbkdf2}',
            pin_lookup_hash TEXT NOT NULL DEFAULT '',
            failed_pin_count INTEGER NOT NULL DEFAULT 0,
            pin_locked_until TEXT,
            role TEXT NOT NULL,
            phone TEXT NOT NULL DEFAULT '',
            photo_path TEXT,
            permissions_json TEXT NOT NULL DEFAULT '',
            is_active INTEGER NOT NULL DEFAULT 1
          )
        ''');

        await db.execute('''
          CREATE TABLE products (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            category TEXT NOT NULL,
            barcode TEXT,
            is_service INTEGER NOT NULL DEFAULT 0,
            track_stock INTEGER NOT NULL DEFAULT 1,
            base_unit TEXT NOT NULL,
            cost_price REAL NOT NULL,
            selling_price REAL NOT NULL,
            stock REAL NOT NULL,
            quarantine_stock REAL NOT NULL DEFAULT 0.0,
            damaged_stock REAL NOT NULL DEFAULT 0.0,
            min_stock_alert REAL NOT NULL,
            image_path TEXT,
            is_active INTEGER NOT NULL DEFAULT 1,
            brand TEXT NOT NULL DEFAULT '',
            model TEXT NOT NULL DEFAULT '',
            condition_type TEXT NOT NULL DEFAULT 'baru',
            imei_or_sn TEXT NOT NULL DEFAULT '',
            warranty_info TEXT NOT NULL DEFAULT '',
            description TEXT NOT NULL DEFAULT ''
          )
        ''');

        await db.execute('''
          CREATE TABLE customers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            phone TEXT NOT NULL DEFAULT '',
            address TEXT NOT NULL DEFAULT '',
            email TEXT NOT NULL DEFAULT '',
            notes TEXT NOT NULL DEFAULT '',
            points INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE shifts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            start_time TEXT NOT NULL,
            end_time TEXT,
            starting_cash REAL NOT NULL,
            total_sales_cash REAL NOT NULL DEFAULT 0.0,
            total_sales_qris REAL NOT NULL DEFAULT 0.0,
            total_sales_transfer REAL NOT NULL DEFAULT 0.0,
            total_sales_kasbon REAL NOT NULL DEFAULT 0.0,
            total_sales_credit REAL NOT NULL DEFAULT 0.0,
            total_cash_in REAL NOT NULL DEFAULT 0.0,
            total_cash_out REAL NOT NULL DEFAULT 0.0,
            total_return_cash REAL NOT NULL DEFAULT 0.0,
            actual_cash REAL,
            difference REAL,
            status TEXT NOT NULL DEFAULT 'open',
            note TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE transactions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_number TEXT NOT NULL UNIQUE,
            date TEXT NOT NULL,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            customer_id INTEGER,
            shift_id INTEGER,
            customer_name TEXT NOT NULL,
            customer_phone TEXT,
            subtotal REAL NOT NULL,
            discount_total REAL NOT NULL,
            tax_amount REAL NOT NULL DEFAULT 0.0,
            promo_name TEXT NOT NULL DEFAULT '',
            grand_total REAL NOT NULL,
            payment_method TEXT NOT NULL,
            credit_used REAL NOT NULL DEFAULT 0.0,
            amount_paid REAL NOT NULL,
            change_amount REAL NOT NULL,
            status TEXT NOT NULL,
            qr_code_payload TEXT NOT NULL,
            note TEXT,
            printer_snapshot_json TEXT NOT NULL DEFAULT '',
            terminal_id TEXT NOT NULL DEFAULT 'ADMIN',
            cash_register_id INTEGER DEFAULT 1,
            idempotency_key TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE transaction_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            transaction_id INTEGER NOT NULL,
            product_id INTEGER NOT NULL,
            product_code TEXT NOT NULL,
            product_name TEXT NOT NULL,
            unit_name TEXT NOT NULL,
            conversion_factor REAL NOT NULL DEFAULT 1.0,
            qty REAL NOT NULL,
            unit_price REAL NOT NULL,
            discount REAL NOT NULL DEFAULT 0.0,
            subtotal REAL NOT NULL,
            cost_price REAL NOT NULL DEFAULT 0.0,
            is_service INTEGER NOT NULL DEFAULT 0
          )
        ''');

        await db.execute('''
          CREATE TABLE customer_debts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            customer_id INTEGER,
            customer_name TEXT NOT NULL,
            customer_phone TEXT,
            invoice_number TEXT NOT NULL,
            total_debt REAL NOT NULL,
            paid_debt REAL NOT NULL DEFAULT 0.0,
            transaction_date TEXT NOT NULL,
            due_date TEXT NOT NULL,
            last_payment_date TEXT,
            note TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE return_orders (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            return_number TEXT NOT NULL UNIQUE,
            transaction_id INTEGER NOT NULL,
            invoice_number TEXT NOT NULL,
            date TEXT NOT NULL,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            customer_id INTEGER,
            customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum',
            total_refund REAL NOT NULL,
            refund_method TEXT NOT NULL,
            reason TEXT NOT NULL DEFAULT '',
            note TEXT,
            status TEXT NOT NULL DEFAULT 'completed',
            exchange_total REAL NOT NULL DEFAULT 0.0,
            difference_amount REAL NOT NULL DEFAULT 0.0,
            difference_payment_method TEXT NOT NULL DEFAULT '',
            idempotency_key TEXT,
            voided_at TEXT,
            voided_by INTEGER,
            voided_by_name TEXT NOT NULL DEFAULT '',
            void_reason TEXT NOT NULL DEFAULT '',
            source_channel TEXT NOT NULL DEFAULT 'pos',
            external_event_id TEXT
          )
        ''');

        await db.execute('''
          CREATE TABLE return_items (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            return_order_id INTEGER NOT NULL,
            product_id INTEGER NOT NULL,
            sku TEXT NOT NULL DEFAULT '',
            product_name TEXT NOT NULL,
            unit_name TEXT NOT NULL,
            conversion_factor REAL NOT NULL DEFAULT 1.0,
            purchased_qty REAL NOT NULL DEFAULT 0.0,
            previously_returned_qty REAL NOT NULL DEFAULT 0.0,
            return_qty REAL NOT NULL,
            refund_price REAL NOT NULL,
            cost_price REAL NOT NULL DEFAULT 0.0,
            subtotal REAL NOT NULL,
            condition TEXT NOT NULL,
            stock_treatment TEXT NOT NULL DEFAULT 'restock_sellable'
          )
        ''');

        await db.execute('''
          CREATE TABLE return_settlements (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            return_order_id INTEGER NOT NULL,
            settlement_type TEXT NOT NULL,
            direction TEXT NOT NULL,
            method TEXT NOT NULL,
            amount REAL NOT NULL,
            account_name TEXT NOT NULL DEFAULT '',
            reference_number TEXT NOT NULL DEFAULT '',
            shift_id INTEGER,
            settlement_shift_id INTEGER,
            settlement_cash_register_id INTEGER DEFAULT 1,
            customer_id INTEGER,
            cash_flow_id INTEGER,
            note TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE cash_flows (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            shift_id INTEGER,
            type TEXT NOT NULL,
            category TEXT NOT NULL,
            amount REAL NOT NULL,
            payment_method TEXT NOT NULL DEFAULT 'tunai',
            account_name TEXT NOT NULL DEFAULT 'Laci Kasir',
            source_type TEXT NOT NULL DEFAULT 'manual',
            source_id TEXT NOT NULL DEFAULT '',
            is_internal_transfer INTEGER NOT NULL DEFAULT 0,
            note TEXT,
            date TEXT NOT NULL,
            cashier_name TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE store_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE session_policies (
            role TEXT PRIMARY KEY,
            max_active_sessions INTEGER NOT NULL,
            updated_at TEXT NOT NULL,
            updated_by TEXT NOT NULL DEFAULT 'Sistem'
          )
        ''');

        await db.execute('''
          CREATE TABLE cash_registers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            register_code TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            is_active INTEGER NOT NULL DEFAULT 1
          )
        ''');

        await db.execute('''
          CREATE TABLE paired_terminals (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            terminal_id TEXT NOT NULL UNIQUE,
            terminal_name TEXT NOT NULL,
            device_model TEXT NOT NULL DEFAULT '',
            device_secret_hash TEXT NOT NULL,
            device_token_hash TEXT NOT NULL,
            assigned_register_id INTEGER,
            allow_open_cash_drawer INTEGER NOT NULL DEFAULT 0,
            is_revoked INTEGER NOT NULL DEFAULT 0,
            paired_at TEXT NOT NULL,
            last_seen_at TEXT,
            FOREIGN KEY (assigned_register_id) REFERENCES cash_registers (id) ON DELETE SET NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE sales_van_loads (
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

        await db.execute('''
          CREATE TABLE sales_relay_applied_events (
            event_id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            salesperson_name TEXT NOT NULL,
            summary TEXT NOT NULL DEFAULT '',
            applied_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE sales_customer_map (
            sales_customer_uuid TEXT PRIMARY KEY,
            kasirtoko_customer_id INTEGER NOT NULL,
            latitude REAL,
            longitude REAL,
            location_notes TEXT NOT NULL DEFAULT '',
            updated_at TEXT NOT NULL
          )
        ''');

        final salt = SecurityHelper.generateSalt();
        final cred = await SecurityHelper.hashSecretV2('1234', salt: salt);
        await db.insert('users', {
          'name': 'Owner Toko',
          'username': 'owner',
          'password_hash': cred.hash,
          'password_salt': cred.salt,
          'pin_hash': cred.hash,
          'pin_salt': cred.salt,
          'role': AppRoles.owner,
          'is_active': 1,
        });
        await db.insert('users', {
          'name': 'Budi Sales',
          'username': 'budi_sales',
          'password_hash': cred.hash,
          'password_salt': cred.salt,
          'pin_hash': cred.hash,
          'pin_salt': cred.salt,
          'role': AppRoles.sales,
          'is_active': 1,
        });

        await db.insert('products', {
          'code': 'SKU-01',
          'name': 'Beras 5kg',
          'category': 'Sembako',
          'base_unit': 'Sak',
          'cost_price': 60000.0,
          'selling_price': 75000.0,
          'stock': 10.0,
          'min_stock_alert': 2.0,
        });
        await db.insert('products', {
          'code': 'SKU-02',
          'name': 'Minyak 2L',
          'category': 'Sembako',
          'base_unit': 'Botol',
          'cost_price': 28000.0,
          'selling_price': 35000.0,
          'stock': 50.0,
          'min_stock_alert': 5.0,
        });

        final custId = await db.insert('customers', {
          'name': 'Warung Berkah',
          'phone': '08123456789',
          'address': 'Jl. Pasar No. 1',
          'created_at': '2026-11-01T08:00:00.000',
        });

        await db.insert('sales_customer_map', {
          'sales_customer_uuid': 'cust-uuid-001',
          'kasirtoko_customer_id': custId,
          'latitude': -6.2,
          'longitude': 106.8,
          'location_notes': 'Dekat pos',
          'updated_at': '2026-12-01T09:00:00.000',
        });

        await db.insert('cash_registers', {
          'register_code': 'REG-MAIN',
          'name': 'Kasir Utama',
          'is_active': 1,
        });
        await db.insert('paired_terminals', {
          'terminal_id': 'TERM-1',
          'terminal_name': 'HP Kasir 1',
          'device_secret_hash': 'sec-hash',
          'device_token_hash': 'tok-hash',
          'assigned_register_id': 1,
          'paired_at': '2026-11-15T08:00:00.000',
        });

        final shiftId = await db.insert('shifts', {
          'cashier_id': 1,
          'cashier_name': 'Owner Toko',
          'start_time': '2026-12-01T08:00:00.000',
          'end_time': '2026-12-01T17:00:00.000',
          'starting_cash': 200000.0,
          'total_sales_cash': 150000.0,
          'actual_cash': 350000.0,
          'difference': 0.0,
          'status': 'closed',
        });

        final txId = await db.insert('transactions', {
          'invoice_number': 'SLS-INV-1001',
          'date': '2026-12-01T10:30:00.000',
          'cashier_id': 2,
          'cashier_name': 'Budi Sales',
          'customer_id': custId,
          'customer_name': 'Warung Berkah',
          'subtotal': 150000.0,
          'discount_total': 0.0,
          'grand_total': 150000.0,
          'payment_method': 'kasbon',
          'amount_paid': 0.0,
          'change_amount': 0.0,
          'status': 'completed',
          'qr_code_payload': 'SLS-INV-1001',
        });
        // Historical COGS intentionally distinct from current products.cost_price (60000)
        await db.insert('transaction_items', {
          'transaction_id': txId,
          'product_id': 1,
          'product_code': 'SKU-01',
          'product_name': 'Beras 5kg',
          'unit_name': 'Sak',
          'qty': 2.0,
          'unit_price': 75000.0,
          'subtotal': 150000.0,
          'cost_price': 55000.0,
        });

        await db.insert('customer_debts', {
          'customer_id': custId,
          'customer_name': 'Warung Berkah',
          'invoice_number': 'SLS-INV-1001',
          'total_debt': 150000.0,
          'paid_debt': 50000.0,
          'transaction_date': '2026-12-01T10:30:00.000',
          'due_date': '2026-12-15T10:30:00.000',
        });

        final retId = await db.insert('return_orders', {
          'return_number': 'RTR-LEGACY-1',
          'transaction_id': txId,
          'invoice_number': 'SLS-INV-1001',
          'date': '2026-12-02T11:00:00.000',
          'cashier_id': 2,
          'cashier_name': 'Budi Sales',
          'customer_id': custId,
          'customer_name': 'Warung Berkah',
          'total_refund': 75000.0,
          'refund_method': 'potong_piutang',
          'source_channel': 'sales_field',
          'external_event_id': 'evt-ret-legacy-1',
        });
        await db.insert('return_items', {
          'return_order_id': retId,
          'product_id': 1,
          'sku': 'SKU-01',
          'product_name': 'Beras 5kg',
          'unit_name': 'Sak',
          'return_qty': 1.0,
          'refund_price': 75000.0,
          'cost_price': 55000.0,
          'subtotal': 75000.0,
          'condition': 'baik',
          'stock_treatment': 'restock_sellable',
        });
        await db.insert('return_settlements', {
          'return_order_id': retId,
          'settlement_type': 'debt_reduction',
          'direction': 'reduce_debt',
          'method': 'potong_piutang',
          'amount': 75000.0,
          'customer_id': custId,
          'created_at': '2026-12-02T11:00:00.000',
        });

        await db.insert('cash_flows', {
          'shift_id': shiftId,
          'type': 'in',
          'category': 'Penjualan',
          'amount': 50000.0,
          'payment_method': 'tunai',
          'source_type': 'sales_collection',
          'source_id': 'COL-1',
          'date': '2026-12-01T14:00:00.000',
          'cashier_name': 'Budi Sales',
        });

        await db.insert('sales_van_loads', {
          'product_id': 1,
          'product_code': 'SKU-01',
          'product_name': 'Beras 5kg',
          'unit': 'Sak',
          'price': 75000.0,
          'cost_price': 58000.0,
          'loaded_qty': 10,
          'remaining_qty': 4,
          'updated_at': '2026-12-03T10:00:00.000',
        });
        await db.insert('sales_van_loads', {
          'product_id': 2,
          'product_code': 'SKU-02',
          'product_name': 'Minyak 2L',
          'unit': 'Botol',
          'price': 35000.0,
          'cost_price': 0.0,
          'loaded_qty': 0,
          'remaining_qty': 0,
          'updated_at': '2026-12-02T10:00:00.000',
        });

        await db.insert('sales_relay_applied_events', {
          'event_id': 'evt-legacy-1',
          'event_type': 'sale',
          'salesperson_name': 'Budi Sales',
          'summary': 'Penjualan SLS-INV-1001',
          'applied_at': '2026-12-01T12:00:00.000',
        });

        await db.insert('session_policies', {
          'role': AppRoles.cashier,
          'max_active_sessions': 2,
          'updated_at': '2026-12-01T08:00:00.000',
          'updated_by': 'Owner Toko',
        });
        await db.insert('session_policies', {
          'role': AppRoles.warehouse,
          'max_active_sessions': 1,
          'updated_at': '2026-12-01T08:00:00.000',
          'updated_by': 'Owner Toko',
        });
        await db.insert('session_policies', {
          'role': AppRoles.owner,
          'max_active_sessions': 0,
          'updated_at': '2026-12-01T08:00:00.000',
          'updated_by': 'Owner Toko',
        });
        if (includeSalesPolicy) {
          await db.insert('session_policies', {
            'role': AppRoles.sales,
            'max_active_sessions': 2,
            'updated_at': '2026-12-01T08:00:00.000',
            'updated_by': 'Owner Toko',
          });
        }

        await db.insert('store_settings', {
          'key': 'store_name',
          'value': 'TOKO V11 MULTI',
        });
      },
    ),
  );
  await v11.close();
}

Future<Map<String, int>> _collectRowCounts(DatabaseExecutor db) async {
  const tables = [
    'users',
    'products',
    'customers',
    'sales_customer_map',
    'shifts',
    'transactions',
    'transaction_items',
    'customer_debts',
    'return_orders',
    'return_items',
    'return_settlements',
    'cash_flows',
    'paired_terminals',
    'sales_van_loads',
    'sales_relay_applied_events',
    'store_settings',
  ];
  final counts = <String, int>{};
  for (final t in tables) {
    counts[t] = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM $t'),
        ) ??
        0;
  }
  return counts;
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    DatabaseHelper.instance.debugInjectV12FailureHook = null;
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 2 Batch 2 — KasirToko Admin DB v11 -> v12 Migration', () {
    test('upgrades v11 -> v12 with verified pre-v12 backup, preserves all data, migrates active loads to Legacy bucket, and stays idempotent', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final dbPath = p.join(dbDir, 'admin_v11_to_v12_success.db');
      final backupName = 'admin_v11_to_v12_success_pre_v${DatabaseHelper.dbVersion}_backup.db';
      final backupPath = p.join(dbDir, backupName);
      await _deleteDbArtifacts(dbPath, backupName);

      await _seedLegacyV11Database(dbPath);

      final preRead = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      final preCounts = await _collectRowCounts(preRead);
      await preRead.close();

      // Upgrade v11 -> v12
      final db = await DatabaseHelper.instance.openTestDatabase(
        path: dbPath,
        deleteIfExists: false,
      );

      // 1. Pre-v12 backup created & verified at user_version 11
      expect(await File(backupPath).exists(), isTrue);
      final backupDb = await databaseFactoryFfi.openDatabase(
        backupPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        final bInteg = await backupDb.rawQuery('PRAGMA integrity_check');
        expect(bInteg.first.values.first.toString().toLowerCase(), 'ok');
        final bVer = Sqflite.firstIntValue(await backupDb.rawQuery('PRAGMA user_version'));
        expect(bVer, 11);
        final backupCounts = await _collectRowCounts(backupDb);
        expect(backupCounts, preCounts);
      } finally {
        await backupDb.close();
      }

      // 2. Live DB integrity, version & FK check
      expect(DatabaseHelper.dbVersion, greaterThanOrEqualTo(12));
      final liveVer = Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version'));
      expect(liveVer, DatabaseHelper.dbVersion);
      final integ = await db.rawQuery('PRAGMA integrity_check');
      expect(integ.first.values.first.toString().toLowerCase(), 'ok');
      final fkViolations = await db.rawQuery('PRAGMA foreign_key_check');
      expect(fkViolations, isEmpty);

      // 3. Zero row loss across all historical & operational tables (v13+ may add default settings rows)
      final postCounts = await _collectRowCounts(db);
      expect(postCounts['store_settings'], greaterThanOrEqualTo(preCounts['store_settings']!));
      final operationalTables = postCounts.keys.where((k) => k != 'store_settings');
      for (final tbl in operationalTables) {
        expect(postCounts[tbl], preCounts[tbl], reason: 'Row count changed on table $tbl');
      }

      // Stock & historical COGS remain untouched by migration
      final prod1 = await db.query('products', where: 'id = 1', limit: 1);
      expect((prod1.first['stock'] as num).toDouble(), 10.0);
      final txItem1 = await db.query('transaction_items', limit: 1);
      expect((txItem1.first['cost_price'] as num).toDouble(), 55000.0);

      // 4. Old sales_van_loads kept intact; only active row migrated into sales_van_loads_v2 (sales_user_id = 0)
      final v2Rows = await db.query('sales_van_loads_v2');
      expect(v2Rows.length, 1);
      expect(v2Rows.first['sales_user_id'], 0);
      expect(v2Rows.first['salesperson_name'], 'Muatan Legacy (Pra-Fase 2)');
      expect(v2Rows.first['product_id'], 1);
      expect(v2Rows.first['loaded_qty'], 10);
      expect(v2Rows.first['remaining_qty'], 4);
      expect((v2Rows.first['cost_price'] as num).toDouble(), 58000.0);
      expect(v2Rows.first['returned_good_pending_qty'], 0);
      expect(v2Rows.first['returned_damaged_pending_qty'], 0);

      // 5. New tables & columns & indexes exist
      for (final tbl in ['sales_van_loads_v2', 'sales_van_movements', 'sales_devices']) {
        final found = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [tbl],
        );
        expect(found, isNotEmpty, reason: 'Missing v12 table $tbl');
      }
      for (final idx in [
        'idx_van_movements_sales_prod',
        'idx_sales_devices_user_status',
        'idx_sales_cust_map_kid',
      ]) {
        final found = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='index' AND name=?",
          [idx],
        );
        expect(found, isNotEmpty, reason: 'Missing v12 index $idx');
      }
      final v2IdxList = await db.rawQuery("PRAGMA index_list('sales_van_loads_v2')");
      expect(v2IdxList.any((r) => (r['unique'] as num?)?.toInt() == 1), isTrue);

      // sales_relay_applied_events extended non-destructively
      final evtRows = await db.query('sales_relay_applied_events');
      expect(evtRows.length, 1);
      expect(evtRows.first['event_id'], 'evt-legacy-1');
      expect(evtRows.first['sales_user_id'], 0);
      expect(evtRows.first['device_id'], '');

      // session_policies seeded for AppRoles.sales without overwriting existing roles
      final policies = await db.query('session_policies');
      final byRole = {for (final r in policies) r['role'].toString(): (r['max_active_sessions'] as num).toInt()};
      expect(byRole[AppRoles.cashier], 2);
      expect(byRole[AppRoles.warehouse], 1);
      expect(byRole[AppRoles.owner], 0);
      expect(byRole[AppRoles.sales], 1);

      // sales_devices FK to users(id) works
      await db.insert('sales_devices', {
        'device_id': 'dev-budi-1',
        'sales_user_id': 2,
        'device_code': 'SL01',
        'device_name': 'Samsung A15 Budi',
        'status': 'active',
        'paired_at': '2026-12-04T09:00:00.000',
      });
      await expectLater(
        () => db.insert('sales_devices', {
          'device_id': 'dev-invalid-user',
          'sales_user_id': 9999,
          'device_code': 'SL99',
          'status': 'active',
          'paired_at': '2026-12-04T09:00:00.000',
        }),
        throwsException,
      );

      // Re-opening migrated DB must be completely idempotent
      await DatabaseHelper.instance.closeTestDatabase();
      final reopened = await DatabaseHelper.instance.openTestDatabase(
        path: dbPath,
        deleteIfExists: false,
      );
      expect(
        Sqflite.firstIntValue(await reopened.rawQuery('SELECT COUNT(*) FROM sales_van_loads_v2')),
        1,
      );
    });

    test('automatically restores verified v11 backup when v12 migration fails mid-way, then recovers cleanly', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final dbPath = p.join(dbDir, 'admin_v11_to_v12_rollback.db');
      await _deleteDbArtifacts(dbPath, 'admin_v11_to_v12_rollback_pre_v${DatabaseHelper.dbVersion}_backup.db');

      await _seedLegacyV11Database(dbPath, includeSalesPolicy: true);

      DatabaseHelper.instance.debugInjectV12FailureHook = () {
        throw StateError('Simulated crash mid v12 migration');
      };

      await expectLater(
        () => DatabaseHelper.instance.openTestDatabase(
          path: dbPath,
          deleteIfExists: false,
        ),
        throwsA(isA<StateError>()),
      );
      DatabaseHelper.instance.debugInjectV12FailureHook = null;
      await DatabaseHelper.instance.closeTestDatabase();

      // Restored file must be back at exact v11 state with zero corruption
      final restored = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        expect(Sqflite.firstIntValue(await restored.rawQuery('PRAGMA user_version')), 11);
        final integ = await restored.rawQuery('PRAGMA integrity_check');
        expect(integ.first.values.first.toString().toLowerCase(), 'ok');

        final v2Exists = await restored.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='sales_van_loads_v2'",
        );
        expect(v2Exists, isEmpty);

        final oldVanLoads = await restored.query('sales_van_loads', orderBy: 'product_id ASC');
        expect(oldVanLoads.length, 2);
        expect(oldVanLoads.first['remaining_qty'], 4);
        expect(
          Sqflite.firstIntValue(await restored.rawQuery('SELECT COUNT(*) FROM return_orders')),
          1,
        );
        expect(
          Sqflite.firstIntValue(await restored.rawQuery('SELECT COUNT(*) FROM transactions')),
          1,
        );
        expect(
          Sqflite.firstIntValue(await restored.rawQuery('SELECT COUNT(*) FROM customer_debts')),
          1,
        );
      } finally {
        await restored.close();
      }

      // Now retry without injected fault -> upgrades cleanly to latest dbVersion
      final recovered = await DatabaseHelper.instance.openTestDatabase(
        path: dbPath,
        deleteIfExists: false,
      );
      expect(Sqflite.firstIntValue(await recovered.rawQuery('PRAGMA user_version')), DatabaseHelper.dbVersion);
      // Existing custom sales policy (max 2) must be preserved via INSERT OR IGNORE
      final salesPolicy = await recovered.query(
        'session_policies',
        where: 'role = ?',
        whereArgs: [AppRoles.sales],
      );
      expect((salesPolicy.first['max_active_sessions'] as num).toInt(), 2);
    });

    test('fresh v12+ install creates clean latest schema with zero FK issues', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final dbPath = p.join(dbDir, 'admin_fresh_v12.db');
      await _deleteDbArtifacts(dbPath, 'admin_fresh_v12_pre_v${DatabaseHelper.dbVersion}_backup.db');

      final db = await DatabaseHelper.instance.openTestDatabase(
        path: dbPath,
        deleteIfExists: true,
      );
      expect(Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version')), DatabaseHelper.dbVersion);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect(
        Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM sales_van_loads_v2')),
        0,
      );
    });
  });
}
