import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/cashier_accountability_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/multi_device_dao.dart';
import 'package:kasirtoko/models/cash_register.dart';
import 'package:kasirtoko/models/cashier_accountability.dart';
import 'package:kasirtoko/models/paired_terminal.dart';
import 'package:kasirtoko/models/print_job.dart';
import 'package:kasirtoko/models/terminal_session.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/attendance_provider.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/attendance/attendance_history_screen.dart';
import 'package:kasirtoko/screens/attendance/cashier_accountability_tabs.dart';
import 'package:kasirtoko/screens/cash_flow/shift_screen.dart';
import 'package:kasirtoko/screens/settings/multi_device_server_screen.dart';
import 'package:kasirtoko/screens/settings/settings_screen.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _QaAuth extends AuthProvider {
  final UserModel _user;
  final List<UserModel> _all;
  _QaAuth(this._user, [List<UserModel>? all]) : _all = all ?? [_user];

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

class _QaServerProvider extends PosServerProvider {
  bool mockRunning = false;
  List<PrintJobModel> mockJobs = [];
  List<PairedTerminalModel> mockTerminals = [];
  int retryAllCalls = 0;
  int clearCompletedCalls = 0;

  @override
  bool get isRunning => mockRunning;

  @override
  int get port => 8443;

  @override
  List<String> get localIps => const ['192.168.1.55'];

  @override
  List<PrintJobModel> get printJobs => mockJobs;

  @override
  List<PairedTerminalModel> get terminals => mockTerminals;

  @override
  List<TerminalSessionDetailModel> get activeSessions => const [];

  @override
  Future<bool> startServer({int port = 8443}) async {
    mockRunning = true;
    notifyListeners();
    return true;
  }

  @override
  Future<void> stopServer() async {
    mockRunning = false;
    notifyListeners();
  }

  @override
  Future<void> refreshStatus() async {
    mockJobs = await MultiDeviceDao().listPrintJobs(limit: 100);
    notifyListeners();
  }

  @override
  Future<int> retryAllFailedPrintJobs() async {
    retryAllCalls++;
    final res = await MultiDeviceDao().retryAllFailedPrintJobs();
    await refreshStatus();
    return res.count;
  }

