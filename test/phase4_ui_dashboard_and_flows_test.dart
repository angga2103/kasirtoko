import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/attendance_provider.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/customer_provider.dart';
import 'package:kasirtoko/providers/debt_provider.dart';
import 'package:kasirtoko/providers/pos_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/attendance/attendance_camera_screen.dart';
import 'package:kasirtoko/screens/attendance/attendance_history_screen.dart';
import 'package:kasirtoko/screens/attendance/daily_operations_dashboard_screen.dart';
import 'package:kasirtoko/screens/cash_flow/shift_screen.dart';
import 'package:kasirtoko/screens/settings/settings_screen.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';

class _TestSettingsProvider extends SettingsProvider {
  @override
  Future<void> loadSettings() async {
    final db = DatabaseHelper.instance;
    final map = await db.getAllSettings();
    await updateAttendanceShiftPolicies(
      attendanceRequiredBeforeShift: map['attendance_required_before_shift'],
      attendanceLateGraceMinutes:
          int.tryParse(map['attendance_late_grace_minutes'] ?? '0') ?? 0,
      attendanceWorkEndHour: map['attendance_work_end_hour'],
      attendanceRequireSelfieForStaff:
          (map['attendance_require_selfie_for_staff'] ?? '1') == '1',
      shiftRequireCloseBeforeCheckout:
          (map['shift_require_close_before_checkout'] ?? '1') == '1',
      storeUtcOffsetSetting: map['store_utc_offset_minutes'] ?? 'auto',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tempDocDir;

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    tempDocDir = await Directory.systemTemp.createTemp('kasirtoko_ui_stage4_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall methodCall) async {
        return tempDocDir.path;
      },
    );
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (await tempDocDir.exists()) {
      await tempDocDir.delete(recursive: true);
    }
  });

  setUp(() async {
    final dbDir = await databaseFactoryFfi.getDatabasesPath();
    SecurityHelper.configureForTesting(
      pepperProvider: InMemoryPepperProvider(
        Uint8List.fromList(List.filled(32, 66)),
      ),
      iterations: 50000,
    );
    await DatabaseHelper.instance
        .openTestDatabase(path: '$dbDir/phase4_ui_stage4_test.db');
  });

  tearDown(() async {
    SecurityHelper.resetTestConfiguration();
    await DatabaseHelper.instance.closeTestDatabase();
  });

  Widget wrapApp(
    Widget home, {
    required AuthProvider auth,
    required AttendanceProvider attProv,
    required CashFlowProvider cashFlow,
    required SettingsProvider settings,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: auth),
        ChangeNotifierProvider<AttendanceProvider>.value(value: attProv),
        ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
        ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ChangeNotifierProvider<PosProvider>(create: (_) => PosProvider()),
        ChangeNotifierProvider<ProductProvider>(create: (_) => ProductProvider()),
        ChangeNotifierProvider<CustomerProvider>(
            create: (_) => CustomerProvider()),
        ChangeNotifierProvider<DebtProvider>(create: (_) => DebtProvider()),
        ChangeNotifierProvider<PrinterProvider>(create: (_) => PrinterProvider()),
      ],
      child: MaterialApp(home: home),
    );
  }

  Future<void> pumpUi(WidgetTester tester, {int ticks = 6}) async {
    for (int i = 0; i < ticks; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      });
    }
    await tester.pump();
  }

  Future<void> pumpUntilFound(
    WidgetTester tester,
    Finder finder, {
    int maxAttempts = 40,
  }) async {
    for (int i = 0; i < maxAttempts; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
    await tester.pump();
  }

  testWidgets(
      '1. Owner DailyOperationsDashboard renders 8 KPIs, SHARED_DRAWER breakdown & Collective Attendance UI with zero overflow',
      (WidgetTester tester) async {
    final List<FlutterErrorDetails> overflowErrors = [];
    final prevOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      overflowErrors.add(details);
    };

    try {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;

      final auth = AuthProvider();
      final attProv = AttendanceProvider();
      final cashFlow = CashFlowProvider();
      final settings = _TestSettingsProvider();

      await tester.runAsync(() async {
        await auth.loadUsers();
        await settings.loadSettings();

        final kasir = auth.users.firstWhere((u) => u.username == 'kasir');
        final spv = auth.users.firstWhere((u) => u.username == 'supervisor');

        final prodId = await DatabaseHelper.instance.insertProduct(
          ProductModel(
            code: 'UI-01',
            name: 'Gula Pasir 1kg',
            category: 'Sembako',
            baseUnit: 'Bungkus',
            costPrice: 12000,
            sellingPrice: 16000,
            stock: 20,
          ),
        );

        // Cashier & Supervisor check in; Cashier opens shared drawer; Supervisor sells on same shared drawer
        await attProv.recordAttendance(
          AttendanceModel(
            employeeId: kasir.id!,
            employeeName: kasir.name,
            timestamp: DateTime.now(),
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'U1',
            validationHash: 'UH1',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
        await cashFlow.startShift(
          cashierId: kasir.id!,
          cashierName: kasir.name,
          startingCash: 100000,
          terminalId: 'ADMIN',
        );

        await attProv.recordAttendance(
          AttendanceModel(
            employeeId: spv.id!,
            employeeName: spv.name,
            timestamp: DateTime.now(),
            type: 'masuk',
            status: 'terlambat',
            lateMinutes: 12,
            challengeCode: 'U2',
            validationHash: 'UH2',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );

        final pos = PosProvider();
        final allProds = await DatabaseHelper.instance.getProducts();
        pos.syncProductCatalogMetadata(allProds);
        pos.addProduct(allProds.firstWhere((p) => p.id == prodId));
        pos.setPaymentMethod('tunai');
        pos.setAmountPaid(16000);
        await pos.checkout(
          cashierId: spv.id!,
          cashierName: spv.name,
          activeShiftId: cashFlow.currentShift!.id,
          terminalId: 'TERM-002',
          cashRegisterId: cashFlow.currentShift!.cashRegisterId,
        );

        // Log in as Owner
        await auth.loginWithPin('123456');
        await attProv.loadAttendances();
      });

      await tester.pumpWidget(
        wrapApp(
          const DailyOperationsDashboardScreen(),
          auth: auth,
          attProv: attProv,
          cashFlow: cashFlow,
          settings: settings,
        ),
      );
      await pumpUi(tester, ticks: 10);

      // Verify KPI tiles & SHARED_DRAWER per-cashier breakdown
      expect(find.byKey(const ValueKey('kpi_total_employees')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_present')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_absent')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_late')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_non_shift')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_active_shifts')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_closed_shifts')), findsOneWidget);
      expect(find.byKey(const ValueKey('kpi_not_checked_out')), findsOneWidget);
      expect(
        find.textContaining('Akuntabilitas per Kasir'),
        findsOneWidget,
      );

      // Open Collective Attendance dialog via FAB & mark Gudang staff present
      final fabFinder = find.byKey(const ValueKey('fab_collective_attendance'));
      expect(fabFinder, findsOneWidget);
      await tester.tap(fabFinder);
      await pumpUi(tester, ticks: 6);

      expect(find.text('Pencatatan Absensi Kolektif'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('collective_notes_field')),
        'Diabsenkan Owner dari dashboard',
      );
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('collective_submit_btn')));
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await pumpUi(tester, ticks: 8);

      // Result dialog is transparent per employee
      expect(
        find.text('Hasil Pencatatan Absensi Kolektif'),
        findsOneWidget,
      );
      await tester.tap(find.text('Tutup'));
      await pumpUi(tester, ticks: 6);

      // Verify in SQLite that no fake liveness was set on collective entries
      await tester.runAsync(() async {
        final gudang = auth.users.firstWhere((u) => u.username == 'gudang');
        final db = await DatabaseHelper.instance.database;
        final rows = await db.query(
          'attendances',
          where: 'employee_id = ? AND type = ?',
          whereArgs: [gudang.id, 'masuk'],
        );
        expect(rows.length, 1);
        expect(rows.first['attendance_method'], AttendanceMethod.adminCollective);
        expect(rows.first['is_liveness_passed'], 0);
        expect(
          rows.first['verification_status'],
          AttendanceVerificationStatus.adminVerified,
        );
      });

      expect(
        overflowErrors,
        isEmpty,
        reason: 'Unexpected Flutter layout/overflow errors: $overflowErrors',
      );
    } finally {
      FlutterError.onError = prevOnError;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    }
  });

  testWidgets(
      '2. ShiftScreen under strict policy guides Cashier & supports inline Owner PIN override without logging Cashier out',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final auth = AuthProvider();
    final attProv = AttendanceProvider();
    final cashFlow = CashFlowProvider();
    final settings = _TestSettingsProvider();
    late UserModel kasir;

    await tester.runAsync(() async {
      await auth.loadUsers();
      await settings.loadSettings();
      kasir = auth.users.firstWhere((u) => u.username == 'kasir');
      await auth.loginWithPin('1111');
    });

    await tester.pumpWidget(
      wrapApp(
        const ShiftScreen(),
        auth: auth,
        attProv: attProv,
        cashFlow: cashFlow,
        settings: settings,
      ),
    );
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('shift_attendance_status_banner')),
    );
    expect(find.byKey(const ValueKey('shift_attendance_status_banner')),
        findsOneWidget);
    expect(find.text('Kasir Belum Absen Masuk Hari Ini'), findsOneWidget);

    final openBtn = find.byKey(const ValueKey('btn_open_shift_now'));
    await tester.ensureVisible(openBtn);
    await tester.pump();
    await tester.tap(openBtn);
    await pumpUntilFound(tester, find.text('Absensi Masuk Diperlukan'));

    expect(find.text('Absensi Masuk Diperlukan'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('btn_shift_override_pin')));
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('admin_override_pin_field')),
    );

    // Inline Owner PIN Override dialog
    await tester.enterText(
      find.byKey(const ValueKey('admin_override_pin_field')),
      '123456',
    );
    await tester.enterText(
      find.byKey(const ValueKey('admin_override_reason_field')),
      'Kamera toko rusak, buka shift darurat',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('admin_override_submit_btn')));
    await pumpUntilFound(tester, find.text('Shift Aktif'));

    // Cashier stays logged in & shift is now open!
    expect(auth.currentUser?.id, kasir.id);
    expect(cashFlow.isShiftOpen, isTrue);
    expect(find.text('Shift Aktif'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      '3. AttendanceCameraScreen blocks check-out while shift active & supports inline Admin PIN override',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final auth = AuthProvider();
    final attProv = AttendanceProvider();
    final cashFlow = CashFlowProvider();
    final settings = _TestSettingsProvider();
    late UserModel kasir;

    await tester.runAsync(() async {
      await auth.loadUsers();
      await settings.loadSettings();
      kasir = auth.users.firstWhere((u) => u.username == 'kasir');
      await auth.loginWithPin('1111');
      await attProv.recordAttendance(
        AttendanceModel(
          employeeId: kasir.id!,
          employeeName: kasir.name,
          timestamp: DateTime.now(),
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'CAM1',
          validationHash: 'H-CAM1',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );
      await cashFlow.startShift(
        cashierId: kasir.id!,
        cashierName: kasir.name,
        startingCash: 50000,
      );
    });

    await tester.pumpWidget(
      wrapApp(
        const AttendanceCameraScreen(initialType: 'pulang'),
        auth: auth,
        attProv: attProv,
        cashFlow: cashFlow,
        settings: settings,
      ),
    );
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('attendance_prevalidation_banner')),
    );
    expect(find.byKey(const ValueKey('attendance_prevalidation_banner')),
        findsOneWidget);
    expect(
      find.byKey(const ValueKey('btn_admin_override_checkout')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('btn_admin_override_checkout')));
    await pumpUntilFound(
      tester,
      find.byKey(const ValueKey('admin_override_pin_field')),
    );

    await tester.enterText(
      find.byKey(const ValueKey('admin_override_pin_field')),
      '123456',
    );
    await tester.enterText(
      find.byKey(const ValueKey('admin_override_reason_field')),
      'Pulang darurat diotorisasi Owner',
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('admin_override_submit_btn')));
    await pumpUntilFound(tester, find.text('Absensi Berhasil!'));

    // Check-out succeeded cleanly with Admin verification & zero fake liveness!
    expect(find.text('Absensi Berhasil!'), findsOneWidget);
    await tester.runAsync(() async {
      final db = await DatabaseHelper.instance.database;
      final outRows = await db.query(
        'attendances',
        where: 'employee_id = ? AND type = ?',
        whereArgs: [kasir.id, 'pulang'],
      );
      expect(outRows.length, 1);
      expect(outRows.first['is_liveness_passed'], 0);
      expect(
        outRows.first['verification_status'],
        AttendanceVerificationStatus.adminVerified,
      );
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      '4. RBAC denies Cashier access to DailyOperationsDashboard, preserves AttendanceHistory tabs, and Settings exposes policy card',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final auth = AuthProvider();
    final attProv = AttendanceProvider();
    final cashFlow = CashFlowProvider();
    final settings = _TestSettingsProvider();

    await tester.runAsync(() async {
      await auth.loadUsers();
      await settings.loadSettings();
      await auth.loginWithPin('1111');
    });

    // Cashier blocked from DailyOperationsDashboardScreen
    await tester.pumpWidget(
      wrapApp(
        const DailyOperationsDashboardScreen(),
        auth: auth,
        attProv: attProv,
        cashFlow: cashFlow,
        settings: settings,
      ),
    );
    await pumpUi(tester, ticks: 6);
    expect(find.textContaining('Akses khusus Owner'), findsOneWidget);
    expect(find.byKey(const ValueKey('fab_collective_attendance')), findsNothing);

    // Existing AttendanceHistoryScreen 4-tab layout intact
    await tester.pumpWidget(
      wrapApp(
        const AttendanceHistoryScreen(),
        auth: auth,
        attProv: attProv,
        cashFlow: cashFlow,
        settings: settings,
      ),
    );
    await pumpUi(tester, ticks: 6);
    expect(find.text('Rekap Kedisiplinan'), findsOneWidget);
    expect(find.text('Setoran & Kas'), findsOneWidget);
    expect(find.text('Selisih & Pelunasan'), findsOneWidget);
    expect(find.text('Galeri Foto & Bukti'), findsOneWidget);

    // Owner SettingsScreen renders Kebijakan Absensi & Shift Kasir card
    await tester.runAsync(() async {
      await auth.loginWithPin('123456');
    });
    await tester.pumpWidget(
      wrapApp(
        const SettingsScreen(),
        auth: auth,
        attProv: attProv,
        cashFlow: cashFlow,
        settings: settings,
      ),
    );
    await pumpUi(tester, ticks: 6);
    expect(
      find.byKey(const ValueKey('settings_attendance_shift_policy_card')),
      findsOneWidget,
    );
    expect(
      find.text('Kebijakan Absensi & Shift Kasir'),
      findsOneWidget,
    );
  });
}
