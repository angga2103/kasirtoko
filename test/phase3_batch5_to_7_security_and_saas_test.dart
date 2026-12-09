import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/services/backup_service.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Batch5To7AdminTransport implements SalesRelayHttpTransport {
  final List<List<String>> ackBatches = <List<String>>[];
  Map<String, dynamic>? lastSnapshotBody;
  bool rotated = false;
  int pendingEventCount;

  _Batch5To7AdminTransport({this.pendingEventCount = 245});

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (uri.path.endsWith('/subscription-status')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'storeId': 'TOKO-ADM-B7',
          'subscriptionPlan': 'enterprise-10',
          'subscriptionStatus': 'grace',
          'isCloudSyncAllowed': true,
          'isGracePeriod': true,
          'activeSalesDevices': 3,
          'maxActiveSalesDevices': 10,
          'serverTimeMs': nowMs,
        }),
      );
    }
    if (uri.path.endsWith('/security-events')) {
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'storeId': 'TOKO-ADM-B7',
          'events': [
            {
              'id': 1,
              'eventType': 'PAIRING_LOCKED_OUT',
              'details': 'Lockout active [REDACTED_SECRET]',
              'httpStatus': 429,
            },
          ],
          'serverTimeMs': nowMs,
        }),
      );
    }
    if (uri.path.endsWith('/outbox')) {
      final afterId = int.tryParse(uri.queryParameters['afterId'] ?? '0') ?? 0;
      if (afterId >= pendingEventCount) {
        return SalesRelayHttpResponse(
          statusCode: 200,
          body: jsonEncode({
            'ok': true,
            'events': const [],
            'nextCursor': afterId,
            'hasMore': false,
            'serverTimeMs': nowMs,
          }),
        );
      }
      // Simulate 245 valid customer_upsert events so Admin chunks ACK into 200 + 45!
      final events = List<Map<String, dynamic>>.generate(
        pendingEventCount,
        (i) => {
          'cursorId': i + 1,
          'eventId': 'evt-bulk-${i + 1}',
          'deviceId': 'dev-1',
          'salesUserId': 0,
          'salespersonName': 'Sales',
          'eventType': 'customer_upsert',
          'payload': {
            'id': 'CUST-BULK-${i + 1}',
            'name': 'Pelanggan Bulk ${i + 1}',
            'phone': '0812000${i + 1}',
          },
        },
      );
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'events': events,
          'nextCursor': pendingEventCount,
          'hasMore': false,
          'serverTimeMs': nowMs,
        }),
      );
    }
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({'ok': true, 'devices': const [], 'serverTimeMs': nowMs}),
    );
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (uri.path.endsWith('/ack')) {
      final ids = (body['eventIds'] as List).map((e) => e.toString()).toList();
      if (ids.length > 200) {
        return SalesRelayHttpResponse(
          statusCode: 413,
          body: jsonEncode({
            'ok': false,
            'code': 'BATCH_TOO_LARGE',
            'error': 'Maksimal 200 eventIds per permintaan ACK.',
            'serverTimeMs': nowMs,
          }),
        );
      }
      ackBatches.add(ids);
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'ackedCount': ids.length,
          'serverTimeMs': nowMs,
        }),
      );
    }
    if (uri.path.endsWith('/snapshot')) {
      lastSnapshotBody = body;
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'snapshotVersion': 5,
          'serverTimeMs': nowMs,
        }),
      );
    }
    if (uri.path.endsWith('/admin/rotate-token')) {
      rotated = true;
      return SalesRelayHttpResponse(
        statusCode: 200,
        body: jsonEncode({
          'ok': true,
          'adminToken': 'ktad_rotated_new_admin_token_999',
          'adminHmacSecret': 'ktas_rotated_new_admin_hmac_99999999',
          'tokenVersion': 2,
          'serverTimeMs': nowMs,
        }),
      );
    }
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({'ok': true, 'upsertedCount': 1, 'serverTimeMs': nowMs}),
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

  test(
    'Phase 3 Batches 4-7 Admin: Chunks ACK <= 200, sends ifMatchVersion, rotates Admin token into SecretVault, parses SaaS Sales-only quota, and guards legacy .db restore',
    () async {
      final vault = SoftwareAesGcmSecretVault(
        Uint8List.fromList(List.filled(32, 42)),
      );
      SecretVault.configureForTesting(vault);

      final tmpDir = await Directory.systemTemp.createTemp('kt_adm_b57_');
      final liveDbPath = '${tmpDir.path}/live_adm.db';
      final legacyPlainDbPath = '${tmpDir.path}/legacy_plain.db';
      final bakDir = '${tmpDir.path}/safety_bak';

      try {
        await DatabaseHelper.instance.openTestDatabase(path: liveDbPath);
        await DatabaseHelper.instance.insertProduct(
          ProductModel(
            code: 'ADM-P1',
            name: 'Beras Super 5kg',
            costPrice: 60000,
            sellingPrice: 72000,
            stock: 25,
            baseUnit: 'Sak',
          ),
        );

        final dao = SalesRelayDao();
        const initialCfg = SalesRelayConfig(
          storeId: 'TOKO-ADM-B7',
          storeName: 'Toko Admin B7',
          relayUrl: 'https://relay.example.workers.dev',
          relayToken: 'adm_initial_tok_b7',
          relayHmacSecret: 'ktas_initial_hmac_secret_b7_123456',
        );
        await dao.saveConfig(initialCfg);

        final transport = _Batch5To7AdminTransport(pendingEventCount: 245);
        final service = SalesRelayService(dao: dao, transport: transport);

        // 1. SEC-H03: 245 ackable events must be chunked into [200, 45] without hitting 413!
        final applyRes = await service.pullApplyAndAckOutbox(initialCfg);
        expect(applyRes.ackableEventIds.length, 245);
        expect(transport.ackBatches.length, 2);
        expect(transport.ackBatches[0].length, 200);
        expect(transport.ackBatches[1].length, 45);

        // 2. SEC-M03: Optimistic concurrency ifMatchVersion passed to POST /snapshot
        final snapRes = await service.publishSnapshot(
          initialCfg,
          salesUserId: 10,
          ifMatchVersion: 4,
        );
        expect(snapRes.snapshotVersion, 5);
        expect(transport.lastSnapshotBody?['ifMatchVersion'], 4);

        // 3. SEC-M04 & SEC-I01: Security telemetry & SaaS Sales-only quota status
        final secEvents = await service.fetchSecurityEvents(initialCfg);
        expect(secEvents.single['eventType'], 'PAIRING_LOCKED_OUT');

        final subStatus = await service.fetchSubscriptionStatus(initialCfg);
        expect(subStatus.subscriptionPlan, 'enterprise-10');
        expect(subStatus.isGracePeriod, isTrue);
        expect(subStatus.activeSalesDevices, 3);
        expect(subStatus.maxActiveSalesDevices, 10);

        // 4. SEC-M01: Rotate Admin token -> stored in SecretVault, ZERO plaintext in SQLite
        final rotatedCfg = await service.rotateAdminToken(initialCfg);
        expect(transport.rotated, isTrue);
        expect(rotatedCfg.relayToken, 'ktad_rotated_new_admin_token_999');
        expect(
          rotatedCfg.relayHmacSecret,
          'ktas_rotated_new_admin_hmac_99999999',
        );
        final rawDb = await DatabaseHelper.instance.database;
        expect(
          await rawDb.query(
            'store_settings',
            where: "key IN ('sales_relay_token', 'sales_relay_hmac_secret')",
          ),
          isEmpty,
        );

        // 5. SEC-M03: Legacy unencrypted .db restore is blocked by default, and scrubs tokens when confirmed
        await rawDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        await File(liveDbPath).copy(legacyPlainDbPath);
        final legacyDb = await databaseFactoryFfi.openDatabase(
          legacyPlainDbPath,
        );
        await legacyDb.insert('store_settings', {
          'key': 'sales_relay_token',
          'value': 'plaintext_token_inside_old_db',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await legacyDb.close();

        final blockedLegacyRestore = await BackupService.restoreFromFilePath(
          legacyPlainDbPath,
          safetyBackupDir: bakDir,
        );
        expect(blockedLegacyRestore.success, isFalse);
        expect(
          blockedLegacyRestore.message,
          contains('LEGACY_UNENCRYPTED_DB_WARNING'),
        );

        final confirmedLegacyRestore = await BackupService.restoreFromFilePath(
          legacyPlainDbPath,
          safetyBackupDir: bakDir,
          allowLegacyUnencryptedDb: true,
        );
        expect(confirmedLegacyRestore.success, isTrue);

        // Verify plaintext token inside the legacy .db was scrubbed upon restore!
        final reopenedLive = await DatabaseHelper.instance.database;
        expect(
          await reopenedLive.query(
            'store_settings',
            where: "key = 'sales_relay_token'",
          ),
          isEmpty,
        );
      } finally {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
    },
  );
}
