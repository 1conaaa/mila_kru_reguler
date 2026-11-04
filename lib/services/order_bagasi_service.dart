import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../database/database_helper.dart';

/// APP-BAGASI-03 — sinkronisasi pembatalan bagasi dari web/admin.
///
/// Mobile TIDAK boleh membatalkan bagasi; hanya menerima hasil pembatalan
/// lewat endpoint `GET /api/tampilorderbagasibatal` lalu menandai baris lokal
/// (`t_order_bagasi.is_batal = 1`).
class OrderBagasiService {
  static final OrderBagasiService instance = OrderBagasiService._internal();
  OrderBagasiService._internal();

  static const String _baseUrl = 'https://apimila.milaberkah.com/api';

  /// Ambil daftar bagasi batal dari backend dan cocokkan per `id_order`.
  ///
  /// [periodeAwal] default hari ini; [periodeAkhir] default hari ini.
  /// Return `{'totalData': jumlah dari backend, 'updatedCount': baris lokal
  /// yang berubah}`.
  Future<Map<String, int>> syncBatalBagasiData({
    required String token,
    required String noPol,
    required int idBus,
    required String rit,
    String? periodeAwal,
    String? periodeAkhir,
  }) async {
    final String today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final String awal =
        (periodeAwal == null || periodeAwal.isEmpty) ? today : periodeAwal;
    final String akhir =
        (periodeAkhir == null || periodeAkhir.isEmpty) ? today : periodeAkhir;

    final Uri url = Uri.parse(
      '$_baseUrl/tampilorderbagasibatal'
      '?periode_awal=$awal'
      '&periode_akhir=$akhir'
      '&no_pol=${Uri.encodeComponent(noPol)}'
      '&id_bus=$idBus'
      '&rit=$rit',
    );

    print('📡 [SYNC BATAL BAGASI] URL: $url');

    final http.Response response;
    try {
      response = await http
          .get(
            url,
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      throw Exception(
        'Koneksi ke server timeout. Periksa sinyal internet lalu coba lagi.',
      );
    } catch (e) {
      throw Exception(
        'Tidak bisa terhubung ke server: '
        '${e.toString().replaceFirst('Exception: ', '')}',
      );
    }

    print('📡 [SYNC BATAL BAGASI] Status: ${response.statusCode}');

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw Exception(
        'Sesi login kedaluwarsa (${response.statusCode}). '
        'Silakan logout lalu login ulang.',
      );
    }
    if (response.statusCode == 404) {
      throw Exception(
        'Endpoint sync pembatalan bagasi belum tersedia (404). '
        'Hubungi admin/backend.',
      );
    }
    if (response.statusCode != 200) {
      // Tampilkan potongan pesan server supaya penyebabnya langsung kelihatan
      // (mis. halaman error Laravel/Lumen "Target class ... does not exist").
      final String detail = _ringkasPesanError(response.body);
      print('❌ [SYNC BATAL BAGASI] Body: $detail');
      throw Exception(
        'Gagal mengambil data pembatalan bagasi (${response.statusCode})'
        '${detail.isEmpty ? '' : ': $detail'}',
      );
    }

    final dynamic decoded = json.decode(response.body);
    final List<dynamic> data;
    if (decoded is List) {
      data = decoded;
    } else if (decoded is Map<String, dynamic> && decoded['data'] is List) {
      data = decoded['data'] as List<dynamic>;
    } else {
      data = <dynamic>[];
    }

    print('✅ Mendapatkan ${data.length} data batal bagasi dari backend');

    int updatedCount = 0;
    for (final dynamic raw in data) {
      if (raw is! Map) continue;

      final String idOrder = raw['id_order']?.toString() ?? '';
      if (idOrder.isEmpty) continue;

      // Endpoint khusus batal; bila field is_batal tidak dikirim, anggap batal.
      final bool isBatal = !raw.containsKey('is_batal') ||
          raw['is_batal'] == 1 ||
          raw['is_batal'] == '1';
      if (!isBatal) continue;

      String? alasan = raw['alasan_batal']?.toString();
      if (alasan != null && alasan.trim().isEmpty) alasan = null;

      String? tglBatal = raw['tgl_batal']?.toString();
      if (tglBatal != null && tglBatal.isNotEmpty) {
        tglBatal = tglBatal.replaceFirst('T', ' ');
        if (tglBatal.length > 19) tglBatal = tglBatal.substring(0, 19);
      } else {
        tglBatal = null;
      }

      final int changed =
          await DatabaseHelper.instance.updateTransaksiBagasiBatal(
        idOrder,
        alasanBatal: alasan,
        tglBatal: tglBatal,
      );
      updatedCount += changed;
    }

    print('✅ $updatedCount baris bagasi lokal ditandai BATAL');

    return {
      'totalData': data.length,
      'updatedCount': updatedCount,
    };
  }

  /// Ambil inti pesan error dari body HTML/JSON agar bisa ditampilkan di toast.
  String _ringkasPesanError(String body) {
    if (body.trim().isEmpty) return '';

    // Halaman debug Laravel/Lumen: ambil judulnya.
    final RegExpMatch? judul =
        RegExp(r'<title>(.*?)</title>', dotAll: true).firstMatch(body);
    String teks = judul?.group(1) ?? body;

    // Buang tag HTML & rapikan spasi.
    teks = teks
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    const int maksimal = 200;
    if (teks.length > maksimal) {
      teks = '${teks.substring(0, maksimal)}...';
    }
    return teks;
  }
}
