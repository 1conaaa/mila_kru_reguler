# PRD.md — Pengembangan Aplikasi Kru Reguler (Fadhilah/Peningkatan Q4 2026)

## Latar Belakang
Aplikasi kru reguler sudah berjalan, tetapi ada 3 masalah operasional:
1. Printer thermal yang **dimatikan** masih terbaca "terhubung" oleh aplikasi (Bluetooth state Android), sehingga transaksi tunai tiket & bagasi **tetap bisa disimpan** padahal struk tidak tercetak → data masuk tanpa bukti cetak.
2. Kolom **Operan** (tag 33) pada Rekap Transaksi Kru masih diisi manual, padahal saat bus perpal (jalan/rusak di tengah trayek) semua penumpang harus dioper ke kota tujuan masing-masing — nilai operan seharusnya bisa dihitung otomatis dari tiket yang terjual (titik naik–turun) + harga sisa segmen.
3. **Pembatalan bagasi** belum ada. Kontrol pembatalan di aplikasi web (admin PO), aplikasi mobile hanya menerima hasil sync, dan tidak memengaruhi pendapatan setoran kru karena bagasi dibatalkan dikeluarkan dari perhitungan pendapatan.

## Tujuan & Kriteria Sukses

### Fitur 1 — Deteksi Printer Thermal Mati (Tiket & Bagasi)
**Masalah:** `BluetoothPrinterService.checkConnection()` hanya membaca `bluetooth.isConnected` (state socket). Printer mati → Android masih menganggap socket terhubung → `_isConnected = true` → validasi "printer harus nyala" lolos → transaksi tersimpan.

**Rumus:** APP-BLE-01

**Perilaku yang diinginkan:**
- F1.1. Ketika printer nyala tapi Bluetooth dimatikan → app tampil "tidak terhubung" (sudah ada).
- F1.2. Ketika printer **dimatikan** (listrik off) tapi tetap paired/terdaftar → app harus mendeteksi "tidak terhubung/printer mati" maksimal ±5 detik, indicator UI berubah (merah/oranye), dan **transaksi tiket tunai & bagasi tidak bisa disimpan** sampai printer nyala kembali.
- F1.3. Ketika print gagal (write error di tengah process), app harus menandai printer disconnected (bukan toast mengabaikan).

**Solusi teknis:**
- `BluetoothPrinterService`:
  - Tambah `Future<bool> performHealthCheck()`: selain `isConnected`, lakukan **write-test** kecil (bukan cetak struk) ke printer (mis. `bluetooth.writeBytes` per token ESC/POS kosong atau tulis 1 byte terkontrol). Jika exception/timeout → set `_isConnected=false`, hapus `_selectedDevice`, `notifyListeners()`.
  - Ubah `printBytes` return `Future<bool>` dan bungkus `writeBytes` dengan try/catch; kegagalan → update status disconnect + tampilkan dialog error yang JELAS.
  - Timer cek periodik: panggil `performHealthCheck` (bukan hanya `isConnected`) tiap 3–5 detik.
- `View_PenjualanTiket.dart` (tunai) & `View_FormBagasiBus.dart`:
  - Sebelum insert, jalankan `performHealthCheck` → jika gagal → tampilkan dialog "Printer mati / tidak merespons — transaksi tidak dapat disimpan" tanpa insert.
  - Setelah print struk, bila `printBytes` return false → tampilkan dialog peringatan + batalkan insert transaksi tadi (rollback baris lokal yang sudah diinsert) — ATAU (lebih disukai): insert hanya **setelah** print sukses.

**Kriteria sukses:** printer dimatikan → dalam ≤5 detik indikator berubah; tombol simpan tiket tunai & form bagasi diblokir; tidak ada baris transaksi ditinggalkan pada DB lokal saat print gagal.

### Fitur 2 — Kolom Operan Terisi Otomatis (Rekap Transaksi / Setoran Kru)
**Rumus:** APP-OPERAN-02

