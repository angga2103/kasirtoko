import 'dart:convert';
import 'dart:io';

import '../database/sales_relay_dao.dart';
import '../utils/relay_request_signer.dart';
import '../utils/relay_url_validator.dart';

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
    RelayUrlValidator.requireHttpsUri(uri.toString());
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
    RelayUrlValidator.requireHttpsUri(uri.toString());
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

/// Status lisensi SaaS & kuota perangkat Sales aktif per toko (`SEC-I01`).
/// Patuh penuh terhadap Google Play Payments Policy (tanpa tautan pembayaran eksternal).
class RelaySubscriptionStatus {
  final String storeId;
  final String subscriptionPlan;
  final String subscriptionStatus;
  final bool isCloudSyncAllowed;
  final bool isGracePeriod;
  final String? expiresAt;
  final String? graceUntil;
  final int activeSalesDevices;
  final int maxActiveSalesDevices;

  const RelaySubscriptionStatus({
    required this.storeId,
    required this.subscriptionPlan,
    required this.subscriptionStatus,
    required this.isCloudSyncAllowed,
    required this.isGracePeriod,
    this.expiresAt,
    this.graceUntil,
    required this.activeSalesDevices,
    required this.maxActiveSalesDevices,
  });

  factory RelaySubscriptionStatus.fromJson(Map<String, dynamic> json) {
    return RelaySubscriptionStatus(
      storeId: (json['storeId'] ?? '').toString(),
      subscriptionPlan: (json['subscriptionPlan'] ?? 'pro').toString(),
      subscriptionStatus: (json['subscriptionStatus'] ?? 'active').toString(),
      isCloudSyncAllowed: json['isCloudSyncAllowed'] != false,
      isGracePeriod: json['isGracePeriod'] == true,
      expiresAt: json['expiresAt']?.toString(),
      graceUntil: json['graceUntil']?.toString(),
      activeSalesDevices: (json['activeSalesDevices'] as num?)?.toInt() ?? 0,
      maxActiveSalesDevices:
          (json['maxActiveSalesDevices'] as num?)?.toInt() ?? 10,
    );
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
  final int publishedSalesCount;
  final String message;

  const AdminRelaySyncResult({
    required this.pulledAppliedCount,
    required this.skippedDuplicateCount,
    required this.ackedCount,
    required this.snapshotVersion,
    required this.publishedLoadCount,
    required this.publishedCustomerCount,
    this.publishedSalesCount = 1,
    required this.message,
  });
}

/// Layanan sisi Admin (`KasirToko`) untuk:
/// 1. Mengambil & menerapkan antrean transaksi/tagihan/retur Sales secara idempoten.
/// 2. Mengirim ACK ke Worker D1 agar antrean pending bersih.
/// 3. Mengunggah snapshot terbaru muatan van & saldo piutang pelanggan.
class SalesRelayService {
  static const int _maxAckBatchSize = 200;

  final SalesRelayDao _dao;
  final SalesRelayHttpTransport _transport;
  final RelayRequestSigner _signer;
  Future<AdminRelaySyncResult>? _inFlight;

  SalesRelayService({
    SalesRelayDao? dao,
    SalesRelayHttpTransport? transport,
    RelayRequestSigner? signer,
  }) : _dao = dao ?? SalesRelayDao(),
       _transport = transport ?? const IoSalesRelayHttpTransport(),
       _signer = signer ?? RelayRequestSigner();

  RelayRequestSigner get signer => _signer;

  Uri _buildEndpoint(String baseUrl, String path, [Map<String, String>? query]) {
    final parsed = RelayUrlValidator.requireHttpsUri(
      baseUrl.trim().replaceAll(RegExp(r'/+$'), ''),
    );
    final joinedPath = parsed.path.endsWith('/')
        ? '${parsed.path}${path.replaceFirst(RegExp(r'^/+'), '')}'
        : '${parsed.path}$path';
    return parsed.replace(path: joinedPath, queryParameters: query);
  }

