import 'package:mila_kru_reguler/database/database_helper.dart';
import 'package:mila_kru_reguler/utils/harga_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

/// Hasil perhitungan operan otomatis dari data Lapor Perpal + penjualan tiket.
class OperanAutoResult {
  /// Total nilai operan (Rp) → menjadi sumber nilai tag 33 (Operan).
  final double totalOperan;

  /// Jumlah tiket teroper yang punya nilai setor (Σ jumlah_tiket dengan
  /// nilai operan > 0). Tiket gratis/tanpa nilai tidak dihitung.
  final int jumlahTiketOperan;

  /// Rincian per kota tujuan (untuk log / debug).
  final List<OperanAutoDetail> detail;

  const OperanAutoResult({
    required this.totalOperan,
    required this.jumlahTiketOperan,
    required this.detail,
  });

  static const OperanAutoResult empty = OperanAutoResult(
    totalOperan: 0,
    jumlahTiketOperan: 0,
    detail: [],
  );

  bool get isEmpty => totalOperan <= 0 && jumlahTiketOperan <= 0;
}

class OperanAutoDetail {
  final int idKotaPerpal;
  final int idKotaTujuan;
  final String namaKotaTujuan;
  final double hargaSegmen;
  final int jumlahTiket;

  const OperanAutoDetail({
    required this.idKotaPerpal,
    required this.idKotaTujuan,
    required this.namaKotaTujuan,
    required this.hargaSegmen,
    required this.jumlahTiket,
  });

  double get subtotal => hargaSegmen * jumlahTiket;
}

/// APP-OPERAN-02 — kalkulator operan otomatis.
///
/// Rumus:
///   operan = Σ (tiket yang titik naiknya ≤ kota perpal DAN kota tujuannya
///               melewati kota perpal) × harga_tarikan(kota perpal → kota tujuan)
///
/// Harga tarikan dihitung dari **jarak** (bukan `harga_kantor`, karena di
/// data operasional banyak yang 0), mengikuti alur `_calculateTagihan`:
///   harga = pembulatanRibuan(jarak(kota perpal → kota tujuan) × hargaBatas)
/// dengan `hargaBatas` (Rp/km) dari SharedPreferences key `hargaBatas`.
///
/// Aturan nilai operan per kursi:
/// - `reguler` → **100%** harga segmen titik oper (kota perpal → tujuan);
/// - `tni` & `langganan` → **50%** dari harga tarif yang dibayarkan per kursi
///   (`jumlah_tagihan ÷ jumlah_tiket`), dibulatkan ke ribuan;
/// - `pelajar`, `sepi`, `gratis`, dan kategori harga khusus lainnya tetap
///   memakai rasio harga yang benar-benar dibayar (rumus lama):
///   rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(OD tiket)
///   nilai segmen = harga_segmen_penuh × rasio        (rasio maksimal 1.0)
/// Tiket gratis (tagihan 0) otomatis bernilai operan 0.
///
/// Urutan kota mengikuti `rute_trayek_urutan` (arah rit 1 = ASC,
/// rit 2 = DESC), sehingga kondisi "≤" dan ">" tetap benar untuk kedua arah.
class OperanCalculator {
  OperanCalculator._internal();

  static final OperanCalculator instance = OperanCalculator._internal();

  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  /// Versi ringkas sesuai kontrak task:
  /// return `{'totalOperan': ..., 'jumlahTiketOperan': ...}`
  Future<Map<String, double>> hitungOperanAuto({
    required int rit,
    required int idKotaPerpal,
    String? kodeTrayek,
  }) async {
    final OperanAutoResult result = await hitungDetailOperan(
      rit: rit,
      idKotaPerpal: idKotaPerpal,
      kodeTrayek: kodeTrayek,
    );

    return {
      'totalOperan': result.totalOperan,
      'jumlahTiketOperan': result.jumlahTiketOperan.toDouble(),
    };
  }

