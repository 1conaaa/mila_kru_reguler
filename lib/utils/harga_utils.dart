/// Util harga tarikan — satu sumber rumus untuk penjualan tiket & operan.
///
/// Aplikasi ini TIDAK memakai `harga_kantor` dari DB (banyak yang 0).
/// Harga yang ditagihkan ke penumpang dihitung dari jarak tempuh:
///
/// ```
/// hargaTarikanPerTiket = jarak (km) × hargaBatas (Rp/km)
/// hargaTarikanPerTiket = pembulatanRibuan(hargaTarikanPerTiket)
/// ```
///
/// `hargaBatas` disimpan di SharedPreferences (key `hargaBatas`, dari
/// `user.harga_batas` saat login).
class HargaUtils {
  HargaUtils._();

  /// Pembulatan ke ribuan terdekat: sisa < 500 → bulat ke bawah,
  /// selebihnya → bulat ke atas.
  static int pembulatanRibuan(double nilai) {
    final int floorValue = nilai.floor(); // hilangkan desimal
    final int sisa = floorValue % 1000; // ambil 3 digit terakhir

    if (sisa < 500) {
      return floorValue - sisa; // bulatkan ke bawah
    }
    return floorValue + (1000 - sisa); // bulatkan ke atas
  }

  /// Harga tarikan per tiket dari jarak & harga batas (Rp/km).
  static int hargaTarikanPerTiket(double jarak, double hargaBatas) {
    if (jarak <= 0 || hargaBatas <= 0) return 0;
    return pembulatanRibuan(jarak * hargaBatas);
  }
}
