import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/services/backup_service.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/utils/relay_request_signer.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _HmacVerifyingAdminTransport implements SalesRelayHttpTransport {
  int serverNowMs;
  final String expectedAdminToken;
  String? activeAdminHmacSecret;
  final Set<String> seenNonces = <String>{};
  int bootstrapCalls = 0;
  int timestampExpiredCount = 0;

  _HmacVerifyingAdminTransport({
    required this.expectedAdminToken,
    this.activeAdminHmacSecret,
    int? initialServerNowMs,
  }) : serverNowMs =
           initialServerNowMs ?? DateTime.now().millisecondsSinceEpoch;

  SalesRelayHttpResponse? _verify({
    required String method,
    required Uri uri,
    required String rawBody,
    required Map<String, String> headers,
    required String secret,
  }) {
    final tok = headers['x-relay-token'] ?? '';
    if (tok != expectedAdminToken) {
      return SalesRelayHttpResponse(
        statusCode: 403,
        body: jsonEncode({
          'ok': false,
          'code': 'FORBIDDEN',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    final tsRaw = headers['x-request-timestamp'] ?? '';
    final nonce = headers['x-request-nonce'] ?? '';
    final sig = headers['x-signature'] ?? '';
    final shaHeader = headers['x-content-sha256'] ?? '';
    final tsMs = int.tryParse(tsRaw);
    if (tsMs == null || (serverNowMs - tsMs).abs() > 300000) {
      timestampExpiredCount += 1;
      return SalesRelayHttpResponse(
        statusCode: 401,
        body: jsonEncode({
          'ok': false,
          'code': 'TIMESTAMP_EXPIRED',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    final bodySha = sha256.convert(utf8.encode(rawBody)).toString();
    if (shaHeader != bodySha) {
      return SalesRelayHttpResponse(
        statusCode: 401,
        body: jsonEncode({
          'ok': false,
          'code': 'BODY_HASH_MISMATCH',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    final expectedSig = RelayRequestSigner.computeSignature(
      hmacSecret: secret,
      method: method,
      pathWithQuery: RelayRequestSigner.formatPathWithQuery(uri),
      timestampMs: tsRaw,
      nonce: nonce,
      bodySha256Hex: bodySha,
    );
    if (sig != expectedSig) {
      return SalesRelayHttpResponse(
        statusCode: 401,
        body: jsonEncode({
          'ok': false,
          'code': 'INVALID_SIGNATURE',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    if (!seenNonces.add(nonce)) {
      return SalesRelayHttpResponse(
        statusCode: 409,
        body: jsonEncode({
          'ok': false,
          'code': 'NONCE_REPLAYED',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    return null;
  }

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    if (uri.path == '/health') {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({'ok': true, 'serverTimeMs': serverNowMs}),
      );
    }
    if (activeAdminHmacSecret == null) {
      return SalesRelayHttpResponse(
        statusCode: 401,
        body: jsonEncode({
          'ok': false,
          'code': 'HMAC_BOOTSTRAP_REQUIRED',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    final err = _verify(
      method: 'GET',
      uri: uri,
      rawBody: '',
      headers: headers,
      secret: activeAdminHmacSecret!,
    );
    if (err != null) return err;

    if (uri.path.endsWith('/devices')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'devices': const [],
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'ok': true,
        'events': const [],
        'nextCursor': 0,
        'hasMore': false,
        'serverTimeMs': serverNowMs,
      }),
    );
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    final rawBody = jsonEncode(body);
    if (uri.path.endsWith('/admin/bootstrap-hmac')) {
      bootstrapCalls += 1;
      if (activeAdminHmacSecret != null) {
        return SalesRelayHttpResponse(
          statusCode: 409,
          body: jsonEncode({'ok': false, 'code': 'HMAC_ALREADY_BOOTSTRAPPED'}),
        );
      }
      final err = _verify(
        method: 'POST',
        uri: uri,
        rawBody: rawBody,
        headers: headers,
        secret: RelayRequestSigner.deriveBootstrapHmacKey(expectedAdminToken),
      );
      if (err != null) return err;
      activeAdminHmacSecret = 'ktas_bootstrapped_admin_secret_12345';
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'adminHmacSecret': activeAdminHmacSecret,
          'serverTimeMs': serverNowMs,
        }),
      );
    }

    if (activeAdminHmacSecret == null) {
      return SalesRelayHttpResponse(
        statusCode: 401,
        body: jsonEncode({
          'ok': false,
          'code': 'HMAC_BOOTSTRAP_REQUIRED',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    final err = _verify(
      method: 'POST',
      uri: uri,
      rawBody: rawBody,
      headers: headers,
      secret: activeAdminHmacSecret!,
    );
    if (err != null) return err;

    if (uri.path.endsWith('/pairing-codes')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'pairingCode': 'ABCD-9876',
          'deviceCode': 'S01',
          'expiresAt': DateTime.now().add(const Duration(minutes: 10)).toIso8601String(),
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    if (uri.path.endsWith('/legacy-token')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'allowLegacyFallback': true,
          'legacyToken': 'ktlg_test_1',
          'legacyHmacSecret': 'ktls_test_hmac_1',
          'serverTimeMs': serverNowMs,
        }),
      );
    }
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'ok': true,
        'snapshotVersion': 3,
        'serverTimeMs': serverNowMs,
      }),
    );
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
    SecretVault.resetTestConfiguration();
  });

  group('Phase 3 Batch 3 — Admin POS HMAC-SHA256, Clock Drift Calibration & SecretVault', () {
    test('Stores relayHmacSecret in SecretVault (never SQLite/backup), auto-bootstraps once, signs all routes & calibrates +1h clock skew', () async {
      final vault = SoftwareAesGcmSecretVault(
        Uint8List.fromList(List.filled(32, 21)),
      );
      SecretVault.configureForTesting(vault);

      final tmpDir = await Directory.systemTemp.createTemp('kt_adm_b3_');
      final dbPath = '${tmpDir.path}/adm_b3.db';
      final bakDir = '${tmpDir.path}/backups';

      try {
        await DatabaseHelper.instance.openTestDatabase(path: dbPath);
        final dao = SalesRelayDao();
        const adminTok = 'adm_tok_b3_verified';

        await dao.saveConfig(
          const SalesRelayConfig(
            storeId: 'TOKO-B3',
            relayUrl: 'https://relay.example.workers.dev',
            relayToken: adminTok,
          ),
        );

        // Server starts awaiting bootstrap AND 1 hour ahead of local clock!
        final serverClock =
            DateTime.now().millisecondsSinceEpoch + (60 * 60 * 1000);
        final transport = _HmacVerifyingAdminTransport(
          expectedAdminToken: adminTok,
          activeAdminHmacSecret: null,
          initialServerNowMs: serverClock,
        );
        final service = SalesRelayService(dao: dao, transport: transport);

        // Full sync triggers: 401 HMAC_BOOTSTRAP_REQUIRED -> bootstrap (with clock skew retry!) -> saves secret to Vault -> completes sync!
        final syncRes = await service.syncFullWithRelay(await dao.getConfig());
        expect(syncRes.snapshotVersion, 3);
        expect(transport.bootstrapCalls, 1);

        final savedCfg = await dao.getConfig();
        expect(savedCfg.relayHmacSecret, 'ktas_bootstrapped_admin_secret_12345');

        // Verify SQLite store_settings contains ZERO plaintext token or HMAC secret
        final rawDb = await DatabaseHelper.instance.database;
        final rawRows = await rawDb.query(
          'store_settings',
          where: "key IN ('sales_relay_token', 'sales_relay_hmac_secret')",
        );
        expect(rawRows, isEmpty);

        // Subsequent pairing code & legacy token calls succeed with unique nonces & calibrated clock
        final pc = await service.createPairingCode(
          savedCfg,
          salesUserId: 2,
          salespersonName: 'Andi',
        );
        expect(pc.pairingCode, 'ABCD-9876');

        final leg = await service.configureLegacyToken(
          savedCfg,
          allowLegacyFallback: true,
          rotateToken: true,
        );
        expect(leg.legacyToken, 'ktlg_test_1');
        expect(leg.legacyHmacSecret, 'ktls_test_hmac_1');

        // Inject rogue plaintext sales_relay_hmac_secret row & confirm BackupService scrubs it from .ktbak
        await rawDb.insert('store_settings', {
          'key': 'sales_relay_hmac_secret',
          'value': 'rogue-hmac-must-be-scrubbed',
        });
        final bak = await BackupService.createEncryptedBackup(
          customPrimaryDir: bakDir,
          verifyImmediately: false,
          minFreeSpaceBytes: 0,
        );
        expect(bak.success, isTrue);
        final dec = await BackupService.decryptBackupEnvelope(
          await File(bak.backupFilePath!).readAsBytes(),
        );
        final probePath = '${tmpDir.path}/probe.db';
        await File(probePath).writeAsBytes(dec.plainBytes, flush: true);
        final probeDb = await databaseFactoryFfi.openDatabase(probePath);
        try {
          expect(
            await probeDb.query(
              'store_settings',
              where: "key = 'sales_relay_hmac_secret'",
            ),
            isEmpty,
          );
        } finally {
          await probeDb.close();
        }
      } finally {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    });
  });
}