  /// Versi lengkap (dipakai rekap/handler agar bisa menampilkan info kota oper).
  Future<OperanAutoResult> hitungDetailOperan({
    required int rit,
    required int idKotaPerpal,
    String? kodeTrayek,
  }) async {
    try {
      final List<Map<String, dynamic>> semuaRute = await _dbHelper
          .getRuteTrayekUrutan(rit);

      // Tabel bisa menyimpan sisa trayek lain; prioritaskan kode trayek aktif.
      final List<Map<String, dynamic>> rute =
          (kodeTrayek != null &&
              kodeTrayek.isNotEmpty &&
              semuaRute.any(
                (row) => (row['kode_trayek'] ?? '').toString() == kodeTrayek,
              ))
          ? semuaRute
                .where(
                  (row) => (row['kode_trayek'] ?? '').toString() == kodeTrayek,
                )
                .toList()
          : semuaRute;

      if (rute.isEmpty) {
        print('[OPERAN] rute_trayek_urutan kosong untuk rit $rit');
        return OperanAutoResult.empty;
      }

      // Urutan kota sudah mengikuti arah rit (ASC untuk rit 1, DESC untuk rit 2).
      final Map<int, int> rankByKota = <int, int>{};
      final Map<int, String> namaByKota = <int, String>{};
      final Map<int, double> hargaByKota = <int, double>{};

      int rank = 0;
      for (final row in rute) {
        final int? idKota = _toInt(row['id_kota_berangkat']);
        if (idKota == null || idKota <= 0) continue;
        if (rankByKota.containsKey(idKota)) continue;

        rankByKota[idKota] = rank;
        namaByKota[idKota] = (row['nama_kota'] ?? '').toString();
        hargaByKota[idKota] = _toDouble(row['harga_kantor']);
        rank++;
      }

      final int? rankPerpal = rankByKota[idKotaPerpal];
      if (rankPerpal == null) {
        print('[OPERAN] Kota perpal $idKotaPerpal tidak ada di rute rit $rit');
        return OperanAutoResult.empty;
      }

      final String today = _formatDate(DateTime.now());
      final Database db = await _dbHelper.database;
      final List<Map<String, dynamic>> tiket = await db.rawQuery(
        '''
        SELECT id, kota_berangkat, kota_tujuan, jumlah_tiket, kategori_tiket,
               harga_kantor, jumlah_tagihan
        FROM penjualan_tiket
        WHERE rit = ?
          AND tanggal_transaksi LIKE ?
          AND (is_batal IS NULL OR is_batal = 0)
          AND status = 'Y'
          AND id_metode_bayar = 1
          -- Tiket kategori 'operan' = penumpang yang DIOPER KE bus kita
          -- (pendapatan tag 71), bukan penumpang kita yang dioper keluar.
          AND (kategori_tiket IS NULL OR LOWER(kategori_tiket) <> 'operan')
        ORDER BY id ASC
      ''',
        [rit, '$today%'],
      );

      final Map<int, double> hargaSegmenCache = <int, double>{};
      final Map<String, double> tarifPenuhODCache = <String, double>{};
      final Map<int, double> subtotalPerTujuan = <int, double>{};
      final Map<int, int> jumlahPerTujuan = <int, int>{};
      final double hargaBatas = await _loadHargaBatas();

      double totalOperan = 0;
      int jumlahTiketOperan = 0;
      int tiketTanpaNilai = 0;

      for (final item in tiket) {
        final int? idBerangkat = _toInt(item['kota_berangkat']);
        final int? idTujuan = _toInt(item['kota_tujuan']);
        if (idBerangkat == null || idTujuan == null) continue;

        final int? rankBerangkat = rankByKota[idBerangkat];
        final int? rankTujuan = rankByKota[idTujuan];
        if (rankBerangkat == null || rankTujuan == null) continue;

        // Tiket yang sudah melewati titik perpal:
        // naik di/ sebelum perpal, turun setelah perpal.
        final bool melewatiPerpal =
            rankBerangkat <= rankPerpal && rankTujuan > rankPerpal;
        if (!melewatiPerpal) continue;

        final int jumlahTiket = _toInt(item['jumlah_tiket']) ?? 0;
        if (jumlahTiket <= 0) continue;

        final double hargaSegmenPenuh = hargaSegmenCache[idTujuan] ??=
            await _hargaSegmen(
              idKotaPerpal,
              idTujuan,
              hargaByKota,
              hargaBatas,
            );

        // Nilai per kursi mengikuti aturan kategori: reguler 100% segmen,
        // TNI/langganan 50% tarif dibayarkan, kategori lain rasio harga.
        final double hargaSegmen = await _hargaSegmenPerTiket(
          item,
          idBerangkat,
          idTujuan,
          hargaSegmenPenuh,
          hargaBatas,
          tarifPenuhODCache,
        );

        final double subtotal = hargaSegmen * jumlahTiket;
        totalOperan += subtotal;
        subtotalPerTujuan[idTujuan] =
            (subtotalPerTujuan[idTujuan] ?? 0) + subtotal;
        jumlahPerTujuan[idTujuan] =
            (jumlahPerTujuan[idTujuan] ?? 0) + jumlahTiket;

        // Hanya tiket yang punya nilai setor yang dihitung "tiket teroper".
        // Tiket gratis / tanpa nilai tetap dicatat di detail, tapi tidak
        // menggelembungkan jumlah tiket pada laporan.
        if (subtotal > 0) {
          jumlahTiketOperan += jumlahTiket;
        } else {
          tiketTanpaNilai += jumlahTiket;
        }
      }

      totalOperan = totalOperan.roundToDouble();

      final List<OperanAutoDetail> detail = jumlahPerTujuan.entries
          .map(
            (entry) {
              final int jumlah = entry.value;
              final double subtotal = subtotalPerTujuan[entry.key] ?? 0;

              return OperanAutoDetail(
                idKotaPerpal: idKotaPerpal,
                idKotaTujuan: entry.key,
                namaKotaTujuan: namaByKota[entry.key] ?? '-',
                // Rata-rata per kursi (bisa berbeda antar kategori tiket).
                hargaSegmen: jumlah > 0 ? subtotal / jumlah : 0,
                jumlahTiket: jumlah,
              );
            },
          )
          .toList();

      print(
        '[OPERAN] kota perpal=$idKotaPerpal (rank $rankPerpal), '
        'tiket teroper bernilai=$jumlahTiketOperan, '
        'tiket tanpa nilai=$tiketTanpaNilai, total='
        '${totalOperan.toStringAsFixed(0)}',
      );

      return OperanAutoResult(
        totalOperan: totalOperan,
        jumlahTiketOperan: jumlahTiketOperan,
        detail: detail,
      );
    } catch (e, st) {
      print('[OPERAN] Gagal hitung operan otomatis: $e');
      print(st);
      return OperanAutoResult.empty;
    }
  }

