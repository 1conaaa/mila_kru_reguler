# TASKS.md — Rencana Implementasi (Flutter Kru Reguler)

> Catatan: dokumen ini disalin ke root repo saat masuk mode implement. Checklist dikerjakan per fase; kotak `[ ]` diubah `[x]` saat selesai. **Git: tidak melakukan commit/push secara mandiri — commit & push hanya berdasarkan perintah eksplisit dari user (lihat "Aturan Git" di `agents.md`).** Bila user memerintahkan commit, gunakan prefix `feat(printer)`, `feat(operan)`, `feat(bagasi-batal)`.
>
> **Update 22 Nov 2026:** QA manual menyeluruh oleh user dinyatakan **sesuai untuk seluruh fungsi yang dibutuhkan**. Checklist QA di Fase 2, 4, 8, dan 9 ditandai selesai. Item di luar QA manual (prasyarat/deploy server, audit duplikat, bump versi aplikasi, README) sengaja tetap terbuka sampai ada perintah/verifikasi terpisah.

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
- [x] **Revisi aturan kategori (11 Nov 2026):** reguler = **100%** `harga_segmen` titik oper (perpal→tujuan); TNI & langganan = **50%** dari harga tarif yang dibayarkan per kursi (`jumlah_tagihan ÷ jumlah_tiket`), **dibulatkan ke ribuan** (`pembulatanRibuan`); pelajar/sepi/gratis & kategori lain tetap memakai rasio harga. Log audit menampilkan basis 50% dan 100% segmen. *(11 Nov 2026)*
- [x] Urutan/rank kota mengikuti arah rit (`getRuteTrayekUrutan`: rit 1 ASC, rit 2 DESC) sehingga rumus benar untuk dua arah. *(29 Okt 2026)*

### 2.4 Integrasi ke rekap & setoran
- [x] `lib/handlers/rekap_transaksi_handler.dart` → `loadLastRekapData` menambah `operanAuto` (dari perpal hari ini + `OperanCalculator`) sebagai sumber nilai tag 33. *(29 Okt 2026)*
- [x] `lib/view/View_FormRekapTransaksi.dart`: tag 33 diisi otomatis + label **"(Auto)"** (via `SingleField.labelSuffix` ← `KategoriSection.autoTagIds`); label hilang saat diedit manual; tag 33 tetap editable & tersimpan ke `t_setoran_kru`. *(29 Okt 2026)*
- [x] `premi_bersih_calculator.dart` tidak diubah — hanya sumber nilai controller 33 yang berubah. *(29 Okt 2026)*
- [x] Anti double count: tag 71 **tidak** ikut diisi nilai operan (tetap dari penjualan kategori `operan`). Verifikasi angka: reguler 1.050.000 − operan auto 850.000 = kotor 200.000; rumus `- operan + tiketOperan` konsisten. *(29 Okt 2026)*

### 2.5 QA manual (checklist) — ✅ LULUS (22 Nov 2026, QA menyeluruh oleh user)
- [x] Buat lopor perpal rit 1 (Jember–Yogya) kota oper = Probolinggo; jual tiket Jember→Yogya 3 kursi. *(22 Nov 2026)*
- [x] Buka Rekap → kolom Operan terisi = 3 × `pembulatanRibuan(jarak Probolinggo→Yogya × hargaBatas)` (label "(Auto)"). *(22 Nov 2026)*
- [x] Tiket kategori **langganan/TNI** (harga tarikan diedit di bawah tarikan penuh) → nilai operan ikut turun sesuai rasio harga; log menampilkan `diskon: Rp <aktual>/kursi vs tarikan Rp <penuh> → rasio <x>%`. Tiket gratis → operan 0. *(22 Nov 2026; untuk TNI/langganan berlaku aturan revisi 50% dibulatkan ribuan — lihat 2.7)*
- [x] Edit manual kolom operan → terganti dengan angka manual & disimpan t_setoran_kru tag 33 (label Auto hilang). *(22 Nov 2026)*
- [x] Rit tanpa perpal → kolom operan kosong (manual). *(22 Nov 2026)*
- [x] Upgrade DB dari versi 3 asli (data lama utuh, kolom baru muncul) + install bersih. *(22 Nov 2026)*

