import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/multi_device_dao.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/providers/auth_provider.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/services/server/lan_pos_server.dart';
import 'package:kasirtoko/services/server/print_queue_worker.dart';
import 'package:kasirtoko/services/server/request_security.dart';
import 'package:kasirtoko/utils/date_format.dart';
import 'package:kasirtoko/utils/security_helper.dart';

class _LanTestClient {
  final String serverBaseUrl;
  final String certSha256;
  String terminalId = '';
  String deviceToken = '';
  String deviceSecret = '';
  String? sessionToken;
  int clockOffsetMs = 0;

  _LanTestClient({
    required this.serverBaseUrl,
    required this.certSha256,
  });

  HttpClient _client() {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    c.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final actual = sha256.convert(cert.der).toString().toLowerCase();
      return actual == certSha256.toLowerCase();
    };
    return c;
  }

  Future<void> calibrate() async {
    final c = _client();
    try {
      final req = await c.getUrl(Uri.parse('$serverBaseUrl/api/v1/health'));
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      final srvMs = (decoded['data']['server_time_ms'] as num).toInt();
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
    final c = _client();
    try {
      final req =
          await c.postUrl(Uri.parse('$serverBaseUrl/api/v1/pairing/register'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'pairing_code': pairingCode,
        'device_name': name,
        'device_model': 'Test Phone',
        'device_uuid': uuid,
      }));
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      final d = Map<String, dynamic>.from(decoded['data'] as Map);
      terminalId = d['terminal_id'].toString();
      deviceToken = d['device_token'].toString();
      deviceSecret = d['device_secret'].toString();
    } finally {
      c.close(force: true);
    }
  }

  Future<Map<String, dynamic>> call(
    String method,
    String pathAndQuery, {
    Map<String, dynamic>? body,
  }) async {
    final c = _client();
    try {
      final bodyBytes =
          body != null ? utf8.encode(jsonEncode(body)) : const <int>[];
      final ts = (DateTime.now().millisecondsSinceEpoch + clockOffsetMs).toString();
      final nonce = const Uuid().v4();
      final bodySha = RequestSecurityValidator.sha256HexBytes(bodyBytes);
      final sig = RequestSecurityValidator.computeHmacSignature(
        deviceSecret: deviceSecret,
        method: method,
        pathAndQuery: pathAndQuery,
        timestampMs: ts,
        nonce: nonce,
        bodySha256Hex: bodySha,
      );

      final req = await c.openUrl(
        method.toUpperCase(),
        Uri.parse('$serverBaseUrl$pathAndQuery'),
      );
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
      if (bodyBytes.isNotEmpty) req.add(bodyBytes);
      final res = await req.close();
      final decoded = jsonDecode(await res.transform(utf8.decoder).join())
          as Map<String, dynamic>;
      return {'statusCode': res.statusCode, ...decoded};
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
  });

  tearDown(() async {
    SecretVault.resetTestConfiguration();
    SecurityHelper.resetTestConfiguration();
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 2 Batch 1 — AppRoles.sales & StafKasirtoko RBAC Protection', () {
    test('AppRoles.sales defaults restrict POS, HPP, and Profit without altering existing roles', () {
      expect(AppRoles.all, contains(AppRoles.sales));
      expect(AppRoles.displayName(AppRoles.sales), equals('Sales Lapangan'));
      expect(AppRoles.defaultMaxActiveSessions(AppRoles.sales), equals(1));

      final salesPerms = AppPermissions.defaultForRole(AppRoles.sales);
      expect(salesPerms[AppPermissions.viewDashboard], isTrue);
      expect(salesPerms[AppPermissions.manageCustomers], isTrue);
      expect(salesPerms[AppPermissions.accessPos], isFalse);
      expect(salesPerms[AppPermissions.viewCostPrice], isFalse);
      expect(salesPerms[AppPermissions.viewProfit], isFalse);
      expect(salesPerms[AppPermissions.applyDiscount], isFalse);
      expect(salesPerms[AppPermissions.voidTransaction], isFalse);
      expect(salesPerms[AppPermissions.manageProducts], isFalse);
      expect(salesPerms[AppPermissions.manageStock], isFalse);
      expect(salesPerms[AppPermissions.managePurchases], isFalse);
      expect(salesPerms[AppPermissions.viewReports], isFalse);
      expect(salesPerms[AppPermissions.manageEmployees], isFalse);
      expect(salesPerms[AppPermissions.manageStoreSettings], isFalse);
      expect(salesPerms[AppPermissions.openCashDrawer], isFalse);

      // Existing roles keep prior POS permissions intact
      expect(AppPermissions.defaultForRole(AppRoles.owner)[AppPermissions.accessPos], isTrue);
      expect(AppPermissions.defaultForRole(AppRoles.admin)[AppPermissions.accessPos], isTrue);
      expect(AppPermissions.defaultForRole(AppRoles.supervisor)[AppPermissions.accessPos], isTrue);
      expect(AppPermissions.defaultForRole(AppRoles.cashier)[AppPermissions.accessPos], isTrue);
      expect(AppPermissions.defaultForRole(AppRoles.warehouse)[AppPermissions.accessPos], isFalse);
      expect(AppPermissions.defaultForRole(AppRoles.technician)[AppPermissions.accessPos], isFalse);
      expect(AppPermissions.defaultForRole(AppRoles.delivery)[AppPermissions.accessPos], isFalse);

      final u = UserModel(name: 'Sales Uji', role: AppRoles.sales);
      expect(u.isSales, isTrue);
      expect(u.isCashier, isFalse);
      expect(u.hasPermission(AppPermissions.accessPos), isFalse);
    });

    test('Sales Lapangan cannot list or login via StafKasirtoko LAN while Cashier/Owner login cleanly', () async {
      SecurityHelper.configureForTesting(
        pepperProvider: InMemoryPepperProvider(Uint8List.fromList(List.filled(32, 5))),
        iterations: 50000,
      );
      SecretVault.configureForTesting(
        SoftwareAesGcmSecretVault(Uint8List.fromList(List.filled(32, 6))),
      );

      final db = await DatabaseHelper.instance.openTestDatabase();
      // Ensure schema matches current DatabaseHelper.dbVersion (v12 in Batch 2)
      final verRows = await db.rawQuery('PRAGMA user_version');
      expect(
        (verRows.first.values.first as num).toInt(),
        equals(DatabaseHelper.dbVersion),
      );

      final ownerAuth = AuthProvider();
      expect(await ownerAuth.loginWithPin('123456'), isTrue);
      expect(ownerAuth.isOwner, isTrue);
      await ownerAuth.loadUsers(includeInactive: true);

      final createErr = await ownerAuth.saveEmployee(
        name: 'Budi Sales',
        username: 'sales_budi',
        role: AppRoles.sales,
        phone: '081234567890',
        newPassword: 'pass_sales',
        newPin: '7788',
        permissions: AppPermissions.defaultForRole(AppRoles.sales),
      );
      expect(createErr, isNull);

      final allUsers = await DatabaseHelper.instance.getUsers(includeInactive: true);
      final salesUser = allUsers.firstWhere((u) => u.username == 'sales_budi');
      expect(salesUser.role, equals(AppRoles.sales));
      expect(salesUser.isSales, isTrue);
      expect(salesUser.hasPermission(AppPermissions.accessPos), isFalse);

      // Admin AuthProvider login works cleanly for Sales user, with restricted permissions
      final salesAuth = AuthProvider();
      expect(await salesAuth.loginWithPin('7788'), isTrue);
      expect(salesAuth.isSales, isTrue);
      expect(salesAuth.hasPermission(AppPermissions.accessPos), isFalse);
      expect(salesAuth.hasPermission(AppPermissions.viewCostPrice), isFalse);
      expect(salesAuth.hasPermission(AppPermissions.viewProfit), isFalse);

      // Boot headless LanPosServer (same server StafKasirtoko connects to)
      final dao = MultiDeviceDao();
      final server = LanPosServer(dao: dao, printWorker: PrintQueueWorker(dao: dao));
      await server.start(bindAddress: InternetAddress.loopbackIPv4, port: 0);

      try {
        final baseUrl = 'https://127.0.0.1:${server.port}';
        final client = _LanTestClient(
          serverBaseUrl: baseUrl,
          certSha256: server.identity!.sha256Hex,
        );
        await client.calibrate();
        final ticket = await dao.createPairingToken(suggestedName: 'Kasir Staff Test');
        await client.pair(
          pairingCode: ticket.pairingCode,
          name: 'HP Kasir Test',
          uuid: 'uuid-batch1-staff',
        );

        // 1. /auth/cashiers MUST hide Sales user while showing Kasir/Supervisor/Owner
        final cashiersRes = await client.call('GET', '/api/v1/auth/cashiers');
        expect(cashiersRes['statusCode'], equals(200));
        final cashiers = (cashiersRes['data']['cashiers'] as List)
            .cast<Map<String, dynamic>>();
        expect(cashiers.any((c) => c['username'] == 'sales_budi'), isFalse);
        expect(cashiers.any((c) => c['username'] == 'kasir'), isTrue);
        expect(cashiers.any((c) => c['username'] == 'supervisor'), isTrue);
        expect(cashiers.any((c) => c['username'] == 'owner'), isTrue);

        // 2. /auth/pin-login MUST reject Sales user with 403 PERMISSION_DENIED
        final salesPinRes = await client.call(
          'POST',
          '/api/v1/auth/pin-login',
          body: {'user_id': salesUser.id, 'pin': '7788'},
        );
        expect(salesPinRes['statusCode'], equals(403));
        expect(salesPinRes['error']['code'], equals('PERMISSION_DENIED'));

        // 3. Defense in depth: even if access_pos were manually toggled on, LAN STILL blocks AppRoles.sales
        final elevatedSales = salesUser.copyWith(
          permissions: {
            ...salesUser.permissions,
            AppPermissions.accessPos: true,
          },
        );
        await DatabaseHelper.instance.updateUser(elevatedSales);
        final cashiersAfter = await client.call('GET', '/api/v1/auth/cashiers');
        final cashiersAfterList = (cashiersAfter['data']['cashiers'] as List)
            .cast<Map<String, dynamic>>();
        expect(cashiersAfterList.any((c) => c['username'] == 'sales_budi'), isFalse);
        final elevatedPinRes = await client.call(
          'POST',
          '/api/v1/auth/pin-login',
          body: {'user_id': salesUser.id, 'pin': '7788'},
        );
        expect(elevatedPinRes['statusCode'], equals(403));
        expect(elevatedPinRes['error']['code'], equals('PERMISSION_DENIED'));

        // 4. Normal Kasir continues to login and operate StafKasirtoko endpoints cleanly
        final kasirEntry = cashiers.firstWhere((c) => c['username'] == 'kasir');
        final kasirId = (kasirEntry['id'] as num).toInt();
        final kasirLogin = await client.call(
          'POST',
          '/api/v1/auth/pin-login',
          body: {'user_id': kasirId, 'pin': '1111'},
        );
        expect(kasirLogin['statusCode'], equals(200));
        client.sessionToken = kasirLogin['data']['session_token'].toString();

        final meRes = await client.call('GET', '/api/v1/auth/me');
        expect(meRes['statusCode'], equals(200));
        expect(meRes['data']['cashier']['username'], equals('kasir'));

        // 5. Updating user role to AppRoles.sales immediately revokes active LAN session
        final kasirModel = allUsers.firstWhere((u) => u.id == kasirId);
        await DatabaseHelper.instance.updateUser(
          kasirModel.copyWith(role: AppRoles.sales),
        );
        final staleMeRes = await client.call('GET', '/api/v1/auth/me');
        expect(staleMeRes['statusCode'], equals(401));
        expect(staleMeRes['error']['code'], equals('SESSION_REVOKED'));

        // 6. Defense in depth in validateSession even if a session wasn't marked revoked
        await db.rawUpdate(
          "UPDATE users SET role = ? WHERE id = ?",
          [AppRoles.cashier, kasirId],
        );
        final kasirLogin2 = await client.call(
          'POST',
          '/api/v1/auth/pin-login',
          body: {'user_id': kasirId, 'pin': '1111'},
        );
        expect(kasirLogin2['statusCode'], equals(200));
        final rawTok2 = kasirLogin2['data']['session_token'].toString();
        await db.rawUpdate(
          "UPDATE users SET role = ? WHERE id = ?",
          [AppRoles.sales, kasirId],
        );
        final check2 = await dao.validateSession(
          rawSessionToken: rawTok2,
          terminalId: client.terminalId,
        );
        expect(check2.failure?.errorCode, equals('PERMISSION_DENIED'));
      } finally {
        await server.stop();
      }
    });
  });
}
