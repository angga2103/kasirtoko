import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/purchase.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/screens/settings/sales_relay_screen.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _FakeAdminRelayTransport implements SalesRelayHttpTransport {
  List<Map<String, dynamic>> pendingOutboxEvents = [];
  final List<Map<String, dynamic>> postedAcks = [];
  final List<Map<String, dynamic>> postedSnapshots = [];
  int snapshotCounter = 0;
  int outboxPageSize = 200;
  bool failNextAck = false;
  int _nextAutoId = 1;

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final afterId = int.tryParse(uri.queryParameters['afterId'] ?? '0') ?? 0;
    final indexed = <Map<String, dynamic>>[];
    for (final ev in pendingOutboxEvents) {
      ev.putIfAbsent('_stableId', () => _nextAutoId++);
      final cursorId = ev['_stableId'] as int;
      if (cursorId > afterId) {
        indexed.add({
          ...ev,
          'cursorId': cursorId,
        });
      }
    }
    final hasMore = indexed.length > outboxPageSize;
    final page = hasMore ? indexed.sublist(0, outboxPageSize) : indexed;
    final nextCursor = page.isNotEmpty
        ? (page.last['cursorId'] as int)
        : afterId;
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'ok': true,
        'events': page,
        'nextCursor': nextCursor,
        'hasMore': hasMore,
      }),
    );
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path.endsWith('/ack')) {
      if (failNextAck) {
        failNextAck = false;
        return const SalesRelayHttpResponse(
          statusCode: 500,
          body: '{"ok":false,"error":"ACK gagal sementara"}',
        );
      }
      postedAcks.add(body);
      final acked = (body['eventIds'] as List).map((e) => e.toString()).toSet();
      pendingOutboxEvents = pendingOutboxEvents
          .where((e) => !acked.contains(e['eventId'].toString()))
          .toList();
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'ackedCount': acked.length}),
      );
    }

    if (uri.path.endsWith('/snapshot')) {
      snapshotCounter += 1;
      postedSnapshots.add(body);
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'snapshotVersion': snapshotCounter,
        }),
      );
    }

    return const SalesRelayHttpResponse(statusCode: 404, body: '{}');
  }
}

class _TestAuthProvider extends AuthProvider {
  final UserModel _user;

  _TestAuthProvider(this._user);

  @override
  UserModel? get currentUser => _user;

  @override
  bool get isLoggedIn => true;
}

