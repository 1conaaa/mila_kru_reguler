# BAGASI-BATAL — Pembatalan Bagasi (WEB-BAGASI-03 / APP-BAGASI-03)

Dokumen kontrak untuk tim web/backend + catatan implementasi mobile.

## 1. Latar belakang
Bagasi yang sudah dijual kadang harus dibatalkan (barang tidak jadi dikirim, salah
input, dsb). Pembatalan **hanya dilakukan dari web/admin**; mobile tidak boleh
membatalkan. Mobile hanya menerima hasil pembatalan lewat tombol **Sync**.

Data bagasi **tidak dihapus** saat batal — hanya ditandai `is_batal = 1` supaya
riwayat tetap ada, tetapi tidak lagi dihitung sebagai pendapatan.

## 2. Migrasi database server (MySQL/MariaDB)

Kolom baru pada `t_order_bagasi`:

```sql
ALTER TABLE t_order_bagasi
  ADD COLUMN is_batal TINYINT(1) NOT NULL DEFAULT 0,
  ADD COLUMN alasan_batal TEXT NULL,
  ADD COLUMN tgl_batal DATETIME NULL,
  ADD COLUMN id_user_batal INT NULL;
```

Data lama otomatis dianggap aktif (`is_batal = 0`). Kode mobile juga memperlakukan
`NULL` sebagai `0` agar aman bila migrasi belum dijalankan.

> ⚠️ **PENTING — jika kolom `is_batal` bertipe `ENUM('0','1')`:**
> selalu tulis nilainya sebagai **string** (`'1'` / `'0'`), **jangan angka**.
> MySQL membaca angka pada kolom ENUM sebagai **index**, sehingga:
> `SET is_batal = 1` → tersimpan `'0'` (index ke-1), dan
> `SET is_batal = 0` → tersimpan `''` (index ke-0 / nilai error).
> Akibatnya pembatalan tidak pernah aktif dan tombol aktifkan mengosongkan kolom.
> Cek tipe kolom: `SHOW COLUMNS FROM t_order_bagasi LIKE 'is_batal';`
> Normalisasi nilai rusak: `UPDATE t_order_bagasi SET is_batal = '0' WHERE is_batal = '' OR is_batal IS NULL;`

Log pembatalan (opsional, memakai tabel yang sudah ada) — satu baris per pembatalan:

```sql
INSERT INTO t_order_bagasi_status
  (id_order, status, id_personil, nama_penerima, no_tlp_penerima, tanggal)
VALUES
  (<id_order>, 'BATAL', <id_user_admin>, '<nama_penerima>', '<no_tlp_penerima>', NOW());
```

## 3. Endpoint sync untuk mobile

Mengikuti pola `tampilpenjualantiketbatal`:

```
GET /api/tampilorderbagasibatal
    ?periode_awal=YYYY-MM-DD
    &periode_akhir=YYYY-MM-DD
    &no_pol=<no pol>
    &id_bus=<id bus>
    &rit=<rit>
Authorization: Bearer <token>
```

Respons sukses `200` — array JSON (boleh berisi field order lengkap; mobile hanya
memakai field di bawah):

```json
[
  {
    "id_order": "1202420261103101500",
    "tgl_order": "2026-11-03 10:15:00",
    "is_batal": "1",
    "alasan_batal": "Barang tidak jadi dikirim",
    "tgl_batal": "2026-11-03 11:02:00",
    "no_pol": "N 1234 AB",
    "id_bus": 12,
    "rit": 1
  }
]
```

Ketentuan:
- Hanya mengembalikan order dengan `is_batal = 1` pada rentang `tgl_order`.
- Filter `no_pol`, `id_bus`, `rit` mengikuti pola endpoint batal tiket.
- Bila belum ada data, kembalikan array kosong `[]` (bukan `null`/404).
- Jika endpoint belum tersedia, mobile menampilkan pesan "endpoint sync belum
  tersedia" dan **tidak mengubah** data lokal.

## 4. Perilaku mobile (APP-BAGASI-03)

- DB lokal naik ke **versi 5**: `t_order_bagasi` + `is_batal`, `alasan_batal`,
  `tgl_batal` (migrasi idempotent, data lama utuh).
