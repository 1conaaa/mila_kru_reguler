# TASKS.md — Rencana Implementasi (Flutter Kru Reguler)

> Catatan: dokumen ini disalin ke root repo saat masuk mode implement. Checklist dikerjakan per fase; kotak `[ ]` diubah `[x]` saat selesai. **Git: tidak melakukan commit/push secara mandiri — commit & push hanya berdasarkan perintah eksplisit dari user (lihat "Aturan Git" di `agents.md`).** Bila user memerintahkan commit, gunakan prefix `feat(printer)`, `feat(operan)`, `feat(bagasi-batal)`.

---

## Fase 0 — Scaffolding Dokumen ✅
- [x] Salin `agents.md`, `prd.md`, `tasks.md` ke root repo (dokumen resmi tim). *(selesai — 3 file dibuat 24 Okt 2026)*
- [x] Verifikasi versi DB di `lib/database/database_helper.dart` (baseline versi 3) — catat bahwa migrasi fitur ini akan naik ke versi 4.
  - **Hasil verifikasi (24 Okt 2026):**
    - Versi DB saat ini: `version: 3` (baris 32 `database_helper.dart`)
    - Nama file DB: `bisapp_09032026-1.db` (baris 28)
    - `onUpgrade` **masih kosong** (belum ada penanganan migrasi sama sekali)
    - ⚠️ Konsekuensi: saat Fase 2 & 3 naikkan ke `version: 4`, handler `onUpgrade` wajib diimplementasi dengan `ALTER TABLE ... ADD COLUMN` (`t_bus_perpal`: `id_kota_perpal`, `nama_kota_perpal`; `t_order_bagasi`: `is_batal`, `alasan_batal`, `tgl_batal`) dan harus dibuat idempotent (tahan error "duplicate column name") karena user di lapangan bisa update versi app lebih dari sekali.

---

## Fase 1 — Fitur 1: Deteksi Printer Thermal Mati (APP-BLE-01) — ✅ SELESAI (26 Okt 2026): deep liveness probe lolos QA round 2 & round 3, disetujui user

### Hasil QA Round 1 (26 Okt 2026 — log real-device RPP02N)
- ✅ Yang berjalan baik: printer nyala → connect sukses, simpan tiket, cetak OK, indikator health check ikut berubah.
- ❌ Yang GAGAL: printer dimatikan → health check tetap `true` → transaksi tetap tersimpan & muncul "✅ Tiket berhasil dicetak!" palsu (Broken pipe spam di logcat).
- **Akar masalah ditemukan di source plugin `blue_thermal_printer 1.2.3` (Android)**:
  1. `isConnected` → `result.success(THREAD != null)` = state CACHE (bukan kondisi printer) → printer mati tetap `true`;
  2. `writeBytes` → `ConnectedThread.write()` MENELAN IOException (Broken pipe, hanya terlihat di logcat) TANPA melempar ulang → Dart selalu menerima `true`;
  3. One-byte write-test juga hanya masuk buffer RFCOMM — tidak membuktikan printer hidup.
- **Kesimpulan**: satu-satunya operasi plugin yang benar-benar menguji printer hidup adalah `connect()` — `socket.connect()` nyata; printer mati → `result.error("connect_error")` → Dart melempar exception.

### Rework `bluetooth_service.dart` (round 2 — metode deep liveness probe)

### 1.1 Service bluetooth (`lib/page/bluetooth_service.dart`) — ✅ [REWORK round 2: deep liveness probe]
- [x] Refactor `checkConnection()` → tetap ada (cached) untuk kompatibilitas pemanggil lama (main.dart/manifest/HistoryPembayaran); TIDAK dipakai validasi transaksi.
- [x] Tambah method `performHealthCheck()` (round 2):
  - [x] Lapis 1: state socket & device terpilih;
  - [x] Lapis 2: **deep probe** `_reconnectProbe(device)` = `disconnect()` + `connect(device)` dengan timeout 6 detik. Printer mati → `connect_error` → mark disconnected (+notifyListeners + stream false). Write-test byte NUL dihapus (terbukti palsu di Android);
  - [x] Guard `_healthCheckInProgress` mencegah probe beruntun.
