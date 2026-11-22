import 'package:flutter/cupertino.dart';
import 'package:intl/intl.dart';
import 'package:mila_kru_reguler/models/setoranKru_model.dart';
import 'package:mila_kru_reguler/models/tag_transaksi.dart';
import 'package:mila_kru_reguler/models/premi_harian_kru_model.dart';
import 'package:mila_kru_reguler/models/premi_posisi_kru_model.dart';

class SaveRekapUtils {
  static SetoranKru createSetoran({
    required String tglTransaksi,
    required double kmPulang,
    required String rit,
    required String? noPol,
    required int idBus,
    required String? kodeTrayek,
    required int idPersonil,
    required int idGroup,
    required int jumlah,
    required String idTransaksi,
    required String? coa,
    required double nilai,
    required int idTagTransaksi,
    required String? keterangan,
    required String? fupload,
    required String? fileName,
    String statusJalan = 'JALAN',
  }) {
    return SetoranKru(
      tglTransaksi: tglTransaksi,
      kmPulang: kmPulang,
      rit: rit,
      noPol: noPol ?? '',
      idBus: idBus,
      kodeTrayek: kodeTrayek ?? '',
      idPersonil: idPersonil,
      idGroup: idGroup,
      jumlah: jumlah,
      idTransaksi: idTransaksi,
      coa: coa,
      nilai: nilai,
      idTagTransaksi: idTagTransaksi,
      status: 'N',
      statusJalan: statusJalan,
      keterangan: keterangan,
      fupload: fupload,
      fileName: fileName,
      updatedAt: tglTransaksi,
      createdAt: tglTransaksi,
    );
  }

  static List<SetoranKru> collectIncomeSetoran({
    required List<TagTransaksi> tagPendapatan,
    required Map<int, TextEditingController> controllers,
    required Map<int, TextEditingController> jumlahControllers,
    required String formattedDate,
    required double kmPulang,
    required String ritValue,
    required String? noPol,
    required int idBus,
    required String? kodeTrayek,
    required int idUser,
    required int idGroup,
    required String idTransaksi,
    required String coaPendapatan,
    String statusJalan = 'JALAN',
  }) {
    List<SetoranKru> setoranList = [];

    for (var tag in tagPendapatan) {
      final valueText = controllers[tag.id]?.text ?? '0';
      final jumlahText = jumlahControllers[tag.id]?.text ?? '0';

      final cleanValue = valueText.replaceAll('.', '').replaceAll(',00', '');
      final nilai = double.tryParse(cleanValue) ?? 0;
      final jumlah = int.tryParse(jumlahText.replaceAll('.', '')) ?? 0;

      if (nilai > 0 || jumlah > 0) {
        print('--- Pendapatan ---');
        print('COA: $coaPendapatan');
        print('Tag ID: ${tag.id}, Nama Tag: ${tag.nama}');
        print('Nilai: $nilai, Jumlah: $jumlah');

        final setoran = createSetoran(
          tglTransaksi: formattedDate,
          kmPulang: kmPulang,
          rit: ritValue,
          noPol: noPol,
          idBus: idBus,
          kodeTrayek: kodeTrayek,
          idPersonil: idUser,
          idGroup: idGroup,
          jumlah: jumlah,
          idTransaksi: idTransaksi,
          coa: coaPendapatan,
          nilai: nilai,
          idTagTransaksi: tag.id,
          keterangan: null,
          fupload: null,
          fileName: null,
          statusJalan: statusJalan,
        );

        setoranList.add(setoran);
        print('✅ Ditambahkan: ${tag.nama}');
      }
    }

    return setoranList;
  }