- Tombol **Sync** di AppBar *History Bagasi*:
  - periode = tanggal order terlama yang ada di lokal s.d. hari ini;
  - `no_pol`/`id_bus`/`rit` diambil dari data order lokal yang ada;
  - respons dicocokkan per `id_order` → `UPDATE t_order_bagasi SET is_batal=1,
    alasan_batal=?, tgl_batal=?`;
  - order yang tidak ada di lokal diabaikan (mobile tidak membuat data baru dari
    hasil sync);
  - setelah sukses, daftar di-refresh dan muncul toast jumlah pembatalan.
- Semua perhitungan pendapatan bagasi (`getSumJumlahPendapatanBagasi`, tag 3 rekap)
  memakai `(is_batal IS NULL OR is_batal = 0)`.
- Upload bagasi melewati order `is_batal = 1` (tidak dikirim ulang).
- Status kartu: `BATAL` (merah) + alasan/tanggal batal; `TERKIRIM` (hijau) untuk
  `status = 'Y'`; `PENDING` (oranye) untuk belum terkirim.

### 4.1 Aplikasi kontrol (`bis_kontrol_mila`)

Halaman **History Bagasi** memakai dua endpoint yang sudah ada:

```
POST /api/cariorderbagasi
Content-Type: application/json
Authorization: Bearer <token>

{"tgl_order":"YYYY-MM-DD","id_bus":<id bus>,"no_pol":""}
```

```
GET /api/tampilorderbagasibatal
    ?periode_awal=YYYY-MM-DD
    &periode_akhir=YYYY-MM-DD
    &no_pol=<no pol>
    &id_bus=<id bus>
Authorization: Bearer <token>
```

Ketentuan:
- `cariorderbagasi` adalah daftar utama. Respons **tidak wajib** memuat field
  batal; kontrol tetap bisa menampilkan order aktif.
- Kontrol memanggil `tampilorderbagasibatal` untuk periode tanggal yang sama
  tanpa parameter `rit` (semua RIT), lalu menggabungkan per `id_order`:
  baris yang sama ditandai batal, baris batal yang tidak ada di daftar utama
  ditambahkan. Jangan sampai ada baris dobel.
- Bila `tampilorderbagasibatal` gagal/404/401, daftar aktif tetap tampil dan
  kontrol menampilkan banner “Status bagasi batal belum dapat dimuat”.
- Kontrol menampilkan chip **BATAL** merah + alasan/tanggal. Tersedia filter
  **Semua / Aktif / Batal**; filter hanya untuk tampilan.
- Normalisasi: `NULL`, `0`, `''` = AKTIF; `1`, `'Y'`, `true`, `batal` = BATAL.
- Aplikasi kontrol **hanya membaca**; pembatalan/pengaktifan tetap dilakukan di
  web admin.
- Opsional (bukan syarat): `cariorderbagasi` dapat ikut mengirim
  `is_batal/alasan_batal/tgl_batal` agar tidak perlu overlay, tetapi endpoint
  batal tetap menjadi sumber kebenaran.
- **Status QA (11 Nov 2026):** lulus uji manual — data batal nyata tampil lengkap
  (chip, alasan, tanggal), filter **Batal** benar, dan tidak ada baris dobel.

## 5. Implementasi web legacy (`mod_history_orderbagasi`)

Modul PHP lama (`history_orderbagasi_controller/model/view/modal.php`) memakai
mysqli dan menulis langsung ke database. Perubahan:

1. `history_orderbagasi_model.php`
   - SELECT menambahkan `a.is_batal, a.alasan_batal, a.tgl_batal, a.id_user_batal`.
   - Fungsi baru `batalkan_orderbagasi($config, $id_order, $id_user, $alasan)`:
     update `t_order_bagasi` (hanya bila belum batal) + insert log
     `t_order_bagasi_status` status `BATAL`. Return `['success' => bool, 'message' => string]`.
2. `history_orderbagasi_controller.php`
   - Menyiapkan `$boleh_batal_bagasi` dari daftar group admin
     (`$ID_GROUP_BOLEH_BATAL`, default `[1]` — **sesuaikan** dengan group admin
     di aplikasi web produksi).
3. `history_orderbagasi_view.php`
   - Proses POST `submit_batal` sebelum query daftar (alasan wajib, minimal 3 karakter).
   - Kolom **Status** (AKTIF/BATAL dengan badge) dan tombol **Batal** per baris
     (hanya jika user berhak dan order belum batal).
   - TOTAL hanya menjumlahkan order aktif; baris batal ditandai.
   - Tampilkan pesan sukses/gagal setelah aksi.
4. `history_orderbagasi_modal.php`
   - Menampilkan info pembatalan (alasan, tanggal, user) bila sudah batal.
   - Form pembatalan (textarea alasan wajib + tombol konfirmasi) bila masih aktif
     dan user berhak.