  /// Harga tarikan segmen kota perpal → kota tujuan.
  ///
  /// Prioritas:
  /// 1. **Konversi jarak** — `pembulatanRibuan(jarak × hargaBatas)`, sama
  ///    dengan alur penjualan tiket (`_calculateTagihan`). Ini sumber utama
  ///    karena `harga_kantor` di DB operasional banyak bernilai 0;
  /// 2. `list_kota.harga_kantor` (pasangan OD persis, dua arah) — dipakai bila
  ///    operator memang mengisi harga manual;
  /// 3. selisih `harga_kantor` pada `rute_trayek_urutan`
  ///    (nilai kumulatif, sehingga selisih = harga segmen).
  Future<double> _hargaSegmen(
    int idKotaPerpal,
    int idKotaTujuan,
    Map<int, double> hargaByKota,
    double hargaBatas,
  ) async {
    // 1. Konversi jarak (alur yang sama dengan penjualan tiket).
    final double hargaJarak = await _hargaDariJarak(
      idKotaPerpal,
      idKotaTujuan,
      hargaBatas,
    );
    if (hargaJarak > 0) return hargaJarak;

    // 2. Harga kantor manual pada list_kota.
    final List<Map<String, dynamic>> hargaKantor = await _dbHelper
        .getCariHargaKantor(idKotaPerpal, idKotaTujuan);

    if (hargaKantor.isNotEmpty) {
      final double harga = _toDouble(hargaKantor.first['harga_kantor']);
      if (harga > 0) return harga;
    }

    // 3. Selisih harga_kantor kumulatif pada rute trayek.
    final double hargaPerpal = hargaByKota[idKotaPerpal] ?? 0;
    final double hargaTujuan = hargaByKota[idKotaTujuan] ?? 0;
    final double selisih = (hargaPerpal - hargaTujuan).abs();

    if (selisih > 0) return selisih;

    print(
      '[OPERAN] Harga segmen $idKotaPerpal → $idKotaTujuan tidak ditemukan '
      '(jarak/hargaBatas=$hargaBatas, harga_kantor=0)',
    );
    return 0;
  }

