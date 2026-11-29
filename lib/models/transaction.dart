import 'dart:convert';
import 'transaction_item.dart';

class TransactionModel {
  final int? id;
  final String invoiceNumber;
  final DateTime date;
  final int cashierId;
  final String cashierName;
  final String terminalId;
  final int cashRegisterId;
  final String? idempotencyKey;
  final int? customerId;
  final int? shiftId;
  final String customerName;
  final String customerPhone;
  final double subtotal;
  final double discountTotal;
  final double promoFreeValue;
  final double taxAmount;
  final String promoName;
  final String promoSnapshotJson;
  final double grandTotal;
  final String paymentMethod; // 'tunai', 'qris', 'transfer', 'kasbon', 'saldo_kredit'
  final double creditUsed;
  final double amountPaid;
  final double changeAmount;
  final String status; // 'completed', 'voided', 'returned', 'partial_return'
  final String qrCodePayload;
  final String note;
  final String printerSnapshotJson;
  List<TransactionItemModel> items;

  TransactionModel({
    this.id,
    required this.invoiceNumber,
    required this.date,
    required this.cashierId,
    required this.cashierName,
    this.terminalId = 'ADMIN',
    this.cashRegisterId = 1,
    this.idempotencyKey,
    this.customerId,
    this.shiftId,
    this.customerName = 'Pelanggan Umum',
    this.customerPhone = '',
    required this.subtotal,
    this.discountTotal = 0.0,
    this.promoFreeValue = 0.0,
    this.taxAmount = 0.0,
    this.promoName = '',
    this.promoSnapshotJson = '',
    required this.grandTotal,
    this.paymentMethod = 'tunai',
    this.creditUsed = 0.0,
    required this.amountPaid,
    this.changeAmount = 0.0,
    this.status = 'completed',
    String? qrCodePayload,
    this.note = '',
    this.printerSnapshotJson = '',
    List<TransactionItemModel>? items,
  })  : qrCodePayload = qrCodePayload ?? 'TRX|$invoiceNumber|${grandTotal.toInt()}',
        items = items ?? [];

  Map<String, dynamic>? get snapshotMap {
    if (printerSnapshotJson.isEmpty) return null;
    try {
      return jsonDecode(printerSnapshotJson) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  List<Map<String, dynamic>> get promoSnapshots {
    if (promoSnapshotJson.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(promoSnapshotJson);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'invoice_number': invoiceNumber,
      'date': date.toIso8601String(),
      'cashier_id': cashierId,
      'cashier_name': cashierName,
      'terminal_id': terminalId,
      'cash_register_id': cashRegisterId,
      if (idempotencyKey != null && idempotencyKey!.isNotEmpty) 'idempotency_key': idempotencyKey,
      if (customerId != null) 'customer_id': customerId,
      if (shiftId != null) 'shift_id': shiftId,
      'customer_name': customerName,
      'customer_phone': customerPhone,
      'subtotal': subtotal,
      'discount_total': discountTotal,
      'promo_free_value': promoFreeValue,
      'tax_amount': taxAmount,
      'promo_name': promoName,
      'promo_snapshot_json': promoSnapshotJson,
      'grand_total': grandTotal,
      'payment_method': paymentMethod,
      'credit_used': creditUsed,
      'amount_paid': amountPaid,
      'change_amount': changeAmount,
      'status': status,
      'qr_code_payload': qrCodePayload,
      'note': note,
      'printer_snapshot_json': printerSnapshotJson,
    };
  }

  factory TransactionModel.fromMap(Map<String, dynamic> map) {
    final rawTerm = (map['terminal_id'] ?? '').toString().trim();
    return TransactionModel(
      id: map['id'] as int?,
      invoiceNumber: map['invoice_number'].toString(),
      date: DateTime.parse(map['date'].toString()),
      cashierId: (map['cashier_id'] as num?)?.toInt() ?? 1,
      cashierName: (map['cashier_name'] ?? 'Kasir').toString(),
      terminalId: rawTerm.isNotEmpty ? rawTerm : 'ADMIN',
      cashRegisterId: (map['cash_register_id'] as num?)?.toInt() ?? 1,
      idempotencyKey: map['idempotency_key'] as String?,
      customerId: (map['customer_id'] as num?)?.toInt(),
      shiftId: (map['shift_id'] as num?)?.toInt(),
      customerName: (map['customer_name'] ?? 'Pelanggan Umum').toString(),
      customerPhone: (map['customer_phone'] ?? '').toString(),
      subtotal: (map['subtotal'] as num).toDouble(),
      discountTotal: (map['discount_total'] as num?)?.toDouble() ?? 0.0,
      promoFreeValue: (map['promo_free_value'] as num?)?.toDouble() ?? 0.0,
      taxAmount: (map['tax_amount'] as num?)?.toDouble() ?? 0.0,
      promoName: (map['promo_name'] ?? '').toString(),
      promoSnapshotJson: (map['promo_snapshot_json'] ?? '').toString(),
      grandTotal: (map['grand_total'] as num).toDouble(),
      paymentMethod: (map['payment_method'] ?? 'tunai').toString(),
      creditUsed: (map['credit_used'] as num?)?.toDouble() ?? 0.0,
      amountPaid: (map['amount_paid'] as num).toDouble(),
      changeAmount: (map['change_amount'] as num?)?.toDouble() ?? 0.0,
      status: (map['status'] ?? 'completed').toString(),
      qrCodePayload: (map['qr_code_payload'] ?? '').toString(),
      note: (map['note'] ?? '').toString(),
      printerSnapshotJson: (map['printer_snapshot_json'] ?? '').toString(),
    );
  }
}
