/// Identitas resmi aplikasi, pengembang, dan teks kebijakan privasi
/// untuk transparansi pengguna & kelengkapan publikasi Google Play Store.
class AppInfo {
  AppInfo._();

  static const String appName = 'KasirToko Admin';
  static const String packageId = 'com.kasirtoko.app.kasirtoko';
  static const String versionName = '2.7.0';
  static const int buildNumber = 10;
  static const String fullVersion = '$versionName+$buildNumber';
  static const String versionDisplay = 'v$versionName (Build $buildNumber)';
  static const String releaseDateLabel = 'Desember 2026';

  static const String developerName = 'Ansor.studio';
  static const String developerRole = 'Pengembang Aplikasi & Solusi Kasir UMKM';
  static const String developerWhatsappDisplay = '081775700114';
  static const String developerWhatsappInternational = '+62 817-7570-0114';
  static const String developerWhatsappUrl = 'https://wa.me/6281775700114';

  static const List<({String title, String body})> privacySections = [
    (
      title: '1. Penyimpanan Offline-First & Kepemilikan Data',
      body:
          '$appName menyimpan seluruh data transaksi penjualan, produk, stok, pelanggan, '
          'kasbon, absensi, dan arus kas secara lokal di penyimpanan perangkat Anda (SQLite). '
          'Developer ($developerName) tidak mengumpulkan, menjual, atau mengirimkan data usaha Anda ke server cloud pihak ketiga.',
    ),
    (
      title: '2. Penjelasan Izin Perangkat (Google Play Data Safety)',
      body:
          '• Kamera: Dipakai untuk scan barcode/QR produk, retur, transfer cabang, foto profil/produk, serta absensi selfie kasir.\n'
          '• Bluetooth & USB: Dipakai khusus untuk menghubungkan printer struk thermal/dot matrix dan memicu laci kasir (RJ11).\n'
          '• Wi-Fi / Jaringan Lokal & Foreground Service: Dipakai hanya ketika mode Kasir Multi-HP (Server LAN) diaktifkan agar HP kasir staff terhubung di jaringan toko yang sama, atau saat Anda membagikan laporan/backup via WhatsApp.\n'
          '• Foto & Penyimpanan File: Dipakai untuk memilih logo/foto produk serta mengekspor dan memulihkan file backup (.ktbak), laporan Excel/PDF, dan transfer cabang (.kttrf/.ktack).',
    ),
    (
      title: '3. Keamanan Data & Enkripsi',
      body:
          'Password dan PIN karyawan diamankan menggunakan PBKDF2-HMAC-SHA256 (600.000 iterasi) dengan salt terpisah. '
          'File cadangan (.ktbak) dienkripsi AES-256-GCM sebelum disimpan atau dibagikan, serta koneksi LAN Multi-HP memakai HTTPS/WSS terenkripsi.',
    ),
    (
      title: '4. Tanpa Iklan, Tanpa Pelacakan & Kendali Hapus Data',
      body:
          'Aplikasi bebas iklan (No Ads) dan tidak memuat SDK pelacakan pihak ketiga. '
          'Pemilik toko memegang kendali penuh untuk mengekspor cadangan (.ktbak), mengarsipkan/menghapus karyawan, '
          'atau menghapus seluruh data aplikasi melalui pengaturan penyimpanan perangkat.',
    ),
    (
      title: '5. Kontak Resmi Pengembang & Bantuan Privasi',
      body:
          'Jika memiliki pertanyaan mengenai privasi, keamanan data, atau dukungan teknis aplikasi, hubungi $developerName '
          'melalui WhatsApp resmi di $developerWhatsappDisplay.',
    ),
  ];

  static const List<({String title, String body})> termsSections = [
    (
      title: 'Tanggung Jawab Keamanan Akun & Backup',
      body:
          'Pemilik toko bertanggung jawab menjaga kerahasiaan PIN/password akun Owner dan disarankan melakukan backup berkala (.ktbak) '
          'beserta menyimpan passphrase pemulihan di tempat aman sebelum mengganti perangkat atau menghapus aplikasi.',
    ),
    (
      title: 'Kesesuaian Operasional Toko',
      body:
          'Fitur pajak (PPN), laporan penjualan, stok opname, dan setoran kasir dirancang untuk membantu pencatatan usaha secara praktis. '
          'Pemilik usaha tetap bertanggung jawab memeriksa kembali kepatuhan akuntansi & perpajakan sesuai peraturan yang berlaku.',
    ),
  ];

  static String buildCopyablePrivacyDocument() {
    final buffer = StringBuffer()
      ..writeln('KEBIJAKAN PRIVASI - $appName ($versionDisplay)')
      ..writeln('Package ID: $packageId')
      ..writeln('Developer: $developerName | WhatsApp: $developerWhatsappDisplay')
      ..writeln('Pembaruan Terakhir: $releaseDateLabel')
      ..writeln();
    for (final s in privacySections) {
      buffer
        ..writeln(s.title)
        ..writeln(s.body)
        ..writeln();
    }
    return buffer.toString().trim();
  }
}
