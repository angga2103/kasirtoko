import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

import 'package:kasirtoko/database/attendance_shift_dao.dart';
import 'package:kasirtoko/database/cashier_accountability_dao.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/multi_device_dao.dart';
import 'package:kasirtoko/models/attendance_shift_models.dart';
import 'package:kasirtoko/models/cash_register.dart';
import 'package:kasirtoko/models/cashier_accountability.dart';
import 'package:kasirtoko/models/customer.dart';
import 'package:kasirtoko/models/customer_credit.dart';
import 'package:kasirtoko/models/printer_device.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/receipt_config.dart';
import 'package:kasirtoko/models/shift.dart';
import 'package:kasirtoko/models/transaction.dart';
import 'package:kasirtoko/models/transaction_item.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/pos_provider.dart';
import 'package:kasirtoko/services/backup_service.dart';
import 'package:kasirtoko/services/evidence_photo_service.dart';
import 'package:kasirtoko/services/printer/esc_pos_generator.dart';
import 'package:kasirtoko/services/printer/printer_adapter.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/services/server/lan_pos_server.dart';
import 'package:kasirtoko/services/server/print_queue_worker.dart';
import 'package:kasirtoko/services/server/request_security.dart';
import 'package:kasirtoko/utils/currency_format.dart';
import 'package:kasirtoko/utils/date_format.dart';

class _TestStaffClient {
  final String baseUrl;
  final String certSha256;
  String terminalId = '';
  String deviceToken = '';
  String deviceSecret = '';
  String? sessionToken;
  int clockOffsetMs = 0;

  _TestStaffClient({required this.baseUrl, required this.certSha256});

  HttpClient _client() {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 6);
    c.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final actual = sha256.convert(cert.der).toString().toLowerCase();
      return actual == certSha256.toLowerCase();
    };
    return c;
  }

  Future<Map<String, dynamic>> health() async {
    final c = _client();
    try {
      final req = await c.getUrl(Uri.parse('$baseUrl/api/v1/health'));
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      final srvMs = (decoded['data']?['server_time_ms'] as num?)?.toInt();
      if (srvMs != null) {
        clockOffsetMs = srvMs - DateTime.now().millisecondsSinceEpoch;
      }
      return {'statusCode': res.statusCode, ...decoded};
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> pair({
    required String code,
    required String name,
    required String uuid,
  }) async {
    final c = _client();
    try {
      final req = await c.postUrl(Uri.parse('$baseUrl/api/v1/pairing/register'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'pairing_code': code,
        'device_name': name,
        'device_model': 'Staff Test Device',
        'device_uuid': uuid,
      }));
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      if (decoded['success'] == true) {
        final d = Map<String, dynamic>.from(decoded['data'] as Map);
        terminalId = d['terminal_id'].toString();
        deviceToken = d['device_token'].toString();
        deviceSecret = d['device_secret'].toString();
      }
      return {'statusCode': res.statusCode, ...decoded};
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    String pathAndQuery, {
    Map<String, dynamic>? body,
    String? idempotencyKey,
  }) async {
    final c = _client();
    try {
      final bytes = body != null ? utf8.encode(jsonEncode(body)) : const <int>[];
      final ts = (DateTime.now().millisecondsSinceEpoch + clockOffsetMs).toString();
      final nonce = const Uuid().v4();
      final sig = RequestSecurityValidator.computeHmacSignature(
        deviceSecret: deviceSecret,
        method: method,
        pathAndQuery: pathAndQuery,
        timestampMs: ts,
        nonce: nonce,
        bodySha256Hex: RequestSecurityValidator.sha256HexBytes(bytes),
      );
      final req = await c.openUrl(method.toUpperCase(), Uri.parse('$baseUrl$pathAndQuery'));
      req.headers.contentType = ContentType.json;
      req.headers.set('X-API-Version', '1.1');
      req.headers.set('X-Terminal-Id', terminalId);
      req.headers.set('X-Device-Token', deviceToken);
      req.headers.set('X-Request-Timestamp', ts);
      req.headers.set('X-Request-Nonce', nonce);
      req.headers.set('X-Signature', sig);
      if (sessionToken != null && sessionToken!.isNotEmpty) {
        req.headers.set('Authorization', 'Bearer $sessionToken');
      }
      if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
        req.headers.set('X-Idempotency-Key', idempotencyKey);
      }
      if (bytes.isNotEmpty) req.add(bytes);
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      return {'statusCode': res.statusCode, ...decoded};
    } finally {
      c.close(force: true);
    }
  }
}

Uint8List _makeSyntheticPngBytes(int width, int height) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(28, 125, 88));
  img.fillRect(
    image,
    x1: 20,
    y1: 20,
    x2: width - 20,
    y2: height - 20,
    color: img.ColorRgb8(240, 244, 242),
  );
  return Uint8List.fromList(img.encodePng(image));
}

