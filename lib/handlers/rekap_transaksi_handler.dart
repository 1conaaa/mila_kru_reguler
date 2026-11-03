import 'package:shared_preferences/shared_preferences.dart';
import 'package:mila_kru_reguler/database/database_helper.dart';
import 'package:mila_kru_reguler/services/penjualan_tiket_service.dart';
import 'package:mila_kru_reguler/services/bus_perpal_service.dart';
import 'package:mila_kru_reguler/utils/operan_calculator.dart';

class RekapTransaksiHandler {
  final DatabaseHelper _databaseHelper = DatabaseHelper.instance;
  final PenjualanTiketService _penjualanService = PenjualanTiketService.instance;
  final BusPerpalService _busPerpalService = BusPerpalService.instance;

  Future<Map<String, dynamic>> loadLastRekapData(String? kelasBus) async {
    await _databaseHelper.initDatabase();

    final hasilReguler = await _penjualanService.getSumJumlahTagihanReguler(kelasBus);
    final hasilOperan = await _penjualanService.getSumJumlahTagihanOperan(kelasBus);
    final hasilNonReguler = await _penjualanService.getSumJumlahTagihanNonReguler(kelasBus);
    final hasilBagasi = await _databaseHelper.getSumJumlahPendapatanBagasi(kelasBus);
    final operanAuto = await _loadOperanAuto();

    return {
      'reguler': {
        'totalPendapatanReguler': (hasilReguler['totalPendapatanReguler'] ?? 0).toDouble(),
        'jumlahTiketReguler': (hasilReguler['jumlahTiketReguler'] ?? 0).toInt(),
      },
      'operan': {
        'totalPendapatanOperan': (hasilOperan['totalPendapatanOperan'] ?? 0).toDouble(),
        'jumlahTiketOperan': (hasilOperan['jumlahTiketOperan'] ?? 0).toInt(),
      },
      // APP-OPERAN-02: nilai operan (tag 33) dihitung otomatis dari perpal hari ini.
      'operanAuto': operanAuto,
      'nonReguler': {
        'totalPendapatanNonReguler': (hasilNonReguler['totalPendapatanNonReguler'] ?? 0).toDouble(),
        'jumlahTiketOnLine': (hasilNonReguler['jumlahTiketOnLine'] ?? 0).toInt(),
      },
      'feeOTA': {
        'redbus': (hasilNonReguler['totalFeeRedBus'] ?? 0).toDouble(),
        'traveloka': (hasilNonReguler['totalFeeTraveloka'] ?? 0).toDouble(),
        'sysconix': (hasilNonReguler['totalFeeSysconix'] ?? 0).toDouble(),
      },
      'bagasi': {
        'totalPendapatanBagasi': (hasilBagasi['totalPendapatanBagasi'] ?? 0).toDouble(),
        'jumlahBarangBagasi': (hasilBagasi['jumlahBarangBagasi'] ?? 0).toInt(),
      },
    };
  }

  /// Hitung operan otomatis bila hari ini ada Lapor Perpal dengan kota oper.
  /// Bila tidak ada perpal → hasil kosong, kolom Operan tetap manual.
  Future<Map<String, dynamic>> _loadOperanAuto() async {
    final Map<String, dynamic> hasilKosong = {
      'hasPerpal': false,
      'idKotaPerpal': null,
      'namaKotaPerpal': null,
      'totalOperan': 0.0,
      'jumlahTiketOperan': 0,
      'detail': <Map<String, dynamic>>[],
    };

    try {
      final prefs = await SharedPreferences.getInstance();
      final String? noPol = prefs.getString('noPol');
      final int? idBus = prefs.getInt('idBus');

      final Map<String, dynamic>? perpal =
          await _busPerpalService.getPerpalHariIni(
        noPol: noPol,
        idBus: idBus,
      );

      if (perpal == null) {
        print('[OPERAN AUTO] Tidak ada perpal hari ini → operan manual');
        return hasilKosong;
      }

      final int? idKotaPerpal =
          int.tryParse((perpal['id_kota_perpal'] ?? '').toString());
      final int rit = int.tryParse((perpal['rit'] ?? '1').toString()) ?? 1;

      if (idKotaPerpal == null || idKotaPerpal <= 0) {
        print('[OPERAN AUTO] Perpal hari ini belum punya kota oper → manual');
        return {
          ...hasilKosong,
          'hasPerpal': true,
          'namaKotaPerpal': perpal['nama_kota_perpal'],
        };
      }

      final OperanAutoResult result = await OperanCalculator.instance
          .hitungDetailOperan(
        rit: rit,
        idKotaPerpal: idKotaPerpal,
        kodeTrayek: perpal['kode_trayek']?.toString(),
      );

      return {
        'hasPerpal': true,
        'idKotaPerpal': idKotaPerpal,
        'namaKotaPerpal': perpal['nama_kota_perpal']?.toString(),
        'totalOperan': result.totalOperan,
        'jumlahTiketOperan': result.jumlahTiketOperan,
        'detail': result.detail
            .map(
              (d) => {
                'id_kota_tujuan': d.idKotaTujuan,
                'nama_kota_tujuan': d.namaKotaTujuan,
                'harga_segmen': d.hargaSegmen,
                'jumlah_tiket': d.jumlahTiket,
                'subtotal': d.subtotal,
              },
            )
            .toList(),
      };
    } catch (e) {
      print('[OPERAN AUTO] Gagal memuat operan otomatis: $e');
      return hasilKosong;
    }
  }

  Future<String?> getLastRitValue() async {
    final List<String> ritList = await _penjualanService.getRitFromPenjualanTiket();
    return await _penjualanService.getLastRitFromPenjualanTiket();
  }

  Future<List<Map<String, dynamic>>> checkUnsentTransactions() async {
    return await _penjualanService.getPenjualanByStatus('N');
  }

  Future<List<Map<String, dynamic>>> getKruBisData() async {
    return await _databaseHelper.getKruBis();
  }

  Future<bool> isTableExists(String tableName) async {
    final database = await _databaseHelper.database;
    List<Map<String, dynamic>> result = await database.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='$tableName'"
    );
    return result.isNotEmpty;
  }
}