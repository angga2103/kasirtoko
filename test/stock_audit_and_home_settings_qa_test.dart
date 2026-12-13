import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/return_item.dart';
import 'package:kasirtoko/models/return_order.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/debt_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/providers/service_order_provider.dart';
import 'package:kasirtoko/screens/home_screen.dart';
import 'package:kasirtoko/screens/products/product_form_screen.dart';
import 'package:kasirtoko/screens/products/stock_card_audit_screen.dart';
import 'package:kasirtoko/screens/settings/settings_screen.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _QaAuthProvider extends AuthProvider {
  final UserModel _user;
  final List<String> logs = [];

  _QaAuthProvider(this._user);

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
  }) async {
    logs.add('$actionType:$details');
  }
}

class _QaServerProvider extends PosServerProvider {
  bool mockRunning = false;

  @override
  bool get isRunning => mockRunning;

  @override
  int get port => 8443;

  @override
  List<String> get localIps => const ['192.168.1.10'];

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
}

Future<void> _drainAsync(WidgetTester tester, {Finder? untilFound, int steps = 15}) async {
  for (var i = 0; i < steps; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
    if (untilFound != null && untilFound.evaluate().isNotEmpty) {
      break;
    }
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _scrollTo(
  WidgetTester tester,
  Finder finder, {
  double dy = -180,
  int maxDrags = 20,
}) async {
  final scrollable = find.byType(Scrollable).first;
  for (var i = 0; i < maxDrags && finder.evaluate().isEmpty; i++) {
    await tester.drag(scrollable, Offset(0, dy));
    await tester.pump();
  }
  if (finder.evaluate().isNotEmpty) {
    await tester.ensureVisible(finder.first);
    await tester.pump();
  }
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

  group('Stock Audit Backend & Manual Write-off / Edit Gaps', () {
    setUp(() async {
      await DatabaseHelper.instance.openTestDatabase();
    });

    tearDown(() async {
      await DatabaseHelper.instance.closeTestDatabase();
    });

    test('updateProduct logs manual_adjust on tracked stock change & ignores untracked/unchanged', () async {
      final db = DatabaseHelper.instance;
      final prodId = await db.insertProduct(
        ProductModel(code: 'SKU-01', name: 'Beras 5Kg', sellingPrice: 75000, stock: 20),
      );
      final orig = (await db.getProducts()).firstWhere((p) => p.id == prodId);

      // Edit harga saja tanpa ubah stok -> tidak boleh membuat manual_adjust palsu
      await db.updateProduct(
        ProductModel(
          id: orig.id,
          code: orig.code,
          name: orig.name,
          sellingPrice: 78000,
          stock: 20,
          quarantineStock: 2,
          damagedStock: 1,
        ),
        userId: 2,
        userName: 'Supervisor',
      );
      var movements = await db.getInventoryMovements(productId: prodId);
      expect(movements.where((m) => m.movementType == MovementTypes.manualAdjust), isEmpty);

      // Edit stok manual dari 20 -> 25 -> wajib tercatat manual_adjust +5
      await db.updateProduct(
        ProductModel(
          id: orig.id,
          code: orig.code,
          name: orig.name,
          sellingPrice: 78000,
          stock: 25,
          quarantineStock: 2,
          damagedStock: 1,
        ),
        userId: 2,
        userName: 'Supervisor',
      );
      movements = await db.getInventoryMovements(productId: prodId);
      final manualRows = movements.where((m) => m.movementType == MovementTypes.manualAdjust).toList();
      expect(manualRows.length, 1);
      expect(manualRows.first.qtyDelta, 5.0);
      expect(manualRows.first.stockBefore, 20.0);
      expect(manualRows.first.stockAfter, 25.0);
      expect(manualRows.first.referenceType, 'manual_product_edit');
      expect(manualRows.first.userName, 'Supervisor');
    });

    test('recordProductStockOut handles damaged_out (with/without damaged bucket), lost_out, internal_out & guards', () async {
      final db = DatabaseHelper.instance;
      final prodId = await db.insertProduct(
        ProductModel(code: 'SKU-02', name: 'Susu Kaleng', sellingPrice: 15000, stock: 30),
      );

      // Guard: empty note
      await expectLater(
        () => db.recordProductStockOut(
          productId: prodId,
          reasonCategory: MovementTypes.damagedOut,
          qty: 2,
          note: '   ',
        ),
        throwsA(isA<StateError>()),
      );

      // Guard: insufficient stock
      await expectLater(
        () => db.recordProductStockOut(
          productId: prodId,
          reasonCategory: MovementTypes.lostOut,
          qty: 50,
          note: 'Tes over',
        ),
        throwsA(isA<StateError>()),
      );

      // 1. Damaged out + move to damaged bucket (3 pcs)
      await db.recordProductStockOut(
        productId: prodId,
        reasonCategory: MovementTypes.damagedOut,
        qty: 3,
        note: 'Kaleng penyok & kadaluarsa',
        moveToDamagedBucket: true,
        userId: 1,
        userName: 'Owner',
      );

      // 2. Lost out (2 pcs)
      await db.recordProductStockOut(
        productId: prodId,
        reasonCategory: MovementTypes.lostOut,
        qty: 2,
        note: 'Hilang di rak depan',
        userId: 1,
        userName: 'Owner',
      );

      // 3. Internal out (4 pcs)
      await db.recordProductStockOut(
        productId: prodId,
        reasonCategory: MovementTypes.internalOut,
        qty: 4,
        note: 'Dipakai pantry toko',
        userId: 1,
        userName: 'Owner',
      );

      final updated = (await db.getProducts()).firstWhere((p) => p.id == prodId);
      expect(updated.stock, 21.0); // 30 - 3 - 2 - 4
      expect(updated.damagedStock, 3.0);

      final auditLogs = await db.getAuditLogs();
      expect(auditLogs.where((a) => a.actionType == 'catat_mutasi_stok').length, 3);

      // Summary must NOT double-count damagedOut (3) + damagedIn(stock_writeoff=3); damagedLost = 3 + 2 = 5!
      final now = DateTime.now();
      final summary = await db.getStockAuditSummary(productId: prodId, start: now, end: now);
      expect(summary['totalOut'], 9.0); // only sellable bucket negative deltas
      expect(summary['damagedLost'], 5.0); // 3 damagedOut + 2 lostOut (no double count!)
      expect(summary['internalOut'], 4.0);
    });

    test('getStockAuditSummary separates sale_out, promo_out, return_in, damaged_in, and internal_out accurately', () async {
      final db = DatabaseHelper.instance;
      final now = DateTime.now();
      await db.insertAttendance(
        AttendanceModel(
          employeeId: 1,
          employeeName: 'Kasir A',
          timestamp: now,
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'AUD-1',
          validationHash: 'H-AUD-1',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );
      final shiftId = await db.openShift(
        ShiftModel(cashierId: 1, cashierName: 'Kasir A', startingCash: 100000, startTime: now),
      );
      final prodId = await db.insertProduct(
        ProductModel(code: 'MIN-01', name: 'Teh Botol', sellingPrice: 5000, costPrice: 3500, stock: 50),
      );

      // Sale: 4 regular + 1 promo bonus free
      final trxId = await db.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-AUD-1',
          date: now,
          cashierId: 1,
          cashierName: 'Kasir A',
          shiftId: shiftId,
          subtotal: 20000,
          discountTotal: 2000,
          grandTotal: 18000,
          paymentMethod: 'tunai',
          amountPaid: 20000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'MIN-01',
              productName: 'Teh Botol',
              unitName: 'Pcs',
              qty: 4,
              unitPrice: 5000,
              costPrice: 3500,
              subtotal: 20000,
            ),
            TransactionItemModel(
              productId: prodId,
              productCode: 'MIN-01',
              productName: 'Teh Botol',
              unitName: 'Pcs',
              qty: 1,
              unitPrice: 0,
              costPrice: 3500,
              subtotal: 0,
              isPromoBonus: true,
              promoName: 'Beli 4 Gratis 1',
            ),
          ],
        ),
        shiftId: shiftId,
      );

      // Return: 1 good (restockable) + 1 damaged from customer return
      await db.insertReturnOrder(
        ReturnOrderModel(
          returnNumber: 'RTR-AUD-1',
          transactionId: trxId,
          invoiceNumber: 'INV-AUD-1',
          date: now,
          cashierId: 1,
          cashierName: 'Kasir A',
          totalRefund: 10000,
          refundMethod: RefundMethods.tunai,
          reason: 'Retur sebagian',
          items: [
            ReturnItemModel(
              productId: prodId,
              productName: 'Teh Botol',
              unitName: 'Pcs',
              returnQty: 1,
              refundPrice: 5000,
              costPrice: 3500,
              condition: ReturnConditions.baik,
              stockTreatment: StockTreatments.restockSellable,
            ),
            ReturnItemModel(
              productId: prodId,
              productName: 'Teh Botol',
              unitName: 'Pcs',
              returnQty: 1,
              refundPrice: 5000,
              costPrice: 3500,
              condition: ReturnConditions.rusak,
              stockTreatment: StockTreatments.damaged,
            ),
          ],
        ),
        shiftId: shiftId,
      );

      // Internal use 2 pcs
      await db.recordProductStockOut(
        productId: prodId,
        reasonCategory: MovementTypes.internalOut,
        qty: 2,
        note: 'Minuman tamu toko',
      );

      final summary = await db.getStockAuditSummary(productId: prodId, start: now, end: now);
      expect(summary['saleOut'], 4.0);
      expect(summary['promoOut'], 1.0);
      expect(summary['returnIn'], 1.0);
      expect(summary['damagedLost'], 1.0); // 1 damaged_in from return_order
      expect(summary['internalOut'], 2.0);
      expect(summary['totalOut'], 7.0); // 4 sale + 1 promo + 2 internal
      expect(summary['totalIn'], 1.0); // 1 returnIn sellable

      final afterProd = (await db.getProducts()).firstWhere((p) => p.id == prodId);
      expect(afterProd.stock, 44.0); // 50 - 5 + 1 - 2
      expect(afterProd.damagedStock, 1.0);
    });

    testWidgets('ProductFormScreen preserves quarantineStock & damagedStock on edit while logging manual stock edit',
        (tester) async {
      final db = DatabaseHelper.instance;
      late int id;
      late ProductModel seeded;
      final auth = _QaAuthProvider(UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner));
      final settings = SettingsProvider();
      final prodProv = ProductProvider();

      await tester.runAsync(() async {
        id = await db.insertProduct(
          ProductModel(
            code: 'KEEP-01',
            name: 'Kopi Sachet',
            sellingPrice: 2000,
            stock: 40,
            quarantineStock: 5,
            damagedStock: 3,
          ),
        );
        seeded = (await db.getProducts()).firstWhere((p) => p.id == id);
        await settings.loadSettings();
        await prodProv.loadProducts();
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
          ],
          child: MaterialApp(home: ProductFormScreen(productToEdit: seeded)),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
      await tester.pumpAndSettle();

      // Ubah stok awal 40 -> 36 lewat form
      final stockField = find.widgetWithText(TextFormField, '40');
      expect(stockField, findsOneWidget);
      await tester.enterText(stockField, '36');

      final saveBtn = find.text('SIMPAN PRODUK');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await _drainAsync(tester);

      final updated = await tester.runAsync(
        () async => (await db.getProducts()).firstWhere((p) => p.id == id),
      );
      expect(updated!.stock, 36.0);
      expect(updated.quarantineStock, 5.0);
      expect(updated.damagedStock, 3.0);

      final moves = await tester.runAsync(
        () => db.getInventoryMovements(
          productId: id,
          movementTypes: const [MovementTypes.manualAdjust],
        ),
      );
      expect(moves!.length, 1);
      expect(moves.first.qtyDelta, -4.0);
    });
  });

  group('StockCardAuditScreen Widget QA & Responsive Layout', () {
    testWidgets('StockCardAuditScreen filters movements, records stock out & renders zero overflow at 320x640 @1.5x',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      late int prodId;
      await tester.runAsync(() async {
        final db = DatabaseHelper.instance;
        final now = DateTime.now();
        await db.insertAttendance(
          AttendanceModel(
            employeeId: 1,
            employeeName: 'Kasir Uji',
            timestamp: now,
            type: 'masuk',
            status: 'tepat_waktu',
            challengeCode: 'AUD-2',
            validationHash: 'H-AUD-2',
            photoPath: '',
            isLivenessPassed: true,
          ),
        );
        final shiftId = await db.openShift(
          ShiftModel(cashierId: 1, cashierName: 'Kasir Uji', startingCash: 50000, startTime: now),
        );
        prodId = await db.insertProduct(
          ProductModel(code: 'AUD-1', name: 'Sabun Cair 500ml', sellingPrice: 22000, stock: 25),
        );
        await db.insertTransaction(
          TransactionModel(
            invoiceNumber: 'INV-SC-1',
            date: now,
            cashierId: 1,
            cashierName: 'Kasir Uji',
            shiftId: shiftId,
            subtotal: 44000,
            grandTotal: 44000,
            paymentMethod: 'tunai',
            amountPaid: 50000,
            items: [
              TransactionItemModel(
                productId: prodId,
                productCode: 'AUD-1',
                productName: 'Sabun Cair 500ml',
                unitName: 'Botol',
                qty: 2,
                unitPrice: 22000,
                subtotal: 44000,
              ),
              TransactionItemModel(
                productId: prodId,
                productCode: 'AUD-1',
                productName: 'Sabun Cair 500ml',
                unitName: 'Botol',
                qty: 1,
                unitPrice: 0,
                subtotal: 0,
                isPromoBonus: true,
                promoName: 'Promo Akhir Pekan',
              ),
            ],
          ),
          shiftId: shiftId,
        );
        await db.recordProductStockOut(
          productId: prodId,
          reasonCategory: MovementTypes.damagedOut,
          qty: 1,
          note: 'Botol bocor saat display',
          moveToDamagedBucket: true,
        );
      });

      final prod = await tester.runAsync(
        () async => (await DatabaseHelper.instance.getProducts()).firstWhere((p) => p.id == prodId),
      );

      final auth = _QaAuthProvider(UserModel(id: 1, name: 'Owner', pin: '1234', role: AppRoles.owner));
      final prodProv = ProductProvider();
      await tester.runAsync(() => prodProv.loadProducts());

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
          ],
          child: MediaQuery(
            data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: StockCardAuditScreen(initialProduct: prod)),
          ),
        ),
      );
      await _drainAsync(tester, untilFound: find.textContaining('Riwayat Keluar-Masuk (4)'));
      expect(tester.takeException(), isNull);

      expect(find.text('Kartu Stok & Audit Mutasi'), findsOneWidget);

      await _scrollTo(tester, find.textContaining('Botol bocor saat display'));
      expect(find.textContaining('Botol bocor saat display'), findsAtLeastNWidgets(1));
      await _scrollTo(tester, find.textContaining('Promo Akhir Pekan'));
      expect(find.textContaining('Promo Akhir Pekan'), findsAtLeastNWidgets(1));
      await _scrollTo(tester, find.textContaining('INV-SC-1'));
      expect(find.textContaining('INV-SC-1'), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);

      // Scroll kembali ke FilterCard dan filter hanya 'Promo Gratis'
      await _scrollTo(tester, find.text('Filter Produk'), dy: 220);
      final promoChip = find.widgetWithText(ChoiceChip, 'Promo Gratis');
      await tester.ensureVisible(promoChip);
      await tester.pump();
      await tester.tap(promoChip);
      await _drainAsync(tester, untilFound: find.textContaining('Riwayat Keluar-Masuk (1)'));
      await _scrollTo(tester, find.textContaining('Keluar Promo (Gratis)'));
      expect(find.textContaining('Keluar Promo (Gratis)'), findsAtLeastNWidgets(1));
      expect(find.textContaining('Botol bocor saat display'), findsNothing);

      // Kembalikan ke 'Semua' dan catat pemakaian toko via UI dialog
      await _scrollTo(tester, find.text('Filter Produk'), dy: 220);
      final allChip = find.widgetWithText(ChoiceChip, 'Semua');
      await tester.ensureVisible(allChip);
      await tester.pump();
      await tester.tap(allChip);
      await _drainAsync(tester, untilFound: find.textContaining('Riwayat Keluar-Masuk (4)'));

      await tester.tap(find.text('Catat Keluar'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Pilih alasan 'Dipakai Keperluan Toko Sendiri'
      final reasonDropdown = find.text('Barang Rusak / Pecah / Kadaluarsa').last;
      await tester.ensureVisible(reasonDropdown);
      await tester.pump();
      await tester.tap(reasonDropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dipakai Keperluan Toko Sendiri').last);
      await tester.pumpAndSettle();

      final qtyField = find.widgetWithText(TextField, '1');
      await tester.ensureVisible(qtyField);
      await tester.enterText(qtyField, '2');
      final noteField = find.widgetWithText(TextField, 'Keterangan / Bukti Kejadian *');
      await tester.ensureVisible(noteField);
      await tester.enterText(noteField, 'Dipakai cuci lap kasir');
      final saveMutasiBtn = find.text('Simpan Mutasi');
      await tester.ensureVisible(saveMutasiBtn);
      await tester.pump();
      await tester.tap(saveMutasiBtn);
      await _drainAsync(tester, untilFound: find.textContaining('Riwayat Keluar-Masuk (5)'));

      await _scrollTo(tester, find.textContaining('Dipakai cuci lap kasir'));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Dipakai cuci lap kasir'), findsOneWidget);

      final freshProd = await tester.runAsync(
        () async => (await DatabaseHelper.instance.getProducts()).firstWhere((p) => p.id == prodId),
      );
      expect(freshProd!.stock, 19.0); // 25 - 2 sale - 1 promo - 1 damaged - 2 internal
    });
  });

  group('Simplified HomeScreen & SettingsScreen QA', () {
    testWidgets('HomeScreen shows Kartu Stok, hides removed admin tiles, and honors optional module toggles',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      final owner = UserModel(id: 1, name: 'Owner QA', pin: '1234', role: AppRoles.owner);
      final auth = _QaAuthProvider(owner);
      final cashFlow = CashFlowProvider();
      final productProv = ProductProvider();
      final debtProv = DebtProvider();
      final settings = SettingsProvider();
      final serviceProv = ServiceOrderProvider();

      await tester.runAsync(() async {
        await settings.loadSettings();
        await settings.updateOptionalModules(
          enableService: false,
          enableExpiry: false,
          enableTransfer: false,
        );
        await productProv.loadProducts();
        await cashFlow.checkOpenShift();
        await debtProv.loadDebts();
        await serviceProv.loadOrders();
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<CashFlowProvider>.value(value: cashFlow),
            ChangeNotifierProvider<ProductProvider>.value(value: productProv),
            ChangeNotifierProvider<DebtProvider>.value(value: debtProv),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<ServiceOrderProvider>.value(value: serviceProv),
          ],
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await _drainAsync(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('Menu Operasional Harian'), findsOneWidget);
      expect(find.text('Kartu Stok'), findsOneWidget);
      expect(find.text('Pengaturan Toko'), findsOneWidget);

      // Tile yang dipindah ke Pengaturan Toko harus hilang dari Beranda
      expect(find.text('Desain Struk'), findsNothing);
      expect(find.text('Karyawan'), findsNothing);
      expect(find.text('Log Audit'), findsNothing);
      expect(find.text('Server LAN'), findsNothing);
      expect(find.text('Backup Data'), findsNothing);

      // Modul opsional yang dimatikan harus ikut tersembunyi
      expect(find.text('Servis'), findsNothing);
      expect(find.text('Kadaluarsa'), findsNothing);
      expect(find.text('Kirim / Terima'), findsNothing);

      // Nyalakan kembali modul opsional -> langsung muncul reaktif di Beranda
      await tester.runAsync(() async {
        await settings.updateOptionalModules(
          enableService: true,
          enableExpiry: true,
          enableTransfer: true,
        );
      });
      await tester.pump();
      expect(find.text('Servis'), findsOneWidget);
      expect(find.text('Kadaluarsa'), findsOneWidget);
      expect(find.text('Kirim / Terima'), findsOneWidget);
    });

    testWidgets('SettingsScreen collapses Pengaturan Lanjutan, saves module switches & renders zero overflow at 320x640 @1.5x',
        (tester) async {
      await tester.runAsync(() => DatabaseHelper.instance.openTestDatabase());
      addTearDown(() => _settleCleanly(tester));

      final owner = UserModel(id: 1, name: 'Owner QA', pin: '1234', role: AppRoles.owner);
      final auth = _QaAuthProvider(owner);
      final settings = SettingsProvider();
      final printerProv = PrinterProvider();
      final serverProv = _QaServerProvider();

      await tester.runAsync(() async {
        await settings.loadSettings();
        await printerProv.loadPrinters();
      });

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<PrinterProvider>.value(value: printerProv),
            ChangeNotifierProvider<PosServerProvider>.value(value: serverProv),
          ],
          child: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.5)),
            child: MaterialApp(home: SettingsScreen()),
          ),
        ),
      );
      await _drainAsync(tester);
      expect(tester.takeException(), isNull);

      expect(find.text('Pengaturan Toko'), findsOneWidget);
      expect(find.text('Pusat Backup & Pulihkan Data (.ktbak)'), findsOneWidget);
      expect(find.text('Log Audit Keamanan'), findsOneWidget);
      expect(find.text('Kasir Multi-HP & Laci Kas'), findsOneWidget);

      // Pengaturan Lanjutan terlipat saat awal -> Nama Cabang belum terlihat di layar
      expect(find.text('Nama Cabang'), findsNothing);

      // Matikan switch Pantau Kadaluarsa (FEFO) -> tersimpan ke SettingsProvider
      final expirySwitch = find.text('Pantau Kadaluarsa (FEFO)');
      await tester.scrollUntilVisible(expirySwitch, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(expirySwitch);
      await _drainAsync(tester);
      expect(settings.enableExpiryModule, isFalse);

      // Buka Pengaturan Lanjutan -> Alamat Lengkap & Nama Cabang muncul tanpa overflow
      final advTile = find.text('Pengaturan Lanjutan');
      await tester.scrollUntilVisible(advTile, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(advTile);
      await tester.pumpAndSettle();
      expect(find.text('Nama Cabang'), findsOneWidget);
      expect(find.text('Prefix Nota (INV)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
