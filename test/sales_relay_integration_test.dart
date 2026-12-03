import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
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

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({'ok': true, 'events': pendingOutboxEvents}),
    );
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path.endsWith('/ack')) {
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

      // Verifikasi cash flows (50k tunai + 40k transfer)
      final cashFlows = await db.getRecentCashFlows();
      expect(
        cashFlows.any((cf) => cf.amount == 50000 && cf.paymentMethod == 'tunai'),
        isTrue,
      );
      expect(
        cashFlows.any((cf) => cf.amount == 40000 && cf.paymentMethod == 'transfer'),
        isTrue,
      );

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
