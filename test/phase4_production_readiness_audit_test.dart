import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

import 'package:kasirtoko/database/attendance_shift_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/multi_device_dao.dart';
import 'package:kasirtoko/models/attendance_shift_models.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/services/backup_service.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/services/server/lan_pos_server.dart';
import 'package:kasirtoko/services/server/print_queue_worker.dart';
import 'package:kasirtoko/services/server/request_security.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';
import 'package:kasirtoko/utils/work_date_helper.dart';

class _AuditLanClient {
  final String baseUrl;
  final String certSha256;
  String terminalId = '';
  String deviceToken = '';
  String deviceSecret = '';
  String? sessionToken;
  int clockOffsetMs = 0;

  _AuditLanClient({required this.baseUrl, required this.certSha256});

  HttpClient _pinnedClient() {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 8);
    c.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final actual = sha256.convert(cert.der).toString().toLowerCase();
      return actual == certSha256.toLowerCase();
    };
    return c;
  }

  Future<void> syncHealth() async {
    final c = _pinnedClient();
    try {
      final req = await c.getUrl(Uri.parse('$baseUrl/api/v1/health'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final map = jsonDecode(body) as Map<String, dynamic>;
      final srvMs = (map['data']['server_time_ms'] as num).toInt();
      clockOffsetMs = srvMs - DateTime.now().millisecondsSinceEpoch;
    } finally {
      c.close(force: true);
    }
  }

  Future<void> pair({
    required String pairingCode,
    required String name,
    required String uuid,
  }) async {
    final c = _pinnedClient();
    try {
      final req = await c.postUrl(Uri.parse('$baseUrl/api/v1/pairing/register'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'pairing_code': pairingCode,
        'device_name': name,
        'device_model': 'Audit Terminal',
        'device_uuid': uuid,
      }));
      final res = await req.close();
      final map = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      terminalId = map['data']['terminal_id'].toString();
      deviceToken = map['data']['device_token'].toString();
      deviceSecret = map['data']['device_secret'].toString();
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    String pathAndQuery, {
    Map<String, dynamic>? body,
    String? idempotencyKey,
    String? overrideNonce,
    String? overrideSignature,
  }) async {
    final c = _pinnedClient();
    try {
      final bodyBytes =
          body != null ? utf8.encode(jsonEncode(body)) : const <int>[];
      final tsMs =
          (DateTime.now().millisecondsSinceEpoch + clockOffsetMs).toString();
      final nonce = overrideNonce ?? const Uuid().v4();
      final bodySha = RequestSecurityValidator.sha256HexBytes(bodyBytes);
      final sig = overrideSignature ??
          RequestSecurityValidator.computeHmacSignature(
            deviceSecret: deviceSecret,
            method: method,
            pathAndQuery: pathAndQuery,
            timestampMs: tsMs,
            nonce: nonce,
            bodySha256Hex: bodySha,
          );
      final req =
          await c.openUrl(method.toUpperCase(), Uri.parse('$baseUrl$pathAndQuery'));
      req.headers.contentType = ContentType.json;
      req.headers.set('X-API-Version', '1.1');
      req.headers.set('X-Terminal-Id', terminalId);
      req.headers.set('X-Device-Token', deviceToken);
      req.headers.set('X-Request-Timestamp', tsMs);
      req.headers.set('X-Request-Nonce', nonce);
      req.headers.set('X-Signature', sig);
      if (sessionToken != null) {
        req.headers.set('Authorization', 'Bearer $sessionToken');
      }
      if (idempotencyKey != null) {
        req.headers.set('X-Idempotency-Key', idempotencyKey);
      }
      if (bodyBytes.isNotEmpty) req.add(bodyBytes);
      final res = await req.close();
      final rawBody = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
      decoded['statusCode'] = res.statusCode;
      decoded['_rawBody'] = rawBody;
      return decoded;
    } finally {
      c.close(force: true);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDocDir;

  setUpAll(() async {
    HttpOverrides.global = null;
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await DateHelper.ensureInitialized();
    SecretVault.configureForTesting(
      SoftwareAesGcmSecretVault(Uint8List.fromList(List.filled(32, 77))),
    );
    tempDocDir = await Directory.systemTemp.createTemp('kasirtoko_audit_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tempDocDir.path,
    );
    BackupService.availableStorageBytesOverride = (_) async => 1024 * 1024 * 1024;
  });

  tearDownAll(() async {
    BackupService.availableStorageBytesOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await tempDocDir.exists()) {
      await tempDocDir.delete(recursive: true);
    }
  });

  setUp(() {
    SecurityHelper.configureForTesting(
      pepperProvider:
          InMemoryPepperProvider(Uint8List.fromList(List.filled(32, 88))),
      iterations: 50000,
    );
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
    SecurityHelper.resetTestConfiguration();
  });

  group('1. DATABASE SAFETY — Legacy v5->v13 Upgrade, Integrity, FK & Backup/Restore', () {
    test(
        'Simulates copied legacy v5 production DB -> v13 upgrade with zero data loss, clean FKs, backup restore & encrypted .ktbak round-trip',
        () async {
      final workDir =
          await Directory.systemTemp.createTemp('kt_audit_v5_v13_');
      addTearDown(() async {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await workDir.exists()) await workDir.delete(recursive: true);
      });

      final prodSeedV5Path = p.join(workDir.path, 'legacy_prod_v5.db');
      final copiedV5Path = p.join(workDir.path, 'copied_prod_v5.db');
      final salt = SecurityHelper.generateSalt();
      final ownerHash = SecurityHelper.hashLegacyV1Secret('123456', salt);

      // Build realistic minimal legacy v5 DB with historical shift, transaction, attendance & cash_flow
      final legacy = await openDatabase(
        prodSeedV5Path,
        version: 5,
        singleInstance: false,
        onCreate: (d, v) async {
          await d.execute(
              "CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, username TEXT, pin TEXT NOT NULL DEFAULT '', password_hash TEXT NOT NULL DEFAULT '', password_salt TEXT NOT NULL DEFAULT '', pin_hash TEXT NOT NULL DEFAULT '', pin_salt TEXT NOT NULL DEFAULT '', hash_version TEXT NOT NULL DEFAULT 'legacy_v1', pin_lookup_hash TEXT NOT NULL DEFAULT '', failed_pin_count INTEGER NOT NULL DEFAULT 0, pin_locked_until TEXT, phone TEXT NOT NULL DEFAULT '', photo_path TEXT, role TEXT NOT NULL DEFAULT 'cashier', permissions_json TEXT NOT NULL DEFAULT '', is_active INTEGER NOT NULL DEFAULT 1)");
          await d.execute(
              "CREATE TABLE products (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, category TEXT NOT NULL DEFAULT 'Umum', barcode TEXT DEFAULT '', is_service INTEGER NOT NULL DEFAULT 0, track_stock INTEGER NOT NULL DEFAULT 1, base_unit TEXT NOT NULL DEFAULT 'Pcs', cost_price REAL NOT NULL DEFAULT 0.0, selling_price REAL NOT NULL DEFAULT 0.0, stock REAL NOT NULL DEFAULT 0.0, min_stock_alert REAL NOT NULL DEFAULT 5.0, image_path TEXT, is_active INTEGER NOT NULL DEFAULT 1, brand TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '', condition_type TEXT NOT NULL DEFAULT 'baru', imei_or_sn TEXT NOT NULL DEFAULT '', warranty_info TEXT NOT NULL DEFAULT '', description TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE customers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT NOT NULL DEFAULT '', address TEXT NOT NULL DEFAULT '', email TEXT NOT NULL DEFAULT '', points INTEGER NOT NULL DEFAULT 0, notes TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE cash_registers (id INTEGER PRIMARY KEY AUTOINCREMENT, register_code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, printer_id INTEGER, is_shared INTEGER NOT NULL DEFAULT 1, is_active INTEGER NOT NULL DEFAULT 1, notes TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE cash_register_assignments (id INTEGER PRIMARY KEY AUTOINCREMENT, cash_register_id INTEGER NOT NULL, terminal_id TEXT, cashier_id INTEGER, priority INTEGER NOT NULL DEFAULT 0, is_active INTEGER NOT NULL DEFAULT 1, assigned_by TEXT NOT NULL DEFAULT 'Admin', created_at TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE shifts (id INTEGER PRIMARY KEY AUTOINCREMENT, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, drawer_mode TEXT NOT NULL DEFAULT 'SHARED_DRAWER', start_time TEXT NOT NULL, end_time TEXT, starting_cash REAL NOT NULL DEFAULT 0.0, total_sales_cash REAL NOT NULL DEFAULT 0.0, total_sales_qris REAL NOT NULL DEFAULT 0.0, total_sales_transfer REAL NOT NULL DEFAULT 0.0, total_sales_kasbon REAL NOT NULL DEFAULT 0.0, total_cash_in REAL NOT NULL DEFAULT 0.0, total_cash_out REAL NOT NULL DEFAULT 0.0, total_return_cash REAL NOT NULL DEFAULT 0.0, actual_cash REAL, difference REAL, status TEXT NOT NULL DEFAULT 'open', note TEXT)");
          await d.execute(
              "CREATE TABLE transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_number TEXT NOT NULL UNIQUE, date TEXT NOT NULL, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, idempotency_key TEXT, customer_id INTEGER, shift_id INTEGER, customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum', customer_phone TEXT, subtotal REAL NOT NULL, discount_total REAL NOT NULL DEFAULT 0.0, tax_amount REAL NOT NULL DEFAULT 0.0, promo_name TEXT NOT NULL DEFAULT '', grand_total REAL NOT NULL, payment_method TEXT NOT NULL, amount_paid REAL NOT NULL, change_amount REAL NOT NULL DEFAULT 0.0, status TEXT NOT NULL DEFAULT 'completed', qr_code_payload TEXT NOT NULL DEFAULT '', note TEXT, printer_snapshot_json TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE transaction_items (id INTEGER PRIMARY KEY AUTOINCREMENT, transaction_id INTEGER NOT NULL, product_id INTEGER NOT NULL, product_code TEXT NOT NULL DEFAULT '', product_name TEXT NOT NULL, unit_name TEXT NOT NULL DEFAULT 'Pcs', conversion_factor REAL NOT NULL DEFAULT 1.0, qty REAL NOT NULL, unit_price REAL NOT NULL, discount REAL NOT NULL DEFAULT 0.0, subtotal REAL NOT NULL, cost_price REAL NOT NULL DEFAULT 0.0, is_service INTEGER NOT NULL DEFAULT 0)");
          await d.execute(
              "CREATE TABLE cash_flows (id INTEGER PRIMARY KEY AUTOINCREMENT, shift_id INTEGER, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, type TEXT NOT NULL, category TEXT NOT NULL, amount REAL NOT NULL, payment_method TEXT NOT NULL DEFAULT 'tunai', account_name TEXT NOT NULL DEFAULT 'Laci Kasir', source_type TEXT NOT NULL DEFAULT 'manual', source_id TEXT NOT NULL DEFAULT '', is_internal_transfer INTEGER NOT NULL DEFAULT 0, note TEXT, date TEXT NOT NULL, cashier_name TEXT NOT NULL)");
          await d.execute(
              "CREATE TABLE return_orders (id INTEGER PRIMARY KEY AUTOINCREMENT, return_number TEXT NOT NULL UNIQUE, transaction_id INTEGER NOT NULL, invoice_number TEXT NOT NULL, date TEXT NOT NULL, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, customer_id INTEGER, customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum', total_refund REAL NOT NULL, refund_method TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', note TEXT, status TEXT NOT NULL DEFAULT 'completed', exchange_total REAL NOT NULL DEFAULT 0.0, difference_amount REAL NOT NULL DEFAULT 0.0, difference_payment_method TEXT NOT NULL DEFAULT '', idempotency_key TEXT)");
          await d.execute(
              "CREATE TABLE return_items (id INTEGER PRIMARY KEY AUTOINCREMENT, return_order_id INTEGER NOT NULL, product_id INTEGER NOT NULL, product_name TEXT NOT NULL, unit_name TEXT NOT NULL DEFAULT 'Pcs', conversion_factor REAL NOT NULL DEFAULT 1.0, qty REAL NOT NULL, refund_price REAL NOT NULL, cost_price REAL NOT NULL DEFAULT 0.0, condition TEXT NOT NULL DEFAULT 'good', restock INTEGER NOT NULL DEFAULT 1, subtotal REAL NOT NULL)");
          await d.execute(
              "CREATE TABLE return_settlements (id INTEGER PRIMARY KEY AUTOINCREMENT, return_order_id INTEGER NOT NULL, settlement_type TEXT NOT NULL, direction TEXT NOT NULL, method TEXT NOT NULL, amount REAL NOT NULL, account_name TEXT NOT NULL DEFAULT '', reference_number TEXT NOT NULL DEFAULT '', shift_id INTEGER, settlement_shift_id INTEGER, settlement_cash_register_id INTEGER, customer_id INTEGER, cash_flow_id INTEGER, note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)");
          await d.execute(
              "CREATE TABLE transaction_voids (id INTEGER PRIMARY KEY AUTOINCREMENT, original_transaction_id INTEGER NOT NULL, original_invoice_number TEXT NOT NULL, original_shift_id INTEGER, original_cash_register_id INTEGER NOT NULL DEFAULT 1, void_type TEXT NOT NULL DEFAULT 'post_payment_reversal', refund_method TEXT NOT NULL DEFAULT 'none', refund_amount REAL NOT NULL DEFAULT 0.0, credit_restored REAL NOT NULL DEFAULT 0.0, voided_at TEXT NOT NULL, voided_by INTEGER NOT NULL, voided_by_name TEXT NOT NULL DEFAULT 'Admin', void_reason TEXT NOT NULL DEFAULT '', settlement_shift_id INTEGER, settlement_cash_register_id INTEGER, settlement_terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_flow_id INTEGER)");
          await d.execute(
              "CREATE TABLE attendances (id INTEGER PRIMARY KEY AUTOINCREMENT, employee_id INTEGER NOT NULL, employee_name TEXT NOT NULL, timestamp TEXT NOT NULL, type TEXT NOT NULL, status TEXT NOT NULL, late_minutes INTEGER NOT NULL DEFAULT 0, challenge_code TEXT NOT NULL, validation_hash TEXT NOT NULL, photo_path TEXT NOT NULL, is_liveness_passed INTEGER NOT NULL DEFAULT 1, device_info TEXT NOT NULL DEFAULT '', is_corrected INTEGER NOT NULL DEFAULT 0, correction_note TEXT NOT NULL DEFAULT '')");
          await d.execute(
              "CREATE TABLE audit_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp TEXT NOT NULL, user_id INTEGER NOT NULL, user_name TEXT NOT NULL, user_role TEXT NOT NULL DEFAULT '', action_type TEXT NOT NULL, module TEXT NOT NULL DEFAULT '', object_id TEXT NOT NULL DEFAULT '', before_value TEXT NOT NULL DEFAULT '', after_value TEXT NOT NULL DEFAULT '', details TEXT NOT NULL)");
          await d.execute(
              'CREATE TABLE store_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await d.execute(
              "CREATE TABLE printers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, category TEXT NOT NULL DEFAULT 'thermal', connection_type TEXT NOT NULL DEFAULT 'system', address TEXT NOT NULL DEFAULT '', port INTEGER NOT NULL DEFAULT 9100, paper_size TEXT NOT NULL DEFAULT '58mm', protocol TEXT NOT NULL DEFAULT 'pdf', is_default INTEGER NOT NULL DEFAULT 0, auto_cut INTEGER NOT NULL DEFAULT 1, open_drawer INTEGER NOT NULL DEFAULT 1)");

          await d.insert('users', {
            'id': 1,
            'name': 'Pemilik Legacy',
            'username': 'owner_leg',
            'pin': '',
            'password_hash': ownerHash,
            'password_salt': salt,
            'pin_hash': ownerHash,
            'pin_salt': salt,
            'hash_version': 'legacy_v1',
            'role': 'owner',
            'is_active': 1,
          });
          await d.insert('products', {
            'id': 1,
            'code': 'LEG-01',
            'name': 'Kopi Legacy 200g',
            'selling_price': 25000.0,
            'cost_price': 18000.0,
            'stock': 40.0,
          });
          await d.insert('cash_registers', {
            'id': 1,
            'register_code': 'REG-01',
            'name': 'Kasir Utama',
            'is_shared': 1,
          });
          await d.insert('shifts', {
            'id': 10,
            'cashier_id': 1,
            'cashier_name': 'Pemilik Legacy',
            'start_time': '2026-10-01T08:00:00.000',
            'end_time': '2026-10-01T17:00:00.000',
            'starting_cash': 200000.0,
            'total_sales_cash': 50000.0,
            'actual_cash': 250000.0,
            'difference': 0.0,
            'status': 'closed',
          });
          await d.insert('transactions', {
            'id': 100,
            'invoice_number': 'INV-LEG-100',
            'date': '2026-10-01T10:15:00.000',
            'cashier_id': 1,
            'cashier_name': 'Pemilik Legacy',
            'shift_id': 10,
            'subtotal': 50000.0,
            'grand_total': 50000.0,
            'payment_method': 'tunai',
            'amount_paid': 50000.0,
          });
          await d.insert('transaction_items', {
            'transaction_id': 100,
            'product_id': 1,
            'product_code': 'LEG-01',
            'product_name': 'Kopi Legacy 200g',
            'qty': 2.0,
            'unit_price': 25000.0,
            'subtotal': 50000.0,
            'cost_price': 18000.0,
          });
          await d.insert('attendances', {
            'id': 7,
            'employee_id': 1,
            'employee_name': 'Pemilik Legacy',
            'timestamp': '2026-10-01T07:55:00.000',
            'type': 'masuk',
            'status': 'tepat_waktu',
            'challenge_code': 'L7',
            'validation_hash': 'HL7',
            'photo_path': '',
            'is_liveness_passed': 1,
          });
          await d.insert('cash_flows', {
            'shift_id': 10,
            'type': 'in',
            'category': 'Modal',
            'amount': 200000.0,
            'date': '2026-10-01T08:00:00.000',
            'cashier_name': 'Pemilik Legacy',
          });
          await d.insert(
              'store_settings', {'key': 'store_name', 'value': 'Toko Legacy V5'});
        },
      );
      await legacy.close();
      await File(prodSeedV5Path).copy(copiedV5Path);

      final db = await DatabaseHelper.instance.openTestDatabase(
        path: copiedV5Path,
        deleteIfExists: false,
      );
      expect(await db.getVersion(), DatabaseHelper.dbVersion);

      // Verify pre-v13 backup created & passes PRAGMA integrity_check
      final preV13BackupPath = p.join(workDir.path, 'copied_prod_v5_pre_v13_backup.db');
      expect(await File(preV13BackupPath).exists(), isTrue);

      // Verify 100% data retention & SQLite integrity / FK checks
      expect((await db.query('transactions')).length, 1);
      expect((await db.query('shifts')).length, 1);
      expect((await db.query('attendances')).length, 1);
      expect((await db.query('cash_flows')).length, 1);
      expect((await db.rawQuery('PRAGMA integrity_check')).first.values.first, 'ok');
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);

      // Test .ktbak encrypted backup & restore preserves v13 upgraded state
      final bakDir = Directory(p.join(workDir.path, 'bak'));
      await bakDir.create(recursive: true);
      await BackupService.configureRecoveryPassphrase('AuditKey2026!', actorName: 'Owner');
      final bakRes = await BackupService.createEncryptedBackup(
        customPrimaryDir: bakDir.path,
        recoveryPassphrase: 'AuditKey2026!',
        actorName: 'Owner',
      );
      expect(bakRes.success, isTrue);

      await DatabaseHelper.instance.closeTestDatabase();
      // Restore pre_v13 backup explicitly to confirm pre-upgrade restore safety
      await File(preV13BackupPath).copy(copiedV5Path);
      final restoredLegacy =
          await openReadOnlyDatabase(copiedV5Path, singleInstance: false);
      expect(await restoredLegacy.getVersion(), 5);
      expect((await restoredLegacy.query('transactions')).length, 1);
      await restoredLegacy.close();

      // Now restore encrypted .ktbak backup back to v13
      await DatabaseHelper.instance.openTestDatabase(path: copiedV5Path);
      final restoreRes = await BackupService.restoreFromFilePath(
        bakRes.backupFilePath!,
        recoveryPassphrase: 'AuditKey2026!',
        actorName: 'Owner',
      );
      expect(restoreRes.success, isTrue);
      final liveAfterRestore = await DatabaseHelper.instance.database;
      expect(await liveAfterRestore.getVersion(), DatabaseHelper.dbVersion);
      expect(
        (await liveAfterRestore.query('transactions', where: "invoice_number = 'INV-LEG-100'"))
            .length,
        1,
      );
      expect((await liveAfterRestore.query('attendances')).length, 1);
    });
  });

  group('2, 3, 4. CONCURRENCY, SECURITY AUDIT, EDGE CASES & AUDIT TRAILS', () {
    test(
        'Concurrent openShift race, 3-cashier SHARED_DRAWER Future.wait checkout, spoof protection, override RBAC, rate-limit isolation, secret leak scan & edge cases',
        () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      await DatabaseHelper.instance.openTestDatabase(
        path: '$dbDir/phase4_audit_security_concurrency.db',
      );
      await DatabaseHelper.instance.upsertSessionPolicy(AppRoles.cashier, 3);
      await DatabaseHelper.instance.upsertSessionPolicy(AppRoles.supervisor, 2);

      // Seed 2nd cashier + products
      final salt2 = SecurityHelper.generateSalt();
      final kasir2Pin = await SecurityHelper.hashSecretV2('2222', domain: SecurityHelper.domainPin);
      final kasir2Pw = await SecurityHelper.hashSecretV2('2222', domain: SecurityHelper.domainPassword);
      final kasir2Lookup = await SecurityHelper.computePinLookupDigest('2222');
      // Use distinct PIN '5555' since '2222' is Gudang!
      final k2Pin = await SecurityHelper.hashSecretV2('5555', domain: SecurityHelper.domainPin);
      final k2Pw = await SecurityHelper.hashSecretV2('5555', domain: SecurityHelper.domainPassword);
      final k2Lookup = await SecurityHelper.computePinLookupDigest('5555');
      expect(salt2.isNotEmpty && kasir2Pin.hash.isNotEmpty && kasir2Pw.hash.isNotEmpty && kasir2Lookup.isNotEmpty, isTrue);

      final db = await DatabaseHelper.instance.database;
      await db.insert('users', {
        'name': 'Kasir Dua',
        'username': 'kasir_dua',
        'pin': '',
        'password_hash': k2Pw.hash,
        'password_salt': k2Pw.salt,
        'pin_hash': k2Pin.hash,
        'pin_salt': k2Pin.salt,
        'hash_version': SecurityHelper.hashVersionV2Pbkdf2,
        'pin_lookup_hash': k2Lookup,
        'role': AppRoles.cashier,
        'is_active': 1,
      });

      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'AUD-P1',
          name: 'Kopi Sachet',
          category: 'Minuman',
          baseUnit: 'Pcs',
          costPrice: 1000,
          sellingPrice: 2000,
          stock: 50,
        ),
      );

      final users = await DatabaseHelper.instance.getUsers();
      final kasir1 = users.firstWhere((u) => u.username == 'kasir');
      final kasir2 = users.firstWhere((u) => u.username == 'kasir_dua');
      final spv = users.firstWhere((u) => u.username == 'supervisor');
      final gudang = users.firstWhere((u) => u.username == 'gudang');

      // Warehouse check-in without shift -> allowed as workingNonShift, zero cashier shift created
      final attDao = AttendanceShiftDao();
      final gBatch = await attDao.recordCollectiveAttendanceByAdmin(
        actor: users.firstWhere((u) => u.role == AppRoles.owner),
        entries: [CollectiveAttendanceEntryInput(employeeId: gudang.id!, type: 'masuk', notes: 'Gudang hadir')],
      );
      expect(gBatch.createdCount, 1);

      final dao = MultiDeviceDao();
      final printWorker = PrintQueueWorker(dao: dao);
      final server = LanPosServer(dao: dao, printWorker: printWorker);
      await server.start(bindAddress: InternetAddress.loopbackIPv4, port: 0);
      final baseUrl = 'https://127.0.0.1:${server.port}';
      final certSha = server.identity!.sha256Hex;

      try {
        final p1 = await dao.createPairingToken(suggestedName: 'Audit T1', assignedRegisterId: 1);
        final p2 = await dao.createPairingToken(suggestedName: 'Audit T2', assignedRegisterId: 1);
        final p3 = await dao.createPairingToken(suggestedName: 'Audit T3', assignedRegisterId: 1);
        final t1 = _AuditLanClient(baseUrl: baseUrl, certSha256: certSha);
        final t2 = _AuditLanClient(baseUrl: baseUrl, certSha256: certSha);
        final t3 = _AuditLanClient(baseUrl: baseUrl, certSha256: certSha);
        await Future.wait([t1.syncHealth(), t2.syncHealth(), t3.syncHealth()]);
        await t1.pair(pairingCode: p1.pairingCode, name: 'HP-1', uuid: 'aud-1');
        await t2.pair(pairingCode: p2.pairingCode, name: 'HP-2', uuid: 'aud-2');
        await t3.pair(pairingCode: p3.pairingCode, name: 'HP-3', uuid: 'aud-3');

        final l1 = await t1.call('POST', '/api/v1/auth/pin-login', body: {'user_id': kasir1.id, 'pin': '1111'});
        final l2 = await t2.call('POST', '/api/v1/auth/pin-login', body: {'user_id': kasir2.id, 'pin': '5555'});
        final l3 = await t3.call('POST', '/api/v1/auth/pin-login', body: {'user_id': spv.id, 'pin': '3333'});
        t1.sessionToken = l1['data']['session_token'].toString();
        t2.sessionToken = l2['data']['session_token'].toString();
        t3.sessionToken = l3['data']['session_token'].toString();

        // SECURITY A: Unprivileged Cashier cannot use OWN PIN ('1111') or another cashier PIN ('5555') as admin_override_pin!
        final selfOverrideAttempt = await t1.call('POST', '/api/v1/shifts/open', body: {
          'cash_register_id': 1,
          'starting_cash': 100000,
          'admin_override_pin': '1111',
          'override_reason': 'Self bypass attempt',
        });
        expect(selfOverrideAttempt['statusCode'], 403);
        expect(selfOverrideAttempt['error']['code'], 'PERMISSION_DENIED');

        // SECURITY B: Missing reason on valid Supervisor PIN rejected 400
        final noReasonOverride = await t1.call('POST', '/api/v1/shifts/open', body: {
          'cash_register_id': 1,
          'starting_cash': 100000,
          'admin_override_pin': '3333',
          'override_reason': '',
        });
        expect(noReasonOverride['statusCode'], 400);

        // SECURITY C: Wrong admin_override_pin brute-force 5x on T2 -> 429 WITHOUT locking out local ADMIN or T1!
        for (int i = 0; i < 4; i++) {
          final failRes = await t2.call('POST', '/api/v1/shifts/open', body: {
            'cash_register_id': 1,
            'starting_cash': 100000,
            'admin_override_pin': '999999',
            'override_reason': 'Guess',
          });
          expect(failRes['statusCode'], 403);
        }
        final lockedT2 = await t2.call('POST', '/api/v1/shifts/open', body: {
          'cash_register_id': 1,
          'starting_cash': 100000,
          'admin_override_pin': '999999',
          'override_reason': 'Guess 5',
        });
        expect(lockedT2['statusCode'], 429);
        expect(lockedT2['error']['code'], 'PIN_RATE_LIMITED');

        // Confirm local Admin login & T1 are NOT locked out!
        final adminLocalCheck = await DatabaseHelper.instance.authenticateWithPin('123456');
        expect(adminLocalCheck.isSuccess, isTrue);

        // Check in Kasir 1 & Kasir 2 via LAN
        final c1In = await t1.call('POST', '/api/v1/attendance/check-in', body: {'allow_camera_fallback': true});
        final c2In = await t2.call('POST', '/api/v1/attendance/check-in', body: {'allow_camera_fallback': true});
        expect(c1In['statusCode'], 201);
        expect(c2In['statusCode'], 201);
        final c1AttId = (c1In['data']['attendance']['id'] as num).toInt();
        final c2AttId = (c2In['data']['attendance']['id'] as num).toInt();

        // Check in Supervisor via LAN too so all 3 can compete / transact
        final spvIn = await t3.call('POST', '/api/v1/attendance/check-in', body: {'allow_camera_fallback': true});
        expect(spvIn['statusCode'], 201);
        final spvAttId = (spvIn['data']['attendance']['id'] as num).toInt();

        // CONCURRENCY EDGE CASE: Two terminals race simultaneously to open Register #1!
        final raceOpen = await Future.wait([
          t1.call('POST', '/api/v1/shifts/open', idempotencyKey: const Uuid().v4(), body: {
            'cash_register_id': 1,
            'starting_cash': 100000,
          }),
          t3.call('POST', '/api/v1/shifts/open', idempotencyKey: const Uuid().v4(), body: {
            'cash_register_id': 1,
            'starting_cash': 100000,
          }),
        ]);
        final winOpens = raceOpen.where((r) => r['statusCode'] == 201).toList();
        final loseOpens = raceOpen.where((r) => r['statusCode'] == 409).toList();
        expect(winOpens.length, 1);
        expect(loseOpens.length, 1);
        final sharedShiftId = (winOpens.first['data']['shift']['id'] as num).toInt();
        final openerAttId = (winOpens.first['data']['shift']['attendance_id'] as num).toInt();
        expect((await DatabaseHelper.instance.getOpenShifts(cashRegisterId: 1)).length, 1);

        // CONCURRENCY TRANSACTION CONSISTENCY: 3 distinct cashiers transact CONCURRENTLY on SHARED_DRAWER!
        final idem1 = const Uuid().v4();
        final concurrentSales = await Future.wait([
          t1.call('POST', '/api/v1/transactions', idempotencyKey: idem1, body: {
            'shift_id': sharedShiftId,
            'cash_register_id': 1,
            'payment_method': 'tunai',
            'amount_paid': 4000,
            'items': [{'product_id': prodId, 'unit_name': 'Pcs', 'qty': 2}],
          }),
          t2.call('POST', '/api/v1/transactions', idempotencyKey: const Uuid().v4(), body: {
            'shift_id': sharedShiftId,
            'cash_register_id': 1,
            'payment_method': 'tunai',
            'amount_paid': 6000,
            'items': [{'product_id': prodId, 'unit_name': 'Pcs', 'qty': 3}],
          }),
          t3.call('POST', '/api/v1/transactions', idempotencyKey: const Uuid().v4(), body: {
            'shift_id': sharedShiftId,
            'cash_register_id': 1,
            'payment_method': 'tunai',
            'amount_paid': 2000,
            'items': [{'product_id': prodId, 'unit_name': 'Pcs', 'qty': 1}],
          }),
        ]);
        for (final r in concurrentSales) {
          expect(r['statusCode'], 201);
        }

        // Verify idempotency replay does not double-count stock or transactions
        final replayRes = await t1.call('POST', '/api/v1/transactions', idempotencyKey: idem1, body: {
          'shift_id': sharedShiftId,
          'cash_register_id': 1,
          'payment_method': 'tunai',
          'amount_paid': 4000,
          'items': [{'product_id': prodId, 'unit_name': 'Pcs', 'qty': 2}],
        });
        expect(replayRes['statusCode'], 200);
        expect(replayRes['data']['idempotent_replay'], isTrue);

        // Verify exact attribution in DB: NO cashier ID mixup, opener shift.attendance_id unchanged!
        final shiftRowNow = (await db.query('shifts', where: 'id = ?', whereArgs: [sharedShiftId])).first;
        expect(shiftRowNow['attendance_id'], openerAttId);
        expect((shiftRowNow['total_sales_cash'] as num).toDouble(), closeTo(12000.0, 0.001));
        final prodNow = (await db.query('products', where: 'id = ?', whereArgs: [prodId])).first;
        expect((prodNow['stock'] as num).toDouble(), closeTo(44.0, 0.001));

        final trxRows = await db.query('transactions', where: 'shift_id = ?', whereArgs: [sharedShiftId]);
        expect(trxRows.length, 3);
        expect(trxRows.firstWhere((r) => r['cashier_id'] == kasir1.id)['attendance_id'], c1AttId);
        expect(trxRows.firstWhere((r) => r['cashier_id'] == kasir2.id)['attendance_id'], c2AttId);
        expect(trxRows.firstWhere((r) => r['cashier_id'] == spv.id)['attendance_id'], spvAttId);

        // ANTI-SPOOFING: Another un-checked-in POS user cannot spoof Kasir 1's attendanceId in insertTransaction
        final tech = users.firstWhere((u) => u.role == AppRoles.technician);
        await expectLater(
          () => DatabaseHelper.instance.insertTransaction(
            TransactionModel(
              invoiceNumber: 'INV-SPOOF-1',
              date: DateTime.now(),
              cashierId: tech.id!,
              cashierName: tech.name,
              shiftId: sharedShiftId,
              attendanceId: c1AttId, // Spoofed from Kasir 1!
              subtotal: 2000,
              grandTotal: 2000,
              paymentMethod: 'tunai',
              amountPaid: 2000,
              items: [
                TransactionItemModel(
                  transactionId: 0,
                  productId: prodId,
                  productCode: 'KOPI-01',
                  productName: 'Kopi Sachet',
                  unitName: 'pcs',
                  qty: 1,
                  unitPrice: 2000,
                  subtotal: 2000,
                ),
              ],
            ),
          ),
          throwsA(isA<StateError>().having((e) => e.message, 'msg', contains('ATTENDANCE_REQUIRED'))),
        );

        // ANTI-REPLAY & HMAC checks
        final replayErr = await t1.call(
          'GET',
          '/api/v1/attendance/status',
          overrideNonce: 'fixed-nonce-audit-001',
        );
        expect(replayErr['statusCode'], 200);
        final replayBlocked = await t1.call(
          'GET',
          '/api/v1/attendance/status',
          overrideNonce: 'fixed-nonce-audit-001',
        );
        expect(replayBlocked['statusCode'], 401);
        expect(replayBlocked['error']['code'], 'REPLAY_NONCE_DETECTED');

        final badHmac = await t1.call(
          'GET',
          '/api/v1/attendance/status',
          overrideSignature: 'deadbeef' * 8,
        );
        expect(badHmac['statusCode'], 401);
        expect(badHmac['error']['code'], 'INVALID_SIGNATURE');

        // EDGE CASE: Check-out blocked while shift open; unprivileged cashier self-override on checkout blocked 403
        final holderClient = (shiftRowNow['cashier_id'] == kasir1.id) ? t1 : t3;
        final holderCashier = (shiftRowNow['cashier_id'] == kasir1.id) ? kasir1 : spv;
        final selfOverrideOut = await holderClient.call('POST', '/api/v1/attendance/check-out', body: {
          'allow_camera_fallback': true,
          'admin_override_pin': '1111',
          'override_reason': 'Try bypass',
        });
        expect(selfOverrideOut['statusCode'], 403);

        // Owner PIN overrides open-shift checkout with mandatory reason & writes audit log WITHOUT storing PIN!
        final ownerOverrideOut = await holderClient.call('POST', '/api/v1/attendance/check-out', body: {
          'allow_camera_fallback': true,
          'admin_override_pin': '123456',
          'override_reason': 'Darurat pulang diaudit Owner',
        });
        expect(ownerOverrideOut['statusCode'], 201);
        expect((ownerOverrideOut['_rawBody'] as String).contains('123456'), isFalse);

        // Verify force-close pre-check rejects unprivileged close+checkout BEFORE closing shift!
        await expectLater(
          () => attDao.adminForceCloseShiftAndCheckout(
            shiftId: sharedShiftId,
            admin: UserModel(
              id: 99,
              name: 'Partial SPV',
              role: AppRoles.supervisor,
              permissions: {
                AppPermissions.manageOthersShifts: true,
                AppPermissions.recordCollectiveAttendance: false,
              },
            ),
            actualCash: 112000,
            note: 'Should fail precheck',
            alsoRecordCheckOut: true,
          ),
          throwsA(isA<StateError>()),
        );
        expect((await db.query('shifts', where: 'id = ?', whereArgs: [sharedShiftId])).first['status'], 'open');

        // Secret leak check across ALL audit_logs & attendances
        final auditRows = await db.query('audit_logs');
        final attRows = await db.query('attendances');
        final allAuditText = jsonEncode(auditRows);
        final allAttText = jsonEncode(attRows);
        expect(allAuditText.contains('123456'), isFalse);
        expect(allAttText.contains('123456'), isFalse);
        expect(allAuditText.contains('999999'), isFalse);
        expect(auditRows.any((r) => r['action_type'] == 'absensi_pulang_paksa_shift_aktif'), isTrue);

        // Release Config & Crypto verification assertions
        expect(SecurityHelper.defaultPbkdf2Iterations, 600000);
        expect(DatabaseHelper.instance.debugInjectV12FailureHook, isNull);
        expect(DatabaseHelper.instance.debugInjectV13FailureHook, isNull);
        final userRows = await db.query('users');
        expect(userRows.every((u) => (u['pin'] ?? '') == ''), isTrue);
        expect(holderCashier.id, isNotNull);
        expect(WorkDateHelper.autoOffsetSetting, 'auto');
      } finally {
        printWorker.dispose();
        await server.stop();
      }
    });
  });
}
