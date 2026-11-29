import 'dart:convert';
import 'dart:math' as math;

import '../models/promo.dart';
import '../models/promo_usage.dart';
import '../models/transaction_item.dart';

/// Mesin evaluasi promo tunggal (Single Source of Truth untuk Admin POS & Server LAN).
///
/// Menjamin:
/// - Promo otomatis aktif bila syarat tanggal, jam, kuota, min pembelian, produk/kategori terpenuhi.
/// - Tidak pernah menerapkan promo yang sama dua kali.
/// - Buy X Get Y menghitung `(paidQty ~/ buyQty) * getQty` item gratis terpisah (`isPromoBonus = true`)
///   yang nilainya dicatat pada potongan/nilai gratis promo tanpa membebankan pembayaran ke pelanggan,
///   dan tidak melampaui sisa stok tersedia.
class PromoEngine {
  static PromoEvaluationResult evaluate({
    required List<TransactionItemModel> cartItems,
    required List<PromoModel> availablePromos,
    Map<int, String> categoryByProductId = const {},
    Map<int, double>? availableStockByProductId,
    PromoModel? manualPromo,
    bool promoOptOut = false,
    DateTime? now,
  }) {
    final paidItems = cartItems.where((i) => !i.isPromoBonus && i.qty > 0).toList();
    if (paidItems.isEmpty || promoOptOut) {
      return const PromoEvaluationResult();
    }

    final evalTime = now ?? DateTime.now();
    final paidSubtotal = paidItems.fold<double>(0.0, (s, e) => s + e.subtotal);
    if (paidSubtotal <= 0 && !availablePromos.any((p) => p.promoType == 'beli_x_gratis_y')) {
      return const PromoEvaluationResult();
    }

    // Deduplicate candidate promos by ID (or object identity when id == null)
    final deduped = <PromoModel>[];
    final seenIds = <int>{};
    final seenNames = <String>{};

    void addCandidate(PromoModel p, {required bool forceInclude}) {
      if (!forceInclude && !p.isAutoApply) return;
      if (!p.isRunningAt(evalTime)) return;
      if (p.id != null) {
        if (!seenIds.add(p.id!)) return;
      } else {
        final k = '${p.name.trim().toLowerCase()}|${p.promoType}';
        if (!seenNames.add(k)) return;
      }
      deduped.add(p);
    }

    if (manualPromo != null) {
      addCandidate(manualPromo, forceInclude: true);
    }
    for (final p in availablePromos) {
      addCandidate(p, forceInclude: false);
    }

    // Pre-compute potential benefit for deterministic tie-breaking while respecting priority.
    final candidates = <_EvaluatedCandidate>[];
    for (final p in deduped) {
      final sim = _simulateSinglePromo(
        promo: p,
        paidItems: paidItems,
        paidSubtotal: paidSubtotal,
        categoryByProductId: categoryByProductId,
        availableStockByProductId: availableStockByProductId,
      );
      if (sim != null) {
        candidates.add(sim);
      }
    }

    if (candidates.isEmpty) {
      return const PromoEvaluationResult();
    }

    final manualKey = manualPromo?.id;
    candidates.sort((a, b) {
      // If kasir explicitly picked a manual promo that qualifies, prioritize it first.
      final aManual = manualPromo != null &&
          ((manualKey != null && a.promo.id == manualKey) || identical(a.promo, manualPromo));
      final bManual = manualPromo != null &&
          ((manualKey != null && b.promo.id == manualKey) || identical(b.promo, manualPromo));
      if (aManual != bManual) return aManual ? -1 : 1;

      final pCmp = a.promo.priority.compareTo(b.promo.priority);
      if (pCmp != 0) return pCmp;

      final benefitA = a.discountAmount + a.freeGoodsValue;
      final benefitB = b.discountAmount + b.freeGoodsValue;
      final bCmp = benefitB.compareTo(benefitA);
      if (bCmp != 0) return bCmp;

      return (a.promo.id ?? 0).compareTo(b.promo.id ?? 0);
    });

    final applied = <AppliedPromoDetail>[];
    final bonusItems = <TransactionItemModel>[];
    final warnings = <String>[];
    final usedFreeProductStock = <int, double>{};
    double remainingPayable = paidSubtotal;
    double totalCartDiscount = 0.0;
    double totalFreeValue = 0.0;
    var hasAppliedNonStackable = false;

    for (final c in candidates) {
      if (hasAppliedNonStackable) break;
      if (applied.isNotEmpty && !c.promo.isStackable) {
        continue;
      }

      if (c.promo.promoType == 'beli_x_gratis_y') {
        final recomputed = _buildBuyXGetYBonus(
          promo: c.promo,
          paidItems: paidItems,
          categoryByProductId: categoryByProductId,
          availableStockByProductId: availableStockByProductId,
          alreadyAllocatedFreeBaseByProduct: usedFreeProductStock,
        );
        if (recomputed.warnings.isNotEmpty) {
          warnings.addAll(recomputed.warnings);
        }
        if (recomputed.bonusItems.isEmpty) continue;

        double freeQtySum = 0.0;
        double freeValSum = 0.0;
        for (final b in recomputed.bonusItems) {
          bonusItems.add(b);
          freeQtySum += b.qty;
          freeValSum += b.grossValue;
          if (!b.isService) {
            usedFreeProductStock[b.productId] =
                (usedFreeProductStock[b.productId] ?? 0.0) + b.baseStockQty;
          }
        }
        applied.add(
          AppliedPromoDetail(
            promo: c.promo,
            discountAmount: 0.0,
            freeItemsQty: freeQtySum,
            freeItemsValue: freeValSum,
          ),
        );
        totalFreeValue += freeValSum;
        if (!c.promo.isStackable) hasAppliedNonStackable = true;
      } else {
        if (remainingPayable <= 0.01) continue;
        final cappedDiscount = c.discountAmount.clamp(0.0, remainingPayable);
        if (cappedDiscount <= 0.001) continue;
        remainingPayable = (remainingPayable - cappedDiscount).clamp(0.0, paidSubtotal);
        totalCartDiscount += cappedDiscount;
        applied.add(
          AppliedPromoDetail(
            promo: c.promo,
            discountAmount: cappedDiscount,
            percentageApplied: c.promo.promoType == 'diskon_persen'
                ? c.promo.discountValue.clamp(0.0, 100.0)
                : 0.0,
          ),
        );
        if (!c.promo.isStackable) hasAppliedNonStackable = true;
      }
    }

    if (applied.isEmpty) {
      return PromoEvaluationResult(stockWarnings: warnings);
    }

    final primaryLabel = applied.length == 1
        ? applied.first.promo.name
        : applied.map((a) => a.promo.name).join(' + ');
    final snapshotJson = jsonEncode(applied.map((a) => a.toSnapshotMap()).toList());

    return PromoEvaluationResult(
      appliedPromos: applied,
      bonusItems: bonusItems,
      totalCartDiscount: totalCartDiscount,
      totalFreeGoodsValue: totalFreeValue,
      primaryPromoLabel: primaryLabel,
      snapshotJson: snapshotJson,
      stockWarnings: warnings,
    );
  }