- [x] Ubah `printBytes()` → return `Future<bool>`:
  - [x] kirim `writeBytes` dengan timeout 20 detik (res != true → mark disconnected);
  - [x] **verifikasi PASCA-cetak**: tunggu estimasi drain (bytes.len ÷ 1200 B/ms… konservatif 9600 bps, min 0.8 s, max 15 s) supaya struk tak terpotong, lalu deep probe → gagal → mark disconnected + return false (pemanggil rollback);
  - [x] guard `_printInProgress` menahan timer probe saat sesi cetak berjalan.
- [x] Ubah timer periodik `_startConnectionCheck()` (5 detik) → panggil `performHealthCheck()`; `_selectedDevice` DIPERTAHANKAN saat mati agar otomatis reconnect ketika printer kembali menyala.
- [x] `connect()` service: set `_printerHealthy` + jalankan timer; catch tetap rethrow.

### 1.2 Penjualan tiket (`lib/view/View_PenjualanTiket.dart`)
- [x] Sebelum insert transaksi TUNAI: `_checkPrinterConnection()` kini memanggil `printerService.performHealthCheck()`; jika `false` → dialog "Printer Tidak Terhubung" muncul / tombol Simpan diblokir, tidak ada insert.
- [x] Urutan simpan→cetak→rollback:
  - `_kirimValue()` kini return `Future<int?>` (id hasil insert, `null` bila gagal/diblok);
  - `printTicket()` kini return `Future<bool>` (`false` bila printer tidak merespons/`printBytes` gagal/bytes kosong/dialog dibatalkan);
  - Tombol Simpan: insert → print → bila `printTicket() == false` → `_hapusTransaksiGagalCetak(insertedId)` menghapus baris `penjualan_tiket` yang baru dibuat + SnackBar "Transaksi dibatalkan: struk tidak tercetak" + form TIDAK direset (bisa dicetak ulang).
- [x] Validasi dialog "Printer Tidak Terhubung" tetap dipakai, tapi kini diisi dari health check BARU (deteksi printer mati nyata).

### 1.3 Bagasi (`lib/view/View_FormBagasiBus.dart`)
- [x] Validasi 4 (printer) di `_buildSubmitButton` → pakai `performHealthCheck()`; double-check pre-insert → `performHealthCheck()`.
- [x] Bila gagal → SnackBar spesifik "Printer belum terhubung".
- [x] Urutan insert→print→rollback:
  - `_submitForm()` kini return `Future<String?>` (`id_order`);
  - setelah `printer.printBytes(bytes)`, hasil dicek: bila `false` → `_hapusBagasiGagalCetak(id_order)` menghapus baris `t_order_bagasi` + toast "Bagasi dibatalkan: tiket tidak tercetak" + `_refreshData()`.
- [x] Helper baru `_hapusBagasiGagalCetak()` (delete by `id_order`).

### 1.4 QA manual round 2 (✅ SELESAI — diuji di device Android, printer RPP02N, 26 Okt 2026: disetujui user)
- [x] Uji: printer nyala → simpan tiket tunai OK, struk keluar (akan lebih lambat ±2–8 s karena probe pasca-cetak → wajar).
- [x] Uji: printer nyala → matikan printer (listrik) → dalam ≤10 detik indikator app jadi merah/off (probe periodik tiap 5 s).
- [x] Uji: printer mati → coba simpan tiket tunai & bagasi → DIBLOKIR ("Printer Tidak Terhubung"), tidak ada baris di sqflite.
- [x] Uji: printer mati → simpan sempat jalan sebelum deteksi → probe pasca-cetak gagal → transaksi/bagasi di-ROLLBACK + toast "Struk TIDAK tercetak".
- [x] Uji: nyala kan printer kembali → status otomatis kembali "terhubung" oleh probe periodik (tanpa Set Printer ulang), simpan sukses.
- [x] Uji: tiket non-tunai (Faspay) tidak terdampak (boleh disimpan tanpa printer).
- [x] Uji: kondisi normal — pastikan TIDAK ada struk terpotong (drain konservatif 9600 bps).

