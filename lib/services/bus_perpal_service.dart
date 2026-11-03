import 'package:sqflite/sqflite.dart';
import '../database/database_helper.dart';

class BusPerpalService {
  static final BusPerpalService instance = BusPerpalService._internal();
  BusPerpalService._internal();

  Future<void> insertBusPerpal({
    required int idBus,
    required String noPol,
    required int rit,
    required String kodeTrayek,
    required DateTime tglPerpal,
    required String lokasiPerpal,
    required String kategori,
    required String keterangan,
    required String status,
    int? idKotaPerpal,
    String? namaKotaPerpal,
  }) async {
    final Database db = await DatabaseHelper.instance.database;

    await db.insert(
      't_bus_perpal',
      {
        'id_bus': idBus,
        'no_pol': noPol,
        'rit': rit,
        'kode_trayek': kodeTrayek,
        'tgl_perpal': tglPerpal.toIso8601String(),
        'lokasi_perpal': lokasiPerpal,
        'kategori': kategori,
        'keterangan': keterangan,
        'status': status,
        'id_kota_perpal': idKotaPerpal,
        'nama_kota_perpal': namaKotaPerpal,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    print('[BUS PERPAL] Data berhasil disimpan');

    // DEBUG: tampilkan isi tabel
    final List<Map<String, dynamic>> result =
    await db.query('t_bus_perpal');

    print('[BUS PERPAL] Isi seluruh tabel t_bus_perpal:');
    for (var row in result) {
      print(row);
    }
  }

  Future<Map<String, dynamic>?> getBusPerpal() async {
    final db = await DatabaseHelper.instance.database;

    final result = await db.query(
      't_bus_perpal',
      orderBy: 'id DESC',
      limit: 1,
    );

    if (result.isNotEmpty) {
      return result.first;
    }

    return null;
  }

  Future<bool> hasPerpal() async {
    final db = await DatabaseHelper.instance.database;

    final result = await db.query(
      't_bus_perpal',
      limit: 1,
    );

    print("ISI t_bus_perpal: $result");

    return result.isNotEmpty;
  }

  /// Ambil data perpal HARI INI (opsional difilter per bus).
  /// Dipakai untuk menghitung Operan otomatis di Rekap Transaksi.
  Future<Map<String, dynamic>?> getPerpalHariIni({
    String? noPol,
    int? idBus,
  }) async {
    final db = await DatabaseHelper.instance.database;

    final String today = _formatDate(DateTime.now());
    final List<String> where = ["tgl_perpal LIKE ?"];
    final List<dynamic> args = ['$today%'];

    if (noPol != null && noPol.isNotEmpty) {
      where.add('no_pol = ?');
      args.add(noPol);
    }
    if (idBus != null) {
      where.add('id_bus = ?');
      args.add(idBus);
    }

    final result = await db.query(
      't_bus_perpal',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'id DESC',
      limit: 1,
    );

    if (result.isNotEmpty) {
      return result.first;
    }

    return null;
  }

  String _formatDate(DateTime date) {
    final String month = date.month.toString().padLeft(2, '0');
    final String day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  Future<void> clearAll() async {
    final Database db = await DatabaseHelper.instance.database;

    await db.delete('t_bus_perpal');

    print('[BUS PERPAL] Semua data berhasil dihapus');
  }
}