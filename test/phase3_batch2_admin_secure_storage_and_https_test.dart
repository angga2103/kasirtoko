import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/services/backup_service.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';
import 'package:kasirtoko/services/secret_vault.dart';
import 'package:kasirtoko/utils/relay_url_validator.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FaultInjectableAdminVault implements SecretVault {
  final Map<String, String> records = {};
  bool failOnPut = false;
  bool failOnGet = false;
  bool corruptReadback = false;

  @override
  Future<String> wrapSecret(String plaintext) async => 'mockwrap:$plaintext';

  @override
  Future<String> unwrapSecret(String envelope) async =>
      envelope.replaceFirst('mockwrap:', '');

  @override
  Future<void> putRecord(String key, String value) async {
    if (failOnPut) {
      throw StateError('Simulated Android Keystore put failure');
    }
    records[key] = value;
  }

  @override
  Future<String?> getRecord(String key) async {
    if (failOnGet) {
      throw StateError('Simulated Android Keystore read failure');
    }
    if (corruptReadback) return 'mismatched-secret';
    return records[key];
  }

  @override
  Future<void> deleteRecord(String key) async {
    records.remove(key);
  }
}

class _RejectNetworkTransport implements SalesRelayHttpTransport {
  int callCount = 0;

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    callCount += 1;
    return const SalesRelayHttpResponse(statusCode: 200, body: '{"ok":true}');
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    callCount += 1;
    return SalesRelayHttpResponse(
      statusCode: 200,
      body: jsonEncode({
        'ok': true,
        'allowLegacyFallback': body['allowLegacyFallback'] == true,
        'legacyToken': 'ktlg_mock_123456',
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

  group('Phase 3 Batch 2 — Admin SEC-C03 SecretVault Migration, Backup Scrubbing & SEC-H04 HTTPS', () {
    test('Migrates plaintext sales_relay_token to SecretVault, scrubs SQLite plaintext, handles failures & force close safely', () async {
      final vault = _FaultInjectableAdminVault();
      SecretVault.configureForTesting(vault);

      final tmpDir = await Directory.systemTemp.createTemp('kt_admin_b2_');
      final dbPath = '${tmpDir.path}/admin_b2.db';

      try {
        await DatabaseHelper.instance.openTestDatabase(path: dbPath);
        final db = await DatabaseHelper.instance.database;
        final dao = SalesRelayDao();
        await dao.ensureTables(db);

        const adminSecret = 'adm_tok_super_secret_888999';
        await db.insert('store_settings', {
          'key': 'sales_relay_store_id',
          'value': 'TOKO-ADM-1',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await db.insert('store_settings', {
          'key': 'sales_relay_url',
          'value': 'https://relay.example.workers.dev',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        await db.insert('store_settings', {
          'key': 'sales_relay_token',
          'value': adminSecret,
        }, conflictAlgorithm: ConflictAlgorithm.replace);

        // Simulate failure first: failOnPut -> retains plaintext token safely
        vault.failOnPut = true;
        final failedCfg = await dao.getConfig();
        expect(failedCfg.tokenStorageMigrated, isFalse);
        expect(failedCfg.tokenRecoveryStatus, contains('TOKEN_MIGRATION_FAILED'));
        expect(failedCfg.tokenRecoveryStatus.contains(adminSecret), isFalse);
        expect(failedCfg.relayToken, adminSecret);
        final rawStillThere = await db.query(
          'store_settings',
          where: "key = 'sales_relay_token'",
        );
        expect(rawStillThere.length, 1);

        // Now fix vault, simulate force-close mid-migration right before delete
        vault.failOnPut = false;
        dao.debugBeforeDeleteLegacyTokenHook = () {
          throw StateError('SIMULATED_ADMIN_FORCE_CLOSE');
        };
        await expectLater(dao.getConfig(), throwsStateError);
        expect(vault.records[SalesRelayDao.vaultRelayTokenKey], adminSecret);

        // Reopen & resume cleanly
        dao.debugBeforeDeleteLegacyTokenHook = null;
        await DatabaseHelper.instance.closeTestDatabase();
        await DatabaseHelper.instance.openTestDatabase(
          path: dbPath,
          deleteIfExists: false,
        );
        final cfgOk = await SalesRelayDao().getConfig();
        expect(cfgOk.relayToken, adminSecret);
        expect(cfgOk.tokenStorageMigrated, isTrue);
        expect(cfgOk.tokenRecoveryStatus, isEmpty);

        final reopenedDb = await DatabaseHelper.instance.database;
        expect(
          await reopenedDb.query('store_settings', where: "key = 'sales_relay_token'"),
          isEmpty,
        );
      } finally {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    });

    test('BackupService scrubs leftover plaintext sales_relay_token when creating encrypted .ktbak backup', () async {
      final vault = SoftwareAesGcmSecretVault(Uint8List.fromList(List.filled(32, 9)));
      SecretVault.configureForTesting(vault);

      final tmpDir = await Directory.systemTemp.createTemp('kt_admin_bak_b2_');
      final dbPath = '${tmpDir.path}/admin_bak.db';
      final backupDir = '${tmpDir.path}/backups';

      try {
        await DatabaseHelper.instance.openTestDatabase(path: dbPath);
        final db = await DatabaseHelper.instance.database;
        await db.insert('store_settings', {
          'key': 'sales_relay_token',
          'value': 'plaintext-must-not-enter-ktbak',
        }, conflictAlgorithm: ConflictAlgorithm.replace);

        final res = await BackupService.createEncryptedBackup(
          backupType: 'manual',
          customPrimaryDir: backupDir,
          verifyImmediately: false,
          minFreeSpaceBytes: 0,
        );
        expect(res.success, isTrue, reason: res.message);

        final encBytes = await File(res.backupFilePath!).readAsBytes();
        final dec = await BackupService.decryptBackupEnvelope(encBytes);
        final probePath = '${tmpDir.path}/probe_dec.db';
        await File(probePath).writeAsBytes(dec.plainBytes, flush: true);

        final probeDb = await databaseFactoryFfi.openDatabase(probePath);
        try {
          final leaked = await probeDb.query(
            'store_settings',
            where: "key = 'sales_relay_token'",
          );
          expect(leaked, isEmpty);
        } finally {
          await probeDb.close();
        }
      } finally {
        await DatabaseHelper.instance.closeTestDatabase();
        if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      }
    });

    test('SEC-H04 Admin: Rejects http:// across Validator, SalesRelayDao, SalesRelayService & AndroidManifest, supports legacy token API', () async {
      final vault = _FaultInjectableAdminVault();
      SecretVault.configureForTesting(vault);
      await DatabaseHelper.instance.openTestDatabase();

      expect(
        () => RelayUrlValidator.requireHttpsUri('http://relay.example.com'),
        throwsStateError,
      );

      final dao = SalesRelayDao();
      await expectLater(
        dao.saveConfig(
          const SalesRelayConfig(
            storeId: 'TOKO-1',
            relayUrl: 'http://relay.example.com',
            relayToken: 'adm-tok-123',
          ),
        ),
        throwsStateError,
      );

      final transport = _RejectNetworkTransport();
      final service = SalesRelayService(dao: dao, transport: transport);
      await expectLater(
        service.createPairingCode(
          const SalesRelayConfig(
            storeId: 'TOKO-1',
            relayUrl: 'http://relay.example.com',
            relayToken: 'adm-tok-123',
          ),
          salesUserId: 2,
          salespersonName: 'Budi',
        ),
        throwsStateError,
      );
      expect(transport.callCount, 0);

      final legacyRes = await service.configureLegacyToken(
        const SalesRelayConfig(
          storeId: 'TOKO-1',
          relayUrl: 'https://relay.example.workers.dev',
          relayToken: 'adm-tok-123',
        ),
        allowLegacyFallback: true,
        rotateToken: true,
      );
      expect(legacyRes.allowLegacyFallback, isTrue);
      expect(legacyRes.legacyToken, 'ktlg_mock_123456');
      expect(transport.callCount, 1);

      final manifestXml = await File('android/app/src/main/AndroidManifest.xml').readAsString();
      expect(manifestXml, contains('android:usesCleartextTraffic="false"'));
    });
  });
}
