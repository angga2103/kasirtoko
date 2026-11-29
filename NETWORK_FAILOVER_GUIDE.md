# Panduan Failover & Failback Jaringan Router <-> Hotspot Cadangan KasirToko

Dokumen ini menjelaskan desain komunikasi LAN, deteksi otomatis IP Router dan Hotspot Android, profil endpoint `primary_router` <-> `backup_hotspot`, mekanisme failover maupun auto-failback pada aplikasi Staff, serta SOP lapangan untuk staf toko.

## 1. Status Jaringan Eksplisit Aplikasi

### Pada KasirToko Admin (`AdminNetworkState`)
- **`Router Active / Siap` (`routerOnline`)**: Server aktif dan IP lokal Admin terdeteksi pada jalur non-hotspot (`primary_router` / Wi-Fi router toko).
- **`Hotspot Active / Cadangan` (`hotspotBackup`)**: Server aktif pada antarmuka/subnet tethering Hotspot Android (`backup_hotspot`, seperti `ap*`, `swlan*`, `192.168.43.x`, `192.168.49.x`, `192.168.137.x`, `172.20.10.x`).
- **`Offline` (`offline`)**: Perangkat Admin tidak memiliki antarmuka IP LAN/Wi-Fi/Hotspot aktif.
- **`Server Tidak Tersedia` (`serverUnavailable`)**: IP jaringan tersedia tetapi `LanPosServer` belum dijalankan.

### Pada KasirToko Staff (`StaffNetworkStatus`)
- **`Router Online` (`routerOnline`)**: Terhubung dan terverifikasi (`TLS SHA-256` + `server_id`) ke jalur utama Admin.
- **`Hotspot Cadangan` (`hotspotBackup`)**: Terhubung dan terverifikasi (`TLS SHA-256` + `server_id`) melalui Hotspot HP Admin cadangan tanpa perlu pairing ulang.
- **`Connecting` (`connecting`)**: Sedang mencoba jabat tangan awal / memulihkan sesi ke Admin.
- **`Reconnecting` (`reconnecting`)**: Koneksi WebSocket/HTTP terputus; background probe sedang memindai endpoint cadangan & UDP discovery.
- **`Offline` (`offline`)**: Tidak ada jalur jaringan lokal / server tidak merespons di LAN.
- **`Server Tidak Tersedia` (`serverUnavailable`)**: Jaringan aktif, namun server menolak/tidak aktif, atau terjadi ketidaksesuaian `server_id` / sertifikat TLS (`CHECKOUT TERKUNCI`).

## 2. Pengaturan Cepat di POS Admin (`MultiDeviceServerScreen`)

Admin menyediakan kartu status jaringan ringkas tanpa konfigurasi jaringan rumit:
1. Buka **Server LAN & Terminal Staff**.
2. Pada panel **Status Koneksi Jaringan (Router & Hotspot)**:
   - Lihat indikator langsung **Router Utama** & **Hotspot Cadangan** beserta URL aktifnya.
   - Tekan **Deteksi IP Router** saat HP Admin tersambung ke Wi-Fi router toko: Android membaca antarmuka jaringan aktif & SSID router lalu menyimpan profil `primary_router` secara otomatis.
   - Tekan **Deteksi IP Hotspot** saat Hotspot Android aktif: Android mendeteksi antarmuka AP/tethering dan menyimpannya ke `backup_hotspot` secara otomatis.
   - Tekan **Tes Koneksi** untuk menguji jabat tangan HTTPS `/api/v1/health` ber-pin SHA-256 pada endpoint yang dipilih sebelum terminal Staff dipakai.
   - Gunakan **Atur Manual** jika ingin mengetik IP statis khusus atau menyalin panduan langkah demi langkah dari bagian expandable **Panduan Pengaturan Hotspot**.
3. Profil router dan hotspot otomatis dikirim ke setiap HP Staff saat QR/Manual Pairing, `/api/v1/health`, `/api/v1/auth/pin-login`, `/api/v1/auth/me`, `/api/v1/store/bootstrap`, serta frame WS `hello`.

## 3. Alur Failover & Auto-Failback di POS Staff

### A. Failover Otomatis (Router Utama -> Hotspot Cadangan)
Ketika aplikasi Staff dibuka atau koneksi WebSocket terputus (`LanWsClient.onReconnectProbeNeeded`), `StaffSessionController._discoverAndSelectReachableEndpoint()` mengeksekusi urutan ketat berikut:
1. Uji endpoint secara deterministik: `serverUrl` aktif -> `primaryServerUrl` -> `backupServerUrl` -> daftar `candidateServerUrls`.
2. Bila semua profil tersimpan gagal, jalankan siaran UDP port `45843` (`LanDiscoveryClient.discover`) yang difilter ketat oleh `expectedServerId`, plus probe gateway subnet aktif (`.1`).
3. Setiap kandidat **wajib** lolos verifikasi pin sertifikat **SHA-256 TLS DER** dan kecocokan **`server_id`**.
4. Bila kandidat baru lolos, `credentials.serverUrl` beralih otomatis tanpa menghapus session, token, atau isi keranjang kasir, diikuti rekonsiliasi `reconcilePendingCheckoutIntents()`.

### B. Auto-Failback Otomatis & Manual (Hotspot Cadangan -> Router Utama)
Ketika Staff berada dalam status **`Hotspot Cadangan`** (`backupServerUrl` berbeda dari `primaryServerUrl`):
1. `StaffSessionController` menjadwalkan timer periodik setiap **20 detik** (`tryFailbackToPrimaryRouter()`) selama perangkat masih dalam mode `hotspotBackup`.
2. Jika `primaryServerUrl` kembali menjawab `/api/v1/health` dan **lolos verifikasi SHA-256 TLS + `server_id` yang identik**, Staff otomatis memindahkan `credentials.serverUrl` kembali ke `primaryServerUrl`, menyambungkan ulang WebSocket & HTTP ke jalur router yang lebih stabil, tanpa memutus sesi kasir maupun keranjang.
3. Kasir juga dapat menekan tombol **Uji Kembali ke Router Utama** pada layar **Koneksi, Struk & Diagnostik** untuk memicu pemeriksaan instan.

## 4. Keterbatasan Android & SOP Darurat Router Mati

- **Keterbatasan Hardware/OS:** Banyak HP Android menonaktifkan Hotspot ketika Wi-Fi client dinyalakan atau tidak mampu mengaktifkan Wi-Fi client + Hotspot bersamaan secara andal.
- **SOP Saat Router Toko Mati / Wi-Fi Bermasalah:**
  1. Di HP **POS Admin**, nyalakan **Hotspot Pribadi** lalu ketuk **Deteksi IP Hotspot** (jika belum pernah disimpan).
  2. Di seluruh HP **POS Staff**, sambungkan Wi-Fi perangkat ke Hotspot HP Admin — Staff otomatis beralih ke **Hotspot Cadangan** tanpa pairing ulang.
  3. Saat router toko menyala kembali: matikan Hotspot HP Admin, sambungkan ulang Admin & Staff ke Wi-Fi Router toko; Staff otomatis mendeteksi dan kembali ke **Router Utama**.
  4. Selama masa perpindahan jaringan, tombol **Bayar** terkunci aman untuk mencegah transaksi ganda atau selisih stok.
