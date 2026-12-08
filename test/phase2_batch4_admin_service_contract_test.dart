import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:kasirtoko/database/db_helper.dart';
import 'package:kasirtoko/database/sales_relay_dao.dart';
import 'package:kasirtoko/models/product.dart';
import 'package:kasirtoko/models/user.dart';
import 'package:kasirtoko/services/sales_relay_service.dart';

class _ScriptedAdminTransport implements SalesRelayHttpTransport {
  final List<({Uri uri, Map<String, dynamic> body, Map<String, String> headers})> posts = [];
  final List<({Uri uri, Map<String, String> headers})> gets = [];
  SalesRelayHttpResponse Function(Uri uri, Map<String, dynamic> body)? onPost;
  SalesRelayHttpResponse Function(Uri uri)? onGet;

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    posts.add((uri: uri, body: body, headers: headers));
    if (onPost != null) return onPost!(uri, body);
    return const SalesRelayHttpResponse(statusCode: 200, body: '{"ok":true,"snapshotVersion":1}');
  }

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    gets.add((uri: uri, headers: headers));
    if (onGet != null) return onGet!(uri);
    return const SalesRelayHttpResponse(statusCode: 200, body: '{"ok":true,"events":[],"nextCursor":0,"hasMore":false}');
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  tearDown(() async {
    await DatabaseHelper.instance.closeTestDatabase();
  });

  group('Phase 2 Batch 4 — Admin SalesRelayService Worker Contract Tests', () {
    test('Publishes per-sales targetKey snapshots without costPrice & coordinates pairing/revoke with Worker', () async {
      final db = DatabaseHelper.instance;
      await db.openTestDatabase();
      final dao = SalesRelayDao(dbHelper: db);
      final transport = _ScriptedAdminTransport();
      final service = SalesRelayService(dao: dao, transport: transport);

      final raw = await db.database;
      final salesA = await raw.insert('users', {
        'name': 'Andi Sales',
        'username': 'andi',
        'password_hash': 'h',
        'password_salt': 's',
        'pin_hash': 'ph',
        'pin_salt': 'ps',
        'role': AppRoles.sales,
        'is_active': 1,
      });
      await dao.registerOrBindSalesDevice(
        deviceId: 'dev-a1',
        salesUserId: salesA,
        deviceCode: 'SL01',
      );
      final pid = await db.insertProduct(
        ProductModel(
          code: 'P-1',
          name: 'Produk 1',
          costPrice: 50000,
          sellingPrice: 70000,
          stock: 30,
          baseUnit: 'Pcs',
        ),
      );
      await dao.dispatchLoadToSalesVan([(productId: pid, qty: 10)], salesUserId: salesA);

      const cfg = SalesRelayConfig(
        storeId: 'TOKO-1',
        storeName: 'Toko Satu',
        relayUrl: 'https://relay.example.workers.dev',
        relayToken: 'tok-admin',
      );

      // 1. Create pairing code
      transport.onPost = (uri, body) {
        if (uri.path.endsWith('/pairing-codes')) {
          return SalesRelayHttpResponse(
            statusCode: 200,
            body: jsonEncode({
              'ok': true,
              'pairingCode': 'ABCD-2345',
              'deviceCode': 'SL01',
              'expiresAt': '2026-12-05T00:00:00.000Z',
            }),
          );
        }
        return const SalesRelayHttpResponse(
          statusCode: 200,
          body: '{"ok":true,"snapshotVersion":2}',
        );
      };
      final pc = await service.createPairingCode(
        cfg,
        salesUserId: salesA,
        salespersonName: 'Andi Sales',
        deviceCode: 'SL01',
      );
      expect(pc.pairingCode, 'ABCD-2345');

      // 2. Publish partitioned snapshot for salesA
      final pubRes = await service.publishSnapshot(cfg, salesUserId: salesA);
      expect(pubRes.snapshotVersion, 2);
      expect(pubRes.loadCount, 1);
      final snapPost = transport.posts.last;
      expect(snapPost.body['targetKey'], 'sales:$salesA');
      expect(snapPost.body['salesUserId'], salesA);
      final postedItems = ((snapPost.body['snapshot'] as Map)['loadItems'] as List);
      expect((postedItems.single as Map).containsKey('costPrice'), isFalse);

      // 3. Revoke remote device & sync local sales_devices
      transport.onPost = (uri, body) => const SalesRelayHttpResponse(
        statusCode: 200,
        body: '{"ok":true,"revokedCount":1}',
      );
      await service.revokeRemoteDevice(cfg, deviceId: 'dev-a1');
      final devs = await dao.getSalesDevices(salesUserId: salesA);
      expect(devs.single.status, 'revoked');
    });
  });
}
