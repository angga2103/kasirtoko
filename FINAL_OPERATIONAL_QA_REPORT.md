# Laporan Final QA Arsitektur Operasional KasirToko

Dokumen ini mencatat hasil verifikasi statis, unit/integration/E2E/UI tests, build rilis APK bertanda tangan permanen RSA-4096, serta checklist uji perangkat Android nyata untuk **KasirToko Admin v2.5.0+8** dan **KasirToko Staff v1.2.0+6**.

## 1. Ringkasan Verifikasi Otomatis

### A. KasirToko Admin (`c:\kasirtoko`, v2.5.0+8)
- **Static Analysis (`flutter analyze --no-pub --no-fatal-infos`)**: Exit code `0` (`0` errors, `0` warnings; `62` `info` hints pra-eksisting).
- **Full Test Suite (`flutter test --no-pub -r expanded -j 1`)**: Exit code `0` — **81 passed, 0 failed, 0 skipped**.
- **Cakupan Test Suite**:
  1. **`test/promo_receipt_customer_network_test.dart` (7 scenarios)**:
     - **`PromoEngine` & `PosProvider`**: Diskon persentase + minimal belanja otomatis, deduplikasi, recalculation saat keranjang berubah, dukungan opt-out `"Tanpa Promo"` vs `"Otomatis"`, Beli X Gratis Y (`2->1`, `4->2`, pembatasan stok tersedia saat bonus, `subtotal == 0`, `grossValue = qty * unitPrice`), jendela jam (`HH:mm`), prioritas & `isStackable`.
     - **Migrasi DB v7 -> v8 Non-Destruktif (`kasirtoko.db`)**: Penambahan kolom baru pada `promos`, `transaction_items`, `transactions`, tabel `promo_usages`, pengurangan stok atomik (`sale_out` + `promo_out`), kuota pemakaian atomik (penolakan saat kuota habis), laporan penggunaan promo & laporan pengeluaran stok (`getPromoUsageReport` & `getPromoStockOutReport`), retur barang bonus nilai `Rp 0`, serta pemulihan penuh stok & kuota saat transaksi di-void.
     - **Struk & Cetak (`EscPosGenerator` 58mm & `ReceiptDialog`)**: Baris nomor nota `NO: INV-...` tampil utuh 1 baris (konversi ke Font B otomatis bila melebihi lebar kertas), pemisahan kata bersih (`wrapWords`) tanpa memotong kata di tengah, tampilannya baris barang `GRATIS PROMO` (`Rp 0`), serta bebas duplikasi footer/kebijakan retur.
     - **Perbaikan Bug Simpan Pelanggan (`_dependents.isEmpty`) & UI**: Pengisian & penyimpanan pelanggan baru di `CustomerListScreen` (`_CustomerFormDialog` StatefulWidget + delayed disposal + silent reload) bebas error assertion InheritedWidget, verifikasi `MultiDeviceServerScreen` (tombol `Deteksi IP Router` / `Deteksi IP Hotspot` + `Panduan Pengaturan Hotspot`), `PromoScreen`, dan `DailyReportScreen` Tab ke-6 (`Promo & Stok`).
  2. **`test/phase3_operational_architecture_test.dart` (4 scenarios)**: Migrasi v6 -> v7, batas sesi atomik 409, pencabutan sesi / nonaktif akun dengan pelestarian shift bersama `SHARED_DRAWER`, backup `.ktbak` AES-256-GCM + pemulihan lintas perangkat, dan `server_id` + endpoint router/hotspot.
  3. **`test/phase2_lan_server_e2e_capacity_test.dart`, `phase1_*`, `production_qa_scenarios_test.dart`, `return_system_forensic_qa_test.dart`, `return_forensic_repro_test.dart`, `global_responsive_overflow_test.dart`, `responsive_widget_test.dart`, `unit_logic_test.dart`, `widget_test.dart`**: Lulus 100% termasuk matriks overflow semua dropdown (`isDense: false`, `itemHeight: null`, `selectedItemBuilder` 1 baris elipsis).

### B. KasirToko Staff (`c:\StafKasirtoko`, v1.2.0+6)
- **Static Analysis (`flutter analyze --no-pub --no-fatal-infos`)**: Exit code `0` — **No issues found! (`0` errors, `0` warnings, `0` infos)**.
- **Full Test Suite (`flutter test --no-pub -r expanded -j 1`)**: Exit code `0` — **35 passed, 0 failed, 0 skipped**.
- **Cakupan Test Suite**:
  1. **`test/promo_failback_and_overflow_audit_test.dart` (4 scenarios)**:
     - **Migrasi `StaffLocalDb` v1 -> v2**: Kolom promo terstruktur, `promo_opt_out` keranjang, `category` item keranjang tanpa `cost_price`.
     - **`StaffPromoEngine` & `StaffSessionController`**: Pratinjau otomatis %, potongan nominal, Beli X Gratis Y (`2->1`, `4->2`, batas stok), jendela jam, mode `"Otomatis"` vs `"Tanpa Promo"`, pengiriman `promo_opt_out` saat checkout, serta **auto-failback Hotspot Cadangan -> Router Utama** saat primary kembali terjangkau & cocok `server_id` (dan penolakan jika `server_id` mismatch).
     - **Matriks Overflow Bagian 9 (POCO F6 `393x873`, `320x568`, `1280x800`, font scale `1.3x`–`1.8x`)**: Verifikasi `StaffShiftScreen` (dropdown `REG-MAIN — Laci Kasir Utama (Admin)` render 1 baris bersih tanpa `OVERFLOWED BY 9.4 PIXELS`), `StaffPosScreen`, `StaffPaymentDialog`, `StaffReceiptDialog` (`NO: INV-...` 1 baris & `GRATIS PROMO`), `PinLoginScreen`, dan `ConnectionAndReceiptsScreen`.
  2. **`test/operational_failover_and_security_test.dart`, `operational_ui_diagnostics_test.dart`, `reconciliation_and_tls_rotation_test.dart`, `scanner_and_pos_redesign_test.dart`, `global_responsive_overflow_test.dart`, `widget_test.dart`**: Lulus 100%.