  Map<String, String> _signedHeaders(
    SalesRelayConfig config, {
    required String method,
    required Uri uri,
    String bodyJson = '',
    String? overrideHmacSecret,
  }) {
    return _signer.buildSignedHeaders(
      token: config.relayToken,
      hmacSecret: overrideHmacSecret ?? config.relayHmacSecret,
      method: method,
      uri: uri,
      bodyJson: bodyJson,
    );
  }

  /// Kalibrasi offset waktu server melalui endpoint `/health`.
  Future<int?> calibrateClockWithServer(String relayUrl) async {
    final uri = _buildEndpoint(relayUrl, '/health');
    final res = await _transport.get(
      uri,
      headers: const {'accept': 'application/json'},
    );
    final decoded = _tryDecodeMap(res.body);
    if (_signer.calibrateFromResponseMap(decoded)) {
      return _signer.clockOffsetMs;
    }
    return null;
  }

  Future<SalesRelayConfig> _bootstrapAdminHmacSecret(
    SalesRelayConfig config,
  ) async {
    final uri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/admin/bootstrap-hmac',
    );
    final body = <String, dynamic>{'storeId': config.storeId};
    final bodyJson = jsonEncode(body);
    final bootstrapKey = RelayRequestSigner.deriveBootstrapHmacKey(
      config.relayToken,
    );

    var res = await _transport.postJson(
      uri,
      body,
      headers: _signedHeaders(
        config,
        method: 'POST',
        uri: uri,
        bodyJson: bodyJson,
        overrideHmacSecret: bootstrapKey,
      ),
    );
    var decoded = _tryDecodeMap(res.body);
    _signer.calibrateFromResponseMap(decoded);

    if (res.statusCode == 401 && decoded?['code'] == 'TIMESTAMP_EXPIRED') {
      res = await _transport.postJson(
        uri,
        body,
        headers: _signedHeaders(
          config,
          method: 'POST',
          uri: uri,
          bodyJson: bodyJson,
          overrideHmacSecret: bootstrapKey,
        ),
      );
      decoded = _tryDecodeMap(res.body);
      _signer.calibrateFromResponseMap(decoded);
    }

    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal bootstrap kunci HMAC Admin: $err');
    }

    final minted = (decoded['adminHmacSecret'] ?? '').toString().trim();
    if (minted.isEmpty) {
      throw StateError('Server tidak mengembalikan kunci HMAC Admin yang valid.');
    }

