import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/promo.dart';
import 'package:kasirtoko/models/receipt_config.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/store_profile.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/customer_provider.dart';
import 'package:kasirtoko/providers/pos_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/server_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/customers/customer_list_screen.dart';
import 'package:kasirtoko/screens/pos/receipt_dialog.dart';
import 'package:kasirtoko/screens/promo/promo_screen.dart';
import 'package:kasirtoko/screens/reports/daily_report_screen.dart';
import 'package:kasirtoko/screens/settings/multi_device_server_screen.dart';
import 'package:kasirtoko/services/printer/esc_pos_generator.dart';
import 'package:kasirtoko/services/promo_engine.dart';
import 'package:kasirtoko/utils/app_theme.dart';

class _FakeAuth extends AuthProvider {
  final UserModel _u = UserModel(id: 1, name: 'Owner Kasir', role: AppRoles.owner);
  @override
  UserModel? get currentUser => _u;
  @override
  bool get isLoggedIn => true;
  @override
  bool hasPermission(String key) => true;
  @override
  Future<void> logAction(String a, String d, {String? module, String objectId = '', String beforeValue = '', String afterValue = ''}) async {}
}

class _FakeProductProv extends ProductProvider {
  final List<ProductModel> _seed;
  _FakeProductProv(this._seed);
  @override
  List<ProductModel> get allProducts => _seed;
  @override
  List<ProductModel> get products => _seed;
  @override
  Future<void> loadProducts({String? query, String? category}) async {}
}

class _FakeSettingsProv extends SettingsProvider {
  @override
  BusinessType get businessType => BusinessType.general;
  @override
  String get storeName => 'TOKO BERKAH JAYA';
  @override
  String get storeAddress => 'Jl. Ahmad Yani No. 88, Kota';
  @override
  String get storePhone => '081234567890';
  @override
  ReceiptConfigModel get receiptConfig => const ReceiptConfigModel(
        paperSize: '58mm',
        returnPolicy: 'Barang yang sudah dibeli dapat ditukar maksimal 2 hari dengan nota asli.',
        footerText: 'Terima kasih atas kunjungan Anda!',
      );
  @override
  Future<void> loadSettings() async {}
}

class _FakePrinterProv extends PrinterProvider {
  @override
  Future<void> loadPrinters() async {}
}

class _FakeCashFlowProv extends CashFlowProvider {
  final ShiftModel _s = ShiftModel(
    id: 1,
    cashierId: 1,
    cashierName: 'Owner Kasir',
    startTime: DateTime(2026, 11, 29, 8, 0),
    startingCash: 100000,
    status: 'open',
  );
  @override
  ShiftModel? get currentShift => _s;
  @override
  bool get isShiftOpen => true;
  @override
  Future<void> checkOpenShift({int? cashierId, String? terminalId, int? cashRegisterId}) async {}
}

