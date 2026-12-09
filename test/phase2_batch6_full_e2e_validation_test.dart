import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/purchase.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';

/// Simulasi Relay Cloudflare Worker lengkap yang mendukung:
/// pairing code 1x pakai, isolasi token & device per sales, outbox + ACK cursor,
/// revoke perangkat, dan penolakan jaringan sementara.
class _SimulatedWorkerRelay implements SalesRelayHttpTransport {
  final Map<String, Map<String, dynamic>> devices = {};
  final Map<String, Map<String, dynamic>> snapshotsByTarget = {};
  final List<Map<String, dynamic>> outboxQueue = [];
  int _snapshotCounter = 0;
  int _cursorSeq = 0;
  int _pairSeq = 0;
  bool failNextPost = false;

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path.endsWith('/devices')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'devices': devices.values.toList()}),
      );
    }
    if (uri.path.endsWith('/outbox')) {
      final afterId = int.tryParse(uri.queryParameters['afterId'] ?? '0') ?? 0;
      final list = outboxQueue
          .where((e) => ((e['cursorId'] as num?)?.toInt() ?? 0) > afterId)
          .toList();
      final nextCursor =
          list.isNotEmpty ? (list.last['cursorId'] as int) : afterId;
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'events': list,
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
    if (failNextPost && !uri.path.endsWith('/sales-registry')) {
      failNextPost = false;
      throw const SocketException('Simulasi putus jaringan saat sinkronisasi');
    }

    if (uri.path.endsWith('/pairing-codes')) {
      _pairSeq++;
      final sid = (body['salesUserId'] as num).toInt();
      return SalesRelayHttpResponse(
        statusCode: 201,
        body: jsonEncode({
          'ok': true,
          'pairingCode': 'B6-${sid}0$_pairSeq',
          'deviceCode': 'SL0$sid',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 10))
              .toIso8601String(),
        }),
      );
    }

    if (uri.path.endsWith('/devices/revoke')) {
      final devId = (body['deviceId'] ?? '').toString();
      final existing = devices[devId];
      if (existing != null) {
        devices[devId] = {
          ...existing,
          'status': 'revoked',
          'revokedAt': DateTime.now().toIso8601String(),
        };
      }
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'deviceId': devId, 'status': 'revoked'}),
      );
    }

    if (uri.path.endsWith('/outbox/ack') || uri.path.endsWith('/ack')) {
      final acked = ((body['eventIds'] as List?) ?? const [])
          .map((e) => e.toString())
          .toSet();
      outboxQueue.removeWhere((e) => acked.contains((e['eventId'] ?? '').toString()));
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'ackedCount': acked.length}),
      );
    }

    if (uri.path.endsWith('/snapshot')) {
      _snapshotCounter++;
      final targetKey = (body['targetKey'] ?? 'legacy:store').toString();
      snapshotsByTarget[targetKey] = {
        'snapshotVersion': _snapshotCounter,
        'snapshot': body['snapshot'],
      };
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'targetKey': targetKey,
          'snapshotVersion': _snapshotCounter,
        }),
      );
    }

    return const SalesRelayHttpResponse(statusCode: 404, body: '{"ok":false}');
  }

  void bindSimulatedDevice({
    required String deviceId,
    required int salesUserId,
    required String salespersonName,
    required String deviceCode,
    required String deviceName,
  }) {
    // Cabut perangkat lama aktif milik sales yang sama (single active device rule)
    for (final entry in devices.entries.toList()) {
      if (entry.value['salesUserId'] == salesUserId &&
          entry.value['status'] == 'active') {
        devices[entry.key] = {
          ...entry.value,
          'status': 'revoked',
          'replacedByDeviceId': deviceId,
          'revokedAt': DateTime.now().toIso8601String(),
        };
      }
    }
    devices[deviceId] = {
      'deviceId': deviceId,
      'deviceCode': deviceCode,
      'salesUserId': salesUserId,
      'salespersonName': salespersonName,
      'deviceName': deviceName,
      'status': 'active',
      'pairedAt': DateTime.now().toIso8601String(),
      'lastSeenAt': DateTime.now().toIso8601String(),
    };
  }

  void pushSalesOutboxEvent(Map<String, dynamic> event) {
    _cursorSeq++;
    outboxQueue.add({...event, 'cursorId': _cursorSeq});
  }
}

