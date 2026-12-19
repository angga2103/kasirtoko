import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/cashier_accountability_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/cash_register.dart';
import 'package:kasirtoko/models/cashier_accountability.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/attendance_provider.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/attendance/attendance_history_screen.dart';
import 'package:kasirtoko/screens/cash_flow/shift_screen.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _TestAuth extends AuthProvider {
  final UserModel _user;
  final List<UserModel> _all;
  _TestAuth(this._user, [List<UserModel>? all]) : _all = all ?? [_user];

  @override
  UserModel? get currentUser => _user;

  @override
  List<UserModel> get activeUsers => _all;

  @override
  bool get isLoggedIn => true;

  @override
  bool hasPermission(String permissionKey) =>
      _user.isOwnerOrAdmin || _user.hasPermission(permissionKey);

  @override
  Future<void> logAction(
    String actionType,
    String details, {
    String? module,
    String objectId = '',
    String beforeValue = '',
    String afterValue = '',
  }) async {}
}

class _TestServerProvider extends PosServerProvider {}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 5 — Unified Close & 1-Dialog Inline Deposit/Discrepancy Audit', () {
    test('Owner unified close auto-approves expense, closes shift & KAS, and marks settled', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final ownerRaw = UserModel(
        name: 'Pemilik Toko',
        pin: '123456',
        role: AppRoles.owner,
        permissions: AppPermissions.allTrue(),
      );
      final ownerId = await DatabaseHelper.instance.insertUser(ownerRaw);
      final owner = ownerRaw.copyWith(id: ownerId);

      await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: ownerId,
          employeeName: owner.name,
          timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'TEST',
          validationHash: 'TEST',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );

      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'U-01',
          name: 'Teh Botol',
          sellingPrice: 50000,
          costPrice: 30000,
          stock: 20,
        ),
      );

      final cashFlow = CashFlowProvider();
      await cashFlow.startShift(
        cashierId: ownerId,
        cashierName: owner.name,
        startingCash: 100000,
      );
      final sess = cashFlow.activeAccountabilitySession!;

      await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-UNI-1',
          date: DateTime.now(),
          cashierId: ownerId,
          cashierName: owner.name,
          shiftId: cashFlow.currentShift!.id,
          accountabilitySessionId: sess.id,
          subtotal: 50000,
          grandTotal: 50000,
          paymentMethod: 'tunai',
          amountPaid: 50000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'U-01',
              productName: 'Teh Botol',
              unitName: 'pcs',
              qty: 1,
              unitPrice: 50000,
              subtotal: 50000,
            ),
          ],
        ),
      );

      final dao = CashierAccountabilityDao();
      await dao.submitCashExpense(
        cashierId: ownerId,
        cashierName: owner.name,
        category: 'Plastik',
        amount: 10000,
        note: 'Beli plastik kresek',
        accountabilitySessionId: sess.id,
        submittedByAdmin: false,
      );

      await cashFlow.checkOpenShift(cashierId: ownerId, terminalId: 'ADMIN');
      final res = await cashFlow.endShiftUnified(
        actor: owner,
        actualCashCount: 140000, // 100k + 50k - 10k approved expense
        note: '',
        ownerSelfConfirm: true,
        approvePendingExpensesOnSelfConfirm: true,
      );

      expect(res['shift'], isNotNull);
      expect((res['shift'] as ShiftModel).isOpen, isFalse);
      final closedSess = res['closedSession'] as CashierAccountabilitySessionModel;
      expect(closedSess.isOpen, isFalse);
      expect(closedSess.approvedCashExpenses, 10000);
      expect(closedSess.adminVerifiedDeposit, 140000);
      expect(closedSess.depositStatus, DepositStatus.accepted);
      expect(closedSess.settlementStatus, SettlementStatus.settled);
      expect(res['autoConfirmedDeposit'], isTrue);
      expect(cashFlow.isShiftOpen, isFalse);
      expect(cashFlow.isAccountabilityOpen, isFalse);
    });

    test('SHARED_DRAWER cashier closes personal accountability without closing shared drawer shift', () async {
      await DatabaseHelper.instance.openTestDatabase();
      await DatabaseHelper.instance.setSetting('drawer_mode', DrawerMode.sharedDrawer);

      final adminRaw = UserModel(
        name: 'Admin Toko',
        pin: '9999',
        role: AppRoles.admin,
        permissions: AppPermissions.allTrue(),
      );
      final adminId = await DatabaseHelper.instance.insertUser(adminRaw);
      final admin = adminRaw.copyWith(id: adminId);

      final budiRaw = UserModel(
        name: 'Kasir Budi',
        pin: '1111',
        role: AppRoles.cashier,
        permissions: AppPermissions.defaultForRole(AppRoles.cashier),
      );
      final budiId = await DatabaseHelper.instance.insertUser(budiRaw);
      final budi = budiRaw.copyWith(id: budiId);

      for (final u in [admin, budi]) {
        await DatabaseHelper.instance.insertAttendance(
          AttendanceModel(
            employeeId: u.id!,
            employeeName: u.name,
            timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'TEST',
            validationHash: 'TEST',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
      }

      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'U-02',
          name: 'Gula Pasir',
          sellingPrice: 15000,
          costPrice: 12000,
          stock: 30,
        ),
      );

      final cashFlow = CashFlowProvider();
      await cashFlow.startShift(
        cashierId: adminId,
        cashierName: admin.name,
        startingCash: 100000,
      );
      final sharedShiftId = cashFlow.currentShift!.id!;

      await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-SHD-BUDI',
          date: DateTime.now(),
          cashierId: budiId,
          cashierName: budi.name,
          shiftId: sharedShiftId,
          subtotal: 60000,
          grandTotal: 60000,
          paymentMethod: 'tunai',
          amountPaid: 60000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'U-02',
              productName: 'Gula Pasir',
              unitName: 'kg',
              qty: 4,
              unitPrice: 15000,
              subtotal: 60000,
            ),
          ],
        ),
      );

      await cashFlow.checkOpenShift(cashierId: budiId, terminalId: 'ADMIN');
      expect(cashFlow.activeAccountabilitySession, isNotNull);

      final budiClose = await cashFlow.endShiftUnified(
        actor: budi,
        actualCashCount: 60000,
        note: 'Budi pulang duluan',
        closeDrawerShift: false,
      );

      expect(budiClose['shift'], isNull);
      final closedBudi = budiClose['closedSession'] as CashierAccountabilitySessionModel;
      expect(closedBudi.isOpen, isFalse);
      expect(closedBudi.cashierReportedDeposit, 60000);
      expect(closedBudi.depositStatus, DepositStatus.pendingAdmin);

      // Shared drawer shift stays OPEN!
      final openShifts = await DatabaseHelper.instance.getOpenShifts();
      expect(openShifts.any((s) => s.id == sharedShiftId && s.isOpen), isTrue);
    });

    test('verifyDepositWithInlineAudit atomic validation, pending expense ACC, shortage paid-now & surplus', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final adminRaw = UserModel(
        name: 'Admin Audit',
        pin: '9999',
        role: AppRoles.admin,
        permissions: AppPermissions.allTrue(),
      );
      final adminId = await DatabaseHelper.instance.insertUser(adminRaw);
      final admin = adminRaw.copyWith(id: adminId);

      final kasirRaw = UserModel(
        name: 'Kasir Sari',
        pin: '2222',
        role: AppRoles.cashier,
        permissions: AppPermissions.defaultForRole(AppRoles.cashier),
      );
      final kasirId = await DatabaseHelper.instance.insertUser(kasirRaw);

      final dao = CashierAccountabilityDao();
      final openA = (await dao.openSession(
        cashierId: kasirId,
        cashierName: 'Kasir Sari',
        storageType: StorageContainerType.waistBag,
        storageLabel: 'Tas Sari',
        openingCash: 100000,
      ))
          .session;

      final expRes = await dao.submitCashExpense(
        cashierId: kasirId,
        cashierName: 'Kasir Sari',
        category: 'Parkir',
        amount: 20000,
        note: 'Nota parkir',
        accountabilitySessionId: openA.id,
        submittedByAdmin: false,
      );

      final closeA = await dao.closeSession(
        accountabilitySessionId: openA.id!,
        actorUserId: kasirId,
        actorName: 'Kasir Sari',
        countedCash: 70000,
        reportedDepositAmount: 70000,
      );

      // Atomic rollback check: missing reason on storeAdjustment leaves expense STILL pending!
      await expectLater(
        () => dao.verifyDepositWithInlineAudit(
          depositId: closeA.closingDeposit!.id,
          accountabilitySessionId: openA.id,
          verifiedAmount: 70000,
          admin: admin,
          approvePendingExpenseIds: [expRes.flow.id!],
          inlineDiscrepancyDecision: LiabilityDecision.storeAdjustment,
          inlineDiscrepancyNote: '   ',
        ),
        throwsStateError,
      );
      final stillPending = await dao.getSessionDetail(openA.id!);
      final stillFlows = stillPending['cashFlows'] as List;
      expect((stillFlows.first as dynamic).approvalStatus, CashFlowApprovalStatus.pendingAdmin);

      // Valid 1-step audit: approve 20k expense + confirm 70k + decide 10k shortage cashierLiability paid now!
      final auditShort = await dao.verifyDepositWithInlineAudit(
        depositId: closeA.closingDeposit!.id,
        accountabilitySessionId: openA.id,
        verifiedAmount: 70000,
        admin: admin,
        approvePendingExpenseIds: [expRes.flow.id!],
        adminNote: 'Diterima 70rb, kurang 10rb langsung diganti tunai Sari',
        inlineDiscrepancyDecision: LiabilityDecision.cashierLiability,
        markShortagePaidNow: true,
      );

      expect(auditShort.approvedExpenseCount, 1);
      expect(auditShort.session.approvedCashExpenses, 20000);
      expect(auditShort.session.adminVerifiedDeposit, 70000);
      expect(auditShort.discrepancyCase, isNotNull);
      expect(auditShort.discrepancyCase!.liabilityDecision, LiabilityDecision.cashierLiability);
      expect(auditShort.discrepancyCase!.remainingObligation, 0.0);
      expect(auditShort.shortagePayment, isNotNull);
      expect(auditShort.shortagePayment!.amount, 10000);
      expect(auditShort.session.settlementStatus, SettlementStatus.settled);

      // Scenario 4B: Surplus in 1 step
      final openB = (await dao.openSession(
        cashierId: kasirId,
        cashierName: 'Kasir Sari',
        storageType: StorageContainerType.cashBox,
        storageLabel: 'Box Sari',
        openingCash: 50000,
      ))
          .session;
      final closeB = await dao.closeSession(
        accountabilitySessionId: openB.id!,
        actorUserId: kasirId,
        actorName: 'Kasir Sari',
        countedCash: 65000,
        reportedDepositAmount: 65000,
      );
      final auditSurplus = await dao.verifyDepositWithInlineAudit(
        depositId: closeB.closingDeposit!.id,
        accountabilitySessionId: openB.id,
        verifiedAmount: 65000,
        admin: admin,
        adminNote: 'Lebih 15rb kembalian tidak bertuan masuk kas toko',
        inlineDiscrepancyDecision: LiabilityDecision.surplusVerified,
      );
      expect(auditSurplus.discrepancyCase, isNotNull);
      expect(auditSurplus.discrepancyCase!.liabilityDecision, LiabilityDecision.surplusVerified);
      expect(auditSurplus.discrepancyCase!.settlementStatus, SettlementStatus.adjustedByAdmin);
      expect(auditSurplus.session.settlementStatus, SettlementStatus.adjustedByAdmin);
    });

    testWidgets('ShiftScreen unified 1-step close removes orphan KAS card on narrow screen', (tester) async {
      late UserModel owner;
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
        final raw = UserModel(
          name: 'Pemilik Toko',
          pin: '123456',
          role: AppRoles.owner,
          permissions: AppPermissions.allTrue(),
        );
        final id = await DatabaseHelper.instance.insertUser(raw);
        owner = raw.copyWith(id: id);
        await DatabaseHelper.instance.insertAttendance(
          AttendanceModel(
            employeeId: id,
            employeeName: owner.name,
            timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'T',
            validationHash: 'T',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
      });

      final cashFlow = CashFlowProvider();
      await tester.runAsync(() => cashFlow.startShift(
            cashierId: owner.id!,
            cashierName: owner.name,
            startingCash: 100000,
          ));
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.loadSettings());

      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _TestAuth(owner)),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: const MaterialApp(home: ShiftScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Integrated options shown cleanly without duplicate bottom Non-Hardware card!
      expect(find.byKey(const ValueKey('switch_close_with_accountability')), findsOneWidget);
      expect(find.byKey(const ValueKey('switch_owner_self_confirm')), findsOneWidget);
      expect(find.text('Pertanggungjawaban Kas Pribadi (Non-Hardware)'), findsNothing);

      // Toggle self-confirm and close in 1 tap
      await tester.ensureVisible(find.byKey(const ValueKey('switch_owner_self_confirm')));
      await tester.tap(find.byKey(const ValueKey('switch_owner_self_confirm')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.widgetWithText(TextField, 'Nominal Uang Tunai Fisik di Laci *'),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Nominal Uang Tunai Fisik di Laci *'),
        '100000',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('TUTUP SHIFT KASIR SEKARANG'));
      await tester.tap(find.text('TUTUP SHIFT KASIR SEKARANG'));
      for (var i = 0;
          i < 20 && find.text('Shift & Setoran Ditutup').evaluate().isEmpty;
          i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('Shift & Setoran Ditutup'), findsOneWidget);
      await tester.tap(find.text('Tutup'));
      await tester.pumpAndSettle();

      // Both Shift & Accountability are closed -> no hanging Sesi Setoran Aktif card!
      expect(cashFlow.isShiftOpen, isFalse);
      expect(cashFlow.isAccountabilityOpen, isFalse);
      expect(find.text('Sesi Setoran Kasir Aktif'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Setoran dialog ACCs pending expenses + resolves shortage inline in 1 dialog', (tester) async {
      late UserModel admin;
      late int budiId;

      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
        final adminRaw = UserModel(
          name: 'Admin Toko',
          pin: '9999',
          role: AppRoles.admin,
          permissions: AppPermissions.allTrue(),
        );
        final aId = await DatabaseHelper.instance.insertUser(adminRaw);
        admin = adminRaw.copyWith(id: aId);

        budiId = await DatabaseHelper.instance.insertUser(
          UserModel(
            name: 'Kasir Budi',
            pin: '1111',
            role: AppRoles.cashier,
            permissions: AppPermissions.defaultForRole(AppRoles.cashier),
          ),
        );

        final dao = CashierAccountabilityDao();
        final sess = (await dao.openSession(
          cashierId: budiId,
          cashierName: 'Kasir Budi',
          storageType: StorageContainerType.waistBag,
          storageLabel: 'Tas Budi',
          openingCash: 100000,
        ))
            .session;
        await dao.submitCashExpense(
          cashierId: budiId,
          cashierName: 'Kasir Budi',
          category: 'Plastik',
          amount: 15000,
          note: 'Plastik belanja',
          accountabilitySessionId: sess.id,
          submittedByAdmin: false,
        );
        await dao.closeSession(
          accountabilitySessionId: sess.id!,
          actorUserId: budiId,
          actorName: 'Kasir Budi',
          countedCash: 75000,
          reportedDepositAmount: 75000,
        );
      });

      final settings = SettingsProvider();
      await tester.runAsync(() => settings.loadSettings());
      final srv = _TestServerProvider();
      addTearDown(srv.dispose);

      await tester.binding.setSurfaceSize(const Size(390, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _TestAuth(admin)),
            ChangeNotifierProvider<AttendanceProvider>(create: (_) => AttendanceProvider()),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(
            home: AttendanceHistoryScreen(focus: AttendanceReportFocus.deposits),
          ),
        ),
      );

      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Terima'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Terima').first);
      await tester.pumpAndSettle();

      // Pending expense appears inline & ACC Semua updates net expected to Rp 85.000
      expect(find.text('ACC Semua'), findsOneWidget);
      await tester.tap(find.text('ACC Semua'));
      await tester.pumpAndSettle();
      expect(find.textContaining('85.000'), findsWidgets);

      // Default 75.000 vs 85.000 -> shows SELISIH KURANG Rp 10.000 & inline dropdown!
      expect(find.textContaining('SELISIH KURANG'), findsOneWidget);
      expect(find.byKey(const ValueKey('dropdown_inline_discrepancy_decision')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const ValueKey('dropdown_inline_discrepancy_decision')));
      await tester.tap(find.byKey(const ValueKey('dropdown_inline_discrepancy_decision')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dimaklumi / Ditanggung Toko').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'Alasan / Catatan Pemeriksaan Admin (WAJIB) *'),
        'Uang receh selisih dimaklumi',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Konfirmasi Terima'));
      for (var i = 0; i < 12 && find.text('Selesai & Cocok').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();

      expect(find.text('Selesai & Cocok'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}