### 2.6 Temuan QA device (3 Nov 2026)
- [x] **Tiket gratis ikut dihitung "tiket teroper"** → `jumlahTiketOperan` kini hanya menghitung tiket dengan nilai operan > 0; tiket gratis/tanpa nilai dipisah ke log `tiket tanpa nilai=<n>` (tetap muncul di `detail`). *(3 Nov 2026)*
- [x] **Selisih Rp23 pada tiket 4 bukan bug hitung** → log lama membulatkan rasio ke 1 desimal (73,5%). Rasio sebenarnya 73,5294% sehingga `79.000 × 0,735294 = 58.088`. Log diperbaiki: rasio 2 desimal + perhitungan lengkap `segmen × rasio`. *(3 Nov 2026)*
- [x] **Log tiket tanpa diskon tidak muncul** → sekarang selalu ada baris `[OPERAN] Tiket <id> kategori <kategori> tanpa diskon (rasio 100,00%) → segmen penuh Rp ...`. *(3 Nov 2026)*
- [x] Log harga segmen menampilkan jarak 2 desimal + nilai mentah sebelum pembulatan (`343,04 km × 230 = 78.899,2 → dibulatkan Rp 79.000`) agar selisih pembulatan tidak disalahartikan. *(3 Nov 2026)*
- [x] **Fee OTA 0 bukan bug** → query hanya menjumlahkan `kategori_tiket IN ('red_bus','traveloka')`; sesi QA semua tiket tunai/reguler sehingga wajar 0. *(3 Nov 2026)*
- [x] Ulangi QA: 4 tiket (TNI, reguler, gratis, langganan) → total operan & jumlah tiket teroper sesuai, lalu uji edit manual & simpan tag 33. *(lulus 22 Nov 2026)*

### 2.7 Revisi aturan operan reguler/TNI/langganan (11 Nov 2026) — ✅ kode + QA device selesai (22 Nov 2026)
- [x] `lib/utils/operan_calculator.dart`: reguler = **100%** `harga_segmen` titik oper (perpal→tujuan); TNI & langganan = **50%** dari `(jumlah_tagihan ÷ jumlah_tiket)`, dibulatkan `HargaUtils.pembulatanRibuan`; pelajar/sepi/gratis & kategori lain tetap memakai rasio harga. *(11 Nov 2026)*
- [x] Log audit menampilkan basis **50%** (TNI/langganan) dan **100% segmen** (reguler) agar mudah dicek. *(11 Nov 2026)*
- [x] `lib/view/widgets/single_field.dart` + `dynamic_field.dart`: kolom Operan (tag 33) tampil angka bulat tanpa titik/koma/desimal; field rupiah lain tetap format ribuan. *(11 Nov 2026)*
- [x] QA device: TNI/langganan 50% dibulatkan ke ribuan, reguler 100% segmen, pelajar/sepi tetap rasio; kolom Operan tampil `40000` (bukan `40.000`). *(lulus 22 Nov 2026)*
- [x] Verifikasi nilai tag 33 di Rekap Transaksi setelah simpan/print. *(lulus 22 Nov 2026)*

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

### 3.6 Aplikasi kontrol — tampilkan bagasi batal (KONTROL-BAGASI-01) — ✅ selesai + QA (11 Nov 2026)
- [x] `bis_kontrol_mila/lib/api/ApiOrderBagasi.dart` → `fetchOrderBagasiBatal()` memanggil `GET /api/tampilorderbagasibatal` dengan `periode_awal`, `periode_akhir`, `no_pol`, `id_bus` (tanpa `rit` = semua RIT). *(11 Nov 2026)*
- [x] `bis_kontrol_mila/lib/view/View_HistoryBagasiBus.dart` → ambil data batal, normalisasi `is_batal`, gabung per `id_order` tanpa duplikasi; baris batal yang tidak ada di `cariorderbagasi` tetap ditambahkan. *(11 Nov 2026)*
- [x] Kartu batal: chip **BATAL** merah + baris Status / Alasan Batal / Tanggal Batal; filter **Semua / Aktif / Batal**; banner bila endpoint batal gagal. *(11 Nov 2026)*
- [x] Endpoint batal diverifikasi **HTTP 200** dengan data batal nyata; `flutter analyze` file target tanpa error. *(11 Nov 2026)*
- [x] QA manual: data batal tampil lengkap (chip, alasan, tanggal), filter Batal benar, dan tidak ada baris dobel. *(lulus 11 Nov 2026)*

---

## Fase 4 — Rangkuman & Integrasi
> Dikerjakan **setelah Fase 5 & 6** selesai. Checklist rilis tambahan ada di Fase 7.

- [x] Uji gabungan: perpal → operan auto → simpan rekap → printer OK. *(lulus 22 Nov 2026)*
- [x] Regression: transaksi non-tunai, push data (`data_pusher_service`), premi harian. *(lulus 22 Nov 2026)*
- [x] Regression aksi "sudah turun" berbasis id baris (`setIsTurunByIds`) — push `is_turun` tetap `getPenjualanForPush`/`markPenjualanPushed`, `status='Y'` tidak direset. Analyze bersih, QA device pending di Fase 10.3. *(2 Des 2026)*
- [ ] Versi bump aplikasi ke 1.0.1+48 di `pubspec.yaml`.
- [ ] Update README.md (bagian changelog singkat).

---

