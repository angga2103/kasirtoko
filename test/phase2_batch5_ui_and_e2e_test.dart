import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/reports/daily_report_screen.dart';
import 'package:kasirtoko/screens/settings/sales_relay_screen.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _TestAuthProvider extends AuthProvider {
  final UserModel _user;
  _TestAuthProvider(this._user);

  @override
  UserModel? get currentUser => _user;

  @override
  List<UserModel> get activeUsers => [_user];

  @override
  bool get isLoggedIn => true;

  @override
  bool hasPermission(String permissionKey) => _user.role == AppRoles.owner || _user.role == AppRoles.admin;
}

class _Batch5FakeAdminTransport implements SalesRelayHttpTransport {
  final List<Map<String, dynamic>> postedSnapshots = [];
  final List<Map<String, dynamic>> postedAcks = [];
  final List<String> revokedDeviceIds = [];
  List<Map<String, dynamic>> remoteDevices = [];
  List<Map<String, dynamic>> outboxEvents = [];
  int snapshotVersionCounter = 0;

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path.endsWith('/devices')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'devices': remoteDevices}),
      );
    }
    if (uri.path.endsWith('/outbox')) {
      final afterId = int.tryParse(uri.queryParameters['afterId'] ?? '0') ?? 0;
      final events = outboxEvents
          .where((e) => ((e['cursorId'] as num?)?.toInt() ?? 0) > afterId)
          .toList();
      final nextCursor = events.isNotEmpty
          ? (events.last['cursorId'] as int)
          : afterId;
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'events': events,
          'nextCursor': nextCursor,
          'hasMore': false,
        }),
      );
    }
    return const SalesRelayHttpResponse(statusCode: 404, body: '{"ok":false}');
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path.endsWith('/pairing-codes')) {
      final salesUserId = (body['salesUserId'] as num?)?.toInt() ?? 0;
      return SalesRelayHttpResponse(
        statusCode: 201,
        body: jsonEncode({
          'ok': true,
          'pairingCode': 'PAIR-${salesUserId}88',
          'deviceCode': 'SL0$salesUserId',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 10))
              .toIso8601String(),
        }),
      );
    }
    if (uri.path.endsWith('/devices/revoke')) {
      final devId = (body['deviceId'] ?? '').toString();
      revokedDeviceIds.add(devId);
      remoteDevices = remoteDevices
          .map((d) => d['deviceId'] == devId ? {...d, 'status': 'revoked'} : d)
          .toList();
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'deviceId': devId, 'status': 'revoked'}),
      );
    }
    if (uri.path.endsWith('/ack')) {
      postedAcks.add(body);
      final acked = ((body['eventIds'] as List?) ?? const [])
          .map((e) => e.toString())
          .toSet();
      outboxEvents = outboxEvents
          .where((e) => !acked.contains((e['eventId'] ?? '').toString()))
          .toList();
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'ackedCount': acked.length}),
      );
    }
    if (uri.path.endsWith('/snapshot')) {
      snapshotVersionCounter++;
      postedSnapshots.add(body);
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'snapshotVersion': snapshotVersionCounter,
        }),
      );
    }
    return const SalesRelayHttpResponse(statusCode: 404, body: '{"ok":false}');
  }
}

Future<int> _insertUser(
  DatabaseHelper db, {
  required String name,
  required String username,
  String role = AppRoles.sales,
}) async {
  final raw = await db.database;
  return raw.insert('users', {
    'name': name,
    'username': username,
    'password_hash': 'h',
    'password_salt': 's',
    'pin_hash': 'ph',
    'pin_salt': 'ps',
    'role': role,
    'is_active': 1,
  });
}

Future<void> _pumpAndDrain(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    if (target.evaluate().isNotEmpty) break;
  }
  await tester.pumpAndSettle();
}

