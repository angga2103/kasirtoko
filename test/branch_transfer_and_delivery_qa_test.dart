import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/inventory_movement.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/product_unit.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/stock_transfer.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/models/warehouse_doc.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/customer_provider.dart';
import 'package:kasirtoko/providers/printer_provider.dart';
import 'package:kasirtoko/providers/product_provider.dart';
import 'package:kasirtoko/providers/settings_provider.dart';
import 'package:kasirtoko/screens/warehouse/warehouse_docs_screen.dart';
import 'package:kasirtoko/services/document_service.dart';
import 'package:kasirtoko/services/printer/esc_p_generator.dart';
import 'package:kasirtoko/services/transfer_packet_service.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _TestAuthProvider extends AuthProvider {
  final UserModel _user;
  _TestAuthProvider(this._user);

  @override
  UserModel? get currentUser => _user;

  @override
  bool hasPermission(String permissionKey) => _user.hasPermission(permissionKey);
}

class _TestSettingsProvider extends SettingsProvider {
  @override
  String get storeName => 'TOKO PUSAT QA';
  @override
  String get storeAddress => 'Jl. Merdeka No. 1';
  @override
  String get storePhone => '08111222333';
}

Future<ProductModel?> _getProductById(int id) async {
  final list = await DatabaseHelper.instance.getProducts();
  for (final p in list) {
    if (p.id == id) return p;
  }
  return null;
}