## Alur Eksekusi Lintas Aplikasi (Fase 5–7)

```
Fase 5A Backend tulis (store upsert)      ─┐
Fase 5B Mobile DB v6 + service + push     ─┼─► Fase 5C QA mobile
                                           │
Fase 6A Backend baca (index + is_turun)   ─┼─► Fase 6B UI kontrol ─► Fase 6C QA end-to-end
                                           │
Fase 7  Regresi, audit duplikat, rilis    ─┘
```

- 5A dan 5B boleh dikoding paralel, tetapi **QA mobile (5C) menunggu 5A di-deploy**.
- 6B boleh dikoding paralel, tetapi **QA kontrol (6C) menunggu 5C lolos + 6A di-deploy**.
- Aplikasi kontrol tidak bisa menampilkan sisa penumpang bila `index` belum mengirim `is_turun`.

---

## Fase 5 — APP-TURUN-04: Push `is_turun` (Sisa Penumpang) Idempotent — ✅ kode + QA lulus (11 Nov 2026)

> **Tujuan:** status "sudah turun" yang dihitung lokal bisa dikirim ke server; push berulang hanya meng-update baris yang sama (tidak membuat duplikat / merusak data lama).
>
> **Temuan awal:** `is_turun` sudah dikirim di `_pushDataPenjualan` (`View_HistoryTransaksi.dart:160`), tetapi push hanya membaca `status='N'` sehingga perubahan pada baris `status='Y'` tidak pernah terkirim ulang. Backend `PenjualanTiketController@store` saat ini selalu insert.

### 5.1 Prasyarat backend (blocking)
> **Status 10 Nov 2026:** struktur kolom sudah dikonfirmasi dari phpMyAdmin. Detail index (`id` unique/primary + komposisi 13 kolom) belum terlihat dari daftar kolom; **audit duplikat tetap wajib sebelum rilis.**
- [x] Konfirmasi tipe kolom (10 Nov 2026): `is_turun int(1) NULL DEFAULT NULL`; `status enum('Y','N') NOT NULL DEFAULT 'N'`; `is_batal enum('0','1') NOT NULL DEFAULT '0'`; `fupload`/`file_name varchar(100)`; `created_at`/`updated_at` datetime NOT NULL tanpa default (ditangani Eloquent).
- [x] Konfirmasi `id` = `int(4) AUTO_INCREMENT` (berlabel Index); 13 kolom `tgl_transaksi` s.d. `pendapatan` berlabel `PrimaryIndex` (10 Nov 2026).
- [ ] Jalankan `SHOW INDEX FROM t_penjualan_tiket_bis;` / `SHOW CREATE TABLE t_penjualan_tiket_bis;` → pastikan `id` UNIQUE/PRIMARY dan ketahui komposisi index 13 kolom (detail index belum ditampilkan).
- [ ] Backup tabel sebelum audit/cleanup.
- [ ] Audit duplikat lama (read-only):
  ```sql
  SELECT tgl_transaksi, id_personil, id_bus, COUNT(*) AS jml,
         GROUP_CONCAT(id ORDER BY id) AS ids
  FROM t_penjualan_tiket_bis
  GROUP BY tgl_transaksi, id_personil, id_bus
  HAVING jml > 1
  ORDER BY tgl_transaksi DESC;
  ```
- [ ] Putuskan cleanup duplikat lama (manual/DBA setelah review, **bukan** auto-delete saat request). Duplikat lama membuat total & sisa di aplikasi kontrol dobel.
- [ ] (Opsional) tambah index non-unik `(tgl_transaksi, id_personil, id_bus)` untuk mempercepat lookup upsert.

### 5.2 Backend tulis — `PenjualanTiketController@store` — ✅ kode selesai (9 Nov 2026)
- [x] Bungkus proses dengan transaksi DB (`DB::beginTransaction()` / `commit()` / `rollBack()`). *(9 Nov 2026)*
- [x] Cari baris existing dengan kunci bisnis:
  ```php
  $row = PenjualanTiket::where('tgl_transaksi', $request->tgl_transaksi)
      ->where('id_personil', $request->id_personil)
      ->where('id_bus', $request->id_bus)
      ->orderByDesc('id')
      ->first();
  ```
  *(memakai `lockForUpdate()` di dalam transaksi — 9 Nov 2026)*
- [x] **Jika ada → update (HTTP 200, `mode: update`)**
  - [x] update `is_turun` dengan cast `(int)`; nilai null → `0`;
  - [x] field bisnis disamakan dengan payload (nilai sama saat push ulang);
  - [x] **tidak** mengubah `status` dan `is_batal` (otoritas web);
  - [x] **tidak** mengosongkan `fupload`/`file_name` bila request tidak membawa file baru.
- [x] **Jika tidak ada → insert (HTTP 201, `mode: insert`)**
  - [x] perilaku insert sekarang dipertahankan;
  - [x] `is_turun` default `0` bila tidak dikirim.