void main() {
  sqfliteFfiInit();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    databaseFactory = databaseFactoryFfi;
  });

  group('Admin Sales Relay Integration (Stock, Debt, Cash & Idempotency)', () {
    setUp(() async {
      await DatabaseHelper.instance.openTestDatabase();
    });

    tearDown(() async {
      await DatabaseHelper.instance.closeTestDatabase();
    });

    test('Full van dispatch -> sales sync (sale, debt, return) -> idempotency replay -> settle remainder', () async {
      final db = DatabaseHelper.instance;
      final dao = SalesRelayDao(dbHelper: db);
      final transport = _FakeAdminRelayTransport();
      final service = SalesRelayService(dao: dao, transport: transport);

      final berasId = await db.insertProduct(
        ProductModel(
          code: 'BRS-5',
          name: 'Beras Pandan 5kg',
          sellingPrice: 72000,
          stock: 50,
          baseUnit: 'Sak',
        ),
      );
      final minyakId = await db.insertProduct(
        ProductModel(
          code: 'MYK-2',
          name: 'Minyak Goreng 2L',
          sellingPrice: 36000,
          stock: 40,
          baseUnit: 'Pouch',
        ),
      );

      // 1. Admin muat 20 Beras & 10 Minyak ke kendaraan Sales
      await dao.dispatchLoadToSalesVan([
        (productId: berasId, qty: 20),
        (productId: minyakId, qty: 10),
      ]);

      var beras = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      var minyak = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(beras.stock, equals(30));
      expect(minyak.stock, equals(30));

      // 2. Simulasi outbox lapangan masuk ke Relay saat HP Admin sempat mati
      transport.pendingOutboxEvents = [
        {
          'eventId': 'ev-cust-1',
          'eventType': 'customer_upsert',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'id': 'CUST-UUID-BAROKAH',
            'name': 'Warung Barokah',
            'phone': '081234560001',
            'address': 'Jl. Pasar No. 8',
            'latitude': -6.9123,
            'longitude': 107.6123,
            'locationNotes': 'Samping pos ronda',
          },
        },
        {
          'eventId': 'ev-sale-1',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'invoiceNumber': 'SLS-261203-1001',
            'customerId': 'CUST-UUID-BAROKAH',
            'customerName': 'Warung Barokah',
            'paymentMode': 'partial',
            'paymentChannel': 'Tunai',
            'totalAmount': 144000,
            'paidAmount': 50000,
            'debtAdded': 94000,
            'items': [
              {
                'productId': berasId.toString(),
                'productName': 'Beras Pandan 5kg',
                'unit': 'Sak',
                'qty': 2,
                'unitPrice': 72000,
                'subtotal': 144000,
              },
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'eventId': 'ev-debt-1',
          'eventType': 'debt_collection',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'receiptNumber': 'TGH-261203-2001',
            'customerId': 'CUST-UUID-BAROKAH',
            'customerName': 'Warung Barokah',
            'amountPaid': 40000,
            'paymentMethod': 'Transfer',
            'collectedAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'eventId': 'ev-ret-1',
          'eventType': 'field_return',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'returnNumber': 'RTR-261203-3001',
            'customerId': 'CUST-UUID-BAROKAH',
            'customerName': 'Warung Barokah',
            'productId': minyakId.toString(),
            'productName': 'Minyak Goreng 2L',
            'qty': 1,
            'unitPrice': 36000,
            'creditAmount': 36000,
            'cashRefundAmount': 0,
            'condition': 'rusak',
            'returnedAt': DateTime.now().toIso8601String(),
          },
        },
      ];

      final cfg = const SalesRelayConfig(
        storeId: 'TOKO-UTAMA',
        storeName: 'Toko Berkah',
        relayUrl: 'https://relay.example.workers.dev',
        relayToken: 'tok-secret-1',
      );
      await dao.saveConfig(cfg);

      final result = await service.syncFullWithRelay(cfg);
      expect(result.pulledAppliedCount, equals(4));
      expect(result.skippedDuplicateCount, equals(0));
      expect(result.ackedCount, equals(4));
      expect(result.snapshotVersion, equals(1));
      expect(transport.postedAcks.length, equals(1));
      expect(transport.pendingOutboxEvents, isEmpty);

      // Verifikasi stok toko TIDAK terpotong dua kali & muatan sales berkurang jadi 18
      beras = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      minyak = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(beras.stock, equals(30));
      expect(minyak.stock, equals(30));
      expect(minyak.damagedStock, equals(1));

      final vanLoads = await dao.getVanLoads();
      final vanBeras = vanLoads.firstWhere((l) => l.productId == berasId);
      expect(vanBeras.remainingQty, equals(18));

      // Verifikasi sisa piutang Warung Barokah: 94.000 - 40.000 - 36.000 = 18.000
      final debts = await db.getCustomerDebts();
      expect(debts.length, equals(1));
      expect(debts.first.remainingDebt, equals(18000));

      // Verifikasi arus kas TIDAK double-counting:
      // 50k dari sale_visit masuk via transactions (totalSalesCash), 40k tagihan masuk totalDebtPayments, totalOtherIn = 0!
      final now = DateTime.now();
      final cfReport = await db.getCashFlowReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      expect(cfReport['totalSalesCash'], equals(50000));
      expect(cfReport['totalDebtPayments'], equals(40000));
      expect(cfReport['totalOtherIn'], equals(0));
      expect(cfReport['totalOperationalIn'], equals(90000));

      // Verifikasi retur tercatat formal di return_orders (untuk ReturnScreen & analitik)
      final returnOrders = await db.getReturnOrders();
      expect(returnOrders.length, equals(1));
      expect(returnOrders.first.sourceChannel, equals('sales_field'));
      expect(returnOrders.first.totalRefund, equals(36000));

      // 3. Replay paksa event yg sama persis ke applyRelayOutboxEvents -> 0 duplikasi!
      final replayEvents = [
        {
          'eventId': 'ev-sale-1',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'invoiceNumber': 'SLS-261203-1001',
            'customerId': 'CUST-UUID-BAROKAH',
            'totalAmount': 144000,
            'paidAmount': 50000,
            'debtAdded': 94000,
          },
        },
        {
          'eventId': 'ev-ret-1',
          'eventType': 'field_return',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'returnNumber': 'RTR-261203-3001',
            'customerId': 'CUST-UUID-BAROKAH',
            'productId': minyakId.toString(),
            'qty': 1,
            'creditAmount': 36000,
          },
        },
      ];
      final replayResult = await dao.applyRelayOutboxEvents(replayEvents);
      expect(replayResult.appliedCount, equals(0));
      expect(replayResult.skippedDuplicateCount, equals(2));

      // Saldo stok rusak & sisa hutang tidak boleh berubah setelah replay
      minyak = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(minyak.damagedStock, equals(1));
      expect((await db.getCustomerDebts()).first.remainingDebt, equals(18000));

      // 4. Kembalikan sisa muatan van ke rak toko: 30 + 18 = 48 (50 awal - 2 terjual)
      final restored = await dao.settleUnsoldVanLoadToShelf();
      expect(restored, equals(28));
      beras = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      minyak = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(beras.stock, equals(48));
      expect(minyak.stock, equals(40));

      final movs = await db.getInventoryMovements(productId: berasId);
      expect(movs.any((m) => m.movementType == MovementTypes.transferOut && m.qtyDelta == -20), isTrue);
      expect(movs.any((m) => m.movementType == MovementTypes.transferIn && m.qtyDelta == 18), isTrue);
    });

    test('Historical HPP isolation (60k load -> 65k purchase -> 60k sale HPP -> 62k weighted top-up) & cost_price secrecy', () async {
      final db = DatabaseHelper.instance;
      final dao = SalesRelayDao(dbHelper: db);
      final berasId = await db.insertProduct(
        ProductModel(
          code: 'BRS-HPP',
          name: 'Beras HPP 5kg',
          costPrice: 60000,
          sellingPrice: 72000,
          stock: 50,
          baseUnit: 'Sak',
        ),
      );

      // 1. Muat 20 sak ke van pada HPP Rp60.000
      await dao.dispatchLoadToSalesVan([(productId: berasId, qty: 20)]);

      // Pastikan snapshot untuk Sales TIDAK membocorkan cost_price
      final snap = await dao.buildSnapshotPayload();
      final snapItems = snap['loadItems'] as List;
      expect(snapItems.length, equals(1));
      final snapMap = snapItems.first as Map<String, dynamic>;
      expect(snapMap.containsKey('costPrice'), isFalse);
      expect(snapMap.containsKey('cost_price'), isFalse);

      // 2. Admin melakukan pembelian restock baru dengan HPP Rp65.000 (mengubah products.cost_price ke 65.000)
      await db.insertPurchase(
        PurchaseModel(
          purchaseNumber: 'PUR-HPP-1',
          supplierName: 'Pabrik Padi',
          totalAmount: 650000,
          paymentMethod: 'transfer',
          transferAccount: 'Rekening BCA',
          items: [
            PurchaseItemModel(
              productId: berasId,
              productName: 'Beras HPP 5kg',
              qty: 10,
              unitName: 'Sak',
              costPrice: 65000,
              subtotal: 650000,
            ),
          ],
        ),
      );
      final prodAfterPurchase = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      expect(prodAfterPurchase.costPrice, equals(65000));

      // 3. Sales menjual 2 sak dari muatan lama -> HPP HARUS tetap 60.000 (total 120.000), BUKAN 65.000!
      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-hpp-sale-1',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'invoiceNumber': 'SLS-HPP-001',
            'customerId': 'CUST-HPP-1',
            'customerName': 'Toko HPP',
            'paymentMode': 'cash',
            'paymentChannel': 'Tunai',
            'totalAmount': 144000,
            'paidAmount': 144000,
            'debtAdded': 0,
            'items': [
              {
                'productId': berasId.toString(),
                'productName': 'Beras HPP 5kg',
                'unit': 'Sak',
                'qty': 2,
                'unitPrice': 72000,
                'subtotal': 144000,
              },
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ]);

      final now = DateTime.now();
      var analytics = await db.getBusinessAnalyticsReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      var profitMap = analytics['profit'] as Map<String, dynamic>;
      expect(profitMap['totalHpp'], equals(120000));
      expect(profitMap['grossProfit'], equals(24000));

      // 4. Top-up muatan 12 sak lagi @65.000 saat sisa 18 @60.000 -> weighted avg = (18*60k + 12*65k)/30 = 62.000
      await dao.dispatchLoadToSalesVan([(productId: berasId, qty: 12)]);
      final loads = await dao.getVanLoads();
      expect(loads.first.remainingQty, equals(30));
      expect(loads.first.costPrice, closeTo(62000, 0.01));

      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-hpp-sale-2',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi Sales',
          'payload': {
            'invoiceNumber': 'SLS-HPP-002',
            'customerId': 'CUST-HPP-1',
            'customerName': 'Toko HPP',
            'paymentMode': 'cash',
            'paymentChannel': 'Tunai',
            'totalAmount': 72000,
            'paidAmount': 72000,
            'debtAdded': 0,
            'items': [
              {
                'productId': berasId.toString(),
                'productName': 'Beras HPP 5kg',
                'unit': 'Sak',
                'qty': 1,
                'unitPrice': 72000,
                'subtotal': 72000,
              },
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ]);

      analytics = await db.getBusinessAnalyticsReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      profitMap = analytics['profit'] as Map<String, dynamic>;
      expect(profitMap['totalHpp'], closeTo(182000, 0.01)); // 120k + 62k
      expect(profitMap['grossProfit'], closeTo(34000, 0.01)); // (144k+72k) - 182k
    });

    test('All 6 mandatory return scenarios: cash refund, multi-invoice FIFO debt offset, damaged, exchange with item, nota retur without exchange, and voidReturnOrder', () async {
      final db = DatabaseHelper.instance;
      final dao = SalesRelayDao(dbHelper: db);

      final berasId = await db.insertProduct(
        ProductModel(
          code: 'BRS-RET',
          name: 'Beras Retur 5kg',
          costPrice: 60000,
          sellingPrice: 72000,
          stock: 50,
          baseUnit: 'Sak',
        ),
      );
      final minyakId = await db.insertProduct(
        ProductModel(
          code: 'MYK-RET',
          name: 'Minyak Retur 2L',
          costPrice: 30000,
          sellingPrice: 36000,
          stock: 50,
          baseUnit: 'Pouch',
        ),
      );
      await dao.dispatchLoadToSalesVan([
        (productId: berasId, qty: 20),
        (productId: minyakId, qty: 20),
      ]);

      final nowIso = DateTime.now().toIso8601String();
      // Pelanggan punya 2 nota kasbon terpisah: INV-D1 (50k) & INV-D2 (50k) + 1 penjualan tunai
      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-ret-sale-1',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi',
          'payload': {
            'invoiceNumber': 'INV-D1',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'paymentMode': 'kasbon',
            'totalAmount': 72000,
            'paidAmount': 22000,
            'debtAdded': 50000,
            'items': [
              {'productId': '$berasId', 'productName': 'Beras Retur 5kg', 'qty': 1, 'unitPrice': 72000, 'subtotal': 72000},
            ],
            'createdAt': DateTime.now().subtract(const Duration(hours: 2)).toIso8601String(),
          },
        },
        {
          'eventId': 'ev-ret-sale-2',
          'eventType': 'sale_visit',
          'salespersonName': 'Rudi',
          'payload': {
            'invoiceNumber': 'INV-D2',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'paymentMode': 'kasbon',
            'totalAmount': 72000,
            'paidAmount': 22000,
            'debtAdded': 50000,
            'items': [
              {'productId': '$berasId', 'productName': 'Beras Retur 5kg', 'qty': 1, 'unitPrice': 72000, 'subtotal': 72000},
            ],
            'createdAt': DateTime.now().subtract(const Duration(hours: 1)).toIso8601String(),
          },
        },
      ]);

      // 1. Retur potong piutang (Rp72.000) lintas 2 nota kasbon (INV-D1 habis 50k, INV-D2 terpotong 22k -> sisa 28k)
      // 2. Retur barang rusak dengan uang tunai (Rp36.000)
      // 3. Retur tukar barang DENGAN produk pengganti (1 Minyak rusak ditukar 1 Minyak baik dari van)
      // 4. Nota retur tukar_barang TANPA produk pengganti (tidak boleh kurangi netSales atau keluar kas)
      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-ret-fifo',
          'eventType': 'field_return',
          'salespersonName': 'Rudi',
          'payload': {
            'returnNumber': 'RTR-FIFO-1',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'productId': '$berasId',
            'productName': 'Beras Retur 5kg',
            'qty': 1,
            'unitPrice': 72000,
            'creditAmount': 72000,
            'cashRefundAmount': 0,
            'settlementMode': 'potong_kasbon',
            'condition': 'layak_jual',
            'returnedAt': nowIso,
          },
        },
        {
          'eventId': 'ev-ret-cash-dmg',
          'eventType': 'field_return',
          'salespersonName': 'Rudi',
          'payload': {
            'returnNumber': 'RTR-CASH-DMG',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'productId': '$minyakId',
            'productName': 'Minyak Retur 2L',
            'qty': 1,
            'unitPrice': 36000,
            'creditAmount': 0,
            'cashRefundAmount': 36000,
            'settlementMode': 'refund_tunai',
            'condition': 'rusak',
            'returnedAt': nowIso,
          },
        },
        {
          'eventId': 'ev-ret-exch',
          'eventType': 'field_return',
          'salespersonName': 'Rudi',
          'payload': {
            'returnNumber': 'RTR-EXCH-1',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'productId': '$minyakId',
            'productName': 'Minyak Retur 2L',
            'qty': 1,
            'unitPrice': 36000,
            'totalReturnValue': 36000,
            'creditAmount': 0,
            'cashRefundAmount': 0,
            'settlementMode': 'tukar_barang',
            'condition': 'rusak',
            'exchangeItems': [
              {
                'productId': '$minyakId',
                'productName': 'Minyak Retur 2L',
                'unit': 'Pouch',
                'qty': 1,
                'unitPrice': 36000,
                'subtotal': 36000,
              },
            ],
            'returnedAt': nowIso,
          },
        },
        {
          'eventId': 'ev-ret-nota',
          'eventType': 'field_return',
          'salespersonName': 'Rudi',
          'payload': {
            'returnNumber': 'RTR-NOTA-ONLY',
            'customerId': 'CUST-MULTI-DEBT',
            'customerName': 'Toko Multi Nota',
            'productId': '$minyakId',
            'productName': 'Minyak Retur 2L',
            'qty': 1,
            'unitPrice': 36000,
            'totalReturnValue': 36000,
            'creditAmount': 0,
            'cashRefundAmount': 0,
            'settlementMode': 'tukar_barang',
            'condition': 'layak_jual',
            'returnedAt': nowIso,
          },
        },
      ]);

      // Cek FIFO piutang: INV-D1 = 0, INV-D2 = 28.000
      final debts = await db.getCustomerDebts();
      final d1 = debts.firstWhere((d) => d.invoiceNumber == 'INV-D1');
      final d2 = debts.firstWhere((d) => d.invoiceNumber == 'INV-D2');
      expect(d1.remainingDebt, equals(0));
      expect(d2.remainingDebt, equals(28000));

      // Cek stok:
      // Beras: 30 gudang + 1 layak_jual retur = 31; van remaining = 18
      // Minyak: 30 gudang + 1 layak_jual (RTR-NOTA-ONLY) = 31; damaged = 2 (RTR-CASH-DMG + RTR-EXCH-1); van remaining = 19 (20 - 1 exchange)
      final berasAfterRet = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      final minyakAfterRet = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(berasAfterRet.stock, equals(31));
      expect(minyakAfterRet.stock, equals(31));
      expect(minyakAfterRet.damagedStock, equals(2));
      final vanMinyak = (await dao.getVanLoads()).firstWhere((v) => v.productId == minyakId);
      expect(vanMinyak.remainingQty, equals(19));

      // Cek ReturnScreen list (`getReturnOrders`) & tidak ada false warning
      final returns = await db.getReturnOrders();
      expect(returns.length, equals(4));
      final legacyFindings = await db.getLegacyReturnReconciliationReport();
      expect(legacyFindings, isEmpty);

      // Cek Analitik:
      // grossSales = 144.000
      // grossReturnValue = 72.000 (FIFO) + 36.000 (cash) + 36.000 (exch) + 0 (nota_only) = 144.000
      // exchangeOutValue = 36.000 -> netReturnAdjustment = 108.000 -> netSales = 36.000
      // HPP awal = 120.000; HPP recovered = 60.000 (Beras) + 30.000 (Minyak layak) = 90.000; exchangeHpp = 30.000 -> adjustedHpp = 60.000
      final now = DateTime.now();
      final reportStart = now.subtract(const Duration(hours: 3));
      final analytics = await db.getBusinessAnalyticsReport(
        DateTime(reportStart.year, reportStart.month, reportStart.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      final profitMap = analytics['profit'] as Map<String, dynamic>;
      final returnsMap = analytics['returns'] as Map<String, dynamic>;
      expect(returnsMap['grossReturnValue'], equals(144000));
      expect(returnsMap['exchangeOutValue'], equals(36000));
      expect(profitMap['netSales'], equals(36000));
      expect(profitMap['totalHpp'], equals(60000));
      expect(profitMap['damagedLoss'], equals(60000));

      // Cek CashFlow: hanya 36.000 keluar untuk RTR-CASH-DMG (bukan tukar_barang / potong_kasbon)
      final cfReport = await db.getCashFlowReport(
        DateTime(reportStart.year, reportStart.month, reportStart.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      expect(cfReport['totalRefundOut'], equals(36000));

      // 5. Pembatalan retur (voidReturnOrder) untuk RTR-FIFO-1 (membalik stok Beras 31->30 & pulihkan piutang INV-D1=50k, INV-D2=50k)
      final fifoRo = returns.firstWhere((r) => r.returnNumber == 'RTR-FIFO-1');
      await db.voidReturnOrder(
        returnOrderId: fifoRo.id!,
        userId: 1,
        userName: 'Admin',
        reason: 'Salah input barang retur',
      );
      final berasAfterVoid = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      expect(berasAfterVoid.stock, equals(30));
      final debtsAfterVoid = await db.getCustomerDebts();
      expect(debtsAfterVoid.firstWhere((d) => d.invoiceNumber == 'INV-D1').remainingDebt, equals(50000));
      expect(debtsAfterVoid.firstWhere((d) => d.invoiceNumber == 'INV-D2').remainingDebt, equals(50000));

      // 6. Pembatalan retur tunai (RTR-CASH-DMG) dengan shift terbuka membalik kas & stok rusak
      await db.insertAttendance(
        AttendanceModel(
          employeeId: 1,
          employeeName: 'Admin',
          timestamp: DateTime.now(),
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'SRL-1',
          validationHash: 'H-SRL-1',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );
      final shiftId = await db.openShift(
        ShiftModel(
          cashierId: 1,
          cashierName: 'Admin',
          startingCash: 100000,
          startTime: DateTime.now(),
        ),
      );
      final cashDmgRo = returns.firstWhere((r) => r.returnNumber == 'RTR-CASH-DMG');
      await db.voidReturnOrder(
        returnOrderId: cashDmgRo.id!,
        userId: 1,
        userName: 'Admin',
        reason: 'Batal refund tunai',
        shiftId: shiftId,
      );
      final minyakAfterVoid = (await db.getProducts()).firstWhere((p) => p.id == minyakId);
      expect(minyakAfterVoid.damagedStock, equals(1));
    });

    test('Full business cycle financial reconciliation + normal Admin POS transactions remain unaffected', () async {
      final db = DatabaseHelper.instance;
      final dao = SalesRelayDao(dbHelper: db);
      final transport = _FakeAdminRelayTransport();
      final service = SalesRelayService(dao: dao, transport: transport);

      final berasId = await db.insertProduct(
        ProductModel(
          code: 'BRS-FULL',
          name: 'Beras Full 5kg',
          costPrice: 60000,
          sellingPrice: 72000,
          stock: 50,
          baseUnit: 'Sak',
        ),
      );
      final minyakId = await db.insertProduct(
        ProductModel(
          code: 'MYK-FULL',
          name: 'Minyak Full 2L',
          costPrice: 30000,
          sellingPrice: 36000,
          stock: 40,
          baseUnit: 'Pouch',
        ),
      );

      // 1. Admin muat 20 Beras (@60rb) & 10 Minyak (@30rb)
      await dao.dispatchLoadToSalesVan([
        (productId: berasId, qty: 20),
        (productId: minyakId, qty: 10),
      ]);

      // Admin juga melakukan 1 transaksi POS normal di toko (1 Beras tunai Rp72.000, HPP Rp60.000)
      await db.insertAttendance(
        AttendanceModel(
          employeeId: 1,
          employeeName: 'Kasir Toko',
          timestamp: DateTime.now(),
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'SRL-2',
          validationHash: 'H-SRL-2',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );
      final shiftId = await db.openShift(
        ShiftModel(
          cashierId: 1,
          cashierName: 'Kasir Toko',
          startingCash: 100000,
          startTime: DateTime.now(),
        ),
      );
      await db.insertTransaction(
        TransactionModel(
          invoiceNumber: 'POS-NORMAL-001',
          date: DateTime.now(),
          cashierId: 1,
          cashierName: 'Kasir Toko',
          shiftId: shiftId,
          subtotal: 72000,
          grandTotal: 72000,
          paymentMethod: 'tunai',
          amountPaid: 72000,
          items: [
            TransactionItemModel(
              productId: berasId,
              productCode: 'BRS-FULL',
              productName: 'Beras Full 5kg',
              unitName: 'Sak',
              qty: 1,
              unitPrice: 72000,
              subtotal: 72000,
              costPrice: 60000,
            ),
          ],
        ),
      );

      // 2-6. Transaksi Sales:
      // - Jual tunai 2 Beras = 144.000
      // - Jual DP 3 Minyak = 108.000 (DP 40.000 tunai, kasbon 68.000)
      // - Tagih piutang = 25.000 transfer
      // - Retur rusak 1 Minyak potong kasbon = 36.000
      final nowIso = DateTime.now().toIso8601String();
      transport.pendingOutboxEvents = [
        {
          'eventId': 'full-cust-1',
          'eventType': 'customer_upsert',
          'salespersonName': 'Budi Sales',
          'payload': {'id': 'UUID-FULL-1', 'name': 'Warung Full', 'phone': '081111222333'},
        },
        {
          'eventId': 'full-sale-1',
          'eventType': 'sale_visit',
          'salespersonName': 'Budi Sales',
          'payload': {
            'invoiceNumber': 'SLS-FULL-1',
            'customerId': 'UUID-FULL-1',
            'paymentMode': 'cash',
            'paymentChannel': 'Tunai',
            'totalAmount': 144000,
            'paidAmount': 144000,
            'debtAdded': 0,
            'items': [
              {'productId': '$berasId', 'productName': 'Beras Full 5kg', 'qty': 2, 'unitPrice': 72000, 'subtotal': 144000},
            ],
            'createdAt': nowIso,
          },
        },
        {
          'eventId': 'full-sale-2',
          'eventType': 'sale_visit',
          'salespersonName': 'Budi Sales',
          'payload': {
            'invoiceNumber': 'SLS-FULL-2',
            'customerId': 'UUID-FULL-1',
            'paymentMode': 'partial',
            'paymentChannel': 'Tunai',
            'totalAmount': 108000,
            'paidAmount': 40000,
            'debtAdded': 68000,
            'items': [
              {'productId': '$minyakId', 'productName': 'Minyak Full 2L', 'qty': 3, 'unitPrice': 36000, 'subtotal': 108000},
            ],
            'createdAt': nowIso,
          },
        },
        {
          'eventId': 'full-debt-1',
          'eventType': 'debt_collection',
          'salespersonName': 'Budi Sales',
          'payload': {
            'receiptNumber': 'TGH-FULL-1',
            'customerId': 'UUID-FULL-1',
            'amountPaid': 25000,
            'paymentMethod': 'Transfer',
            'collectedAt': nowIso,
          },
        },
        {
          'eventId': 'full-ret-1',
          'eventType': 'field_return',
          'salespersonName': 'Budi Sales',
          'payload': {
            'returnNumber': 'RTR-FULL-1',
            'customerId': 'UUID-FULL-1',
            'productId': '$minyakId',
            'productName': 'Minyak Full 2L',
            'qty': 1,
            'unitPrice': 36000,
            'creditAmount': 36000,
            'cashRefundAmount': 0,
            'settlementMode': 'potong_kasbon',
            'condition': 'rusak',
            'returnedAt': nowIso,
          },
        },
      ];

      const cfg = SalesRelayConfig(
        storeId: 'TOKO-FULL',
        relayUrl: 'https://relay.example.workers.dev',
        relayToken: 'tok-full',
      );
      await dao.saveConfig(cfg);
      await service.syncFullWithRelay(cfg);
      await dao.settleUnsoldVanLoadToShelf();

      // 8. Verifikasi seluruh laporan:
      // Stok: Beras = 50 - 1 (POS) - 2 (Sales) = 47; Minyak = 40 - 3 (Sales) = 37 sellable, 1 damaged
      final prods = await db.getProducts();
      expect(prods.firstWhere((p) => p.id == berasId).stock, equals(47));
      expect(prods.firstWhere((p) => p.id == minyakId).stock, equals(37));
      expect(prods.firstWhere((p) => p.id == minyakId).damagedStock, equals(1));

      // Piutang: 68.000 - 25.000 - 36.000 = 7.000
      final debts = await db.getCustomerDebts();
      expect(debts.single.remainingDebt, equals(7000));

      // Arus Kas: Modal Shift 100k + POS 72k + Sales Cash (144k + 40k = 184k) + Tagihan Transfer 25k = 381k operational in, otherIn = 0!
      final now = DateTime.now();
      final cf = await db.getCashFlowReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      expect(cf['totalShiftModal'], equals(100000));
      expect(cf['totalSalesCash'], equals(256000)); // 72k + 144k + 40k
      expect(cf['totalDebtPayments'], equals(25000));
      expect(cf['totalOtherIn'], equals(0));
      expect(cf['totalOperationalIn'], equals(281000)); // 256k + 25k
      expect(cf['endingCashBalance'], equals(356000)); // 100k + 256k

      // Analitik Laba/HPP/Retur:
      // grossSales = 72k + 144k + 108k = 324k
      // grossReturnValue = 36k -> netSales = 288k
      // totalHpp = 60k (POS) + 120k (Sales Beras) + 90k (Sales Minyak) = 270k; adjustedHpp = 270k
      // grossProfit = 288k - 270k = 18k; totalDamagedLoss = 30k
      final an = await db.getBusinessAnalyticsReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      final anProfit = an['profit'] as Map<String, dynamic>;
      expect(anProfit['grossSales'], equals(324000));
      expect(anProfit['netSales'], equals(288000));
      expect(anProfit['totalHpp'], equals(270000));
      expect(anProfit['grossProfit'], equals(18000));
      expect(anProfit['damagedLoss'], equals(30000));

      // Shift Admin tetap akurat (hanya transaksi POS normal 72k)
      final openShift = await db.getCurrentOpenShift();
      expect(openShift?.totalSalesCash, equals(72000));
    });

    test('Cursor >200 outbox pagination, unknown event preservation, pre-ACK failure recovery & v10->v11 DB migration with backup', () async {
      final db = DatabaseHelper.instance;
      final dao = SalesRelayDao(dbHelper: db);
      final transport = _FakeAdminRelayTransport()..outboxPageSize = 100;
      final service = SalesRelayService(dao: dao, transport: transport);

      // 1. >200 pending outbox (230 event) + 1 unknown event
      transport.pendingOutboxEvents = [
        for (var i = 0; i < 230; i += 1)
          {
            'eventId': 'ev-page-$i',
            'eventType': 'customer_upsert',
            'salespersonName': 'Rudi',
            'payload': {
              'id': 'CUST-PAGE-$i',
              'name': 'Pelanggan $i',
              'phone': '08120000${i.toString().padLeft(4, '0')}',
            },
          },
        {
          'eventId': 'ev-unknown-1',
          'eventType': 'future_visit_checkin',
          'salespersonName': 'Rudi',
          'payload': {'note': 'check in'},
        },
      ];

      const cfg = SalesRelayConfig(
        storeId: 'TOKO-CURSOR',
        relayUrl: 'https://relay.example.workers.dev',
        relayToken: 'tok-cursor',
      );
      await dao.saveConfig(cfg);

      // Simulasi gagal ACK setelah halaman pertama diterapkan
      transport.failNextAck = true;
      await expectLater(
        () => service.pullApplyAndAckOutbox(cfg),
        throwsStateError,
      );

      // Pulihkan koneksi & tarik ulang -> event halaman 1 tidak terduplikasi, sisa ditarik tuntas, unknown event TIDAK di-ACK!
      final pullRes = await service.pullApplyAndAckOutbox(cfg);
      expect(pullRes.appliedCount, equals(130)); // 100 sudah masuk saat pre-ACK fail + 130 baru
      expect(pullRes.skippedDuplicateCount, equals(100));
      expect(pullRes.skippedUnknownCount, equals(1));
      expect(transport.pendingOutboxEvents.length, equals(1));
      expect(transport.pendingOutboxEvents.single['eventId'], equals('ev-unknown-1'));

      // 2. Uji migrasi real file DB v10 -> dbVersion non-destruktif + verifikasi backup pra-migrasi
      await db.closeTestDatabase();
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final legacyPath = '$dbDir/legacy_v10_sales_relay_upgrade.db';
      final backupPath =
          '$dbDir/legacy_v10_sales_relay_upgrade_pre_v${DatabaseHelper.dbVersion}_backup.db';
      for (final p in [legacyPath, backupPath]) {
        final f = File(p);
        if (await f.exists()) await f.delete();
      }

      final dbV10 = await openDatabase(
        legacyPath,
        version: 10,
        onCreate: (rawDb, _) async {
          await rawDb.execute('''
            CREATE TABLE return_orders (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              return_number TEXT NOT NULL UNIQUE,
              transaction_id INTEGER NOT NULL,
              invoice_number TEXT NOT NULL,
              date TEXT NOT NULL,
              cashier_id INTEGER NOT NULL,
              cashier_name TEXT NOT NULL,
              customer_id INTEGER,
              customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum',
              total_refund REAL NOT NULL,
              refund_method TEXT NOT NULL,
              reason TEXT NOT NULL DEFAULT '',
              note TEXT,
              status TEXT NOT NULL DEFAULT 'completed'
            )
          ''');
          await rawDb.insert('return_orders', {
            'return_number': 'RTR-LEGACY-V10',
            'transaction_id': 1,
            'invoice_number': 'INV-OLD-1',
            'date': '2026-11-01T10:00:00',
            'cashier_id': 1,
            'cashier_name': 'Kasir Lama',
            'total_refund': 20000,
            'refund_method': 'tunai',
          });
          await rawDb.execute('''
            CREATE TABLE sales_van_loads (
              product_id INTEGER PRIMARY KEY,
              product_code TEXT NOT NULL,
              product_name TEXT NOT NULL,
              unit TEXT NOT NULL,
              price REAL NOT NULL DEFAULT 0.0,
              loaded_qty INTEGER NOT NULL DEFAULT 0,
              remaining_qty INTEGER NOT NULL DEFAULT 0,
              updated_at TEXT NOT NULL
            )
          ''');
          await rawDb.insert('sales_van_loads', {
            'product_id': 9,
            'product_code': 'SKU-9',
            'product_name': 'Produk V10',
            'unit': 'Pcs',
            'price': 15000,
            'loaded_qty': 10,
            'remaining_qty': 8,
            'updated_at': '2026-11-01T10:00:00',
          });
        },
      );
      await dbV10.close();

      final upgraded = await db.openTestDatabase(
        path: legacyPath,
        deleteIfExists: false,
      );
      expect(await upgraded.getVersion(), equals(DatabaseHelper.dbVersion));
      expect(await File(backupPath).exists(), isTrue);

      // Verifikasi backup pra-migrasi bisa dibuka dan lolos integrity_check
      final verifyBackup = await openReadOnlyDatabase(backupPath, singleInstance: false);
      final integrity = await verifyBackup.rawQuery('PRAGMA integrity_check');
      expect(integrity.first.values.first.toString().toLowerCase(), equals('ok'));
      await verifyBackup.close();

      // Verifikasi data lama tetap utuh & kolom baru tersedia
      final retRows = await upgraded.query('return_orders');
      expect(retRows.length, equals(1));
      expect(retRows.first['return_number'], equals('RTR-LEGACY-V10'));
      expect(retRows.first['source_channel'], equals('pos'));

      final vanCols = await upgraded.rawQuery('PRAGMA table_info(sales_van_loads)');
      expect(vanCols.any((c) => c['name'] == 'cost_price'), isTrue);
    });
  });

  testWidgets(
    'SalesRelayScreen renders cleanly at 320x640 with 1.5x text scale without overflow',
    (tester) async {
      await tester.runAsync(() async {
        databaseFactory = databaseFactoryFfiNoIsolate;
        await DatabaseHelper.instance.openTestDatabase();
      });
      addTearDown(() async {
        await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
      });

      final dao = SalesRelayDao(dbHelper: DatabaseHelper.instance);
      final service = SalesRelayService(
        dao: dao,
        transport: _FakeAdminRelayTransport(),
      );

      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ChangeNotifierProvider<AuthProvider>.value(
          value: _TestAuthProvider(
            UserModel(
              id: 1,
              name: 'Admin Toko',
              role: 'admin',
              pin: '1234',
            ),
          ),
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              home: SalesRelayScreen(dao: dao, service: service),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
      await tester.pumpAndSettle();

      expect(find.text('Sinkron Sales Lapangan (Relay)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Muatan Kanvas Sales Aktif'),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Muatan Kanvas Sales Aktif'), findsOneWidget);
      expect(find.text('Muat Barang'), findsOneWidget);
    },
  );
}