### Hasil QA Round 2 (26 Okt 2026 — log real-device RPP02N, tiket Yogyakarta)
- ✅ **FITUR INTI BEKERJA**: tiket ke-2 (Rp 170.000) saat printer mati → `health check: false` → **tidak ada `_kirimValue` di log** → transaksi TIDAK tersimpan (validasi pre-save memblokir).
- ✅ Probe pasca-cetak & rollback ok pada struk pertama (7769 bytes, drain 6474 ms, verifikasi jalan).
- ❌ **BUG: probe saling berlomba (race)** — probe pasca-cetak `printBytes` bersinggungan dengan probe timer 5 s → dua `connect()` paralel ke device yang sama → salah satu gagal `read failed, socket might closed or timeout (ret:-1)` → printer yang **HIDUP** sempat salah tandai mati (false positive), lalu probe kedua sukses.
- ❌ **BUG: `setState() called after dispose(): _PenjualanFormState`** di `View_PenjualanTiket.dart` — halaman ditutup saat flow cetak masih berjalan.

### 🔁 Round 3 — perbaikan atas QA Round 2 (26 Okt 2026)
- [x] `bluetooth_service.dart`: **serialisasi probe** — semua probe (UI, timer, pasca-cetak) mengantri di `_probeBusy`; tidak ada lagi 2 `connect()` paralel. `_healthCheckInProgress` diganti `_probeBusy` di dalam `_serialLivenessProbe()` (retry ×2, jeda 600 ms — race biasanya pulih; printer benar-benar mati gagal 2×). Probe pasca-cetak & `performHealthCheck()` sama-sama lewat jalur ini.
- [x] `connect()` service juga menunggu `_probeBusy` selesai (koneksi manual tidak berbenturan dengan probe).
- [x] Timer periodik skip tick bila `_probeBusy` (tidak menumpuk backlog probe saat printer mati).
- [x] `View_PenjualanTiket.dart`: guard `if (!mounted) return` di seluruh flow tombol Simpan (setelah `_checkPrinterConnection`, `pilihPrinter`, `_kirimValue`, `printTicket`, `_hapusTransaksiGagalCetak`), di `_onPrinterConnectionChanged`, `_checkPrinterConnection`, dan setState printTicket gagal.
- [x] `View_FormBagasiBus.dart`: guard `mounted` di flow tombol Simpan (double-check printer, `_submitForm`, `getTicketBagasi`/`printBytes`, finally `_isSubmitting`), `_refreshData`, `_checkPrinterConnection`.
- [x] QA ulang round 3: skenario race (cetak struk panjang sementara probe timer jalan) tidak boleh lagi muncul "⚠️ Printer terdeteksi mati" palsu di log saat printer hidup.
- [x] QA ulang round 3: navigasi keluar form tiket saat cetak jalan → tidak ada lagi `setState() called after dispose()`.
- [x] QA ulang round 3: klok skenario penuh QA round 2 (7 butir di atas) sambil perhatikan log.

### ✅ STATUS FASE 1: SELESAI — QA round 2 & round 3 lolos, disetujui user (26 Okt 2026)

---

## Fase 2 — Fitur 2: Operan Otomatis dari Lapor Perpal (APP-OPERAN-02)

### 2.1 Migrasi DB & model
- [x] `database_helper.dart`: versi 4 (`onUpgrade`) → `t_bus_perpal` tambah kolom `id_kota_perpal` (nullable), `nama_kota_perpal` (nullable). Migrasi idempotent via `_addColumnIfNotExists` (`PRAGMA table_info` + `ALTER TABLE`), aman untuk upgrade berulang & install bersih. *(29 Okt 2026)*
- [x] Perbarui fungsi `insertBusPerpal` (lib/services/bus_perpal_service.dart) menerima & menyimpan kedua kolom (`idKotaPerpal`, `namaKotaPerpal` opsional). *(29 Okt 2026)*
- [x] Model `t_bus_perpal` sesuai — service memakai map langsung; tidak ada file model terpisah, jadi cukup struktur map di `insertBusPerpal`. Tambah `getPerpalHariIni({noPol, idBus})`. *(29 Okt 2026)*
- Catatan: Fase 3 (bagasi batal) memakai **versi 5** (bukan lagi 4), karena versi 4 sudah dipakai fitur ini.