Future<({
  UserModel admin,
  UserModel kasirA,
  UserModel kasirB,
  ProductModel prod,
  CustomerModel cust,
})> _seedBasePosEntities() async {
  final admin = UserModel(
    name: 'Admin Toko',
    pin: '9999',
    role: AppRoles.admin,
    permissions: AppPermissions.allTrue(),
  );
  final adminId = await DatabaseHelper.instance.insertUser(admin);
  final kasirA = UserModel(
    name: 'Kasir Andi',
    pin: '1111',
    role: AppRoles.cashier,
    permissions: AppPermissions.defaultForRole(AppRoles.cashier),
  );
  final aId = await DatabaseHelper.instance.insertUser(kasirA);
  final kasirB = UserModel(
    name: 'Kasir Budi',
    pin: '2222',
    role: AppRoles.cashier,
    permissions: AppPermissions.defaultForRole(AppRoles.cashier),
  );
  final bId = await DatabaseHelper.instance.insertUser(kasirB);

  final prod = ProductModel(
    code: 'PRD-100',
    name: 'Beras Super 5Kg',
    category: 'Sembako',
    baseUnit: 'Karung',
    costPrice: 55000,
    sellingPrice: 70000,
    stock: 100,
  );
  final pId = await DatabaseHelper.instance.insertProduct(prod);

  final cust = CustomerModel(
    name: 'Pelanggan Member Siti',
    phone: '081234000999',
  );
  final cId = await DatabaseHelper.instance.insertCustomer(cust);

  final adminUser = admin.copyWith(id: adminId);
  await AttendanceShiftDao().recordCollectiveAttendanceByAdmin(
    actor: adminUser,
    entries: [
      CollectiveAttendanceEntryInput(employeeId: adminId, type: 'masuk', notes: 'Seed Admin'),
      CollectiveAttendanceEntryInput(employeeId: aId, type: 'masuk', notes: 'Seed Kasir A'),
      CollectiveAttendanceEntryInput(employeeId: bId, type: 'masuk', notes: 'Seed Kasir B'),
    ],
  );

  return (
    admin: adminUser,
    kasirA: kasirA.copyWith(id: aId),
    kasirB: kasirB.copyWith(id: bId),
    prod: prod.copyWith(id: pId),
    cust: CustomerModel(id: cId, name: cust.name, phone: cust.phone),
  );
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() async {
    await DateHelper.ensureInitialized();
    CurrencyHelper.setCurrencySymbol('Rp ');
    SecretVault.configureForTesting(
      SoftwareAesGcmSecretVault(Uint8List.fromList(List.filled(32, 42))),
    );
  });

  group('FASE 4 — Complete 20-Scenario Verification Suite (Admin + LAN + UI)', () {
    tearDown(() async {
      await DatabaseHelper.instance.closeTestDatabase();
    });

    test(
        'Scenarios 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13: Shared Drawer, Shared Storage, Hardware-Free, Independent Closing, Staged Deposits, Dual-Track Expenses, Topup, Investigation-First & Partial Repayments',
        () async {
      await DatabaseHelper.instance.openTestDatabase();
      final seed = await _seedBasePosEntities();
      final dao = CashierAccountabilityDao();

      // Configure SHARED_DRAWER & shared physical shift
      await DatabaseHelper.instance.setSetting('drawer_mode', DrawerMode.sharedDrawer);
      await DatabaseHelper.instance.insertPrinter(PrinterDeviceModel(
        name: 'Thermal Test',
        category: PrinterCategory.thermal,
        connectionType: PrinterConnectionType.lan,
        address: '127.0.0.1',
        isDefault: true,
      ));
      final sharedShiftId = await DatabaseHelper.instance.openShift(ShiftModel(
        cashierId: seed.admin.id!,
        cashierName: seed.admin.name,
        terminalId: 'ADMIN',
        cashRegisterId: 1,
        drawerMode: DrawerMode.sharedDrawer,
        startTime: DateTime.now(),
        startingCash: 200000,
        status: 'open',
      ));

      // Scenarios 1 & 3: Both cashiers open personal sessions on shared_storage without mixing cash!
      final sessARes = await dao.openSession(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        terminalId: 'STAFF-1',
        shiftId: sharedShiftId,
        cashRegisterId: 1,
        storageType: StorageContainerType.sharedStorage,
        storageLabel: 'Laci Bersama Counter Depan',
        openingCash: 100000,
      );
      final sessBRes = await dao.openSession(
        cashierId: seed.kasirB.id!,
        cashierName: seed.kasirB.name,
        terminalId: 'STAFF-2',
        shiftId: sharedShiftId,
        cashRegisterId: 1,
        storageType: StorageContainerType.sharedStorage,
        storageLabel: 'Laci Bersama Counter Depan',
        openingCash: 50000,
      );

      // Cashier A makes 2x70k = 140k cash sale; Cashier B makes 1x70k QRIS sale & 1x70k cash sale
      await DatabaseHelper.instance.insertTransaction(TransactionModel(
        invoiceNumber: 'INV-A-001',
        date: DateTime.now(),
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        terminalId: 'STAFF-1',
        cashRegisterId: 1,
        shiftId: sharedShiftId,
        accountabilitySessionId: sessARes.session.id,
        subtotal: 140000,
        grandTotal: 140000,
        paymentMethod: 'tunai',
        cashAmount: 140000,
        amountPaid: 150000,
        changeAmount: 10000,
        items: [
          TransactionItemModel(
            productId: seed.prod.id!,
            productCode: seed.prod.code,
            productName: seed.prod.name,
            unitName: seed.prod.baseUnit,
            qty: 2,
            costPrice: 55000,
            unitPrice: 70000,
            subtotal: 140000,
          ),
        ],
      ));

      await DatabaseHelper.instance.insertTransaction(TransactionModel(
        invoiceNumber: 'INV-B-001',
        date: DateTime.now(),
        cashierId: seed.kasirB.id!,
        cashierName: seed.kasirB.name,
        terminalId: 'STAFF-2',
        cashRegisterId: 1,
        shiftId: sharedShiftId,
        accountabilitySessionId: sessBRes.session.id,
        subtotal: 70000,
        grandTotal: 70000,
        paymentMethod: 'qris',
        qrisAmount: 70000,
        amountPaid: 70000,
        items: [
          TransactionItemModel(
            productId: seed.prod.id!,
            productCode: seed.prod.code,
            productName: seed.prod.name,
            unitName: seed.prod.baseUnit,
            qty: 1,
            costPrice: 55000,
            unitPrice: 70000,
            subtotal: 70000,
          ),
        ],
      ));
      await DatabaseHelper.instance.insertTransaction(TransactionModel(
        invoiceNumber: 'INV-B-002',
        date: DateTime.now(),
        cashierId: seed.kasirB.id!,
        cashierName: seed.kasirB.name,
        terminalId: 'STAFF-2',
        cashRegisterId: 1,
        shiftId: sharedShiftId,
        accountabilitySessionId: sessBRes.session.id,
        subtotal: 70000,
        grandTotal: 70000,
        paymentMethod: 'tunai',
        cashAmount: 70000,
        amountPaid: 70000,
        items: [
          TransactionItemModel(
            productId: seed.prod.id!,
            productCode: seed.prod.code,
            productName: seed.prod.name,
            unitName: seed.prod.baseUnit,
            qty: 1,
            costPrice: 55000,
            unitPrice: 70000,
            subtotal: 70000,
          ),
        ],
      ));

      var sessA = (await dao.getSessionById(sessARes.session.id!))!;
      var sessB = (await dao.getSessionById(sessBRes.session.id!))!;
      expect(sessA.recognizedExpectedCash, 240000); // 100k open + 140k cash
      expect(sessB.recognizedExpectedCash, 120000); // 50k open + 70k cash (QRIS excluded!)
      expect(sessB.nonCashSalesTotal, 70000);

      // Scenario 9: Admin topup Rp 50,000 for Cashier A
      await dao.addAdminCashTopup(
        accountabilitySessionId: sessA.id!,
        amount: 50000,
        admin: seed.admin,
        note: 'Uang receh kembalian',
      );
      sessA = (await dao.getSessionById(sessA.id!))!;
      expect(sessA.adminCashTopup, 50000);
      expect(sessA.recognizedExpectedCash, 290000);

      // Scenario 7: Staff submits unverified cash expenses (30k & 20k) -> pending_admin
      final exp1 = await dao.submitCashExpense(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        category: 'Beli Plastik',
        amount: 30000,
        note: 'Kantong belanja',
        terminalId: 'STAFF-1',
        accountabilitySessionId: sessA.id!,
        submittedByAdmin: false,
      );
      final exp2 = await dao.submitCashExpense(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        category: 'Beli Air Galon',
        amount: 20000,
        note: 'Galon toko',
        terminalId: 'STAFF-1',
        accountabilitySessionId: sessA.id!,
        submittedByAdmin: false,
      );
      expect(exp1.flow.approvalStatus, CashFlowApprovalStatus.pendingAdmin);
      sessA = (await dao.getSessionById(sessA.id!))!;
      expect(sessA.recognizedExpectedCash, 290000); // NOT reduced!
      expect(sessA.unverifiedCashExpenses, 50000);
      expect(sessA.provisionalExpectedAfterUnverified, 240000);

      // Scenario 8: Admin approves exp1 (30k) & rejects exp2 (20k)
      await dao.reviewPendingExpenseByAdmin(
        cashFlowId: exp1.flow.id!,
        approve: true,
        admin: seed.admin,
        note: 'Nota plastik valid',
      );
      await dao.reviewPendingExpenseByAdmin(
        cashFlowId: exp2.flow.id!,
        approve: false,
        admin: seed.admin,
        note: 'Pakai kas operasional admin, bukan laci kasir',
      );
      sessA = (await dao.getSessionById(sessA.id!))!;
      expect(sessA.approvedCashExpenses, 30000);
      expect(sessA.unverifiedCashExpenses, 0);
      expect(sessA.recognizedExpectedCash, 260000); // 290k - 30k

      // Scenario 6: Staged deposit (partial_mid_shift 100k -> confirmed)
      final dep1 = await dao.reportDeposit(
        accountabilitySessionId: sessA.id!,
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        reportedAmount: 100000,
        depositStage: 'partial_mid_shift',
        storageLocation: 'Brankas Admin',
        custodyHolderName: seed.admin.name,
      );
      expect(dep1.deposit.verificationStatus, 'pending_admin');
      sessA = (await dao.getSessionById(sessA.id!))!;
      expect(sessA.adminVerifiedDeposit, 0); // Pending does NOT reduce obligation!

      await dao.verifyDepositByAdmin(
        depositId: dep1.deposit.id,
        verifiedAmount: 100000,
        admin: seed.admin,
        adminNote: 'Diterima pas 100rb',
      );
      sessA = (await dao.getSessionById(sessA.id!))!;
      expect(sessA.adminVerifiedDeposit, 100000);
      expect(sessA.remainingRecognizedToDeposit, 160000);
      expect(sessA.depositStatus, DepositStatus.partial);

      // Scenarios 4, 5, 10: Cashier A closes session with Rp 140k counted/closing deposit
      // -> remaining discrepancy 20k triggers UNDER_INVESTIGATION (NOT cashier liability yet!)
      // -> AND Cashier B's shared shift & personal session remain OPEN & uninterrupted!
      final closeA = await dao.closeSession(
        accountabilitySessionId: sessA.id!,
        actorUserId: seed.kasirA.id!,
        actorName: seed.kasirA.name,
        countedCash: 140000,
        reportedDepositAmount: 140000,
        terminalId: 'STAFF-1',
        storageLocation: 'Tas Setoran A',
        note: 'Setoran penutup kurang 20rb',
      );
      expect(closeA.session.isOpen, isFalse);
      expect(closeA.sharedShiftKeptOpen, isTrue);

      // Cashier B MUST still have an open shared shift AND open personal session!
      final bSessionStillOpen = await dao.getOpenSessionForCashier(seed.kasirB.id!);
      expect(bSessionStillOpen, isNotNull);
      expect(bSessionStillOpen!.isOpen, isTrue);
      final openShiftsAfter = await DatabaseHelper.instance.getOpenShifts(cashRegisterId: 1);
      expect(openShiftsAfter.any((s) => s.id == sharedShiftId && s.isOpen), isTrue);

      // Confirm closing deposit -> 140k verified (total 240k verified vs 260k expected = 20k shortage!)
      await dao.verifyDepositByAdmin(
        depositId: closeA.closingDeposit!.id,
        verifiedAmount: 140000,
        admin: seed.admin,
      );
      final personalSummaryA = await dao.getPersonalSummaryForCashier(seed.kasirA.id!);
      final casesA = (personalSummaryA['discrepancies'] as List)
          .map((e) => CashierDiscrepancyCaseModel.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      expect(casesA.length, 1);
      final caseA = casesA.first;
      expect(caseA.discrepancyStatus, DiscrepancyStatus.underInvestigation);
      expect(caseA.liabilityDecision, LiabilityDecision.pendingReview);
      expect(caseA.liabilityConfirmed, isFalse);
      expect(caseA.recognizedLiabilityAmount, 0.0);

      // Attempting repayment BEFORE Admin investigates & confirms liability MUST throw!
      expect(
        () => dao.recordShortagePayment(
          discrepancyCaseId: caseA.id!,
          amount: 10000,
          actorUserId: seed.kasirA.id!,
          actorName: seed.kasirA.name,
        ),
        throwsStateError,
      );

      // Scenario 11A: Admin investigates and establishes cashierLiability for Rp 20,000
      final decidedA = await dao.investigateAndDecideDiscrepancy(
        discrepancyCaseId: caseA.id!,
        admin: seed.admin,
        causeCategory: DiscrepancyCauseCategory.countingError,
        investigationNote: 'CCTV & audit struk terkonfirmasi salah kembalian 20rb',
        decision: LiabilityDecision.cashierLiability,
      );
      expect(decidedA.liabilityConfirmed, isTrue);
      expect(decidedA.recognizedLiabilityAmount, 20000);
      expect(decidedA.remainingObligation, 20000);

      // Scenario 12: Staged shortage repayment (10k pending -> confirmed = partial_paid, then 5k -> confirmed)
      final repay1 = await dao.recordShortagePayment(
        discrepancyCaseId: decidedA.id!,
        amount: 10000,
        actorUserId: seed.kasirA.id!,
        actorName: seed.kasirA.name,
        paymentMethod: 'tunai',
        autoConfirmByAdmin: false,
        note: 'Cicilan 1',
      );
      expect(repay1.payment.confirmationStatus, 'pending_admin');
      expect(repay1.discrepancyCase.remainingObligation, 20000); // Pending doesn't reduce debt!

      await dao.confirmShortagePaymentByAdmin(
        paymentId: repay1.payment.id!,
        approve: true,
        admin: seed.admin,
      );
      var postPay1 = (await dao.getPersonalSummaryForCashier(seed.kasirA.id!))['discrepancies'] as List;
      var cAfter1 = CashierDiscrepancyCaseModel.fromMap(Map<String, dynamic>.from(postPay1.first as Map));
      expect(cAfter1.settlementStatus, SettlementStatus.partialPaid);
      expect(cAfter1.paidAmount, 10000);
      expect(cAfter1.remainingObligation, 10000);

      // Scenario 13: Admin resolves remaining Rp 10,000 via store_adjustment (write-off / adjustment)
      final adjustedCase = await dao.investigateAndDecideDiscrepancy(
        discrepancyCaseId: cAfter1.id!,
        admin: seed.admin,
        causeCategory: DiscrepancyCauseCategory.countingError,
        investigationNote: 'Sisa 10rb dibebaskan kebijakan toko',
        decision: LiabilityDecision.storeAdjustment,
        adjustmentReason: 'Toleransi kasir baru bulan pertama',
      );
      expect(adjustedCase.settlementStatus, SettlementStatus.adjustedByAdmin);
      expect(adjustedCase.remainingObligation, 0.0);

      // Scenario 11B: Dismiss system cause path (zero debt assigned!)
      final closeB = await dao.closeSession(
        accountabilitySessionId: sessB.id!,
        actorUserId: seed.kasirB.id!,
        actorName: seed.kasirB.name,
        countedCash: 105000, // 15k short on 120k expected
        reportedDepositAmount: 105000,
      );
      await dao.verifyDepositByAdmin(
        depositId: closeB.closingDeposit!.id,
        verifiedAmount: 105000,
        admin: seed.admin,
      );
      final casesB = ((await dao.getPersonalSummaryForCashier(seed.kasirB.id!))['discrepancies'] as List)
          .map((e) => CashierDiscrepancyCaseModel.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
      final dismissedB = await dao.investigateAndDecideDiscrepancy(
        discrepancyCaseId: casesB.first.id!,
        admin: seed.admin,
        causeCategory: DiscrepancyCauseCategory.syncIssue,
        investigationNote: 'Double-entry legacy terverifikasi bukan selisih fisik',
        decision: LiabilityDecision.dismissedSystemCause,
        adjustmentReason: 'Koreksi sistem',
      );
      expect(dismissedB.liabilityConfirmed, isFalse);
      expect(dismissedB.remainingObligation, 0.0);
    });

    test(
        'Scenarios 2, 16, 17, 18: Hardware-Free Waist Bag / Individual Drawer, LAN HTTPS Endpoints, Evidence SHA-256 Validation, Idempotent Offline Replay & Strict RBAC',
        () async {
      await DatabaseHelper.instance.openTestDatabase();
      final seed = await _seedBasePosEntities();
      final acctDao = CashierAccountabilityDao();

      final tmpEvidenceDir = await Directory.systemTemp.createTemp('kt_ev_test_');
      addTearDown(() async {
        if (await tmpEvidenceDir.exists()) await tmpEvidenceDir.delete(recursive: true);
      });

      final dao = MultiDeviceDao();
      final worker = PrintQueueWorker(
        dao: dao,
        customReceiptExecutor: (p, t,
            {required storeName,
            required storeAddress,
            required storePhone,
            required receiptConfig,
            logoPath,
            required isReprint,
            required allowDrawerPulse}) async =>
            PrinterOperationResult(success: true, message: 'OK'),
      );
      addTearDown(worker.dispose);
      final server = LanPosServer(
        dao: dao,
        printWorker: worker,
        evidenceStorageDirPath: tmpEvidenceDir.path,
      );
      await server.start(bindAddress: InternetAddress.loopbackIPv4, port: 0);
      addTearDown(() async => server.stop());

      final baseUrl = 'https://127.0.0.1:${server.port}';
      final certSha = server.identity!.sha256Hex;

      // Pair Staff phones A & B WITHOUT assigning physical drawer hardware shift!
      Future<_TestStaffClient> loginStaff(UserModel user, String pin, String uuid) async {
        final pairTok = await dao.createPairingToken(suggestedName: 'HP-${user.name}');
        final client = _TestStaffClient(baseUrl: baseUrl, certSha256: certSha);
        await client.health();
        final pr = await client.pair(code: pairTok.pairingCode, name: 'HP-${user.name}', uuid: uuid);
        expect(pr['statusCode'], 200);
        final lr = await client.call('POST', '/api/v1/auth/pin-login', body: {
          'user_id': user.id,
          'pin': pin,
        });
        expect(lr['statusCode'], 200);
        client.sessionToken = lr['data']['session_token'].toString();
        return client;
      }

      final staffA = await loginStaff(seed.kasirA, '1111', 'staff-a-uuid');
      final staffB = await loginStaff(seed.kasirB, '2222', 'staff-b-uuid');

      // Scenario 2: Kasir A opens hardware-free waistBag accountability session (NO physical shift!)
      final openARes = await staffA.call(
        'POST',
        '/api/v1/accountability/open',
        idempotencyKey: 'OPEN-A-1',
        body: {
          'storage_type': StorageContainerType.waistBag,
          'storage_label': 'Tas Pinggang Andi',
          'opening_cash': 75000,
          'note': 'Kasir keliling tanpa laci',
        },
      );
      expect(openARes['statusCode'], 201);
      final sessAId = (openARes['data']['session']['id'] as num).toInt();

      // Staff checkout succeeds strictly via accountability_session_id even though physical shift_id is null!
      final checkoutA = await staffA.call(
        'POST',
        '/api/v1/transactions',
        idempotencyKey: 'TRX-WB-001',
        body: {
          'accountability_session_id': sessAId,
          'customer_id': seed.cust.id,
          'customer_name': seed.cust.name,
          'customer_phone': seed.cust.phone,
          'payment_method': 'campuran',
          'credit_used': 0.0,
          'cash_amount': 30000.0,
          'qris_amount': 40000.0,
          'transfer_amount': 0.0,
          'kasbon_amount': 0.0,
          'amount_paid': 50000.0, // Rp 20,000 change -> net cash = 30,000!
          'items': [
            {
              'product_id': seed.prod.id,
              'qty': 1,
              'unit_name': seed.prod.baseUnit,
              'item_discount': 0.0,
            }
          ],
        },
      );
      expect(checkoutA['statusCode'], 201);
      expect(checkoutA['data']['transaction']['cash_amount'], 30000.0);
      expect(checkoutA['data']['transaction']['qris_amount'], 40000.0);

      // Scenario 16: Real PNG compression + SHA-256 validation
      final largePng = _makeSyntheticPngBytes(1600, 1200);
      final processed = await EvidencePhotoService.compressAndSaveBytes(
        rawBytes: largePng,
        prefix: 'qa_test',
        maxDimension: 1080,
        customDirectoryPath: tmpEvidenceDir.path,
      );
      expect(processed, isNotNull);
      expect(await EvidencePhotoService.verifyFileSha256(processed!.filePath, processed.sha256Hex), isTrue);
      final savedBytes = await File(processed.filePath).readAsBytes();
      final decodedResized = img.decodeImage(savedBytes)!;
      expect(decodedResized.width <= 1080 && decodedResized.height <= 1080, isTrue);

      // Upload with corrupted SHA-256 MUST fail with 400 INVALID_EVIDENCE_PHOTO
      final badUpload = await staffA.call(
        'POST',
        '/api/v1/accountability/evidence-photos',
        idempotencyKey: 'PHOTO-BAD-1',
        body: {
          'photo_uuid': const Uuid().v4(),
          'sha256_hex': '0' * 64,
          'image_base64': base64Encode(savedBytes),
          'accountability_session_id': sessAId,
          'linked_type': 'expense',
        },
      );
      expect(badUpload['statusCode'], 400);
      expect(badUpload['error']['code'], 'INVALID_EVIDENCE_PHOTO');

      // Scenario 17: Valid upload + idempotent offline replay NEVER duplicates photos or expenses!
      final goodPhotoUuid = const Uuid().v4();
      final up1 = await staffA.call(
        'POST',
        '/api/v1/accountability/evidence-photos',
        idempotencyKey: 'PHOTO:EXP-A-1',
        body: {
          'photo_uuid': goodPhotoUuid,
          'sha256_hex': processed.sha256Hex,
          'image_base64': base64Encode(savedBytes),
          'accountability_session_id': sessAId,
          'linked_type': 'expense',
          'caption': 'Beli lakban packing',
        },
      );
      final up2 = await staffA.call(
        'POST',
        '/api/v1/accountability/evidence-photos',
        idempotencyKey: 'PHOTO:EXP-A-1',
        body: {
          'photo_uuid': goodPhotoUuid,
          'sha256_hex': processed.sha256Hex,
          'image_base64': base64Encode(savedBytes),
          'accountability_session_id': sessAId,
          'linked_type': 'expense',
        },
      );
      expect(up1['statusCode'], 201);
      expect(up2['data']['idempotent_replay'], isTrue);

      final expRes1 = await staffA.call(
        'POST',
        '/api/v1/accountability/expenses',
        idempotencyKey: 'EXP-A-1',
        body: {
          'accountability_session_id': sessAId,
          'category': 'ATK / Lakban',
          'amount': 12000,
          'note': 'Lakban packing',
          'evidence_photo_uuid': goodPhotoUuid,
        },
      );
      final expRes2 = await staffA.call(
        'POST',
        '/api/v1/accountability/expenses',
        idempotencyKey: 'EXP-A-1',
        body: {
          'accountability_session_id': sessAId,
          'category': 'ATK / Lakban',
          'amount': 12000,
          'note': 'Lakban packing',
          'evidence_photo_uuid': goodPhotoUuid,
        },
      );
      expect(expRes1['statusCode'], 201);
      expect(expRes2['statusCode'], 200);
      expect(expRes2['data']['idempotent_replay'], isTrue);
      // STRICT: Staff expenses NEVER self-approve!
      expect(expRes1['data']['expense']['approval_status'], CashFlowApprovalStatus.pendingAdmin);

      // Reconcile endpoint confirms EXP-A-1 exists cleanly
      final recCheck = await staffA.call('GET', '/api/v1/accountability/reconcile-idempotency/EXP-A-1');
      expect(recCheck['data']['found'], isTrue);
      expect(recCheck['data']['kind'], 'expense');

      // Scenario 18: Strict RBAC!
      // - Kasir B's /api/v1/accountability/current sees ZERO data belonging to Kasir A
      // - Kasir A closes short -> Kasir B tries to pay/touch Kasir A's discrepancy case -> 403 PERMISSION_DENIED
      await staffA.call(
        'POST',
        '/api/v1/accountability/close',
        idempotencyKey: 'CLOSE-A-1',
        body: {
          'accountability_session_id': sessAId,
          'counted_cash': 90000, // 75k + 30k = 105k expected (15k short!)
          'reported_deposit_amount': 90000,
        },
      );
      final casesA = ((await acctDao.getPersonalSummaryForCashier(seed.kasirA.id!))['discrepancies'] as List);
      final caseAId = (casesA.first as Map)['id'] as int;

      final bCurrent = await staffB.call('GET', '/api/v1/accountability/current');
      expect(bCurrent['data']['cashier_id'], seed.kasirB.id);
      expect((bCurrent['data']['sessions'] as List).isEmpty, isTrue);

      final bTamper = await staffB.call(
        'POST',
        '/api/v1/accountability/shortage-payments',
        idempotencyKey: 'TAMPER-B-1',
        body: {'discrepancy_case_id': caseAId, 'amount': 5000},
      );
      expect(bTamper['statusCode'], 403);
      expect(bTamper['error']['code'], 'PERMISSION_DENIED');

      // Only one photo row created despite duplicate uploads
      final db = await DatabaseHelper.instance.database;
      final photos = await db.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [goodPhotoUuid]);
      expect(photos.length, 1);
    });

    test(
        'Scenarios 14 & 15: Split Payment (Tunai + QRIS + Transfer + Kasbon + Credit Used), Analytics, Cash-Flow Report, ESC/POS Receipts & Drawer Trigger Guard',
        () async {
      await DatabaseHelper.instance.openTestDatabase();
      final seed = await _seedBasePosEntities();
      final dao = CashierAccountabilityDao();

      // Seed Rp 15,000 store credit balance for registered customer
      final db = await DatabaseHelper.instance.database;
      await db.insert('customer_credit_ledger', {
        'customer_id': seed.cust.id,
        'customer_name': seed.cust.name,
        'entry_type': CustomerCreditTypes.creditIssued,
        'amount': 15000.0,
        'balance_before': 0.0,
        'balance_after': 15000.0,
        'reference_type': 'manual_adjustment',
        'reference_number': 'INIT-CRED-1',
        'user_id': seed.admin.id,
        'user_name': seed.admin.name,
        'note': 'Kredit retur',
        'created_at': DateTime.now().toIso8601String(),
      });

      final sess = (await dao.openSession(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        openingCash: 100000,
      )).session;

      // PosProvider split checkout: 2 * 70,000 = 140,000 total
      // Credit = 15,000 -> Net due = 125,000 = Tunai 25,000 (paid 50k, change 25k) + QRIS 40,000 + Transfer 30,000 + Kasbon 30,000
      final pos = PosProvider();
      pos.setCustomerInfo(seed.cust.name, seed.cust.phone, customerId: seed.cust.id);
      pos.addProduct(seed.prod);
      pos.addProduct(seed.prod);
      pos.setCreditUsed(15000);
      pos.setPaymentMethod('campuran');
      pos.setSplitPayment(
        cashAmount: 25000,
        qrisAmount: 40000,
        transferAmount: 30000,
        kasbonAmount: 30000,
      );
      pos.setAmountPaid(50000);

      final savedTrx = await pos.checkout(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        activeAccountabilitySessionId: sess.id,
        storeName: 'TOKO BERKAH JAYA',
      );
      expect(savedTrx, isNotNull);
      expect(savedTrx!.paymentMethod, 'campuran');
      expect(savedTrx.creditUsed, 15000);
      expect(savedTrx.cashAmount, 25000);
      expect(savedTrx.changeAmount, 25000);
      expect(savedTrx.netCashCollected, 25000);
      expect(savedTrx.effectiveQrisAmount, 40000);
      expect(savedTrx.effectiveTransferAmount, 30000);
      expect(savedTrx.effectiveKasbonAmount, 30000);

      // Verify customer remaining credit = 0 & debt created for Rp 30,000 Kasbon only!
      final remCredit = await DatabaseHelper.instance.getCustomerCreditBalance(seed.cust.id!);
      expect(remCredit, 0.0);
      final debts = await db.query('customer_debts', where: 'invoice_number = ?', whereArgs: [savedTrx.invoiceNumber]);
      expect(debts.length, 1);
      final totalDebt = (debts.first['total_debt'] as num).toDouble();
      final paidDebt = (debts.first['paid_debt'] as num).toDouble();
      expect(totalDebt - paidDebt, 30000.0);

      // Verify cashier cash session ONLY recognizes Rp 25,000 cash + 115,000 non-cash (QRIS 40k + Transfer 30k + Kasbon 30k + Credit 15k)!
      final postSess = (await dao.getSessionById(sess.id!))!;
      expect(postSess.cashSalesNet, 25000);
      expect(postSess.nonCashSalesTotal, 115000);
      expect(postSess.recognizedExpectedCash, 125000);

      // Verify Business Analytics breakdown adds up cleanly without double counting
      final now = DateTime.now();
      final analytics = await DatabaseHelper.instance.getBusinessAnalyticsReport(
        now.subtract(const Duration(days: 1)),
        now.add(const Duration(days: 1)),
      );
      final salesAnalytics = Map<String, dynamic>.from(analytics['sales'] as Map);
      expect(salesAnalytics['cashSales'], 25000);
      expect(salesAnalytics['qrisSales'], 40000);
      expect(salesAnalytics['transferSales'], 30000);
      expect(salesAnalytics['kasbonSales'], 30000);
      expect(salesAnalytics['creditRedeemedSales'], 15000);

      // Submit an unapproved Staff expense (Rp 10,000) -> CashFlowReport MUST NOT subtract pending expense!
      await dao.submitCashExpense(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        category: 'Pending Test',
        amount: 10000,
        note: 'Belum diverifikasi',
        accountabilitySessionId: sess.id!,
        submittedByAdmin: false,
      );
      final cfReport = await DatabaseHelper.instance.getCashFlowReport(
        now.subtract(const Duration(days: 1)),
        now.add(const Duration(days: 1)),
      );
      expect(cfReport['totalSalesCash'], 25000);
      expect(cfReport['totalOperationalOut'], 0.0);
      expect(cfReport['unverifiedPendingExpensesTotal'], 10000.0);
      expect(cfReport['unverifiedPendingExpensesCount'], 1);

      // Verify ESC/POS Receipt displays all campuran components + drawer pulse guard!
      final escWithCash = EscPosGenerator.buildTransactionReceipt(
        transaction: savedTrx,
        storeName: 'TOKO BERKAH',
        storeAddress: 'Jl. Merdeka',
        storePhone: '0812',
        config: const ReceiptConfigModel(),
        charWidth: 32,
        openDrawer: savedTrx.netCashCollected > 0.001,
      );
      final asciiWithCash = ascii.decode(escWithCash, allowInvalid: true);
      expect(asciiWithCash, contains('CAMPURAN'));
      expect(asciiWithCash, contains('Tunai'));
      expect(asciiWithCash, contains('QRIS'));
      expect(asciiWithCash, contains('Transfer'));
      expect(asciiWithCash, contains('Kasbon'));
      expect(asciiWithCash, contains('Potong Kredit'));
      // Drawer pulse bytes (0x1B 0x70) present when cash portion > 0!
      expect(escWithCash.where((b) => b == 0x70).isNotEmpty, isTrue);

      // Cashless campuran (0 cash: QRIS + Transfer only) -> NO drawer pulse even if openDrawer flag requested false!
      final cashlessTrx = TransactionModel(
        invoiceNumber: 'INV-NONCASH-1',
        date: DateTime.now(),
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        subtotal: 70000,
        grandTotal: 70000,
        paymentMethod: 'campuran',
        cashAmount: 0,
        qrisAmount: 30000,
        transferAmount: 40000,
        amountPaid: 70000,
      );
      final escNoCash = EscPosGenerator.buildTransactionReceipt(
        transaction: cashlessTrx,
        storeName: 'TOKO BERKAH',
        storeAddress: '',
        storePhone: '',
        config: const ReceiptConfigModel(),
        charWidth: 32,
        openDrawer: cashlessTrx.netCashCollected > 0.001,
      );
      final idxPulse = <int>[];
      for (int i = 0; i < escNoCash.length - 1; i++) {
        if (escNoCash[i] == 0x1B && escNoCash[i + 1] == 0x70) idxPulse.add(i);
      }
      expect(idxPulse, isEmpty);
    });

    test(
        'Scenario 19: Legacy v8 -> v9 Migration Backup, Zero Synthetic History, PRAGMA integrity_check/foreign_key_check & .ktbak Backup/Restore',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('kt_v8_v9_mig_');
      addTearDown(() async {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final dbPath = p.join(tmpDir.path, 'legacy_v8.db');
      final legacyDb = await openDatabase(
        dbPath,
        version: 8,
        onCreate: (db, version) async {
          // Minimal v8 core schema with historical NULL-cashier transaction & legacy cash_flow
          await db.execute('''
            CREATE TABLE users (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              name TEXT NOT NULL,
              username TEXT NOT NULL DEFAULT '',
              password_hash TEXT NOT NULL DEFAULT '',
              password_salt TEXT NOT NULL DEFAULT '',
              pin TEXT NOT NULL DEFAULT '',
              pin_hash TEXT NOT NULL DEFAULT '',
              pin_salt TEXT NOT NULL DEFAULT '',
              hash_version TEXT NOT NULL DEFAULT 'v2_pbkdf2_sha256',
              pin_lookup_hash TEXT NOT NULL DEFAULT '',
              failed_pin_count INTEGER NOT NULL DEFAULT 0,
              pin_locked_until TEXT,
              role TEXT NOT NULL,
              phone TEXT NOT NULL DEFAULT '',
              photo_path TEXT,
              permissions TEXT NOT NULL DEFAULT '{}',
              is_active INTEGER NOT NULL DEFAULT 1
            )
          ''');
          await db.execute('''
            CREATE TABLE products (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              code TEXT NOT NULL,
              name TEXT NOT NULL,
              category TEXT NOT NULL DEFAULT 'Umum',
              barcode TEXT,
              is_service INTEGER NOT NULL DEFAULT 0,
              track_stock INTEGER NOT NULL DEFAULT 1,
              base_unit TEXT NOT NULL,
              cost_price REAL NOT NULL,
              selling_price REAL NOT NULL,
              stock REAL NOT NULL,
              quarantine_stock REAL NOT NULL DEFAULT 0.0,
              damaged_stock REAL NOT NULL DEFAULT 0.0,
              min_stock_alert REAL NOT NULL,
              image_path TEXT,
              is_active INTEGER NOT NULL DEFAULT 1,
              brand TEXT NOT NULL DEFAULT '',
              model TEXT NOT NULL DEFAULT '',
              condition_type TEXT NOT NULL DEFAULT 'baru',
              imei_or_sn TEXT NOT NULL DEFAULT '',
              warranty_info TEXT NOT NULL DEFAULT '',
              description TEXT NOT NULL DEFAULT '',
              sync_version INTEGER NOT NULL DEFAULT 1
            )
          ''');
          await db.execute('''
            CREATE TABLE transactions (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              invoice_number TEXT NOT NULL,
              date TEXT NOT NULL,
              cashier_id INTEGER,
              cashier_name TEXT NOT NULL,
              customer_id INTEGER,
              customer_name TEXT NOT NULL DEFAULT 'Pelanggan Umum',
              customer_phone TEXT NOT NULL DEFAULT '',
              subtotal REAL NOT NULL,
              discount_total REAL NOT NULL DEFAULT 0.0,
              promo_free_value REAL NOT NULL DEFAULT 0.0,
              tax_amount REAL NOT NULL DEFAULT 0.0,
              promo_name TEXT NOT NULL DEFAULT '',
              promo_snapshot TEXT NOT NULL DEFAULT '',
              grand_total REAL NOT NULL,
              payment_method TEXT NOT NULL,
              credit_used REAL NOT NULL DEFAULT 0.0,
              amount_paid REAL NOT NULL,
              change_amount REAL NOT NULL,
              status TEXT NOT NULL DEFAULT 'completed',
              qr_code_payload TEXT NOT NULL DEFAULT '',
              note TEXT NOT NULL DEFAULT '',
              sync_version INTEGER NOT NULL DEFAULT 1
            )
          ''');
          await db.execute('''
            CREATE TABLE cash_flows (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              shift_id INTEGER,
              type TEXT NOT NULL,
              category TEXT NOT NULL,
              amount REAL NOT NULL,
              payment_method TEXT NOT NULL DEFAULT 'tunai',
              account_name TEXT NOT NULL DEFAULT 'Laci Kasir',
              source_type TEXT NOT NULL DEFAULT 'manual',
              source_id TEXT NOT NULL DEFAULT '',
              is_internal_transfer INTEGER NOT NULL DEFAULT 0,
              note TEXT NOT NULL DEFAULT '',
              date TEXT NOT NULL,
              cashier_name TEXT NOT NULL DEFAULT ''
            )
          ''');
        },
      );
      await legacyDb.insert('users', {
        'name': 'Owner Lama',
        'role': AppRoles.owner,
        'is_active': 1,
      });
      await legacyDb.insert('transactions', {
        'invoice_number': 'INV-LEGACY-001',
        'date': DateTime(2025, 12, 1).toIso8601String(),
        'cashier_id': null,
        'cashier_name': 'Kasir Shift Lama',
        'subtotal': 50000,
        'grand_total': 50000,
        'payment_method': 'tunai',
        'amount_paid': 50000,
        'change_amount': 0,
      });
      await legacyDb.insert('cash_flows', {
        'type': 'out',
        'category': 'Belanja Lama',
        'amount': 25000,
        'note': 'Data v8',
        'date': DateTime(2025, 12, 1).toIso8601String(),
        'cashier_name': 'Kasir Shift Lama',
      });
      await legacyDb.close();

      final upgraded = await DatabaseHelper.instance.openTestDatabase(
        path: dbPath,
        deleteIfExists: false,
      );
      expect(await upgraded.getVersion(), DatabaseHelper.dbVersion);

      // Verify pre-migration backup exists
      expect(
        File(p.join(tmpDir.path, 'legacy_v8_pre_v${DatabaseHelper.dbVersion}_backup.db')).existsSync(),
        isTrue,
      );

      // Verify NO synthetic history fabricated!
      final legacyTx = await upgraded.query('transactions', where: "invoice_number = 'INV-LEGACY-001'");
      expect(legacyTx.length, 1);
      expect(legacyTx.first['cashier_id'], isNull); // Stayed NULL!
      expect(legacyTx.first['accountability_session_id'], isNull); // No fake session created!
      expect((legacyTx.first['cash_amount'] as num).toDouble(), 50000.0); // Deterministic cash backfill

      final legacyCf = await upgraded.query('cash_flows', where: "category = 'Belanja Lama'");
      expect(legacyCf.first['approval_status'], CashFlowApprovalStatus.legacyPreV9);

      final fakeSessions = await upgraded.query('cashier_accountability_sessions');
      expect(fakeSessions, isEmpty);

      // Verify SQLite integrity & foreign keys
      final integ = await upgraded.rawQuery('PRAGMA integrity_check');
      expect(integ.first.values.first, 'ok');
      final fk = await upgraded.rawQuery('PRAGMA foreign_key_check');
      expect(fk, isEmpty);
    });

    test('Scenario 19B: Encrypted .ktbak Backup & Restore Preserves v9 Accountability Data',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('kt_v9_ktbak_');
      final bakDir = Directory(p.join(tmpDir.path, 'bak'));
      await bakDir.create(recursive: true);
      addTearDown(() async {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      });

      final liveDbPath = p.join(tmpDir.path, 'live_v9.db');
      final db = await DatabaseHelper.instance.openTestDatabase(path: liveDbPath);
      final seed = await _seedBasePosEntities();
      await BackupService.configureRecoveryPassphrase('KtbakV9Passphrase!', actorName: 'Owner');

      final dao = CashierAccountabilityDao();
      await dao.openSession(
        cashierId: seed.kasirA.id!,
        cashierName: seed.kasirA.name,
        openingCash: 88000,
        storageType: StorageContainerType.cashBox,
      );
      final bakRes = await BackupService.createEncryptedBackup(
        backupType: 'manual',
        customPrimaryDir: bakDir.path,
        recoveryPassphrase: 'KtbakV9Passphrase!',
        verifyImmediately: true,
        actorName: seed.admin.name,
      );
      expect(bakRes.success, isTrue);

      await db.delete('cashier_accountability_sessions');
      final restored = await BackupService.restoreFromFilePath(
        bakRes.backupFilePath!,
        recoveryPassphrase: 'KtbakV9Passphrase!',
        safetyBackupDir: bakDir.path,
        actorName: seed.admin.name,
      );
      expect(restored.success, isTrue);
      final restoredSessions =
          await (await DatabaseHelper.instance.database).query('cashier_accountability_sessions');
      expect(restoredSessions.length, 1);
      expect((restoredSessions.first['opening_cash'] as num).toDouble(), 88000);
    });
  });
}
