import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/attendance_shift_dao.dart';
import 'package:kasirtoko/database/cashier_accountability_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/attendance_shift_models.dart';
import 'package:kasirtoko/models/cash_register.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';
import 'package:kasirtoko/utils/work_date_helper.dart';

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await DateHelper.ensureInitialized();
  });

  setUp(() async {
    final dbDir = await databaseFactoryFfi.getDatabasesPath();
    SecurityHelper.configureForTesting(
      pepperProvider: InMemoryPepperProvider(Uint8List.fromList(List.filled(32, 21))),
      iterations: 50000,
    );
    await DatabaseHelper.instance.openTestDatabase(path: '$dbDir/phase4_dao_integration.db');
  });

  tearDown(() async {
    SecurityHelper.resetTestConfiguration();
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Tahap 2 — Integrated Attendance, Shift, Cross-Midnight & Multi-Cashier DAO', () {
    test('strict attendance policy blocks un-checked-in shift open & supports audited Admin authorization without fake liveness', () async {
      final users = await DatabaseHelper.instance.getUsers();
      final owner = users.firstWhere((u) => u.role == AppRoles.owner);
      final kasir = users.firstWhere((u) => u.username == 'kasir');
      final now = DateTime.now();

      // 1. Without check-in & without Admin override -> strictly blocked
      await expectLater(
        () => DatabaseHelper.instance.openShift(
          ShiftModel(
            cashierId: kasir.id!,
            cashierName: kasir.name,
            terminalId: 'ADMIN',
            cashRegisterId: 1,
            startTime: now,
            startingCash: 100000,
          ),
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('ATTENDANCE_REQUIRED'),
        )),
      );

      // 2. Cashier cannot self-authorize bypass
      await expectLater(
        () => DatabaseHelper.instance.openShift(
          ShiftModel(
            cashierId: kasir.id!,
            cashierName: kasir.name,
            terminalId: 'ADMIN',
            cashRegisterId: 1,
            startTime: now,
            startingCash: 100000,
          ),
          adminAuthorizer: kasir,
          adminOverrideReason: 'Self bypass attempt',
        ),
        throwsStateError,
      );

      // 3. Owner authorizes kasir shift open -> creates audited shift_auth_override attendance (isLivenessPassed=false) + binds shift.attendance_id
      final shiftId = await DatabaseHelper.instance.openShift(
        ShiftModel(
          cashierId: kasir.id!,
          cashierName: kasir.name,
          terminalId: 'ADMIN',
          cashRegisterId: 1,
          startTime: now,
          startingCash: 100000,
        ),
        adminAuthorizer: owner,
        adminOverrideReason: 'Karyawan HP rusak, masuk pukul 08:00 disaksikan Owner',
      );

      final openShift = (await DatabaseHelper.instance.getOpenShifts()).firstWhere((s) => s.id == shiftId);
      expect(openShift.attendanceId, isNotNull);
      expect(openShift.openedByUserId, owner.id);

      final kasirAtt = await DatabaseHelper.instance.getLatestAttendanceForEmployee(kasir.id!);
      expect(kasirAtt, isNotNull);
      expect(kasirAtt!.id, openShift.attendanceId);
      expect(kasirAtt.attendanceMethod, AttendanceMethod.shiftAuthOverride);
      expect(kasirAtt.isLivenessPassed, isFalse);
      expect(kasirAtt.verificationStatus, AttendanceVerificationStatus.adminVerified);
      expect(kasirAtt.recordedByUserId, owner.id);
    });

    test('collective batch attendance supports backdated times after morning transactions, transparent partial & atomic rollback', () async {
      final db = await DatabaseHelper.instance.database;
      final dao = AttendanceShiftDao();

      final adminRaw = UserModel(
        name: 'Admin Ops',
        username: 'admin_ops2',
        role: AppRoles.admin, // Default role permissions (manageEmployees=false, recordCollectiveAttendance=true)
      );
      final adminId = await DatabaseHelper.instance.insertUser(adminRaw);
      final admin = adminRaw.copyWith(id: adminId);

      final users = await DatabaseHelper.instance.getUsers();
      final owner = users.firstWhere((u) => u.role == AppRoles.owner);
      final kasir = users.firstWhere((u) => u.username == 'kasir');
      final gudang = users.firstWhere((u) => u.username == 'gudang');
      final teknisi = users.firstWhere((u) => u.username == 'teknisi');

      final day = DateTime(2026, 12, 10);
      final t0800 = DateTime(day.year, day.month, day.day, 8, 0);
      final t1030 = DateTime(day.year, day.month, day.day, 10, 30);

      // Owner checks in at 08:00 & opens shift + makes a sale at 10:30 (raising system MAX timestamp)
      await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: owner.id!,
          employeeName: owner.name,
          timestamp: t0800,
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'SELF-OWN',
          validationHash: '#H1',
          photoPath: '',
        ),
      );
      final sId = await DatabaseHelper.instance.openShift(
        ShiftModel(
          cashierId: owner.id!,
          cashierName: owner.name,
          startTime: t0800,
          startingCash: 50000,
        ),
      );
      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(code: 'COL-1', name: 'Item Pagi', sellingPrice: 20000, costPrice: 10000, stock: 10),
      );
      await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-PAGI-1',
          date: t1030,
          cashierId: owner.id!,
          cashierName: owner.name,
          shiftId: sId,
          subtotal: 20000,
          grandTotal: 20000,
          amountPaid: 20000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'COL-1',
              productName: 'Item Pagi',
              unitName: 'Pcs',
              qty: 1,
              unitPrice: 20000,
              subtotal: 20000,
            ),
          ],
        ),
      );

      // Atomic mode: owner already present -> entire batch rolls back transparently while showing per-item detail
      final atomicRes = await dao.recordCollectiveAttendanceByAdmin(
        actor: admin,
        atomic: true,
        entries: [
          CollectiveAttendanceEntryInput(
            employeeId: owner.id!,
            type: 'masuk',
            effectiveTimestamp: t0800,
            notes: 'Duplikat owner',
          ),
          CollectiveAttendanceEntryInput(
            employeeId: kasir.id!,
            type: 'masuk',
            effectiveTimestamp: t0800,
            notes: 'Sudah hadir pagi',
          ),
        ],
      );
      expect(atomicRes.atomic, isTrue);
      expect(atomicRes.rolledBack, isTrue);
      expect(atomicRes.createdCount, 0);
      expect(atomicRes.skippedCount, 1);
      expect(atomicRes.items.first.outcome, CollectiveAttendanceItemOutcome.skippedAlreadyPresent);
      // Verify kasir was rolled back too
      final kasirAfterAtomic = await DatabaseHelper.instance.getAttendancesTodayForEmployee(kasir.id!, day);
      expect(kasirAfterAtomic, isEmpty);

      // Transparent non-atomic mode: Owner skipped (already present), Kasir & Gudang & Teknisi backdated 08:00 succeed despite 10:30 transaction!
      final batchRes = await dao.recordCollectiveAttendanceByAdmin(
        actor: admin,
        atomic: false,
        entries: [
          CollectiveAttendanceEntryInput(
            employeeId: owner.id!,
            type: 'masuk',
            effectiveTimestamp: t0800,
            notes: 'Sudah hadir',
          ),
          CollectiveAttendanceEntryInput(
            employeeId: kasir.id!,
            type: 'masuk',
            effectiveTimestamp: t0800,
            notes: 'Absen kolektif pagi',
          ),
          CollectiveAttendanceEntryInput(
            employeeId: gudang.id!,
            type: 'masuk',
            effectiveTimestamp: DateTime(day.year, day.month, day.day, 8, 20),
            notes: 'Masuk gudang',
          ),
          CollectiveAttendanceEntryInput(
            employeeId: teknisi.id!,
            type: 'masuk',
            status: 'izin',
            effectiveTimestamp: DateTime(day.year, day.month, day.day, 9, 0),
            notes: 'Izin urusan keluarga',
          ),
        ],
      );

      expect(batchRes.rolledBack, isFalse);
      expect(batchRes.createdCount, 3);
      expect(batchRes.skippedCount, 1);
      expect(batchRes.failedCount, 0);

      final kasirAtt = (await DatabaseHelper.instance.getAttendancesTodayForEmployee(kasir.id!, day)).first;
      expect(kasirAtt.attendanceMethod, AttendanceMethod.adminCollective);
      expect(kasirAtt.isLivenessPassed, isFalse);
      expect(kasirAtt.verificationStatus, AttendanceVerificationStatus.adminVerified);
      expect(kasirAtt.recordedByUserId, admin.id);
      expect(kasirAtt.workDate, '2026-12-10');

      final gudangAtt = (await DatabaseHelper.instance.getAttendancesTodayForEmployee(gudang.id!, day)).first;
      expect(gudangAtt.isLate, isTrue);
      expect(gudangAtt.lateMinutes, 20);

      // Admin (with default manageEmployees == false!) CAN correct attendance time/status; Supervisor CANNOT!
      final spv = users.firstWhere((u) => u.username == 'supervisor');
      await expectLater(
        () => DatabaseHelper.instance.correctAttendanceByAdmin(
          attendanceId: gudangAtt.id!,
          newStatus: 'tepat_waktu',
          newLateMinutes: 0,
          correctionNote: 'Coba koreksi spv',
          admin: spv,
        ),
        throwsStateError,
      );

      await DatabaseHelper.instance.correctAttendanceByAdmin(
        attendanceId: gudangAtt.id!,
        newStatus: 'tepat_waktu',
        newLateMinutes: 0,
        newEffectiveTimestamp: DateTime(day.year, day.month, day.day, 8, 0),
        correctionNote: 'Bongkar muatan mulai 08:00',
        admin: admin,
      );
      final fixedGudang = (await db.query('attendances', where: 'id = ?', whereArgs: [gudangAtt.id])).first;
      expect(fixedGudang['status'], 'tepat_waktu');
      expect(fixedGudang['is_corrected'], 1);
      expect(fixedGudang['is_liveness_passed'], 0);

      // Close Owner's open shift before checking out
      await DatabaseHelper.instance.closeShift(sId, 70000, 0, 'Tutup pagi');
    });

    test('cross-midnight shift preserves work_date across midnight, blocks self check-out while shift open, allows after close', () async {
      final users = await DatabaseHelper.instance.getUsers();
      final kasir = users.firstWhere((u) => u.username == 'kasir');
      await DatabaseHelper.instance.setSetting('shift_start_hour', '20:00');

      // Base future night so no clock drift from prior tests
      final futureBase = DateTime.now().add(const Duration(days: 2));
      final nightInTime = DateTime(futureBase.year, futureBase.month, futureBase.day, 22, 0);
      final expectedNightWd = WorkDateHelper.resolveWorkDate(nightInTime);

      final inId = await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: kasir.id!,
          employeeName: kasir.name,
          timestamp: nightInTime,
          type: 'masuk',
          status: 'terlambat',
          lateMinutes: 120,
          challengeCode: 'NIGHT-IN',
          validationHash: '#H-NIGHT',
          photoPath: '',
        ),
      );

      // Open shift 15 minutes past midnight (next calendar day 00:15!)
      final postMidnightOpen = DateTime(futureBase.year, futureBase.month, futureBase.day + 1, 0, 15);
      final shiftId = await DatabaseHelper.instance.openShift(
        ShiftModel(
          cashierId: kasir.id!,
          cashierName: kasir.name,
          startTime: postMidnightOpen,
          startingCash: 100000,
        ),
      );
      final openShift = (await DatabaseHelper.instance.getOpenShifts()).firstWhere((s) => s.id == shiftId);
      expect(openShift.attendanceId, inId);
      expect(openShift.workDate, expectedNightWd);

      // Attempt self check-out at 02:00 BEFORE closing shift -> BLOCKED
      final postMidnightOut = DateTime(futureBase.year, futureBase.month, futureBase.day + 1, 2, 0);
      await expectLater(
        () => DatabaseHelper.instance.insertAttendance(
          AttendanceModel(
            employeeId: kasir.id!,
            employeeName: kasir.name,
            timestamp: postMidnightOut,
            type: 'pulang',
            status: 'pulang',
            challengeCode: 'NIGHT-OUT-FAIL',
            validationHash: '#H-OUT-1',
            photoPath: '',
          ),
        ),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('SHIFT_OPEN_CHECKOUT_BLOCKED'),
        )),
      );

      // Close shift cleanly, then check-out -> binds cleanly to yesterday's night work_date!
      await DatabaseHelper.instance.closeShift(shiftId, 100000, 0, 'Selesai jaga malam');
      final outId = await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: kasir.id!,
          employeeName: kasir.name,
          timestamp: postMidnightOut.add(const Duration(minutes: 5)),
          type: 'pulang',
          status: 'pulang',
          challengeCode: 'NIGHT-OUT-OK',
          validationHash: '#H-OUT-2',
          photoPath: '',
        ),
      );
      final db = await DatabaseHelper.instance.database;
      final outRow = (await db.query('attendances', where: 'id = ?', whereArgs: [outId])).first;
      expect(outRow['work_date'], expectedNightWd);
    });

    test('SHARED_DRAWER tracks each cashier attendance & accountability separately without mutating opener shift.attendance_id', () async {
      final db = await DatabaseHelper.instance.database;
      final dao = AttendanceShiftDao();
      final users = await DatabaseHelper.instance.getUsers();
      final owner = users.firstWhere((u) => u.role == AppRoles.owner);
      final kasir = users.firstWhere((u) => u.username == 'kasir');
      final gudang = users.firstWhere((u) => u.username == 'gudang');

      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(code: 'SH-ATT-1', name: 'Produk Bersama', sellingPrice: 30000, costPrice: 15000, stock: 50),
      );
      final base = DateTime.now().add(const Duration(days: 5));
      final t0800 = DateTime(base.year, base.month, base.day, 8, 0);
      final expectedWd = WorkDateHelper.resolveWorkDate(t0800);

      // Owner checks in & opens SHARED_DRAWER shift
      final ownerAttId = await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: owner.id!,
          employeeName: owner.name,
          timestamp: t0800,
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'SH-OWN-IN',
          validationHash: '#HO',
          photoPath: '',
        ),
      );
      final sharedShiftId = await DatabaseHelper.instance.openShift(
        ShiftModel(
          cashierId: owner.id!,
          cashierName: owner.name,
          terminalId: 'ADMIN',
          cashRegisterId: 1,
          startTime: t0800.add(const Duration(minutes: 5)),
          startingCash: 100000,
        ),
      );

      // Co-cashier without check-in tries to ring transaction on SHARED_DRAWER -> blocked under strict!
      await expectLater(
        () => DatabaseHelper.instance.insertTransaction(
          TransactionModel(
            invoiceNumber: 'INV-SH-BLOCKED',
            date: t0800.add(const Duration(minutes: 10)),
            cashierId: kasir.id!,
            cashierName: kasir.name,
            shiftId: sharedShiftId,
            subtotal: 30000,
            grandTotal: 30000,
            amountPaid: 30000,
            items: [
              TransactionItemModel(
                productId: prodId,
                productCode: 'SH-ATT-1',
                productName: 'Produk Bersama',
                unitName: 'Pcs',
                qty: 1,
                unitPrice: 30000,
                subtotal: 30000,
              ),
            ],
          ),
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'msg', contains('ATTENDANCE_REQUIRED'))),
      );

      // Kasir B checks in independently & Gudang C checks in without opening shift
      final kasirAttId = await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: kasir.id!,
          employeeName: kasir.name,
          timestamp: t0800.add(const Duration(minutes: 10)),
          type: 'masuk',
          status: 'terlambat',
          lateMinutes: 10,
          challengeCode: 'SH-KAS-IN',
          validationHash: '#HK',
          photoPath: '',
        ),
      );
      await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: gudang.id!,
          employeeName: gudang.name,
          timestamp: t0800.add(const Duration(minutes: 20)),
          type: 'masuk',
          status: 'terlambat',
          lateMinutes: 20,
          challengeCode: 'SH-GDG-IN',
          validationHash: '#HG',
          photoPath: '',
        ),
      );

      // Owner rings 1 sale, Kasir B rings 1 sale on the SAME SHARED_DRAWER shift
      final ownerTrxId = await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-SH-OWN-1',
          date: t0800.add(const Duration(minutes: 25)),
          cashierId: owner.id!,
          cashierName: owner.name,
          shiftId: sharedShiftId,
          subtotal: 30000,
          grandTotal: 30000,
          amountPaid: 30000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'SH-ATT-1',
              productName: 'Produk Bersama',
              unitName: 'Pcs',
              qty: 1,
              unitPrice: 30000,
              subtotal: 30000,
            ),
          ],
        ),
      );
      final kasirTrxId = await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-SH-KAS-1',
          date: t0800.add(const Duration(minutes: 30)),
          cashierId: kasir.id!,
          cashierName: kasir.name,
          shiftId: sharedShiftId,
          subtotal: 60000,
          grandTotal: 60000,
          amountPaid: 60000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'SH-ATT-1',
              productName: 'Produk Bersama',
              unitName: 'Pcs',
              qty: 2,
              unitPrice: 30000,
              subtotal: 60000,
            ),
          ],
        ),
      );

      // Verify: shift.attendance_id remains strictly Owner's (opener), while transactions & accountability carry each cashier's own attendance_id!
      final shiftRow = (await db.query('shifts', where: 'id = ?', whereArgs: [sharedShiftId])).first;
      expect(shiftRow['attendance_id'], ownerAttId);

      final ownerTrxRow = (await db.query('transactions', where: 'id = ?', whereArgs: [ownerTrxId])).first;
      final kasirTrxRow = (await db.query('transactions', where: 'id = ?', whereArgs: [kasirTrxId])).first;
      expect(ownerTrxRow['attendance_id'], ownerAttId);
      expect(kasirTrxRow['attendance_id'], kasirAttId);
      expect(kasirTrxRow['shift_id'], sharedShiftId);
      expect(
        kasirTrxRow['accountability_session_id'],
        isNot(ownerTrxRow['accountability_session_id']),
      );

      final kasirAcct = await CashierAccountabilityDao().getOpenSessionForCashier(kasir.id!);
      expect(kasirAcct?.attendanceId, kasirAttId);

      // Verify Dashboard Operations Snapshot for expectedWd
      final snap = await dao.getDailyOperationsDashboardSnapshot(workDate: expectedWd);
      expect(snap.presentCount, 3); // owner, kasir, gudang
      expect(snap.lateCount, 2); // kasir, gudang
      expect(snap.nonShiftWorkingCount, 1); // gudang
      expect(snap.activeCashierShiftsCount, 1);
      expect(snap.notCheckedOutCount, 3);
      final breakdowns = snap.sharedShiftBreakdowns[sharedShiftId] ?? [];
      expect(breakdowns.length, 2);
      expect(breakdowns.firstWhere((b) => b.cashierId == kasir.id!).totalSales, 60000);
      expect(breakdowns.firstWhere((b) => b.cashierId == kasir.id!).attendanceId, kasirAttId);
      expect(breakdowns.firstWhere((b) => b.cashierId == owner.id!).totalSales, 30000);
      expect(breakdowns.firstWhere((b) => b.cashierId == owner.id!).attendanceId, ownerAttId);
    });

    test('INDIVIDUAL_DRAWER eliminates cross-cashier shift fallback leakage & supports Admin force close + checkout', () async {
      final users = await DatabaseHelper.instance.getUsers();
      final owner = users.firstWhere((u) => u.role == AppRoles.owner);
      final kasir = users.firstWhere((u) => u.username == 'kasir');
      final spv = users.firstWhere((u) => u.username == 'supervisor');

      await DatabaseHelper.instance.setDrawerMode(DrawerMode.individualDrawer, actor: owner);
      final reg2Id = await DatabaseHelper.instance.insertCashRegister(
        CashRegisterModel(registerCode: 'REG-02', name: 'Laci Kasir 2'),
      );
      await DatabaseHelper.instance.saveCashRegisterAssignment(
        CashRegisterAssignmentModel(cashRegisterId: 1, cashierId: owner.id!, priority: 10),
      );
      await DatabaseHelper.instance.saveCashRegisterAssignment(
        CashRegisterAssignmentModel(cashRegisterId: reg2Id, cashierId: kasir.id!, priority: 10),
      );

      final now = DateTime.now();
      await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: kasir.id!,
          employeeName: kasir.name,
          timestamp: now,
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'IND-K',
          validationHash: '#HK',
          photoPath: '',
        ),
      );
      final kasirShiftId = await DatabaseHelper.instance.openShift(
        ShiftModel(
          cashierId: kasir.id!,
          cashierName: kasir.name,
          terminalId: 'ADMIN',
          cashRegisterId: reg2Id,
          startTime: now.add(const Duration(seconds: 1)),
          startingCash: 100000,
        ),
      );

      // CRITICAL FIX: Owner & Supervisor do NOT have open shift -> getCurrentOpenShift MUST return null, NEVER kasir's shift!
      final ownerCur = await DatabaseHelper.instance.getCurrentOpenShift(
        cashierId: owner.id,
        terminalId: 'ADMIN',
      );
      final spvCur = await DatabaseHelper.instance.getCurrentOpenShift(
        cashierId: spv.id,
        terminalId: 'ADMIN',
      );
      final kasirCur = await DatabaseHelper.instance.getCurrentOpenShift(
        cashierId: kasir.id,
        terminalId: 'ADMIN',
      );
      expect(ownerCur, isNull);
      expect(spvCur, isNull);
      expect(kasirCur?.id, kasirShiftId);

      // Admin force closes shift & records check-out atomically
      final forceRes = await AttendanceShiftDao().adminForceCloseShiftAndCheckout(
        shiftId: kasirShiftId,
        admin: owner,
        actualCash: 100000,
        note: 'Kasir lupa tutup shift sebelum pulang',
        alsoRecordCheckOut: true,
        checkOutTimestamp: DateTime.now().add(const Duration(seconds: 2)),
      );
      expect(forceRes.closedShift.status, 'closed');
      expect(forceRes.closedShift.closeReason, ShiftCloseReason.adminForceClose);
      expect(forceRes.closedShift.closedByUserId, owner.id);
      expect(forceRes.checkOutAttendanceId, isNotNull);
    });
  });
}
