import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/cash_register.dart';
import 'package:kasirtoko/models/cashier_accountability.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/utils/security_helper.dart';
import 'package:kasirtoko/utils/work_date_helper.dart';

Future<void> _deleteArtifacts(String basePath) async {
  final dir = p.dirname(basePath);
  final stem = p.basenameWithoutExtension(basePath);
  for (final target in [
    basePath,
    '$basePath-wal',
    '$basePath-shm',
    p.join(dir, '${stem}_pre_v13_backup.db'),
    p.join(dir, '${stem}_pre_v13_backup.db-wal'),
    p.join(dir, '${stem}_pre_v13_backup.db-shm'),
  ]) {
    final f = File(target);
    if (await f.exists()) await f.delete();
  }
}

/// Seeds a realistic simulated production v12 SQLite file (pre-v13 schema) containing:
/// - Active & inactive users with v12 16-key `permissions_json`
/// - Store timezone setting (`+420` WIB)
/// - Duplicate check-in attendance rows on the same employee + date
/// - Early-morning WIB timestamp encoded in UTC (`2026-12-09T17:30:00.000Z` -> `2026-12-10`)
/// - Admin correction row that erroneously carried `is_liveness_passed = 1`
/// - Historical closed & open shifts, accountability sessions, transactions, audit logs
Future<void> _seedProductionLikeV12Database(String dbPath) async {
  final db = await databaseFactoryFfi.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: 12,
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
            is_active INTEGER NOT NULL DEFAULT 1,
            max_active_sessions INTEGER
          )
        ''');

        await db.execute('''
          CREATE TABLE cash_registers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            register_code TEXT NOT NULL UNIQUE,
            name TEXT NOT NULL,
            printer_id INTEGER,
            is_shared INTEGER NOT NULL DEFAULT 0,
            is_active INTEGER NOT NULL DEFAULT 1,
            notes TEXT NOT NULL DEFAULT '',
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE cash_register_assignments (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cash_register_id INTEGER NOT NULL,
            terminal_id TEXT,
            cashier_id INTEGER,
            priority INTEGER NOT NULL DEFAULT 0,
            is_active INTEGER NOT NULL DEFAULT 1,
            assigned_by TEXT NOT NULL DEFAULT 'Admin',
            created_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE shifts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            terminal_id TEXT NOT NULL DEFAULT 'ADMIN',
            cash_register_id INTEGER NOT NULL DEFAULT 1,
            drawer_mode TEXT NOT NULL DEFAULT '${DrawerMode.sharedDrawer}',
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
          CREATE TABLE cashier_accountability_sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_code TEXT NOT NULL UNIQUE,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            terminal_id TEXT NOT NULL DEFAULT 'ADMIN',
            shift_id INTEGER,
            cash_register_id INTEGER,
            branch_name TEXT NOT NULL DEFAULT 'Cabang Utama',
            storage_type TEXT NOT NULL DEFAULT 'cash_box',
            storage_label TEXT NOT NULL DEFAULT 'Cash Box',
            opened_at TEXT NOT NULL,
            closed_at TEXT,
            session_state TEXT NOT NULL DEFAULT 'open',
            opening_cash REAL NOT NULL DEFAULT 0.0,
            cash_sales_net REAL NOT NULL DEFAULT 0.0,
            other_cash_in REAL NOT NULL DEFAULT 0.0,
            admin_cash_topup REAL NOT NULL DEFAULT 0.0,
            non_cash_sales_total REAL NOT NULL DEFAULT 0.0,
            cash_refunds REAL NOT NULL DEFAULT 0.0,
            approved_cash_expenses REAL NOT NULL DEFAULT 0.0,
            unverified_cash_expenses REAL NOT NULL DEFAULT 0.0,
            recognized_expected_cash REAL NOT NULL DEFAULT 0.0,
            provisional_expected_after_unverified REAL NOT NULL DEFAULT 0.0,
            cashier_counted_cash REAL,
            cashier_reported_deposit REAL NOT NULL DEFAULT 0.0,
            admin_verified_deposit REAL NOT NULL DEFAULT 0.0,
            recognized_difference REAL NOT NULL DEFAULT 0.0,
            deposit_status TEXT NOT NULL DEFAULT 'unsubmitted',
            discrepancy_status TEXT NOT NULL DEFAULT 'none',
            settlement_status TEXT NOT NULL DEFAULT 'unsettled',
            close_idempotency_key TEXT,
            notes TEXT NOT NULL DEFAULT '',
            updated_at TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE transactions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            invoice_number TEXT NOT NULL UNIQUE,
            date TEXT NOT NULL,
            cashier_id INTEGER NOT NULL,
            cashier_name TEXT NOT NULL,
            terminal_id TEXT NOT NULL DEFAULT 'ADMIN',
            cash_register_id INTEGER NOT NULL DEFAULT 1,
            idempotency_key TEXT,
            customer_id INTEGER,
            shift_id INTEGER,
            accountability_session_id INTEGER,
            customer_name TEXT NOT NULL,
            customer_phone TEXT,
            subtotal REAL NOT NULL,
            discount_total REAL NOT NULL,
            promo_free_value REAL NOT NULL DEFAULT 0.0,
            tax_amount REAL NOT NULL DEFAULT 0.0,
            promo_name TEXT NOT NULL DEFAULT '',
            promo_snapshot_json TEXT NOT NULL DEFAULT '',
            grand_total REAL NOT NULL,
            payment_method TEXT NOT NULL,
            credit_used REAL NOT NULL DEFAULT 0.0,
            cash_amount REAL NOT NULL DEFAULT 0.0,
            qris_amount REAL NOT NULL DEFAULT 0.0,
            transfer_amount REAL NOT NULL DEFAULT 0.0,
            kasbon_amount REAL NOT NULL DEFAULT 0.0,
            payment_breakdown_json TEXT NOT NULL DEFAULT '',
            amount_paid REAL NOT NULL,
            change_amount REAL NOT NULL,
            status TEXT NOT NULL,
            qr_code_payload TEXT NOT NULL,
            note TEXT,
            printer_snapshot_json TEXT NOT NULL DEFAULT ''
          )
        ''');

        await db.execute('''
          CREATE TABLE attendances (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            employee_id INTEGER NOT NULL,
            employee_name TEXT NOT NULL,
            timestamp TEXT NOT NULL,
            type TEXT NOT NULL,
            status TEXT NOT NULL,
            late_minutes INTEGER NOT NULL DEFAULT 0,
            challenge_code TEXT NOT NULL,
            validation_hash TEXT NOT NULL,
            photo_path TEXT NOT NULL,
            is_liveness_passed INTEGER NOT NULL DEFAULT 1,
            device_info TEXT NOT NULL DEFAULT '',
            is_corrected INTEGER NOT NULL DEFAULT 0,
            correction_note TEXT NOT NULL DEFAULT ''
          )
        ''');

        await db.execute('''
          CREATE TABLE audit_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TEXT NOT NULL,
            user_id INTEGER NOT NULL,
            user_name TEXT NOT NULL,
            user_role TEXT NOT NULL,
            action_type TEXT NOT NULL,
            module TEXT NOT NULL DEFAULT '',
            object_id TEXT NOT NULL DEFAULT '',
            before_value TEXT NOT NULL DEFAULT '',
            after_value TEXT NOT NULL DEFAULT '',
            details TEXT NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE store_settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
          )
        ''');
      },
    ),
  );

  try {
    // Legacy v12 permission map (without the 5 new v13 granular permissions)
    final legacyAdminJson = jsonEncode({
      'view_dashboard': true,
      'access_pos': true,
      'apply_discount': true,
      'void_transaction': true,
      'manage_products': true,
      'manage_stock': true,
      'manage_purchases': true,
      'view_reports': true,
      'view_cost_price': true,
      'view_profit': true,
      'manage_customers': true,
      'manage_service': true,
      'manage_printers': true,
      'manage_store_settings': true,
      'manage_employees': false,
      'open_cash_drawer': true,
    });
    final legacyCashierJson = jsonEncode({
      'view_dashboard': true,
      'access_pos': true,
      'manage_customers': true,
      'manage_employees': false,
    });

    await db.insert('users', {
      'id': 1,
      'name': 'Pemilik Toko',
      'username': 'owner',
      'role': AppRoles.owner,
      'permissions_json': legacyAdminJson,
      'is_active': 1,
    });
    await db.insert('users', {
      'id': 2,
      'name': 'Admin Operasional',
      'username': 'admin_ops',
      'role': AppRoles.admin,
      'permissions_json': legacyAdminJson,
      'is_active': 1,
    });
    await db.insert('users', {
      'id': 3,
      'name': 'Supervisor Toko',
      'username': 'spv',
      'role': AppRoles.supervisor,
      'permissions_json': jsonEncode({'view_dashboard': true, 'access_pos': true}),
      'is_active': 1,
    });
    await db.insert('users', {
      'id': 4,
      'name': 'Kasir Eks',
      'username': 'kasir_lama',
      'role': AppRoles.cashier,
      'permissions_json': legacyCashierJson,
      'is_active': 0, // Inactive historical cashier
    });

    await db.insert('cash_registers', {
      'id': 1,
      'register_code': 'REG-MAIN',
      'name': 'Laci Utama',
      'is_shared': 1,
      'is_active': 1,
      'created_at': '2026-12-01T08:00:00.000',
    });

    await db.insert('store_settings', {'key': 'store_name', 'value': 'TOKO PROD'});
    await db.insert('store_settings', {'key': 'shift_start_hour', 'value': '08:00'});
    await db.insert('store_settings', {'key': 'drawer_mode', 'value': DrawerMode.sharedDrawer});
    await db.insert('store_settings', {'key': 'store_utc_offset_minutes', 'value': '420'});

    // Duplicate same-day check-in for employee 4 on 2026-12-08 (buggy pre-v13 data)
    await db.insert('attendances', {
      'id': 10,
      'employee_id': 4,
      'employee_name': 'Kasir Eks',
      'timestamp': '2026-12-08T08:02:00.000',
      'type': 'masuk',
      'status': 'tepat_waktu',
      'late_minutes': 0,
      'challenge_code': 'DUP-1',
      'validation_hash': 'H10',
      'photo_path': '/tmp/a10.jpg',
      'is_liveness_passed': 1,
      'is_corrected': 0,
    });
    await db.insert('attendances', {
      'id': 11,
      'employee_id': 4,
      'employee_name': 'Kasir Eks',
      'timestamp': '2026-12-08T08:05:00.000',
      'type': 'masuk',
      'status': 'tepat_waktu',
      'late_minutes': 0,
      'challenge_code': 'ADMIN-CORRECTION',
      'validation_hash': 'H11',
      'photo_path': '',
      'is_liveness_passed': 1, // Legacy erroneous liveness flag on corrected entry
      'is_corrected': 1,
      'correction_note': 'Koreksi jam',
    });
    // Early morning WIB stored with Z UTC marker: 2026-12-09T17:30:00.000Z == 2026-12-10 00:30 WIB!
    await db.insert('attendances', {
      'id': 12,
      'employee_id': 3,
      'employee_name': 'Supervisor Toko',
      'timestamp': '2026-12-09T17:30:00.000Z',
      'type': 'masuk',
      'status': 'tepat_waktu',
      'late_minutes': 0,
      'challenge_code': 'UTC-WIB',
      'validation_hash': 'H12',
      'photo_path': '',
      'is_liveness_passed': 0,
      'is_corrected': 0,
    });

    await db.insert('shifts', {
      'id': 50,
      'cashier_id': 4,
      'cashier_name': 'Kasir Eks',
      'terminal_id': 'ADMIN',
      'cash_register_id': 1,
      'drawer_mode': DrawerMode.sharedDrawer,
      'start_time': '2026-12-08T08:10:00.000',
      'end_time': '2026-12-08T17:00:00.000',
      'starting_cash': 100000.0,
      'total_sales_cash': 250000.0,
      'actual_cash': 350000.0,
      'difference': 0.0,
      'status': 'closed',
      'note': 'Shift historis tertutup',
    });

    await db.insert('cashier_accountability_sessions', {
      'id': 70,
      'session_code': 'KAS-20261208-AAA',
      'cashier_id': 4,
      'cashier_name': 'Kasir Eks',
      'shift_id': 50,
      'cash_register_id': 1,
      'opened_at': '2026-12-08T08:10:00.000',
      'closed_at': '2026-12-08T17:00:00.000',
      'session_state': 'closed',
      'opening_cash': 100000.0,
      'cash_sales_net': 250000.0,
      'updated_at': '2026-12-08T17:00:00.000',
    });

    await db.insert('transactions', {
      'id': 90,
      'invoice_number': 'INV-20261208-001',
      'date': '2026-12-08T10:15:00.000',
      'cashier_id': 4,
      'cashier_name': 'Kasir Eks',
      'terminal_id': 'ADMIN',
      'cash_register_id': 1,
      'shift_id': 50,
      'accountability_session_id': 70,
      'customer_name': 'Pelanggan Umum',
      'subtotal': 250000.0,
      'discount_total': 0.0,
      'grand_total': 250000.0,
      'payment_method': 'tunai',
      'amount_paid': 250000.0,
      'change_amount': 0.0,
      'status': 'completed',
      'qr_code_payload': 'TRX|INV-20261208-001|250000',
    });
  } finally {
    await db.close();
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    DatabaseHelper.instance.debugInjectV13FailureHook = null;
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Tahap 1 — Models, Granular RBAC, Store Timezone & v12 -> v13 Production-Copy Migration', () {
    test('WorkDateHelper resolves store timezone dates & evaluates lateness accurately', () {
      // 17:30 UTC == 00:30 WIB (+420) next calendar day
      final utcEarlyWib = DateTime.utc(2026, 12, 9, 17, 30);
      expect(
        WorkDateHelper.resolveWorkDate(utcEarlyWib, storeUtcOffsetMinutes: 420),
        '2026-12-10',
      );
      expect(WorkDateHelper.previousWorkDate('2026-12-10'), '2026-12-09');
      expect(WorkDateHelper.nextWorkDate('2026-12-10'), '2026-12-11');

      // Lateness with 5m grace period
      final onTimeInGrace = DateTime(2026, 12, 10, 8, 5, 0);
      final resOk = WorkDateHelper.evaluateLateness(
        effectiveTimestamp: onTimeInGrace,
        shiftStartHour: '08:00',
        graceMinutes: 5,
      );
      expect(resOk.isLate, isFalse);
      expect(resOk.lateMinutes, 0);

      final lateAfterGrace = DateTime(2026, 12, 10, 8, 12, 0);
      final resLate = WorkDateHelper.evaluateLateness(
        effectiveTimestamp: lateAfterGrace,
        shiftStartHour: '08:00',
        graceMinutes: 5,
      );
      expect(resLate.isLate, isTrue);
      expect(resLate.lateMinutes, 12);
    });

    test('AttendanceModel never grants fake liveness verification to Admin proxy entries', () {
      final adminAtt = AttendanceModel(
        employeeId: 4,
        employeeName: 'Kasir A',
        timestamp: DateTime(2026, 12, 10, 8, 0),
        type: 'masuk',
        status: 'tepat_waktu',
        challengeCode: 'ADMIN-COLLECTIVE-1',
        validationHash: 'H-ADM',
        photoPath: '',
        attendanceMethod: AttendanceMethod.adminCollective,
        isLivenessPassed: true, // Caller tries to pass true -> must be stripped!
        recordedByUserId: 2,
        recordedByUserName: 'Admin Ops',
        recordedAt: DateTime(2026, 12, 10, 10, 15),
      );
      expect(adminAtt.isLivenessPassed, isFalse);
      expect(adminAtt.verificationStatus, AttendanceVerificationStatus.adminVerified);
      expect(adminAtt.isAdminProxy, isTrue);
      expect(adminAtt.workDate, '2026-12-10');
    });

    test('v12 -> v13 migration tested on copy of simulated production DB (backup, dedup, TZ, RBAC, rollback)', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final prodSnapshotPath = p.join(dbDir, 'prod_v12_master_snapshot.db');
      final workingCopyPath = p.join(dbDir, 'prod_v12_working_copy.db');
      final rollbackCopyPath = p.join(dbDir, 'prod_v12_rollback_copy.db');
      await _deleteArtifacts(prodSnapshotPath);
      await _deleteArtifacts(workingCopyPath);
      await _deleteArtifacts(rollbackCopyPath);

      await _seedProductionLikeV12Database(prodSnapshotPath);

      // Copy production DB before touching live database (mandatory safety protocol)
      await File(prodSnapshotPath).copy(workingCopyPath);
      await File(prodSnapshotPath).copy(rollbackCopyPath);

      // 1. Test automatic rollback if v13 crashes mid-upgrade
      DatabaseHelper.instance.debugInjectV13FailureHook = () {
        throw StateError('Simulated mid-v13 failure');
      };
      await expectLater(
        () => DatabaseHelper.instance.openTestDatabase(
          path: rollbackCopyPath,
          deleteIfExists: false,
        ),
        throwsA(isA<StateError>()),
      );
      DatabaseHelper.instance.debugInjectV13FailureHook = null;
      await DatabaseHelper.instance.closeTestDatabase();

      // Verify rolled-back copy restored to untouched v12
      final restoredDb = await databaseFactoryFfi.openDatabase(
        rollbackCopyPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        expect(Sqflite.firstIntValue(await restoredDb.rawQuery('PRAGMA user_version')), 12);
        expect(
          Sqflite.firstIntValue(await restoredDb.rawQuery('SELECT COUNT(*) FROM attendances')),
          3,
        );
      } finally {
        await restoredDb.close();
      }

      // 2. Migrate working copy v12 -> v13
      final upgraded = await DatabaseHelper.instance.openTestDatabase(
        path: workingCopyPath,
        deleteIfExists: false,
      );
      expect(DatabaseHelper.dbVersion, 13);
      expect(Sqflite.firstIntValue(await upgraded.rawQuery('PRAGMA user_version')), 13);
      final integ = await upgraded.rawQuery('PRAGMA integrity_check');
      expect(integ.first.values.first.toString().toLowerCase(), 'ok');
      expect(await upgraded.rawQuery('PRAGMA foreign_key_check'), isEmpty);

      // Verify pre-v13 backup file exists and remains v12
      final preV13BackupPath = p.join(dbDir, 'prod_v12_working_copy_pre_v13_backup.db');
      expect(await File(preV13BackupPath).exists(), isTrue);
      final backupDb = await databaseFactoryFfi.openDatabase(
        preV13BackupPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        expect(Sqflite.firstIntValue(await backupDb.rawQuery('PRAGMA user_version')), 12);
      } finally {
        await backupDb.close();
      }

      // 3. Zero row loss + non-destructive deduplication + no fake liveness
      expect(
        Sqflite.firstIntValue(await upgraded.rawQuery('SELECT COUNT(*) FROM attendances')),
        3,
      );
      final att10 = (await upgraded.query('attendances', where: 'id = 10')).first;
      final att11 = (await upgraded.query('attendances', where: 'id = 11')).first;
      final att12 = (await upgraded.query('attendances', where: 'id = 12')).first;

      // Corrected entry #11 won dedup, #10 marked superseded (not deleted), #11 stripped fake liveness!
      expect(att10['is_superseded'], 1);
      expect(att11['is_superseded'], 0);
      expect(att11['attendance_method'], AttendanceMethod.adminCorrection);
      expect(att11['is_liveness_passed'], 0);
      expect(att11['verification_status'], AttendanceVerificationStatus.corrected);
      expect(att11['work_date'], '2026-12-08');

      // #12 UTC 17:30Z resolved in WIB (+420) to 2026-12-10, fallback (no camera liveness)
      expect(att12['work_date'], '2026-12-10');
      expect(att12['is_liveness_passed'], 0);
      expect(att12['verification_status'], AttendanceVerificationStatus.verifiedFallback);

      // Dedup wrote audit log
      final dedupLogs = await upgraded.query(
        'audit_logs',
        where: "action_type = 'migrasi_dedup_absensi'",
      );
      expect(dedupLogs.length, 1);

      // Partial unique index rejects duplicate active check-in on same employee+work_date+type
      await expectLater(
        () => upgraded.insert('attendances', {
          'employee_id': 4,
          'employee_name': 'Kasir Eks',
          'timestamp': '2026-12-08T09:00:00.000',
          'work_date': '2026-12-08',
          'type': 'masuk',
          'status': 'tepat_waktu',
          'challenge_code': 'NEW-DUP',
          'validation_hash': 'HX',
          'photo_path': '',
          'is_superseded': 0,
        }),
        throwsException,
      );

      // 4. Shifts, transactions & accountability sessions preserved cleanly (no fake attendance_id)
      final s50 = (await upgraded.query('shifts', where: 'id = 50')).first;
      expect(s50['work_date'], '2026-12-08');
      expect(s50['opened_by_user_id'], 4);
      expect(s50['closed_by_user_id'], 4);
      expect(s50['attendance_id'], isNull);

      // 5. Legacy v12 permissions_json seamlessly grants new granular permissions per role
      final users = await DatabaseHelper.instance.getUsers(includeInactive: true);
      final adminUser = users.firstWhere((u) => u.id == 2);
      final spvUser = users.firstWhere((u) => u.id == 3);
      final inactiveCashier = users.firstWhere((u) => u.id == 4);
      expect(adminUser.canViewAllAttendance, isTrue);
      expect(adminUser.canRecordCollectiveAttendance, isTrue);
      expect(adminUser.canCorrectAttendance, isTrue);
      expect(adminUser.canManageOthersShifts, isTrue);
      expect(adminUser.hasPermission(AppPermissions.manageEmployees), isFalse);
      expect(spvUser.canViewAllAttendance, isTrue);
      expect(spvUser.canRecordCollectiveAttendance, isTrue);
      expect(spvUser.canCorrectAttendance, isFalse);
      expect(spvUser.canManageOthersShifts, isTrue);
      expect(inactiveCashier.isActive, isFalse);
      expect(inactiveCashier.canRecordCollectiveAttendance, isFalse);

      // 6. Verify SettingsProvider loads strict defaults
      final settingsProv = SettingsProvider();
      await settingsProv.loadSettings();
      expect(settingsProv.attendanceRequiredBeforeShift, AttendancePolicyMode.strict);
      expect(settingsProv.shiftRequireCloseBeforeCheckout, isTrue);
      expect(settingsProv.storeUtcOffsetMinutes, 420);

      // 7. Fresh production snapshot remained untouched at v12
      final origVerify = await databaseFactoryFfi.openDatabase(
        prodSnapshotPath,
        options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
      );
      try {
        expect(Sqflite.firstIntValue(await origVerify.rawQuery('PRAGMA user_version')), 12);
      } finally {
        await origVerify.close();
      }
    });

    test('fresh v13 install seeds strict policies & supports all updated v13 models', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final db = await DatabaseHelper.instance.database;
      expect(Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version')), 13);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);

      final reqShift = await DatabaseHelper.instance.getSetting('attendance_required_before_shift');
      expect(reqShift, AttendancePolicyMode.strict);

      final s = ShiftModel(
        cashierId: 3,
        cashierName: 'Kasir 1',
        attendanceId: 99,
        startTime: DateTime(2026, 12, 10, 8, 5),
        startingCash: 100000,
        openedByUserId: 1,
        openedByUserName: 'Pemilik',
      );
      final sMap = s.toMap();
      expect(sMap['attendance_id'], 99);
      expect(sMap['work_date'], '2026-12-10');
      expect(sMap['opened_by_user_id'], 1);

      final trx = TransactionModel(
        invoiceNumber: 'INV-V13-1',
        date: DateTime(2026, 12, 10, 9, 0),
        cashierId: 3,
        cashierName: 'Kasir 1',
        attendanceId: 99,
        shiftId: 1,
        subtotal: 50000,
        grandTotal: 50000,
        amountPaid: 50000,
      );
      expect(trx.toMap()['attendance_id'], 99);

      final acct = CashierAccountabilitySessionModel(
        sessionCode: 'KAS-V13-1',
        cashierId: 3,
        cashierName: 'Kasir 1',
        attendanceId: 99,
        openedAt: DateTime(2026, 12, 10, 8, 5),
      );
      expect(acct.toMap()['attendance_id'], 99);
      expect(acct.toApiJson()['attendance_id'], 99);
    });
  });
}