**Sumber data:**
- Lapor Perpal: `t_bus_perpal` + field baru (F2.1): pilih **kota perpal** (dropdown dari kota urutan trayek `rute_trayek_urutan(rit)`) di form LaporPerpal, tersimpan pada migrasi DB (kolom `id_kota_perpal`, `nama_kota_perpal`).
- Penumpang titik naik–turun: `penjualan_tiket` (`kota_berangkat`, `kota_tujuan`, `jumlah_tiket`, `kategori_tiket`, `is_turun`, `is_batal`, `id_metode_bayar`, `tanggal_transaksi`) — sub menu Penjualan Tiket → Transaksi.
- Harga antar kota: konversi **jarak** `list_kota` (`jarak` per pasangan OD) × `hargaBatas` (Rp/km dari `user.harga_batas`, SharedPreferences) — sama dengan alur penjualan tiket (`_calculateTagihan`). `harga_kantor` di DB operasional banyak bernilai 0 sehingga hanya dipakai sebagai cadangan.

**Perilaku:**
- F2.1. Form Lapor Perpal terdapat dropdown "Kota Oper (titik perpal)". Disimpan lokal & dikirim ke endpoint `/api/laporkondisibus` (field tambahan `id_kota_perpal`).
- F2.2. Saat kru membuka Rekap Transaksi → pendapatan/pengeluaran, jika ada data perpal tercatat hari ini (rit aktif):
  - Sistem menghitung otomatis nilai **Operan (tag 33)**:
    `operan = Σ (tiket yang titik naiknya ≤ kota_perpal && kota tujuannya > kota_perpal) × harga_tarikan(kota_perpal → kota_tujuan masing-masing)`.
  - `harga_tarikan` = `pembulatanRibuan(jarak(kota_perpal → kota_tujuan) × hargaBatas)`; rumus yang sama dengan tagihan tiket penjualan (`lib/utils/harga_utils.dart`).
  - **Kategori harga khusus** (langganan, TNI, pelajar, sepi, gratis): harga tiket bisa di bawah tarikan penuh (field "Harga Tarikan" editable), sehingga nilai operan diskalakan sesuai uang yang benar-benar dibayar:
    `rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(kota_berangkat → kota_tujuan tiket)`, lalu `nilai segmen = harga_tarikan_segmen × rasio` (rasio maksimal 1.0). Tiket gratis (tagihan 0) → operan 0. Untuk tiket reguler rasio ≈ 1.0 sehingga hasilnya sama dengan tarikan penuh segmen.
  - Contoh: Jember→Yogya perpal di Probolinggo → semua penumpang dioper → setiap tiket dinilai harga tarikan Probolinggo→Yogya × jumlah_tiket (dikoreksi rasio harga kategori).
  - Nilai tag 71 (Tiket Operan) juga dihitung (sudah ada; dipastikan hanya tiket yang teroper).
- F2.3. Nilai auto diisi dengan mekanisme kontrol: terlihat label "Auto" dan tetap dapat di-edit manual; ketika kosong/perpal belum diisi → kolom operan manual seperti biasa.

**Kriteria sukses:** setelah mengisi Lapor Perpal + pilih kota oper, buka Rekap → kolom Operan terisi angka yang sesuai rumus; dapat diubah manual; premi bersih tetap konsisten (tidak double count).

