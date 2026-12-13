import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/cashier_accountability_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/cashier_accountability.dart';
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
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/attendance/attendance_history_screen.dart';
import 'package:kasirtoko/screens/attendance/cashier_accountability_tabs.dart';
import 'package:kasirtoko/screens/pos/payment_dialog.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _WidgetFakeAuthProvider extends AuthProvider {
  UserModel _user;
  final List<UserModel> _users;

  _WidgetFakeAuthProvider({required UserModel current, List<UserModel>? all})
      : _user = current,
        _users = all ?? [current];

  void switchUser(UserModel next) {
    _user = next;
    notifyListeners();
  }

  @override
  UserModel? get currentUser => _user;

  @override
  List<UserModel> get users => _users;

  @override
  bool get isLoggedIn => true;

  @override
  bool hasPermission(String permissionKey) =>
      _user.isOwnerOrAdmin || _user.hasPermission(permissionKey);

  @override
  Future<void> loadUsers({bool includeInactive = true}) async {}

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

class _WidgetFakeAttendanceProvider extends AttendanceProvider {
  @override
  Future<void> loadAttendances({
    String? workDate,
    int limit = 300,
    bool includeDashboardSnapshot = true,
  }) async {}
}

class _WidgetFakeSettingsProvider extends SettingsProvider {
  @override
  Future<void> loadSettings() async {}
}