- [x] `app/Models/PenjualanTiket.php`: ubah `'is_turun' => 'required'` menjadi `'nullable|in:0,1'` agar update parsial/klien lama tidak kena 422 (insert tetap default 0). *(9 Nov 2026)*
- [x] Foto: karena `fupload`/`file_name` hanya `varchar(100)`, **jangan append multi-path**. Aturan: ada file baru → ganti; tidak ada file → pertahankan nilai lama. Multi-foto permanen butuh `ALTER TABLE ... TEXT` (task terpisah). *(9 Nov 2026)*
- [x] Log: `mode`, `id` baris, nilai `is_turun`, jumlah file. *(9 Nov 2026)*
- [x] Verifikasi kompatibilitas klien lama: `mila_kru_reguler.v0` dan `kru_reguler` sudah mengirim `is_turun`; `bis_kontrol_mila/View_PenumpangTurun.dart` adalah dead code. *(9 Nov 2026)*

### 5.3 Backend smoke test (sebelum QA mobile) — ✅ LULUS (11 Nov 2026)
> **Status 11 Nov 2026:** lulus uji setelah deploy backend `store` + `index`.
- [x] `POST /api/penjualantiket` data baru → **201**, 1 baris. *(11 Nov 2026)*
- [x] `POST` ulang kunci sama + `is_turun=1` → **200**, jumlah baris **tidak bertambah**, nilai berubah. *(11 Nov 2026)*
- [x] `POST` ulang tanpa file → `fupload`/`file_name` lama **tetap ada**. *(11 Nov 2026)*
- [x] `POST` tanpa `is_turun` → tidak 422 (nullable), tersimpan `0`. *(11 Nov 2026)*
- [x] Pastikan tidak ada baris duplikat baru. *(11 Nov 2026)*

### 5.4 Mobile — migrasi DB lokal v6 — ✅ selesai (9 Nov 2026)
- [x] `lib/database/database_helper.dart`: naikkan `version: 6`.
- [x] `penjualan_tiket` + kolom `sync_update_pending INTEGER DEFAULT 0`.
- [x] Update `CREATE TABLE` untuk install bersih + `onUpgrade (oldVersion < 6)` memakai `_addColumnIfNotExists` (idempotent).

### 5.5 Mobile — service `lib/services/penjualan_tiket_service.dart` — ✅ selesai (9 Nov 2026)
- [x] `updateIsTurunByRute(ruteKota, 1, {noPol, idBus, rit, tanggal})`:
  filter `date(tanggal_transaksi)=tanggal`, `no_pol`, `id_bus`, `rit`, `is_batal=0`, `is_turun=0`;
  set `is_turun=1` + `sync_update_pending=1`; return jumlah baris.
- [x] `updateIsTurunByKotaTujuanLocal(kotaTujuan, 1, {noPol, idBus, rit, tanggal})` dengan filter yang sama.
- [x] `getPenjualanForPush()` → `WHERE status='N' OR sync_update_pending=1 ORDER BY id`.
- [x] `markPenjualanPushed(id)` → `status='Y'`, `sync_update_pending=0`.
- [x] `getPenjualanByStatus('N')` tetap dipertahankan untuk kompatibilitas.
- [x] Log jumlah baris ter-update + alasan bila 0 (mis. tanggal/rit tidak cocok).

### 5.6 Mobile — UI `lib/view/View_HistoryTransaksi.dart` — ✅ selesai (9 Nov 2026)
- [x] Ambil konteks trip aktif (`no_pol`, `id_bus`, `rit`, tanggal hari ini) dan kirim ke kedua aksi "sudah turun".
- [x] `_pushDataPenjualan` memakai `getPenjualanForPush()`; tetap kirim `is_turun`; terima status **200 dan 201**.
- [x] Sukses → `markPenjualanPushed(id)`; gagal → biarkan pending agar bisa retry.
- [x] Ringkasan hasil push: berhasil (insert/update), gagal, sisa pending (toast/banner).
- [x] Badge/chip **PERLU KIRIM** untuk baris `sync_update_pending=1`.
- [x] Hitungan sisa penumpang lokal tetap dari `is_turun`; `status='Y'` **tidak** di-reset → rekap/premi aman.
- [x] Guard `mounted` + progress + tombol disabled saat proses.