### 2.2 Form Lapor Perpal (`lib/page/LaporPerpal.dart`)
- [x] Tambah dropdown "Kota Oper (titik perpal)" — sumber list: `getRuteTrayekUrutan(rit)` (urut sesuai rit, dedupe per `id_kota_berangkat`). *(29 Okt 2026)*
- [x] Wajib dipilih bila kategori = Operasi (`'1'`); kategori lain opsional (validator kondisional + hint). *(29 Okt 2026)*
- [x] Sertakan `id_kota_perpal` & `nama_kota_perpal` di payload POST `/api/laporkondisibus` (`ApiHelperSaveLaporPerpal.dart`) + disimpan lokal via `insertBusPerpal`. *(29 Okt 2026)*

### 2.3 Kalkulator operan baru (`lib/utils/operan_calculator.dart`)
- [x] Buat utility `OperanCalculator` singleton dengan `hitungOperanAuto({rit, idKotaPerpal, kodeTrayek?})` → `{'totalOperan', 'jumlahTiketOperan'}` dan versi detail `hitungDetailOperan(...)`. *(29 Okt 2026)*
- [x] Logic: tiket hari ini rit aktif, `is_batal=0`, tunai (`id_metode_bayar=1`), **`status='Y'`** (selaras pendapatan rekap), kategori `operan` dikecualikan; filter `rank(naik) ≤ rank(perpal) && rank(turun) > rank(perpal)`; harga segmen per tiket × `jumlah_tiket`. *(29 Okt 2026)*
- [x] **Revisi sumber harga (29 Okt 2026):** `harga_kantor` di data operasional bernilai 0 → harga segmen dihitung dari **jarak** seperti alur penjualan tiket: `pembulatanRibuan(jarak(perpal→tujuan) × hargaBatas)` (`lib/utils/harga_utils.dart`, `hargaBatas` ← SharedPreferences `user.harga_batas`). Urutan prioritas: (1) konversi jarak, (2) `list_kota.harga_kantor` bila &gt; 0, (3) selisih `harga_kantor` kumulatif `rute_trayek_urutan`. `View_PenjualanTiket.pembulatanRibuan` didelegasikan ke util yang sama agar rumus tunggal.
- [x] **Koreksi kategori harga khusus (29 Okt 2026):** langganan/TNI/pelajar/sepi punya "Harga Tarikan" editable (bisa di bawah tarikan penuh), gratis = 0. Nilai operan per baris tiket diskalakan `rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(OD tiket)` (maks 1.0) → tidak menagih kru melebihi uang yang diterima; tiket gratis bernilai 0. Rata-rata segmen per tujuan dilaporkan di `detail`.
- [x] Urutan/rank kota mengikuti arah rit (`getRuteTrayekUrutan`: rit 1 ASC, rit 2 DESC) sehingga rumus benar untuk dua arah. *(29 Okt 2026)*

### 2.4 Integrasi ke rekap & setoran
- [x] `lib/handlers/rekap_transaksi_handler.dart` → `loadLastRekapData` menambah `operanAuto` (dari perpal hari ini + `OperanCalculator`) sebagai sumber nilai tag 33. *(29 Okt 2026)*
- [x] `lib/view/View_FormRekapTransaksi.dart`: tag 33 diisi otomatis + label **"(Auto)"** (via `SingleField.labelSuffix` ← `KategoriSection.autoTagIds`); label hilang saat diedit manual; tag 33 tetap editable & tersimpan ke `t_setoran_kru`. *(29 Okt 2026)*
- [x] `premi_bersih_calculator.dart` tidak diubah — hanya sumber nilai controller 33 yang berubah. *(29 Okt 2026)*
- [x] Anti double count: tag 71 **tidak** ikut diisi nilai operan (tetap dari penjualan kategori `operan`). Verifikasi angka: reguler 1.050.000 − operan auto 850.000 = kotor 200.000; rumus `- operan + tiketOperan` konsisten. *(29 Okt 2026)*