  @override
  Future<int> clearCompletedPrintJobs() async {
    clearCompletedCalls++;
    final count = await super.clearCompletedPrintJobs();
    return count;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Backend Simple Assignment & Print Queue Batch DAO', () {
    test('saveSimpleCashRegisterAssignment auto-replaces same target cleanly & syncs paired_terminals', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final db = await DatabaseHelper.instance.database;

      final reg2Id = await DatabaseHelper.instance.insertCashRegister(
        CashRegisterModel(registerCode: 'REG-02', name: 'Kasir Depan'),
      );
      final reg3Id = await DatabaseHelper.instance.insertCashRegister(
        CashRegisterModel(registerCode: 'REG-03', name: 'Konter HP'),
      );

      await db.insert('paired_terminals', {
        'terminal_id': 'STAFF-01',
        'terminal_name': 'HP Kasir 1',
        'device_uuid': 'dev-uuid-1',
        'device_secret_hash': 'hash-1',
        'device_token_hash': 'tok-hash-1',
        'device_secret_enc': 'sec',
        'assigned_register_id': 1,
        'paired_at': DateTime.now().toIso8601String(),
      });

      final admin = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);

      // Assign STAFF-01 -> REG-02
      await DatabaseHelper.instance.saveSimpleCashRegisterAssignment(
        cashRegisterId: reg2Id,
        terminalId: 'STAFF-01',
        actor: admin,
      );
      var assigns = await DatabaseHelper.instance.getCashRegisterAssignments();
      expect(assigns.length, 1);
      expect(assigns.first.cashRegisterId, reg2Id);
      expect(assigns.first.priority, 10);

      var termRow = (await db.query('paired_terminals', where: "terminal_id = 'STAFF-01'")).first;
      expect(termRow['assigned_register_id'], reg2Id);

      // Re-assign STAFF-01 -> REG-03 MUST auto-replace (still 1 rule, ZERO priority conflict!)
      await DatabaseHelper.instance.saveSimpleCashRegisterAssignment(
        cashRegisterId: reg3Id,
        terminalId: 'STAFF-01',
        actor: admin,
      );
      assigns = await DatabaseHelper.instance.getCashRegisterAssignments();
      expect(assigns.length, 1);
      expect(assigns.first.cashRegisterId, reg3Id);

      termRow = (await db.query('paired_terminals', where: "terminal_id = 'STAFF-01'")).first;
      expect(termRow['assigned_register_id'], reg3Id);
    });

    test('MultiDeviceDao.retryAllFailedPrintJobs preserves drawer_pulse_sent & clearCompletedPrintJobs removes done only', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final db = await DatabaseHelper.instance.database;
      final dao = MultiDeviceDao();

      final jQueued = await dao.enqueuePrintJob(
        terminalId: 'STAFF-01',
        invoiceNumber: 'INV-Q1',
        printerId: 1,
      );
      final jFailed1 = await dao.enqueuePrintJob(
        terminalId: 'STAFF-01',
        invoiceNumber: 'INV-F1',
        printerId: 1,
        openDrawerRequested: true,
      );
      final jDone = await dao.enqueuePrintJob(
        terminalId: 'STAFF-01',
        invoiceNumber: 'INV-S1',
        printerId: 1,
      );

      // Mark failed1 with drawer_pulse_sent=1 (drawer ALREADY opened once!) and jDone submitted
      await db.update(
        'print_jobs',
        {'status': PrintJobStatus.failed, 'drawer_pulse_sent': 1, 'error_message': 'Paper out'},
        where: 'id = ?',
        whereArgs: [jFailed1.id],
      );
      await dao.updatePrintJobState(
        jDone.id!,
        status: PrintJobStatus.submitted,
        markCompleted: true,
      );

      final retryRes = await dao.retryAllFailedPrintJobs();
      expect(retryRes.count, 1);

      final reloadedFailed = await dao.getPrintJobByUuid(jFailed1.jobUuid);
      expect(reloadedFailed!.status, PrintJobStatus.queued);
      expect(reloadedFailed.errorMessage, isEmpty);
      expect(reloadedFailed.drawerPulseSent, isTrue); // Anti-double-drawer preserved!

      final deleted = await dao.clearCompletedPrintJobs();
      expect(deleted, 1);

      final remaining = await dao.listPrintJobs(limit: 50);
      expect(remaining.length, 2); // jQueued + jFailed1 (requeued), jDone deleted
      expect(remaining.any((j) => j.jobUuid == jQueued.jobUuid), isTrue);
    });
  });

  group('UI Simplification & Print Queue Widget Tests', () {
    testWidgets('SettingsScreen removes Uji FGS Shell & offers direct Multi-HP switch + simple Kelola Laci Kas', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
      });

      final srv = _QaServerProvider();
      addTearDown(srv.dispose);
      final settingsProv = SettingsProvider();
      await tester.runAsync(() => settingsProv.loadSettings());
      final printerProv = PrinterProvider();
      await tester.runAsync(() => printerProv.loadPrinters());

      final admin = UserModel(
        id: 1,
        name: 'Admin Toko',
        pin: '9999',
        role: AppRoles.admin,
        permissions: AppPermissions.allTrue(),
      );

      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
            ChangeNotifierProvider<PrinterProvider>.value(value: printerProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pumpAndSettle();

      // FGS Shell button MUST NOT exist anywhere in SettingsScreen
      expect(find.textContaining('FGS'), findsNothing);
      expect(find.textContaining('specialUse'), findsNothing);

      // Simplified Multi-HP card & direct toggle MUST be present
      await tester.scrollUntilVisible(
        find.text('Kasir Multi-HP & Laci Kas'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Aktifkan Server Multi-HP (Wi-Fi / LAN)'), findsOneWidget);
      expect(find.textContaining('Kelola Laci Kas'), findsOneWidget);

      await tester.ensureVisible(find.text('Aktifkan Server Multi-HP (Wi-Fi / LAN)'));
      await tester.tap(find.text('Aktifkan Server Multi-HP (Wi-Fi / LAN)'));
      await tester.pumpAndSettle();
      expect(srv.mockRunning, isTrue);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('MultiDeviceServerScreen Print Queue filters active/failed cleanly, hides finished pile, & supports batch retry/clear', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
        final db = await DatabaseHelper.instance.database;
        final dao = MultiDeviceDao();
        final f1 = await dao.enqueuePrintJob(terminalId: 'STAFF-01', invoiceNumber: 'INV-FAIL-1');
        final f2 = await dao.enqueuePrintJob(terminalId: 'STAFF-01', invoiceNumber: 'INV-FAIL-2');
        final d1 = await dao.enqueuePrintJob(terminalId: 'STAFF-01', invoiceNumber: 'INV-OK-1');
        final d2 = await dao.enqueuePrintJob(terminalId: 'STAFF-01', invoiceNumber: 'INV-OK-2');
        await db.update('print_jobs', {'status': PrintJobStatus.failed, 'error_message': 'Offline'}, where: 'id IN (?, ?)', whereArgs: [f1.id, f2.id]);
        await dao.updatePrintJobState(d1.id!, status: PrintJobStatus.submitted, markCompleted: true);
        await dao.updatePrintJobState(d2.id!, status: PrintJobStatus.submitted, markCompleted: true);
      });

      final srv = _QaServerProvider();
      addTearDown(srv.dispose);
      await tester.runAsync(() => srv.refreshStatus());
      final settingsProv = SettingsProvider();
      await tester.runAsync(() => settingsProv.loadSettings());
      final printerProv = PrinterProvider();
      await tester.runAsync(() => printerProv.loadPrinters());

      final admin = UserModel(
        id: 1,
        name: 'Admin Toko',
        pin: '9999',
        role: AppRoles.admin,
        permissions: AppPermissions.allTrue(),
      );

      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
            ChangeNotifierProvider<PrinterProvider>.value(value: printerProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(home: MultiDeviceServerScreen()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();

      // Scroll to Print Queue card
      await tester.scrollUntilVisible(
        find.text('Antrean Printer Terpusat'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Perlu Tindakan (2)'), findsOneWidget);
      expect(find.text('Cetak Ulang Semua Gagal (2)'), findsOneWidget);
      expect(find.text('Bersihkan Selesai (2)'), findsOneWidget);

      // Failed items visible; finished INV-OK-1 / INV-OK-2 NOT piling up under default 'Perlu Tindakan'
      expect(find.textContaining('INV-FAIL-1'), findsOneWidget);
      expect(find.textContaining('INV-OK-1'), findsNothing);

      // Batch retry all failed -> moves both back to queued, zero failed left!
      await tester.ensureVisible(find.text('Cetak Ulang Semua Gagal (2)'));
      await tester.tap(find.text('Cetak Ulang Semua Gagal (2)'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle();
      expect(srv.retryAllCalls, 1);

      // Clean completed jobs
      await tester.ensureVisible(find.text('Bersihkan Selesai (2)'));
      await tester.tap(find.text('Bersihkan Selesai (2)'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle();
      expect(srv.clearCompletedCalls, 1);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      expect(tester.takeException(), isNull);
    });

    testWidgets('ShiftScreen collapses optional Kas Pribadi when unused & AttendanceHistoryScreen(initialTabIndex: 1) opens Setoran Kasir', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
      });

      final admin = UserModel(
        id: 1,
        name: 'Admin',
        pin: '1234',
        role: AppRoles.admin,
        permissions: AppPermissions.allTrue(),
      );
      final cashFlowProv = CashFlowProvider();
      await tester.runAsync(() => cashFlowProv.checkOpenShift(cashierId: 1));
      final settingsProv = SettingsProvider();
      await tester.runAsync(() => settingsProv.loadSettings());

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlowProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
          ],
          child: const MaterialApp(home: ShiftScreen()),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pumpAndSettle();

      // Primary flow is Shift Laci Kasir; optional Kas Pribadi stays collapsed!
      expect(find.text('Kasir Keliling / Tanpa Laci? (Kas Pribadi)'), findsOneWidget);
      expect(find.text('Buka Sesi Kasir Pribadi (Dompet / Cash Box)'), findsNothing);

      // Expanding reveals it
      await tester.ensureVisible(find.text('Kasir Keliling / Tanpa Laci? (Kas Pribadi)'));
      await tester.tap(find.text('Kasir Keliling / Tanpa Laci? (Kas Pribadi)'));
      await tester.pumpAndSettle();
      expect(find.text('Buka Sesi Kasir Pribadi (Dompet / Cash Box)'), findsOneWidget);

      // AttendanceHistoryScreen(initialTabIndex: 1) opens directly on CashierDepositsSupervisionTab
      final srv = _QaServerProvider();
      addTearDown(srv.dispose);
      final attendanceProv = AttendanceProvider();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<AttendanceProvider>.value(value: attendanceProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(home: AttendanceHistoryScreen(initialTabIndex: 1)),
        ),
      );
      for (var i = 0; i < 10 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();
      expect(find.byType(CashierDepositsSupervisionTab), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AttendanceReportFocus splits Absensi vs Setoran, simplifies 4 KPI + Filter Lanjutan + unified status + 1-field Discrepancy decision', (tester) async {
      late UserModel admin;
      late int budiId;
      late int sariId;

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
        sariId = await DatabaseHelper.instance.insertUser(
          UserModel(
            name: 'Kasir Sari',
            pin: '2222',
            role: AppRoles.cashier,
            permissions: AppPermissions.defaultForRole(AppRoles.cashier),
          ),
        );

        final dao = CashierAccountabilityDao();
        // Budi: shortage Rp 20.000 (100k -> 80k) with pending deposit + active discrepancy case
        final budiOpen = await dao.openSession(
          cashierId: budiId,
          cashierName: 'Kasir Budi',
          storageType: StorageContainerType.cashBox,
          storageLabel: 'Box Budi',
          openingCash: 100000,
        );
        await dao.closeSession(
          accountabilitySessionId: budiOpen.session.id!,
          actorUserId: budiId,
          actorName: 'Kasir Budi',
          countedCash: 80000,
          reportedDepositAmount: 80000,
          note: 'Tutup shift Budi',
        );

        // Sari: shortage Rp 10.000 already decided & settled as store adjustment -> archived from default Perlu Tindakan
        final sariOpen = await dao.openSession(
          cashierId: sariId,
          cashierName: 'Kasir Sari',
          storageType: StorageContainerType.wallet,
          storageLabel: 'Dompet Sari',
          openingCash: 50000,
        );
        await dao.closeSession(
          accountabilitySessionId: sariOpen.session.id!,
          actorUserId: sariId,
          actorName: 'Kasir Sari',
          countedCash: 40000,
          reportedDepositAmount: 40000,
        );
        await dao.verifyDepositByAdmin(
          accountabilitySessionId: sariOpen.session.id!,
          verifiedAmount: 40000,
          admin: admin,
        );
        final sariDetail = await dao.getSessionDetail(sariOpen.session.id!);
        final sariCases = (sariDetail['cases'] as List<CashierDiscrepancyCaseModel>);
        await dao.investigateAndDecideDiscrepancy(
          discrepancyCaseId: sariCases.first.id!,
          admin: admin,
          causeCategory: DiscrepancyCauseCategory.countingError,
          investigationNote: 'Selisih lama dimaklumi',
          decision: LiabilityDecision.storeAdjustment,
          adjustmentReason: 'Selisih lama dimaklumi',
        );
      });

      final settingsProv = SettingsProvider();
      await tester.runAsync(() => settingsProv.loadSettings());
      final srv = _QaServerProvider();
      addTearDown(srv.dispose);

      // 1. Focus.discipline renders ONLY Rekap Kedisiplinan + Foto Absensi Selfie
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<AttendanceProvider>(create: (_) => AttendanceProvider()),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(
            home: AttendanceHistoryScreen(focus: AttendanceReportFocus.discipline),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pumpAndSettle();

      expect(find.text('Rekap Absensi & Kedisiplinan'), findsOneWidget);
      expect(find.text('Rekap Kedisiplinan'), findsOneWidget);
      expect(find.text('Foto Absensi Selfie'), findsOneWidget);
      expect(find.text('Setoran & Kas'), findsNothing);
      expect(find.text('Selisih & Pelunasan'), findsNothing);

      // 2. Focus.deposits renders ONLY Setoran & Kas + Selisih & Pelunasan with simplified filter/KPI/cards
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _QaAuth(admin)),
            ChangeNotifierProvider<AttendanceProvider>(create: (_) => AttendanceProvider()),
            ChangeNotifierProvider<SettingsProvider>.value(value: settingsProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srv),
          ],
          child: const MaterialApp(
            home: AttendanceHistoryScreen(focus: AttendanceReportFocus.deposits),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();

      expect(find.text('Setoran & Selisih Kasir'), findsOneWidget);
      expect(find.text('Setoran & Kas'), findsOneWidget);
      expect(find.text('Selisih & Pelunasan'), findsOneWidget);
      expect(find.text('Rekap Kedisiplinan'), findsNothing);

      // 4 core KPI visible; extra KPI & Status Setoran dropdown collapsed until toggled
      expect(find.text('Wajib Disetor'), findsOneWidget);
      expect(find.text('Sudah Diterima'), findsOneWidget);
      expect(find.text('Menunggu ACC'), findsOneWidget);
      expect(find.text('Belum Lunas / Selisih'), findsOneWidget);
      expect(find.text('Total Kelebihan'), findsNothing);
      expect(find.text('Status Setoran'), findsNothing);

      // Expand Filter Lanjutan -> Status Setoran dropdown appears
      await tester.tap(find.text('Filter Lanjutan'));
      await tester.pumpAndSettle();
      expect(find.text('Status Setoran'), findsOneWidget);

      final depositsDownScroll = find.descendant(
        of: find.byType(CashierDepositsSupervisionTab),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );

      // Scroll to unified Admin inbox & single unified status pill on session cards (no old 3-pill clutter)
      await tester.scrollUntilVisible(
        find.textContaining('Perlu Tindakan Admin'),
        200,
        scrollable: depositsDownScroll,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Perlu Tindakan Admin'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Menunggu ACC Admin'),
        200,
        scrollable: depositsDownScroll,
      );
      await tester.pumpAndSettle();
      expect(find.text('Menunggu ACC Admin'), findsWidgets);
      expect(find.text('Tidak ada selisih'), findsNothing);

      // 3. Switch to Selisih & Pelunasan tab
      await tester.ensureVisible(find.text('Selisih & Pelunasan'));
      await tester.tap(find.text('Selisih & Pelunasan'));
      await tester.pumpAndSettle();

      // Default 'Perlu Tindakan (1)' shows Budi ONLY, hides Sari's settled case
      expect(find.text('Perlu Tindakan (1)'), findsOneWidget);
      expect(find.text('Sudah Lunas (1)'), findsOneWidget);
      expect(find.textContaining('Kasir Budi'), findsWidgets);
      expect(find.textContaining('Kasir Sari'), findsNothing);

      // Checking 'Sudah Lunas (1)' reveals Sari's archived case
      await tester.tap(find.text('Sudah Lunas (1)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Kasir Sari'), findsWidgets);

      // Switch back to 'Perlu Tindakan (1)' & resolve Budi with simplified 1-field dialog!
      await tester.tap(find.text('Perlu Tindakan (1)'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Putuskan Selisih'),
        200,
        scrollable: find.descendant(
          of: find.byType(DiscrepancySettlementTab),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Putuskan Selisih'));
      await tester.pumpAndSettle();

      // Switch decision to 'Ditanggung Toko (Pemakluman)' -> single reason field validates empty then saves cleanly!
      await tester.tap(find.text('Kasir Ganti Rugi (Bisa Cicil)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ditanggung Toko (Pemakluman)').last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Simpan Keputusan'));
      await tester.pumpAndSettle();
      expect(find.text('Alasan / catatan wajib diisi singkat.'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextField, 'Alasan / Catatan Pemeriksaan *'),
        'Salah kembalian dimaklumi',
      );
      await tester.tap(find.text('Simpan Keputusan'));
      for (var i = 0; i < 15 && find.text('Perlu Tindakan (0)').evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      await tester.pumpAndSettle();

      // Budi moved cleanly out of Perlu Tindakan!
      expect(find.text('Perlu Tindakan (0)'), findsOneWidget);
      expect(find.text('Sudah Lunas (2)'), findsOneWidget);
      expect(find.textContaining('Tidak ada selisih aktif atau tanggungan belum lunas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
