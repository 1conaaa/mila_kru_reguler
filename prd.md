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
  - **Aturan nilai per kategori (revisi 11 Nov 2026):**
    - **Reguler:** **100%** dari `harga_tarikan` segmen titik oper (`kota_perpal → kota_tujuan`), tanpa diskalakan harga tiket.
    - **TNI & langganan:** **50%** dari harga tarif yang dibayarkan per kursi (`jumlah_tagihan ÷ jumlah_tiket`), lalu **dibulatkan ke ribuan** (mis. Rp39.500 → Rp40.000). Tidak memakai tarikan penuh segmen.
    - **Pelajar, sepi, gratis, dan kategori harga khusus lain:** tetap memakai rasio harga yang benar-benar dibayar (rumus lama): `rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(kota_berangkat → kota_tujuan tiket)`, lalu `nilai segmen = harga_tarikan_segmen × rasio` (rasio maksimal 1.0). Tiket gratis (tagihan 0) → operan 0.
  - Contoh: Jember→Yogya perpal di Probolinggo → semua penumpang dioper → tiket reguler dinilai 100% harga tarikan Probolinggo→Yogya × jumlah_tiket; tiket TNI/langganan dinilai 50% dari tarif yang dibayarkan per kursi (dibulatkan ke ribuan) × jumlah_tiket.
  - Nilai tag 71 (Tiket Operan) juga dihitung (sudah ada; dipastikan hanya tiket yang teroper).
- F2.3. Nilai auto diisi dengan mekanisme kontrol: terlihat label "Auto" dan tetap dapat di-edit manual; ketika kosong/perpal belum diisi → kolom operan manual seperti biasa.

**Kriteria sukses:** setelah mengisi Lapor Perpal + pilih kota oper, buka Rekap → kolom Operan terisi angka yang sesuai rumus; dapat diubah manual; premi bersih tetap konsisten (tidak double count).