    final updated = config.copyWith(relayHmacSecret: minted);
    await _dao.saveConfig(updated);
    return updated;
  }

  Future<
    ({
      SalesRelayHttpResponse response,
      Map<String, dynamic>? decoded,
      SalesRelayConfig config,
    })
  >
  _sendSignedGet(SalesRelayConfig config, Uri uri) async {
    var activeConfig = config;
    var res = await _transport.get(
      uri,
      headers: _signedHeaders(activeConfig, method: 'GET', uri: uri),
    );
    var decoded = _tryDecodeMap(res.body);
    final calibrated = _signer.calibrateFromResponseMap(decoded);

    if (res.statusCode == 401 &&
        decoded?['code'] == 'TIMESTAMP_EXPIRED' &&
        calibrated) {
      res = await _transport.get(
        uri,
        headers: _signedHeaders(activeConfig, method: 'GET', uri: uri),
      );
      decoded = _tryDecodeMap(res.body);
      _signer.calibrateFromResponseMap(decoded);
    }

    if (res.statusCode == 401 &&
        decoded?['code'] == 'HMAC_BOOTSTRAP_REQUIRED') {
      activeConfig = await _bootstrapAdminHmacSecret(activeConfig);
      res = await _transport.get(
        uri,
        headers: _signedHeaders(activeConfig, method: 'GET', uri: uri),
      );
      decoded = _tryDecodeMap(res.body);
      _signer.calibrateFromResponseMap(decoded);
    }

    return (response: res, decoded: decoded, config: activeConfig);
  }

  Future<
    ({
      SalesRelayHttpResponse response,
      Map<String, dynamic>? decoded,
      SalesRelayConfig config,
    })
  >
  _sendSignedPost(
    SalesRelayConfig config,
    Uri uri,
    Map<String, dynamic> body,
  ) async {
    var activeConfig = config;
    final bodyJson = jsonEncode(body);
    var res = await _transport.postJson(
      uri,
      body,
      headers: _signedHeaders(
        activeConfig,
        method: 'POST',
        uri: uri,
        bodyJson: bodyJson,
      ),
    );
    var decoded = _tryDecodeMap(res.body);
    final calibrated = _signer.calibrateFromResponseMap(decoded);

    if (res.statusCode == 401 &&
        decoded?['code'] == 'TIMESTAMP_EXPIRED' &&
        calibrated) {
      res = await _transport.postJson(
        uri,
        body,
        headers: _signedHeaders(
          activeConfig,
          method: 'POST',
          uri: uri,
          bodyJson: bodyJson,
        ),
      );
      decoded = _tryDecodeMap(res.body);
      _signer.calibrateFromResponseMap(decoded);
    }

    if (res.statusCode == 401 &&
        decoded?['code'] == 'HMAC_BOOTSTRAP_REQUIRED') {
      activeConfig = await _bootstrapAdminHmacSecret(activeConfig);
      res = await _transport.postJson(
        uri,
        body,
        headers: _signedHeaders(
          activeConfig,
          method: 'POST',
          uri: uri,
          bodyJson: bodyJson,
        ),
      );
      decoded = _tryDecodeMap(res.body);
      _signer.calibrateFromResponseMap(decoded);
    }

    return (response: res, decoded: decoded, config: activeConfig);
  }

  /// Merotasi token & kunci HMAC Admin toko secara atomik (SEC-M01) dan langsung
  /// menyimpannya ke Android Keystore (`SecretVault`).
  Future<SalesRelayConfig> rotateAdminToken(SalesRelayConfig config) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/admin/rotate-token',
    );
    final call = await _sendSignedPost(config, uri, {
      'storeId': config.storeId,
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal merotasi token Admin toko: $err');
    }
    final newToken = (decoded['adminToken'] ?? '').toString().trim();
    final newHmac = (decoded['adminHmacSecret'] ?? '').toString().trim();
    if (newToken.isEmpty || newHmac.isEmpty) {
      throw StateError('Server tidak mengembalikan kredensial rotasi yang lengkap.');
    }
    final updated = call.config.copyWith(
      relayToken: newToken,
      relayHmacSecret: newHmac,
    );
    await _dao.saveConfig(updated);
    return updated;
  }

  /// Menyinkronkan daftar akun karyawan Sales aktif & nonaktif ke registri Worker (SEC-L01).
  Future<int> syncSalesRegistry(SalesRelayConfig config) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final allSales = await _dao.getActiveSalesUsers(includeInactive: true);
    if (allSales.isEmpty) return 0;
    final uri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/sales-registry',
    );
    final call = await _sendSignedPost(config, uri, {
      'storeId': config.storeId,
      'salesUsers': allSales
          .map(
            (u) => {
              'salesUserId': u.id,
              'salespersonName': u.name,
              'isActive': u.isActive,
            },
          )
          .toList(),
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal menyinkronkan registri Sales: $err');
    }
    return (decoded['upsertedCount'] as num?)?.toInt() ?? allSales.length;
  }

  /// Mengatur mode & token Legacy terpisah (hanya untuk masa transisi Fase 1).
  Future<
    ({
      bool allowLegacyFallback,
      String? legacyToken,
      String? legacyHmacSecret,
      String? sunsetAt,
    })
  >
  configureLegacyToken(
    SalesRelayConfig config, {
    required bool allowLegacyFallback,
    bool rotateToken = false,
    String? sunsetAt,
  }) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(config.relayUrl, '/api/v1/relay/legacy-token');
    final call = await _sendSignedPost(config, uri, {
      'storeId': config.storeId,
      'allowLegacyFallback': allowLegacyFallback,
      'rotateToken': rotateToken,
      if (sunsetAt != null && sunsetAt.trim().isNotEmpty)
        'legacySunsetAt': sunsetAt.trim(),
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengatur token legacy: $err');
    }
    final rawLegacyToken = decoded['legacyToken']?.toString().trim();
    final rawLegacyHmac = decoded['legacyHmacSecret']?.toString().trim();
    return (
      allowLegacyFallback: decoded['allowLegacyFallback'] == true,
      legacyToken: (rawLegacyToken != null && rawLegacyToken.isNotEmpty)
          ? rawLegacyToken
          : null,
      legacyHmacSecret: (rawLegacyHmac != null && rawLegacyHmac.isNotEmpty)
          ? rawLegacyHmac
          : null,
      sunsetAt: decoded['legacySunsetAt']?.toString(),
    );
  }

  /// Menerbitkan kode pairing sekali pakai dari Worker D1 untuk akun Sales tertentu.
  Future<({String pairingCode, String deviceCode, DateTime expiresAt})>
  createPairingCode(
    SalesRelayConfig config, {
    required int salesUserId,
    required String salespersonName,
    String deviceCode = '',
    int ttlMinutes = 10,
  }) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(config.relayUrl, '/api/v1/relay/pairing-codes');
    final call = await _sendSignedPost(config, uri, {
      'storeId': config.storeId,
      'storeName': config.storeName,
      'salesUserId': salesUserId,
      'salespersonName': salespersonName,
      if (deviceCode.trim().isNotEmpty) 'deviceCode': deviceCode.trim(),
      'ttlMinutes': ttlMinutes,
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal membuat kode pairing: $err');
    }
    return (
      pairingCode: (decoded['pairingCode'] ?? '').toString(),
      deviceCode: (decoded['deviceCode'] ?? '').toString(),
      expiresAt: DateTime.tryParse((decoded['expiresAt'] ?? '').toString()) ??
          DateTime.now().add(Duration(minutes: ttlMinutes)),
    );
  }

  /// Mengambil daftar perangkat Sales terdaftar dari Worker D1.
  Future<List<Map<String, dynamic>>> fetchRemoteDevices(
    SalesRelayConfig config,
  ) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(config.relayUrl, '/api/v1/relay/devices', {
      'storeId': config.storeId,
    });
    final call = await _sendSignedGet(config, uri);
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengambil daftar perangkat: $err');
    }
    final raw = (decoded['devices'] as List?) ?? const [];
    return raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  /// Mengambil status lisensi SaaS & penggunaan kuota khusus perangkat Sales aktif (`SEC-I01`).
  /// Perangkat Admin & kasir LAN `StafKasirtoko` tidak pernah dihitung ke dalam kuota Sales.
  Future<RelaySubscriptionStatus> fetchSubscriptionStatus(
    SalesRelayConfig config,
  ) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/subscription-status',
      {'storeId': config.storeId},
    );
    final call = await _sendSignedGet(config, uri);
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal memuat status akun Cloud Relay: $err');
    }
    return RelaySubscriptionStatus.fromJson(decoded);
  }

  /// Mengambil daftar audit telemetry keamanan terbaru untuk toko ini.
  Future<List<Map<String, dynamic>>> fetchSecurityEvents(
    SalesRelayConfig config, {
    int limit = 50,
  }) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final safeLimit = limit.clamp(1, 100);
    final uri = _buildEndpoint(
      config.relayUrl,
      '/api/v1/relay/security-events',
      {'storeId': config.storeId, 'limit': '$safeLimit'},
    );
    final call = await _sendSignedGet(config, uri);
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess || decoded == null) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengambil log keamanan relay: $err');
    }
    final raw = (decoded['events'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Mencabut akses perangkat Sales di Worker D1 dan menyinkronkannya ke DB Admin.
  Future<void> revokeRemoteDevice(
    SalesRelayConfig config, {
    required String deviceId,
    int actorUserId = 1,
    String actorName = 'Admin',
  }) async {
    if (!config.isConfigured) {
      throw StateError(
        'Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.',
      );
    }
    final uri = _buildEndpoint(config.relayUrl, '/api/v1/relay/devices/revoke');
    final call = await _sendSignedPost(config, uri, {
      'storeId': config.storeId,
      'deviceId': deviceId.trim(),
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mencabut perangkat di Relay: $err');
    }
    await _dao.revokeSalesDevice(
      deviceId,
      actorUserId: actorUserId,
      actorName: actorName,
    );
  }

  /// Menarik pending outbox dari Relay secara bertahap menggunakan cursor
  /// `afterId`, menerapkan ke DB Admin, lalu ACK ke server secara idempoten.
  Future<SalesRelayApplyResult> pullApplyAndAckOutbox(
    SalesRelayConfig config, {
    int userId = 1,
    String userName = 'Admin',
    int? salesUserId,
  }) async {
    if (!config.isConfigured) {
      throw StateError('Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.');
    }

    var activeConfig = config;
    var totalApplied = 0;
    var totalSkippedDuplicate = 0;
    var totalSkippedUnknown = 0;
    final totalAckedIds = <String>[];
    var afterId = 0;

    const maxPages = 50;
    for (var page = 0; page < maxPages; page += 1) {
      final query = <String, String>{
        'storeId': activeConfig.storeId,
        'status': 'pending',
        if (salesUserId != null && salesUserId > 0)
          'salesUserId': salesUserId.toString(),
        if (afterId > 0) 'afterId': afterId.toString(),
      };
      final getUri = _buildEndpoint(
        activeConfig.relayUrl,
        '/api/v1/relay/outbox',
        query,
      );
      final getCall = await _sendSignedGet(activeConfig, getUri);
      activeConfig = getCall.config;
      final res = getCall.response;
      final decoded = getCall.decoded;
      if (!res.isSuccess || decoded == null) {
        final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
        throw StateError('Gagal mengambil antrean sales: $err');
      }

      final rawEvents = (decoded['events'] as List?) ?? const [];
      final events = rawEvents
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (events.isEmpty) {
        break;
      }

      final applyResult = await _dao.applyRelayOutboxEvents(
        events,
        userId: userId,
        userName: userName,
      );
      totalApplied += applyResult.appliedCount;
      totalSkippedDuplicate += applyResult.skippedDuplicateCount;
      totalSkippedUnknown += applyResult.skippedUnknownCount;

      if (applyResult.ackableEventIds.isNotEmpty) {
        final ackUri = _buildEndpoint(
          activeConfig.relayUrl,
          '/api/v1/relay/ack',
        );
        for (
          var start = 0;
          start < applyResult.ackableEventIds.length;
          start += _maxAckBatchSize
        ) {
          final end =
              (start + _maxAckBatchSize < applyResult.ackableEventIds.length)
              ? start + _maxAckBatchSize
              : applyResult.ackableEventIds.length;
          final ackChunk = applyResult.ackableEventIds.sublist(start, end);
          final ackCall = await _sendSignedPost(activeConfig, ackUri, {
            'storeId': activeConfig.storeId,
            'deviceId': 'admin-kasirtoko',
            if (salesUserId != null && salesUserId > 0)
              'salesUserId': salesUserId,
            'eventIds': ackChunk,
          });
          activeConfig = ackCall.config;
          final ackRes = ackCall.response;
          if (!ackRes.isSuccess) {
            final ackErr = ackCall.decoded?['error']?.toString() ??
                'HTTP ${ackRes.statusCode}';
            throw StateError(
              'Data tersimpan di Admin, namun ACK ke relay gagal: $ackErr',
            );
          }
          totalAckedIds.addAll(ackChunk);
        }
      }

      final nextCursor = (decoded['nextCursor'] as num?)?.toInt();
      final hasMore = decoded['hasMore'] == true;
      if (!hasMore || nextCursor == null || nextCursor <= afterId) {
        break;
      }
      afterId = nextCursor;
    }

    return SalesRelayApplyResult(
      appliedCount: totalApplied,
      skippedDuplicateCount: totalSkippedDuplicate,
      skippedUnknownCount: totalSkippedUnknown,
      ackableEventIds: totalAckedIds,
    );
  }

  /// Mengunggah snapshot muatan kanvas & saldo piutang pelanggan ke Relay D1.
  Future<({int snapshotVersion, int loadCount, int customerCount})>
  publishSnapshot(
    SalesRelayConfig config, {
    int salesUserId = 0,
    int? ifMatchVersion,
  }) async {
    if (!config.isConfigured) {
      throw StateError('Isi URL Server Relay, ID Toko, dan Token Relay terlebih dahulu.');
    }

    final snapshot = await _dao.buildSnapshotPayload(salesUserId: salesUserId);
    final postUri = _buildEndpoint(config.relayUrl, '/api/v1/relay/snapshot');
    final call = await _sendSignedPost(config, postUri, {
      'storeId': config.storeId,
      'storeName': config.storeName,
      'deviceId': 'admin-kasirtoko',
      'targetKey': salesUserId > 0 ? 'sales:$salesUserId' : 'legacy:store',
      if (salesUserId > 0) 'salesUserId': salesUserId,
      if (ifMatchVersion != null) 'ifMatchVersion': ifMatchVersion,
      'snapshot': snapshot,
    });
    final res = call.response;
    final decoded = call.decoded;
    if (!res.isSuccess) {
      final err = decoded?['error']?.toString() ?? 'HTTP ${res.statusCode}';
      throw StateError('Gagal mengunggah snapshot toko: $err');
    }

    final serverVersion =
        (decoded?['snapshotVersion'] as num?)?.toInt() ??
        (call.config.lastSnapshotVersion + 1);
    await _dao.saveConfig(
      call.config.copyWith(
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

  /// Menarik daftar perangkat Sales dari Relay Worker dan menyimpannya ke
  /// tabel lokal `sales_devices` agar Admin bisa memantau perangkat offline.
  Future<int> syncDevicesFromRemote(SalesRelayConfig config) async {
    final rows = await fetchRemoteDevices(config);
    await _dao.syncDevicesFromRemoteRows(rows);
    return rows.length;
  }

  /// Menerbitkan snapshot terisolasi untuk seluruh sales aktif (dan Legacy `0`
  /// hanya bila masih ada stok legacy atau belum ada user role `sales`).
  Future<
    ({int snapshotVersion, int loadCount, int customerCount, int salesCount})
  >
  publishAllActiveSalesSnapshots(SalesRelayConfig config) async {
    final salesUsers = await _dao.getActiveSalesUsers(includeInactive: false);
    final loads = await _dao.getVanLoads();

    final targetSalesIds = <int>{for (final u in salesUsers) u.id};
    var hasLegacyActiveLoad = false;
    for (final load in loads) {
      if (load.salesUserId > 0) {
        targetSalesIds.add(load.salesUserId);
      } else if (load.remainingQty > 0 || load.returnedGoodPendingQty > 0) {
        hasLegacyActiveLoad = true;
      }
    }

    if (targetSalesIds.isEmpty) {
      // Kompatibilitas Fase 1: belum ada user role `sales`, terbitkan legacy:store.
      final single = await publishSnapshot(config, salesUserId: 0);
      return (
        snapshotVersion: single.snapshotVersion,
        loadCount: single.loadCount,
        customerCount: single.customerCount,
        salesCount: 1,
      );
    }

    final sortedIds = targetSalesIds.toList()..sort();
    if (hasLegacyActiveLoad) {
      sortedIds.add(0);
    }

    var latestConfig = config;
    var highestVersion = config.lastSnapshotVersion;
    var totalLoads = 0;
    var distinctCustomers = 0;

    for (final id in sortedIds) {
      final res = await publishSnapshot(latestConfig, salesUserId: id);
      if (res.snapshotVersion > highestVersion) {
        highestVersion = res.snapshotVersion;
      }
      totalLoads += res.loadCount;
      if (res.customerCount > distinctCustomers) {
        distinctCustomers = res.customerCount;
      }
      latestConfig = await _dao.getConfig();
    }

    return (
      snapshotVersion: highestVersion,
      loadCount: totalLoads,
      customerCount: distinctCustomers,
      salesCount: sortedIds.length,
    );
  }

  /// Sinkronisasi penuh dua arah (Tarik + Terapkan + ACK dulu, lalu Terbitkan
  /// Snapshot terbaru) dengan proteksi single-flight.
  Future<AdminRelaySyncResult> syncFullWithRelay(
    SalesRelayConfig config, {
    int userId = 1,
    String userName = 'Admin',
    int? salesUserId,
  }) {
    final active = _inFlight;
    if (active != null) return active;

    final future = _runSync(
      config,
      userId: userId,
      userName: userName,
      salesUserId: salesUserId,
    ).whenComplete(() {
      _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<SalesRelayConfig> _mergeBootstrappedHmac(SalesRelayConfig base) async {
    if (base.relayHmacSecret.trim().isNotEmpty) return base;
    final saved = await _dao.getConfig();
    if (saved.relayHmacSecret.trim().isNotEmpty) {
      return base.copyWith(relayHmacSecret: saved.relayHmacSecret);
    }
    return base;
  }

  Future<AdminRelaySyncResult> _runSync(
    SalesRelayConfig config, {
    required int userId,
    required String userName,
    int? salesUserId,
  }) async {
    var activeConfig = config;
    try {
      await syncDevicesFromRemote(activeConfig);
      activeConfig = await _mergeBootstrappedHmac(activeConfig);
    } catch (_) {
      // Endpoint `/api/v1/relay/devices` bersifat best-effort agar tetap
      // kompatibel dengan relay Worker Fase 1; kesalahan otorisasi akan tetap
      // tertangkap oleh pullApplyAndAckOutbox di bawah.
    }
    try {
      await syncSalesRegistry(activeConfig);
      activeConfig = await _mergeBootstrappedHmac(activeConfig);
    } catch (_) {
      // Best-effort agar tetap kompatibel dengan Worker lama sebelum migrasi v6.
    }

    final applyResult = await pullApplyAndAckOutbox(
      activeConfig,
      userId: userId,
      userName: userName,
      salesUserId: salesUserId,
    );
    activeConfig = await _mergeBootstrappedHmac(activeConfig);

    if (salesUserId != null) {
      final published = await publishSnapshot(
        activeConfig,
        salesUserId: salesUserId,
      );
      return AdminRelaySyncResult(
        pulledAppliedCount: applyResult.appliedCount,
        skippedDuplicateCount: applyResult.skippedDuplicateCount,
        ackedCount: applyResult.ackableEventIds.length,
        snapshotVersion: published.snapshotVersion,
        publishedLoadCount: published.loadCount,
        publishedCustomerCount: published.customerCount,
        publishedSalesCount: 1,
        message:
            'Sinkronisasi Sales #$salesUserId selesai: ${applyResult.appliedCount} transaksi baru diterima, '
            'snapshot v${published.snapshotVersion} (${published.loadCount} muatan & '
            '${published.customerCount} pelanggan) terbit.',
      );
    }

    final publishedAll = await publishAllActiveSalesSnapshots(activeConfig);
    return AdminRelaySyncResult(
      pulledAppliedCount: applyResult.appliedCount,
      skippedDuplicateCount: applyResult.skippedDuplicateCount,
      ackedCount: applyResult.ackableEventIds.length,
      snapshotVersion: publishedAll.snapshotVersion,
      publishedLoadCount: publishedAll.loadCount,
      publishedCustomerCount: publishedAll.customerCount,
      publishedSalesCount: publishedAll.salesCount,
      message:
          'Sinkronisasi Multi-Sales selesai (${publishedAll.salesCount} akun): '
          '${applyResult.appliedCount} transaksi baru diterima, '
          'snapshot v${publishedAll.snapshotVersion} (${publishedAll.loadCount} muatan & '
          '${publishedAll.customerCount} pelanggan) terbit.',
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
