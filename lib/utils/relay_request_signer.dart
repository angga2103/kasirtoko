import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

/// Penandatangan request Cloud Relay Admin berbasis HMAC-SHA256 + Timestamp +
/// Nonce lengkap dengan kalibrasi offset waktu server agar tahan jam perangkat
/// offline yang melenceng.
class RelayRequestSigner {
  static const Uuid _uuid = Uuid();
  int _clockOffsetMs = 0;

  int get clockOffsetMs => _clockOffsetMs;

  void calibrateFromServerTimeMs(int serverTimeMs, {int? localTimeMs}) {
    final local = localTimeMs ?? DateTime.now().millisecondsSinceEpoch;
    _clockOffsetMs = serverTimeMs - local;
  }

  bool calibrateFromResponseMap(
    Map<String, dynamic>? parsed, {
    int? localTimeMs,
  }) {
    final rawServerMs = parsed?['serverTimeMs'];
    if (rawServerMs is num && rawServerMs > 0) {
      calibrateFromServerTimeMs(rawServerMs.toInt(), localTimeMs: localTimeMs);
      return true;
    }
    return false;
  }

  int calibratedTimestampMs({int? localTimeMs}) =>
      (localTimeMs ?? DateTime.now().millisecondsSinceEpoch) + _clockOffsetMs;

  static String generateNonce() => _uuid.v4();

  static String sha256HexBytes(List<int> bytes) =>
      sha256.convert(bytes).toString();

  static String sha256HexString(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  static String deriveBootstrapHmacKey(String rawToken) =>
      sha256HexString('kasirtoko-hmac-bootstrap-v1:${rawToken.trim()}');

  static String buildCanonicalPayload({
    required String method,
    required String pathWithQuery,
    required String timestampMs,
    required String nonce,
    required String bodySha256Hex,
  }) {
    return '${method.toUpperCase()}\n$pathWithQuery\n$timestampMs\n$nonce\n$bodySha256Hex';
  }

  static String computeSignature({
    required String hmacSecret,
    required String method,
    required String pathWithQuery,
    required String timestampMs,
    required String nonce,
    required String bodySha256Hex,
  }) {
    final canonical = buildCanonicalPayload(
      method: method,
      pathWithQuery: pathWithQuery,
      timestampMs: timestampMs,
      nonce: nonce,
      bodySha256Hex: bodySha256Hex,
    );
    return Hmac(sha256, utf8.encode(hmacSecret))
        .convert(utf8.encode(canonical))
        .toString();
  }

  static String formatPathWithQuery(Uri uri) {
    final path = uri.path.isEmpty ? '/' : uri.path;
    return (uri.hasQuery && uri.query.isNotEmpty) ? '$path?${uri.query}' : path;
  }

  Map<String, String> buildSignedHeaders({
    required String token,
    required String hmacSecret,
    required String method,
    required Uri uri,
    String bodyJson = '',
    int? overrideTimestampMs,
    String? overrideNonce,
  }) {
    final cleanToken = token.trim();
    final effectiveSecret = hmacSecret.trim().isNotEmpty
        ? hmacSecret.trim()
        : deriveBootstrapHmacKey(cleanToken);
    final ts = (overrideTimestampMs ?? calibratedTimestampMs()).toString();
    final nonce = (overrideNonce != null && overrideNonce.trim().isNotEmpty)
        ? overrideNonce.trim()
        : generateNonce();
    final bodySha = sha256HexString(bodyJson);
    final pathWithQuery = formatPathWithQuery(uri);
    final sig = computeSignature(
      hmacSecret: effectiveSecret,
      method: method,
      pathWithQuery: pathWithQuery,
      timestampMs: ts,
      nonce: nonce,
      bodySha256Hex: bodySha,
    );

    return {
      'x-relay-token': cleanToken,
      'authorization': 'Bearer $cleanToken',
      'x-request-timestamp': ts,
      'x-request-nonce': nonce,
      'x-content-sha256': bodySha,
      'x-signature': sig,
      'accept': 'application/json',
    };
  }
}
