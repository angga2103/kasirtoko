import 'promo.dart';
import 'transaction_item.dart';

/// Catatan penggunaan promo yang dibekukan saat transaksi selesai (`promo_usages`).
class PromoUsageModel {
  final int? id;
  final int transactionId;
  final String invoiceNumber;
  final int? promoId;
  final String promoCode;
  final String promoName;
  final String promoType;
  final String promoRuleSnapshotJson;
  final double discountAmount;
  final double freeItemsQty;
  final double freeItemsValue;
  final String branchName;
  final String terminalId;
  final int? cashierId;
  final String cashierName;
  final String status;
  final DateTime createdAt;

  const PromoUsageModel({
    this.id,
    required this.transactionId,
    required this.invoiceNumber,
    this.promoId,
    this.promoCode = '',
    required this.promoName,
    required this.promoType,
    this.promoRuleSnapshotJson = '',
    this.discountAmount = 0.0,
    this.freeItemsQty = 0.0,
    this.freeItemsValue = 0.0,
    this.branchName = '',
    this.terminalId = 'ADMIN',
    this.cashierId,
    this.cashierName = '',
    this.status = 'completed',
    required this.createdAt,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'transaction_id': transactionId,
        'invoice_number': invoiceNumber,
        if (promoId != null) 'promo_id': promoId,
        'promo_code': promoCode,
        'promo_name': promoName,
        'promo_type': promoType,
        'promo_rule_snapshot_json': promoRuleSnapshotJson,
        'discount_amount': discountAmount,
        'free_items_qty': freeItemsQty,
        'free_items_value': freeItemsValue,
        'branch_name': branchName,
        'terminal_id': terminalId,
        if (cashierId != null) 'cashier_id': cashierId,
        'cashier_name': cashierName,
        'status': status,
        'created_at': createdAt.toIso8601String(),
      };

  factory PromoUsageModel.fromMap(Map<String, dynamic> map) => PromoUsageModel(
        id: (map['id'] as num?)?.toInt(),
        transactionId: (map['transaction_id'] as num).toInt(),
        invoiceNumber: (map['invoice_number'] ?? '').toString(),
        promoId: (map['promo_id'] as num?)?.toInt(),
        promoCode: (map['promo_code'] ?? '').toString(),
        promoName: (map['promo_name'] ?? '').toString(),
        promoType: (map['promo_type'] ?? '').toString(),
        promoRuleSnapshotJson: (map['promo_rule_snapshot_json'] ?? '').toString(),
        discountAmount: (map['discount_amount'] as num?)?.toDouble() ?? 0.0,
        freeItemsQty: (map['free_items_qty'] as num?)?.toDouble() ?? 0.0,
        freeItemsValue: (map['free_items_value'] as num?)?.toDouble() ?? 0.0,
        branchName: (map['branch_name'] ?? '').toString(),
        terminalId: (map['terminal_id'] ?? 'ADMIN').toString(),
        cashierId: (map['cashier_id'] as num?)?.toInt(),
        cashierName: (map['cashier_name'] ?? '').toString(),
        status: (map['status'] ?? 'completed').toString(),
        createdAt: DateTime.parse(map['created_at'].toString()),
      );
}

class AppliedPromoDetail {
  final PromoModel promo;
  final double discountAmount;
  final double freeItemsQty;
  final double freeItemsValue;
  final double percentageApplied;

  const AppliedPromoDetail({
    required this.promo,
    this.discountAmount = 0.0,
    this.freeItemsQty = 0.0,
    this.freeItemsValue = 0.0,
    this.percentageApplied = 0.0,
  });

  Map<String, dynamic> toSnapshotMap() => {
        'promo_id': promo.id,
        'promo_code': promo.effectiveCode,
        'promo_name': promo.name,
        'promo_type': promo.promoType,
        'min_purchase': promo.minPurchase,
        'discount_value': promo.discountValue,
        'buy_qty': promo.buyQty,
        'get_qty': promo.getQty,
        'target_product_id': promo.targetProductId,
        'target_product_name': promo.targetProductName,
        'target_category': promo.targetCategory,
        'priority': promo.priority,
        'is_stackable': promo.isStackable,
        'start_date': promo.startDate.toIso8601String(),
        'end_date': promo.endDate.toIso8601String(),
        'start_time': promo.startTime,
        'end_time': promo.endTime,
        'discount_amount': discountAmount,
        'free_items_qty': freeItemsQty,
        'free_items_value': freeItemsValue,
        'percentage_applied': percentageApplied,
      };
}

class PromoEvaluationResult {
  final List<AppliedPromoDetail> appliedPromos;
  final List<TransactionItemModel> bonusItems;
  final double totalCartDiscount;
  final double totalFreeGoodsValue;
  final String primaryPromoLabel;
  final String snapshotJson;
  final List<String> stockWarnings;

  const PromoEvaluationResult({
    this.appliedPromos = const [],
    this.bonusItems = const [],
    this.totalCartDiscount = 0.0,
    this.totalFreeGoodsValue = 0.0,
    this.primaryPromoLabel = '',
    this.snapshotJson = '[]',
    this.stockWarnings = const [],
  });

  bool get hasAnyPromo => appliedPromos.isNotEmpty;
}