Future<ProductModel?> _getProductByCode(String code) async {
  final list = await DatabaseHelper.instance.getProducts();
  for (final p in list) {
    if (p.code == code) return p;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('TransferPacketService (QR, File .kttrf/.ktack, SHA-256, POS Barcode)', () {
    test('Encode/decode roundtrip + tamper detection + cross-type rejection + file I/O', () async {
      final transfer = StockTransferModel(
        id: 1,
        transferUuid: 'uuid-test-1234',
        docNumber: 'TRF-OUT-20261201-01',
        transferType: TransferTypes.transferOut,
        sourceBranchName: 'Toko Pusat',
        sourceBranchPhone: '08111',
        targetBranchName: 'Cabang Selatan',
        targetBranchPhone: '08222',
        targetBranchAddress: 'Jl. Selatan 2',
        driverName: 'Budi Kurir',
        vehicleNumber: 'B 1234 XY',
        note: 'Stok minggu ini',
        sentByName: 'Admin Pusat',
        sentAt: DateTime(2026, 12, 1, 9, 30),
        items: [
          StockTransferItemModel(
            productId: 10,
            productSku: 'SKU-010',
            productBarcode: '899000111',
            productName: 'Kabel Data USB-C',
            category: 'Aksesoris',
            unitName: 'Dus',
            conversionFactor: 12.0,
            qtySent: 2.0,
            costPrice: 10000.0,
            sellingPrice: 25000.0,
            baseUnit: 'Pcs',
          ),
        ],
      );

      final qrString = TransferPacketService.encodeTransferOutPacket(transfer);
      expect(qrString, startsWith(TransferPacketService.transferPrefix));

      final decodedQr = TransferPacketService.decodeAndVerifyTransferOutPacket(qrString);
      expect(decodedQr.transferUuid, 'uuid-test-1234');
      expect(decodedQr.docNumber, 'TRF-OUT-20261201-01');
      expect(decodedQr.items.length, 1);
      expect(decodedQr.items.first.qtySent, 2.0);
      expect(decodedQr.items.first.conversionFactor, 12.0);
      expect(decodedQr.items.first.costPrice, 10000.0);
      expect(decodedQr.items.first.baseUnit, 'Pcs');

      // File .kttrf write & read roundtrip
      final tempDir = await Directory.systemTemp.createTemp('kasirtoko_tfr_test');
      try {
        final jsonStr = TransferPacketService.encodeTransferOutFileJson(transfer);
        final writtenFile = await TransferPacketService.writeTempPacketFile(
          fileName: 'TRF OUT:01.kttrf',
          content: jsonStr,
          tempDir: tempDir,
        );
        final readBack = await TransferPacketService.readPacketFile(writtenFile.path);
        final decodedFile = TransferPacketService.decodeAndVerifyTransferOutPacket(readBack);
        expect(decodedFile.transferUuid, transfer.transferUuid);

        // Tamper JSON cost_price without updating checksum -> MUST fail SHA-256 check
        final tamperedJson = jsonStr.replaceFirst('"cost_price":10000.0', '"cost_price":99999.0');
        expect(
          () => TransferPacketService.decodeAndVerifyTransferOutPacket(tamperedJson),
          throwsFormatException,
        );

        // Tamper QR compressed string -> MUST fail
        final tamperedQr = '${qrString.substring(0, qrString.length - 4)}XXXX';
        expect(
          () => TransferPacketService.decodeAndVerifyTransferOutPacket(tamperedQr),
          throwsFormatException,
        );

        // ACK packet cross-type rejection
        final ackReceive = StockTransferModel(
          transferUuid: transfer.transferUuid,
          docNumber: 'TRF-IN-01',
          transferType: TransferTypes.transferIn,
          sourceBranchName: 'Toko Pusat',
          targetBranchName: 'Cabang Selatan',
          receivedByName: 'Sari Cabang',
          status: TransferStatuses.received,
          receivedAt: DateTime(2026, 12, 1, 14, 0),
          items: [
            transfer.items.first.copyWith(qtyReceivedGood: 2.0),
          ],
        );
        final ackStr = TransferPacketService.encodeTransferAckPacket(
          ackReceive,
          sourceDocNumber: transfer.docNumber,
        );
        expect(ackStr, startsWith(TransferPacketService.ackPrefix));
        expect(
          () => TransferPacketService.decodeAndVerifyTransferOutPacket(ackStr),
          throwsFormatException,
        );
        final decodedAck = TransferPacketService.decodeAndVerifyTransferAckPacket(ackStr);
        expect(decodedAck.transferUuid, transfer.transferUuid);
        expect(decodedAck.receivedByName, 'Sari Cabang');
      } finally {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }

      // POS receipt barcode helper
      expect(
        TransferPacketService.parsePosReceiptBarcode('TRX|INV-20261201-0099|250000'),
        'INV-20261201-0099',
      );
      expect(
        TransferPacketService.parsePosReceiptBarcode('INV-20261201-0099'),
        'INV-20261201-0099',
      );
    });
  });

  group('Inter-Branch Transfer E2E (Branch A DB <-> Branch B DB)', () {
    test('Multi-unit send, receive SKU match + HPP auto-update + auto-create + damaged/missing + replay guard + ACK', () async {
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final branchAPath = '$dbDir/qa_branch_a.db';
      final branchBPath = '$dbDir/qa_branch_b.db';

      // --- BRANCH A (Sender) ---
      await DatabaseHelper.instance.openTestDatabase(path: branchAPath);
      await DatabaseHelper.instance.setSetting('store_name', 'TOKO CABANG PUSAT');
      await DatabaseHelper.instance.setSetting('store_phone', '081110001');

      final prodIdA1 = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-A1',
          name: 'Minyak Goreng 1L',
          category: 'Sembako',
          barcode: '8991112223331',
          baseUnit: 'Pcs',
          costPrice: 15000,
          sellingPrice: 18000,
          stock: 30,
          units: [
            ProductUnitModel(
              productId: 0,
              unitName: 'Dus',
              conversionFactor: 12.0,
              sellingPrice: 210000,
            ),
          ],
        ),
      );
      final prodIdA2 = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-NEW-B',
          name: 'Charger GaN 65W',
          category: 'Elektronik',
          barcode: '8995556667778',
          baseUnit: 'Unit',
          costPrice: 85000,
          sellingPrice: 135000,
          stock: 15,
        ),
      );

      // Sending > available stock MUST fail cleanly
      await expectLater(
        () => DatabaseHelper.instance.sendBranchTransfer(
          targetBranchName: 'Toko Cabang Timur',
          items: [
            StockTransferItemModel(
              productId: prodIdA1,
              productName: 'Minyak Goreng 1L',
              unitName: 'Dus',
              conversionFactor: 12.0,
              qtySent: 3.0, // 36 Pcs > 30 Pcs available
            ),
          ],
          userId: 1,
          userName: 'Admin Pusat',
        ),
        throwsStateError,
      );
      expect((await _getProductById(prodIdA1))!.stock, 30);

      // Valid multi-unit + base-unit send
      final sentTransfer = await DatabaseHelper.instance.sendBranchTransfer(
        targetBranchName: 'Toko Cabang Timur',
        targetBranchPhone: '082220002',
        targetBranchAddress: 'Jl. Timur No. 5',
        driverName: 'Joko',
        vehicleNumber: 'L 8888 AB',
        note: 'Drop stok awal bulan',
        items: [
          StockTransferItemModel(
            productId: prodIdA1,
            productName: 'Minyak Goreng 1L',
            unitName: 'Dus',
            conversionFactor: 12.0,
            qtySent: 2.0, // 24 Pcs
          ),
          StockTransferItemModel(
            productId: prodIdA2,
            productName: 'Charger GaN 65W',
            unitName: 'Unit',
            conversionFactor: 1.0,
            qtySent: 10.0,
          ),
        ],
        userId: 1,
        userName: 'Admin Pusat',
      );

      expect(sentTransfer.status, TransferStatuses.sent);
      expect((await _getProductById(prodIdA1))!.stock, 6); // 30 - 24
      expect((await _getProductById(prodIdA2))!.stock, 5); // 15 - 10
      expect((await DatabaseHelper.instance.getStoreBranches()).length, 1);

      final qrOut = TransferPacketService.encodeTransferOutPacket(sentTransfer);

      // Self-receive guard on Branch A
      final packetOnA = TransferPacketService.decodeAndVerifyTransferOutPacket(qrOut);
      final previewOnA = await DatabaseHelper.instance.previewBranchTransferReceipt(packetOnA);
      expect(previewOnA.isOwnOutgoingTransfer, isTrue);
      expect(previewOnA.canConfirm, isFalse);
      await expectLater(
        () => DatabaseHelper.instance.receiveBranchTransferFromPacket(
          packet: packetOnA,
          receivedItems: [
            for (final it in packetOnA.items) it.copyWith(qtyReceivedGood: it.qtySent),
          ],
          userId: 1,
          userName: 'Admin',
        ),
        throwsStateError,
      );

      await DatabaseHelper.instance.closeTestDatabase();

      // --- BRANCH B (Receiver) ---
      await DatabaseHelper.instance.openTestDatabase(path: branchBPath);
      await DatabaseHelper.instance.setSetting('store_name', 'Toko Cabang Timur');

      // Branch B already has SKU-A1 with OLD costPrice 13000 & stock 4
      final prodIdB1 = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-A1',
          name: 'Minyak Goreng 1L',
          category: 'Sembako',
          barcode: '8991112223331',
          baseUnit: 'Pcs',
          costPrice: 13000,
          sellingPrice: 18000,
          stock: 4,
        ),
      );
      // Note: SKU-NEW-B does NOT exist yet at Branch B

      final decodedPacket = TransferPacketService.decodeAndVerifyTransferOutPacket(qrOut);
      final previewB = await DatabaseHelper.instance.previewBranchTransferReceipt(decodedPacket);
      expect(previewB.canConfirm, isTrue);
      expect(previewB.alreadyReceived, isFalse);
      expect(previewB.items[0].willCreateProduct, isFalse);
      expect(previewB.items[0].willUpdateCostPrice, isTrue);
      expect(previewB.items[0].currentCostPrice, 13000);
      expect(previewB.items[0].newCostPrice, 15000);
      expect(previewB.items[1].willCreateProduct, isTrue);

      // Receive: Item 0 fully good (2 Dus = 24 Pcs); Item 1 partial: 7 good, 2 damaged, 1 missing
      final receivedB = await DatabaseHelper.instance.receiveBranchTransferFromPacket(
        packet: decodedPacket,
        receivedItems: [
          decodedPacket.items[0].copyWith(qtyReceivedGood: 2.0, qtyDamaged: 0.0, qtyMissing: 0.0),
          decodedPacket.items[1].copyWith(qtyReceivedGood: 7.0, qtyDamaged: 2.0, qtyMissing: 1.0),
        ],
        userId: 2,
        userName: 'Kepala Cabang Timur',
        discrepancyNote: '2 charger dus penyok rusak, 1 unit kurang',
      );

      expect(receivedB.status, TransferStatuses.partialReceived);

      // Verify Branch B Item 1 stock + auto HPP update + auto multi-unit registration
      final b1After = await _getProductById(prodIdB1);
      expect(b1After!.stock, 28); // 4 + 24
      expect(b1After.costPrice, 15000); // auto-updated from 13000 to 15000
      expect(b1After.units.any((u) => u.unitName == 'Dus' && u.conversionFactor == 12.0), isTrue);

      // Verify Branch B Item 2 auto-created without double stock + separate damaged bucket
      final b2After = await _getProductByCode('SKU-NEW-B');
      expect(b2After, isNotNull);
      expect(b2After!.stock, 7); // sellable good only
      expect(b2After.damagedStock, 2); // damaged bucket
      expect(b2After.costPrice, 85000);
      expect(b2After.sellingPrice, 135000);

      // Replay receive guard on Branch B -> MUST fail
      final replayPreview = await DatabaseHelper.instance.previewBranchTransferReceipt(decodedPacket);
      expect(replayPreview.alreadyReceived, isTrue);
      await expectLater(
        () => DatabaseHelper.instance.receiveBranchTransferFromPacket(
          packet: decodedPacket,
          receivedItems: [
            decodedPacket.items[0].copyWith(qtyReceivedGood: 2.0),
          ],
          userId: 2,
          userName: 'Kepala Cabang Timur',
        ),
        throwsStateError,
      );

      final ackPacketStr = TransferPacketService.encodeTransferAckPacket(
        receivedB,
        sourceDocNumber: sentTransfer.docNumber,
      );
      await DatabaseHelper.instance.closeTestDatabase();

      // --- Back on BRANCH A: Apply ACK ---
      await DatabaseHelper.instance.openTestDatabase(path: branchAPath, deleteIfExists: false);
      final ackData = TransferPacketService.decodeAndVerifyTransferAckPacket(ackPacketStr);
      final updatedOut = await DatabaseHelper.instance.applyTransferAckPacket(
        ackData,
        userId: 1,
        userName: 'Admin Pusat',
      );

      expect(updatedOut.ackApplied, isTrue);
      expect(updatedOut.status, TransferStatuses.partialReceived);
      expect(updatedOut.receivedByName, 'Kepala Cabang Timur');
      expect(updatedOut.items[1].qtyReceivedGood, 7.0);
      expect(updatedOut.items[1].qtyDamaged, 2.0);
      expect(updatedOut.items[1].qtyMissing, 1.0);

      // Void after ACK MUST be blocked
      await expectLater(
        () => DatabaseHelper.instance.voidStockTransfer(
          updatedOut.id!,
          userId: 1,
          userName: 'Admin Pusat',
          reason: 'Coba void setelah ACK',
        ),
        throwsStateError,
      );

      // Re-open Branch B & test voidStockTransfer on transfer_in reverses BOTH sellable + damaged & allows re-receive!
      await DatabaseHelper.instance.closeTestDatabase();
      await DatabaseHelper.instance.openTestDatabase(path: branchBPath, deleteIfExists: false);
      await DatabaseHelper.instance.voidStockTransfer(
        receivedB.id!,
        userId: 2,
        userName: 'Admin Cabang',
        reason: 'Salah scan paket',
      );
      expect((await _getProductById(prodIdB1))!.stock, 4);
      expect((await _getProductByCode('SKU-NEW-B'))!.stock, 0);
      expect((await _getProductByCode('SKU-NEW-B'))!.damagedStock, 0);

      // Partial unique index allows re-receiving after void
      final reReceived = await DatabaseHelper.instance.receiveBranchTransferFromPacket(
        packet: decodedPacket,
        receivedItems: [
          decodedPacket.items[0].copyWith(qtyReceivedGood: 2.0),
          decodedPacket.items[1].copyWith(qtyReceivedGood: 10.0),
        ],
        userId: 2,
        userName: 'Kepala Cabang Timur',
      );
      expect(reReceived.status, TransferStatuses.received);
      expect((await _getProductById(prodIdB1))!.stock, 28);
      expect((await _getProductByCode('SKU-NEW-B'))!.stock, 10);
    });

    test('Void transfer_out (before ACK) & Pemakaian Internal (internal_out) with void reversal', () async {
      await DatabaseHelper.instance.openTestDatabase();
      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-INT',
          name: 'Baterai AA',
          baseUnit: 'Pcs',
          costPrice: 3000,
          sellingPrice: 6000,
          stock: 20,
        ),
      );

      // Send then Void before ACK
      final sent = await DatabaseHelper.instance.sendBranchTransfer(
        targetBranchName: 'Cabang Uji',
        items: [
          StockTransferItemModel(
            productId: prodId,
            productName: 'Baterai AA',
            unitName: 'Pcs',
            conversionFactor: 1.0,
            qtySent: 5,
          ),
        ],
        userId: 1,
        userName: 'Admin',
      );
      expect((await _getProductById(prodId))!.stock, 15);

      await DatabaseHelper.instance.voidStockTransfer(
        sent.id!,
        userId: 1,
        userName: 'Admin',
        reason: 'Cabang membatalkan pesanan',
      );
      expect((await _getProductById(prodId))!.stock, 20);

      // Internal usage deducts stock & void restores
      final internalDoc = await DatabaseHelper.instance.recordInternalStockUsage(
        usedByName: 'Teknisi Budi',
        note: 'Tes remote TV display',
        items: [
          StockTransferItemModel(
            productId: prodId,
            productName: 'Baterai AA',
            unitName: 'Pcs',
            conversionFactor: 1.0,
            qtySent: 4,
          ),
        ],
        userId: 1,
        userName: 'Admin',
      );
      expect(internalDoc.transferType, TransferTypes.internalOut);
      expect((await _getProductById(prodId))!.stock, 16);

      final movs = await DatabaseHelper.instance.getInventoryMovements(productId: prodId);
      expect(movs.any((m) => m.movementType == MovementTypes.internalOut && m.qtyDelta == -4), isTrue);

      await DatabaseHelper.instance.voidStockTransfer(
        internalDoc.id!,
        userId: 1,
        userName: 'Admin',
        reason: 'Salah catat pemakaian',
      );
      expect((await _getProductById(prodId))!.stock, 20);
    });
  });

  group('Surat Jalan Nota POS (No Double Stock Deduction) & Legacy v9 -> v10 Migration', () {
    test('Link Surat Jalan via scanned TRX|INV-... barcode without deducting stock + locking + void + summary + PDF/ESC-P', () async {
      await DatabaseHelper.instance.openTestDatabase();
      await DatabaseHelper.instance.insertAttendance(
        AttendanceModel(
          employeeId: 1,
          employeeName: 'Kasir 1',
          timestamp: DateTime.now(),
          type: 'masuk',
          status: 'tepat_waktu',
          challengeCode: 'SJ-1',
          validationHash: 'H-SJ-1',
          photoPath: '',
          isLivenessPassed: true,
        ),
      );
      final shiftId = await DatabaseHelper.instance.openShift(
        ShiftModel(cashierId: 1, cashierName: 'Kasir 1', startTime: DateTime.now(), startingCash: 100000),
      );
      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'SKU-SJ',
          name: 'Kulkas 2 Pintu',
          baseUnit: 'Unit',
          costPrice: 2500000,
          sellingPrice: 3200000,
          stock: 10,
        ),
      );

      final trxId = await DatabaseHelper.instance.insertTransaction(
        TransactionModel(
          invoiceNumber: 'INV-SJ-001',
          date: DateTime.now(),
          cashierId: 1,
          cashierName: 'Kasir 1',
          shiftId: shiftId,
          customerName: 'Ibu Ratna',
          customerPhone: '081999888777',
          subtotal: 6400000,
          grandTotal: 6400000,
          paymentMethod: 'tunai',
          amountPaid: 6400000,
          items: [
            TransactionItemModel(
              productId: prodId,
              productCode: 'SKU-SJ',
              productName: 'Kulkas 2 Pintu',
              unitName: 'Unit',
              conversionFactor: 1,
              qty: 2,
              unitPrice: 3200000,
              subtotal: 6400000,
              costPrice: 2500000,
            ),
          ],
        ),
      );
      expect((await _getProductById(prodId))!.stock, 8);

      // Scan POS receipt barcode
      final invoice = TransferPacketService.parsePosReceiptBarcode('TRX|INV-SJ-001|6400000');
      final scannedTrx = await DatabaseHelper.instance.getTransactionByInvoice(invoice);
      expect(scannedTrx, isNotNull);
      expect(scannedTrx!.id, trxId);

      final sjId = await DatabaseHelper.instance.insertWarehouseDoc(
        WarehouseDocModel(
          docNumber: 'SJ-001',
          docType: 'surat_jalan',
          date: DateTime.now(),
          recipientName: scannedTrx.customerName,
          recipientAddress: 'Jl. Melati No. 10',
          recipientPhone: scannedTrx.customerPhone,
          driverOrPickerName: 'Kurir A',
          status: 'draft',
          transactionId: scannedTrx.id,
          invoiceNumber: scannedTrx.invoiceNumber,
          itemsJson: jsonEncode([
            for (final it in scannedTrx.items)
              WarehouseDocItem(
                productId: it.productId,
                name: it.productName,
                qty: it.qty,
                unit: it.unitName,
              ).toMap(),
          ]),
        ),
      );

      // Stock MUST remain 8 (no double deduction)
      expect((await _getProductById(prodId))!.stock, 8);

      // Duplicate doc number blocked
      await expectLater(
        () => DatabaseHelper.instance.insertWarehouseDoc(
          WarehouseDocModel(
            docNumber: 'SJ-001',
            docType: 'surat_jalan',
            date: DateTime.now(),
            recipientName: 'Duplikat',
            itemsJson: '[]',
          ),
        ),
        throwsStateError,
      );

      // Transition to selesai locks updates
      await DatabaseHelper.instance.updateWarehouseDocStatus(sjId, 'dikirim');
      await DatabaseHelper.instance.updateWarehouseDocStatus(sjId, 'selesai');
      expect((await _getProductById(prodId))!.stock, 8);

      final docsAfter = await DatabaseHelper.instance.getWarehouseDocs();
      final savedSj = docsAfter.firstWhere((d) => d.id == sjId);
      expect(savedSj.isLocked, isTrue);
      expect(savedSj.completedAt, isNotNull);

      await expectLater(
        () => DatabaseHelper.instance.updateWarehouseDoc(savedSj),
        throwsStateError,
      );

      await DatabaseHelper.instance.voidWarehouseDoc(
        sjId,
        userId: 1,
        userName: 'Admin',
        reason: 'Ganti dokumen alamat baru',
      );
      expect((await _getProductById(prodId))!.stock, 8);

      // Analytics period summary + Printing payload bytes
      final analytics = await DatabaseHelper.instance.getBusinessAnalyticsReport(
        DateTime.now().subtract(const Duration(days: 1)),
        DateTime.now().add(const Duration(days: 1)),
      );
      expect(analytics.containsKey('transfers'), isTrue);

      final transferForPrint = StockTransferModel(
        id: 99,
        transferUuid: 'uuid-print-99',
        docNumber: 'TRF-PRINT-99',
        transferType: TransferTypes.transferOut,
        sourceBranchName: 'Toko Pusat',
        targetBranchName: 'Cabang Barat',
        items: [
          StockTransferItemModel(
            productName: 'Kulkas',
            productSku: 'SKU-SJ',
            unitName: 'Unit',
            qtySent: 1,
          ),
        ],
      );
      final pdfBytes = await DocumentService.buildStockTransferPdfBytes(
        transfer: transferForPrint,
        storeName: 'Toko Pusat',
        storeAddress: 'Jl. Raya',
        storePhone: '08111',
        qrPacketData: TransferPacketService.encodeTransferOutPacket(transferForPrint),
      );
      expect(String.fromCharCodes(pdfBytes.take(4)), '%PDF');

      final escBytes = EscPGenerator.buildStockTransfer(
        transfer: transferForPrint,
        storeName: 'Toko Pusat',
        storeAddress: 'Jl. Raya',
        storePhone: '08111',
      );
      expect(latin1.decode(escBytes), contains('TRF-PRINT-99'));
    });

    test('Legacy v9 -> v10 DB upgrade preserves warehouse_docs and creates stock transfer tables', () async {
      await DatabaseHelper.instance.closeTestDatabase();
      final dbDir = await databaseFactoryFfi.getDatabasesPath();
      final legacyPath = '$dbDir/legacy_v9_warehouse_upgrade.db';
      final f = File(legacyPath);
      if (await f.exists()) await f.delete();

      final dbV9 = await openDatabase(
        legacyPath,
        version: 9,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE warehouse_docs (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              doc_number TEXT UNIQUE NOT NULL,
              doc_type TEXT NOT NULL,
              date TEXT NOT NULL,
              delivery_date TEXT,
              recipient_name TEXT NOT NULL,
              recipient_address TEXT DEFAULT '',
              recipient_phone TEXT DEFAULT '',
              driver_or_picker_name TEXT DEFAULT '',
              vehicle_number TEXT DEFAULT '',
              note TEXT DEFAULT '',
              status TEXT DEFAULT 'selesai',
              items_json TEXT DEFAULT '[]'
            )
          ''');
          await db.insert('warehouse_docs', {
            'doc_number': 'LEGACY-SAG-001',
            'doc_type': 'surat_ambil_barang',
            'date': '2026-10-15T10:00:00',
            'recipient_name': 'Gudang Lama',
            'status': 'selesai',
            'items_json': '[]',
          });
        },
      );
      await dbV9.close();

      final upgraded = await DatabaseHelper.instance.openTestDatabase(
        path: legacyPath,
        deleteIfExists: false,
      );
      expect(await upgraded.getVersion(), DatabaseHelper.dbVersion);

      final legacyDocs = await DatabaseHelper.instance.getWarehouseDocs();
      expect(legacyDocs.any((d) => d.docNumber == 'LEGACY-SAG-001'), isTrue);

      final transferTables = await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('store_branches', 'stock_transfers', 'stock_transfer_items')",
      );
      expect(transferTables.length, 3);
    });
  });

  group('Responsive UI & RBAC Widget Tests', () {
    for (final size in [const Size(360, 640), const Size(1280, 800)]) {
      testWidgets('WarehouseDocsScreen renders without overflow on ${size.width}x${size.height}',
          (tester) async {
        await tester.runAsync(() async {
          await DatabaseHelper.instance.openTestDatabase();
        });

        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final adminUser = UserModel(
          id: 1,
          name: 'Admin QA',
          username: 'admin',
          pin: '1234',
          role: AppRoles.admin,
        );

        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>(
                create: (_) => _TestAuthProvider(adminUser),
              ),
              ChangeNotifierProvider<SettingsProvider>(
                create: (_) => _TestSettingsProvider(),
              ),
              ChangeNotifierProvider<ProductProvider>(
                create: (_) => ProductProvider(),
              ),
              ChangeNotifierProvider<CustomerProvider>(
                create: (_) => CustomerProvider(),
              ),
              ChangeNotifierProvider<PrinterProvider>(
                create: (_) => PrinterProvider(),
              ),
            ],
            child: const MaterialApp(
              home: WarehouseDocsScreen(),
            ),
          ),
        );

        await tester.pump();
        await tester.runAsync(() async {
          await Future.delayed(const Duration(milliseconds: 120));
        });
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Kirim Cabang'), findsOneWidget);
        expect(find.text('Terima Cabang'), findsOneWidget);
        expect(find.text('Surat Jalan Nota'), findsOneWidget);
        expect(find.text('Pakai Internal'), findsOneWidget);
      });
    }

    testWidgets('Cashier RBAC opens Surat Jalan Nota tab & locks Kirim Cabang tab', (tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.instance.openTestDatabase();
      });

      final cashierUser = UserModel(
        id: 2,
        name: 'Kasir QA',
        username: 'kasir',
        pin: '1111',
        role: AppRoles.cashier,
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>(
              create: (_) => _TestAuthProvider(cashierUser),
            ),
            ChangeNotifierProvider<SettingsProvider>(
              create: (_) => _TestSettingsProvider(),
            ),
            ChangeNotifierProvider<ProductProvider>(
              create: (_) => ProductProvider(),
            ),
            ChangeNotifierProvider<CustomerProvider>(
              create: (_) => CustomerProvider(),
            ),
            ChangeNotifierProvider<PrinterProvider>(
              create: (_) => PrinterProvider(),
            ),
          ],
          child: const MaterialApp(
            home: WarehouseDocsScreen(),
          ),
        ),
      );

      await tester.pump();
      await tester.runAsync(() async {
        await Future.delayed(const Duration(milliseconds: 120));
      });
      await tester.pumpAndSettle();

      // Default tab for Cashier (accessPos only) is Surat Jalan Nota
      expect(find.text('Scan Barcode Nota POS'), findsOneWidget);

      // Tap Kirim Cabang tab -> must show permission guard instead of transfer form
      await tester.tap(find.text('Kirim Cabang'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Akses Terbatas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