### 5.7 QA mobile — ✅ LULUS (11 Nov 2026)
> **Status 11 Nov 2026:** lulus QA manual di device Android; syarat lanjut Fase 6 terpenuhi.
- [x] Tandai turun 1 rute → sisa lokal 0 → Push → server `is_turun=1`, jumlah baris server tidak bertambah. *(11 Nov 2026)*
- [x] Push ulang setelah menandai kota lain → update baris yang sama, bukan duplikat. *(11 Nov 2026)*
- [x] Tandai turun hari ini → tiket hari/rit sebelumnya **tidak berubah**. *(11 Nov 2026)*
- [x] Tiket batal tidak ikut ditandai/dikirim. *(11 Nov 2026)*
- [x] Saat pending update, pendapatan rekap/premi **tidak berubah**. *(11 Nov 2026)*
- [x] Offline/gagal → pending tetap, retry sukses. *(11 Nov 2026)*
- [x] Foto lama tidak hilang setelah push ulang. *(11 Nov 2026)*
- [x] Upgrade DB v5→v6 data utuh; install bersih normal. *(11 Nov 2026)*

---

## Fase 6 — KONTROL-TURUN-01: Sisa Penumpang di Aplikasi Kontrol (`bis_kontrol_mila`) — ✅ selesai + QA (11 Nov 2026)

> **Tujuan:** bagian kontrol bisa melihat **jumlah penumpang yang masih di bus saat ini** (belum ditandai turun), tanpa membuka aplikasi kru.
>
> **Sumber data:** `GET /api/tampilpenjualantiket` → `PenjualanTiketController@index`. Screen aktif: `lib/view/View_HistoryTransaksi.dart` (dipanggil `lib/page/HistoryPenjualanTiket.dart:202`). `lib/view/View_PenumpangTurun.dart` adalah dead code → tidak diubah.
>
> **Status 10 Nov 2026:** kode backend `index`, normalisasi data, dan UI kontrol selesai. `flutter analyze` file target tanpa error (hanya info lama); `php -l` OK. QA manual (6.4) dikerjakan setelah deploy backend + pembaruan mobile.

### 6.1 Backend baca — `PenjualanTiketController@index`
- [x] Tambah `a.is_turun` pada daftar `select` endpoint `GET /api/tampilpenjualantiket` (dekat `a.is_batal`). *(10 Nov 2026)*
- [x] Deploy + verifikasi JSON response memuat `is_turun` (0/1/null) untuk setiap baris. *(11 Nov 2026)*
- [x] Tidak perlu endpoint/route baru; kontrak request kontrol tetap sama (`periode_awal`, `periode_akhir`, `no_pol`, `id_bus`). *(10 Nov 2026)*

### 6.2 Kontrol — data layer `lib/api/ApiPenjualanTiket.dart`
- [x] Tidak perlu ubah request; `is_turun` otomatis ikut terbaca dari Map response. *(10 Nov 2026)*
- [x] Tambah normalisasi di View: helper `_toInt`, `_isBatal`, `_isTurun` (aman untuk int/string/null/bool). *(10 Nov 2026)*

### 6.3 Kontrol — UI `lib/view/View_HistoryTransaksi.dart` — ✅ kode selesai (10 Nov 2026)
- [x] Filter dasar: hanya baris non-batal (`is_batal` 0/null, bukan `'1'/'Y'/true`).
- [x] Hitung dari `filteredPenjualan` (mengikuti filter RIT):
  - `totalPenumpang` = Σ `jml_naik`
  - `sudahTurun` = Σ `jml_naik` yang `is_turun=1`
  - `sisaDiBus` = `totalPenumpang - sudahTurun`
- [x] Summary card menampilkan **Total**, **Sudah Turun**, **Sisa di Bus**:
  - sisa 0 → hijau + ikon cek;
  - sisa > 0 → oranye + ikon peringatan.
- [x] **Ringkasan per RIT** saat filter "Semua RIT": kartu kecil per RIT berisi Total / Turun / Sisa.
- [x] **Sisa per tujuan**: chip `tujuan: jumlah` untuk penumpang yang belum turun, diurutkan dari sisa terbanyak.
- [x] Tabel: tambah kolom **Status** ("Di Bus" / "Turun") dan **Sisa** per baris (`jml_naik` bila belum turun).
- [x] Default periode = hari ini (sudah ada di `initState`).
- [x] Tampilkan **"Diperbarui: HH:mm:ss"**; tombol "Cari Data Penjualan" tetap menjadi refresh manual.
- [ ] (Opsional) auto-refresh tiap 60 detik — tidak diaktifkan pada iterasi ini.
- [x] Jika response **tidak memuat field `is_turun`**: banner "Server belum mengirim status turun"; angka Turun/Sisa ditampilkan `—`, bukan diasumsikan total.
- [x] `is_turun` null/0 → "Di Bus"; tidak error.
- [x] Filter tanggal/bus/RIT dan perilaku lama tidak berubah; daftar RIT diambil dari tiket non-batal.

