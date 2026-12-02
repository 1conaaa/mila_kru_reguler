import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:mila_kru_reguler/database/database_helper.dart';
import 'package:http/http.dart' as http;
import 'package:mila_kru_reguler/services/penjualan_tiket_service.dart';
import 'package:mila_kru_reguler/services/rit_user_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:convert';

class HistroyTransaksi extends StatefulWidget {
  @override
  _HistroyTransaksiState createState() => _HistroyTransaksiState();
}

class _HistroyTransaksiState extends State<HistroyTransaksi>
    with WidgetsBindingObserver {
  DatabaseHelper databaseHelper = DatabaseHelper.instance;
  List<Map<String, dynamic>> listPenjualan = [];
  NumberFormat formatter = NumberFormat.currency(
    locale: 'id_ID',
    symbol: 'Rp',
    decimalDigits: 0,
  );
  bool _isPushingData = false;
  bool _isLoadingSync = false;
  double _pushDataProgress = 0.0;
  String searchQuery = '';
  int _activeRit = 0;

  /// Jendela tampilan daftar transaksi (hari). 2 = hari ini + kemarin,
  /// supaya trip yang melewati tengah malam tetap terlihat.
  int _jumlahHariTampil = 2;

  List<String> kotaTujuanList = [];
  String selectedKotaTujuan = 'SEMUA';

  Map<String, bool> isCheckedPerRute = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // ✅ refresh saat resume
    _getListTransaksi();
    _loadLastTransaksi();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // ✅ Refresh data saat app kembali ke foreground (misal besok harinya)
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _getListTransaksi();
    }
  }

  Future<void> _loadLastTransaksi() async {
    await databaseHelper.initDatabase();
    await _getListTransaksi();
    await databaseHelper.closeDatabase();
  }

  // ============================================
  // SYNC DATA BATAL
  // ============================================
  Future<void> _syncBatal() async {
    if (_isLoadingSync) return;
    if (listPenjualan.isEmpty) {
      await _getListTransaksi();
      if (listPenjualan.isEmpty) {
        _showToast(
            "Tidak ada data bus. Silakan tambahkan data penjualan terlebih dahulu.");
        return;
      }
    }

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('token');

    if (token == null || token.isEmpty) {
      _showToast("Token tidak ditemukan. Silakan login ulang.");
      return;
    }

    final trip = _syncBatalTripContext();
    if (trip == null) {
      _showToast(
          "Data bus tidak ditemukan. Pastikan sudah ada transaksi penjualan.");
      return;
    }

    final noPol = trip['no_pol'].toString();
    final idBus = trip['id_bus'] as int;
    final rit = trip['rit'].toString();

    if (noPol.isEmpty || idBus <= 0 || rit.isEmpty) {
      _showToast("Data bus tidak lengkap (no_pol/id_bus/rit kosong).");
      return;
    }

    final DateTime now = DateTime.now();
    final DateTime awal = now.subtract(const Duration(days: 1)); // 2 hari
    final String awalStr = DateFormat('yyyy-MM-dd').format(awal);
    final String akhirStr = DateFormat('yyyy-MM-dd').format(now);

    // ✅ Konfirmasi
    final bool? confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text("Sync Data Batal"),
        content: Text(
          "Ambil data pembatalan dari server untuk:\n\n"
              "📅 Periode: $awalStr s/d $akhirStr (kemarin & hari ini)\n"
              "🚌 Bus: $noPol\n"
              "🔁 RIT: $rit\n\n"
              "Data batal dari kantor akan ditandai merah di HP.",
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("Batal"),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text("Sync"),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isLoadingSync = true);

    try {
      print('[SYNC BATAL] no_pol=$noPol, id_bus=$idBus, rit=$rit, '
          'periode=$awalStr s/d $akhirStr');

      await PenjualanTiketService.instance.syncBatalData(
        token: token,
        noPol: noPol,
        idBus: idBus,
        rit: rit,
        periodeHari: 2,   // ✅ 2 hari: kemarin + hari ini
      );

      await _getListTransaksi();

      final dataBatal = listPenjualan
          .where((item) => (item['is_batal']?.toString() ?? '0') == '1')
          .toList();

      if (dataBatal.isNotEmpty) {
        _showToast(
            "✅ ${dataBatal.length} data pembatalan ditemukan (warna merah)");
      } else {
        _showToast("ℹ️ Tidak ada data pembatalan dalam 2 hari terakhir");
      }
    } catch (e) {
      print('❌ Error sync: $e');
      _showToast("Gagal sync data: ${e.toString()}");
    } finally {
      setState(() => _isLoadingSync = false);
    }
  }

  void _pushDataPenjualan() async {
    print("=== PUSH DATA PENJUALAN DIMULAI ===");

    setState(() {
      _isPushingData = true;
      _pushDataProgress = 0.0;
    });

    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? token = prefs.getString('token');

    if (token == null || token.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isPushingData = false;
        _pushDataProgress = 0.0;
      });
      _showToast("Token tidak ditemukan. Silakan login ulang.");
      return;
    }

    final List<Map<String, dynamic>> penjualanData;
    try {
      await databaseHelper.initDatabase();
      penjualanData =
      await PenjualanTiketService.instance.getPenjualanForPush();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPushingData = false;
        _pushDataProgress = 0.0;
      });
      _showToast("Gagal membaca data lokal: $e");
      return;
    }

    if (penjualanData.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isPushingData = false;
        _pushDataProgress = 0.0;
      });
      _showToast("ℹ️ Tidak ada data yang perlu dikirim.");
      return;
    }

    final int totalData = penjualanData.length;
    int dataSent = 0;
    int dataInsert = 0;
    int dataUpdate = 0;
    int dataGagal = 0;

    for (var penjualan in penjualanData) {
      final penjualanId = penjualan['id'];
      final int idLokal = penjualanId is int
          ? penjualanId
          : int.tryParse(penjualanId?.toString() ?? '') ?? 0;
      print("\n=== KIRIM DATA ID LOKAL: $idLokal ===");

      String apiUrl = "https://apimila.milaberkah.com/api/penjualantiket";

      var uri = Uri.parse(apiUrl);
      var request = http.MultipartRequest("POST", uri);

      request.headers['Authorization'] = 'Bearer $token';

      request.fields['id'] = idLokal.toString();
      request.fields['tgl_transaksi'] =
          penjualan['tanggal_transaksi']?.toString() ?? '';
      request.fields['kategori'] =
          penjualan['kategori_tiket']?.toString() ?? '';
      request.fields['rit'] = penjualan['rit']?.toString() ?? '';
      request.fields['no_pol'] = penjualan['no_pol']?.toString() ?? '';
      request.fields['id_bus'] = penjualan['id_bus']?.toString() ?? '';
      request.fields['kode_trayek'] =
          penjualan['kode_trayek']?.toString() ?? '';
      request.fields['id_personil'] = penjualan['id_user']?.toString() ?? '';
      request.fields['id_group'] = penjualan['id_group']?.toString() ?? '';
      request.fields['id_kota_berangkat'] =
          penjualan['kota_berangkat']?.toString() ?? '';
      request.fields['id_kota_tujuan'] =
          penjualan['kota_tujuan']?.toString() ?? '';
      request.fields['jml_naik'] =
          penjualan['jumlah_tiket']?.toString() ?? '0';
      request.fields['pendapatan'] =
          penjualan['jumlah_tagihan']?.toString() ?? '0';
      request.fields['harga_kantor'] =
          penjualan['harga_kantor']?.toString() ?? '0';
      request.fields['nama_pelanggan'] =
          penjualan['nama_pembeli']?.toString() ?? '';
      request.fields['no_telepon'] =
          penjualan['no_telepon']?.toString() ?? '';
      request.fields['status'] = penjualan['status']?.toString() ?? '';
      request.fields['keterangan'] =
          penjualan['keterangan']?.toString() ?? '';
      final bool isBatal =
          (penjualan['is_batal']?.toString() ?? '0') == '1';
      request.fields['is_turun'] =
      isBatal ? '0' : (penjualan['is_turun']?.toString() ?? '0');
      request.fields['is_batal'] = isBatal ? '1' : '0';   // ✅ KIRIM is_batal

      String? fotoPathRaw = penjualan['fupload']?.toString();
      String? fileNameRaw = penjualan['file_name']?.toString();

      if (fotoPathRaw != null && fotoPathRaw.trim().isNotEmpty) {
        List<String> paths = fotoPathRaw
            .split(RegExp(r'[,\|]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();

        List<String> names = [];
        if (fileNameRaw != null && fileNameRaw.trim().isNotEmpty) {
          names = fileNameRaw
              .split(RegExp(r'[,\|]'))
              .map((s) => s.trim())
              .toList();
        }

        for (int i = 0; i < paths.length; i++) {
          String path = paths[i];
          File fotoFile = File(path);
          if (fotoFile.existsSync()) {
            String filename = (i < names.length && names[i].isNotEmpty)
                ? names[i]
                : path.split('/').last;
            try {
              request.files.add(await http.MultipartFile.fromPath(
                'file_name[]',
                path,
                filename: filename,
              ));
              print("[DEBUG] Menambahkan file: $path (as $filename)");
            } catch (e) {
              print("[WARNING] Gagal menambahkan file $path : $e");
            }
          } else {
            print("[WARNING] Foto tidak ditemukan di path: $path");
          }
        }
      } else {
        print("[DEBUG] Tidak ada foto untuk ID: $idLokal");
      }

      try {
        print("[DEBUG] Mengirim multipart POST untuk ID: $idLokal ...");
        var streamedResponse = await request.send();
        var response = await http.Response.fromStream(streamedResponse);

        print("[DEBUG] Response code (ID $idLokal): ${response.statusCode}");
        print("[DEBUG] Response body (ID $idLokal): ${response.body}");

        if (response.statusCode == 200 || response.statusCode == 201) {
          String mode = '';
          int? idServer;
          try {
            final dynamic body = jsonDecode(response.body);
            if (body is Map) {
              if (body['mode'] != null) {
                mode = body['mode'].toString();
              }
              final dynamic idRaw = body['id'];
              idServer = idRaw is int
                  ? idRaw
                  : int.tryParse(idRaw?.toString() ?? '');
            }
          } catch (_) {}

          await PenjualanTiketService.instance.markPenjualanPushed(idLokal);

          // ✅ Simpan id_server supaya sync batal bisa cocokkan by id
          if (idServer != null) {
            await PenjualanTiketService.instance
                .setIdServer(idLokal, idServer);
          }

          dataSent++;
          if (mode == 'insert') {
            dataInsert++;
          } else if (mode == 'update') {
            dataUpdate++;
          }

          if (mounted) {
            setState(() {
              _pushDataProgress = dataSent / totalData;
            });
          }
        } else {
          dataGagal++;
          print("[FAILED] Gagal kirim data (ID: $idLokal).");
        }
      } catch (e) {
        dataGagal++;
        print("[ERROR] Exception saat mengirim ID $idLokal: $e");
      }
    }

    if (mounted) {
      try {
        await _getListTransaksi();
      } catch (e) {
        print('❌ Gagal reload data setelah push: $e');
      }
    }

    if (!mounted) return;
    setState(() {
      _isPushingData = false;
      _pushDataProgress = 0.0;
    });

    final String detail = (dataInsert > 0 || dataUpdate > 0)
        ? " (baru: $dataInsert, update: $dataUpdate)"
        : "";
    final String gagalText = dataGagal > 0
        ? ", gagal: $dataGagal, sisa pending: $dataGagal"
        : "";
    final String icon =
    dataSent == totalData ? "✅" : (dataSent == 0 ? "❌" : "⚠️");
    _showToast("$icon $dataSent/$totalData data terkirim$detail$gagalText");

    print("=== PUSH DATA SELESAI ($dataSent/$totalData) ===");
  }

  Future<int> getActiveRit() async {
    final int ritAktif = await RitUserService.instance.getActiveRit();
    print('[RIT] RIT aktif dari service = $ritAktif');
    return ritAktif;
  }

  Future<void> _getListTransaksi() async {
    debugPrint("🔄 Ambil data transaksi");

    final int rit = await getActiveRit();

    if (mounted) {
      _activeRit = rit;
    }

    List<Map<String, dynamic>> penjualanData =
    await PenjualanTiketService.instance.getDataPenjualan();

    final ruteUrutan = await databaseHelper.getRuteTrayekUrutan(rit);

    Map<String, int> urutanKota = {};

    for (var r in ruteUrutan) {
      final namaKota = r['nama_kota']?.toString();
      final noUrut = r['no_urut_kota'] ?? 0;

      if (namaKota != null) {
        urutanKota[namaKota] = noUrut;
      }
    }

    final Set<String> kotaTujuanSet = {};

    for (var e in penjualanData) {
      final isBatal = (e['is_batal']?.toString() ?? '0') == '1';
      if (isBatal) continue;

      final rute = e['rute_kota']?.toString();

      if (rute != null && rute.contains(' - ')) {
        final parts = rute.split(' - ');
        final kotaTujuan = parts.last.trim();
        kotaTujuanSet.add(kotaTujuan);
      }
    }

    List<String> kotaTujuanSorted = kotaTujuanSet.toList();

    kotaTujuanSorted.sort((a, b) {
      final urutA = urutanKota[a] ?? 999;
      final urutB = urutanKota[b] ?? 999;
      return urutA.compareTo(urutB);
    });

    if (!mounted) return;

    setState(() {
      listPenjualan = penjualanData;
      kotaTujuanList = ['SEMUA', ...kotaTujuanSorted];

      // ✅ Reset pilihan kalau tidak ada di list baru (misal setelah ganti hari)
      if (!kotaTujuanList.contains(selectedKotaTujuan)) {
        selectedKotaTujuan = 'SEMUA';
      }
    });

    debugPrint("📍 Kota tujuan unik (tanpa batal): $kotaTujuanList");
    debugPrint("📊 Total data penjualan: ${penjualanData.length}");
  }

  /// ✅ Konteks bus untuk **sync data batal** (butuh no_pol/id_bus/rit saja).
  /// Scope aksi "turun" tidak lagi memakai ini — sekarang by `id` baris.
  Map<String, dynamic>? _syncBatalTripContext() {
    Map<String, dynamic>? fallback;

    for (final item in listPenjualan) {
      if ((item['is_batal']?.toString() ?? '0') == '1') continue;

      final String noPol = item['no_pol']?.toString() ?? '';
      final idBusRaw = item['id_bus'];
      final int? idBus = idBusRaw is int
          ? idBusRaw
          : int.tryParse(idBusRaw?.toString() ?? '');
      final String rit = item['rit']?.toString() ?? '';

      if (noPol.isEmpty || idBus == null || idBus == 0 || rit.isEmpty) {
        continue;
      }

      final ctx = {
        'no_pol': noPol,
        'id_bus': idBus,
        'rit': rit,
      };

      // Prioritaskan baris yang RIT-nya cocok dengan RIT aktif.
      if (_activeRit > 0 && rit == _activeRit.toString()) return ctx;
      fallback ??= ctx;
    }

    return fallback;
  }

  /// Kumpulkan id baris yang perlu ditandai turun (non-batal & belum turun).
  List<int> _idsBelumTurun(List<Map<String, dynamic>> rows) {
    final List<int> ids = [];
    for (final item in rows) {
      if ((item['is_batal']?.toString() ?? '0') == '1') continue;
      if ((item['is_turun'] ?? 0) == 1) continue;

      final idRaw = item['id'];
      final int? id =
          idRaw is int ? idRaw : int.tryParse(idRaw?.toString() ?? '');
      if (id != null) ids.add(id);
    }
    return ids;
  }

  void _showToast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;

    // ✅ Hanya tampilkan baris dalam jendela hari (default: hari ini + kemarin)
    // supaya trip yang melewati tengah malam tetap terlihat & bisa ditandai.
    final String batasTanggal = DateFormat('yyyy-MM-dd').format(
      DateTime.now().subtract(Duration(days: _jumlahHariTampil - 1)),
    );

    final List<Map<String, dynamic>> visiblePenjualan = listPenjualan.where((e) {
      final String tgl = e['tanggal_transaksi']?.toString() ?? '';
      if (tgl.isEmpty) return true;
      final String tglDate = tgl.length >= 10 ? tgl.substring(0, 10) : tgl;
      return tglDate.compareTo(batasTanggal) >= 0;
    }).toList();

    final List<Map<String, dynamic>> filteredPenjualan =
    selectedKotaTujuan == 'SEMUA'
        ? visiblePenjualan
        : visiblePenjualan.where((e) {
      final rute = e['rute_kota']?.toString() ?? '';
      if (!rute.contains(' - ')) return false;
      final kotaTujuan = rute.split(' - ').last.trim();
      return kotaTujuan == selectedKotaTujuan;
    }).toList();

    // ✅ List non-batal (dipakai untuk semua hitungan & status tombol)
    final List<Map<String, dynamic>> nonBatalFiltered = filteredPenjualan
        .where((e) => (e['is_batal']?.toString() ?? '0') != '1')
        .toList();

    // ✅ FIX: list kosong TIDAK dianggap "semua sudah turun"
    final bool allTujuanSudahTurun = selectedKotaTujuan != 'SEMUA' &&
        nonBatalFiltered.isNotEmpty &&
        nonBatalFiltered.every((e) => (e['is_turun'] ?? 0) == 1);

    final num totalPerKotaTujuan = selectedKotaTujuan == 'SEMUA'
        ? 0
        : nonBatalFiltered.fold(
        0, (total, item) => total + (item['jumlah_tiket'] ?? 0));

    // ✅ Grouping per (rute + tanggal) agar trip lewat tengah malam
    // tampil sebagai blok terpisah dan tidak saling menutupi.
    final Map<String, List<Map<String, dynamic>>> groupedByRuteKota = {};

    for (final item in filteredPenjualan) {
      final String ruteKota = item['rute_kota']?.trim() ?? '-';
      final String tglRaw = item['tanggal_transaksi']?.toString() ?? '';
      final String tglDate =
      tglRaw.length >= 10 ? tglRaw.substring(0, 10) : tglRaw;
      final String groupKey = '$ruteKota|$tglDate';

      groupedByRuteKota.putIfAbsent(groupKey, () => []);
      groupedByRuteKota[groupKey]!.add(item);
    }

    final num totalSemuaPenumpang = visiblePenjualan
        .where((item) => (item['is_batal']?.toString() ?? '0') != '1')
        .fold(0, (total, item) => total + (item['jumlah_tiket'] ?? 0));

    final num sisaPenumpang = visiblePenjualan
        .where((e) =>
    (e['is_turun'] ?? 0) == 0 &&
        (e['is_batal']?.toString() ?? '0') != '1')
        .fold(0, (tot, item) => tot + (item['jumlah_tiket'] ?? 0));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Data Penjualan Tiket'),
        automaticallyImplyLeading: false,
        actions: [
          IconButton(
            icon: Icon(
              Icons.sync,
              color: _isLoadingSync ? Colors.grey : Colors.orange,
              size: 28,
            ),
            tooltip: 'Sync Data Batal',
            onPressed: _isLoadingSync ? null : _syncBatal,
          ),
          IconButton(
            icon: const Icon(Icons.cloud_upload,
                color: Colors.green, size: 28),
            tooltip: 'Kirim Data',
            onPressed: _isPushingData ? null : _pushDataPenjualan,
          ),
        ],
      ),
      body: SafeArea(
        child: Stack(
          children: [
            AbsorbPointer(
              absorbing: _isPushingData || _isLoadingSync,
              child: SingleChildScrollView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).padding.bottom + 20,
                ),
                child: Column(
                  children: [
                    // FILTER JENDELA TANGGAL (hari ini / hari ini + kemarin)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      child: Row(
                        children: [
                          const Icon(Icons.date_range,
                              size: 18, color: Colors.blueGrey),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SegmentedButton<int>(
                              segments: const [
                                ButtonSegment(
                                  value: 1,
                                  label: Text('Hari ini'),
                                ),
                                ButtonSegment(
                                  value: 2,
                                  label: Text('Hari ini + kemarin'),
                                ),
                              ],
                              selected: {_jumlahHariTampil},
                              onSelectionChanged: (Set<int> value) {
                                setState(() {
                                  _jumlahHariTampil = value.first;
                                });
                              },
                              style: const ButtonStyle(
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // DROPDOWN FILTER KOTA TUJUAN
                    Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      child: Row(
                        children: [
                          const Icon(Icons.location_on,
                              size: 18, color: Colors.blueGrey),
                          const SizedBox(width: 8),
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              value: selectedKotaTujuan,
                              isDense: true,
                              decoration: InputDecoration(
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                labelText: 'Filter Kota Tujuan',
                              ),
                              items: kotaTujuanList.map((kota) {
                                return DropdownMenuItem(
                                  value: kota,
                                  child: Text(
                                    kota,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              }).toList(),
                              onChanged: (value) {
                                setState(() {
                                  selectedKotaTujuan = value ?? 'SEMUA';
                                });
                              },
                            ),
                          ),
                        ],
                      ),
                    ),

                    // TOTAL PER KOTA TUJUAN
                    if (selectedKotaTujuan != 'SEMUA')
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        margin: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: allTujuanSudahTurun
                              ? Colors.red.withOpacity(0.08)
                              : Colors.green.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: allTujuanSudahTurun
                                ? Colors.red
                                : Colors.green,
                            width: 1.2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.05),
                              blurRadius: 6,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Icon(
                              allTujuanSudahTurun
                                  ? Icons.check_circle
                                  : Icons.warning_amber,
                              color: allTujuanSudahTurun
                                  ? Colors.red
                                  : Colors.green,
                              size: 25,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    "TOTAL PENUMPANG TUJUAN",
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey[700],
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    selectedKotaTujuan,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: allTujuanSudahTurun
                                          ? Colors.red
                                          : Colors.green,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 6),
                              decoration: BoxDecoration(
                                color: allTujuanSudahTurun
                                    ? Colors.redAccent
                                    : Colors.green,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                totalPerKotaTujuan.toString(),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                    if (selectedKotaTujuan != 'SEMUA')
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 250),
                          opacity: allTujuanSudahTurun ? 0.5 : 1,
                          child: ElevatedButton.icon(
                            icon: Icon(
                              allTujuanSudahTurun
                                  ? Icons.lock
                                  : Icons.check_circle_outline,
                            ),
                            label: Text(
                              allTujuanSudahTurun
                                  ? "Semua Penumpang Sudah Turun"
                                  : "Konfirmasi Semua Penumpang Tujuan $selectedKotaTujuan",
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: allTujuanSudahTurun
                                  ? Colors.grey
                                  : Colors.green,
                              foregroundColor: Colors.white,
                              padding:
                              const EdgeInsets.symmetric(vertical: 10),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              elevation: allTujuanSudahTurun ? 0 : 3,
                            ),
                            onPressed:
                            (allTujuanSudahTurun ||
                                nonBatalFiltered.isEmpty)
                                ? null
                                : () async {
                              final bool? confirm =
                              await showDialog<bool>(
                                context: context,
                                builder: (_) => AlertDialog(
                                  title: const Text("Konfirmasi"),
                                  content: Text(
                                    "Semua penumpang tujuan $selectedKotaTujuan "
                                        "akan ditandai sudah turun.\n\n"
                                        "Tindakan ini tidak dapat dibatalkan.",
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () => Navigator.pop(
                                          context, false),
                                      child:
                                      const Text("Batal"),
                                    ),
                                    ElevatedButton(
                                      onPressed: () => Navigator.pop(
                                          context, true),
                                      child: const Text("Iya"),
                                    ),
                                  ],
                                ),
                              );

                              if (confirm == true) {
                                final List<int> ids =
                                _idsBelumTurun(nonBatalFiltered);

                                if (ids.isEmpty) {
                                  _showToast(
                                    "Semua tiket tujuan $selectedKotaTujuan sudah ditandai turun.",
                                  );
                                  return;
                                }

                                final updated = await PenjualanTiketService
                                    .instance
                                    .setIsTurunByIds(ids);

                                if (!mounted) return;
                                if (updated == 0) {
                                  _showToast(
                                    "Data lokal berubah (id tidak ditemukan). Muat ulang daftar lalu coba lagi.",
                                  );
                                  return;
                                }

                                // ✅ Reload dari DB (lebih aman daripada update manual)
                                await _getListTransaksi();
                              }
                            },
                          ),
                        ),
                      ),

                    // LIST DATA PER RUTE
                    ...groupedByRuteKota.entries.map((entry) {
                      final String groupLabel = entry.key;
                      final List<String> labelParts = groupLabel.split('|');
                      final String ruteKota = labelParts.first;
                      final String tglGroup =
                          labelParts.length > 1 ? labelParts[1] : '';
                      final List<Map<String, dynamic>> penjualanPerRute =
                          entry.value;

                      final List<Map<String, dynamic>> nonBatalRute =
                      penjualanPerRute
                          .where((pj) =>
                      (pj['is_batal']?.toString() ?? '0') != '1')
                          .toList();

                      final num subtotalJumlahTiket = nonBatalRute.fold(
                          0,
                              (total, pj) =>
                          total + (pj['jumlah_tiket'] ?? 0));

                      // ✅ FIX: list kosong TIDAK dianggap "semua sudah turun"
                      final bool allSudahTurun = nonBatalRute.isNotEmpty &&
                          nonBatalRute.every(
                                  (item) => (item['is_turun'] ?? 0) == 1);

                      final bool hasBatalInRute = penjualanPerRute.any(
                            (item) =>
                        (item['is_batal']?.toString() ?? '0') == '1',
                      );

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            margin: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 2),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: hasBatalInRute
                                  ? Colors.red.shade50
                                  : Colors.grey.shade100,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: hasBatalInRute
                                    ? Colors.red.shade300
                                    : Colors.grey.shade300,
                                width: 1,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment:
                              MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    tglGroup.isEmpty
                                        ? ruteKota
                                        : '$ruteKota  •  $tglGroup',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: hasBatalInRute
                                          ? Colors.red
                                          : null,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),

                          Container(
                            margin:
                            const EdgeInsets.symmetric(horizontal: 4),
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              physics:
                              const AlwaysScrollableScrollPhysics(),
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minWidth: screenWidth - 24,
                                ),
                                child: DataTable(
                                  columnSpacing: 16,
                                  headingRowColor:
                                  MaterialStateProperty.all(
                                    hasBatalInRute
                                        ? Colors.red.shade100
                                        : Colors.grey.shade200,
                                  ),
                                  columns: const [
                                    DataColumn(
                                      label: SizedBox(
                                        width: 50,
                                        child: Text('Jml',
                                            style: TextStyle(
                                                fontWeight:
                                                FontWeight.bold)),
                                      ),
                                    ),
                                    DataColumn(
                                      label: SizedBox(
                                        width: 200,
                                        child: Text('Rute',
                                            style: TextStyle(
                                                fontWeight:
                                                FontWeight.bold)),
                                      ),
                                    ),
                                    DataColumn(
                                      label: SizedBox(
                                        width: 150,
                                        child: Text('Nominal',
                                            style: TextStyle(
                                                fontWeight:
                                                FontWeight.bold)),
                                      ),
                                    ),
                                    DataColumn(
                                      label: SizedBox(
                                        width: 80,
                                        child: Text('Status',
                                            style: TextStyle(
                                                fontWeight:
                                                FontWeight.bold)),
                                      ),
                                    ),
                                  ],
                                  rows: penjualanPerRute.map((item) {
                                    final bool isBatal =
                                        (item['is_batal']?.toString() ??
                                            '0') ==
                                            '1';
                                    final bool isTurun =
                                        (item['is_turun'] ?? 0) == 1;
                                    final String statusKirim =
                                        item['status']?.toString() ?? 'N';
                                    final int syncPending = int.tryParse(
                                      item['sync_update_pending']
                                          ?.toString() ??
                                          '0',
                                    ) ??
                                        0;
                                    final bool perluKirim =
                                        syncPending == 1;

                                    return DataRow(
                                      color: MaterialStateProperty.all(
                                        isBatal
                                            ? Colors.red.shade50
                                            : (isTurun
                                            ? Colors.green.shade50
                                            : null),
                                      ),
                                      cells: [
                                        DataCell(
                                          Container(
                                            width: 50,
                                            child: Text(
                                              item['jumlah_tiket']
                                                  .toString(),
                                              style: TextStyle(
                                                fontWeight: isBatal
                                                    ? FontWeight.bold
                                                    : FontWeight.normal,
                                                color: isBatal
                                                    ? Colors.red
                                                    : null,
                                              ),
                                              textAlign: TextAlign.center,
                                            ),
                                          ),
                                        ),
                                        DataCell(
                                          Container(
                                            width: 200,
                                            child: Text(
                                              item['rute_kota']
                                                  ?.toString() ??
                                                  '-',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: isBatal
                                                    ? FontWeight.bold
                                                    : FontWeight.normal,
                                                color: isBatal
                                                    ? Colors.red
                                                    : null,
                                                decoration: isBatal
                                                    ? TextDecoration
                                                    .lineThrough
                                                    : null,
                                              ),
                                              overflow:
                                              TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                        DataCell(
                                          Container(
                                            width: 150,
                                            child: Text(
                                              formatter.format(
                                                  item['jumlah_tagihan'] ??
                                                      0),
                                              style: TextStyle(
                                                fontWeight: isBatal
                                                    ? FontWeight.bold
                                                    : FontWeight.normal,
                                                color: isBatal
                                                    ? Colors.red
                                                    : null,
                                                decoration: isBatal
                                                    ? TextDecoration
                                                    .lineThrough
                                                    : null,
                                              ),
                                              overflow:
                                              TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ),
                                        DataCell(
                                          Container(
                                            width: 80,
                                            child: Center(
                                              child: Container(
                                                padding:
                                                const EdgeInsets
                                                    .symmetric(
                                                    horizontal: 6,
                                                    vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: isBatal
                                                      ? Colors
                                                      .red.shade100
                                                      : (perluKirim
                                                      ? Colors.orange
                                                      .shade100
                                                      : (statusKirim ==
                                                      'Y'
                                                      ? Colors.green
                                                      .shade100
                                                      : Colors.orange
                                                      .shade100)),
                                                  borderRadius:
                                                  BorderRadius.circular(
                                                      8),
                                                ),
                                                child: Text(
                                                  isBatal
                                                      ? "BATAL"
                                                      : (perluKirim
                                                      ? "PERLU KIRIM"
                                                      : statusKirim),
                                                  textAlign:
                                                  TextAlign.center,
                                                  style: TextStyle(
                                                    fontSize: perluKirim
                                                        ? 8
                                                        : 10,
                                                    fontWeight:
                                                    FontWeight.bold,
                                                    color: isBatal
                                                        ? Colors.red
                                                        : (perluKirim
                                                        ? Colors
                                                        .deepOrange
                                                        : (statusKirim ==
                                                        'Y'
                                                        ? Colors
                                                        .green
                                                        : Colors
                                                        .orange)),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  }).toList(),
                                ),
                              ),
                            ),
                          ),

                          const Divider(),

                          // ACTION + SUBTOTAL
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 4),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                GestureDetector(
                                  onTap: (allSudahTurun ||
                                      nonBatalRute.isEmpty)
                                      ? null
                                      : () async {
                                    final bool? confirm =
                                    await showDialog<bool>(
                                      context: context,
                                      builder: (_) => AlertDialog(
                                        title:
                                        const Text("Konfirmasi"),
                                        content: const Text(
                                          "Apakah kamu yakin semua penumpang di rute ini sudah turun?",
                                        ),
                                        actions: [
                                          TextButton(
                                            onPressed: () =>
                                                Navigator.pop(
                                                    context, false),
                                            child:
                                            const Text("Batal"),
                                          ),
                                          ElevatedButton(
                                            onPressed: () =>
                                                Navigator.pop(
                                                    context, true),
                                            child: const Text("Iya"),
                                          ),
                                        ],
                                      ),
                                    );

                                    if (confirm == true) {
                                      final List<int> ids =
                                      _idsBelumTurun(nonBatalRute);

                                      if (ids.isEmpty) {
                                        _showToast(
                                          "Semua tiket pada rute ini sudah ditandai turun.",
                                        );
                                        return;
                                      }

                                      final updated =
                                      await PenjualanTiketService
                                          .instance
                                          .setIsTurunByIds(ids);

                                      if (!mounted) return;
                                      if (updated == 0) {
                                        _showToast(
                                          "Data lokal berubah (id tidak ditemukan). Muat ulang daftar lalu coba lagi.",
                                        );
                                        return;
                                      }

                                      // ✅ Reload dari DB
                                      await _getListTransaksi();
                                    }
                                  },
                                  child: Opacity(
                                    opacity: (allSudahTurun ||
                                        nonBatalRute.isEmpty)
                                        ? 0.4
                                        : 1,
                                    child: Container(
                                      padding: const EdgeInsets.all(4),
                                      decoration: BoxDecoration(
                                        color: allSudahTurun
                                            ? Colors.red
                                            .withOpacity(0.2)
                                            : Colors.green
                                            .withOpacity(0.2),
                                        borderRadius:
                                        BorderRadius.circular(6),
                                        border: Border.all(
                                          color: allSudahTurun
                                              ? Colors.red
                                              : Colors.green,
                                        ),
                                      ),
                                      child: Icon(
                                        allSudahTurun
                                            ? Icons.close
                                            : Icons.check,
                                        size: 16,
                                        color: allSudahTurun
                                            ? Colors.red
                                            : Colors.green,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                    "Jml. Penumpang: $subtotalJumlahTiket"),
                                const SizedBox(width: 16),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      );
                    }).toList(),

                    const SizedBox(height: 20),

                    _buildTotalBox(
                      title: "TOTAL SEMUA PENUMPANG",
                      value: totalSemuaPenumpang,
                      color: Colors.blue,
                    ),

                    _buildTotalBox(
                      title: "SISA PENUMPANG",
                      value: sisaPenumpang,
                      color: Colors.orange,
                    ),

                    const SizedBox(height: 25),
                  ],
                ),
              ),
            ),

            if (_isPushingData)
              Container(
                color: Colors.grey.withOpacity(0.5),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(value: _pushDataProgress),
                      const SizedBox(height: 12),
                      Text(
                        'Mengirim data... ${(_pushDataProgress * 100).toStringAsFixed(0)}%',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),

            if (_isLoadingSync)
              Container(
                color: Colors.grey.withOpacity(0.5),
                child: const Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      CircularProgressIndicator(color: Colors.orange),
                      SizedBox(height: 12),
                      Text(
                        'Sync data pembatalan...',
                        style: TextStyle(color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTotalBox({
    required String title,
    required num value,
    required Color color,
  }) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          Text(
            value.toString(),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}