  /// Nilai operan per kursi untuk satu baris tiket.
  ///
  /// Aturan:
  /// - `reguler` → 100% harga segmen titik oper (perpal → tujuan);
  /// - `tni` / `langganan` → 50% dari harga tarif yang dibayarkan per kursi
  ///   (`jumlah_tagihan ÷ jumlah_tiket`), dibulatkan ke ribuan;
  /// - kategori lain → rasio harga yang benar-benar dibayar (rumus lama):
  ///   rasio = (jumlah_tagihan ÷ jumlah_tiket) ÷ tarikan_penuh(OD tiket)
  ///   nilai_segmen = harga_segmen_penuh × rasio      (rasio dibatasi 1.0)
  ///
  /// Tiket gratis (jumlah_tagihan 0) otomatis bernilai operan 0.
  Future<double> _hargaSegmenPerTiket(
    Map<String, dynamic> item,
    int idBerangkat,
    int idTujuan,
    double hargaSegmenPenuh,
    double hargaBatas,
    Map<String, double> tarifPenuhODCache,
  ) async {
    final int jumlahTiket = _toInt(item['jumlah_tiket']) ?? 0;
    final double totalTagihan = _toDouble(item['jumlah_tagihan']);

    if (jumlahTiket <= 0 || totalTagihan <= 0) {
      print(
        '[OPERAN] Tiket ${item['id']} tanpa tagihan '
        '(kategori: ${item['kategori_tiket']}) → nilai operan 0',
      );
      return 0;
    }

    final String kategori =
        (item['kategori_tiket'] ?? '-').toString().trim().toLowerCase();
    final double aktualPerKursi = totalTagihan / jumlahTiket;

    // TNI & langganan: 50% dari harga tarif yang dibayarkan, bukan dari
    // tarikan penuh segmen. Hasil per kursi dibulatkan ke ribuan agar
    // nominal setoran tetap bulat seperti tarif penjualan.
    if (kategori == 'tni' || kategori == 'langganan') {
      final double nilaiSegmen =
          HargaUtils.pembulatanRibuan(aktualPerKursi * 0.5).toDouble();
      print(
        '[OPERAN] Tiket ${item['id']} kategori $kategori: '
        '50% dari Rp ${aktualPerKursi.toStringAsFixed(0)}/kursi = '
        'Rp ${nilaiSegmen.toStringAsFixed(0)} (dibulatkan ke ribuan)',
      );
      return nilaiSegmen;
    }

    // Reguler: tetap 100% dari harga segmen titik oper yang dipilih.
    if (kategori == 'reguler') {
      print(
        '[OPERAN] Tiket ${item['id']} kategori reguler → '
        '100% segmen penuh Rp ${hargaSegmenPenuh.toStringAsFixed(0)}',
      );
      return hargaSegmenPenuh;
    }

    if (hargaSegmenPenuh <= 0) return 0;

    final String kunciOD = '$idBerangkat-$idTujuan';
    final double tarifPenuhOD = tarifPenuhODCache[kunciOD] ??=
        await _tarifPenuh(idBerangkat, idTujuan, hargaBatas);

    if (tarifPenuhOD <= 0) {
      // Tarikan penuh OD tidak diketahui → tidak bisa menghitung rasio.
      return hargaSegmenPenuh;
    }

    final double rasio = (aktualPerKursi / tarifPenuhOD).clamp(0.0, 1.0);
    final double nilaiSegmen = (hargaSegmenPenuh * rasio).roundToDouble();

    if (rasio < 0.9995) {
      print(
        '[OPERAN] Tiket ${item['id']} kategori $kategori diskon: '
        'Rp ${aktualPerKursi.toStringAsFixed(0)}/kursi vs tarikan '
        'Rp ${tarifPenuhOD.toStringAsFixed(0)} → rasio '
        '${(rasio * 100).toStringAsFixed(2)}% '
        '(segmen Rp ${hargaSegmenPenuh.toStringAsFixed(0)} × '
        '${rasio.toStringAsFixed(4)} = Rp ${nilaiSegmen.toStringAsFixed(0)})',
      );
    } else {
      print(
        '[OPERAN] Tiket ${item['id']} kategori $kategori tanpa diskon '
        '(rasio ${(rasio * 100).toStringAsFixed(2)}%) → '
        'segmen penuh Rp ${nilaiSegmen.toStringAsFixed(0)}',
      );
    }

    return nilaiSegmen;
  }