### 2.5 QA manual (checklist) — ⏳ MENUNGGU UJI DI DEVICE
- [ ] Buat lopor perpal rit 1 (Jember–Yogya) kota oper = Probolinggo; jual tiket Jember→Yogya 3 kursi.
- [ ] Buka Rekap → kolom Operan terisi = 3 × `pembulatanRibuan(jarak Probolinggo→Yogya × hargaBatas)` (label "(Auto)").
- [ ] Tiket kategori **langganan/TNI** (harga tarikan diedit di bawah tarikan penuh) → nilai operan ikut turun sesuai rasio harga; log menampilkan `diskon: Rp <aktual>/kursi vs tarikan Rp <penuh> → rasio <x>%`. Tiket gratis → operan 0.
- [ ] Edit manual kolom operan → terganti dengan angka manual & disimpan t_setoran_kru tag 33 (label Auto hilang).
- [ ] Rit tanpa perpal → kolom operan kosong (manual).
- [ ] Upgrade DB dari versi 3 asli (data lama utuh, kolom baru muncul) + install bersih.

### 2.6 Temuan QA device (3 Nov 2026)
- [x] **Tiket gratis ikut dihitung "tiket teroper"** → `jumlahTiketOperan` kini hanya menghitung tiket dengan nilai operan > 0; tiket gratis/tanpa nilai dipisah ke log `tiket tanpa nilai=<n>` (tetap muncul di `detail`). *(3 Nov 2026)*
- [x] **Selisih Rp23 pada tiket 4 bukan bug hitung** → log lama membulatkan rasio ke 1 desimal (73,5%). Rasio sebenarnya 73,5294% sehingga `79.000 × 0,735294 = 58.088`. Log diperbaiki: rasio 2 desimal + perhitungan lengkap `segmen × rasio`. *(3 Nov 2026)*
- [x] **Log tiket tanpa diskon tidak muncul** → sekarang selalu ada baris `[OPERAN] Tiket <id> kategori <kategori> tanpa diskon (rasio 100,00%) → segmen penuh Rp ...`. *(3 Nov 2026)*
- [x] Log harga segmen menampilkan jarak 2 desimal + nilai mentah sebelum pembulatan (`343,04 km × 230 = 78.899,2 → dibulatkan Rp 79.000`) agar selisih pembulatan tidak disalahartikan. *(3 Nov 2026)*
- [x] **Fee OTA 0 bukan bug** → query hanya menjumlahkan `kategori_tiket IN ('red_bus','traveloka')`; sesi QA semua tiket tunai/reguler sehingga wajar 0. *(3 Nov 2026)*
- [ ] Ulangi QA: 4 tiket (TNI, reguler, gratis, langganan) → total operan & jumlah tiket teroper sesuai, lalu uji edit manual & simpan tag 33.

---

## Fase 3 — Fitur 3: Pembatalan Bagasi (WEB-BAGASI-03 / APP-BAGASI-03) — ✅ SELESAI (4 Nov 2026): QA manual 3.4 lolos semua