### 6.4 QA end-to-end (mobile → server → kontrol) — ✅ LULUS (11 Nov 2026)
- [x] Mobile tandai turun 1 rute → Push → kontrol pilih tanggal hari ini + bus + RIT → Total 10, Turun 4, Sisa di Bus 6. *(11 Nov 2026)*
- [x] Tandai semua turun → Push → kontrol Sisa 0 (hijau). *(11 Nov 2026)*
- [x] Filter RIT lain → angka berubah sesuai RIT; ringkasan per RIT benar. *(11 Nov 2026)*
- [x] Tiket batal tidak masuk Total/Turun/Sisa. *(11 Nov 2026)*
- [x] Data lama `is_turun` null → dihitung "Di Bus", tidak error. *(11 Nov 2026)*
- [x] Tarik ulang data setelah push → angka berubah (bukan cache lama). *(11 Nov 2026)*
- [x] Backend belum di-deploy → banner peringatan muncul, bukan hasil menyesatkan. *(11 Nov 2026)*

---

## Fase 7 — Regresi, Audit & Rilis (APP-TURUN-04 + KONTROL-TURUN-01) — ✅ regresi & QA lulus (11 Nov 2026); audit duplikat & rilis pending

- [ ] Audit duplikat lama di server selesai; keputusan cleanup terdokumentasi.
- [x] Regression: rekap/premi/operan **tidak berubah** saat ada `sync_update_pending`. *(11 Nov 2026)*
- [x] Regression: push tiket baru, sync batal, bagasi, premi harian tetap berjalan. *(11 Nov 2026)*
- [x] Regression: klien lama (`mila_kru_reguler.v0`, `kru_reguler`) masih bisa push tanpa 422. *(11 Nov 2026)*
- [x] Upgrade DB v5→v6 dan install bersih diuji di device. *(11 Nov 2026)*
- [x] Urutan deploy: backend `store` → mobile → backend `index` → kontrol → QA end-to-end. *(11 Nov 2026)*
- [ ] Bump versi aplikasi bila akan rilis (`mila_kru_reguler` dan `bis_kontrol_mila`).
- [ ] Update `README.md` (changelog singkat).
- [x] Catat kontrak API & perilaku baru di `prd.md`. *(11 Nov 2026)*

### Definisi selesai (DoD)
1. Mobile: menandai turun → push → server `is_turun=1`, **tanpa duplikat**, data hari/rit lain & foto lama aman.
2. Kontrol: menampilkan **Total / Sudah Turun / Sisa di Bus** per bus & RIT, non-batal, plus rincian per tujuan.
3. Rekap/premi mobile tidak berubah karena proses push.
4. Tidak ada error untuk data lama (`is_turun` NULL).

---

## Fase 8 — Status Jadwal KIRIM: Login Aman & Indikator Beranda (BUS-KIRIM-02) — ✅ kode selesai (20 Nov 2026), deploy & patch pending

### 8.1 Prasyarat server (WAJIB sebelum deploy)
- [ ] Jalankan `database/patches/2026-11-18_add_status_jalan.sql` di MySQL produksi (1 statements: `t_bus_crew.status_jalan`, `t_setoran_kru.status_jalan`).
- [ ] Verifikasi: `SHOW COLUMNS FROM t_bus_crew LIKE 'status_jalan';`
- [ ] Deploy backend `Models/User.php`, `Controllers/JadwalBusCrewController.php`.
- [ ] Deploy web `mod_personil_bus/*` (add/ubah/get_personil/model).

### 8.2 Backend
- [x] LoginSelect hanya memuat `b.status_jalan` bila kolom ada; tanpa patch login tetap mengembalikan data bus/trayek lengkap.
- [x] Default `status_jalan = JALAN` bila null/kosong.
- [x] Store/update jadwal: kolom status only-if-exists + `warning` di response bila patch belum jalan.
- [x] `php -l` OK.

### 8.3 Web personilbus
- [x] Form tambah/ubah: Status Jadwal JALAN/KIRIM tetap ada; Netur dihapus dari UI & payload.
- [x] Bus & trayek read-only saat ubah.
- [x] Alert sukses menampilkan `warning` bila patch belum dijalankan.
- [x] `php -l` OK.

### 8.4 Mobile
- [x] `User.statusJalan` dari `status_jalan` (normalisasi KIRIM/JALAN), tanpa mengubah skema DB v6.
- [x] Login menyimpan `statusJalan` ke prefs; logout menghapusnya.
- [x] Home: kartu indikator "BUS KIRIM / BUS JALAN / belum terbaca".
- [x] Login: pesan tetap "Username atau password salah." / "Login berhasil, tetapi Anda belum dijadwalkan bertugas."; detail HTTP hanya di `debugPrint`. ✅ disesuaikan 21 Nov 2026 setelah QA.
- [x] `flutter analyze --no-pub`: hanya 2 error lama di `test/widget_test.dart`.