Catatan teknis web:
- Log `t_order_bagasi_status.id_order` diisi **primary key numerik** `t_order_bagasi.id`
  (mengikuti skema mobile: `id_order INTEGER`). Bila skema server berbeda (mis.
  menyimpan kode order string), sesuaikan insert log di fungsi
  `batalkan_orderbagasi()`.
- Modul tetap bisa dibuka sebelum migrasi SQL: kolom batal dideteksi lewat
  `SHOW COLUMNS`; tombol batal menampilkan pesan agar migrasi dijalankan.
- Filter periode/bus dipertahankan setelah aksi batal (hidden field di modal).

## 6. Urutan deploy
1. Jalankan migrasi SQL server (bagian 2).
2. Deploy modul web `mod_history_orderbagasi` (bagian 5).
3. Deploy endpoint backend `GET /api/tampilorderbagasibatal` (bagian 3).
4. Rilis aplikasi mobile (DB lokal v5) — tombol Sync baru berfungsi setelah
   langkah 1–3 selesai.

### 6.1 Jebakan deploy yang pernah terjadi
- **Route memakai prefix `API\`** → `500 Target class
  [App\Http\Controllers\API\OrderBagasiController] does not exist`.
  Di file route harus `'OrderBagasiController@tampilorderbagasibatal'`
  (**tanpa** `API\`), sama seperti `orderbagasi` yang sudah jalan.
  Cek cepat:
  ```bash
  curl -s -o /dev/null -w "%{http_code}\n" \
    "https://apimila.milaberkah.com/api/tampilorderbagasibatal?periode_awal=2026-11-01&periode_akhir=2026-11-30&no_pol=N%207486%20UQ&id_bus=24&rit=1"
  ```
  Harus `401` (route ada, butuh token). Bila `500` dengan pesan di atas →
  file route belum ikut ter-deploy.
- **Kolom `is_batal` bertipe ENUM** → wajib string `'1'`/`'0'` (lihat peringatan
  di bagian 2). Angka akan tersimpan sebagai index enum.
- **Controller belum ikut ter-deploy** → route benar tetapi method 404/500.
  Pastikan `OrderBagasiController.php` versi terbaru ikut diunggah.
- Endpoint batal/aktifkan memakai middleware `auth`; mobile wajib mengirim
  `Authorization: Bearer <token>`.


## 7. Kriteria sukses
- Web: admin membatalkan bagasi → status baris jadi BATAL, alasan tersimpan,
  total tidak menghitung baris batal.
- Mobile: tap Sync → kartu bagasi terkait jadi BATAL, alasan tampil.
- Rekap: pendapatan bagasi (tag 3) tidak memuat bagasi batal; premi/setoran tidak
  berubah hanya karena pembatalan bagasi yang sudah masuk rekap.
- Sync gagal/offline/404 → tidak ada data lokal yang berubah.

## 8. Batasan diketahui (backlog) — sinkronisasi "Aktifkan Ulang"

Pembatalan (web → mobile) **sudah** tersinkron lewat `GET /api/tampilorderbagasibatal`.
Namun arah sebaliknya **belum** ada:

- Jika admin menekan **Aktifkan Ulang** di web (`is_batal = '0'`), baris tersebut
  **tidak** dikirim oleh endpoint sync (endpoint hanya mengirim `is_batal = 1`),
  sehingga kartu di mobile tetap berstatus **BATAL** sampai data lokal di-reset.
- Dampak: hanya tampilan status/riwayat yang bisa berbeda dari web. Angka
  pendapatan tetap aman karena rekap mobile mengecualikan baris batal, dan di web
  baris yang sudah aktif kembali ikut dihitung.
- Opsi implementasi bila nanti dibutuhkan:
  1. Endpoint `GET /api/tampilorderbagasiaktif` membaca log
     `t_order_bagasi_status` status `AKTIF`, join ke `t_order_bagasi` untuk
     mendapatkan `id_order` bisnis; mobile set `is_batal = 0` serta mengosongkan
     `alasan_batal`/`tgl_batal`.
  2. Atau jadikan sync **dua arah**: kirim `id_order` + `is_batal` (aktif dan
     batal) pada rentang periode, lalu mobile memperbarui keduanya.
- Prinsip: aktivasi tidak menghapus data, hanya mereset flag + alasan/tanggal
  (sama seperti pembatalan).
