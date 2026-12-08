/// Validator URL terpusat untuk memastikan komunikasi Cloud Relay Admin selalu HTTPS.
class RelayUrlValidator {
  const RelayUrlValidator._();

  /// Memvalidasi URL Cloud Relay agar wajib memakai skema `https://`.
  /// Menolak `http://` (cleartext) maupun URL tanpa host yang sah.
  static Uri requireHttpsUri(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      throw StateError('URL Server Relay wajib diisi.');
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || parsed.host.trim().isEmpty) {
      throw StateError('Format URL Server Relay tidak valid.');
    }
    if (parsed.scheme.toLowerCase() != 'https') {
      throw StateError(
        'INSECURE_URL_FORBIDDEN: URL Server Relay wajib menggunakan HTTPS (bukan ${parsed.scheme}://).',
      );
    }
    return parsed;
  }

  static String? validateOptionalHttpsInput(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return null;
    try {
      requireHttpsUri(trimmed);
      return null;
    } on StateError catch (e) {
      return e.message.toString();
    }
  }
}