class _WidgetFakeServerProvider extends PosServerProvider {}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
  });

  group('FASE 4 — Scenarios 18 & 20 Admin UI: Attendance Tabs, RBAC & Split Payment Dialog', () {
    testWidgets(
      'AttendanceHistoryScreen 4 tabs (Admin vs Kasir RBAC) & PaymentDialog split render cleanly without overflow on narrow screens',
      (WidgetTester tester) async {
        late UserModel admin;
        late UserModel kasirA;
        late UserModel kasirB;
        late ProductModel prod;

        // Run real sqflite_ffi isolate operations inside tester.runAsync!
        await tester.runAsync(() async {
          await DatabaseHelper.instance.openTestDatabase();
          final adminRaw = UserModel(
            name: 'Admin Toko',
            pin: '9999',
            role: AppRoles.admin,
            permissions: AppPermissions.allTrue(),
          );
          final adminId = await DatabaseHelper.instance.insertUser(adminRaw);
          admin = adminRaw.copyWith(id: adminId);

          final aRaw = UserModel(
            name: 'Kasir Andi',
            pin: '1111',
            role: AppRoles.cashier,
            permissions: AppPermissions.defaultForRole(AppRoles.cashier),
          );
          final aId = await DatabaseHelper.instance.insertUser(aRaw);
          kasirA = aRaw.copyWith(id: aId);

          final bRaw = UserModel(
            name: 'Kasir Budi',
            pin: '2222',
            role: AppRoles.cashier,
            permissions: AppPermissions.defaultForRole(AppRoles.cashier),
          );
          final bId = await DatabaseHelper.instance.insertUser(bRaw);
          kasirB = bRaw.copyWith(id: bId);

          final pRaw = ProductModel(
            code: 'PRD-UI-1',
            name: 'Beras Super 5Kg',
            category: 'Sembako',
            baseUnit: 'Karung',
            costPrice: 55000,
            sellingPrice: 70000,
            stock: 50,
          );
          final pId = await DatabaseHelper.instance.insertProduct(pRaw);
          prod = pRaw.copyWith(id: pId);

          final dao = CashierAccountabilityDao();
          final sessA = (await dao.openSession(
            cashierId: kasirA.id!,
            cashierName: kasirA.name,
            storageType: StorageContainerType.wallet,
            storageLabel: 'Dompet Andi',
            openingCash: 100000,
          ))
              .session;
          final sessB = (await dao.openSession(
            cashierId: kasirB.id!,
            cashierName: kasirB.name,
            storageType: StorageContainerType.waistBag,
            storageLabel: 'Tas Budi',
            openingCash: 50000,
          ))
              .session;

          await dao.submitCashExpense(
            cashierId: kasirA.id!,
            cashierName: kasirA.name,
            category: 'Plastik',
            amount: 15000,
            note: 'Pending Admin',
            accountabilitySessionId: sessA.id!,
            submittedByAdmin: false,
          );
          await dao.submitCashExpense(
            cashierId: kasirB.id!,
            cashierName: kasirB.name,
            category: 'Parkir',
            amount: 5000,
            note: 'Pending B',
            accountabilitySessionId: sessB.id!,
            submittedByAdmin: false,
          );
        });

        addTearDown(() async {
          await tester.runAsync(() async {
            await DatabaseHelper.instance.closeTestDatabase();
          });
        });

        // A. Use phone viewport 412x915 @ 1.0x for verifying all 4 TabBar tabs & RBAC, then test narrow 320x640 @ 1.5x
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fakeAuth = _WidgetFakeAuthProvider(
          current: admin,
          all: [admin, kasirA, kasirB],
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: fakeAuth),
              ChangeNotifierProvider<AttendanceProvider>(
                create: (_) => _WidgetFakeAttendanceProvider(),
              ),
              ChangeNotifierProvider<SettingsProvider>(
                create: (_) => _WidgetFakeSettingsProvider(),
              ),
              ChangeNotifierProvider<PosServerProvider>(
                create: (_) => _WidgetFakeServerProvider(),
              ),
            ],
            child: const MaterialApp(
              home: AttendanceHistoryScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Switch through all 4 tabs cleanly!
        await tester.ensureVisible(find.text('Setoran & Kas'));
        await tester.tap(find.text('Setoran & Kas'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // Ensure async supervision DB query finished & spinner cleared
        for (int i = 0; i < 10 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
        expect(find.byType(CashierDepositsSupervisionTab), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('Kasir Andi'),
          250,
          scrollable: find.descendant(
            of: find.byType(CashierDepositsSupervisionTab),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        expect(find.textContaining('Kasir Andi'), findsWidgets);
        expect(find.textContaining('Kasir Budi'), findsWidgets);
        expect(find.textContaining('Setujui'), findsWidgets);

        await tester.ensureVisible(find.text('Selisih & Pelunasan'));
        await tester.tap(find.text('Selisih & Pelunasan'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        await tester.ensureVisible(find.text('Galeri Foto & Bukti'));
        await tester.tap(find.text('Galeri Foto & Bukti'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Verify narrow 360x640 @ 1.5x textScale on Tab 2 with zero overflow!
        tester.view.physicalSize = const Size(360, 640);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: fakeAuth),
              ChangeNotifierProvider<AttendanceProvider>(
                create: (_) => _WidgetFakeAttendanceProvider(),
              ),
              ChangeNotifierProvider<SettingsProvider>(
                create: (_) => _WidgetFakeSettingsProvider(),
              ),
              ChangeNotifierProvider<PosServerProvider>(
                create: (_) => _WidgetFakeServerProvider(),
              ),
            ],
            child: MaterialApp(
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child!,
              ),
              home: const AttendanceHistoryScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
        await tester.pump();

        // RBAC check as Kasir Andi on 412x915: sees ONLY own accountability data, never Kasir Budi or Admin buttons
        tester.view.physicalSize = const Size(412, 915);
        fakeAuth.switchUser(kasirA);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: fakeAuth),
              ChangeNotifierProvider<AttendanceProvider>(
                create: (_) => _WidgetFakeAttendanceProvider(),
              ),
              ChangeNotifierProvider<SettingsProvider>(
                create: (_) => _WidgetFakeSettingsProvider(),
              ),
              ChangeNotifierProvider<PosServerProvider>(
                create: (_) => _WidgetFakeServerProvider(),
              ),
            ],
            child: const MaterialApp(
              home: AttendanceHistoryScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        await tester.ensureVisible(find.text('Setoran & Kas'));
        await tester.tap(find.text('Setoran & Kas'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        for (int i = 0; i < 10 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
          await tester.pump();
        }
        await tester.scrollUntilVisible(
          find.textContaining('Kasir Andi'),
          250,
          scrollable: find.descendant(
            of: find.byType(CashierDepositsSupervisionTab),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            ),
          ),
        );
        expect(find.textContaining('Kasir Andi'), findsWidgets);
        expect(find.textContaining('Kasir Budi'), findsNothing);
        expect(find.textContaining('Setujui'), findsNothing);

        // PaymentDialog split payment ('Campuran') at 320x640 with 1.5x text scale
        tester.view.physicalSize = const Size(320, 640);
        final pos = PosProvider();
        pos.addProduct(prod);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<PosProvider>.value(value: pos),
              ChangeNotifierProvider<AuthProvider>.value(value: fakeAuth),
              ChangeNotifierProvider<SettingsProvider>(
                create: (_) => _WidgetFakeSettingsProvider(),
              ),
              ChangeNotifierProvider<CashFlowProvider>(
                create: (_) => CashFlowProvider(),
              ),
              ChangeNotifierProvider<CustomerProvider>(
                create: (_) => CustomerProvider(),
              ),
              ChangeNotifierProvider<DebtProvider>(
                create: (_) => DebtProvider(),
              ),
              ChangeNotifierProvider<PrinterProvider>(
                create: (_) => PrinterProvider(),
              ),
              ChangeNotifierProvider<ProductProvider>(
                create: (_) => ProductProvider(),
              ),
            ],
            child: MaterialApp(
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                ),
                child: child!,
              ),
              home: const Scaffold(body: PaymentDialog()),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();

        await tester.ensureVisible(find.text('Campuran'));
        await tester.tap(find.text('Campuran'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.textContaining('Pembagian Pembayaran Campuran'), findsWidgets);
      },
    );
  });
}
