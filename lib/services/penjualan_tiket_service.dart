import 'package:intl/intl.dart';
import 'package:mila_kru_reguler/models/PersenFeeOTA_model.dart';
import 'package:sqflite/sqflite.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:mila_kru_reguler/database/database_helper.dart';

class PenjualanTiketService {
  PenjualanTiketService._privateConstructor();
  static final PenjualanTiketService instance =
  PenjualanTiketService._privateConstructor();

  final DatabaseHelper _dbHelper = DatabaseHelper.instance;

  Future<Database> get database async => await _dbHelper.database;

  Future<void> insertPenjualanTiket(Map<String, dynamic> data) async {
    final db = await database;
    await db.insert('penjualan_tiket', data);
  }

  Future<void> clearPenjualanTiket() async {
    final db = await database;
    await db.delete('penjualan_tiket');
  }

  Future<List<Map<String, dynamic>>> getPenjualanByStatus(
      String status) async {
    final db = await database;
    return await db.query(
      'penjualan_tiket',
      where: 'status = ?',
      whereArgs: [status],
    );
  }

  /// Data yang perlu dikirim: tiket baru (status 'N') atau update `is_turun`
  /// yang belum terkirim (`sync_update_pending = 1`).
  Future<List<Map<String, dynamic>>> getPenjualanForPush() async {
    final db = await database;
    return await db.query(
      'penjualan_tiket',
      where: "status = 'N' OR sync_update_pending = 1",
      orderBy: 'id ASC',
    );
  }