  static List<TransactionItemModel> _matchingItems(
    PromoModel promo,
    List<TransactionItemModel> paidItems,
    Map<int, String> categoryByProductId,
  ) {
    final targetCat = promo.targetCategory.trim().toLowerCase();
    return paidItems.where((item) {
      if (promo.targetProductId != null && item.productId != promo.targetProductId) {
        return false;
      }
      if (targetCat.isNotEmpty) {
        final itemCat = (categoryByProductId[item.productId] ?? '').trim().toLowerCase();
        if (itemCat != targetCat) return false;
      }
      return true;
    }).toList();
  }

  static _EvaluatedCandidate? _simulateSinglePromo({
    required PromoModel promo,
    required List<TransactionItemModel> paidItems,
    required double paidSubtotal,
    required Map<int, String> categoryByProductId,
    Map<int, double>? availableStockByProductId,
  }) {
    final matched = _matchingItems(promo, paidItems, categoryByProductId);
    if (matched.isEmpty) return null;

    final eligibleSubtotal =
        (promo.targetProductId != null || promo.targetCategory.trim().isNotEmpty)
            ? matched.fold<double>(0.0, (s, e) => s + e.subtotal)
            : paidSubtotal;

    if (promo.promoType == 'diskon_persen') {
      if (eligibleSubtotal + 0.0001 < promo.minPurchase || eligibleSubtotal <= 0) {
        return null;
      }
      final disc = eligibleSubtotal * (promo.discountValue.clamp(0.0, 100.0) / 100.0);
      if (disc <= 0.001) return null;
      return _EvaluatedCandidate(promo: promo, discountAmount: disc);
    }

    if (promo.promoType == 'potongan_nominal') {
      if (eligibleSubtotal + 0.0001 < promo.minPurchase || eligibleSubtotal <= 0) {
        return null;
      }
      final disc = promo.discountValue.clamp(0.0, eligibleSubtotal);
      if (disc <= 0.001) return null;
      return _EvaluatedCandidate(promo: promo, discountAmount: disc);
    }

    if (promo.promoType == 'beli_x_gratis_y') {
      if (promo.minPurchase > 0 && paidSubtotal + 0.0001 < promo.minPurchase) {
        return null;
      }
      final res = _buildBuyXGetYBonus(
        promo: promo,
        paidItems: paidItems,
        categoryByProductId: categoryByProductId,
        availableStockByProductId: availableStockByProductId,
        alreadyAllocatedFreeBaseByProduct: const {},
      );
      if (res.bonusItems.isEmpty) return null;
      final totalVal = res.bonusItems.fold<double>(0.0, (s, b) => s + b.grossValue);
      return _EvaluatedCandidate(promo: promo, freeGoodsValue: totalVal);
    }

    return null;
  }

