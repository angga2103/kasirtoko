# Arsitektur Operasional Final Sistem POS Multi-Device KasirToko

Dokumen ini mendokumentasikan arsitektur operasional final untuk **KasirToko Admin** (`com.kasirtoko.app.kasirtoko`) dan **KasirToko Staff** (`com.kasirtoko.app.stafkasirtoko`) pada topologi toko nyata: **satu HP Android khusus milik toko sebagai server/database utama** dan **HP pribadi karyawan sebagai terminal POS Staff**.

## 1. Topologi & Pembagian Peran Perangkat

1. **KasirToko Admin (Dedicated Store Server — Sumber Kebenaran Tunggal)**
   - Menyimpan database SQLite utama (`kasirtoko.db`, **schema v8**) dengan mode `WAL`, `PRAGMA foreign_keys = ON`, dan `busy_timeout = 5000 ms`.
   - Menjalankan `LanPosServer` (HTTPS + WSS di port `8443` dengan TLS self-signed certificate pinning SHA-256) serta `LanDiscoveryResponder` (UDP port `45843`).
   - Menjalankan Android Foreground Service bertipe `specialUse` (`PosServerForegroundService` + `ServerBootReceiver` + `server_lifecycle_bridge.dart`) beserta metode native `collectNetworkProfiles` untuk deteksi otomatis IP Router Wi-Fi vs IP Tethering Hotspot Android.
   - Mengeksekusi seluruh validasi stok, mesin promo deterministik (`PromoEngine`), perhitungan diskon/pajak/harga bertingkat, otoritas shift & laci kas (`SHARED_DRAWER` / `INDIVIDUAL_DRAWER`), transaksi atomik `AuthoritativeCheckoutService`, antrean cetak serial `PrintQueueWorker` (ESC/POS single-line `NO: ...` + word wrapping), dan sistem backup terenkripsi `BackupService` (`.ktbak` AES-256-GCM).

2. **KasirToko Staff (Personal Employee Terminals — Cache-Only Client)**
   - Berjalan di HP pribadi karyawan dengan `StaffLocalDb` (**schema v2**) yang hanya menyimpan cache katalog produk tanpa `cost_price`/data HPP/stok gudang karantina (`quarantine_stock`/`damaged_stock`), cache promo terstruktur (`cached_promos`), keranjang lokal aktif (`active_cart_items` & flag `promo_opt_out`), draft hold (`local_held_orders`), intent checkout idempoten (`pending_checkout_intents`), dan maksimal 30 struk terakhir terminal (`recent_receipt_cache`).
   - Menghitung pratinjau promo secara langsung di keranjang melalui `StaffPromoEngine` selaras aturan Admin sambil tetap menjadikan `AuthoritativeCheckoutService` di Admin sebagai validator tunggal final.
   - Tidak pernah memiliki database pusat kedua dan tidak pernah memfinalisasi transaksi secara offline (`StaffSessionController.canSubmitCheckout` mengunci checkout saat terputus dari Admin).
   - Kredensial terminal (`device_token`, `device_secret`, `tls_cert_sha256`, `session_token`, `server_id`, `primary_server_url`, `backup_server_url`) disimpan via `AndroidKeystoreCredentialStore` (AES-GCM Keystore pada Android).

## 2. Identitas Server Permanen (`server_id`) & Keamanan Lintas-Jaringan

- Database Admin menyimpan `server_id` permanen (`SRV-<uuid>`) pada tabel `store_settings` (`key = 'server_id'`), dibaca melalui `DatabaseHelper.getOrCreateServerId()` / `getOrCreateServerIdTxn()`.
- `server_id` selalu disertakan di QR pairing v2 (`PosServerProvider.createPairingBanner`), `/api/v1/health`, `/api/v1/pairing/register`, `/api/v1/auth/pin-login`, `/api/v1/auth/me`, `/api/v1/store/bootstrap`, frame WebSocket `hello`/`pong`, header file backup `.ktbak`, serta paket respons UDP `KASIRTOKO_HERE`.
- POS Staff menyimpan `server_id` dan **menolak otomatis** endpoint mana pun (router, hotspot cadangan, maupun hasil UDP discovery atau auto-failback) yang tidak cocok dengan `server_id` atau tidak lolos verifikasi SHA-256 DER sertifikat TLS (`LanHttpClient.checkHealthVerified`).