  /// Tarikan penuh per kursi untuk rute asli tiket (kota berangkat → tujuan).
  Future<double> _tarifPenuh(
    int idKotaBerangkat,
    int idKotaTujuan,
    double hargaBatas,
  ) async {
    if (hargaBatas <= 0) return 0;

    final double jarak = await _jarakKota(idKotaBerangkat, idKotaTujuan);
    if (jarak <= 0) return 0;

    return HargaUtils.hargaTarikanPerTiket(jarak, hargaBatas).toDouble();
  }

  /// Harga tarikan per tiket dari jarak tempuh perpal → tujuan.
  ///
  /// Sama dengan penjualan tiket: `jarak (km) × hargaBatas (Rp/km)`,
  /// dibulatkan ke ribuan terdekat.
  Future<double> _hargaDariJarak(
    int idKotaPerpal,
    int idKotaTujuan,
    double hargaBatas,
  ) async {
    if (hargaBatas <= 0) {
      print(
        '[OPERAN] hargaBatas belum diisi (key "hargaBatas") → '
        'tidak bisa konversi jarak',
      );
      return 0;
    }

    final double jarak = await _jarakKota(idKotaPerpal, idKotaTujuan);
    if (jarak <= 0) return 0;

    final double tarifMentah = jarak * hargaBatas;
    final int harga = HargaUtils.hargaTarikanPerTiket(jarak, hargaBatas);
    if (harga > 0) {
      print(
        '[OPERAN] Harga segmen $idKotaPerpal → $idKotaTujuan: jarak '
        '${jarak.toStringAsFixed(2)} km × ${hargaBatas.toStringAsFixed(0)} '
        '= ${tarifMentah.toStringAsFixed(1)} → dibulatkan Rp $harga',
      );
      return harga.toDouble();
    }

    return 0;
  }

  /// Jarak (km) pasangan kota dari `list_kota` (dua arah).
  Future<double> _jarakKota(int idKotaA, int idKotaB) async {
    final List<Map<String, dynamic>> dataJarak = await _dbHelper.getJarakKota(
      idKotaA.toString(),
      idKotaB.toString(),
    );

    for (final row in dataJarak) {
      final double jarak = _toDouble(row['jarak']);
      if (jarak > 0) return jarak;
    }

    return 0;
  }

  /// Harga batas (Rp/km) dari SharedPreferences, diisi saat login
  /// (`user.harga_batas`).
  Future<double> _loadHargaBatas() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final String raw = prefs.getString('hargaBatas') ?? '0';
      return double.tryParse(raw.replaceAll('%', '').trim()) ?? 0;
    } catch (e) {
      print('[OPERAN] Gagal membaca hargaBatas: $e');
      return 0;
    }
  }

  int? _toInt(dynamic value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString().trim());
  }

  double _toDouble(dynamic value) {
    if (value == null) return 0;
    if (value is double) return value;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString().replaceAll(',', '').trim()) ?? 0;
  }

  String _formatDate(DateTime date) {
    final String month = date.month.toString().padLeft(2, '0');
    final String day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }
}