**Implementasi mobile (29 Okt 2026 — APP-OPERAN-02):**
- DB lokal naik ke **versi 4**: `t_bus_perpal` + kolom `id_kota_perpal` (INTEGER) dan `nama_kota_perpal` (TEXT). Migrasi `onUpgrade` idempotent (`PRAGMA table_info` → `ALTER TABLE ADD COLUMN`).
- Endpoint `POST /api/laporkondisibus`: tambahan field opsional `id_kota_perpal`, `nama_kota_perpal` (**perlu penyesuaian di backend Laravel**).
- Perhitungan operan memakai tiket `status='Y'` (selaras dengan pendapatan rekap), `is_batal=0`, tunai (`id_metode_bayar=1`), rit & tanggal hari ini. Tiket kategori `operan` **dikecualikan** karena itu penumpang yang dioper *masuk* (pendapatan tag 71), bukan penumpang kita yang dioper keluar.
- Hasil auto hanya mengisi **tag 33 (Operan)**; **tag 71 (Tiket Operan) tetap** dari penjualan kategori `operan`. Dengan begitu rumus premi (`- operan + tiketOperan`) tidak double count. Uji angka: reguler 1.050.000 − operan auto 850.000 = pendapatan kotor 200.000 (tag 71 = 0).
- Harga segmen (urutan prioritas): (1) **konversi jarak** `pembulatanRibuan(jarak × hargaBatas)`, sama dengan `_calculateTagihan` — sumber utama karena `harga_kantor` banyak 0; (2) `list_kota.harga_kantor` pasangan OD perpal→tujuan (dua arah) bila operator mengisi manual; (3) selisih `harga_kantor` kumulatif pada `rute_trayek_urutan`. Bila `hargaBatas` kosong / jarak tidak ada → operan 0 dan kolom tetap manual.
- **Revisi aturan kategori (11 Nov 2026):** `reguler` = 100% `harga_segmen` titik oper; `tni` & `langganan` = 50% dari harga tarif yang dibayarkan per kursi (`jumlah_tagihan ÷ jumlah_tiket`), dibulatkan ke ribuan memakai `HargaUtils.pembulatanRibuan`; `pelajar`, `sepi`, `gratis`, dan kategori harga khusus lain tetap memakai rasio harga (rumus 29 Okt 2026). Sumber `jumlah_tagihan` adalah nilai "Harga Tarikan" yang tersimpan saat penjualan (termasuk hasil edit manual). Bila `jumlah_tagihan` 0 (gratis) → operan 0; bila tarikan penuh OD tidak diketahui untuk kategori rasio → pakai tarikan penuh segmen.
- **Koreksi hasil QA device (3 Nov 2026):** tiket gratis / bernilai 0 tidak lagi menambah `jumlahTiketOperan` (dipisah di log `tiket tanpa nilai`), karena jumlah tiket teroper dipakai untuk dasar setor/bagi hasil. Untuk kategori yang memakai rasio, pembulatan ribuan hanya dilakukan pada harga segmen; nilai operan akhir = `harga_segmen × rasio` (rasio presisi penuh) dibulatkan ke rupiah — selisih Rp puluhan terhadap hitungan manual yang memakai rasio 1 desimal adalah wajar. Log menampilkan jarak 2 desimal, nilai mentah sebelum pembulatan, rasio 2 desimal, dan baris khusus untuk tiket tanpa diskon agar mudah diaudit. *(Aturan TNI/langganan 11 Nov 2026 memakai pembulatan ribuan pada hasil 50%.)*
- Tidak ada perpal hari ini / kota oper kosong / hasil 0 → kolom Operan manual seperti biasa.
- **Tampilan kolom Operan (11 Nov 2026):** field tag 33 memakai input angka bulat tanpa pemisah ribuan/titik/koma/desimal, sehingga nilai yang terlihat konsisten dengan nilai yang dihitung dan disimpan. Field rupiah lain tetap memakai formatter ribuan.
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
- F3.8. Aplikasi kontrol (`bis_kontrol_mila`, halaman **History Bagasi**) juga menampilkan order batal. Daftar utama tetap dari `POST /api/cariorderbagasi`; untuk memastikan baris batal tetap tampil beserta alasan/tanggal, kontrol memanggil `GET /api/tampilorderbagasibatal?periode_awal=&periode_akhir=&no_pol=&id_bus=` (tanpa `rit` = semua RIT) lalu menggabungkan per `id_order` (baris batal yang tidak ada di daftar utama ditambahkan; baris yang sama tidak diduplikasi). Kartu batal diberi chip **BATAL** merah + alasan/tanggal, dan tersedia filter **Semua / Aktif / Batal**. Nilai `NULL`, `0`, atau string kosong dianggap AKTIF; `1`, `'Y'`, `true`, atau `batal` dianggap BATAL. Bila endpoint batal gagal, daftar aktif tetap tampil + banner peringatan. Kontrol hanya membaca data, tidak boleh membatalkan/mengaktifkan order.

**Kriteria sukses:** admin web membatalkan bagasi → status baris web BATAL + total tidak menghitung baris batal → kru buka app → tap Sync → status bagasi jadi BATAL + alasan tampil; angka pendapatan bagasi pada rekap tidak memasukkan bagasi batal; premi/setoran tidak berubah karena pembatalan bagasi; sync gagal/offline tidak mengubah data lokal; tidak ada data bagasi hilang.