  static List<SetoranKru> collectExpenseSetoran({
    required List<TagTransaksi> tagPengeluaran,
    required Map<int, TextEditingController> controllers,
    required Map<int, TextEditingController> literSolarControllers,
    required Map<int, String> uploadedImages,
    required String formattedDate,
    required double kmPulang,
    required String ritValue,
    required String? noPol,
    required int idBus,
    required String? kodeTrayek,
    required int idUser,
    required int idGroup,
    required String idTransaksi,
    required String coaPengeluaran,
    required double tolAdjustment, // ✅ BARU
    String statusJalan = 'JALAN',
  }) {
    List<SetoranKru> setoranList = [];

    for (var tag in tagPengeluaran) {
      double nilai = 0;
      int jumlah = 1;
      String? keterangan;

      final fotoPath = uploadedImages[tag.id];
      final fotoName = fotoPath != null ? fotoPath.split('/').last : null;

      // =========================
      // TAG 16 → SOLAR
      // =========================
      if (tag.id == 16) {
        final nominalText = controllers[tag.id]?.text ?? '0';
        nilai = double.tryParse(
          nominalText.replaceAll('.', '').replaceAll(',00', ''),
        ) ?? 0;

        final literText = literSolarControllers[tag.id]?.text ?? '0';
        jumlah = double.tryParse(literText)?.toInt() ?? 1;

        keterangan = jumlah > 0 ? 'Solar: $jumlah liter' : null;
      }

      // =========================
      // TAG 15 → TOL
      // KIRIM: pakai nilai yang benar-benar diketik kru di form.
      // JALAN: tetap pakai hasil kalkulasi otomatis/perpal.
      // =========================
      else if (tag.id == 15) {
        jumlah = 1;
        if (statusJalan == 'KIRIM') {
          final manualText = controllers[tag.id]?.text ?? '0';
          nilai = double.tryParse(
            manualText.replaceAll('.', '').replaceAll(',00', ''),
          ) ?? 0;
          keterangan = 'Tol Manual (KIRIM)';
        } else {
          nilai = tolAdjustment;
          keterangan = 'Tol Adjustment (Auto)';
        }
      }

      // =========================
      // TAG LAIN
      // =========================
      else {
        final valueText = controllers[tag.id]?.text ?? '0';
        nilai = double.tryParse(
          valueText.replaceAll('.', '').replaceAll(',00', ''),
        ) ?? 0;
      }

      // =========================
      // SIMPAN (ID 15 DIPAKSA MASUK)
      // =========================
      if (nilai > 0 || tag.id == 15) {
        setoranList.add(
          createSetoran(
            tglTransaksi: formattedDate,
            kmPulang: kmPulang,
            rit: ritValue,
            noPol: noPol,
            idBus: idBus,
            kodeTrayek: kodeTrayek,
            idPersonil: idUser,
            idGroup: idGroup,
            jumlah: jumlah,
            idTransaksi: idTransaksi,
            coa: coaPengeluaran,
            nilai: nilai,
            idTagTransaksi: tag.id,
            keterangan: keterangan,
            fupload: fotoPath,
            fileName: fotoName,
            statusJalan: statusJalan,
          ),
        );

        print('✅ DISIMPAN TAG ${tag.id}: Rp$nilai');
      }
    }

    /// KIRIM: tol manual wajib ikut terkirim walau tag 15 tidak ada di
    /// daftar tag pengeluaran user (kasus trayek yang sebelumnya disembunyikan).
    if (statusJalan == 'KIRIM' &&
        !setoranList.any((s) => s.idTagTransaksi == 15)) {
      final manualText = controllers[15]?.text ?? '0';
      final nilaiManual =
          double.tryParse(manualText.replaceAll('.', '').replaceAll(',00', '')) ??
              0;
      setoranList.add(
        createSetoran(
          tglTransaksi: formattedDate,
          kmPulang: kmPulang,
          rit: ritValue,
          noPol: noPol,
          idBus: idBus,
          kodeTrayek: kodeTrayek,
          idPersonil: idUser,
          idGroup: idGroup,
          jumlah: 1,
          idTransaksi: idTransaksi,
          coa: coaPengeluaran,
          nilai: nilaiManual,
          idTagTransaksi: 15,
          keterangan: 'Tol Manual (KIRIM)',
          fupload: uploadedImages[15],
          fileName: uploadedImages[15]?.split('/').last,
          statusJalan: statusJalan,
        ),
      );
    }

    return setoranList;
  }


  static Future<List<PremiHarianKru>> calculateDailyPremi({
    required List<Map<String, dynamic>> kruBisList,
    required List<PremiPosisiKru> premiList,
    required String kodeTrayek,
    required String idTransaksi,
    required double pendapatanBersih,
    required double nominalPremiKru,
    required Function(String) normalizePositionName,
  }) async {
    List<PremiHarianKru> premiHarianList = [];

    for (var kru in kruBisList) {
      final int idPersonil = kru['id_personil'];
      final int idGroup = kru['id_group'];
      final String namaLengkap = kru['nama_lengkap'];
      final String groupName = kru['group_name'];

      print('🔍 Proses kru: $namaLengkap ($groupName)');

      try {
        final normalizedGroupName = normalizePositionName(groupName);
        final premiKru = premiList.firstWhere(
              (premi) {
            final premiName = (premi.namaPremi ?? '').toLowerCase().trim();
            return premiName == normalizedGroupName;
          },
        );

        print('   ✅ Premi ditemukan: ${premiKru.namaPremi} - ${premiKru.persenPremi}');

        final String persenPremiStr = (premiKru.persenPremi ?? '0').toString();
        final double persenPremi = double.tryParse(persenPremiStr.replaceAll('%', '').replaceAll(' ', '')) ?? 0.0;
        final double nominalPremiHarian = (pendapatanBersih * persenPremi) / 100;

        if (nominalPremiHarian > 0) {
          final premiHarian = PremiHarianKru(
            idTransaksi: int.tryParse(idTransaksi.replaceAll('BUS.', '')) ?? 0,
            kodeTrayek: kodeTrayek,
            idJenisPremi: 1,
            idUser: idPersonil,
            idGroup: idGroup,
            persenPremiDisetor: persenPremi,
            nominalPremiDisetor: nominalPremiHarian,
            tanggalSimpan: DateFormat('yyyy-MM-dd HH:mm:ss').format(DateTime.now()),
            status: 'N',
          );

          premiHarianList.add(premiHarian);
          print('   ✅ Premi harian disiapkan untuk $namaLengkap: Rp$nominalPremiHarian');
        }
      } catch (e) {
        print('   ⚠️ Premi tidak ditemukan untuk "$groupName"');
      }
    }

    return premiHarianList;
  }
}