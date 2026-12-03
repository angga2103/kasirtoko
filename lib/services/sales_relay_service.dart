import 'dart:convert';
import 'dart:io';

import '../database/sales_relay_dao.dart';

/// Respons HTTP sederhana untuk komunikasi dengan Server Relay Sales.
class SalesRelayHttpResponse {
  final int statusCode;
  final String body;

  const SalesRelayHttpResponse({
    required this.statusCode,
    required this.body,
  });

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
}

/// Kontrak transport HTTP agar layanan sinkronisasi Admin mudah diuji.
abstract class SalesRelayHttpTransport {
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  });

  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  });
}

/// Implementasi default berbasis `dart:io` `HttpClient`.
class IoSalesRelayHttpTransport implements SalesRelayHttpTransport {
  final Duration timeout;

  const IoSalesRelayHttpTransport({
    this.timeout = const Duration(seconds: 15),
  });

  @override
  Future<SalesRelayHttpResponse> get(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      headers.forEach(request.headers.set);
      final response = await request.close().timeout(timeout);
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      return SalesRelayHttpResponse(statusCode: response.statusCode, body: body);
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<SalesRelayHttpResponse> postJson(
    Uri uri,
    Map<String, dynamic> body, {
    Map<String, String> headers = const {},
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final request = await client.postUrl(uri).timeout(timeout);
      request.headers.contentType = ContentType.json;
      headers.forEach(request.headers.set);
      request.write(jsonEncode(body));
      final response = await request.close().timeout(timeout);
      final responseBody =
          await utf8.decoder.bind(response).join().timeout(timeout);
      return SalesRelayHttpResponse(
        statusCode: response.statusCode,
        body: responseBody,
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Ringkasan hasil sinkronisasi Admin <-> Relay Sales.
class AdminRelaySyncResult {
  final int pulledAppliedCount;
  final int skippedDuplicateCount;
  final int ackedCount;
  final int snapshotVersion;
  final int publishedLoadCount;
  final int publishedCustomerCount;
  final String message;

  const AdminRelaySyncResult({
    required this.pulledAppliedCount,
    required this.skippedDuplicateCount,
    required this.ackedCount,
    required this.snapshotVersion,
    required this.publishedLoadCount,
    required this.publishedCustomerCount,
    required this.message,
  });
}

/// Layanan sisi Admin (`KasirToko`) untuk:
/// 1. Mengambil & menerapkan antrean transaksi/tagihan/retur Sales secara idempoten.
/// 2. Mengirim ACK ke Worker D1 agar antrean pending bersih.
/// 3. Mengunggah snapshot terbaru muatan van & saldo piutang pelanggan.
class SalesRelayService {
  final SalesRelayDao _dao;
  final SalesRelayHttpTransport _transport;
  Future<AdminRelaySyncResult>? _inFlight;

  SalesRelayService({
    SalesRelayDao? dao,
    SalesRelayHttpTransport? transport,
  }) : _dao = dao ?? SalesRelayDao(),
       _transport = transport ?? const IoSalesRelayHttpTransport();

  Uri _buildEndpoint(String baseUrl, String path, [Map<String, String>? query]) {
    final normalized = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.parse(normalized);
    final joinedPath = parsed.path.endsWith('/')
        ? '${parsed.path}${path.replaceFirst(RegExp(r'^/+'), '')}'
        : '${parsed.path}$path';
    return parsed.replace(path: joinedPath, queryParameters: query);
  }

  Map<String, String> _authHeaders(SalesRelayConfig config) {
    final token = config.relayToken.trim();
    return {
      'x-relay-token': token,
      'authorization': 'Bearer $token',
      'accept': 'application/json',
    };
  }

  /// Menarik pending outbox dari Relay, menerapkan ke DB Admin, lalu ACK ke
  /// server dalam siklus yang aman dan idempoten.
  Future<SalesRelayApplyResult> pullApplyAndAckOutbox(
    SalesRelayConfig config, {
    int userId = 1,
    String userName = 'Admin',
  }) async {
    if (!config.isConfigured) {
      throw StateError('Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.');
    }

    final getUri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/outbox',
      {'storeId': config.storeId, 'status': 'pending'},
    );
    final res = await _transport.get(getUri, headers: _authHeaders(config));
    final decoded = _tryDecodeMap(res.body);
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengambil antrean sales: $err');
    }

    final rawEvents = (decoded['events'] as List?) ?? const [];
    final events = rawEvents
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    final applyResult = await _dao.applyRelayOutboxEvents(
      events,
      userId: userId,
      userName: userName,
    );

    if (applyResult.ackableEventIds.isNotEmpty) {
      final ackUri = _buildEndpoint(config.relayUrl, '/api/v1/relay/ack');
      final ackRes = await _transport.postJson(
        ackUri,
        {
          'storeId': config.storeId,
          'deviceId': 'admin-kasirtoko',
          'eventIds': applyResult.ackableEventIds,
        },
        headers: _authHeaders(config),
      );
      if (!ackRes.isSuccess) {
        final ackErr = _tryDecodeMap(ackRes.body)?['error']?.toString() ??
            'HTTP ${ackRes.statusCode}';
        throw StateError('Data tersimpan di Admin, namun ACK ke relay gagal: $ackErr');
      }
    }

    return applyResult;
  }

  /// Mengunggah snapshot muatan kanvas & saldo piutang pelanggan ke Relay D1.
  Future<({int snapshotVersion, int loadCount, int customerCount})>
  publishSnapshot(SalesRelayConfig config) async {
    if (!config.isConfigured) {
      throw StateError('Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.');
    }

    final snapshot = await _dao.buildSnapshotPayload();
    final postUri = _buildEndpoint(config.relayUrl, '/api/v1/relay/snapshot');
    final res = await _transport.postJson(
      postUri,
      {
        'storeId': config.storeId,
        'storeName': config.storeName,
        'deviceId': 'admin-kasirtoko',
        'snapshot': snapshot,
      },
      headers: _authHeaders(config),
    );
    final decoded = _tryDecodeMap(res.body);
    if (!res.isSuccess) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengunggah snapshot toko: $err');
    }

    final serverVersion =
        (decoded?['snapshotVersion'] as num?)?.toInt() ??
        (config.lastSnapshotVersion + 1);
    await _dao.saveConfig(
      config.copyWith(
        lastSyncedAt: DateTime.now(),
        lastSnapshotVersion: serverVersion,
      ),
    );

    final loads = (snapshot['loadItems'] as List?)?.length ?? 0;
    final customers = (snapshot['customers'] as List?)?.length ?? 0;
    return (
      snapshotVersion: serverVersion,
      loadCount: loads,
      customerCount: customers,
    );
  }

  /// Sinkronisasi penuh dua arah (Tarik + Terapkan + ACK dulu, lalu Terbitkan
  /// Snapshot terbaru) dengan proteksi single-flight.
  Future<AdminRelaySyncResult> syncFullWithRelay(
    SalesRelayConfig config, {
    int userId = 1,
    String userName = 'Admin',
  }) {
    final active = _inFlight;
    if (active != null) return active;

    final future = _runSync(
      config,
      userId: userId,
      userName: userName,
    ).whenComplete(() {
      _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<AdminRelaySyncResult> _runSync(
    SalesRelayConfig config, {
    required int userId,
    required String userName,
  }) async {
    final applyResult = await pullApplyAndAckOutbox(
      config,
      userId: userId,
      userName: userName,
    );
    final published = await publishSnapshot(config);

    return AdminRelaySyncResult(
      pulledAppliedCount: applyResult.appliedCount,
      skippedDuplicateCount: applyResult.skippedDuplicateCount,
      ackedCount: applyResult.ackableEventIds.length,
      snapshotVersion: published.snapshotVersion,
      publishedLoadCount: published.loadCount,
      publishedCustomerCount: published.customerCount,
      message:
          'Sinkronisasi Sales selesai: ${applyResult.appliedCount} transaksi baru diterima, '
          'snapshot v${published.snapshotVersion} (${published.loadCount} muatan & '
          '${published.customerCount} pelanggan) terbit.',
    );
  }

  Map<String, dynamic>? _tryDecodeMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
