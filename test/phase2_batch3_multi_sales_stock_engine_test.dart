import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/purchase.dart';
import 'package:kasirtoko/models/user.dart';

Future<int> _createSalesUser(
  DatabaseHelper db, {
  required String name,
  required String username,
  String role = AppRoles.sales,
  bool isActive = true,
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
    'is_active': isActive ? 1 : 0,
  });
}

Future<void> _deleteTempDb(String path) async {
  for (final suffix in [
    '',
    '-wal',
    '-shm',
    '_pre_v12_backup.db',
  ]) {
    final target = suffix.startsWith('_')
        ? p.join(
            p.dirname(path),
            '${p.basenameWithoutExtension(path)}$suffix',
          )
        : '$path$suffix';
    final f = File(target);
    if (await f.exists()) await f.delete();
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 2 Batch 3 — Multi-Sales Stock Engine (Scenarios A–J & Security)', () {
    test('Skenario A & B: Partisi stok A vs B, isolasi penjualan, weighted-average HPP, & kerahasiaan HPP di snapshot', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi Sales', username: 'andi_sales');
      final salesB = await _createSalesUser(db, name: 'Budi Sales', username: 'budi_sales');
      await dao.registerOrBindSalesDevice(
        deviceId: 'dev-A1',
        salesUserId: salesA,
        deviceCode: 'SL01',
        deviceName: 'HP Andi',
      );
      await dao.registerOrBindSalesDevice(
        deviceId: 'dev-B1',
        salesUserId: salesB,
        deviceCode: 'SL02',
        deviceName: 'HP Budi',
      );

      final berasId = await db.insertProduct(
        ProductModel(
          code: 'BRS-01',
          name: 'Beras 5kg',
          costPrice: 60000,
          sellingPrice: 75000,
          stock: 100,
          baseUnit: 'Sak',
        ),
      );

      // Dispatch 20 ke A dan 15 ke B
      await dao.dispatchLoadToSalesVan(
        [(productId: berasId, qty: 20)],
        salesUserId: salesA,
      );
      await dao.dispatchLoadToSalesVan(
        [(productId: berasId, qty: 15)],
        salesUserId: salesB,
      );

      var beras = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      expect(beras.stock, equals(65));

      // Snapshot A vs B terisolasi dan tanpa cost_price
      final snapA = await dao.buildSnapshotPayload(salesUserId: salesA);
      final snapB = await dao.buildSnapshotPayload(salesUserId: salesB);
      expect(snapA['salesUserId'], salesA);
      expect((snapA['loadItems'] as List).single['remainingQty'], 20);
      expect((snapB['loadItems'] as List).single['remainingQty'], 15);
      expect((snapA['loadItems'] as List).single.containsKey('costPrice'), isFalse);

      // Skenario A: Sales A menjual 14 sak -> hanya van A berkurang ke 6; van B tetap 15 & gudang tetap 65
      final saleARes = await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-a-sale-1',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'salespersonName': 'Andi Sales',
          'payload': {
            'invoiceNumber': 'SLS-SL01-001',
            'customerId': 'CUST-A1',
            'customerName': 'Warung A',
            'paymentMode': 'cash',
            'paymentChannel': 'Tunai',
            'totalAmount': 14 * 75000,
            'paidAmount': 14 * 75000,
            'debtAdded': 0,
            'items': [
              {
                'productId': '$berasId',
                'productName': 'Beras 5kg',
                'qty': 14,
                'unitPrice': 75000,
                'subtotal': 14 * 75000,
              },
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ]);
      expect(saleARes.appliedCount, 1);

      final loadsA1 = await dao.getVanLoads(salesUserId: salesA);
      final loadsB1 = await dao.getVanLoads(salesUserId: salesB);
      expect(loadsA1.single.remainingQty, 6);
      expect(loadsB1.single.remainingQty, 15);
      beras = (await db.getProducts()).firstWhere((p) => p.id == berasId);
      expect(beras.stock, equals(65));

      // Pastikan transaksi Sales masuk atas cashier_id = salesA, shift_id = null
      final rawDb = await db.database;
      final txRows = await rawDb.query('transactions', where: "invoice_number = 'SLS-SL01-001'");
      expect(txRows.single['cashier_id'], salesA);
      expect(txRows.single['shift_id'], isNull);
      expect(txRows.single['terminal_id'], 'SALES-SL01');

      // Skenario B: Restock gudang HPP 70.000, lalu Sales A top-up 4 sak (saat sisa 6 @60.000)
      // Weighted HPP Sales A = ((6*60000) + (4*70000)) / 10 = 64.000
      // Van Sales B tetap HPP 60.000!
      await db.insertPurchase(
        PurchaseModel(
          purchaseNumber: 'PUR-B3-1',
          supplierName: 'Supplier Beras',
          totalAmount: 700000,
          paymentMethod: 'transfer',
          transferAccount: 'Rekening BCA',
          items: [
            PurchaseItemModel(
              productId: berasId,
              productName: 'Beras 5kg',
              qty: 10,
              unitName: 'Sak',
              costPrice: 70000,
              subtotal: 700000,
            ),
          ],
        ),
      );
      await dao.dispatchLoadToSalesVan(
        [(productId: berasId, qty: 4)],
        salesUserId: salesA,
      );

      final loadsA2 = await dao.getVanLoads(salesUserId: salesA);
      final loadsB2 = await dao.getVanLoads(salesUserId: salesB);
      expect(loadsA2.single.remainingQty, 10);
      expect(loadsA2.single.costPrice, closeTo(64000, 0.01));
      expect(loadsB2.single.remainingQty, 15);
      expect(loadsB2.single.costPrice, closeTo(60000, 0.01));

      // Penjualan Sales A berikutnya pakai HPP 64.000, penjualan Sales B pakai HPP 60.000
      final saleABRes = await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-a-sale-2',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-SL01-002',
            'customerId': 'CUST-A1',
            'customerName': 'Warung A',
            'paymentMode': 'cash',
            'totalAmount': 150000,
            'paidAmount': 150000,
            'debtAdded': 0,
            'items': [
              {'productId': '$berasId', 'productName': 'Beras 5kg', 'qty': 2, 'unitPrice': 75000, 'subtotal': 150000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'eventId': 'ev-b-sale-1',
          'eventType': 'sale_visit',
          'deviceId': 'dev-B1',
          'salesUserId': salesB,
          'payload': {
            'invoiceNumber': 'SLS-SL02-001',
            'customerId': 'CUST-B1',
            'customerName': 'Warung B',
            'paymentMode': 'cash',
            'totalAmount': 150000,
            'paidAmount': 150000,
            'debtAdded': 0,
            'items': [
              {'productId': '$berasId', 'productName': 'Beras 5kg', 'qty': 2, 'unitPrice': 75000, 'subtotal': 150000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ]);
      expect(saleABRes.appliedCount, 2);

      final tiA = await rawDb.rawQuery('''
        SELECT ti.cost_price FROM transaction_items ti
        JOIN transactions t ON ti.transaction_id = t.id
        WHERE t.invoice_number = 'SLS-SL01-002'
      ''');
      final tiB = await rawDb.rawQuery('''
        SELECT ti.cost_price FROM transaction_items ti
        JOIN transactions t ON ti.transaction_id = t.id
        WHERE t.invoice_number = 'SLS-SL02-001'
      ''');
      expect((tiA.single['cost_price'] as num).toDouble(), closeTo(64000, 0.01));
      expect((tiB.single['cost_price'] as num).toDouble(), closeTo(60000, 0.01));
    });

    test('Skenario C & D: Transfer antar-sales, weighted HPP tujuan, idempotency replay transfer, & tolak saldo negatif', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi Sales', username: 'andi');
      final salesB = await _createSalesUser(db, name: 'Budi Sales', username: 'budi');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-A', salesUserId: salesA, deviceCode: 'SA');

      final pid = await db.insertProduct(
        ProductModel(
          code: 'MYK-1',
          name: 'Minyak 2L',
          costPrice: 30000,
          sellingPrice: 38000,
          stock: 40,
          baseUnit: 'Pouch',
        ),
      );
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesA);

      // Ubah harga modal & muat ke B dengan HPP 34000
      final rawDb = await db.database;
      await rawDb.update('products', {'cost_price': 34000.0}, where: 'id = ?', whereArgs: [pid]);
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 5)], salesUserId: salesB);

      final stockBeforeTransfer =
          (await db.getProducts()).firstWhere((p) => p.id == pid).stock;
      final invMovCountBefore =
          (await db.getInventoryMovements(productId: pid)).length;

      // Skenario C: Transfer 5 unit dari A (@30.000) ke B (@34.000 x 5 -> 10 unit @32.000)
      await dao.transferVanStockBetweenSales(
        fromSalesUserId: salesA,
        toSalesUserId: salesB,
        items: [(productId: pid, qty: 5)],
        idempotencyKey: 'xfer-key-001',
      );

      expect(
        (await db.getProducts()).firstWhere((p) => p.id == pid).stock,
        equals(stockBeforeTransfer),
      );
      expect(
        (await db.getInventoryMovements(productId: pid)).length,
        equals(invMovCountBefore),
      );

      var loadA = (await dao.getVanLoads(salesUserId: salesA)).single;
      var loadB = (await dao.getVanLoads(salesUserId: salesB)).single;
      expect(loadA.remainingQty, 5);
      expect(loadB.remainingQty, 10);
      expect(loadB.costPrice, closeTo(32000, 0.01));

      // Skenario D (1): Replay event transfer dengan idempotencyKey sama -> TIDAK menggandakan!
      await dao.transferVanStockBetweenSales(
        fromSalesUserId: salesA,
        toSalesUserId: salesB,
        items: [(productId: pid, qty: 5)],
        idempotencyKey: 'xfer-key-001',
      );
      loadA = (await dao.getVanLoads(salesUserId: salesA)).single;
      loadB = (await dao.getVanLoads(salesUserId: salesB)).single;
      expect(loadA.remainingQty, 5);
      expect(loadB.remainingQty, 10);

      // Cek sales_van_movements transfer_out & transfer_in berpasangan
      final movA = await dao.getVanMovements(salesUserId: salesA, productId: pid);
      final movB = await dao.getVanMovements(salesUserId: salesB, productId: pid);
      expect(movA.where((m) => m.movementType == SalesVanMovementTypes.transferOut).length, 1);
      expect(movB.where((m) => m.movementType == SalesVanMovementTypes.transferIn).length, 1);

      // Tolak saldo negatif pada transfer melebihi sisa
      await expectLater(
        () => dao.transferVanStockBetweenSales(
          fromSalesUserId: salesA,
          toSalesUserId: salesB,
          items: [(productId: pid, qty: 6)],
        ),
        throwsStateError,
      );

      // Tolak saldo negatif pada penjualan melebihi sisa van sales
      final oversellRes = await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-a-oversell',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-OVERSELL-1',
            'customerId': 'CUST-OV',
            'customerName': 'Toko Oversell',
            'paymentMode': 'cash',
            'totalAmount': 6 * 38000,
            'paidAmount': 6 * 38000,
            'debtAdded': 0,
            'items': [
              {'productId': '$pid', 'productName': 'Minyak 2L', 'qty': 6, 'unitPrice': 38000, 'subtotal': 6 * 38000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ]);
      expect(oversellRes.appliedCount, 0);
      expect(oversellRes.skippedShortfallCount, 1);
      expect(oversellRes.ackableEventIds, isEmpty);
      expect((await dao.getVanLoads(salesUserId: salesA)).single.remainingQty, 5);
    });

    test('Skenario E, F, G: Retur layak jual, retur rusak, tukar barang per van, & serah terima fisik tanpa double stock', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi Sales', username: 'andi');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-A', salesUserId: salesA, deviceCode: 'SA');

      final pid = await db.insertProduct(
        ProductModel(
          code: 'GL-1',
          name: 'Gula 1kg',
          costPrice: 14000,
          sellingPrice: 18000,
          stock: 30,
          baseUnit: 'Kg',
        ),
      );
      // Muat 10 -> Gudang = 20, Van A = 10
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesA);

      // Sales A jual 4 -> Gudang = 20, Van A = 6
      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-ret-sale',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-SA-010',
            'customerId': 'CUST-R1',
            'customerName': 'Toko Retur',
            'paymentMode': 'cash',
            'totalAmount': 72000,
            'paidAmount': 72000,
            'debtAdded': 0,
            'items': [
              {'productId': '$pid', 'productName': 'Gula 1kg', 'qty': 4, 'unitPrice': 18000, 'subtotal': 72000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
        // Skenario E: Retur 2 unit LAYAK JUAL (refund tunai) -> products.stock naik 1x ke 22, pending_good = 2
        {
          'eventId': 'ev-ret-good',
          'eventType': 'field_return',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'returnNumber': 'RTR-SA-001',
            'customerId': 'CUST-R1',
            'customerName': 'Toko Retur',
            'originalInvoiceNumber': 'SLS-SA-010',
            'productId': '$pid',
            'productName': 'Gula 1kg',
            'qty': 2,
            'unitPrice': 18000,
            'creditAmount': 0,
            'cashRefundAmount': 36000,
            'condition': 'layak_jual',
            'returnedAt': DateTime.now().toIso8601String(),
          },
        },
        // Skenario F: Retur 1 unit RUSAK (tukar barang dengan 1 unit dari Van A) ->
        // products.stock TETAP 22 (rusak TIDAK masuk sellable), damaged_stock naik 1x ke 1,
        // exchange item memotong Van A 6 -> 5, pending_damaged = 1!
        {
          'eventId': 'ev-ret-damaged-exch',
          'eventType': 'field_return',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'returnNumber': 'RTR-SA-002',
            'customerId': 'CUST-R1',
            'customerName': 'Toko Retur',
            'originalInvoiceNumber': 'SLS-SA-010',
            'productId': '$pid',
            'productName': 'Gula 1kg',
            'qty': 1,
            'unitPrice': 18000,
            'totalReturnValue': 18000,
            'creditAmount': 0,
            'cashRefundAmount': 0,
            'settlementMode': 'tukar_barang',
            'condition': 'rusak',
            'exchangeItems': [
              {'productId': '$pid', 'productName': 'Gula 1kg', 'unit': 'Kg', 'qty': 1, 'unitPrice': 18000, 'subtotal': 18000},
            ],
            'returnedAt': DateTime.now().toIso8601String(),
          },
        },
      ]);

      var prod = (await db.getProducts()).firstWhere((p) => p.id == pid);
      expect(prod.stock, equals(22));
      expect(prod.damagedStock, equals(1));

      var vanA = (await dao.getVanLoads(salesUserId: salesA)).single;
      expect(vanA.remainingQty, 5);
      expect(vanA.returnedGoodPendingQty, 2);
      expect(vanA.returnedDamagedPendingQty, 1);

      // Skenario G: Konfirmasi serah-terima retur fisik -> TIDAK menambah stok lagi!
      final handover = await dao.confirmReturnHandover(
        salesUserId: salesA,
        idempotencyKey: 'hnd-sa-1',
      );
      expect(handover.goodConfirmed, 2);
      expect(handover.damagedConfirmed, 1);

      prod = (await db.getProducts()).firstWhere((p) => p.id == pid);
      expect(prod.stock, equals(22));
      expect(prod.damagedStock, equals(1));

      vanA = (await dao.getVanLoads(salesUserId: salesA)).single;
      expect(vanA.returnedGoodPendingQty, 0);
      expect(vanA.returnedDamagedPendingQty, 0);

      // Return movements tercatat dengan qtyDelta == 0 di kartu stok van
      final hMovs = await dao.getVanMovements(salesUserId: salesA, productId: pid);
      final goodMov = hMovs.firstWhere((m) => m.movementType == SalesVanMovementTypes.returnHandoverGood);
      final dmgMov = hMovs.firstWhere((m) => m.movementType == SalesVanMovementTypes.returnHandoverDamaged);
      expect(goodMov.qtyDelta, 0);
      expect(dmgMov.qtyDelta, 0);

      // Settle sisa 5 unit van A ke gudang -> 22 + 5 = 27 (30 awal - 4 jual - 1 tukar + 2 retur baik = 27!)
      final settled = await dao.settleUnsoldVanLoadToShelf(salesUserId: salesA);
      expect(settled, 5);
      prod = (await db.getProducts()).firstWhere((p) => p.id == pid);
      expect(prod.stock, equals(27));
      expect(prod.damagedStock, equals(1));
    });

    test('Skenario H & I: Barang rusak & hilang terpisah dari penjualan/kas + rekonsiliasi saldo & KPI', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi Sales', username: 'andi');
      final salesB = await _createSalesUser(db, name: 'Budi Sales', username: 'budi');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-A', salesUserId: salesA, deviceCode: 'SA');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-B', salesUserId: salesB, deviceCode: 'SB');

      final pid = await db.insertProduct(
        ProductModel(
          code: 'KOP-1',
          name: 'Kopi 500g',
          costPrice: 25000,
          sellingPrice: 35000,
          stock: 50,
          baseUnit: 'Pack',
        ),
      );

      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 20)], salesUserId: salesA);
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesB);

      // Sales A jual 5 tunai + catat 1 rusak di perjalanan (via outbox/DAO) + Sales B catat 2 hilang di perjalanan
      await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-hi-sale',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-HI-1',
            'customerId': 'CUST-HI',
            'customerName': 'Toko Kopi',
            'paymentMode': 'cash',
            'paymentChannel': 'Tunai',
            'totalAmount': 5 * 35000,
            'paidAmount': 5 * 35000,
            'debtAdded': 0,
            'items': [
              {'productId': '$pid', 'productName': 'Kopi 500g', 'qty': 5, 'unitPrice': 35000, 'subtotal': 5 * 35000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
        {
          'eventId': 'ev-hi-dmg-outbox',
          'eventType': 'van_discrepancy',
          'deviceId': 'dev-A',
          'salesUserId': salesA,
          'payload': {
            'productId': '$pid',
            'productName': 'Kopi 500g',
            'qty': 1,
            'discrepancyType': 'damaged',
            'moveToDamagedBucket': true,
            'note': 'Kemasan sobek di motor',
            'reportedAt': DateTime.now().toIso8601String(),
          },
        },
      ]);

      await dao.recordVanStockDiscrepancy(
        salesUserId: salesB,
        productId: pid,
        qty: 2,
        type: VanDiscrepancyType.lost,
        idempotencyKey: 'lost-b-1',
        note: 'Jatuh di rute pasar',
      );
      // Replay lost idempotency -> tidak menggandakan!
      await dao.recordVanStockDiscrepancy(
        salesUserId: salesB,
        productId: pid,
        qty: 2,
        type: VanDiscrepancyType.lost,
        idempotencyKey: 'lost-b-1',
      );

      final prod = (await db.getProducts()).firstWhere((p) => p.id == pid);
      expect(prod.stock, equals(20)); // 50 - 20 - 10
      expect(prod.damagedStock, equals(1)); // 1 damaged from van A

      // Arus kas & omzet HANYA menghitung 5 unit terjual (175.000), bukan rusak/hilang!
      final now = DateTime.now();
      final cf = await db.getCashFlowReport(
        DateTime(now.year, now.month, now.day),
        DateTime(now.year, now.month, now.day, 23, 59, 59),
      );
      expect(cf['totalOperationalIn'], equals(175000));

      // Skenario I: Rekonsiliasi saldo seluruh sales cocok 100% dengan kartu stok
      final recon = await dao.reconcileAllStockTotals();
      expect(recon.allBalanced, isTrue);
      expect(recon.unbalancedEntries, isEmpty);
      expect(recon.warehouseSellableStockByProduct[pid], equals(20.0));
      // Van A: 20 - 5 sale - 1 damaged = 14; Van B: 10 - 2 lost = 8; Total Van = 22
      expect(recon.totalVanRemainingByProduct[pid], equals(22));
      expect(recon.totalSellableStockByProduct[pid], equals(42.0)); // 50 awal - 5 jual - 1 rusak - 2 hilang = 42!

      final entryA = recon.vanEntries.firstWhere((e) => e.salesUserId == salesA);
      expect(entryA.soldQty, 5);
      expect(entryA.damagedOutQty, 1);
      expect(entryA.lostOutQty, 0);
      expect(entryA.recordedRemainingQty, 14);
      expect(entryA.ledgerNetQty, 14);

      final entryB = recon.vanEntries.firstWhere((e) => e.salesUserId == salesB);
      expect(entryB.lostOutQty, 2);
      expect(entryB.recordedRemainingQty, 8);
      expect(entryB.ledgerNetQty, 8);

      final kpis = await dao.getSalespersonPerformanceSummaries();
      final kpiA = kpis.firstWhere((k) => k.salesUserId == salesA);
      final kpiB = kpis.firstWhere((k) => k.salesUserId == salesB);
      expect(kpiA.soldUnits, 5);
      expect(kpiA.damagedUnits, 1);
      expect(kpiA.lostUnits, 0);
      expect(kpiA.estimatedCashDeposit, equals(175000));
      expect(kpiB.lostUnits, 2);
      expect(kpiB.totalSalesAmount, equals(0));
      expect(kpiB.estimatedCashDeposit, equals(0));
    });

    test('Skenario J & Security: Muatan Legacy tidak otomatis berpindah ke sales tertentu & proteksi anti-spoof / revoke device', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi Sales', username: 'andi');
      final salesB = await _createSalesUser(db, name: 'Budi Sales', username: 'budi');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-A1', salesUserId: salesA, deviceCode: 'SA');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-B1', salesUserId: salesB, deviceCode: 'SB');

      final pid = await db.insertProduct(
        ProductModel(
          code: 'LEG-P1',
          name: 'Teh 1kg',
          costPrice: 20000,
          sellingPrice: 30000,
          stock: 30,
          baseUnit: 'Pack',
        ),
      );

      // Muatan Legacy masuk di bucket sales_user_id = 0
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 8)], salesUserId: 0);
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 5)], salesUserId: salesA);

      // Snapshot Sales A tidak ikut memuat muatan Legacy
      final snapA = await dao.buildSnapshotPayload(salesUserId: salesA);
      expect((snapA['loadItems'] as List).single['remainingQty'], 5);
      // Snapshot Sales B kosong
      final snapB = await dao.buildSnapshotPayload(salesUserId: salesB);
      expect(snapB['loadItems'], isEmpty);

      // 1. Security Anti-Spoof: dev-A1 mengklaim salesUserId = B -> DITOLAK!
      // 2. Security Unverified Device: dev-rogue mengklaim salesUserId = A -> DITOLAK!
      // 3. Replacement dev-A1 -> dev-A2: dev-A1 otomatis revoked -> event dari dev-A1 DITOLAK, dev-A2 DITERIMA!
      await dao.registerOrBindSalesDevice(
        deviceId: 'dev-A2',
        salesUserId: salesA,
        deviceCode: 'SA',
        deviceName: 'HP Baru Andi',
      );

      final secRes = await dao.applyRelayOutboxEvents([
        {
          'eventId': 'ev-spoof-ab',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A2',
          'salesUserId': salesB,
          'payload': {
            'invoiceNumber': 'SLS-SPOOF',
            'customerId': 'C-1',
            'customerName': 'Toko',
            'paymentMode': 'cash',
            'totalAmount': 30000,
            'paidAmount': 30000,
            'debtAdded': 0,
            'items': [{'productId': '$pid', 'qty': 1, 'unitPrice': 30000, 'subtotal': 30000}],
          },
        },
        {
          'eventId': 'ev-unverified-rogue',
          'eventType': 'sale_visit',
          'deviceId': 'dev-ROGUE',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-ROGUE',
            'customerId': 'C-1',
            'customerName': 'Toko',
            'paymentMode': 'cash',
            'totalAmount': 30000,
            'paidAmount': 30000,
            'debtAdded': 0,
            'items': [{'productId': '$pid', 'qty': 1, 'unitPrice': 30000, 'subtotal': 30000}],
          },
        },
        {
          'eventId': 'ev-revoked-old',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A1',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-REVOKED',
            'customerId': 'C-1',
            'customerName': 'Toko',
            'paymentMode': 'cash',
            'totalAmount': 30000,
            'paidAmount': 30000,
            'debtAdded': 0,
            'items': [{'productId': '$pid', 'qty': 1, 'unitPrice': 30000, 'subtotal': 30000}],
          },
        },
        {
          'eventId': 'ev-valid-a2',
          'eventType': 'sale_visit',
          'deviceId': 'dev-A2',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-A2-OK',
            'customerId': 'C-1',
            'customerName': 'Toko',
            'paymentMode': 'cash',
            'totalAmount': 30000,
            'paidAmount': 30000,
            'debtAdded': 0,
            'items': [{'productId': '$pid', 'qty': 1, 'unitPrice': 30000, 'subtotal': 30000}],
          },
        },
      ]);

      expect(secRes.appliedCount, 1);
      expect(secRes.skippedUnauthorizedCount, 3);
      expect(secRes.ackableEventIds, equals(['ev-valid-a2']));

      // Muatan Legacy tetap 8 di sales_user_id=0 sampai Admin eksplisit reassign ke Sales B
      var legacyRows = await dao.getVanLoads(salesUserId: 0);
      expect(legacyRows.single.remainingQty, 8);

      final moved = await dao.reassignLegacyVanLoad(
        targetSalesUserId: salesB,
        idempotencyKey: 'reassign-1',
      );
      expect(moved, 8);
      legacyRows = await dao.getVanLoads(salesUserId: 0);
      expect(legacyRows, isEmpty);
      expect((await dao.getVanLoads(salesUserId: salesB)).single.remainingQty, 8);

      final recon = await dao.reconcileAllStockTotals();
      expect(recon.allBalanced, isTrue);
    });

    test('File-backed Offline, Retry, Force-Close & Re-Sync keeps stocks, idempotency & reconciliation 100% consistent', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final dbPath = p.join(dbDir, 'batch3_offline_force_close.db');
      await _deleteTempDb(dbPath);

      final db = DatabaseHelper.instance;
      await db.openTestDatabase(path: dbPath, deleteIfExists: true);
      var dao = SalesRelayDao(dbHelper: db);

      final salesA = await _createSalesUser(db, name: 'Andi File', username: 'andi_file');
      await dao.registerOrBindSalesDevice(deviceId: 'dev-file-a', salesUserId: salesA, deviceCode: 'FA');
      final pid = await db.insertProduct(
        ProductModel(
          code: 'FILE-1',
          name: 'Kecap Botol',
          costPrice: 10000,
          sellingPrice: 15000,
          stock: 20,
          baseUnit: 'Btl',
        ),
      );
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesA);

      final offlineBatch = [
        {
          'eventId': 'ev-file-1',
          'eventType': 'sale_visit',
          'deviceId': 'dev-file-a',
          'salesUserId': salesA,
          'payload': {
            'invoiceNumber': 'SLS-FA-1',
            'customerId': 'CUST-F1',
            'customerName': 'Toko File',
            'paymentMode': 'kasbon',
            'totalAmount': 45000,
            'paidAmount': 15000,
            'debtAdded': 30000,
            'items': [
              {'productId': '$pid', 'productName': 'Kecap Botol', 'qty': 3, 'unitPrice': 15000, 'subtotal': 45000},
            ],
            'createdAt': DateTime.now().toIso8601String(),
          },
        },
      ];
      final res1 = await dao.applyRelayOutboxEvents(offlineBatch);
      expect(res1.appliedCount, 1);

      // Force-close database (simulasi HP Admin mati sebelum ACK terkirim)
      await db.closeTestDatabase();

      // Buka ulang file DB & retry event sama + 1 pelunasan kasbon baru
      await db.openTestDatabase(path: dbPath, deleteIfExists: false);
      dao = SalesRelayDao(dbHelper: db);
      final retryBatch = [
        ...offlineBatch,
        {
          'eventId': 'ev-file-debt-2',
          'eventType': 'debt_collection',
          'deviceId': 'dev-file-a',
          'salesUserId': salesA,
          'payload': {
            'receiptNumber': 'TGH-FA-1',
            'customerId': 'CUST-F1',
            'customerName': 'Toko File',
            'amountPaid': 10000,
            'paymentMethod': 'Tunai',
            'collectedAt': DateTime.now().toIso8601String(),
          },
        },
      ];
      final res2 = await dao.applyRelayOutboxEvents(retryBatch);
      expect(res2.appliedCount, 1);
      expect(res2.skippedDuplicateCount, 1);
      expect(res2.ackableEventIds, equals(['ev-file-1', 'ev-file-debt-2']));

      final loads = await dao.getVanLoads(salesUserId: salesA);
      expect(loads.single.remainingQty, 7);
      final debts = await db.getCustomerDebts();
      expect(debts.single.remainingDebt, equals(20000));

      final recon = await dao.reconcileAllStockTotals();
      expect(recon.allBalanced, isTrue);
      expect(recon.warehouseSellableStockByProduct[pid], equals(10.0));
      expect(recon.totalVanRemainingByProduct[pid], equals(7));
    });
  });
}