Future<int> _createUser(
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

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 2 Batch 6 — Final End-to-End Multi-Sales Validation', () {
    test(
      'Sections B (1-18), C (Financial), D (Stock & HPP & Legacy) & E (Revoke/Replace/Crash Recovery) on File-Backed Admin DB',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('admin_b6_e2e_');
        final dbPath = p.join(tmpDir.path, 'admin_b6_e2e.db');
        addTearDown(() async {
          await DatabaseHelper.instance.closeTestDatabase();
          if (await tmpDir.exists()) {
            await tmpDir.delete(recursive: true);
          }
        });

        final db = DatabaseHelper.instance;
        await db.openTestDatabase(path: dbPath);
        final dao = SalesRelayDao(dbHelper: db);
        final relay = _SimulatedWorkerRelay();
        final service = SalesRelayService(dao: dao, transport: relay);
        const cfg = SalesRelayConfig(
          storeId: 'TOKO-B6',
          storeName: 'Toko Validasi Final',
          relayUrl: 'https://relay.example.workers.dev',
          relayToken: 'admin-relay-secret',
        );
        await dao.saveConfig(cfg);

        // B.1 Admin membuat akun Sales A & Sales B (+ kasir LAN terpisah)
        final salesA = await _createUser(db, name: 'Andi Sales', username: 'andi_s');
        final salesB = await _createUser(db, name: 'Budi Sales', username: 'budi_s');
        final kasir = await _createUser(
          db,
          name: 'Rina Kasir',
          username: 'rina_k',
          role: AppRoles.cashier,
        );
        expect(kasir > 0, isTrue);

        // B.2 & B.3 Admin buat pairing code & Sales A/B memasangkan perangkat
        final codeA = await service.createPairingCode(
          cfg,
          salesUserId: salesA,
          salespersonName: 'Andi Sales',
        );
        final codeB = await service.createPairingCode(
          cfg,
          salesUserId: salesB,
          salespersonName: 'Budi Sales',
        );
        expect(codeA.pairingCode, startsWith('B6-$salesA'));
        expect(codeB.pairingCode, startsWith('B6-$salesB'));

        relay.bindSimulatedDevice(
          deviceId: 'dev-A1',
          salesUserId: salesA,
          salespersonName: 'Andi Sales',
          deviceCode: 'SL0$salesA',
          deviceName: 'HP Andi 1',
        );
        relay.bindSimulatedDevice(
          deviceId: 'dev-B1',
          salesUserId: salesB,
          salespersonName: 'Budi Sales',
          deviceCode: 'SL0$salesB',
          deviceName: 'HP Budi 1',
        );
        await service.syncDevicesFromRemote(cfg);

        // Siapkan 2 produk + 1 Legacy load (D.7)
        final p1 = await db.insertProduct(
          ProductModel(
            code: 'BRS-B6',
            name: 'Beras 5kg',
            costPrice: 50000,
            sellingPrice: 65000,
            stock: 100,
          ),
        );
        final p2 = await db.insertProduct(
          ProductModel(
            code: 'MYK-B6',
            name: 'Minyak 2L',
            costPrice: 24000,
            sellingPrice: 35000,
            stock: 80,
          ),
        );
        // Legacy bucket P2=5 -> tidak boleh bocor ke Sales A/B!
        await dao.dispatchLoadToSalesVan([(productId: p2, qty: 5)], salesUserId: 0);

        // B.4 Admin kirim stok ke Sales A & B
        await dao.dispatchLoadToSalesVan(
          [(productId: p1, qty: 30), (productId: p2, qty: 20)],
          salesUserId: salesA,
        );
        await dao.dispatchLoadToSalesVan(
          [(productId: p1, qty: 25), (productId: p2, qty: 15)],
          salesUserId: salesB,
        );

        // Restock gudang P1 dengan HPP baru 55.000 -> HPP van Sales A tetap 50.000! (D.8)
        await db.insertPurchase(
          PurchaseModel(
            purchaseNumber: 'PUR-B6-1',
            supplierName: 'Distributor Padi',
            totalAmount: 550000,
            paymentMethod: 'transfer',
            transferAccount: 'BCA',
            items: [
              PurchaseItemModel(
                productId: p1,
                productName: 'Beras 5kg',
                qty: 10,
                unitName: 'Sak',
                costPrice: 55000,
                subtotal: 550000,
              ),
            ],
          ),
        );

        // B.5 Terbitkan snapshot terpartisi & verifikasi isolasi A vs B & nol costPrice
        await service.syncFullWithRelay(cfg);
        final snapA = relay.snapshotsByTarget['sales:$salesA']!['snapshot']
            as Map<String, dynamic>;
        final snapB = relay.snapshotsByTarget['sales:$salesB']!['snapshot']
            as Map<String, dynamic>;
        final snapLegacy = relay.snapshotsByTarget['legacy:store']!['snapshot']
            as Map<String, dynamic>;

        final loadAItems = (snapA['loadItems'] as List).cast<Map<String, dynamic>>();
        final loadBItems = (snapB['loadItems'] as List).cast<Map<String, dynamic>>();
        final loadLegItems = (snapLegacy['loadItems'] as List).cast<Map<String, dynamic>>();
        expect(loadAItems.firstWhere((e) => e['productId'] == '$p1')['remainingQty'], 30);
        expect(loadBItems.firstWhere((e) => e['productId'] == '$p1')['remainingQty'], 25);
        expect(loadLegItems.single['remainingQty'], 5);
        expect(loadAItems.every((e) => !e.containsKey('costPrice')), isTrue);

        final nowIso = DateTime.now().toIso8601String();
        // B.6 Sales A transaksi TUNAI offline: P1 x4 = 260.000
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-1-cash',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'payload': {
            'invoiceNumber': 'SLS-A-001',
            'customerId': 'CUST-A1',
            'customerName': 'Toko A Satu',
            'paymentMode': 'lunas',
            'paymentChannel': 'tunai',
            'totalAmount': 260000,
            'paidAmount': 260000,
            'debtAdded': 0,
            'createdAt': nowIso,
            'items': [
              {
                'productId': '$p1',
                'productName': 'Beras 5kg',
                'qty': 4,
                'price': 65000,
                'subtotal': 260000,
              },
            ],
          },
        });

        // B.7 Sales B transaksi KREDIT/DP offline: P1 x3 = 195.000 (DP Tunai 45k, Kasbon 150k)
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-2-credit',
          'eventType': 'sale_visit',
          'deviceId': 'dev-B1',
          'salesUserId': salesB,
          'salespersonName': 'Budi Sales',
          'payload': {
            'invoiceNumber': 'SLS-B-001',
            'customerId': 'CUST-B1',
            'customerName': 'Toko B Satu',
            'paymentMode': 'kasbon',
            'paymentChannel': 'tunai',
            'totalAmount': 195000,
            'paidAmount': 45000,
            'debtAdded': 150000,
            'createdAt': nowIso,
            'items': [
              {
                'productId': '$p1',
                'productName': 'Beras 5kg',
                'qty': 3,
                'price': 65000,
                'subtotal': 195000,
              },
            ],
          },
        });

        // B.8 Sales B pembayaran piutang pelanggan: Rp 100.000 Transfer
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-3-debtpay',
          'eventType': 'debt_collection',
          'deviceId': 'dev-B1',
          'salesUserId': salesB,
          'salespersonName': 'Budi Sales',
          'payload': {
            'receiptNumber': 'TGH-B-001',
            'customerId': 'CUST-B1',
            'customerName': 'Toko B Satu',
            'amountPaid': 100000,
            'paymentMethod': 'Transfer',
            'collectedAt': nowIso,
          },
        });

        // B.9 Sales A retur LAYAK JUAL P1 x1 -> refund tunai 65.000
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-4-retgood',
          'eventType': 'field_return',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'payload': {
            'returnNumber': 'RTR-A-001',
            'customerId': 'CUST-A1',
            'customerName': 'Toko A Satu',
            'originalInvoiceNumber': 'SLS-A-001',
            'productId': '$p1',
            'productName': 'Beras 5kg',
            'qty': 1,
            'unitPrice': 65000,
            'totalReturnValue': 65000,
            'creditAmount': 0,
            'cashRefundAmount': 65000,
            'settlementMode': 'refund_tunai',
            'condition': 'layak_jual',
            'returnedAt': nowIso,
          },
        });

        // B.10 Sales B retur BARANG RUSAK P1 x1 -> potong sisa kasbon 50k + refund tunai 15k
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-5-retdmg',
          'eventType': 'field_return',
          'deviceId': 'dev-B1',
          'salesUserId': salesB,
          'salespersonName': 'Budi Sales',
          'payload': {
            'returnNumber': 'RTR-B-001',
            'customerId': 'CUST-B1',
            'customerName': 'Toko B Satu',
            'originalInvoiceNumber': 'SLS-B-001',
            'productId': '$p1',
            'productName': 'Beras 5kg',
            'qty': 1,
            'unitPrice': 65000,
            'totalReturnValue': 65000,
            'creditAmount': 50000,
            'cashRefundAmount': 15000,
            'settlementMode': 'potong_dan_refund',
            'condition': 'rusak',
            'returnedAt': nowIso,
          },
        });

        // B.11 Sales A TUKAR BARANG P2 x1 rusak ditukar P2 x1 dari Van A
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-6-exch',
          'eventType': 'field_return',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'payload': {
            'returnNumber': 'RTR-A-002',
            'customerId': 'CUST-A1',
            'customerName': 'Toko A Satu',
            'originalInvoiceNumber': 'SLS-A-001',
            'productId': '$p2',
            'productName': 'Minyak 2L',
            'qty': 1,
            'unitPrice': 35000,
            'totalReturnValue': 35000,
            'creditAmount': 0,
            'cashRefundAmount': 0,
            'settlementMode': 'tukar_barang',
            'condition': 'rusak',
            'exchangeItems': [
              {
                'productId': '$p2',
                'productName': 'Minyak 2L',
                'unit': 'Pouch',
                'qty': 1,
                'unitPrice': 35000,
                'subtotal': 35000,
              },
            ],
            'returnedAt': nowIso,
          },
        });

        // B.12 Sales A transfer stok P1 x5 ke Sales B -> stok gudang TIDAK berubah (D.3)
        final whP1BeforeTransfer =
            (await db.getProducts()).firstWhere((p) => p.id == p1).stock;
        await dao.transferVanStockBetweenSales(
          fromSalesUserId: salesA,
          toSalesUserId: salesB,
          items: [(productId: p1, qty: 5)],
          note: 'Oper muatan antar sales',
        );
        final whP1AfterTransfer =
            (await db.getProducts()).firstWhere((p) => p.id == p1).stock;
        expect(whP1AfterTransfer, equals(whP1BeforeTransfer));

        // B.18 Putus jaringan saat sinkronisasi -> pulih + force-close DB Admin -> idempoten!
        relay.failNextPost = true; // Gagal saat ACK/sync pertama
        await expectLater(
          service.syncFullWithRelay(cfg),
          throwsA(isA<SocketException>()),
        );
        // Tutup & buka kembali file DB Admin (force-close simulation)
        await db.closeTestDatabase();
        await db.openTestDatabase(path: dbPath, deleteIfExists: false);

        // B.13 Sync pulih penuh setelah force-close (tidak menggandakan stok, hutang, atau kas)
        final recoverSync = await service.syncFullWithRelay(cfg);
        // Karena b6-ev-1..6 sudah masuk saat tarikan sebelumnya (sebelum ACK putus),
        // retry harus skip duplicate tanpa mendobelkan transaksi & langsung ACK!
        expect(recoverSync.ackedCount, 6);
        expect(relay.outboxQueue, isEmpty);

        // Verifikasi HPP historis Sales A & Sales B masih 50.000 pada transaksi van (D.8)
        final rawDb = await db.database;
        final txItems = await rawDb.query('transaction_items', where: 'product_id = ?', whereArgs: [p1]);
        for (final ti in txItems) {
          expect((ti['cost_price'] as num).toDouble(), equals(50000));
        }

        // Konfirmasi serah fisik retur & catat 1 unit hilang di Sales A (D.6)
        await dao.confirmReturnHandover(salesUserId: salesA);
        await dao.confirmReturnHandover(salesUserId: salesB);
        await dao.recordVanStockDiscrepancy(
          salesUserId: salesA,
          productId: p2,
          qty: 1,
          type: VanDiscrepancyType.lost,
          note: 'Hilang 1 pouch saat pengiriman',
        );

        // Validasi Stok (D.1..D.10)
        // P1 gudang: 100 initial + 10 purchase - 30(A) - 25(B) + 1(good return A) = 56
        // P1 van A: 30 loaded - 5 transfer - 4 sold = 21
        // P1 van B: 25 loaded + 5 transfer - 3 sold = 27
        // P1 damaged: +1 (retur rusak B; TIDAK masuk stok layak jual!)
        // P2 gudang: 80 - 5(legacy) - 20(A) - 15(B) = 40
        // P2 van A: 20 - 1(exch) - 1(lost) = 18; P2 van B = 15; P2 legacy = 5; P2 damaged = +1
        final prod1 = (await db.getProducts()).firstWhere((p) => p.id == p1);
        final prod2 = (await db.getProducts()).firstWhere((p) => p.id == p2);
        expect(prod1.stock, equals(56));
        expect(prod1.damagedStock, equals(1));
        expect(prod2.stock, equals(40));
        expect(prod2.damagedStock, equals(1));

        final recon = await dao.reconcileAllStockTotals();
        expect(recon.allBalanced, isTrue);
        expect(recon.totalVanRemainingByProduct[p1], equals(21 + 27));
        expect(recon.totalSellableStockByProduct[p1], equals(56 + 48));
        expect(recon.totalVanRemainingByProduct[p2], equals(5 + 18 + 15));
        expect(recon.totalSellableStockByProduct[p2], equals(40 + 38));
        expect(
          recon.vanEntries.every((e) => e.recordedRemainingQty >= 0),
          isTrue,
        );

        // Pastikan piutang Toko B Satu lunas pas (150k kasbon - 100k tagih - 50k retur = 0)
        final debtsB = await db.getCustomerDebts();
        final openDebtB = debtsB.where((d) => d.customerName == 'Toko B Satu').fold<double>(
          0,
          (s, d) => s + d.remainingDebt,
        );
        expect(openDebtB, equals(0.0));

        // B.14 Terima setoran uang Sales A & Sales B
        await dao.recordSalesCashDeposit(
          salesUserId: salesA,
          amount: 150000,
          paymentMethod: 'tunai',
          note: 'Setor sore Andi',
        );
        await dao.recordSalesCashDeposit(
          salesUserId: salesB,
          amount: 100000,
          paymentMethod: 'transfer',
          note: 'Setor transfer Budi',
        );

        // B.15 & Section C Validasi Keuangan
        final now = DateTime.now();
        final startDay = DateTime(now.year, now.month, now.day);
        final analytics = await db.getBusinessAnalyticsReport(startDay, now);
        final cashReport = await db.getCashFlowReport(startDay, now);

        // Omzet toko = 260k (Andi) + 195k (Budi) = 455k (tidak double counting tagihan 100k atau setoran 250k!)
        final salesTotalRev = ((analytics['sales'] as Map)['totalRevenue'] as num).toDouble();
        expect(salesTotalRev, equals(455000));
        // Kas masuk tunai = 260k + 45k = 305k (kredit 150k TIDAK dihitung kas masuk, setoran TIDAK dihitung income baru!)
        expect((cashReport['totalSalesCash'] as num).toDouble(), equals(305000));
        expect((cashReport['totalDebtPayments'] as num).toDouble(), equals(100000));
        expect((cashReport['totalRefundOut'] as num).toDouble(), equals(80000));
        expect((cashReport['totalOtherIn'] as num).toDouble(), equals(0));
        final depositInCf = await rawDb.query('cash_flows', where: "category LIKE '%Setoran%'");
        expect(depositInCf, isEmpty);

        final kpis = await dao.getSalespersonPerformanceSummaries(
          startDate: startDay,
          endDate: now,
        );
        final kpiA = kpis.firstWhere((k) => k.salesUserId == salesA);
        final kpiB = kpis.firstWhere((k) => k.salesUserId == salesB);
        // Andi: Sales 260k tunai, retur refund 65k -> wajib setor tunai = 195k, setor 150k -> dipegang 45k
        expect(kpiA.cashSalesAmount, equals(260000));
        expect(kpiA.creditSalesAmount, equals(0));
        expect(kpiA.returnCashRefund, equals(65000));
        expect(kpiA.estimatedCashDeposit, equals(195000));
        expect(kpiA.depositedCashAmount, equals(150000));
        expect(kpiA.cashHeldBySales, equals(45000));
        // Budi: Sales 195k (45k tunai + 150k kredit!), tagih 100k transfer, refund tunai 15k -> wajib setor tunai 30k, transfer disetor 100k -> cash dipegang 30k
        expect(kpiB.totalSalesAmount, equals(195000));
        expect(kpiB.cashSalesAmount, equals(45000));
        expect(kpiB.creditSalesAmount, equals(150000));
        expect(kpiB.debtCollectedTransfer, equals(100000));
        expect(kpiB.returnCashRefund, equals(15000));
        expect(kpiB.estimatedCashDeposit, equals(30000));
        expect(kpiB.depositedTransferAmount, equals(100000));
        expect(kpiB.cashHeldBySales, equals(30000));

        // B.16 & B.17 Pencabutan & penggantian perangkat Sales A
        await service.revokeRemoteDevice(cfg, deviceId: 'dev-A1');
        await dao.revokeSalesDevice('dev-A1');
        final devA1 = (await dao.getSalesDevices(salesUserId: salesA)).single;
        expect(devA1.status, equals('revoked'));

        // Event dari dev-A1 yg sudah dicabut ditolak oleh Admin DAO (Section E)
        relay.pushSalesOutboxEvent({
          'eventId': 'b6-ev-revoked-attempt',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-REVOKED',
            'customerId': 'CUST-A1',
            'customerName': 'Toko A Satu',
            'totalAmount': 65000,
            'paidAmount': 65000,
            'debtAdded': 0,
            'items': [
              {'productId': '$p1', 'productName': 'Beras 5kg', 'qty': 1, 'price': 65000},
            ],
          },
        });
        final rejApply = await dao.applyRelayOutboxEvents(relay.outboxQueue);
        expect(rejApply.appliedCount, 0);
        expect(rejApply.skippedUnauthorizedCount, 1);

        // Penggantian HP ke dev-A2 tetap mewarisi sisa van P1=21, P2=18
        await service.createPairingCode(cfg, salesUserId: salesA, salespersonName: 'Andi Sales');
        relay.bindSimulatedDevice(
          deviceId: 'dev-A2',
          salesUserId: salesA,
          salespersonName: 'Andi Sales',
          deviceCode: 'SL0$salesA',
          deviceName: 'HP Andi Pengganti',
        );
        await service.syncDevicesFromRemote(cfg);
        final devicesA = await dao.getSalesDevices(salesUserId: salesA);
        expect(devicesA.where((d) => d.isActive).single.deviceId, equals('dev-A2'));
      },
    );

    test('Section E Security & Authorization: Anti-Spoof, Legacy Guard, Unknown Event Preservation', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createUser(db, name: 'Andi', username: 'andi_sec');
      final salesB = await _createUser(db, name: 'Budi', username: 'budi_sec');
      final pid = await db.insertProduct(
        ProductModel(code: 'SEC-1', name: 'Produk Aman', costPrice: 10000, sellingPrice: 15000, stock: 50),
      );
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesA);
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesB);
      await dao.registerOrBindSalesDevice(
        deviceId: 'dev-sec-b',
        salesUserId: salesB,
        deviceCode: 'SL02',
        deviceName: 'HP Budi',
      );

      final res = await dao.applyRelayOutboxEvents([
        // 1. Budi's device tries to claim salesA
        {
          'eventId': 'sec-spoof-1',
          'eventType': 'sale_visit',
          'deviceId': 'dev-sec-b',
          'salesUserId': salesA,
          'payload': {'invoiceNumber': 'SPF-1', 'customerId': 'C1', 'customerName': 'C1'},
        },
        // 2. Unregistered rogue device tries to claim salesA
        {
          'eventId': 'sec-unreg-1',
          'eventType': 'sale_visit',
          'deviceId': 'rogue-phone',
          'salesUserId': salesA,
          'payload': {'invoiceNumber': 'ROG-1', 'customerId': 'C1', 'customerName': 'C1'},
        },
        // 3. Unknown future event type must NOT apply & must NOT be ACKed
        {
          'eventId': 'sec-unknown-1',
          'eventType': 'future_event_v99',
          'deviceId': 'dev-sec-b',
          'salesUserId': salesB,
          'payload': {},
        },
      ]);

      expect(res.appliedCount, 0);
      expect(res.skippedUnauthorizedCount, 2);
      expect(res.skippedUnknownCount, 1);
      expect(res.ackableEventIds, isEmpty);
      // Stocks A & B stay completely untouched
      expect((await dao.getVanLoads(salesUserId: salesA)).single.remainingQty, 10);
      expect((await dao.getVanLoads(salesUserId: salesB)).single.remainingQty, 10);
    });
  });
}
