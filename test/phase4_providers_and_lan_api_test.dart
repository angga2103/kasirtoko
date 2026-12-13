import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/multi_device_dao.dart';
import 'package:kasirtoko/models/attendance.dart';
import 'package:kasirtoko/models/attendance_shift_models.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/attendance_provider.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/providers/cash_flow_provider.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/services/server/lan_pos_server.dart';
import 'package:kasirtoko/services/server/print_queue_worker.dart';
import 'package:kasirtoko/services/server/request_security.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';

class _LanStaffClient {
  final String baseUrl;
  final String certSha256;
  String terminalId = '';
  String deviceToken = '';
  String deviceSecret = '';
  String? sessionToken;
  int clockOffsetMs = 0;

  _LanStaffClient({required this.baseUrl, required this.certSha256});

  HttpClient _pinnedClient() {
    final c = HttpClient();
    c.connectionTimeout = const Duration(seconds: 8);
    c.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final actual = sha256.convert(cert.der).toString().toLowerCase();
      return actual == certSha256.toLowerCase();
    };
    return c;
  }

  Future<void> syncHealth() async {
    final c = _pinnedClient();
    try {
      final req = await c.getUrl(Uri.parse('$baseUrl/api/v1/health'));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final map = jsonDecode(body) as Map<String, dynamic>;
      final srvMs = (map['data']['server_time_ms'] as num).toInt();
      clockOffsetMs = srvMs - DateTime.now().millisecondsSinceEpoch;
    } finally {
      c.close(force: true);
    }
  }

  Future<void> pair({
    required String pairingCode,
    required String name,
    required String uuid,
  }) async {
    final c = _pinnedClient();
    try {
      final req = await c.postUrl(Uri.parse('$baseUrl/api/v1/pairing/register'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'pairing_code': pairingCode,
        'device_name': name,
        'device_model': 'LanStaff QA',
        'device_uuid': uuid,
      }));
      final res = await req.close();
      final map = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      terminalId = map['data']['terminal_id'].toString();
      deviceToken = map['data']['device_token'].toString();
      deviceSecret = map['data']['device_secret'].toString();
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    String path, {
    Map<String, dynamic>? body,
    String? idempotencyKey,
  }) async {
    final c = _pinnedClient();
    try {
      final bodyBytes = body != null ? utf8.encode(jsonEncode(body)) : const <int>[];
      final tsMs = (DateTime.now().millisecondsSinceEpoch + clockOffsetMs).toString();
      final nonce = const Uuid().v4();
      final bodySha = RequestSecurityValidator.sha256HexBytes(bodyBytes);
      final sig = RequestSecurityValidator.computeHmacSignature(
        deviceSecret: deviceSecret,
        method: method,
        pathAndQuery: path,
        timestampMs: tsMs,
        nonce: nonce,
        bodySha256Hex: bodySha,
      );
      final req = await c.openUrl(method.toUpperCase(), Uri.parse('$baseUrl$path'));
      req.headers.contentType = ContentType.json;
      req.headers.set('X-API-Version', '1.1');
      req.headers.set('X-Terminal-Id', terminalId);
      req.headers.set('X-Device-Token', deviceToken);
      req.headers.set('X-Request-Timestamp', tsMs);
      req.headers.set('X-Request-Nonce', nonce);
      req.headers.set('X-Signature', sig);
      if (sessionToken != null) {
        req.headers.set('Authorization', 'Bearer $sessionToken');
      }
      if (idempotencyKey != null) {
        req.headers.set('X-Idempotency-Key', idempotencyKey);
      }
      if (bodyBytes.isNotEmpty) req.add(bodyBytes);
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join()) as Map<String, dynamic>;
      decoded['statusCode'] = res.statusCode;
      return decoded;
    } finally {
      c.close(force: true);
    }
  }
}

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    await DateHelper.ensureInitialized();
    SecretVault.configureForTesting(
      SoftwareAesGcmSecretVault(Uint8List.fromList(List.filled(32, 33))),
    );
  });

  setUp(() async {
    final dbDir = await databaseFactoryFfi.getDatabasesPath();
    SecurityHelper.configureForTesting(
      pepperProvider: InMemoryPepperProvider(Uint8List.fromList(List.filled(32, 44))),
      iterations: 50000,
    );
    await DatabaseHelper.instance.openTestDatabase(path: '$dbDir/phase4_providers_lan_test.db');
  });

  tearDown(() async {
    SecurityHelper.resetTestConfiguration();
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Tahap 3 — Providers & LAN Server Attendance + Multi-Cashier API', () {
    test('AttendanceProvider, AuthProvider inline override, and CashFlowProvider coordinate seamlessly', () async {
      final auth = AuthProvider();
      await auth.loadUsers();
      final kasir = auth.users.firstWhere((u) => u.username == 'kasir');
      final gudang = auth.users.firstWhere((u) => u.username == 'gudang');

      // Login as Kasir
      expect(await auth.loginWithPin('1111'), isTrue);
      expect(auth.currentUser?.id, kasir.id);

      final cashFlow = CashFlowProvider();
      // Strict: CashFlowProvider.startShift fails without check-in
      await expectLater(
        () => cashFlow.startShift(
          cashierId: kasir.id!,
          cashierName: kasir.name,
          startingCash: 100000,
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'msg', contains('ATTENDANCE_REQUIRED'))),
      );

      // Cashier PIN cannot override, Owner PIN (123456) authorizes inline without logging out Cashier!
      final badPin = await auth.verifyAuthorizedOverrideByPin(
        '2222',
        permissionCheck: (u) => u.canRecordCollectiveAttendance || u.canManageOthersShifts,
      );
      expect(badPin.authorizer, isNull);
      expect(badPin.error, isNotNull);

      final okOwner = await auth.verifyAuthorizedOverrideByPin(
        '123456',
        permissionCheck: (u) => u.canRecordCollectiveAttendance || u.canManageOthersShifts,
      );
      expect(okOwner.authorizer?.role, AppRoles.owner);
      expect(auth.currentUser?.id, kasir.id); // Logged-in cashier preserved!

      await cashFlow.startShift(
        cashierId: kasir.id!,
        cashierName: kasir.name,
        startingCash: 100000,
        adminAuthorizer: okOwner.authorizer,
        adminOverrideReason: 'Kamera bermasalah, disahkan Pemilik',
      );
      expect(cashFlow.isShiftOpen, isTrue);
      expect(cashFlow.activeCheckIn, isNotNull);
      expect(cashFlow.activeCheckIn?.attendanceMethod, AttendanceMethod.shiftAuthOverride);
      expect(cashFlow.activeCheckIn?.isLivenessPassed, isFalse);

      // AttendanceProvider blocks check-out attempt while shift is still open
      final attProv = AttendanceProvider();
      final preCheckOutErr = await attProv.validateAttendanceAttempt(
        employeeId: kasir.id!,
        type: 'pulang',
      );
      expect(preCheckOutErr, contains('SHIFT_OPEN_CHECKOUT_BLOCKED'));

      // Close shift & check out cleanly
      await cashFlow.endShift(actualCashCount: 100000, note: 'Tutup pas');
      expect(cashFlow.isShiftOpen, isFalse);

      final postCheckOutErr = await attProv.validateAttendanceAttempt(
        employeeId: kasir.id!,
        type: 'pulang',
      );
      expect(postCheckOutErr, isNull);

      // Owner collective attendance marks Warehouse staff via AttendanceProvider
      final batch = await attProv.recordCollectiveAttendance(
        actor: okOwner.authorizer!,
        entries: [
          CollectiveAttendanceEntryInput(
            employeeId: gudang.id!,
            type: 'masuk',
            notes: 'Masuk gudang pagi',
          ),
        ],
      );
      expect(batch.createdCount, 1);
      expect(attProv.dailySnapshot, isNotNull);
      expect(attProv.dailySnapshot!.nonShiftWorkingCount, greaterThanOrEqualTo(1));
    });

    test('LAN Server enforces attendance on shift open/shared drawer, exposes check-in/out & RBAC collective endpoints', () async {
      await DatabaseHelper.instance.upsertSessionPolicy(AppRoles.cashier, 2);
      await DatabaseHelper.instance.upsertSessionPolicy(AppRoles.supervisor, 2);

      final prodId = await DatabaseHelper.instance.insertProduct(
        ProductModel(
          code: 'LAN-A1',
          name: 'Teh Botol',
          category: 'Minuman',
          baseUnit: 'Botol',
          costPrice: 3000,
          sellingPrice: 5000,
          stock: 30,
        ),
      );

      final dao = MultiDeviceDao();
      final server = LanPosServer(
        dao: dao,
        printWorker: PrintQueueWorker(dao: dao),
      );
      await server.start(bindAddress: InternetAddress.loopbackIPv4, port: 0);
      final baseUrl = 'https://127.0.0.1:${server.port}';
      final certSha = server.identity!.sha256Hex;

      try {
        // Pair 2 terminals
        final p1 = await dao.createPairingToken(suggestedName: 'Kasir LAN 1', assignedRegisterId: 1);
        final p2 = await dao.createPairingToken(suggestedName: 'Kasir LAN 2', assignedRegisterId: 1);
        final t1 = _LanStaffClient(baseUrl: baseUrl, certSha256: certSha);
        final t2 = _LanStaffClient(baseUrl: baseUrl, certSha256: certSha);
        await t1.syncHealth();
        await t2.syncHealth();
        await t1.pair(pairingCode: p1.pairingCode, name: 'HP Kasir 1', uuid: 'lan-u1');
        await t2.pair(pairingCode: p2.pairingCode, name: 'HP Supervisor 2', uuid: 'lan-u2');

        final cashiersRes = await t1.call('GET', '/api/v1/auth/cashiers');
        final cashiers = (cashiersRes['data']['cashiers'] as List).cast<Map<String, dynamic>>();
        final kasirMap = cashiers.firstWhere((c) => c['username'] == 'kasir');
        final spvMap = cashiers.firstWhere((c) => c['username'] == 'supervisor');

        final l1 = await t1.call('POST', '/api/v1/auth/pin-login', body: {'user_id': kasirMap['id'], 'pin': '1111'});
        t1.sessionToken = l1['data']['session_token'].toString();
        final l2 = await t2.call('POST', '/api/v1/auth/pin-login', body: {'user_id': spvMap['id'], 'pin': '3333'});
        t2.sessionToken = l2['data']['session_token'].toString();

        // 1. Attendance status starts not checked in
        final st0 = await t1.call('GET', '/api/v1/attendance/status');
        expect(st0['statusCode'], 200);
        expect(st0['data']['has_checked_in'], isFalse);

        // 2. Cashier CANNOT open shift over LAN without check-in -> 409 ATTENDANCE_REQUIRED
        final deniedOpen = await t1.call(
          'POST',
          '/api/v1/shifts/open',
          idempotencyKey: const Uuid().v4(),
          body: {'cash_register_id': 1, 'starting_cash': 100000},
        );
        expect(deniedOpen['statusCode'], 409);
        expect(deniedOpen['error']['code'], 'ATTENDANCE_REQUIRED');

        // 3. Cashier CANNOT call daily-summary or collective endpoint (403 PERMISSION_DENIED)
        final deniedSummary = await t1.call('GET', '/api/v1/attendance/daily-summary');
        expect(deniedSummary['statusCode'], 403);
        final deniedCollective = await t1.call('POST', '/api/v1/attendance/collective', body: {'entries': []});
        expect(deniedCollective['statusCode'], 403);

        // 4. Selfie required without allow_camera_fallback or photo -> 400 SELFIE_REQUIRED
        final needSelfie = await t1.call('POST', '/api/v1/attendance/check-in', body: {});
        expect(needSelfie['statusCode'], 400);
        expect(needSelfie['error']['code'], 'SELFIE_REQUIRED');

        // 5. Fallback check-in strips any spoofed is_liveness_passed when photo_base64 is absent!
        final checkInRes = await t1.call('POST', '/api/v1/attendance/check-in', body: {
          'allow_camera_fallback': true,
          'is_liveness_passed': true, // Must be ignored when no photo!
        });
        expect(checkInRes['statusCode'], 201);
        final kasirInId = (checkInRes['data']['attendance']['id'] as num).toInt();
        expect(checkInRes['data']['attendance']['is_liveness_passed'], isFalse);
        expect(checkInRes['data']['attendance']['verification_status'], AttendanceVerificationStatus.verifiedFallback);

        // 6. Now Cashier opens shift -> 201 with shift.attendance_id == kasirInId
        final okOpen = await t1.call(
          'POST',
          '/api/v1/shifts/open',
          idempotencyKey: const Uuid().v4(),
          body: {'cash_register_id': 1, 'starting_cash': 100000},
        );
        expect(okOpen['statusCode'], 201);
        final sharedShiftId = (okOpen['data']['shift']['id'] as num).toInt();
        expect(okOpen['data']['shift']['attendance_id'], kasirInId);

        // 7. Supervisor on second LAN terminal (SHARED_DRAWER) tries transaction before check-in -> 409 ATTENDANCE_REQUIRED
        final deniedTrx = await t2.call(
          'POST',
          '/api/v1/transactions',
          idempotencyKey: const Uuid().v4(),
          body: {
            'shift_id': sharedShiftId,
            'cash_register_id': 1,
            'payment_method': 'tunai',
            'amount_paid': 5000,
            'items': [{'product_id': prodId, 'unit_name': 'Botol', 'qty': 1}],
          },
        );
        expect(deniedTrx['statusCode'], 409);
        expect(deniedTrx['error']['code'], 'ATTENDANCE_REQUIRED');

        // 8. Supervisor checks in over LAN with photo + liveness -> transacts on shared shift cleanly
        final spvInRes = await t2.call('POST', '/api/v1/attendance/check-in', body: {
          'photo_base64': base64Encode([1, 2, 3, 4]),
          'is_liveness_passed': true,
        });
        expect(spvInRes['statusCode'], 201);
        expect(spvInRes['data']['attendance']['is_liveness_passed'], isTrue);
        final spvInId = (spvInRes['data']['attendance']['id'] as num).toInt();

        final okTrx = await t2.call(
          'POST',
          '/api/v1/transactions',
          idempotencyKey: const Uuid().v4(),
          body: {
            'shift_id': sharedShiftId,
            'cash_register_id': 1,
            'payment_method': 'tunai',
            'amount_paid': 5000,
            'items': [{'product_id': prodId, 'unit_name': 'Botol', 'qty': 1}],
          },
        );
        expect(okTrx['statusCode'], 201);

        // Verify opener shift.attendance_id NEVER overwritten while Supervisor's transaction got spvInId!
        final db = await DatabaseHelper.instance.database;
        final shiftRow = (await db.query('shifts', where: 'id = ?', whereArgs: [sharedShiftId])).first;
        expect(shiftRow['attendance_id'], kasirInId);
        final trxRow = (await db.query('transactions', orderBy: 'id DESC', limit: 1)).first;
        expect(trxRow['attendance_id'], spvInId);

        // 9. Cashier check-out over LAN while shift is open -> blocked 409 SHIFT_OPEN_CHECKOUT_BLOCKED
        final blockedOut = await t1.call('POST', '/api/v1/attendance/check-out', body: {
          'allow_camera_fallback': true,
        });
        expect(blockedOut['statusCode'], 409);
        expect(blockedOut['error']['code'], 'SHIFT_OPEN_CHECKOUT_BLOCKED');

        // 10. Supervisor fetches daily-summary & records collective check-in for Warehouse staff over LAN
        final summaryRes = await t2.call('GET', '/api/v1/attendance/daily-summary');
        expect(summaryRes['statusCode'], 200);
        expect(summaryRes['data']['kpi']['active_cashier_shifts_count'], 1);

        final users = await DatabaseHelper.instance.getUsers();
        final gudang = users.firstWhere((u) => u.username == 'gudang');
        final colRes = await t2.call('POST', '/api/v1/attendance/collective', body: {
          'entries': [
            {'employee_id': gudang.id, 'type': 'masuk', 'notes': 'Absen dari HP Supervisor'},
          ],
        });
        expect(colRes['statusCode'], 200);
        expect(colRes['data']['created_count'], 1);

        // 11. Close shift & check out cleanly over LAN
        final closeRes = await t1.call('POST', '/api/v1/shifts/close', body: {
          'shift_id': sharedShiftId,
          'actual_cash': 105000,
          'note': 'Pas tutup',
        });
        expect(closeRes['statusCode'], 200);

        final okOut = await t1.call('POST', '/api/v1/attendance/check-out', body: {
          'allow_camera_fallback': true,
        });
        expect(okOut['statusCode'], 201);
        expect(okOut['data']['attendance']['type'], 'pulang');
      } finally {
        await server.stop();
      }
    });
  });
}