### 3.1 Spec & API contract (dokumen untuk tim web)
- [x] Buat `docs/api/bagasi-batal.md`: kontrak `GET /api/tampilorderbagasibatal`, SQL migrasi server (`is_batal`, `alasan_batal`, `tgl_batal`, `id_user_batal`), aturan sync mobile, dan panduan implementasi web. *(3 Nov 2026)*
- [x] UI web (modul Penjualan → Bagasi, legacy PHP `mod_history_orderbagasi`): tombol "Batal" per baris + konfirmasi alasan wajib + kolom status BATAL + hak akses group admin. *(3 Nov 2026 — file web ada di project terpisah `~/StudioProjects/frontend/mod_history_orderbagasi`, tidak di-commit di repo mobile)*
- [x] **Perbaikan bug (4 Nov 2026):** batal/aktifkan ulang memproses **semua baris** dengan `id_order` yang sama (sebelumnya `LIMIT 1` + update per PK → pesan palsu "sudah dibatalkan sebelumnya" bila `id_order` punya baris ganda hasil upload ulang). Pesan "sudah batal" kini hanya muncul bila semua baris benar-benar batal, plus info tanggal/alasan + saran tombol Aktifkan kembali.
- [x] **Perbaikan bug ENUM (4 Nov 2026):** kolom server `is_batal` bertipe `ENUM('0','1')`; nilai wajib string `'1'`/`'0'` (angka dibaca MySQL sebagai *index enum*, sehingga `1` → `'0'` dan `0` → `''`). Semua UPDATE web + Laravel diperbaiki; data rusak (`is_batal=''`) dinormalisasi ke `'0'`.
- [x] **Perbaikan route backend (4 Nov 2026):** `tampilorderbagasibatal` & `batalorderbagasi` di `routes/api.php` memakai `OrderBagasiController@...` (bukan `API\OrderBagasiController@...` yang tidak ada). Endpoint Laravel juga diubah agar membatalkan/mengaktifkan semua baris `id_order` + log status per baris bersifat opsional.
- [x] **Diagnosis sync mobile gagal (4 Nov 2026):** server produksi masih mengembalikan `500 — Target class [App\Http\Controllers\API\OrderBagasiController] does not exist` untuk `GET /api/tampilorderbagasibatal` dan `POST /api/batalorderbagasi` (route `api.php` belum ikut di-deploy / masih berprefix `API\`). `POST /api/aktifkanorderbagasi` sudah benar (mengembalikan 422 validasi). Perbaikan: deploy ulang `api.php` + `OrderBagasiController.php`.
- [x] **Ketahanan sync mobile (4 Nov 2026):** endpoint `tampilorderbagasibatal` memakai **LEFT JOIN** (baris batal tidak hilang bila relasi master hilang), filter `is_batal IN ('1','Y','y')`, dan ketiga endpoint batal/aktifkan diberi middleware `auth`. Service mobile: timeout 25 detik, pesan 401/403 = login ulang, pesan 500 memuat potongan error server.

### 3.2 Migrasi DB & service mobile
- [x] `database_helper.dart` versi 5 → `t_order_bagasi` tambah `is_batal` (INTEGER default 0), `alasan_batal` (TEXT nullable), `tgl_batal` (TEXT nullable); migrasi `_addColumnIfNotExists` (idempotent) + definisi `CREATE TABLE` untuk install bersih. *(3 Nov 2026)*
- [x] `lib/services/order_bagasi_service.dart` (singleton) → `syncBatalBagasiData({token, noPol, idBus, rit, periodeAwal?, periodeAkhir?})`: panggil `GET /api/tampilorderbagasibatal`, cocokkan `id_order`, set `is_batal=1` + alasan + tanggal lokal; 404/offline tidak mengubah data. *(3 Nov 2026)*
- [x] Update semua fungsi pendapatan bagasi (`databaseHelper.getSumJumlahPendapatanBagasi`, tag 3 rekap) → `WHERE (is_batal IS NULL OR is_batal = 0)`. *(3 Nov 2026)*
- [x] `getAllTransaksiBagasi` & `getDataTransaksiBagasiTerakhir` ikut mengambil `is_batal`, `alasan_batal`, `tgl_batal`. *(3 Nov 2026)*

### 3.3 UI mobile (sync only)
- [x] `View_HistoryBagasiBus.dart`: tombol **Sync** di AppBar (mirip Sync pembatalan tiket) + loading; rentang periode dari tanggal order terlama lokal s.d. hari ini. *(3 Nov 2026)*
- [x] Tidak ada tombol/aksi membatalkan bagasi dari mobile. *(3 Nov 2026)*
- [x] Chip/label status: **BATAL** merah + alasan/tanggal batal; **TERKIRIM** hijau (`status='Y'`); **PENDING** oranye. *(3 Nov 2026)*
- [x] Upload/QC melewati order `is_batal=1` (tidak mengirim ulang bagasi batal). *(3 Nov 2026)*

### 3.4 QA manual (checklist) — ✅ LULUS (4 Nov 2026)
- [x] Web → batal bagasi X → app → Sync → bagasi X status BATAL + alasan/tanggal tampil. *(lolos 4 Nov 2026; prasyarat SQL migrasi server + `$ID_GROUP_BOLEH_BATAL` + route `tampilorderbagasibatal` sudah beres)*
- [x] Bagasi X tidak dihitung di pendapatan bagasi (Rekap tidak memuat). *(lolos 4 Nov 2026)*
- [x] Setoran/premi (tag 60/61/27/32) TIDAK berubah dari pembatalan bagasi yang sudah masuk rekap. *(lolos 4 Nov 2026)*
- [x] Sync gagal/offline/404 → tidak ada bagasi berubah status (pesan error jelas). *(lolos 4 Nov 2026)*
- [x] Upgrade DB lokal v4 → v5: data bagasi lama utuh, `is_batal` terbaca 0; install bersih juga normal. *(lolos 4 Nov 2026)*

### 3.5 Batasan diketahui (backlog) — sinkronisasi "Aktifkan Ulang"
- [ ] **Status BATAL di mobile belum kembali AKTIF** bila admin menekan **Aktifkan Ulang** di web. Penyebab: endpoint `GET /api/tampilorderbagasibatal` hanya mengirim baris `is_batal = 1`, sedangkan baris yang diaktifkan ulang (`is_batal = 0`) tidak ikut terkirim. Data lokal mobile tetap BATAL sampai ada mekanisme tambahan.
  - **Dampak:** tampilan status/riwayat di mobile bisa berbeda dari web. Angka pendapatan tetap aman (rekap mobile mengecualikan baris batal; baris aktif di web kembali dihitung di web).
  - **Opsi implementasi (bila dibutuhkan):**
    1. Endpoint baru `GET /api/tampilorderbagasiaktif` yang membaca log `t_order_bagasi_status` berstatus `AKTIF` + join ke `t_order_bagasi` untuk mendapatkan `id_order` bisnis; mobile set `is_batal=0` dan kosongkan `alasan_batal`/`tgl_batal`.
    2. Atau ubah endpoint sync menjadi **dua arah**: kirim pasangan `id_order` + `is_batal` (aktif & batal) pada rentang periode, lalu mobile update keduanya.
  - **Catatan:** jangan hapus data saat aktivasi; cukup reset flag + alasan/tanggal (mengikuti pola pembatalan).

---

## Fase 4 — Rangkuman & Integrasi
- [ ] Uji gabungan: perpal → operan auto → simpan rekap → printer OK.
- [ ] Regression: transaksi non-tunai, push data (`data_pusher_service`), premi harian.
- [ ] Versi bump aplikasi ke 1.0.1+48 di `pubspec.yaml`.
- [ ] Update README.md (bagian changelog singkat).

## Risiko & Mitigasi
| Risiko | Mitigasi |
|---|---|
| Write-test bluetooth bisa "mencetak" karakter liar di kertas | Gunakan byte CTL (mis. ESC @ init / throwaway line feed dengan jumlah minimal) → diuji ke printer target sebelum rilis |
| Kegagalan print di tengah transaksi menyisakan baris DB | Insert setelah print sukses, atau transaksi rollback |
| Operan double count (tag 33 vs 71) | Uji premi bersih pada kombinasi rit; satukan rumus di OperanCalculator |
| DB versi naik membuat device lama gagal upgrade | Hanya `ALTER TABLE ADD COLUMN`, uji upgrade dari DB versi 3 asli |
| Web (bagasi batal) belum dirilis saat mobile update | Sync endpoint 404 → ditoleransi (lempar pesan "server belum mendukung pembatalan bagasi") |