**Implementasi mobile (29 Okt 2026 — APP-OPERAN-02):**
- DB lokal naik ke **versi 4**: `t_bus_perpal` + kolom `id_kota_perpal` (INTEGER) dan `nama_kota_perpal` (TEXT). Migrasi `onUpgrade` idempotent (`PRAGMA table_info` → `ALTER TABLE ADD COLUMN`).
- Endpoint `POST /api/laporkondisibus`: tambahan field opsional `id_kota_perpal`, `nama_kota_perpal` (**perlu penyesuaian di backend Laravel**).
- Perhitungan operan memakai tiket `status='Y'` (selaras dengan pendapatan rekap), `is_batal=0`, tunai (`id_metode_bayar=1`), rit & tanggal hari ini. Tiket kategori `operan` **dikecualikan** karena itu penumpang yang dioper *masuk* (pendapatan tag 71), bukan penumpang kita yang dioper keluar.
- Hasil auto hanya mengisi **tag 33 (Operan)**; **tag 71 (Tiket Operan) tetap** dari penjualan kategori `operan`. Dengan begitu rumus premi (`- operan + tiketOperan`) tidak double count. Uji angka: reguler 1.050.000 − operan auto 850.000 = pendapatan kotor 200.000 (tag 71 = 0).
- Harga segmen (urutan prioritas): (1) **konversi jarak** `pembulatanRibuan(jarak × hargaBatas)`, sama dengan `_calculateTagihan` — sumber utama karena `harga_kantor` banyak 0; (2) `list_kota.harga_kantor` pasangan OD perpal→tujuan (dua arah) bila operator mengisi manual; (3) selisih `harga_kantor` kumulatif pada `rute_trayek_urutan`. Bila `hargaBatas` kosong / jarak tidak ada → operan 0 dan kolom tetap manual.
- Koreksi kategori: nilai per baris tiket = `harga_segmen × rasio`, dengan `rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(OD tiket)` dibatasi 1.0. Sumber `jumlah_tagihan` adalah nilai "Harga Tarikan" yang tersimpan saat penjualan (termasuk hasil edit manual untuk langganan/TNI/pelajar/sepi). Bila `jumlah_tagihan` 0 (gratis) → operan 0; bila tarikan penuh OD tidak diketahui → pakai tarikan penuh segmen. **Keputusan bisnis (terkonfirmasi 29 Okt 2026): langganan bersifat proporsional** — tidak ada tarif flat per segmen, jadi rasio harga ini berlaku juga untuk langganan.
- **Koreksi hasil QA device (3 Nov 2026):** tiket gratis / bernilai 0 tidak lagi menambah `jumlahTiketOperan` (dipisah di log `tiket tanpa nilai`), karena jumlah tiket teroper dipakai untuk dasar setor/bagi hasil. Pembulatan ribuan hanya dilakukan pada harga segmen; nilai operan akhir = `harga_segmen × rasio` (rasio presisi penuh) dibulatkan ke rupiah — selisih Rp puluhan terhadap hitungan manual yang memakai rasio 1 desimal adalah wajar. Log menampilkan jarak 2 desimal, nilai mentah sebelum pembulatan, rasio 2 desimal, dan baris khusus untuk tiket tanpa diskon agar mudah diaudit.
- Tidak ada perpal hari ini / kota oper kosong / hasil 0 → kolom Operan manual seperti biasa.
- **Catatan versi DB:** Fase 3 (pembatalan bagasi) menaikkan DB ke **versi 5** (sudah diterapkan 3 Nov 2026: kolom batal pada `t_order_bagasi`).

### Fitur 3 — Pembatalan Bagasi (Kontrol Web; Mobile Sync)
**Rumus:** WEB-BAGASI-03 & APP-BAGASI-03

**Perilaku aplikasi web (modul legacy `mod_history_orderbagasi` — project web terpisah):**
- F3.1. Modul Penjualan → Sub menu Bagasi (`history_orderbagasi_view.php`): daftar order bagasi + kolom **Status** (AKTIF/BATAL) + tombol **"Batal"** per baris → modal konfirmasi dengan **alasan pembatalan wajib**. Tombol hanya muncul untuk user yang berhak dan disembunyikan bila order sudah batal.
- F3.2. Aksi Batal ditangani langsung oleh modul PHP (mysqli) saat form disubmit: `UPDATE t_order_bagasi SET is_batal=1, alasan_batal=?, tgl_batal=NOW(), id_user_batal=? WHERE id_order=?` (idempotent: hanya bila belum batal) + insert log `t_order_bagasi_status` status `BATAL`. Hak akses memakai daftar group admin `$ID_GROUP_BOLEH_BATAL` di controller (default `[1]`, **wajib disesuaikan** dengan group admin produksi).
- F3.3. Endpoint sync untuk mobile (Laravel, project backend terpisah): `GET /api/tampilorderbagasibatal?periode_awal=&periode_akhir=&no_pol=&id_bus=&rit=` mengikuti pola `tampilpenjualantiketbatal` → return array berisi minimal `id_order`, `alasan_batal`, `tgl_batal` (boleh field order lengkap). Kontrak lengkap + SQL migrasi server: `docs/api/bagasi-batal.md`.