  Future<void> markPenjualanPushed(int id) async {
    final db = await database;
    await db.update(
      'penjualan_tiket',
      {
        'status': 'Y',
        'sync_update_pending': 0,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> updatePenjualanStatus(int id, String status) async {
    final db = await database;
    await db.update(
      'penjualan_tiket',
      {'status': status},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<Map<String, dynamic>>> getDataPenjualanTerakhir() async {
    final db = await database;
    return await db.rawQuery('''
      SELECT 
        a.*, 
        a.is_turun,
        a.kategori_tiket || ' - ' || b.nama_kota || ' - ' || c.nama_kota AS rute_kota
      FROM penjualan_tiket AS a
      LEFT JOIN list_kota AS b ON a.kota_berangkat = b.id_kota_tujuan
      LEFT JOIN list_kota AS c ON a.kota_tujuan = c.id_kota_tujuan
      ORDER BY a.id DESC;
    ''');
  }

  Future<List<Map<String, dynamic>>> getDataPenjualan() async {
    final db = await database;
    return await db.rawQuery('''
    SELECT 
      a.*,
      a.kategori_tiket || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_berangkat LIMIT 1
      ) || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_tujuan LIMIT 1
      ) AS rute_kota
    FROM penjualan_tiket a
    ORDER BY a.id DESC
  ''');
  }

  /// ✅ FIX: hapus `AS rute_kota` dari GROUP BY (SQL tidak valid)
  Future<List<Map<String, dynamic>>> getRuteKota() async {
    final db = await database;
    return await db.rawQuery('''
    SELECT 
      a.*, 
      a.kategori_tiket || ' - ' || b.nama_kota || ' - ' || c.nama_kota AS rute_kota,
      c.nama_kota AS kota_tujuan
    FROM 
      penjualan_tiket AS a
      LEFT JOIN list_kota AS b ON a.kota_berangkat = b.id_kota_tujuan
      LEFT JOIN list_kota AS c ON a.kota_tujuan = c.id_kota_tujuan
    GROUP BY a.kategori_tiket || ' - ' || b.nama_kota || ' - ' || c.nama_kota
    ORDER BY a.id DESC
  ''');
  }

  Future<List<Map<String, dynamic>>> getDataRuteKota(
      String searchQuery) async {
    final db = await database;
    String rawQuery;
    List<dynamic> arguments;

    if (searchQuery.isEmpty) {
      rawQuery = '''
        SELECT 
          a.*, 
          a.kategori_tiket || ' - ' || b.nama_kota || ' - ' || c.nama_kota AS rute_kota
        FROM penjualan_tiket AS a
        LEFT JOIN list_kota AS b ON a.kota_berangkat = b.id_kota_tujuan
        LEFT JOIN list_kota AS c ON a.kota_tujuan = c.id_kota_tujuan
        GROUP BY a.id
        ORDER BY a.id DESC
      ''';
      arguments = [];
    } else {
      List<String> pisahId = searchQuery.split('-');
      String id = pisahId[0];
      rawQuery = '''
        SELECT 
          a.*, 
          a.kategori_tiket || ' - ' || b.nama_kota || ' - ' || c.nama_kota AS rute_kota
        FROM penjualan_tiket AS a
        LEFT JOIN list_kota AS b ON a.kota_berangkat = b.id_kota_tujuan
        LEFT JOIN list_kota AS c ON a.kota_tujuan = c.id_kota_tujuan
        WHERE a.id >= ?
        ORDER BY a.id DESC
      ''';
      arguments = [id];
    }

    return await db.rawQuery(rawQuery, arguments);
  }

  Future<List<Map<String, dynamic>>> getInvoicePenjualan() async {
    final db = await database;
    return await db.rawQuery('''
      SELECT 
        a.*,
        b.nama_kota AS nama_kota_berangkat,
        c.nama_kota AS nama_kota_tujuan,
        d.*
      FROM penjualan_tiket AS a
      INNER JOIN list_kota AS b ON a.kota_berangkat = b.id_kota_tujuan
      INNER JOIN list_kota AS c ON a.kota_tujuan = c.id_kota_tujuan
      INNER JOIN m_metode_pembayaran d ON a.id_metode_bayar = d.payment_channel
      WHERE a.id_invoice IS NOT NULL AND a.id_invoice != ''
      GROUP BY a.id_invoice
      ORDER BY a.id DESC
    ''');
  }

  Future<void> updateInvoiceStatus(
      String idInvoice, int statusBayar, String status) async {
    final db = await database;
    try {
      await db.update(
        'penjualan_tiket',
        {
          'status_bayar': statusBayar,
          'status': status,
        },
        where: 'id_invoice = ?',
        whereArgs: [idInvoice],
      );

      final result = await db.query(
        'penjualan_tiket',
        where: 'id_invoice = ?',
        whereArgs: [idInvoice],
      );

      print('✅ Data penjualan_tiket setelah update untuk id_invoice $idInvoice:');
      for (var row in result) {
        print(row);
      }
    } catch (e) {
      print('❌ Error updating invoice status: $e');
      rethrow;
    }
  }

  Future<Map<String, int>> getSumJumlahTagihanReguler(String? kelasBus) async {
    final db = await database;
    List<Map<String, dynamic>> result;

    if (kelasBus == 'Ekonomi') {
      result = await db.rawQuery('''
      SELECT SUM(x.total_tagihan) AS total_tagihan,
             SUM(x.jumlah_tiket) AS jumlah_tiket,
             SUM(x.rit) AS rit
      FROM (
        SELECT SUM(jumlah_tagihan) AS total_tagihan,
               SUM(jumlah_tiket) AS jumlah_tiket, rit
        FROM penjualan_tiket
        WHERE kategori_tiket NOT IN ('red_bus', 'traveloka', 'go_asia',
              'langganan', 'operan','sepi','tni','pelajar', 'online') 
          AND status = 'Y' 
          AND id_metode_bayar = '1'
          AND (is_batal IS NULL OR is_batal = 0)
        GROUP BY rit
        UNION ALL
        SELECT SUM(nominal_bayar) AS total_tagihan,
               SUM(jumlah_tiket) AS jumlah_tiket, rit
        FROM penjualan_tiket
        WHERE kategori_tiket IN ('langganan','sepi','tni','pelajar') 
          AND status = 'Y' 
          AND id_metode_bayar = '1'
          AND (is_batal IS NULL OR is_batal = 0)
        GROUP BY rit
      ) x
    ''');
    } else if (kelasBus == 'Non Ekonomi') {
      result = await db.rawQuery('''
      SELECT SUM(jumlah_tagihan) AS total_tagihan,
             SUM(jumlah_tiket) AS jumlah_tiket,
             SUM(rit) AS rit
      FROM penjualan_tiket
      WHERE kategori_tiket NOT IN ('red_bus', 'traveloka', 'go_asia', 'online') 
        AND status = 'Y' 
        AND id_metode_bayar = '1'
        AND (is_batal IS NULL OR is_batal = 0)
    ''');
    } else {
      return {'rit': 0, 'totalPendapatanReguler': 0, 'jumlahTiketReguler': 0};
    }

    int rit = result.isNotEmpty ? result[0]['rit']?.toInt() ?? 0 : 0;
    int totalPendapatanReguler =
    result.isNotEmpty ? result[0]['total_tagihan']?.toInt() ?? 0 : 0;
    int jumlahTiketReguler =
    result.isNotEmpty ? result[0]['jumlah_tiket']?.toInt() ?? 0 : 0;

    return {
      'rit': rit,
      'totalPendapatanReguler': totalPendapatanReguler,
      'jumlahTiketReguler': jumlahTiketReguler,
    };
  }

  /// ✅ FIX: cabang "Non Ekonomi" filter `kategori_tiket IN ('operan')`
  Future<Map<String, int>> getSumJumlahTagihanOperan(String? kelasBus) async {
    final db = await database;
    List<Map<String, dynamic>> result;

    if (kelasBus == 'Ekonomi') {
      result = await db.rawQuery('''
      SELECT SUM(x.total_tagihan) AS total_tagihan,
             SUM(x.jumlah_tiket) AS jumlah_tiket,
             SUM(x.rit) AS rit
      FROM (
        SELECT SUM(nominal_bayar) AS total_tagihan,
               SUM(jumlah_tiket) AS jumlah_tiket, rit
        FROM penjualan_tiket
        WHERE kategori_tiket IN ('operan') 
          AND status = 'Y' 
          AND id_metode_bayar = '1'
          AND (is_batal IS NULL OR is_batal = 0)
        GROUP BY rit
      ) x
    ''');
    } else if (kelasBus == 'Non Ekonomi') {
      result = await db.rawQuery('''
      SELECT SUM(jumlah_tagihan) AS total_tagihan,
             SUM(jumlah_tiket) AS jumlah_tiket,
             SUM(rit) AS rit
      FROM penjualan_tiket
      WHERE kategori_tiket IN ('operan')
        AND status = 'Y' 
        AND id_metode_bayar = '1'
        AND (is_batal IS NULL OR is_batal = 0)
    ''');
    } else {
      return {'rit': 0, 'totalPendapatanOperan': 0, 'jumlahTiketOperan': 0};
    }

    int rit = result.isNotEmpty ? result[0]['rit']?.toInt() ?? 0 : 0;
    int totalPendapatanOperan =
    result.isNotEmpty ? result[0]['total_tagihan']?.toInt() ?? 0 : 0;
    int jumlahTiketOperan =
    result.isNotEmpty ? result[0]['jumlah_tiket']?.toInt() ?? 0 : 0;

    return {
      'rit': rit,
      'totalPendapatanOperan': totalPendapatanOperan,
      'jumlahTiketOperan': jumlahTiketOperan,
    };
  }

  Future<List<PersenFeeOTA>> getAllPersenFeeOTA() async {
    final db = await _dbHelper.database;
    final result = await db.query(
      'm_persen_fee_ota',
      columns: ['nama_organisasi', 'nilai_ota', 'is_persen'],
    );

    return result.map((map) => PersenFeeOTA.fromJson(map)).toList();
  }

  Future<Map<String, dynamic>> getSumJumlahTagihanNonReguler(
      String? kelasBus) async {
    final db = await database;

    final List<PersenFeeOTA> daftarFeeOTA = await getAllPersenFeeOTA();

    final Map<String, PersenFeeOTA> feeMap = {
      for (var fee in daftarFeeOTA)
        if (fee.namaOrganisasi.trim().isNotEmpty)
          fee.namaOrganisasi.toLowerCase(): fee
    };

    final cekCount = await db.rawQuery('''
    SELECT COUNT(*) AS total 
    FROM penjualan_tiket 
    WHERE status = "Y" 
      AND (is_batal IS NULL OR is_batal = 0)
    ''');
    int total = int.tryParse(cekCount.first['total'].toString()) ?? 0;

    if (total == 0) {
      return {
        'rit': 0,
        'totalPendapatanNonReguler': 0.0,
        'totalFeeRedBus': 0.0,
        'totalFeeTraveloka': 0.0,
        'totalFeeSysconix': 0.0,
        'jumlahTiketOnLine': 0,
        'summaryPerKategoriOTA': {},
      };
    }

    final summaryPerKategori = await db.rawQuery('''
    SELECT kategori_tiket, 
           SUM(jumlah_tagihan) AS total_tagihan,
           SUM(jumlah_tiket) AS jumlah_tiket
    FROM penjualan_tiket
    WHERE status = 'Y'
      AND kategori_tiket IN ('red_bus','traveloka')
      AND (is_batal IS NULL OR is_batal = 0)
    GROUP BY kategori_tiket
    ''');

    int parseDbInt(Object? value) {
      if (value == null) return 0;
      if (value is int) return value;
      return int.tryParse(value.toString()) ?? 0;
    }

    double parseDbDouble(Object? value) {
      if (value == null) return 0.0;
      if (value is double) return value;
      if (value is int) return value.toDouble();
      return double.tryParse(value.toString()) ?? 0.0;
    }

    Map<String, String> kategoriToOrganisasi = {
      'traveloka': 'traveloka',
      'red_bus': 'redbus',
    };

    Map<String, Map<String, dynamic>> summaryMap = {};
    double totalPendapatanNonReguler = 0.0;
    int jumlahTiketOnLine = 0;

    final PersenFeeOTA? sysconixFee = feeMap['sysconix'];

    double totalFeeRedBus = 0.0;
    double totalFeeTraveloka = 0.0;
    double totalFeeSysconix = 0.0;

    for (var row in summaryPerKategori) {
      String kategori = row['kategori_tiket'].toString().toLowerCase();
      double totalTagihan = parseDbDouble(row['total_tagihan']);
      int jumlahTiket = parseDbInt(row['jumlah_tiket']);

      String? namaOrganisasi = kategoriToOrganisasi[kategori];
      final PersenFeeOTA? feeOTAData =
      namaOrganisasi != null ? feeMap[namaOrganisasi] : null;

      int nilaiOta = feeOTAData?.nilaiOta ?? 0;
      int isPersen = feeOTAData?.isPersen ?? 0;

      double feeOTA = (isPersen == 1)
          ? totalTagihan * (nilaiOta / 100)
          : nilaiOta.toDouble();

      if (kategori == 'red_bus') {
        totalFeeRedBus += feeOTA;
      } else if (kategori == 'traveloka') {
        totalFeeTraveloka += feeOTA;
      }

      double feeSysconix = 0.0;
      if (sysconixFee != null) {
        feeSysconix = (sysconixFee.isPersen == 1)
            ? totalTagihan * (sysconixFee.nilaiOta / 100)
            : sysconixFee.nilaiOta.toDouble();
        totalFeeSysconix += feeSysconix;
      }

      double pendapatanPOOTA = totalTagihan - feeOTA - feeSysconix;

      summaryMap[kategori] = {
        'total_tagihan': totalTagihan,
        'jumlah_tiket': jumlahTiket,
        'nilai_ota': nilaiOta,
        'is_persen': isPersen,
        'fee_OTA': feeOTA,
        'fee_sysconix': feeSysconix,
        'pendapatan_PO_OTA': pendapatanPOOTA,
      };

      totalPendapatanNonReguler += pendapatanPOOTA;
      jumlahTiketOnLine += jumlahTiket;
    }

    return {
      'rit': 0,
      'totalPendapatanNonReguler': totalPendapatanNonReguler,
      'totalFeeRedBus': totalFeeRedBus,
      'totalFeeTraveloka': totalFeeTraveloka,
      'totalFeeSysconix': totalFeeSysconix,
      'jumlahTiketOnLine': jumlahTiketOnLine,
      'summaryPerKategoriOTA': summaryMap,
    };
  }

  Future<List<String>> getRitFromPenjualanTiket() async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.rawQuery('''
      SELECT DISTINCT rit 
      FROM penjualan_tiket 
      WHERE status = 'Y'
      ORDER BY rit
    ''');

      return maps
          .where((map) => map['rit'] != null)
          .map((map) => map['rit'].toString())
          .toList();
    } catch (e) {
      print('❌ Error get rit from penjualan tiket: $e');
      return [];
    }
  }

  Future<String?> getLastRitFromPenjualanTiket() async {
    try {
      final db = await database;
      final List<Map<String, dynamic>> maps = await db.rawQuery('''
      SELECT rit 
      FROM penjualan_tiket 
      WHERE status = 'Y'
      ORDER BY id DESC 
      LIMIT 1
    ''');

      if (maps.isNotEmpty && maps.first['rit'] != null) {
        return maps.first['rit'].toString();
      }
      return null;
    } catch (e) {
      print('❌ Error get last rit: $e');
      return null;
    }
  }

  /// ✅ Tandai/batalkan "turun" tepat per baris lokal (primary key `id`).
  ///
  /// Tidak lagi mencocokkan `tanggal_transaksi` / `no_pol` / `id_bus` / `rit`,
  /// sehingga aman untuk trip yang melewati tengah malam (baris 23:50 dan
  /// 00:10 tetap ter-update selama id-nya dikirim oleh UI).
  ///
  /// Guard: tiket `is_batal = 1` tidak pernah disentuh.
  /// Nilai yang sudah sama tetap ditandai `sync_update_pending = 1` agar
  /// status dikirim ulang ke server (server upsert by business key).
  Future<int> setIsTurunByIds(List<int> ids, {int newValue = 1}) async {
    if (ids.isEmpty) {
      print('setIsTurunByIds: tidak ada id, dilewati');
      return 0;
    }

    final db = await database;
    int total = 0;

    // SQLite membatasi jumlah variabel per statement (±999) → potong per 900.
    const int chunkSize = 900;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final int end = (i + chunkSize) > ids.length ? ids.length : i + chunkSize;
      final List<int> chunk = ids.sublist(i, end);
      final String placeholders = List.filled(chunk.length, '?').join(',');

      total += await db.update(
        'penjualan_tiket',
        {
          'is_turun': newValue,
          'sync_update_pending': 1,
        },
        where: 'id IN ($placeholders) AND (is_batal IS NULL OR is_batal = 0)',
        whereArgs: chunk,
      );
    }

    print('✅ setIsTurunByIds: $total baris (dari ${ids.length} id, '
        'is_turun=$newValue)');
    return total;
  }

  double? _safeToDouble(dynamic value) {
    if (value == null) return null;
    if (value is double) return value;
    if (value is int) return value.toDouble();
    if (value is String) {
      final cleaned = value.replaceAll(',', '').trim();
      return double.tryParse(cleaned);
    }
    return null;
  }

  /// Helper debug: cek format `tanggal_transaksi` di DB.
  Future<List<Map<String, dynamic>>> debugSampleTanggal() async {
    final db = await database;
    return await db.rawQuery(
      'SELECT id, tanggal_transaksi, substr(tanggal_transaksi,1,10) AS tgl10 '
          'FROM penjualan_tiket ORDER BY id DESC LIMIT 5',
    );
  }


  /// ✅ FIX: parameter binding + substr
  Future<List<Map<String, dynamic>>> getPenjualanBatal() async {
    final db = await database;
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

    return await db.rawQuery('''
  SELECT 
    a.*,
    a.kategori_tiket || ' - ' ||
    (SELECT nama_kota FROM list_kota WHERE id_kota_tujuan = a.kota_berangkat LIMIT 1) || ' - ' ||
    (SELECT nama_kota FROM list_kota WHERE id_kota_tujuan = a.kota_tujuan LIMIT 1) AS rute_kota
  FROM penjualan_tiket a
  WHERE a.is_batal = 1
    AND substr(a.tanggal_transaksi, 1, 10) = ?
  ORDER BY a.id DESC
  ''', [today]);
  }

  Future<List<Map<String, dynamic>>> getPenjualanAktif() async {
    final db = await database;
    return await db.query(
      'penjualan_tiket',
      where: 'is_batal = 0 OR is_batal IS NULL',
      orderBy: 'tanggal_transaksi DESC',
    );
  }

  Future<List<Map<String, dynamic>>> getDataPenjualanWithBatalStatus() async {
    final db = await database;
    return await db.rawQuery('''
    SELECT 
      a.*,
      a.kategori_tiket || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_berangkat LIMIT 1
      ) || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_tujuan LIMIT 1
      ) AS rute_kota,
      CASE 
        WHEN a.is_batal = 1 THEN 'DIBATALKAN'
        ELSE 'AKTIF'
      END AS status_batal_text
    FROM penjualan_tiket a
    ORDER BY a.id DESC
  ''');
  }

  /// ✅ FIX: parameter binding
  Future<List<Map<String, dynamic>>> getPenjualanByBatalStatus({
    required bool isBatal,
    String? searchQuery,
  }) async {
    final db = await database;
    return await db.rawQuery('''
    SELECT 
      a.*,
      a.kategori_tiket || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_berangkat LIMIT 1
      ) || ' - ' ||
      (
        SELECT nama_kota FROM list_kota
        WHERE id_kota_tujuan = a.kota_tujuan LIMIT 1
      ) AS rute_kota
    FROM penjualan_tiket a
    WHERE (a.is_batal = ? OR (a.is_batal IS NULL AND ? = 0))
    ORDER BY a.id DESC
  ''', [isBatal ? 1 : 0, isBatal ? 1 : 0]);
  }

  Future<void> syncBatalData({
    required String token,
    required String noPol,
    required int idBus,
    required String rit,
    int periodeHari = 2,
  }) async {
    final db = await database;
    final now = DateTime.now();

    final DateTime periodeAwalDate =
    now.subtract(Duration(days: periodeHari - 1));
    final String startDate = DateFormat('yyyy-MM-dd').format(periodeAwalDate);
    final String endDate = DateFormat('yyyy-MM-dd').format(now);

    print('[SYNC BATAL] Periode: $startDate s/d $endDate');

    final url = Uri.parse(
        'https://apimila.milaberkah.com/api/tampilpenjualantiketbatal'
            '?periode_awal=$startDate'
            '&periode_akhir=$endDate'
            '&no_pol=${Uri.encodeComponent(noPol)}'
            '&id_bus=$idBus'
            '&rit=$rit');

    print('[SYNC BATAL] URL: $url');

    final http.Response response;
    try {
      response = await http.get(
        url,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
      );
    } catch (e) {
      print('❌ [SYNC BATAL] Gagal koneksi: $e');
      rethrow;
    }

    print('[SYNC BATAL] Status: ${response.statusCode}');

    if (response.statusCode != 200) {
      throw Exception('Gagal mengambil data: ${response.statusCode}');
    }

    final List<dynamic> data = json.decode(response.body);
    print('✅ Mendapatkan ${data.length} data batal dari backend');

    if (data.isEmpty) {
      print('Tidak ada data batal dalam periode $startDate s/d $endDate');
      return;
    }

    int updated = 0;
    int inserted = 0;
    int sudahBatal = 0;
    int skipTidakCocok = 0;
    int viaIdServer = 0;
    int viaKombinasi = 0;

    await db.transaction((txn) async {
      for (var item in data) {
        // ============================================================
        // 1. Prioritas UTAMA: cocokkan via id_server (pasti tepat)
        // ============================================================
        final dynamic idServerRaw = item['id'];
        final int? idServer =
        idServerRaw == null ? null : int.tryParse(idServerRaw.toString());

        if (idServer != null) {
          final byId = await txn.query(
            'penjualan_tiket',
            where: 'id_server = ?',
            whereArgs: [idServer],
            limit: 1,
          );

          if (byId.isNotEmpty) {
            final target = byId.first;
            final bool sudahBatalLokal =
                (target['is_batal']?.toString() ?? '0') == '1';

            if (sudahBatalLokal) {
              sudahBatal++;
              print('Skip (id_server=$idServer sudah batal)');
              continue;
            }

            await txn.update(
              'penjualan_tiket',
              {
                'is_batal': 1,
                'is_turun': 0,
                'sync_update_pending': 0,
                'keterangan': item['keterangan'] ?? target['keterangan'],
              },
              where: 'id = ?',
              whereArgs: [target['id']],
            );
            updated++;
            viaIdServer++;
            print('✅ Update batal via id_server=$idServer '
                '(id_lokal=${target['id']}, tgl=${item['tgl_transaksi']})');
            continue;
          }
        }

        // ============================================================
        // 2. FALLBACK: data lama yang belum punya id_server.
        // ============================================================
        final dynamic ritRaw = item['rit'];
        final int? ritInt =
        ritRaw == null ? null : int.tryParse(ritRaw.toString());

        if (ritInt == null) {
          print('⚠️ [SYNC BATAL] Skip item: rit null '
              '(tgl=${item['tgl_transaksi']})');
          skipTidakCocok++;
          continue;
        }

        final List<Object?> kunciArgs = [
          item['tgl_transaksi'],
          item['no_pol'],
          item['id_bus'],
          ritInt,
          item['kategori'] ?? 'reguler',
          item['id_kota_berangkat'],
          item['id_kota_tujuan'],
        ];

        const String kunciWhere = '''
          substr(tanggal_transaksi, 1, 10) = substr(?, 1, 10)
          AND no_pol = ?
          AND CAST(id_bus AS TEXT) = CAST(? AS TEXT)
          AND CAST(rit AS TEXT) = CAST(? AS TEXT)
          AND LOWER(kategori_tiket) = LOWER(?)
          AND CAST(kota_berangkat AS TEXT) = CAST(? AS TEXT)
          AND CAST(kota_tujuan AS TEXT) = CAST(? AS TEXT)
        ''';

        final kandidatBelumBatal = await txn.query(
          'penjualan_tiket',
          where: '''
            $kunciWhere
            AND (is_batal IS NULL OR is_batal = 0)
          ''',
          whereArgs: kunciArgs,
          orderBy: 'id ASC',
          limit: 1,
        );

        if (kandidatBelumBatal.isNotEmpty) {
          final target = kandidatBelumBatal.first;
          await txn.update(
            'penjualan_tiket',
            {
              'is_batal': 1,
              'is_turun': 0,
              'sync_update_pending': 0,
              'keterangan': item['keterangan'] ?? target['keterangan'],
              // Backfill id_server kalau server kirim id
              if (idServer != null) 'id_server': idServer,
            },
            where: 'id = ?',
            whereArgs: [target['id']],
          );
          updated++;
          viaKombinasi++;
          print('✅ Update batal via kombinasi id=${target['id']} '
              '(id_server=$idServer, tgl=${item['tgl_transaksi']})');
          continue;
        }

        final sudahAda = await txn.query(
          'penjualan_tiket',
          where: kunciWhere,
          whereArgs: kunciArgs,
          limit: 1,
        );

        if (sudahAda.isNotEmpty) {
          sudahBatal++;
          print('Skip (sudah ada/batal): tgl=${item['tgl_transaksi']}');
          continue;
        }

        // Belum ada sama sekali → insert baru
        final newData = <String, dynamic>{
          'tanggal_transaksi': item['tgl_transaksi'],
          'kategori_tiket': (item['kategori'] ?? 'reguler').toString(),
          'rit': ritInt,
          'no_pol': item['no_pol'],
          'id_bus': item['id_bus'],
          'id_user': item['id_personil'] ?? 0,
          'id_group': item['id_group'] ?? 0,
          'kode_trayek': item['kode_trayek'],
          'kota_berangkat': item['id_kota_berangkat'],
          'kota_tujuan': item['id_kota_tujuan'],
          'jumlah_tiket': item['jml_naik'] ?? 0,
          'jumlah_tagihan': _safeToDouble(item['pendapatan']) ?? 0,
          'harga_kantor': _safeToDouble(item['harga_kantor']) ?? 0,
          'keterangan': item['keterangan'] ?? '',
          'is_batal': 1,
          'status': 'Y',
          'id_metode_bayar': 1,
          'is_turun': 0,
          'sync_update_pending': 0,
          if (idServer != null) 'id_server': idServer,
        };

        await txn.insert('penjualan_tiket', newData);
        inserted++;
        print('Insert batal: tgl=${item['tgl_transaksi']} '
            '(id_server=$idServer)');
      }
    });

    print('✅ Sync batal selesai: '
        'update=$updated (via_id_server=$viaIdServer, '
        'via_kombinasi=$viaKombinasi), '
        'insert=$inserted, sudah_batal=$sudahBatal, skip=$skipTidakCocok');
  }

  /// Simpan id_server (ID MySQL) setelah push sukses.
  /// Dipakai sync batal untuk mencocokkan baris lokal secara tepat.
  Future<void> setIdServer(int idLokal, int idServer) async {
    final db = await database;
    await db.update(
      'penjualan_tiket',
      {'id_server': idServer},
      where: 'id = ?',
      whereArgs: [idLokal],
    );
  }
}