*Catatan batasan lingkungan uji otomatis:* Pengujian host dijalankan dengan `sqflite_common_ffi` serta test double untuk Android Keystore/SecretVault (`InMemoryPepperProvider`, `SoftwareAesGcmSecretVault`).

## 2. Verifikasi Build Rilis Bertanda Tangan Permanen (RSA-4096)

Semua artifak rilis dibangun dengan `--release --split-per-abi --target-platform android-arm,android-arm64 --split-debug-info` menggunakan keystore permanen RSA-4096 (bukan debug key) dan diverifikasi via `apksigner` serta `aapt2`:

| Aplikasi | Artifak | Ukuran (Bytes) | `versionCode` | `versionName` | File SHA-256 | Signer SHA-256 (`apksigner` v2) |
|---|---|---:|---:|---|---|---|
| KasirToko Admin | `KasirToko-Admin-v2.5.0-arm64-v8a-release.apk` | 60.367.520 | 2008 | 2.5.0 | `7fa88c1b59a4ca99b08c98fecdf717f0444711a708ffb8c168f676b26e8b730b` | `a946a3d88a0dfbaee56cdd13d860fff765aeee540a6bf2a83d340df051934241` |
| KasirToko Admin | `KasirToko-Admin-v2.5.0-armeabi-v7a-release.apk` | 59.076.112 | 1008 | 2.5.0 | `4119fe6c581a52812bb21274cc58e24f96a3623aef813de64a7b835742b3efe6` | `a946a3d88a0dfbaee56cdd13d860fff765aeee540a6bf2a83d340df051934241` |
| KasirToko Staff | `KasirToko-Staff-v1.2.0-arm64-v8a-release.apk` | 49.966.433 | 2006 | 1.2.0 | `2849cdbd1446177cac976be53b2870978f341d42250cf9460b87ac51911cb873` | `e431477a7ae04cf086f099ba7da53dcf0bb65f987cbc76dac0a778c840606232` |
| KasirToko Staff | `KasirToko-Staff-v1.2.0-armeabi-v7a-release.apk` | 48.928.791 | 1006 | 1.2.0 | `13e15885d7b867393cf8b63915f08d4f6e49246fd3f956d2eb6f03552b75045f` | `e431477a7ae04cf086f099ba7da53dcf0bb65f987cbc76dac0a778c840606232` |

## 3. Status Perangkat Fisik & Checklist Uji Lapangan Nyata

- **Status ADB pada saat build**: `adb devices -l` melaporkan **`0` perangkat Android fisik terhubung**. Karena tidak ada HP Android fisik yang tersambung ke mesin build, pengujian perangkat keras di bawah ini wajib diverifikasi di HP Admin & HP Staff fisik toko sebelum go-live:

### Checklist Uji Perangkat Fisik Toko
- [ ] **Upgrade In-Place Data Lama**: Pasang `KasirToko-Admin-v2.5.0` di atas versi v2.3.x/v2.4.x yang sudah berisi produk, karyawan, shift, dan transaksi; pastikan migrasi non-destruktif selesai mulus dan seluruh data utuh.
- [ ] **Promo Otomatis & Kuota (Admin + Staff)**: Buat promo diskon % minimal belanja & promo Beli 2 Gratis 1 di Admin -> uji penambahan/pengurangan keranjang di Admin & Staff, opsi **Tanpa Promo**, cetak nota thermal 58mm (`NO: INV-...` tampil 1 baris, baris `GRATIS PROMO`, bebas duplikasi footer), lalu cek **Pusat Analitik -> Tab Promo & Stok**.
- [ ] **Tambah & Edit Pelanggan (Admin)**: Buka menu Pelanggan -> tambah dan edit pelanggan baru -> pastikan tersimpan normal tanpa error layar merah.
- [ ] **Konfigurasi & Failover/Failback Jaringan**: Di **Server LAN & Terminal Staff**, tekan **Deteksi IP Router** & **Deteksi IP Hotspot** lalu **Tes Koneksi**; uji matikan router agar Staff pindah ke **Hotspot Cadangan**, lalu nyalakan router kembali dan pastikan Staff otomatis failback ke **Router Utama**.
- [ ] **Verifikasi Visual POCO F6 / Font Besar Android**: Cek dropdown **Laci Kas yang Ditugaskan** di Staff dan seluruh dropdown di Admin pada skala font Android besar (`1.3x–1.5x`) tampil rapi satu baris tanpa garis kuning-hitam overflow.