**Perilaku aplikasi mobile:**
- F3.4. DB lokal naik ke **versi 5**: `t_order_bagasi` + kolom `is_batal` (INTEGER default 0), `alasan_batal` (TEXT), `tgl_batal` (TEXT). Migrasi `ALTER TABLE` idempotent, data lama dianggap aktif (`NULL` dianggap 0).
- F3.5. Menu Bagasi (History) ada tombol **Sync** (mirip tombol Sync pembatalan tiket di transaksi) → panggil endpoint GET batal → cocokkan per `id_order` → update lokal `is_batal=1` + alasan + tanggal. Rentang periode = tanggal order terlama di lokal s.d. hari ini; order yang tidak ada di lokal diabaikan (mobile tidak membuat data baru). Bila endpoint belum tersedia (404), tampilkan pesan jelas dan jangan ubah data.
- F3.6. **Semua perhitungan pendapatan bagasi** (`getSumJumlahPendapatanBagasi`, tag 3 rekap) mengecualikan `is_batal=1` (dan `NULL`).
- F3.7. Bagasi yang dibatalkan TIDAK dihapus, hanya ditandai BATAL (riwayat tetap), tidak berpengaruh pada premi, hanya pendapatan kotor/mengurangi perhitungan. Upload/QC mobile melewati order batal; kartu riwayat menampilkan chip **BATAL** merah + alasan/tanggal, `TERKIRIM` hijau (`status='Y'`), `PENDING` oranye.

**Kriteria sukses:** admin web membatalkan bagasi → status baris web BATAL + total tidak menghitung baris batal → kru buka app → tap Sync → status bagasi jadi BATAL + alasan tampil; angka pendapatan bagasi pada rekap tidak memasukkan bagasi batal; premi/setoran tidak berubah karena pembatalan bagasi; sync gagal/offline tidak mengubah data lokal; tidak ada data bagasi hilang.

**Status QA:** ✅ lulus uji manual 4 Nov 2026 — seluruh checklist `tasks.md` 3.4 terpenuhi (batal → sync → BATAL, total/rekap mengecualikan bagasi batal, premi/setoran tidak berubah, sync gagal tidak mengubah data, upgrade DB v4→v5 aman). Catatan deploy: route backend harus tanpa prefix `API\` dan kolom `is_batal` bertipe ENUM wajib ditulis string `'1'`/`'0'`.

**Batasan diketahui (backlog 3.5):** tombol **Aktifkan Ulang** di web belum tersinkron balik ke mobile (endpoint sync hanya mengirim baris batal). Status BATAL di mobile tidak otomatis kembali AKTIF; dampaknya hanya pada tampilan status/riwayat, bukan angka pendapatan. Bila dibutuhkan, tambahkan endpoint/log aktivasi atau sync dua arah (`id_order` + `is_batal`).

## Batasan (Non-goals)
- Tidak mengubah mekanisme pembayaran Faspay/non-tunai (hanya validasi printer untuk tunai & bagasi).
- Pembatalan tiket & bagasi dari **sisi mobile** tidak diizinkan (hanya menerima sync dari web).
- Tidak mengubah struktur `t_setoran_kru` (operan tetap sebagai tag transaksi 33).
- Aplikasi web tetap project terpisah (modul legacy `mod_history_orderbagasi`); repo ini hanya memuat spesifikasi/API contract (`docs/api/bagasi-batal.md`) dan implementasi mobile. Perubahan file PHP web tidak ikut di-commit di repo ini.