## 3. Skema Database Admin v8 & Staff v2

- **Admin `kasirtoko.db` v7 -> v8 (`db_helper.dart`):**
  - Memperluas `promos` (`promo_code`, `target_category`, `start_time`, `end_time`, `usage_quota`, `used_count`, `priority`, `is_auto_apply`, `is_stackable`).
  - Memperluas `transaction_items` (`is_promo_bonus`, `promo_id`, `promo_name`) dan `transactions` (`promo_snapshot_json`, `promo_free_value`).
  - Menambahkan tabel immutable `promo_usages` serta jenis mutasi `MovementTypes.promoOut` (`promo_out`) agar pengeluaran stok barang promo gratis terlacak terpisah dari penjualan normal dan dapat dikembalikan utuh beserta kuotanya jika transaksi di-void atau diretur.
  - Tabel opsional operasional v7 (`session_policies`, `server_network_endpoints`, `backup_jobs`, `backup_artifacts`) serta migrasi non-destruktif dengan pra-backup terverifikasi tetap dipertahankan penuh.
- **Staff `staff_terminal.db` v1 -> v2 (`staff_local_db.dart`):**
  - Memperluas `cached_promos` sesuai kontrak `/api/v1/catalog/promos`, menambahkan `active_cart.promo_opt_out`, dan `active_cart_items.category` tanpa menyinggung tabel transaksi pusat atau HPP.

## 4. Transaksi, Shift, Laci Kas & Printer

- **Mode Laci (`DrawerMode`):** `SHARED_DRAWER` (shift terpusat laci bersama pada mesin kasir bersama) dan `INDIVIDUAL_DRAWER` (shift per kasir/laci). Pencabutan sesi atau penonaktifan karyawan **tidak** otomatis menutup shift bersama yang masih terbuka.
- **Idempotency & Rekonsiliasi:** POS Staff menyimpan `PendingCheckoutIntent` di SQLite lokal sebelum `POST /api/v1/transactions` dengan `X-Idempotency-Key`. Jika jaringan terputus di tengah pengiriman, keranjang tetap utuh dan saat koneksi pulih Staff memeriksa `GET /api/v1/transactions/by-idempotency/<key>` untuk mencegah pengisian ganda.
- **Printer:** Seluruh perintah cetak masuk ke antrean `print_jobs` pada Admin (`PrintQueueWorker`). Template thermal 58mm/80mm merender baris nomor nota `NO: <invoice>` pada satu baris utuh (otomatis Font B jika diperlukan), memotong footer hanya pada batas kata, menghindari duplikasi kebijakan retur, dan mencetak item bonus sebagai `GRATIS PROMO` (`Rp 0`).

## 5. Keterbatasan Teknis Nyata yang Didokumentasikan Secara Jujur

1. Android tidak menjamin proses latar belakang hidup selamanya pada semua vendor OEM; pengoptimalan baterai harus dinonaktifkan pada HP server dan operator tetap disarankan menjaga daya/jaringan.
2. Banyak perangkat Android tidak mendukung Wi-Fi client + Hotspot aktif bersamaan secara stabil; failover ke Hotspot HP Admin dan auto-failback ke Router menggunakan prosedur sederhana berbasis probe native & `server_id` (lihat `NETWORK_FAILOVER_GUIDE.md`).
3. Remote wipe penuh terhadap perangkat karyawan pribadi yang sedang offline **tidak dapat dijamin 100%** jika perangkat tidak pernah terhubung kembali atau sudah dimatikan sebelum token dicabut; mitigasi utama tetap pembatasan data sensitif di Staff dan pencabutan kredensial instan di Admin (lihat `LOST_DEVICE_RESPONSE_GUIDE.md`).
