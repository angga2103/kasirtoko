import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/cash_flow/cash_flow_screen.dart';
import 'package:kasirtoko/screens/login_screen.dart';
import 'package:kasirtoko/screens/reports/daily_report_screen.dart';
import 'package:kasirtoko/screens/settings/about_privacy_screen.dart';
import 'package:kasirtoko/screens/settings/settings_screen.dart';
import 'package:kasirtoko/screens/warehouse/warehouse_docs_screen.dart';
import 'package:kasirtoko/utils/app_info.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _QaAuth extends AuthProvider {
  final UserModel _user;
  _QaAuth(this._user);

  @override
  UserModel? get currentUser => _user;

  @override
  List<UserModel> get activeUsers => [_user];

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

class _QaServer extends PosServerProvider {
  @override
  bool get isRunning => false;
}

Future<void> _drainAsync(WidgetTester tester, {Finder? untilFound, int steps = 16}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    if (untilFound != null && untilFound.evaluate().isNotEmpty) {
      break;
    }
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _settleCleanly(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('App Version, Developer Info (Ansor.studio) & Play Store Privacy QA', () {
    test('AppInfo version & packageId stay synced with pubspec.yaml', () {
      final pubspecText = File('pubspec.yaml').readAsStringSync();
      expect(pubspecText.contains('version: ${AppInfo.fullVersion}'), isTrue);
      expect(AppInfo.developerName, 'Ansor.studio');
      expect(AppInfo.developerWhatsappDisplay, '081775700114');
      expect(AppInfo.packageId, 'com.kasirtoko.app.kasirtoko');
      expect(AppInfo.buildCopyablePrivacyDocument(), contains('Ansor.studio'));
      expect(AppInfo.buildCopyablePrivacyDocument(), contains('PBKDF2-HMAC-SHA256'));
    });

    testWidgets('AboutPrivacyScreen & LoginScreen show version, Ansor.studio, WA & Play Store disclosures with 0 overflow',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      // 1. AboutPrivacyScreen direct test @ 320x640 s1.5
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
          child: MaterialApp(home: AboutPrivacyScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Tentang Aplikasi & Privasi'), findsOneWidget);
      expect(find.textContaining(AppInfo.versionDisplay), findsAtLeastNWidgets(1));
      expect(find.textContaining('Ansor.studio'), findsAtLeastNWidgets(1));
      expect(find.textContaining('081775700114'), findsAtLeastNWidgets(1));
      expect(find.text('Kebijakan Privasi & Keamanan Data'), findsOneWidget);
      expect(find.text('Ketentuan Penggunaan & Info Publikasi Store'), findsOneWidget);

      // 2. LoginScreen footer + navigation to AboutPrivacyScreen @ 320x640 s1.5
      final settings = SettingsProvider();
      await tester.runAsync(() => settings.loadSettings());
      final auth = _QaAuth(UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner));

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: LoginScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining(AppInfo.versionDisplay), findsOneWidget);
      expect(find.textContaining('Ansor.studio'), findsOneWidget);
      expect(find.textContaining('081775700114'), findsOneWidget);
      expect(find.text('Tentang Aplikasi, Developer & Kebijakan Privasi'), findsOneWidget);
    });

    testWidgets('SettingsScreen exposes About/Privacy row & bottom developer version footer', (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      final owner = UserModel(id: 1, name: 'Owner QA', pin: '1234', role: AppRoles.owner);
      final auth = _QaAuth(owner);
      final settings = SettingsProvider();
      final printerProv = PrinterProvider();
      final srvProv = _QaServer();

      await tester.runAsync(() async {
        await settings.loadSettings();
        await printerProv.loadPrinters();
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PrinterProvider>.value(value: printerProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: srvProv),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await _drainAsync(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Tentang Aplikasi, Developer & Kebijakan Privasi'), findsOneWidget);
      expect(find.textContaining('Ansor.studio'), findsAtLeastNWidgets(1));
      expect(find.textContaining('081775700114'), findsAtLeastNWidgets(1));
    });
  });

  group('Stage-2 Simplification: CashFlow, WarehouseDocs & DailyReport Closing Summary', () {
    testWidgets('CashFlowScreen 3 clear modes (Uang Masuk, Bayar/Biaya, Pindah Kas<->Bank) & persists internal transfer',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      final now = DateTime.now();
      await tester.runAsync(() async {
        await DatabaseHelper.instance.insertAttendance(
          AttendanceModel(
            employeeId: 1,
            employeeName: 'Owner',
            timestamp: now,
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'STG2-1',
            validationHash: 'H-STG2-1',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
        await DatabaseHelper.instance.openShift(
          ShiftModel(cashierId: 1, cashierName: 'Owner', startingCash: 500000, startTime: now),
        );
      });

      final owner = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);
      final auth = _QaAuth(owner);
      final cashFlow = CashFlowProvider();
      await tester.runAsync(() => cashFlow.checkOpenShift());

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: CashFlowScreen()),
          ),
        ),
      );
      await _drainAsync(tester, untilFound: find.text('Rincian Kategori Arus Kas Periode'), steps: 30);
      expect(tester.takeException(), isNull);

      expect(find.text('Catat Uang Laci & Kas'), findsOneWidget);
      expect(find.text('Bayar / Biaya'), findsOneWidget);
      expect(find.text('Uang Masuk'), findsOneWidget);
      expect(find.text('Pindah Kas <-> Bank'), findsOneWidget);
      // Sakelar akuntansi teknis lama tidak boleh muncul
      expect(find.textContaining('Mutasi / Transfer Internal'), findsNothing);

      // Pilih mode Pindah Kas <-> Bank -> muncul pilihan arah Setor / Tarik tanpa switch
      final transferBtn = find.text('Pindah Kas <-> Bank').first;
      await tester.ensureVisible(transferBtn);
      await tester.pump();
      await tester.tap(transferBtn);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Setor Laci -> Bank'), findsOneWidget);
      expect(find.text('Tarik Bank -> Laci'), findsOneWidget);

      final amountField = find.widgetWithText(TextField, 'Nominal (Rp) *');
      await tester.ensureVisible(amountField);
      await tester.enterText(amountField, '100000');
      final noteField = find.widgetWithText(TextField, 'Keterangan / Penerima');
      await tester.ensureVisible(noteField);
      await tester.enterText(noteField, 'Setor BCA malam');
      final submitBtn = find.text('Catat Pindah Kas <-> Bank');
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await _drainAsync(tester, untilFound: find.textContaining('Setor BCA malam'));
      expect(tester.takeException(), isNull);

      final report = await tester.runAsync(
        () => DatabaseHelper.instance.getCashFlowReport(now, now),
      );
      final entries = (report!['entries'] as List<dynamic>).cast<Map<String, dynamic>>();
      expect(entries.any((e) => e['isInternalTransfer'] == true && e['amount'] == 100000.0), isTrue);
    });

    testWidgets('WarehouseDocsScreen Terima Cabang keeps Scan QR & File primary and moves Paste into Opsi Lanjutan',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      final owner = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);
      final auth = _QaAuth(owner);

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: WarehouseDocsScreen(initialTabIndex: 1)),
          ),
        ),
      );
      await _drainAsync(tester, untilFound: find.text('Scan QR Paket'));
      expect(tester.takeException(), isNull);

      expect(find.text('Scan QR Paket'), findsOneWidget);
      expect(find.text('Pilih File .kttrf (WA)'), findsOneWidget);
      // Tombol tempel teks mentah tersembunyi di PopupMenu Opsi Lanjutan
      expect(find.text('Tempel Kode'), findsNothing);
      await tester.tap(find.byTooltip('Opsi Lanjutan'));
      await tester.pumpAndSettle();
      expect(find.text('Opsi Cadangan: Tempel Kode Teks'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('DailyReportScreen shows Ringkasan Tutup Hari with cash/non-cash/valid+void counts & RBAC profit guard',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      await tester.runAsync(() async {
        final db = DatabaseHelper.instance;
        final now = DateTime.now();
        await db.insertAttendance(
          AttendanceModel(
            employeeId: 1,
            employeeName: 'Owner',
            timestamp: now,
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'STG2-2',
            validationHash: 'H-STG2-2',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
        final shiftId = await db.openShift(
          ShiftModel(cashierId: 1, cashierName: 'Owner', startingCash: 100000, startTime: now),
        );
        final prodId = await db.insertProduct(
          ProductModel(code: 'RPT-1', name: 'Minyak 1L', costPrice: 15000, sellingPrice: 20000, stock: 30),
        );
        await db.insertTransaction(
          TransactionModel(
            invoiceNumber: 'INV-OK-1',
            date: now,
            cashierId: 1,
            cashierName: 'Owner',
            shiftId: shiftId,
            subtotal: 40000,
            grandTotal: 40000,
            paymentMethod: 'tunai',
            amountPaid: 40000,
            items: [
              TransactionItemModel(
                productId: prodId,
                productCode: 'RPT-1',
                productName: 'Minyak 1L',
                unitName: 'Botol',
                qty: 2,
                unitPrice: 20000,
                costPrice: 15000,
                subtotal: 40000,
              ),
            ],
          ),
          shiftId: shiftId,
        );
        await db.insertTransaction(
          TransactionModel(
            invoiceNumber: 'INV-VOID-1',
            date: now,
            cashierId: 1,
            cashierName: 'Owner',
            shiftId: shiftId,
            subtotal: 20000,
            grandTotal: 20000,
            paymentMethod: 'qris',
            amountPaid: 20000,
            status: 'voided',
            items: [
              TransactionItemModel(
                productId: prodId,
                productCode: 'RPT-1',
                productName: 'Minyak 1L',
                unitName: 'Botol',
                qty: 1,
                unitPrice: 20000,
                costPrice: 15000,
                subtotal: 20000,
              ),
            ],
          ),
          shiftId: shiftId,
        );
      });

      final owner = UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner);
      final settings = SettingsProvider();
      final cashFlow = CashFlowProvider();
      final prodProv = ProductProvider();
      await tester.runAsync(() async {
        await settings.loadSettings();
        await prodProv.loadProducts();
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: _QaAuth(owner)),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: DailyReportScreen()),
          ),
        ),
      );
      await _drainAsync(tester, untilFound: find.text('Ringkasan Tutup Hari'));
      expect(tester.takeException(), isNull);

      expect(find.text('Ringkasan Tutup Hari'), findsOneWidget);
      expect(find.text('1 Valid • 1 Batal'), findsOneWidget);
      expect(find.text('Nota Dibatalkan: 1 (Rp 20.000)'), findsOneWidget);
      expect(find.text('Lihat Laba Rincian ->'), findsOneWidget);

      // Cashier tanpa viewProfit tidak boleh melihat nominal laba kotor
      final reporterNoProfit = UserModel(
        id: 2,
        name: 'Staff Gudang',
        pin: '5678',
        role: AppRoles.cashier,
        permissions: const {AppPermissions.viewReports: true},
      );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: _QaAuth(reporterNoProfit)),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: DailyReportScreen()),
          ),
        ),
      );
      await _drainAsync(tester, untilFound: find.text('Khusus Berizin'));
      expect(find.text('Khusus Berizin'), findsOneWidget);
      expect(find.text('Lihat Laba Rincian ->'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