  static ({List<TransactionItemModel> bonusItems, List<String> warnings}) _buildBuyXGetYBonus({
    required PromoModel promo,
    required List<TransactionItemModel> paidItems,
    required Map<int, String> categoryByProductId,
    Map<int, double>? availableStockByProductId,
    required Map<int, double> alreadyAllocatedFreeBaseByProduct,
  }) {
    final buyQty = promo.buyQty ?? 0;
    final getQty = promo.getQty ?? 0;
    if (buyQty <= 0 || getQty <= 0) {
      return (bonusItems: const [], warnings: const []);
    }

    final matched = _matchingItems(promo, paidItems, categoryByProductId);
    if (matched.isEmpty) {
      return (bonusItems: const [], warnings: const []);
    }

    // Group paid quantities by product + unit so splitting lines never miscounts.
    final grouped = <String, _PaidLineGroup>{};
    for (final item in matched) {
      final key = '${item.productId}|${item.unitName}';
      final cur = grouped[key];
      if (cur == null) {
        grouped[key] = _PaidLineGroup(template: item, paidQty: item.qty);
      } else {
        cur.paidQty += item.qty;
      }
    }

    final paidBaseByProduct = <int, double>{};
    for (final pItem in paidItems) {
      paidBaseByProduct[pItem.productId] =
          (paidBaseByProduct[pItem.productId] ?? 0.0) + pItem.baseStockQty;
    }

    final bonusItems = <TransactionItemModel>[];
    final warnings = <String>[];

    // If neither targetProductId nor targetCategory was specified, apply strictly once
    // to the lowest-priced qualifying line (consistent with existing "Termurah" hint in UI).
    final entries = grouped.values.toList();
    if (promo.targetProductId == null && promo.targetCategory.trim().isEmpty && entries.length > 1) {
      entries.sort((a, b) => a.template.unitPrice.compareTo(b.template.unitPrice));
    }

    for (final grp in entries) {
      final sets = grp.paidQty ~/ buyQty;
      if (sets <= 0) continue;
      int freeCount = sets * getQty;
      final t = grp.template;

      if (!t.isService &&
          availableStockByProductId != null &&
          availableStockByProductId.containsKey(t.productId)) {
        final stock = availableStockByProductId[t.productId]!;
        final usedPaid = paidBaseByProduct[t.productId] ?? 0.0;
        final usedOtherFree = alreadyAllocatedFreeBaseByProduct[t.productId] ?? 0.0;
        final remainingBase = math.max(0.0, stock - usedPaid - usedOtherFree);
        final conv = t.conversionFactor <= 0 ? 1.0 : t.conversionFactor;
        final maxFreeUnits = (remainingBase + 0.0001) ~/ conv;
        if (maxFreeUnits < freeCount) {
          warnings.add(
            'Stok "${t.productName}" tidak mencukupi untuk bonus penuh promo "${promo.name}" (diberikan $maxFreeUnits/$freeCount ${t.unitName}).',
          );
          freeCount = maxFreeUnits;
        }
      }

      if (freeCount <= 0) continue;

      final fairValue = freeCount * t.unitPrice;
      bonusItems.add(
        TransactionItemModel(
          productId: t.productId,
          productCode: t.productCode,
          productName: t.productName,
          unitName: t.unitName,
          conversionFactor: t.conversionFactor,
          qty: freeCount.toDouble(),
          unitPrice: t.unitPrice,
          discount: fairValue,
          subtotal: 0.0, // Bonus item gratis tidak ditagihkan ke pelanggan
          costPrice: t.costPrice,
          isService: t.isService,
          isPromoBonus: true,
          promoId: promo.id,
          promoName: promo.name,
        ),
      );

      if (promo.targetProductId == null && promo.targetCategory.trim().isEmpty) {
        break; // General promo awards bonus on the single qualifying target group
      }
    }

    return (bonusItems: bonusItems, warnings: warnings);
  }
}

class _EvaluatedCandidate {
  final PromoModel promo;
  final double discountAmount;
  final double freeGoodsValue;

  const _EvaluatedCandidate({
    required this.promo,
    this.discountAmount = 0.0,
    this.freeGoodsValue = 0.0,
  });
}

class _PaidLineGroup {
  final TransactionItemModel template;
  double paidQty;

  _PaidLineGroup({required this.template, required this.paidQty});
}
