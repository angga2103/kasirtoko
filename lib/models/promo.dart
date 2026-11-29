/// Model aturan promo/diskon toko yang dikelola oleh Admin.
/// Mendukung diskon persentase, potongan nominal, dan Beli X Gratis Y,
/// baik per transaksi, per produk, maupun per kategori dengan jadwal jam & kuota.
class PromoModel {
  final int? id;
  final String promoCode;
  final String name;
  final String promoType; // 'diskon_persen', 'potongan_nominal', 'beli_x_gratis_y'
  final double minPurchase; // Minimal belanja untuk dapat promo
  final double discountValue; // Persen (0..100) atau nominal (Rp)
  final int? buyQty; // Beli X (berbayar)
  final int? getQty; // Gratis Y (bonus)
  final int? targetProductId; // Opsional: khusus 1 produk
  final String? targetProductName;
  final String targetCategory; // Opsional: khusus 1 kategori produk
  final DateTime startDate;
  final DateTime endDate;
  final String startTime; // Format opsional 'HH:mm' (kosong = seharian)
  final String endTime; // Format opsional 'HH:mm' (kosong = seharian)
  final int? usageQuota; // Opsional: null = tanpa batas kuota
  final int usedCount;
  final int priority; // Angka lebih kecil = prioritas lebih tinggi (1 = tertinggi)
  final bool isAutoApply; // true = diterapkan otomatis di keranjang saat syarat terpenuhi
  final bool isStackable; // true = boleh dikombinasikan dengan promo stackable lain
  final bool isActive;

  PromoModel({
    this.id,
    this.promoCode = '',
    required this.name,
    required this.promoType,
    this.minPurchase = 0.0,
    this.discountValue = 0.0,
    this.buyQty,
    this.getQty,
    this.targetProductId,
    this.targetProductName,
    this.targetCategory = '',
    required this.startDate,
    required this.endDate,
    this.startTime = '',
    this.endTime = '',
    this.usageQuota,
    this.usedCount = 0,
    this.priority = 10,
    this.isAutoApply = true,
    this.isStackable = false,
    this.isActive = true,
  });

  String get effectiveCode =>
      promoCode.trim().isNotEmpty ? promoCode.trim() : 'PRM-${id ?? "NEW"}';

  bool get hasQuotaRemaining => usageQuota == null || usedCount < usageQuota!;

  bool get isRunning => isRunningAt();

  /// Mengecek apakah promo aktif pada waktu [at] berdasarkan status aktif, kuota,
  /// rentang tanggal kalender inklusif, dan jendela jam berlaku opsional (`HH:mm`).
  bool isRunningAt([DateTime? at]) {
    if (!isActive || !hasQuotaRemaining) return false;
    final now = at ?? DateTime.now();
    final startDay = DateTime(startDate.year, startDate.month, startDate.day);
    final endDay = DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59, 999);
    if (now.isBefore(startDay) || now.isAfter(endDay)) return false;

    final st = _parseTimeMinutes(startTime);
    final et = _parseTimeMinutes(endTime);
    if (st != null && et != null) {
      final cur = now.hour * 60 + now.minute;
      if (st <= et) {
        if (cur < st || cur > et) return false;
      } else {
        // Overnight window e.g. 22:00 - 06:00
        if (cur < st && cur > et) return false;
      }
    }
    return true;
  }

  static int? _parseTimeMinutes(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final parts = clean.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return null;
    return h * 60 + m;
  }

  PromoModel copyWith({
    int? id,
    String? promoCode,
    String? name,
    String? promoType,
    double? minPurchase,
    double? discountValue,
    int? buyQty,
    int? getQty,
    int? targetProductId,
    String? targetProductName,
    String? targetCategory,
    DateTime? startDate,
    DateTime? endDate,
    String? startTime,
    String? endTime,
    int? usageQuota,
    int? usedCount,
    int? priority,
    bool? isAutoApply,
    bool? isStackable,
    bool? isActive,
  }) {
    return PromoModel(
      id: id ?? this.id,
      promoCode: promoCode ?? this.promoCode,
      name: name ?? this.name,
      promoType: promoType ?? this.promoType,
      minPurchase: minPurchase ?? this.minPurchase,
      discountValue: discountValue ?? this.discountValue,
      buyQty: buyQty ?? this.buyQty,
      getQty: getQty ?? this.getQty,
      targetProductId: targetProductId ?? this.targetProductId,
      targetProductName: targetProductName ?? this.targetProductName,
      targetCategory: targetCategory ?? this.targetCategory,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      usageQuota: usageQuota ?? this.usageQuota,
      usedCount: usedCount ?? this.usedCount,
      priority: priority ?? this.priority,
      isAutoApply: isAutoApply ?? this.isAutoApply,
      isStackable: isStackable ?? this.isStackable,
      isActive: isActive ?? this.isActive,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'promo_code': promoCode,
      'name': name,
      'promo_type': promoType,
      'min_purchase': minPurchase,
      'discount_value': discountValue,
      'buy_qty': buyQty,
      'get_qty': getQty,
      'target_product_id': targetProductId,
      'target_product_name': targetProductName,
      'target_category': targetCategory,
      'start_date': startDate.toIso8601String(),
      'end_date': endDate.toIso8601String(),
      'start_time': startTime,
      'end_time': endTime,
      'usage_quota': usageQuota,
      'used_count': usedCount,
      'priority': priority,
      'is_auto_apply': isAutoApply ? 1 : 0,
      'is_stackable': isStackable ? 1 : 0,
      'is_active': isActive ? 1 : 0,
    };
  }

  factory PromoModel.fromMap(Map<String, dynamic> map) {
    return PromoModel(
      id: (map['id'] as num?)?.toInt(),
      promoCode: (map['promo_code'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      promoType: (map['promo_type'] ?? 'diskon_persen').toString(),
      minPurchase: (map['min_purchase'] as num?)?.toDouble() ?? 0.0,
      discountValue: (map['discount_value'] as num?)?.toDouble() ?? 0.0,
      buyQty: (map['buy_qty'] as num?)?.toInt(),
      getQty: (map['get_qty'] as num?)?.toInt(),
      targetProductId: (map['target_product_id'] as num?)?.toInt(),
      targetProductName: map['target_product_name']?.toString(),
      targetCategory: (map['target_category'] ?? '').toString(),
      startDate: DateTime.parse(map['start_date'].toString()),
      endDate: DateTime.parse(map['end_date'].toString()),
      startTime: (map['start_time'] ?? '').toString(),
      endTime: (map['end_time'] ?? '').toString(),
      usageQuota: (map['usage_quota'] as num?)?.toInt(),
      usedCount: (map['used_count'] as num?)?.toInt() ?? 0,
      priority: (map['priority'] as num?)?.toInt() ?? 10,
      isAutoApply: (map['is_auto_apply'] ?? 1) == 1 || map['is_auto_apply'] == true,
      isStackable: (map['is_stackable'] ?? 0) == 1 || map['is_stackable'] == true,
      isActive: (map['is_active'] ?? 1) == 1 || map['is_active'] == true,
    );
  }
}