Future<void> _drainSqlTestTimers(WidgetTester tester, Directory tmp) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    await DatabaseHelper.instance.closeTestDatabase();
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Bagian 1 — PromoEngine & PosProvider Auto Promo Rules', () {
    test('percentage + min_purchase auto-applies, deduplicates, recalculates on cart change & honors opt-out', () {
      final pos = PosProvider();
      final p = ProductModel(
        id: 1,
        code: 'BRS',
        name: 'Beras 5Kg',
        category: 'Sembako',
        sellingPrice: 60000,
        stock: 20,
      );
      final now = DateTime.now();
      final promo = PromoModel(
        id: 10,
        promoCode: 'DISKON10',
        name: 'Diskon 10% Sembako',
        promoType: 'diskon_persen',
        minPurchase: 100000,
        discountValue: 10,
        targetCategory: 'Sembako',
        startDate: now.subtract(const Duration(days: 1)),
        endDate: now.add(const Duration(days: 5)),
        isAutoApply: true,
      );

      // Simulate duplicate promo entry passed in list
      pos.setPromosForTesting([promo, promo], atTime: now);

      // 1 unit = 60,000 < 100,000 -> no promo
      pos.addProduct(p);
      expect(pos.appliedPromos, isEmpty);
      expect(pos.promoDiscount, 0);

      // 2 units = 120,000 >= 100,000 -> auto-applies ONCE (12,000)
      pos.addProduct(p);
      expect(pos.appliedPromos.length, 1);
      expect(pos.promoDiscount, 12000);
      expect(pos.grandTotal, 108000);

      // Opt-out ("Tanpa Promo") clears auto promo
      pos.setPromoOptOut(true);
      expect(pos.appliedPromos, isEmpty);
      expect(pos.grandTotal, 120000);

      // Re-enable auto ("Otomatis") restores promo immediately
      pos.setPromoOptOut(false);
      expect(pos.appliedPromos.length, 1);
      expect(pos.promoDiscount, 12000);

      // Reduce qty back to 1 -> auto removes promo
      pos.updateItemQty(0, 1, p);
      expect(pos.appliedPromos, isEmpty);
      expect(pos.promoDiscount, 0);
    });

    test('Buy X Get Y awards separate gratis bonus lines (2->1, 4->2, stock cap), supports time window & priority stackability', () {
      final p = ProductModel(
        id: 2,
        code: 'TEH',
        name: 'Teh Botol',
        category: 'Minuman',
        sellingPrice: 10000,
        stock: 6,
      );
      final dayWindow = PromoModel(
        id: 20,
        promoCode: 'B2G1',
        name: 'Beli 2 Gratis 1 Teh',
        promoType: 'beli_x_gratis_y',
        buyQty: 2,
        getQty: 1,
        targetProductId: 2,
        priority: 2,
        isAutoApply: true,
        isStackable: true,
        startDate: DateTime(2026, 11, 28),
        endDate: DateTime(2026, 12, 5),
        startTime: '09:00',
        endTime: '17:00',
      );
      final nomPromo = PromoModel(
        id: 21,
        promoCode: 'POT5K',
        name: 'Potongan 5rb',
        promoType: 'potongan_nominal',
        minPurchase: 20000,
        discountValue: 5000,
        priority: 1,
        isAutoApply: true,
        isStackable: true,
        startDate: DateTime(2026, 11, 28),
        endDate: DateTime(2026, 12, 5),
      );

      final pos = PosProvider();
      pos.setPromosForTesting([dayWindow, nomPromo], atTime: DateTime(2026, 11, 29, 12, 0));

      // Add 2 paid -> (2~/2)*1 = 1 bonus + 5,000 stackable nominal off
      pos.addProduct(p);
      pos.addProduct(p);
      pos.syncProductCatalogMetadata([p]); // re-evaluate with stock cap = 6
      final noonRes = PromoEngine.evaluate(
        cartItems: pos.cartItems,
        availablePromos: [dayWindow, nomPromo],
        categoryByProductId: const {2: 'Minuman'},
        availableStockByProductId: const {2: 6},
        now: DateTime(2026, 11, 29, 12, 0),
      );
      expect(noonRes.bonusItems.single.qty, 1);
      expect(noonRes.bonusItems.single.isPromoBonus, isTrue);
      expect(noonRes.bonusItems.single.subtotal, 0);
      expect(noonRes.totalFreeGoodsValue, 10000);
      expect(noonRes.totalCartDiscount, 5000);
      expect(noonRes.appliedPromos.length, 2);

      // 4 paid with high stock => +2 free
      final res4 = PromoEngine.evaluate(
        cartItems: [
          TransactionItemModel(
            productId: p.id!,
            productCode: p.code,
            productName: p.name,
            unitName: p.baseUnit,
            qty: 4,
            unitPrice: p.sellingPrice,
            subtotal: 40000,
          ),
        ],
        availablePromos: [dayWindow],
        availableStockByProductId: const {2: 20},
        now: DateTime(2026, 11, 29, 12, 0),
      );
      expect(res4.bonusItems.single.qty, 2);
      expect(res4.totalFreeGoodsValue, 20000);

      // 5 paid with stock 6 => theoretical 2 free capped strictly to remaining 1 unit!
      final resCap = PromoEngine.evaluate(
        cartItems: [
          TransactionItemModel(
            productId: p.id!,
            productCode: p.code,
            productName: p.name,
            unitName: p.baseUnit,
            qty: 5,
            unitPrice: p.sellingPrice,
            subtotal: 50000,
          ),
        ],
        availablePromos: [dayWindow],
        availableStockByProductId: const {2: 6},
        now: DateTime(2026, 11, 29, 12, 0),
      );
      expect(resCap.bonusItems.single.qty, 1);
      expect(resCap.stockWarnings, isNotEmpty);

      // Outside 09:00-17:00 window (21:00) -> dayWindow skipped
      final nightRes = PromoEngine.evaluate(
        cartItems: pos.cartItems,
        availablePromos: [dayWindow],
        now: DateTime(2026, 11, 29, 21, 0),
      );
      expect(nightRes.bonusItems, isEmpty);
    });
  });

  group('Bagian 2 & 6 — DB v8 Migration, Stock Deduction, Quota, Reports & Void/Retur', () {
    test('DB v8 migration, Buy X Get Y checkout, quota limit, promo report, stock-out report & void reversal', () async {
      final db = DatabaseHelper.instance;
      final tmp = Directory.systemTemp.createTempSync('kt_v8_promo_');
      addTearDown(() async {
        await db.closeTestDatabase();
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });

      final dbPath = '${tmp.path}/kasirtoko_v7.db';
      final legacy = await openDatabase(
        dbPath,
        version: 7,
        onCreate: (d, v) async {
          await d.execute("CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, username TEXT, pin TEXT NOT NULL DEFAULT '', password_hash TEXT NOT NULL DEFAULT '', password_salt TEXT NOT NULL DEFAULT '', pin_hash TEXT NOT NULL DEFAULT '', phone TEXT NOT NULL DEFAULT '', photo_path TEXT, role TEXT NOT NULL DEFAULT 'cashier', permissions_json TEXT NOT NULL DEFAULT '', is_active INTEGER NOT NULL DEFAULT 1, is_deleted INTEGER NOT NULL DEFAULT 0)");
          await d.execute("CREATE TABLE products (id INTEGER PRIMARY KEY AUTOINCREMENT, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, category TEXT NOT NULL DEFAULT 'Umum', barcode TEXT DEFAULT '', is_service INTEGER NOT NULL DEFAULT 0, track_stock INTEGER NOT NULL DEFAULT 1, base_unit TEXT NOT NULL DEFAULT 'Pcs', cost_price REAL NOT NULL DEFAULT 0.0, selling_price REAL NOT NULL DEFAULT 0.0, stock REAL NOT NULL DEFAULT 0.0, quarantine_stock REAL NOT NULL DEFAULT 0.0, damaged_stock REAL NOT NULL DEFAULT 0.0, min_stock_alert REAL NOT NULL DEFAULT 5.0, image_path TEXT, is_active INTEGER NOT NULL DEFAULT 1, brand TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '', condition_type TEXT NOT NULL DEFAULT 'baru', imei_or_sn TEXT NOT NULL DEFAULT '', warranty_info TEXT NOT NULL DEFAULT '', description TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', sync_version INTEGER NOT NULL DEFAULT 1)");
          await d.execute('CREATE TABLE product_units (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL, unit_name TEXT NOT NULL, conversion_factor REAL NOT NULL, selling_price REAL NOT NULL, barcode TEXT)');
          await d.execute('CREATE TABLE tiered_prices (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL, min_qty REAL NOT NULL, price REAL NOT NULL)');
          await d.execute('CREATE TABLE product_batches (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL, batch_number TEXT NOT NULL, expiry_date TEXT NOT NULL, stock_qty REAL NOT NULL)');
          await d.execute("CREATE TABLE promos (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, promo_type TEXT NOT NULL, min_purchase REAL NOT NULL DEFAULT 0.0, discount_value REAL NOT NULL DEFAULT 0.0, buy_qty INTEGER, get_qty INTEGER, target_product_id INTEGER, target_product_name TEXT, start_date TEXT NOT NULL, end_date TEXT NOT NULL, is_active INTEGER NOT NULL DEFAULT 1, updated_at TEXT NOT NULL DEFAULT '', sync_version INTEGER NOT NULL DEFAULT 1)");
          await d.execute("CREATE TABLE customers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT NOT NULL DEFAULT '', address TEXT NOT NULL DEFAULT '', email TEXT NOT NULL DEFAULT '', points INTEGER NOT NULL DEFAULT 0, notes TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '', updated_at TEXT NOT NULL DEFAULT '', sync_version INTEGER NOT NULL DEFAULT 1)");
          await d.execute("CREATE TABLE cash_registers (id INTEGER PRIMARY KEY AUTOINCREMENT, register_code TEXT NOT NULL UNIQUE, name TEXT NOT NULL, printer_id INTEGER, is_shared INTEGER NOT NULL DEFAULT 1, is_active INTEGER NOT NULL DEFAULT 1, notes TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT '')");
          await d.execute("CREATE TABLE cash_register_assignments (id INTEGER PRIMARY KEY AUTOINCREMENT, cash_register_id INTEGER NOT NULL, terminal_id TEXT, cashier_id INTEGER, priority INTEGER NOT NULL DEFAULT 0, is_active INTEGER NOT NULL DEFAULT 1, assigned_by TEXT NOT NULL DEFAULT 'Admin', created_at TEXT NOT NULL DEFAULT '')");
          await d.execute("CREATE TABLE shifts (id INTEGER PRIMARY KEY AUTOINCREMENT, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, drawer_mode TEXT NOT NULL DEFAULT 'SHARED_DRAWER', start_time TEXT NOT NULL, end_time TEXT, starting_cash REAL NOT NULL DEFAULT 0.0, total_sales_cash REAL NOT NULL DEFAULT 0.0, total_sales_qris REAL NOT NULL DEFAULT 0.0, total_sales_transfer REAL NOT NULL DEFAULT 0.0, total_sales_kasbon REAL NOT NULL DEFAULT 0.0, total_sales_credit REAL NOT NULL DEFAULT 0.0, total_cash_in REAL NOT NULL DEFAULT 0.0, total_cash_out REAL NOT NULL DEFAULT 0.0, total_return_cash REAL NOT NULL DEFAULT 0.0, actual_cash REAL, difference REAL, status TEXT NOT NULL DEFAULT 'open', note TEXT)");
          await d.execute("CREATE TABLE transactions (id INTEGER PRIMARY KEY AUTOINCREMENT, invoice_number TEXT NOT NULL UNIQUE, date TEXT NOT NULL, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, idempotency_key TEXT, customer_id INTEGER, shift_id INTEGER, customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum', customer_phone TEXT, subtotal REAL NOT NULL, discount_total REAL NOT NULL DEFAULT 0.0, tax_amount REAL NOT NULL DEFAULT 0.0, promo_name TEXT NOT NULL DEFAULT '', grand_total REAL NOT NULL, payment_method TEXT NOT NULL, credit_used REAL NOT NULL DEFAULT 0.0, amount_paid REAL NOT NULL, change_amount REAL NOT NULL DEFAULT 0.0, status TEXT NOT NULL DEFAULT 'completed', qr_code_payload TEXT NOT NULL DEFAULT '', note TEXT, printer_snapshot_json TEXT NOT NULL DEFAULT '')");
          await d.execute("CREATE TABLE transaction_items (id INTEGER PRIMARY KEY AUTOINCREMENT, transaction_id INTEGER NOT NULL, product_id INTEGER NOT NULL, product_code TEXT NOT NULL DEFAULT '', product_name TEXT NOT NULL, unit_name TEXT NOT NULL DEFAULT 'Pcs', conversion_factor REAL NOT NULL DEFAULT 1.0, qty REAL NOT NULL, unit_price REAL NOT NULL, discount REAL NOT NULL DEFAULT 0.0, subtotal REAL NOT NULL, cost_price REAL NOT NULL DEFAULT 0.0, is_service INTEGER NOT NULL DEFAULT 0)");
          await d.execute("CREATE TABLE return_orders (id INTEGER PRIMARY KEY AUTOINCREMENT, return_number TEXT NOT NULL UNIQUE, transaction_id INTEGER NOT NULL, invoice_number TEXT NOT NULL, date TEXT NOT NULL, cashier_id INTEGER NOT NULL, cashier_name TEXT NOT NULL, customer_id INTEGER, customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum', total_refund REAL NOT NULL, refund_method TEXT NOT NULL, reason TEXT NOT NULL DEFAULT '', note TEXT, status TEXT NOT NULL DEFAULT 'completed', exchange_total REAL NOT NULL DEFAULT 0.0, difference_amount REAL NOT NULL DEFAULT 0.0, difference_payment_method TEXT NOT NULL DEFAULT '', idempotency_key TEXT, voided_at TEXT, voided_by INTEGER, voided_by_name TEXT NOT NULL DEFAULT '', void_reason TEXT NOT NULL DEFAULT '')");
          await d.execute("CREATE TABLE return_items (id INTEGER PRIMARY KEY AUTOINCREMENT, return_order_id INTEGER NOT NULL, product_id INTEGER NOT NULL, sku TEXT NOT NULL DEFAULT '', product_name TEXT NOT NULL, unit_name TEXT NOT NULL, conversion_factor REAL NOT NULL DEFAULT 1.0, purchased_qty REAL NOT NULL DEFAULT 0.0, previously_returned_qty REAL NOT NULL DEFAULT 0.0, return_qty REAL NOT NULL, refund_price REAL NOT NULL, cost_price REAL NOT NULL DEFAULT 0.0, subtotal REAL NOT NULL, condition TEXT NOT NULL, stock_treatment TEXT NOT NULL DEFAULT 'restock_sellable')");
          await d.execute("CREATE TABLE return_settlements (id INTEGER PRIMARY KEY AUTOINCREMENT, return_order_id INTEGER NOT NULL, settlement_type TEXT NOT NULL, direction TEXT NOT NULL, method TEXT NOT NULL, amount REAL NOT NULL, account_name TEXT NOT NULL DEFAULT '', reference_number TEXT NOT NULL DEFAULT '', shift_id INTEGER, settlement_shift_id INTEGER, settlement_cash_register_id INTEGER, customer_id INTEGER, cash_flow_id INTEGER, note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)");
          await d.execute("CREATE TABLE transaction_voids (id INTEGER PRIMARY KEY AUTOINCREMENT, original_transaction_id INTEGER NOT NULL, original_invoice_number TEXT NOT NULL, original_shift_id INTEGER, original_cash_register_id INTEGER NOT NULL DEFAULT 1, void_type TEXT NOT NULL DEFAULT 'post_payment_reversal', refund_method TEXT NOT NULL DEFAULT 'none', refund_amount REAL NOT NULL DEFAULT 0.0, credit_restored REAL NOT NULL DEFAULT 0.0, voided_at TEXT NOT NULL, voided_by INTEGER NOT NULL, voided_by_name TEXT NOT NULL DEFAULT 'Admin', void_reason TEXT NOT NULL DEFAULT '', settlement_shift_id INTEGER, settlement_cash_register_id INTEGER, settlement_terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_flow_id INTEGER)");
          await d.execute("CREATE TABLE inventory_movements (id INTEGER PRIMARY KEY AUTOINCREMENT, product_id INTEGER NOT NULL, sku TEXT NOT NULL DEFAULT '', product_name TEXT NOT NULL DEFAULT '', movement_type TEXT NOT NULL, bucket TEXT NOT NULL DEFAULT 'sellable', qty_delta REAL NOT NULL, stock_before REAL NOT NULL, stock_after REAL NOT NULL, bucket_before REAL NOT NULL DEFAULT 0.0, bucket_after REAL NOT NULL DEFAULT 0.0, reference_type TEXT NOT NULL DEFAULT '', reference_id INTEGER, reference_number TEXT NOT NULL DEFAULT '', user_id INTEGER NOT NULL DEFAULT 1, user_name TEXT NOT NULL DEFAULT 'Sistem', note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL)");
          await d.execute('CREATE TABLE store_settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          await d.execute("CREATE TABLE audit_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, timestamp TEXT NOT NULL, user_id INTEGER NOT NULL, user_name TEXT NOT NULL, user_role TEXT NOT NULL, action_type TEXT NOT NULL, module TEXT NOT NULL DEFAULT '', object_id TEXT NOT NULL DEFAULT '', before_value TEXT NOT NULL DEFAULT '', after_value TEXT NOT NULL DEFAULT '', details TEXT NOT NULL)");
          await d.execute("CREATE TABLE cash_flows (id INTEGER PRIMARY KEY AUTOINCREMENT, shift_id INTEGER, terminal_id TEXT NOT NULL DEFAULT 'ADMIN', cash_register_id INTEGER NOT NULL DEFAULT 1, type TEXT NOT NULL, category TEXT NOT NULL, amount REAL NOT NULL, payment_method TEXT NOT NULL DEFAULT 'tunai', account_name TEXT NOT NULL DEFAULT 'Laci Kasir', source_type TEXT NOT NULL DEFAULT 'manual', source_id TEXT NOT NULL DEFAULT '', is_internal_transfer INTEGER NOT NULL DEFAULT 0, note TEXT, date TEXT NOT NULL, cashier_name TEXT NOT NULL)");
          await d.execute("CREATE TABLE customer_debts (id INTEGER PRIMARY KEY AUTOINCREMENT, transaction_id INTEGER NOT NULL, invoice_number TEXT NOT NULL, customer_id INTEGER, customer_name TEXT NOT NULL, customer_phone TEXT NOT NULL DEFAULT '', total_debt REAL NOT NULL, paid_amount REAL NOT NULL DEFAULT 0.0, remaining_debt REAL NOT NULL, status TEXT NOT NULL DEFAULT 'belum_lunas', due_date TEXT NOT NULL, created_at TEXT NOT NULL)");
          await d.insert('store_settings', {'key': 'store_name', 'value': 'Toko Berkah V7'});
          await d.insert('products', {
            'code': 'TEH-01',
            'name': 'Teh Botol Melati',
            'category': 'Minuman',
            'selling_price': 10000.0,
            'cost_price': 6000.0,
            'stock': 10.0,
            'base_unit': 'Botol',
            'track_stock': 1,
          });
          await d.insert('promos', {
            'name': 'Beli 2 Gratis 1 Quota 1',
            'promo_type': 'beli_x_gratis_y',
            'buy_qty': 2,
            'get_qty': 1,
            'target_product_id': 1,
            'start_date': DateTime.now().subtract(const Duration(days: 1)).toIso8601String(),
            'end_date': DateTime.now().add(const Duration(days: 5)).toIso8601String(),
            'is_active': 1,
          });
        },
      );
      await legacy.close();

      // Open cleanly at v8 -> verifies non-destructive upgrade
      final upgraded = await db.openTestDatabase(path: dbPath, deleteIfExists: false);
      expect(await upgraded.getVersion(), DatabaseHelper.dbVersion);
      expect(await db.getSetting('store_name'), 'Toko Berkah V7');

      final rawDb = await db.database;
      await rawDb.insert('cash_registers', {'id': 1, 'register_code': 'REG-MAIN', 'name': 'Utama', 'created_at': DateTime.now().toIso8601String()}, conflictAlgorithm: ConflictAlgorithm.ignore);
      await rawDb.insert('shifts', {
        'id': 1,
        'cashier_id': 1,
        'cashier_name': 'Kasir 1',
        'start_time': DateTime.now().toIso8601String(),
        'status': 'open',
      });

      final promos = await db.getActivePromos();
      expect(promos.length, 1);
      final quotaPromo = promos.first.copyWith(promoCode: 'B2G1Q1', usageQuota: 1);
      await db.updatePromo(quotaPromo);

      final prod = (await db.getProducts()).first;
      final eval = PromoEngine.evaluate(
        cartItems: [
          TransactionItemModel(
            productId: prod.id!,
            productCode: prod.code,
            productName: prod.name,
            unitName: prod.baseUnit,
            conversionFactor: 1.0,
            qty: 4.0,
            unitPrice: prod.sellingPrice,
            subtotal: 40000.0,
            costPrice: prod.costPrice,
          ),
        ],
        availablePromos: [quotaPromo],
        availableStockByProductId: {prod.id!: prod.stock},
      );
      expect(eval.bonusItems.single.qty, 2.0);
      expect(eval.totalFreeGoodsValue, 20000.0);

      final trxId = await db.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-20261129-000123',
          date: DateTime.now(),
          cashierId: 1,
          cashierName: 'Kasir 1',
          terminalId: 'ADMIN',
          cashRegisterId: 1,
          shiftId: 1,
          customerName: 'Pelanggan Umum',
          subtotal: 40000.0,
          discountTotal: 0.0,
          taxAmount: 0.0,
          promoName: eval.primaryPromoLabel,
          promoFreeValue: eval.totalFreeGoodsValue,
          promoSnapshotJson: eval.snapshotJson,
          grandTotal: 40000.0,
          paymentMethod: 'tunai',
          amountPaid: 40000.0,
          changeAmount: 0.0,
          items: [
            TransactionItemModel(
              productId: prod.id!,
              productCode: prod.code,
              productName: prod.name,
              unitName: prod.baseUnit,
              qty: 4.0,
              unitPrice: prod.sellingPrice,
              subtotal: 40000.0,
              costPrice: prod.costPrice,
            ),
            ...eval.bonusItems,
          ],
        ),
      );

      // Verify single clean stock deduction: 10 - 4(paid) - 2(free) = 4
      final prodAfter = (await db.getProducts()).first;
      expect(prodAfter.stock, 4.0);

      final moves = await rawDb.query(
        'inventory_movements',
        where: 'reference_id = ?',
        whereArgs: [trxId],
        orderBy: 'id ASC',
      );
      expect(moves.map((m) => m['movement_type']).toList(), [MovementTypes.saleOut, MovementTypes.promoOut]);
      expect(moves.map((m) => m['qty_delta']).toList(), [-4.0, -2.0]);

      // Verify usage quota bumped to 1/1 -> second attempt rejected atomically!
      final reloadedPromo = (await db.getActivePromos()).first;
      expect(reloadedPromo.usedCount, 1);
      expect(reloadedPromo.hasQuotaRemaining, isFalse);
      await expectLater(
        () => db.insertTransaction(
          TransactionModel(
            invoiceNumber: 'INV-20261129-000124',
            date: DateTime.now(),
            cashierId: 1,
            cashierName: 'Kasir 1',
            shiftId: 1,
            subtotal: 20000,
            promoName: eval.primaryPromoLabel,
            promoFreeValue: eval.totalFreeGoodsValue,
            promoSnapshotJson: eval.snapshotJson,
            grandTotal: 20000,
            paymentMethod: 'tunai',
            amountPaid: 20000,
            items: [
              TransactionItemModel(
                productId: prod.id!,
                productCode: prod.code,
                productName: prod.name,
                unitName: prod.baseUnit,
                qty: 2,
                unitPrice: 10000,
                subtotal: 20000,
              ),
              ...eval.bonusItems,
            ],
          ),
        ),
        throwsStateError,
      );

      // Verify Promo Report + Stock-Out Report match exact numbers
      final day = DateTime.now();
      final usageRpt = await db.getPromoUsageReport(day, day);
      expect(usageRpt['txCount'], 1);
      expect(usageRpt['totalFreeQty'], 2.0);
      expect(usageRpt['totalFreeValue'], 20000.0);

      final stockRpt = await db.getPromoStockOutReport(day, day);
      expect(stockRpt.single['normalSoldQty'], 4.0);
      expect(stockRpt.single['promoFreeQty'], 2.0);
      expect(stockRpt.single['totalStockOut'], 6.0);

      // Verify bonus item refund price == 0.0 vs paid item == 10000.0
      final savedTrx = (await db.getTransactionsByDateRange(day.subtract(const Duration(days: 1)), day.add(const Duration(days: 1)))).first;
      final paidLine = savedTrx.items.firstWhere((i) => !i.isPromoBonus);
      final freeLine = savedTrx.items.firstWhere((i) => i.isPromoBonus);
      expect(DatabaseHelper.effectiveUnitPriceForReturn(savedTrx, paidLine), 10000.0);
      expect(DatabaseHelper.effectiveUnitPriceForReturn(savedTrx, freeLine), 0.0);

      // Void transaction -> restores 6 units -> stock back to 10, quota back to 0, excluded from reports!
      await db.voidTransaction(trxId, reason: 'Salah input', voidedByName: 'Owner');
      expect((await db.getProducts()).first.stock, 10.0);
      expect((await db.getActivePromos()).first.usedCount, 0);
      final usageAfterVoid = await db.getPromoUsageReport(day, day);
      expect(usageAfterVoid['txCount'], 0);
      final stockAfterVoid = await db.getPromoStockOutReport(day, day);
      expect(stockAfterVoid, isEmpty);
    });
  });

  group('Bagian 3 — Receipt Single-Line Invoice, Word Wrapping & No Duplicate Footer', () {
    test('EscPosGenerator 58mm keeps NO: INV-... on a single line, word-wraps footer & prints GRATIS PROMO', () async {
      final trx = TransactionModel(
        id: 1,
        invoiceNumber: 'INV-20261129-000123',
        date: DateTime(2026, 11, 29, 14, 25),
        cashierId: 1,
        cashierName: 'Kasir 2',
        subtotal: 72000,
        discountTotal: 7200,
        promoName: 'Promo Akhir Pekan (10%)',
        promoFreeValue: 10000,
        promoSnapshotJson: jsonEncode([
          {'promo_name': 'Diskon 10%', 'discount_amount': 7200, 'percentage_applied': 10},
          {'promo_name': 'Beli 2 Gratis 1', 'free_items_qty': 1, 'free_items_value': 10000},
        ]),
        grandTotal: 64800,
        paymentMethod: 'qris',
        amountPaid: 64800,
        changeAmount: 0,
        items: [
          TransactionItemModel(
            productId: 1,
            productCode: 'BRS',
            productName: 'Beras Ramos Super 5Kg',
            unitName: 'Karung',
            qty: 1,
            unitPrice: 72000,
            subtotal: 72000,
          ),
          TransactionItemModel(
            productId: 2,
            productCode: 'TEH',
            productName: 'Teh Melati',
            unitName: 'Botol',
            qty: 1,
            unitPrice: 10000,
            discount: 10000,
            subtotal: 0,
            isPromoBonus: true,
            promoName: 'Beli 2 Gratis 1',
          ),
        ],
      );

      final bytes = EscPosGenerator.buildTransactionReceipt(
        transaction: trx,
        storeName: 'TOKO BERKAH JAYA',
        storeAddress: 'Jl. Ahmad Yani No. 88, Kota',
        storePhone: '081234567890',
        config: const ReceiptConfigModel(
          paperSize: '58mm',
          returnPolicy: 'Barang yang sudah dibeli dapat ditukar maksimal 2 hari dengan nota asli.',
          footerText: 'Terima kasih atas kunjungan Anda!',
          showCashier: true,
          showAddress: true,
          showPhone: true,
          showQrInvoice: false,
        ),
        charWidth: 32,
      );
      final ascii = String.fromCharCodes(bytes.where((b) => (b >= 32 && b <= 126) || b == 10));

      // Single-line invoice (never split across lines)
      expect(ascii, contains('NO: INV-20261129-000123\n'));
      // GRATIS PROMO bonus rendered cleanly
      expect(ascii, contains('GRATIS PROMO'));
      expect(ascii, contains('Rp 0'));
      // Word boundary wrap (never splits "ditukar" into "d\nitukar")
      expect(ascii.contains('d\nitukar'), isFalse);
      // Duplicate return policy never printed twice
      expect(RegExp('ditukar maksimal 2 hari').allMatches(ascii).length, 1);
    });

    testWidgets('ReceiptDialog displays single-line NO: INV-... & GRATIS PROMO without overflow', (tester) async {
      final trx = TransactionModel(
        id: 1,
        invoiceNumber: 'INV-20261129-000123',
        date: DateTime(2026, 11, 29, 14, 25),
        cashierId: 1,
        cashierName: 'Kasir 2',
        subtotal: 20000,
        promoName: 'Beli 2 Gratis 1',
        promoFreeValue: 10000,
        grandTotal: 20000,
        paymentMethod: 'tunai',
        amountPaid: 20000,
        changeAmount: 0,
        items: [
          TransactionItemModel(
            productId: 2,
            productCode: 'TEH',
            productName: 'Teh Melati',
            unitName: 'Botol',
            qty: 2,
            unitPrice: 10000,
            subtotal: 20000,
          ),
          TransactionItemModel(
            productId: 2,
            productCode: 'TEH',
            productName: 'Teh Melati',
            unitName: 'Botol',
            qty: 1,
            unitPrice: 10000,
            discount: 10000,
            subtotal: 0,
            isPromoBonus: true,
            promoName: 'Beli 2 Gratis 1',
          ),
        ],
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuth()),
            ChangeNotifierProvider<SettingsProvider>(create: (_) => _FakeSettingsProv()),
            ChangeNotifierProvider<PrinterProvider>(create: (_) => _FakePrinterProv()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(body: ReceiptDialog(transaction: trx)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('NO: INV-20261129-000123'), findsWidgets);
      expect(find.textContaining('GRATIS PROMO'), findsWidgets);
    });
  });

  group('Bagian 4 & 5 — Customer Red Screen Fix, PromoScreen, DailyReport Tab 6 & Network Auto-Detect UI', () {
    testWidgets('Saving and editing customer in CustomerListScreen NEVER throws _dependents.isEmpty', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('kt_cust_fix_');
      final custProv = CustomerProvider();
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase(path: '${tmp.path}/cust.db');
        await custProv.loadCustomers();
      });

      final errors = <FlutterErrorDetails>[];
      final prev = FlutterError.onError;
      addTearDown(() async {
        FlutterError.onError = prev;
        await _drainSqlTestTimers(tester, tmp);
      });

      FlutterError.onError = errors.add;
      try {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<CustomerProvider>.value(value: custProv),
              ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuth()),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              home: const CustomerListScreen(),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
          await tester.pump();
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
        }
        await tester.pumpAndSettle();

        // Open Tambah Pelanggan dialog
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();

        final dialogNameField = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ).first;
        await tester.enterText(dialogNameField, 'Ibu Ani Sejahtera');
        await tester.tap(find.text('Simpan'));
        await tester.pump();
        for (var i = 0; i < 15 && find.byType(AlertDialog).evaluate().isNotEmpty; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
          await tester.pump();
        }
        await tester.pumpAndSettle(const Duration(seconds: 2));
      } finally {
        FlutterError.onError = prev;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors.where((e) => e.exceptionAsString().contains('_dependents.isEmpty')),
        isEmpty,
        reason: errors.map((e) => e.exceptionAsString()).join('\n'),
      );
      expect(find.text('Ibu Ani Sejahtera'), findsOneWidget);
    });

    testWidgets('MultiDeviceServerScreen, PromoScreen & DailyReportScreen Tab 6 render cleanly', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('kt_net_ui_');
      final srvProv = PosServerProvider();
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase(path: '${tmp.path}/net.db');
        await srvProv.refreshStatus();
      });
      addTearDown(() async {
        srvProv.dispose();
        await _drainSqlTestTimers(tester, tmp);
      });

      final prodProv = _FakeProductProv([
        ProductModel(id: 1, code: 'P1', name: 'Produk Uji', category: 'Umum', sellingPrice: 10000, stock: 10),
      ]);

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(393, 873);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuth()),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
            ChangeNotifierProvider<PosProvider>(create: (_) => PosProvider()),
            ChangeNotifierProvider<SettingsProvider>(create: (_) => _FakeSettingsProv()),
            ChangeNotifierProvider<PrinterProvider>(create: (_) => _FakePrinterProv()),
            ChangeNotifierProvider<CashFlowProvider>(create: (_) => _FakeCashFlowProv()),
            ChangeNotifierProvider<PosServerProvider>.value(value: srvProv),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const MultiDeviceServerScreen(),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Deteksi IP Router'), findsOneWidget);
      expect(find.text('Deteksi IP Hotspot'), findsOneWidget);
      expect(find.textContaining('Panduan Pengaturan Hotspot'), findsOneWidget);

      // Test PromoScreen dialog opening cleanly
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
            ChangeNotifierProvider<PosProvider>(create: (_) => PosProvider()),
            ChangeNotifierProvider<SettingsProvider>(create: (_) => _FakeSettingsProv()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const PromoScreen(),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Buat Promo'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();

      // Test DailyReportScreen 6th Promo & Stok tab
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuth()),
            ChangeNotifierProvider<ProductProvider>.value(value: prodProv),
            ChangeNotifierProvider<SettingsProvider>(create: (_) => _FakeSettingsProv()),
            ChangeNotifierProvider<CashFlowProvider>(create: (_) => _FakeCashFlowProv()),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const DailyReportScreen(),
          ),
        ),
      );
      for (var i = 0; i < 15 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
      final tabFinder = find.text('Promo & Stok');
      expect(tabFinder, findsOneWidget);
      await tester.ensureVisible(tabFinder);
      await tester.pumpAndSettle();
      await tester.tap(tabFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Laporan Penggunaan Promo'), findsOneWidget);
      expect(find.textContaining('Laporan Pengeluaran Stok'), findsOneWidget);
    });
  });
}