### 8.5 QA manual (device Android) — ✅ LULUS (22 Nov 2026, QA menyeluruh oleh user)
- [x] Sebelum patch: login mobile berhasil (status terbaca JALAN), web simpan jadwal berhasil dengan alert peringatan. *(22 Nov 2026)*
- [x] Sesudah patch + set KIRIM di web: logout → login ulang → kartu Home berubah "BUS KIRIM — status terbaca". *(22 Nov 2026; verifikasi tertulis patch/deploy server tetap tercatat di 8.1)*
- [x] Form ubah: Netur tidak muncul; bus & trayek tidak bisa diedit. *(22 Nov 2026)*
- [x] Rekap Transaksi menyusul di Fase 9 (tidak lagi "belum berubah").

---

## Fase 9 — Kirim Bis End-to-End: Tol Manual → Rekap → Web (BUS-KIRIM-02) — ✅ kode + QA device/web lulus (22 Nov 2026)

### 9.1 Mobile — status mengikuti data
- [x] DB lokal v7: `t_setoran_kru.status_jalan TEXT DEFAULT 'JALAN'`, migrasi idempotent via `_addColumnIfNotExists`.
- [x] `SetoranKru` model: field `statusJalan`, `copyWith`, `fromMap`, `toMap`.
- [x] `SaveRekapUtils.createSetoran/collectIncomeSetoran/collectExpenseSetoran` menerima `statusJalan`.
- [x] `SetoranKruService.insertSetoran`: update kolom `status_jalan` saat upsert.
- [x] Form Rekap membaca prefs `statusJalan`; semua row setoran mewarisi status.

### 9.2 Mobile — tol manual KIRIM
- [x] `PremiBersihCalculator`: KIRIM → `tolAdjustment = input manual tag 15` (JALAN/perpal tidak berubah).
- [x] `DynamicField`: tag 15 tidak disembunyikan untuk KIRIM walau trayek 3471352901/1002/1001 & bukan perpal; label "(Manual KIRIM)".
- [x] `View_FormSetoran`: badge "BUS KIRIM — Biaya Tol manual".
- [x] Tag 15 tersimpan dengan keterangan `Tol Manual (KIRIM)`; JALAN tetap `Tol Adjustment (Auto)`.

### 9.3 Push ke backend
- [x] `data_pusher_service`: `status_jalan` dikirim top-level + per row dari prefs login.
- [x] Route POST `simpansetorankrumobile` dibuat eksplisit ke `storeRegulerMobile`.
- [x] Backend: duplikat row memperbarui `status_jalan` (status tidak basi).

### 9.4 Web
- [x] Badge KIRIM di setoran & rekap sudah aktif; status ikut diekspor.

### 9.5 QA manual (device Android + web) — ✅ LULUS (22 Nov 2026, QA menyeluruh oleh user)
- [x] Login KIRIM → buka Rekap → kolom Biaya Tol tampil & bisa diisi manual. *(22 Nov 2026)*
- [x] Isi tol 175.000 → simpan → cek DB lokal `t_setoran_kru.status_jalan='KIRIM'` & tag 15 nilai 175000. *(22 Nov 2026)*
- [x] Tab Premi Kru → Push → web Setoran Kru menampilkan badge **KIRIM** & nilai tol sesuai input. *(22 Nov 2026)*
- [x] Web Rekap Transaksi menampilkan status KIRIM & tol dapat dikoreksi manual. *(22 Nov 2026)*
- [x] Regresi JALAN/perpal: tol masih otomatis 270.000/140.000, badge JALAN, tidak ada perubahan premi/operan. *(22 Nov 2026)*

---

## Fase 10 — APP-TURUN-05: Aksi Turun Berbasis ID Baris (tahan lewat tengah malam) — ✅ kode selesai (2 Des 2026), QA device pending

> **Masalah lapangan:** aksi "sudah turun" sering gagal setelah pergantian tanggal (>00:00). Penyebab berlapis: (a) `_currentTripContext()` memilih **satu** konteks trip global dari baris terbaru, sehingga rute yang tanggal/rit-nya beda kena `UPDATE` 0 baris; (b) scope `substr(tanggal_transaksi,1,10) = ?` memecah trip lewat tengah malam jadi dua bucket; (c) daftar & hitungan sisa mencampur semua hari; (d) subquery `list_kota WHERE nama_kota = ?` bisa `= NULL` bila nama kota duplikat.
>
> **Keputusan:** data ini dikelola lokal saja → aksi turun menandai **id baris yang dipilih** (`UPDATE ... WHERE id IN (...)`), tanpa cocokkan tanggal/bus/rit. Tidak perlu migrasi DB.

