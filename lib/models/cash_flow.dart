class CashFlowModel {
  final int? id;
  final int? shiftId;
  final int? cashierId;
  final int? accountabilitySessionId;
  final String terminalId;
  final int cashRegisterId;
  final String type; // 'in' | 'out' | 'transfer'
  final String category;
  final double amount;
  final String paymentMethod; // 'tunai' | 'transfer' | 'qris'
  final String accountName; // 'Laci Kasir' | 'Rekening Bank' | 'Kas Toko'
  final String sourceType; // 'manual' | 'shift_open' | 'penjualan' | 'pembelian' | 'kasbon_bayar' | 'utang_supplier_bayar' | 'retur' | 'servis' | 'transfer_akun' | 'void_reversal' | 'admin_cash_topup' | 'staff_expense'
  final String sourceId;
  final bool isInternalTransfer;
  final String approvalStatus; // 'pending_admin' | 'approved' | 'rejected' | 'legacy_pre_v9'
  final int? approvedBy;
  final String approvedByName;
  final DateTime? approvedAt;
  final String rejectionReason;
  final String evidencePhotoUuid;
  final String evidencePhotoPath;
  final String evidenceHash;
  final String? idempotencyKey;
  final String note;
  final DateTime date;
  final String cashierName;

  CashFlowModel({
    this.id,
    this.shiftId,
    this.cashierId,
    this.accountabilitySessionId,
    this.terminalId = 'ADMIN',
    this.cashRegisterId = 1,
    required this.type,
    required this.category,
    required this.amount,
    this.paymentMethod = 'tunai',
    this.accountName = 'Laci Kasir',
    this.sourceType = 'manual',
    this.sourceId = '',
    this.isInternalTransfer = false,
    this.approvalStatus = 'approved',
    this.approvedBy,
    this.approvedByName = '',
    this.approvedAt,
    this.rejectionReason = '',
    this.evidencePhotoUuid = '',
    this.evidencePhotoPath = '',
    this.evidenceHash = '',
    this.idempotencyKey,
    this.note = '',
    required this.date,
    required this.cashierName,
  });

  bool get isIn => type == 'in';
  bool get isOut => type == 'out';
  bool get isApprovedOrLegacy =>
      approvalStatus == 'approved' || approvalStatus == 'legacy_pre_v9';
  bool get isPendingAdmin => approvalStatus == 'pending_admin';
  bool get isRejected => approvalStatus == 'rejected';

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'shift_id': shiftId,
      if (cashierId != null) 'cashier_id': cashierId,
      if (accountabilitySessionId != null) 'accountability_session_id': accountabilitySessionId,
      'terminal_id': terminalId,
      'cash_register_id': cashRegisterId,
      'type': type,
      'category': category,
      'amount': amount,
      'payment_method': paymentMethod,
      'account_name': accountName,
      'source_type': sourceType,
      'source_id': sourceId,
      'is_internal_transfer': isInternalTransfer ? 1 : 0,
      'approval_status': approvalStatus,
      if (approvedBy != null) 'approved_by': approvedBy,
      'approved_by_name': approvedByName,
      if (approvedAt != null) 'approved_at': approvedAt!.toIso8601String(),
      'rejection_reason': rejectionReason,
      'evidence_photo_uuid': evidencePhotoUuid,
      'evidence_photo_path': evidencePhotoPath,
      'evidence_hash': evidenceHash,
      if (idempotencyKey != null && idempotencyKey!.trim().isNotEmpty)
        'idempotency_key': idempotencyKey!.trim(),
      'note': note,
      'date': date.toIso8601String(),
      'cashier_name': cashierName,
    };
  }

  factory CashFlowModel.fromMap(Map<String, dynamic> map) {
    final rawTerm = (map['terminal_id'] ?? '').toString().trim();
    return CashFlowModel(
      id: map['id'] as int?,
      shiftId: (map['shift_id'] as num?)?.toInt(),
      cashierId: (map['cashier_id'] as num?)?.toInt(),
      accountabilitySessionId: (map['accountability_session_id'] as num?)?.toInt(),
      terminalId: rawTerm.isNotEmpty ? rawTerm : 'ADMIN',
      cashRegisterId: (map['cash_register_id'] as num?)?.toInt() ?? 1,
      type: map['type'].toString(),
      category: (map['category'] ?? 'Operasional').toString(),
      amount: (map['amount'] as num).toDouble(),
      paymentMethod: (map['payment_method'] ?? 'tunai').toString(),
      accountName: (map['account_name'] ?? 'Laci Kasir').toString(),
      sourceType: (map['source_type'] ?? 'manual').toString(),
      sourceId: (map['source_id'] ?? '').toString(),
      isInternalTransfer: (map['is_internal_transfer'] ?? 0) == 1,
      approvalStatus: (map['approval_status'] ?? 'legacy_pre_v9').toString(),
      approvedBy: (map['approved_by'] as num?)?.toInt(),
      approvedByName: (map['approved_by_name'] ?? '').toString(),
      approvedAt: map['approved_at'] != null
          ? DateTime.tryParse(map['approved_at'].toString())
          : null,
      rejectionReason: (map['rejection_reason'] ?? '').toString(),
      evidencePhotoUuid: (map['evidence_photo_uuid'] ?? '').toString(),
      evidencePhotoPath: (map['evidence_photo_path'] ?? '').toString(),
      evidenceHash: (map['evidence_hash'] ?? '').toString(),
      idempotencyKey: map['idempotency_key'] as String?,
      note: (map['note'] ?? '').toString(),
      date: DateTime.parse(map['date'].toString()),
      cashierName: (map['cashier_name'] ?? 'Kasir').toString(),
    );
  }
}