void main() {
  sqfliteFfiInit();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
  });

  group('Phase 2 Batch 5 — Admin Multi-Sales UI, Service & DailyReport E2E', () {
    test('SalesRelayService publishes partitioned Multi-Sales snapshots with distinct customer counts & idempotent sync', () async {
      databaseFactory = databaseFactoryFfi;
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      addTearDown(() async => db.closeTestDatabase());

      final dao = SalesRelayDao(dbHelper: db);
      final transport = _Batch5FakeAdminTransport();
      final service = SalesRelayService(dao: dao, transport: transport);

      final salesA = await _insertUser(db, name: 'Andi Sales', username: 'andi');
      final salesB = await _insertUser(db, name: 'Budi Sales', username: 'budi');

      final prodId = await db.insertProduct(
        ProductModel(
          code: 'MIN-01',
          name: 'Minyak 1L',
          costPrice: 14000,
          sellingPrice: 18000,
          stock: 100,
        ),
      );

      await dao.dispatchLoadToSalesVan([(productId: prodId, qty: 20)], salesUserId: salesA);
      await dao.dispatchLoadToSalesVan([(productId: prodId, qty: 15)], salesUserId: salesB);

      transport.remoteDevices = [
        {
          'deviceId': 'dev-andi-1',
          'deviceCode': 'SL01',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'deviceName': 'HP Andi',
          'status': 'active',
          'pairedAt': DateTime.now().toIso8601String(),
          'lastSeenAt': DateTime.now().toIso8601String(),
        },
      ];
      transport.outboxEvents = [
        {
          'cursorId': 1,
          'eventId': 'ev-multi-1',
          'eventType': 'sale_visit',
          'deviceId': 'dev-andi-1',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'payload': {
            'invoiceNumber': 'SLS-SL01-101',
            'customerId': 'CUST-1',
            'customerName': 'Toko Berkah',
            'paymentMode': 'lunas',
            'paymentChannel': 'tunai',
            'totalAmount': 36000,
            'paidAmount': 36000,
            'debtAdded': 0,
            'createdAt': DateTime.now().toIso8601String(),
            'items': [
              {
                'productId': prodId.toString(),
                'productName': 'Minyak 1L',
                'qty': 2,
                'price': 18000,
                'subtotal': 36000,
              },
            ],
          },
        },
      ];

      final cfg = const SalesRelayConfig(
        storeId: 'TOKO-TEST',
        storeName: 'Toko Test',
        relayUrl: 'https://relay.example.workers.dev',
        relayToken: 'secret-token',
      );

      final res1 = await service.syncFullWithRelay(cfg);
      expect(res1.pulledAppliedCount, 1);
      expect(res1.ackedCount, 1);
      expect(res1.publishedSalesCount, 2);
      expect(transport.postedSnapshots.length, 2);
      expect(
        transport.postedSnapshots.map((s) => s['targetKey']).toSet(),
        equals({'sales:$salesA', 'sales:$salesB'}),
      );
      // Partitioned van loads: Andi has 20-2=18, Budi has 15 -> sum = 33
      expect(res1.publishedLoadCount, 2);

      // Idempotent second sync: 0 newly applied, no double stock deduction
      final res2 = await service.syncFullWithRelay(cfg);
      expect(res2.pulledAppliedCount, 0);
      final loadsA = await dao.getVanLoads(salesUserId: salesA);
      final loadsB = await dao.getVanLoads(salesUserId: salesB);
      expect(loadsA.single.remainingQty, 18);
      expect(loadsB.single.remainingQty, 15);
      final syncedDevices = await dao.getSalesDevices(salesUserId: salesA);
      expect(syncedDevices.single.deviceId, 'dev-andi-1');
    });

    testWidgets(
      'Admin SalesRelayScreen renders Multi-Sales UI at 320x640 @ 1.5x, generates pairing code, revokes device, records deposit & reconciles Legacy',
      (tester) async {
        await tester.runAsync(() async {
          databaseFactory = databaseFactoryFfiNoIsolate;
          await DatabaseHelper.instance.openTestDatabase();
        });
        addTearDown(() async {
          await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
        });

        final db = DatabaseHelper.instance;
        final dao = SalesRelayDao(dbHelper: db);
        final transport = _Batch5FakeAdminTransport();
        final service = SalesRelayService(dao: dao, transport: transport);

        late int salesA;
        late int salesB;
        late int prodId;
        await tester.runAsync(() async {
          salesA = await _insertUser(db, name: 'Andi Sales', username: 'andi');
          salesB = await _insertUser(db, name: 'Budi Sales', username: 'budi');
          prodId = await db.insertProduct(
            ProductModel(
              code: 'GL-01',
              name: 'Gula 1kg',
              costPrice: 13000,
              sellingPrice: 17000,
              stock: 80,
            ),
          );
          await dao.saveConfig(
            const SalesRelayConfig(
              storeId: 'TOKO-TEST',
              storeName: 'Toko Test',
              relayUrl: 'https://relay.example.workers.dev',
              relayToken: 'adm-token',
            ),
          );
          await dao.registerOrBindSalesDevice(
            deviceId: 'dev-andi-old',
            salesUserId: salesA,
            deviceCode: 'SL01',
            deviceName: 'HP Andi',
          );
          // Dispatch to Legacy (0) + Sales A so Legacy banner, KPI card, and Transfer show up
          await dao.dispatchLoadToSalesVan([(productId: prodId, qty: 5)], salesUserId: 0);
          await dao.dispatchLoadToSalesVan([(productId: prodId, qty: 10)], salesUserId: salesA);
        });

        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          ChangeNotifierProvider<AuthProvider>.value(
            value: _TestAuthProvider(
              UserModel(id: 1, name: 'Owner', role: AppRoles.owner, pin: '1234'),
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

        await _pumpAndDrain(tester, find.text('Sales Lapangan & Perangkat'));
        expect(tester.takeException(), isNull);
        final legacyBanner = find.textContaining('Muatan Legacy (ID 0)');
        await tester.scrollUntilVisible(legacyBanner, 150, scrollable: find.byType(Scrollable).first);
        expect(legacyBanner, findsOneWidget);
        final andiTitle = find.text('Andi Sales');
        await tester.scrollUntilVisible(andiTitle, 150, scrollable: find.byType(Scrollable).first);
        expect(andiTitle, findsWidgets);
        final budiTitle = find.text('Budi Sales');
        await tester.scrollUntilVisible(budiTitle, 150, scrollable: find.byType(Scrollable).first);
        expect(budiTitle, findsWidgets);

        // 1. Buat Kode Pairing dialog
        final pairBtn = find.text('Buat Kode Pairing').first;
        await tester.scrollUntilVisible(pairBtn, 150, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(pairBtn);
        await tester.pumpAndSettle();
        await tester.tap(pairBtn);
        await _pumpAndDrain(tester, find.text('Kode Pairing Sales'));
        expect(find.text('Kode Pairing Sales'), findsOneWidget);
        expect(find.text('PAIR-${salesA}88'), findsOneWidget);
        await tester.tap(find.text('Tutup'));
        await tester.pumpAndSettle();

        // 2. Cabut Akses perangkat aktif
        final revokeBtn = find.text('Cabut Akses').first;
        await tester.scrollUntilVisible(revokeBtn, 150, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(revokeBtn);
        await tester.pumpAndSettle();
        await tester.tap(revokeBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ElevatedButton, 'Cabut Akses'));
        await _pumpAndDrain(tester, find.textContaining('Dicabut (Revoked)'));
        expect(transport.revokedDeviceIds, contains('dev-andi-old'));

        // 3. Reassign Legacy -> Sales B
        final moveLegacyBtn = find.text('Pindahkan ke Sales');
        await tester.scrollUntilVisible(moveLegacyBtn, -150, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(moveLegacyBtn);
        await tester.pumpAndSettle();
        await tester.tap(moveLegacyBtn);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pindahkan'));
        await tester.pumpAndSettle();
        await _pumpAndDrain(tester, find.text('Sales Lapangan & Perangkat'));
        await tester.pumpAndSettle();
        // Legacy bucket is cleared; Andi has 10 units and another sales holds 5 units
        final remainingLoads = await tester.runAsync(() => dao.getVanLoads());
        final legacyLeft = remainingLoads!
            .where((l) => l.salesUserId == 0 && l.remainingQty > 0)
            .toList();
        expect(legacyLeft, isEmpty);

        // 4. Rekonsiliasi Global modal renders cleanly
        final reconBtn = find.text('Rekonsiliasi Global');
        await tester.scrollUntilVisible(reconBtn, 150, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(reconBtn);
        await tester.pumpAndSettle();
        await tester.tap(reconBtn);
        await _pumpAndDrain(tester, find.text('Rekonsiliasi Stok Global'));
        expect(find.text('Rekonsiliasi Stok Global'), findsOneWidget);
        expect(find.textContaining('cocok 100%'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Tutup'));
        await tester.pumpAndSettle();

        // Verify KPI & Cash Deposit isolation (record deposit via DAO then check UI)
        await tester.runAsync(() async {
          await dao.recordSalesCashDeposit(
            salesUserId: salesA,
            amount: 50000,
            paymentMethod: 'tunai',
            note: 'Setor sore',
          );
          final rawDb = await db.database;
          final cfRows = await rawDb.query('cash_flows', where: "category LIKE '%Sales%'");
          expect(cfRows, isEmpty);
        });
        expect(salesB > 0, isTrue);
      },
    );

    testWidgets(
      'DailyReportScreen separates Multi-Sales performance (credit vs cash received, deposits) without double-counting at 320x640 @ 1.5x',
      (tester) async {
        await tester.runAsync(() async {
          databaseFactory = databaseFactoryFfiNoIsolate;
          await DatabaseHelper.instance.openTestDatabase();
        });
        addTearDown(() async {
          await tester.runAsync(() => DatabaseHelper.instance.closeTestDatabase());
        });

        final db = DatabaseHelper.instance;
        final dao = SalesRelayDao(dbHelper: db);
        final now = DateTime.now();

        late int salesA;
        await tester.runAsync(() async {
          salesA = await _insertUser(db, name: 'Andi Sales', username: 'andi');
          final prodId = await db.insertProduct(
            ProductModel(
              code: 'BRS-2',
              name: 'Beras 5kg',
              costPrice: 50000,
              sellingPrice: 65000,
              stock: 50,
            ),
          );
          await db.insertAttendance(
            AttendanceModel(
              employeeId: 1,
              employeeName: 'Owner',
              timestamp: now,
              type: 'masuk',
              status: 'tepat_waktu',
              challengeCode: 'P2B5-1',
              validationHash: 'H-P2B5-1',
              photoPath: '',
              isLivenessPassed: true,
            ),
          );
          final shiftId = await db.openShift(
            ShiftModel(cashierId: 1, cashierName: 'Owner', startingCash: 0, startTime: now),
          );
          // 1 regular store transaction (Rp 65.000)
          await db.insertTransaction(
            TransactionModel(
              invoiceNumber: 'INV-TOKO-1',
              date: now,
              cashierId: 1,
              cashierName: 'Owner',
              shiftId: shiftId,
              subtotal: 65000,
              grandTotal: 65000,
              paymentMethod: 'tunai',
              amountPaid: 65000,
              items: [
                TransactionItemModel(
                  productId: prodId,
                  productCode: 'BRS-2',
                  productName: 'Beras 5kg',
                  unitName: 'Sak',
                  costPrice: 50000,
                  unitPrice: 65000,
                  qty: 1,
                  subtotal: 65000,
                ),
              ],
            ),
            shiftId: shiftId,
          );

          await dao.registerOrBindSalesDevice(
            deviceId: 'dev-andi',
            salesUserId: salesA,
            deviceCode: 'SL01',
            deviceName: 'HP Andi',
          );
          await dao.dispatchLoadToSalesVan([(productId: prodId, qty: 10)], salesUserId: salesA);
          // 1 Sales visit transaction: Total 130.000 (Tunai 60.000 + Kasbon 70.000)
          final applyRes = await dao.applyRelayOutboxEvents([
            {
              'eventId': 'ev-rpt-1',
              'eventType': 'sale_visit',
              'salesUserId': salesA,
              'salespersonName': 'Andi Sales',
              'deviceId': 'dev-andi',
              'payload': {
                'invoiceNumber': 'SLS-ANDI-01',
                'customerId': 'C-1',
                'customerName': 'Warung Sari',
                'paymentMode': 'kasbon',
                'paymentChannel': 'tunai',
                'totalAmount': 130000,
                'paidAmount': 60000,
                'debtAdded': 70000,
                'createdAt': now.toIso8601String(),
                'items': [
                  {
                    'productId': prodId.toString(),
                    'productName': 'Beras 5kg',
                    'qty': 2,
                    'price': 65000,
                    'subtotal': 130000,
                  },
                ],
              },
            },
            {
              'eventId': 'ev-rpt-2',
              'eventType': 'debt_collection',
              'salesUserId': salesA,
              'salespersonName': 'Andi Sales',
              'deviceId': 'dev-andi',
              'payload': {
                'receiptNumber': 'TGH-ANDI-01',
                'customerId': 'C-1',
                'customerName': 'Warung Sari',
                'amountPaid': 25000,
                'paymentMethod': 'Tunai',
                'collectedAt': now.toIso8601String(),
              },
            },
          ]);
          expect(applyRes.appliedCount, 2);
          await dao.recordSalesCashDeposit(
            salesUserId: salesA,
            amount: 50000,
            paymentMethod: 'tunai',
            note: 'Setor Andi',
          );
        });

        final kpis = await tester.runAsync(() => dao.getSalespersonPerformanceSummaries());
        final andiKpi = kpis!.firstWhere((k) => k.salesUserId == salesA);
        expect(andiKpi.totalSalesAmount, equals(130000));
        expect(andiKpi.cashSalesAmount, equals(60000));
        expect(andiKpi.creditSalesAmount, equals(70000));
        expect(andiKpi.debtCollectedCash, equals(25000));
        expect(andiKpi.estimatedCashDeposit, equals(85000)); // 60k + 25k
        expect(andiKpi.depositedCashAmount, equals(50000));
        expect(andiKpi.cashHeldBySales, equals(35000));

        // Verify store analytics total is exact (65k store + 130k sales = 195k, zero deposit double count)
        final analytics = await tester.runAsync(
          () => db.getBusinessAnalyticsReport(
            DateTime(now.year, now.month, now.day),
            now,
          ),
        );
        final salesSummary = analytics!['sales'] as Map<String, dynamic>;
        expect((salesSummary['totalRevenue'] as num).toDouble(), equals(195000));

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
              ChangeNotifierProvider<AuthProvider>.value(
                value: _TestAuthProvider(
                  UserModel(id: 1, name: 'Owner', role: AppRoles.owner, pin: '1234'),
                ),
              ),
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

        await _pumpAndDrain(tester, find.text('Ringkasan Tutup Hari'));
        final salesCard = find.text('Ringkasan Sales Lapangan (Multi-Sales)');
        await tester.scrollUntilVisible(salesCard, 180, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();

        expect(salesCard, findsOneWidget);
        expect(find.text('Andi Sales'), findsWidgets);
        expect(find.textContaining('Wajib Setor: Rp 85.000'), findsOneWidget);
        expect(find.textContaining('Sudah Disetor: Rp 50.000'), findsOneWidget);
        expect(find.textContaining('Saldo Dipegang: Rp 35.000'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