**Status QA:** ✅ lulus uji manual 4 Nov 2026 — seluruh checklist `tasks.md` 3.4 terpenuhi (batal → sync → BATAL, total/rekap mengecualikan bagasi batal, premi/setoran tidak berubah, sync gagal tidak mengubah data, upgrade DB v4→v5 aman). Catatan deploy: route backend harus tanpa prefix `API\` dan kolom `is_batal` bertipe ENUM wajib ditulis string `'1'`/`'0'`.

**Status implementasi kontrol (11 Nov 2026):** `bis_kontrol_mila/lib/view/View_HistoryBagasiBus.dart` sudah menampilkan chip **BATAL** + alasan/tanggal dan filter **Semua/Aktif/Batal**. Data batal diambil dari `GET /api/tampilorderbagasibatal` (sudah diverifikasi HTTP 200 dengan data batal nyata pada 11 Nov 2026) lalu digabung per `id_order`; normalisasi `is_batal` aman untuk int/string/null/bool. Bila endpoint batal gagal, daftar aktif tetap tampil + banner. QA manual UI di device **lulus 11 Nov 2026**: data batal nyata tampil lengkap (chip, alasan, tanggal), filter Batal benar, dan tidak ada baris dobel.

**Batasan diketahui (backlog 3.5):** tombol **Aktifkan Ulang** di web belum tersinkron balik ke mobile (endpoint sync hanya mengirim baris batal). Status BATAL di mobile tidak otomatis kembali AKTIF; dampaknya hanya pada tampilan status/riwayat, bukan angka pendapatan. Bila dibutuhkan, tambahkan endpoint/log aktivasi atau sync dua arah (`id_order` + `is_batal`).

### Fitur 4 — Sinkronisasi Status Turun Penumpang (APP-TURUN-04)
**Masalah:** `is_turun` hanya dipakai lokal untuk menghitung sisa penumpang di sub menu Penjualan Tiket → Transaksi. Setelah tiket sukses terkirim (`status='Y'`), perubahan `is_turun` tidak pernah dikirim ulang karena push hanya membaca `status='N'`. Push ulang juga berisiko membuat duplikat karena backend `store` selalu insert.

**Perilaku yang diinginkan:**
- F4.1. Aksi "sudah turun" (per rute maupun per kota tujuan) menandai **id baris yang dipilih di layar** (`UPDATE ... WHERE id IN (...)`), bukan lagi mencocokkan `tanggal_transaksi`/`no_pol`/`id_bus`/`rit`. Alasannya: trip yang melewati tengah malam memiliki `tanggal_transaksi` berbeda untuk penumpang yang sama, sedangkan konteks trip global (`_currentTripContext`) rawan tidak cocok sehingga update kena 0 baris. Guard: `is_batal = 0`; baris ditandai `sync_update_pending=1`.
- F4.2. Push data (`_pushDataPenjualan`) mengambil baris `status='N'` **atau** `sync_update_pending=1`, menyertakan `is_turun`, dan menerima response **200 (update)** maupun **201 (insert)**.
- F4.3. Sukses push → `status='Y'` dan `sync_update_pending=0`. Gagal/offline → tetap pending untuk retry.
- F4.4. `status` lokal **tidak** direset ke `'N'` saat menandai turun, sehingga pendapatan rekap/premi yang memakai `status='Y'` tidak berubah.
- F4.5. Backend `POST /api/penjualantiket` idempotent: upsert dengan kunci bisnis `tgl_transaksi + id_personil + id_bus` (ambil `id` terbaru bila ada duplikat lama). Mode update hanya mengubah field bisnis yang dikirim + `is_turun`; **tidak** mengubah `status`, `is_batal`, dan tidak menghapus `fupload`/`file_name` bila tidak ada file baru.
- F4.6. Validasi `is_turun` dibuat `nullable|in:0,1` (insert default `0`) agar klien lama/update parsial tidak gagal 422.

**Kontrak & struktur backend (terverifikasi 10 Nov 2026):**
- File: `app/Http/Controllers/PenjualanTiketController.php`, model `app/Models/PenjualanTiket.php`, route `routes/api.php` (tidak perlu diubah).
- Tabel `t_penjualan_tiket_bis`:
  - `id int(4) AUTO_INCREMENT` (berlabel Index — bukan satu-satunya penentu baris);
  - 13 kolom `tgl_transaksi` s.d. `pendapatan` berlabel `PrimaryIndex`: `tgl_transaksi datetime NOT NULL`, `kategori varchar(20)`, `rit varchar(2)`, `no_pol varchar(30)`, `id_bus int(4)`, `kode_trayek varchar(50)`, `id_personil int(4)`, `id_group int(4)`, `id_kota_berangkat varchar(13)`, `id_kota_tujuan varchar(13)`, `jml_naik int(4)`, `harga_kantor double`, `pendapatan double` — semuanya NOT NULL;
  - `is_turun int(1) NULL DEFAULT NULL`; `status enum('Y','N') NOT NULL DEFAULT 'N'`; `is_batal enum('0','1') NOT NULL DEFAULT '0'`;
  - `fupload`/`file_name varchar(100)`; `created_at`/`updated_at datetime NOT NULL` tanpa default (ditangani Eloquent).
- Upsert memakai subset kunci bisnis `tgl_transaksi + id_personil + id_bus` lalu `id` terbaru; subset ini cukup karena `tgl_transaksi` unik per transaksi di mobile.
- `is_turun` sudah ada di `$fillable` dan `dataInput()` model.
- Catatan: `fupload`/`file_name` `varchar(100)` tidak muat multi-path → update hanya replace bila ada file baru, bukan append. Multi-foto permanen memerlukan `ALTER TABLE ... TEXT` (di luar scope).
- Perlu `SHOW INDEX` / `SHOW CREATE TABLE` untuk memastikan `id` UNIQUE/PRIMARY dan komposisi 13 kolom `PrimaryIndex`. Audit duplikat lama wajib sebelum rilis.

**Implementasi mobile:**
- DB lokal naik ke **versi 6**: `penjualan_tiket` + kolom `sync_update_pending INTEGER DEFAULT 0` (migrasi `_addColumnIfNotExists`, idempotent).
- Service `penjualan_tiket_service.dart`: aksi turun memakai `setIsTurunByIds(ids, newValue)` (by primary key lokal, chunk 900 id per statement untuk batas variabel SQLite); `getPenjualanForPush()` dan `markPenjualanPushed(id)` tidak berubah.
- UI `View_HistoryTransaksi.dart`: push memakai data pending, badge "PERLU KIRIM", ringkasan hasil push; tombol turun mengirim id baris (`_idsBelumTurun`) dan daftar difilter jendela hari (`_jumlahHariTampil` = 1/2 hari) dengan grouping per rute + tanggal.

**Kriteria sukses:** menandai turun → push → server `is_turun=1` tanpa duplikat; push berulang tetap satu baris; data hari/rit lain dan foto lama aman; rekap/premi tidak berubah. Detail checklist: `tasks.md` Fase 5.

**Status implementasi (10 Nov 2026):** kode backend `store` upsert + validasi `is_turun`, migrasi DB lokal v6, scope update turun per trip, `getPenjualanForPush`/`markPenjualanPushed`, dan UI push + badge selesai. Struktur kolom server sudah terkonfirmasi; detail index & audit duplikat masih terbuka. `flutter analyze` tanpa error dan `php -l` OK. Smoke test backend (5.3), QA device (5.7), dan QA end-to-end kontrol (6.4) **lulus 11 Nov 2026** setelah deploy backend `store`/`index`.

**Revisi 2 Des 2026 (APP-TURUN-05):** aksi "sudah turun" tidak lagi memakai scope tanggal/bus/rit. Alasan: ditemukan kasus lapangan gagal setelah pergantian tanggal (>00:00). Implementasi baru: service `setIsTurunByIds(ids)` (by primary key lokal) + UI mengirim id baris yang diklik, daftar difilter jendela 1–2 hari dengan grouping per rute + tanggal. Push tidak berubah (`getPenjualanForPush` / `markPenjualanPushed` / payload `is_turun`). Detail: `tasks.md` Fase 10.

### Fitur 5 — Monitoring Sisa Penumpang di Aplikasi Kontrol (KONTROL-TURUN-01)
**Masalah:** aplikasi kontrol (`bis_kontrol_mila`) baru menampilkan **Total Penumpang** (`lib/view/View_HistoryTransaksi.dart`). Status turun tidak tersedia karena `GET /api/tampilpenjualantiket` (`PenjualanTiketController@index`) belum mengirim `is_turun`.

**Perilaku yang diinginkan:**
- F5.1. `GET /api/tampilpenjualantiket` mengirim `is_turun` (0/1/null) per baris. Tidak perlu endpoint baru.
- F5.2. Aplikasi kontrol menghitung dari data non-batal, mengikuti filter periode/bus/RIT:
  - `totalPenumpang` = Σ `jml_naik`;
  - `sudahTurun` = Σ `jml_naik` dengan `is_turun=1`;
  - `sisaDiBus` = `totalPenumpang - sudahTurun`.
- F5.3. Ringkasan menampilkan **Total / Sudah Turun / Sisa di Bus**; sisa 0 hijau, sisa > 0 oranye/merah. Default periode = hari ini agar mencerminkan kondisi "saat ini".
- F5.4. Bila filter "Semua RIT", tampilkan ringkasan per RIT dan rincian **sisa per tujuan** agar kontrol mudah mengecek penumpang yang masih di bus.
- F5.5. Tabel menampilkan status **"Di Bus" / "Turun"** per baris. `is_turun` null dianggap belum turun. Bila response server belum memuat `is_turun`, tampilkan banner peringatan (jangan menghitung sisa yang menyesatkan).
- F5.6. Screen aktif adalah `View_HistoryTransaksi.dart` (dipanggil `HistoryPenjualanTiket.dart:202`); `View_PenumpangTurun.dart` adalah dead code dan tidak diubah.

**Kriteria sukses:** setelah kru push status turun, aplikasi kontrol menunjukkan sisa penumpang yang sesuai per bus/RIT; tiket batal tidak dihitung; data lama (`is_turun` NULL) tidak error. Detail checklist: `tasks.md` Fase 6.

**Dependensi:** Fitur 5 baru berfungsi penuh setelah Fitur 4 (backend `store` upsert + push mobile) dan perubahan `index` selesai di-deploy.

**Status implementasi (10 Nov 2026):** kode selesai di backend (`index` mengirim `a.is_turun`) dan aplikasi kontrol (`View_HistoryTransaksi.dart`): filter non-batal, Total/Sudah Turun/Sisa, ringkasan per RIT, sisa per tujuan, kolom Status/Sisa, timestamp pembaruan, serta banner bila field `is_turun` belum tersedia. `php -l` OK; `flutter analyze` file target tanpa error (hanya info lama). QA manual end-to-end **lulus 11 Nov 2026** (mobile → server → kontrol; tiket batal tidak dihitung; data lama `is_turun` null aman). Auto-refresh 60 detik belum diaktifkan.

### Fitur 6 — Kirim Bis: Status Jadwal → Rekap → Tersimpan di Web (BUS-KIRIM-02)
**Konteks:** jadwal bus KIRIM dibuat dari web personilbus. Status harus terbaca di mobile, **biaya tol diisi manual** di rekap (tidak memakai nominal otomatis 270.000/140.000), lalu ikut tersimpan ke `t_setoran_kru` dan tampil di web saat verifikasi rekap/setoran.

**Masalah yang ditemukan & diperbaiki (20 Nov 2026):**
- Login mobile gagal / pesan "username atau password salah" karena query login men-select `b.status_jalan` sedangkan patch SQL belum dijalankan → HTTP 500.
- Web personilbus gagal menyimpan jadwal karena INSERT menyertakan `status_jalan` pada kolom yang belum ada.
- Netur tidak dipakai operasional, tetapi masih muncul di form tambah/ubah.
- **Yang kurang tepat sebelumnya:** status KIRIM hanya jadi indikator Home; mobile **tidak mengirim `status_jalan`** saat push setoran, dan nilai tag 15 (tol) selalu diambil dari `tolAdjustment` otomatis/perpal. Akibatnya web selalu menampilkan `JALAN` dan tol manual tidak pernah sampai.

**Perilaku yang diinginkan:**
- F6.1. Backend login **tidak boleh gagal** bila kolom `status_jalan` belum ada: kolom hanya di-select bila tersedia (deteksi via `information_schema`); default `JALAN`.
- F6.2. Backend simpan/ubah jadwal tetap berhasil walau patch belum dijalankan; response menyertakan `warning`. Web personilbus mempertahankan dropdown Status Jadwal; **Netur dihapus** dari UI & payload.
- F6.3. Mobile: `User.statusJalan` dari payload login → prefs `statusJalan` (dihapus saat logout). Home menampilkan kartu **BUS KIRIM / BUS JALAN / belum terbaca**. Pesan login tetap memakai teks lama: **"Username atau password salah."** dan **"Login berhasil, tetapi Anda belum dijadwalkan bertugas."** — detail HTTP/body hanya masuk log console, tidak ditampilkan ke kru.
- F6.4. Mobile DB naik ke **versi 7**: `t_setoran_kru.status_jalan TEXT DEFAULT 'JALAN'` (migrasi idempotent). `SetoranKru` menyimpan status per baris.
- F6.5. Form Rekap: untuk **KIRIM**, kolom **Biaya Tol (tag 15) wajib tampil dan diedit manual** walau bus bukan perpal; badge "BUS KIRIM — Biaya Tol manual" ditampilkan. Untuk JALAN, perilaku lama (perpal → input user; non-perpal → 270.000/140.000) **tidak diubah**.
- F6.6. Kalkulasi: `statusJalan == 'KIRIM'` → `tolAdjustment = nilai input manual tag 15`. Tag 15 tersimpan dengan keterangan `Tol Manual (KIRIM)`; JALAN tetap `Tol Adjustment (Auto)`.
- F6.7. Push `/api/simpansetorankrumobile`: kirim `status_jalan` **top-level** dan **per row** (sumber: prefs login). Backend sudah menerima keduanya.
- F6.8. Backend: route POST mobile dibuat eksplisit; bila baris duplikat, `status_jalan` ikut diperbarui agar status tidak basi setelah jadwal diubah.
- F6.9. Web: daftar setoran menampilkan badge `KIRIM` dari `t_setoran_kru.status_jalan` (sudah ada); kolom status ikut diekspor.

**Kriteria sukses:** login berhasil sebelum/sesudah patch; jadwal KIRIM tersimpan di web; form rekap mobile menampilkan input tol manual; setelah push, baris setoran di web bertanda **KIRIM** dengan nilai tol sesuai input; alur JALAN tidak berubah. Checklist: `tasks.md` Fase 8 & Fase 9.

**Catatan penting:** `database/patches/2026-11-18_add_status_jalan.sql` **wajib dijalankan** di MySQL agar `status_jalan` tersimpan. Tanpa patch, backend tetap menerima payload tetapi kolom tidak ada → status kembali `JALAN`.

**Status QA menyeluruh (22 Nov 2026):** ✅ user menyelesaikan QA manual dan menyatakan seluruh fungsi yang dibutuhkan sesuai — operan/revisi kategori, alur perpal → rekap → printer, status jadwal KIRIM di Home, tol manual, push setoran ke web, serta regresi JALAN/perpal. Detail checklist ada di `tasks.md` Fase 2.5–2.7, Fase 4, Fase 8.5, dan Fase 9.5. Item di luar QA manual (verifikasi patch/deploy server, audit duplikat, bump versi, README) tetap terbuka dan tercatat di `tasks.md`.

## Batasan (Non-goals)
- Tidak mengubah mekanisme pembayaran Faspay/non-tunai (hanya validasi printer untuk tunai & bagasi).
- Pembatalan tiket & bagasi dari **sisi mobile** tidak diizinkan (hanya menerima sync dari web).
- Tidak mengubah semantik operan (tag 33) dan premi bersih JALAN. Penambahan kolom `status_jalan` pada `t_setoran_kru` (server & lokal) diizinkan untuk Fitur 6.
- Aplikasi web tetap project terpisah (modul legacy `mod_history_orderbagasi`); repo ini hanya memuat spesifikasi/API contract (`docs/api/bagasi-batal.md`) dan implementasi mobile. Perubahan file PHP web tidak ikut di-commit di repo ini.
