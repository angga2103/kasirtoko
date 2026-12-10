# Kebijakan Privasi – KasirToko Admin

**ID Paket:** `com.kasirtoko.app.kasirtoko`  
**Versi Aplikasi:** `2.7.0 (Build 10)`  
**Pengembang:** `Ansor.studio`  
**Kontak WhatsApp Resmi:** `081775700114` (`+62 817-7570-0114`)  
**Pembaruan Terakhir:** Desember 2026  

---

## 1. Penyimpanan Offline-First & Kepemilikan Data
**KasirToko Admin** dirancang dengan arsitektur **100% Offline-First**. Seluruh data operasional toko Anda—termasuk katalog produk, mutasi stok, transaksi penjualan, data pelanggan, catatan kasbon/piutang, pembelian supplier, arus kas, dan rekap absensi—disimpan secara lokal di perangkat Anda menggunakan database SQLite.

Pengembang (**Ansor.studio**) **tidak mengumpulkan, menyimpan di server cloud pengembang, menjual, ataupun membagikan data bisnis dan data pribadi Anda ke pihak ketiga.**

## 2. Transparansi Izin Perangkat (Google Play Data Safety)
Aplikasi hanya meminta izin perangkat Android sesuai fitur yang digunakan oleh toko:
- **Kamera (`CAMERA`):** Digunakan untuk memindai barcode/QR produk, memindai QR nota retur, QR transfer stok antar cabang, foto produk/logo toko, serta absensi selfie kasir di perangkat lokal (menggunakan pemrosesan wajah di perangkat, tanpa unggah otomatis ke server pihak ketiga).
- **Bluetooth & USB (`BLUETOOTH`, `BLUETOOTH_CONNECT`, `BLUETOOTH_SCAN` dengan `neverForLocation`, `USB Host`):** Digunakan secara eksklusif untuk mencetak struk/nota ke printer thermal atau dot matrix serta membuka laci kasir RJ11. Aplikasi tidak menggunakan Bluetooth untuk pelacakan lokasi.
- **Jaringan Lokal / Wi-Fi & Foreground Service (`INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `POST_NOTIFICATIONS`):** Digunakan hanya ketika Anda mengaktifkan fitur **Kasir Multi-HP (Server Wi-Fi / LAN)** agar HP Kasir Staff dapat terhubung langsung ke HP Admin dalam jaringan lokal yang sama, atau ketika Anda memilih tombol bagikan laporan/struk/backup ke WhatsApp.
- **Media / File Penyimpanan (`READ_MEDIA_IMAGES` / Storage):** Digunakan untuk memilih foto produk, logo struk, foto bukti kas keluar, serta menyimpan/memuat file cadangan terenkripsi (`.ktbak`), laporan Excel (`.xlsx`), PDF, dan paket transfer cabang (`.kttrf` / `.ktack`).

## 3. Keamanan Data & Enkripsi
- Kredensial login (Password & PIN karyawan) dilindungi menggunakan hashing kriptografi **PBKDF2-HMAC-SHA256 (600.000 iterasi)** dengan salt terpisah.
- File cadangan database (`.ktbak`) dienkripsi menggunakan **AES-256-GCM** dengan passphrase yang Anda tentukan sendiri.
- Komunikasi kasir Multi-HP pada jaringan Wi-Fi lokal menggunakan jalur **HTTPS & WSS terenkripsi** beserta otentikasi token perangkat.

## 4. Tanpa Iklan & Tanpa SDK Pelacakan
Aplikasi **KasirToko Admin** bebas iklan (*No Ads*) dan tidak menyertakan SDK analitik/pelacakan iklan pihak ketiga.

## 5. Penghapusan & Kendali Penuh oleh Pengguna
Pemilik usaha memiliki kendali penuh atas datanya:
- Mencadangkan dan memulihkan data melalui menu **Pusat Backup & Pulihkan Data (.ktbak)**.
- Mengelola atau menonaktifkan akun karyawan melalui **Manajemen Karyawan**.
- Menghapus seluruh data lokal kapan saja dengan menghapus data aplikasi (*Clear Data*) atau menghapus instalasi aplikasi di pengaturan Android.

## 6. Hubungi Pengembang
Untuk pertanyaan privasi, keluhan teknis, atau konsultasi implementasi toko, silakan hubungi pengembang resmi:
- **Developer:** Ansor.studio
- **WhatsApp:** `081775700114` (`https://wa.me/6281775700114`)