### 10.1 Service — `lib/services/penjualan_tiket_service.dart`
- [x] Hapus `updateIsTurunByRute` dan `updateIsTurunByKotaTujuanLocal` (scope tanggal/bus/rit/subquery kota).
- [x] Tambah `setIsTurunByIds(List<int> ids, {int newValue = 1})`: `WHERE id IN (...) AND (is_batal IS NULL OR is_batal = 0)`; chunk 900 id/proses untuk batas variabel SQLite; set `is_turun` + `sync_update_pending = 1`; return jumlah baris.
- [x] Tidak ada guard `is_turun = 0` → memungkinkan **batal turun** (`newValue = 0`) di masa depan.

### 10.2 UI — `lib/view/View_HistoryTransaksi.dart`
- [x] Hapus `_currentTripContext()` dan dead code `_matchesTripScope()` (tidak pernah dipanggil).
- [x] Tambah `_idsBelumTurun(rows)` → kumpulkan `id` baris non-batal & `is_turun = 0`.
- [x] Tombol per rute & per kota tujuan memanggil `setIsTurunByIds(...)`.
- [x] Toast dibedakan: `ids.isEmpty` (semua sudah turun) vs `updated == 0` (data lokal berubah, muat ulang).
- [x] `_syncBatalTripContext()` tetap ada khusus Sync Data Batal (butuh `no_pol`/`id_bus`/`rit`).
- [x] Jendela tampilan `_jumlahHariTampil` (1 = hari ini, 2 = hari ini + kemarin) via `SegmentedButton`.
- [x] Grouping daftar per **rute + tanggal** dengan label `rute • yyyy-MM-dd`, agar trip lewat tengah malam tidak saling menutupi.
- [x] `totalSemuaPenumpang` & `sisaPenumpang` dihitung dari daftar yang sudah difilter jendela hari.

### 10.3 QA manual (device Android) — pending
- [ ] Jual tiket jam 23:50 → biarkan lewat 00:00 → jual tiket lagi → tandai per rute → **kedua baris** jadi turun.
- [ ] Tandai turun hari ini → tiket hari operasional sebelumnya tidak berubah.
- [ ] Rute A ditandai kemarin, rute B hari ini → tombol rute A tidak lagi memunculkan error "tidak ada tiket".
- [ ] App dibiarkan terbuka lewat 00:00 → setelah resume, daftar & sisa mengikuti jendela tanggal baru.
- [ ] Push → server `is_turun=1`, jumlah baris server tidak bertambah (tanpa duplikat).
- [ ] Tiket batal tidak ikut ditandai (guard `is_batal = 0`).
- [ ] `flutter analyze` pada 2 file target: tidak ada error (hanya info deprecated lama).

## Risiko & Mitigasi
| Risiko | Mitigasi |
|---|---|
| Write-test bluetooth bisa "mencetak" karakter liar di kertas | Gunakan byte CTL (mis. ESC @ init / throwaway line feed dengan jumlah minimal) → diuji ke printer target sebelum rilis |
| Kegagalan print di tengah transaksi menyisakan baris DB | Insert setelah print sukses, atau transaksi rollback |
| Operan double count (tag 33 vs 71) | Uji premi bersih pada kombinasi rit; satukan rumus di OperanCalculator |
| DB versi naik membuat device lama gagal upgrade | Hanya `ALTER TABLE ADD COLUMN`, uji upgrade dari DB versi 3 asli |
| Web (bagasi batal) belum dirilis saat mobile update | Sync endpoint 404 → ditoleransi (lempar pesan "server belum mendukung pembatalan bagasi") |
| Push ulang `is_turun` membuat baris duplikat di server | Backend `store` diubah menjadi upsert dengan kunci `tgl_transaksi + id_personil + id_bus` (ambil `id` terbaru); duplikat lama diaudit & dibersihkan manual sebelum rilis |
| Reset `status='N'` saat menandai turun membuat pendapatan hilang sementara dari rekap/premi | Gunakan kolom terpisah `sync_update_pending`; `status` tetap `'Y'` setelah terkirim |
| Menandai turun mengubah tiket hari/rit lain | **(revisi 2 Des 2026)** Scope update = `id` baris yang diklik (`WHERE id IN (...)`), bukan tanggal/bus/rit; guard `is_batal = 0`. Lihat Fase 10 |
| Push update menimpa `status`/`is_batal`/foto lama di server | Update path hanya mengubah `is_turun` + field bisnis terkait; `status`, `is_batal`, `fupload`, `file_name` tidak disentuh bila tidak dikirim |
| `fupload`/`file_name` `varchar(100)` tidak muat multi-foto | Jangan append multi-path; replace hanya bila ada file baru. Multi-foto permanen perlu `ALTER TABLE ... TEXT` (task terpisah) |
| Kontrol menghitung tiket batal sebagai penumpang belum turun | Filter `is_batal != '1'` untuk Total/Sudah Turun/Sisa |
| `is_turun` NULL pada data lama dianggap error | Normalisasi null → 0 ("Di Bus"); tampilkan banner bila field belum ada di response |
