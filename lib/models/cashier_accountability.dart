/// Domain constants & models for Per-Cashier Digital Cash Accountability,
/// Staged Deposits, Unverified Cash Expenses, Investigation-First Discrepancies,
/// Partial Shortage Repayments, and SHA-256 Linked Evidence Photos.
class StorageContainerType {
  static const String waistBag = 'waist_bag';
  static const String wallet = 'wallet';
  static const String moneyBag = 'money_bag';
  static const String cashBox = 'cash_box';
  static const String physicalDrawer = 'physical_drawer';
  static const String sharedStorage = 'shared_storage';
  static const String other = 'other';

  static const List<String> all = [
    waistBag,
    wallet,
    moneyBag,
    cashBox,
    physicalDrawer,
    sharedStorage,
    other,
  ];

  static String normalize(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    return all.contains(clean) ? clean : cashBox;
  }

  static String label(String? raw) {
    switch (normalize(raw)) {
      case waistBag:
        return 'Tas Pinggang';
      case wallet:
        return 'Dompet Kasir';
      case moneyBag:
        return 'Tas Penyimpanan Uang';
      case physicalDrawer:
        return 'Laci Kasir Fisik';
      case sharedStorage:
        return 'Penyimpanan Bersama';
      case other:
        return 'Wadah Lainnya';
      case cashBox:
      default:
        return 'Cash Box';
    }
  }
}

class DepositStatus {
  static const String unsubmitted = 'unsubmitted';
  static const String partial = 'partial';
  static const String pendingAdmin = 'pending_admin';
  static const String accepted = 'accepted';
  static const String needsReview = 'needs_review';

  static const List<String> all = [
    unsubmitted,
    partial,
    pendingAdmin,
    accepted,
    needsReview,
  ];

  static String label(String raw) {
    switch (raw) {
      case partial:
        return 'Disetor sebagian';
      case pendingAdmin:
        return 'Menunggu konfirmasi Admin';
      case accepted:
        return 'Diterima Admin';
      case needsReview:
        return 'Perlu pemeriksaan';
      case unsubmitted:
      default:
        return 'Belum disetor';
    }
  }
}

class DiscrepancyStatus {
  static const String none = 'none';
  static const String shortage = 'shortage';
  static const String surplus = 'surplus';
  static const String underInvestigation = 'under_investigation';

  static const List<String> all = [
    none,
    shortage,
    surplus,
    underInvestigation,
  ];

  static String label(String raw) {
    switch (raw) {
      case shortage:
        return 'Kekurangan';
      case surplus:
        return 'Kelebihan';
      case underInvestigation:
        return 'Dalam pemeriksaan';
      case none:
      default:
        return 'Tidak ada selisih';
    }
  }
}

class SettlementStatus {
  static const String unsettled = 'unsettled';
  static const String partialPaid = 'partial_paid';
  static const String settled = 'settled';
  static const String adjustedByAdmin = 'adjusted_by_admin';

  static const List<String> all = [
    unsettled,
    partialPaid,
    settled,
    adjustedByAdmin,
  ];

  static String label(String raw, {String discrepancyStatus = DiscrepancyStatus.none}) {
    if (discrepancyStatus == DiscrepancyStatus.none && raw == settled) {
      return 'Sesuai / Tidak Ada Kewajiban';
    }
    switch (raw) {
      case partialPaid:
        return 'Dibayar sebagian';
      case settled:
        return 'Lunas';
      case adjustedByAdmin:
        return 'Diselesaikan melalui penyesuaian Admin';
      case unsettled:
      default:
        return 'Belum diselesaikan';
    }
  }
}

class LiabilityDecision {
  static const String pendingReview = 'pending_review';
  static const String cashierLiability = 'cashier_liability';
  static const String storeAdjustment = 'store_adjustment';
  static const String surplusVerified = 'surplus_verified';
  static const String dismissedSystemCause = 'dismissed_system_cause';

  static const List<String> all = [
    pendingReview,
    cashierLiability,
    storeAdjustment,
    surplusVerified,
    dismissedSystemCause,
  ];

  static String label(String raw) {
    switch (raw) {
      case cashierLiability:
        return 'Ditetapkan sebagai Kewajiban Kasir';
      case storeAdjustment:
        return 'Penyesuaian Toko Disetujui Admin';
      case surplusVerified:
        return 'Kelebihan Kas Terverifikasi';
      case dismissedSystemCause:
        return 'Ditutup (Penyebab Sistem / Administrasi)';
      case pendingReview:
      default:
        return 'Belum Diputuskan (Dalam Pemeriksaan)';
    }
  }
}

class CashFlowApprovalStatus {
  static const String pendingAdmin = 'pending_admin';
  static const String approved = 'approved';
  static const String rejected = 'rejected';
  static const String legacyPreV9 = 'legacy_pre_v9';

  static String label(String raw) {
    switch (raw) {
      case pendingAdmin:
        return 'Belum Diverifikasi Admin';
      case rejected:
        return 'Ditolak Admin';
      case legacyPreV9:
        return 'Data Historis Pra-v9';
      case approved:
      default:
        return 'Disetujui Admin';
    }
  }
}

class DiscrepancyCauseCategory {
  static const String inputError = 'input_error';
  static const String unrecordedRefund = 'unrecorded_refund';
  static const String unrecordedExpense = 'unrecorded_expense';
  static const String transactionError = 'transaction_error';
  static const String syncIssue = 'sync_issue';
  static const String countingError = 'counting_error';
  static const String unknown = 'unknown';

  static const List<String> all = [
    inputError,
    unrecordedRefund,
    unrecordedExpense,
    transactionError,
    syncIssue,
    countingError,
    unknown,
  ];

  static String label(String raw) {
    switch (raw) {
      case inputError:
        return 'Kesalahan input kasir';
      case unrecordedRefund:
        return 'Refund belum tercatat';
      case unrecordedExpense:
        return 'Pengeluaran belum tercatat';
      case transactionError:
        return 'Kesalahan transaksi';
      case syncIssue:
        return 'Kendala sinkronisasi jaringan';
      case countingError:
        return 'Kesalahan hitung uang';
      case unknown:
      default:
        return 'Selisih fisik belum diketahui penyebabnya';
    }
  }
}

class EvidenceLinkType {
  static const String expense = 'expense';
  static const String deposit = 'deposit';
  static const String discrepancy = 'discrepancy';
  static const String shortagePayment = 'shortage_payment';

  static String label(String raw) {
    switch (raw) {
      case expense:
        return 'Bukti Pengeluaran Kas';
      case deposit:
        return 'Bukti Setoran Kasir';
      case discrepancy:
        return 'Bukti Pemeriksaan Selisih';
      case shortagePayment:
        return 'Bukti Pembayaran Kekurangan';
      default:
        return 'Bukti Dokumentasi';
    }
  }
}

class CashierAccountabilitySessionModel {
  final int? id;
  final String sessionCode;
  final int cashierId;
  final String cashierName;
  final String terminalId;
  final int? shiftId;
  final int? attendanceId;
  final int? cashRegisterId;
  final String branchName;
  final String storageType;
  final String storageLabel;
  final DateTime openedAt;
  final DateTime? closedAt;
  final String sessionState; // 'open' | 'closed'
  final double openingCash;
  final double cashSalesNet;
  final double otherCashIn;
  final double adminCashTopup;
  final double nonCashSalesTotal;
  final double cashRefunds;
  final double approvedCashExpenses;
  final double unverifiedCashExpenses;
  final double recognizedExpectedCash;
  final double provisionalExpectedAfterUnverified;
  final double? cashierCountedCash;
  final double cashierReportedDeposit;
  final double adminVerifiedDeposit;
  final double recognizedDifference;
  final String depositStatus;
  final String discrepancyStatus;
  final String settlementStatus;
  final String? closeIdempotencyKey;
  final String notes;
  final DateTime updatedAt;

  CashierAccountabilitySessionModel({
    this.id,
    required this.sessionCode,
    required this.cashierId,
    required this.cashierName,
    this.terminalId = 'ADMIN',
    this.shiftId,
    this.attendanceId,
    this.cashRegisterId,
    this.branchName = 'Cabang Utama',
    this.storageType = StorageContainerType.cashBox,
    this.storageLabel = 'Cash Box / Dompet',
    required this.openedAt,
    this.closedAt,
    this.sessionState = 'open',
    this.openingCash = 0.0,
    this.cashSalesNet = 0.0,
    this.otherCashIn = 0.0,
    this.adminCashTopup = 0.0,
    this.nonCashSalesTotal = 0.0,
    this.cashRefunds = 0.0,
    this.approvedCashExpenses = 0.0,
    this.unverifiedCashExpenses = 0.0,
    double? recognizedExpectedCash,
    double? provisionalExpectedAfterUnverified,
    this.cashierCountedCash,
    this.cashierReportedDeposit = 0.0,
    this.adminVerifiedDeposit = 0.0,
    this.recognizedDifference = 0.0,
    this.depositStatus = DepositStatus.unsubmitted,
    this.discrepancyStatus = DiscrepancyStatus.none,
    this.settlementStatus = SettlementStatus.unsettled,
    this.closeIdempotencyKey,
    this.notes = '',
    DateTime? updatedAt,
  })  : recognizedExpectedCash = recognizedExpectedCash ??
            (openingCash +
                cashSalesNet +
                otherCashIn +
                adminCashTopup -
                cashRefunds -
                approvedCashExpenses),
        provisionalExpectedAfterUnverified = provisionalExpectedAfterUnverified ??
            ((recognizedExpectedCash ??
                    (openingCash +
                        cashSalesNet +
                        otherCashIn +
                        adminCashTopup -
                        cashRefunds -
                        approvedCashExpenses)) -
                unverifiedCashExpenses),
        updatedAt = updatedAt ?? DateTime.now();

  bool get isOpen => sessionState == 'open';

  /// Total cash inflows before refunds, approved expenses, or deposits.
  double get totalRecognizedCashInflows =>
      openingCash + cashSalesNet + otherCashIn + adminCashTopup;

  /// Cash still expected in cashier custody (recognized by system minus verified Admin deposits).
  double get remainingRecognizedToDeposit =>
      (recognizedExpectedCash - adminVerifiedDeposit).clamp(0.0, double.infinity);

  /// Signed remaining gap before/after deposit (negative = over-deposited).
  double get signedRemainingRecognized => recognizedExpectedCash - adminVerifiedDeposit;

  /// Provisional expected remaining balance after considering unverified pending physical expenses.
  double get provisionalRemainingAfterUnverified =>
      (remainingRecognizedToDeposit - unverifiedCashExpenses);

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'session_code': sessionCode,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'terminal_id': terminalId,
        'shift_id': shiftId,
        'attendance_id': attendanceId,
        'cash_register_id': cashRegisterId,
        'branch_name': branchName,
        'storage_type': storageType,
        'storage_label': storageLabel,
        'opened_at': openedAt.toIso8601String(),
        'closed_at': closedAt?.toIso8601String(),
        'session_state': sessionState,
        'opening_cash': openingCash,
        'cash_sales_net': cashSalesNet,
        'other_cash_in': otherCashIn,
        'admin_cash_topup': adminCashTopup,
        'non_cash_sales_total': nonCashSalesTotal,
        'cash_refunds': cashRefunds,
        'approved_cash_expenses': approvedCashExpenses,
        'unverified_cash_expenses': unverifiedCashExpenses,
        'recognized_expected_cash': recognizedExpectedCash,
        'provisional_expected_after_unverified': provisionalExpectedAfterUnverified,
        'cashier_counted_cash': cashierCountedCash,
        'cashier_reported_deposit': cashierReportedDeposit,
        'admin_verified_deposit': adminVerifiedDeposit,
        'recognized_difference': recognizedDifference,
        'deposit_status': depositStatus,
        'discrepancy_status': discrepancyStatus,
        'settlement_status': settlementStatus,
        if (closeIdempotencyKey != null && closeIdempotencyKey!.trim().isNotEmpty)
          'close_idempotency_key': closeIdempotencyKey!.trim(),
        'notes': notes,
        'updated_at': updatedAt.toIso8601String(),
      };

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'session_code': sessionCode,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'terminal_id': terminalId,
        'shift_id': shiftId,
        'attendance_id': attendanceId,
        'cash_register_id': cashRegisterId,
        'branch_name': branchName,
        'storage_type': storageType,
        'storage_label': storageLabel,
        'opened_at': openedAt.toIso8601String(),
        'closed_at': closedAt?.toIso8601String(),
        'session_state': sessionState,
        'opening_cash': openingCash,
        'cash_sales_net': cashSalesNet,
        'other_cash_in': otherCashIn,
        'admin_cash_topup': adminCashTopup,
        'non_cash_sales_total': nonCashSalesTotal,
        'cash_refunds': cashRefunds,
        'approved_cash_expenses': approvedCashExpenses,
        'unverified_cash_expenses': unverifiedCashExpenses,
        'recognized_expected_cash': recognizedExpectedCash,
        'provisional_expected_after_unverified': provisionalExpectedAfterUnverified,
        'remaining_recognized_to_deposit': remainingRecognizedToDeposit,
        'provisional_remaining_after_unverified': provisionalRemainingAfterUnverified,
        'cashier_counted_cash': cashierCountedCash,
        'cashier_reported_deposit': cashierReportedDeposit,
        'admin_verified_deposit': adminVerifiedDeposit,
        'recognized_difference': recognizedDifference,
        'deposit_status': depositStatus,
        'discrepancy_status': discrepancyStatus,
        'settlement_status': settlementStatus,
        'notes': notes,
        'updated_at': updatedAt.toIso8601String(),
      };

  factory CashierAccountabilitySessionModel.fromMap(Map<String, dynamic> m) {
    return CashierAccountabilitySessionModel(
      id: (m['id'] as num?)?.toInt(),
      sessionCode: (m['session_code'] ?? '').toString(),
      cashierId: (m['cashier_id'] as num).toInt(),
      cashierName: (m['cashier_name'] ?? 'Kasir').toString(),
      terminalId: (m['terminal_id'] ?? 'ADMIN').toString(),
      shiftId: (m['shift_id'] as num?)?.toInt(),
      attendanceId: (m['attendance_id'] as num?)?.toInt(),
      cashRegisterId: (m['cash_register_id'] as num?)?.toInt(),
      branchName: (m['branch_name'] ?? 'Cabang Utama').toString(),
      storageType: (m['storage_type'] ?? StorageContainerType.cashBox).toString(),
      storageLabel: (m['storage_label'] ?? 'Cash Box').toString(),
      openedAt: DateTime.tryParse((m['opened_at'] ?? '').toString()) ?? DateTime.now(),
      closedAt: m['closed_at'] != null
          ? DateTime.tryParse(m['closed_at'].toString())
          : null,
      sessionState: (m['session_state'] ?? 'open').toString(),
      openingCash: (m['opening_cash'] as num?)?.toDouble() ?? 0.0,
      cashSalesNet: (m['cash_sales_net'] as num?)?.toDouble() ?? 0.0,
      otherCashIn: (m['other_cash_in'] as num?)?.toDouble() ?? 0.0,
      adminCashTopup: (m['admin_cash_topup'] as num?)?.toDouble() ?? 0.0,
      nonCashSalesTotal: (m['non_cash_sales_total'] as num?)?.toDouble() ?? 0.0,
      cashRefunds: (m['cash_refunds'] as num?)?.toDouble() ?? 0.0,
      approvedCashExpenses: (m['approved_cash_expenses'] as num?)?.toDouble() ?? 0.0,
      unverifiedCashExpenses: (m['unverified_cash_expenses'] as num?)?.toDouble() ?? 0.0,
      recognizedExpectedCash: (m['recognized_expected_cash'] as num?)?.toDouble(),
      provisionalExpectedAfterUnverified:
          (m['provisional_expected_after_unverified'] as num?)?.toDouble(),
      cashierCountedCash: (m['cashier_counted_cash'] as num?)?.toDouble(),
      cashierReportedDeposit:
          (m['cashier_reported_deposit'] as num?)?.toDouble() ?? 0.0,
      adminVerifiedDeposit: (m['admin_verified_deposit'] as num?)?.toDouble() ?? 0.0,
      recognizedDifference: (m['recognized_difference'] as num?)?.toDouble() ?? 0.0,
      depositStatus: (m['deposit_status'] ?? DepositStatus.unsubmitted).toString(),
      discrepancyStatus:
          (m['discrepancy_status'] ?? DiscrepancyStatus.none).toString(),
      settlementStatus:
          (m['settlement_status'] ?? SettlementStatus.unsettled).toString(),
      closeIdempotencyKey: m['close_idempotency_key'] as String?,
      notes: (m['notes'] ?? '').toString(),
      updatedAt:
          DateTime.tryParse((m['updated_at'] ?? '').toString()) ?? DateTime.now(),
    );
  }
}

class CashierDepositModel {
  final int? id;
  final String depositCode;
  final int accountabilitySessionId;
  final int cashierId;
  final String cashierName;
  final int? shiftId;
  final String terminalId;
  final String depositStage; // 'partial_mid_shift' | 'closing' | 'follow_up'
  final double reportedAmount;
  final double? verifiedAmount;
  final DateTime reportedAt;
  final DateTime? verifiedAt;
  final int? receivedByAdminId;
  final String receivedByAdminName;
  final String storageLocation;
  final String custodyHolderName;
  final String cashierNote;
  final String adminNote;
  final String evidencePhotoUuid;
  final String evidencePhotoPath;
  final String evidenceHash;
  final String verificationStatus; // 'pending_admin' | 'confirmed' | 'needs_review' | 'rejected'
  final String? idempotencyKey;
  final DateTime createdAt;

  CashierDepositModel({
    this.id,
    required this.depositCode,
    required this.accountabilitySessionId,
    required this.cashierId,
    required this.cashierName,
    this.shiftId,
    this.terminalId = 'ADMIN',
    this.depositStage = 'closing',
    required this.reportedAmount,
    this.verifiedAmount,
    required this.reportedAt,
    this.verifiedAt,
    this.receivedByAdminId,
    this.receivedByAdminName = '',
    this.storageLocation = '',
    this.custodyHolderName = '',
    this.cashierNote = '',
    this.adminNote = '',
    this.evidencePhotoUuid = '',
    this.evidencePhotoPath = '',
    this.evidenceHash = '',
    this.verificationStatus = 'pending_admin',
    this.idempotencyKey,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  bool get isConfirmed => verificationStatus == 'confirmed';
  bool get isPending => verificationStatus == 'pending_admin';

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'deposit_code': depositCode,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'shift_id': shiftId,
        'terminal_id': terminalId,
        'deposit_stage': depositStage,
        'reported_amount': reportedAmount,
        'verified_amount': verifiedAmount,
        'reported_at': reportedAt.toIso8601String(),
        'verified_at': verifiedAt?.toIso8601String(),
        'received_by_admin_id': receivedByAdminId,
        'received_by_admin_name': receivedByAdminName,
        'storage_location': storageLocation,
        'custody_holder_name': custodyHolderName,
        'cashier_note': cashierNote,
        'admin_note': adminNote,
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_photo_path': evidencePhotoPath,
        'evidence_hash': evidenceHash,
        'verification_status': verificationStatus,
        if (idempotencyKey != null && idempotencyKey!.trim().isNotEmpty)
          'idempotency_key': idempotencyKey!.trim(),
        'created_at': createdAt.toIso8601String(),
      };

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'deposit_code': depositCode,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'shift_id': shiftId,
        'terminal_id': terminalId,
        'deposit_stage': depositStage,
        'reported_amount': reportedAmount,
        'verified_amount': verifiedAmount,
        'reported_at': reportedAt.toIso8601String(),
        'verified_at': verifiedAt?.toIso8601String(),
        'received_by_admin_id': receivedByAdminId,
        'received_by_admin_name': receivedByAdminName,
        'storage_location': storageLocation,
        'custody_holder_name': custodyHolderName,
        'cashier_note': cashierNote,
        'admin_note': adminNote,
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_hash': evidenceHash,
        'verification_status': verificationStatus,
        'created_at': createdAt.toIso8601String(),
      };

  factory CashierDepositModel.fromMap(Map<String, dynamic> m) =>
      CashierDepositModel(
        id: (m['id'] as num?)?.toInt(),
        depositCode: (m['deposit_code'] ?? '').toString(),
        accountabilitySessionId:
            (m['accountability_session_id'] as num).toInt(),
        cashierId: (m['cashier_id'] as num).toInt(),
        cashierName: (m['cashier_name'] ?? 'Kasir').toString(),
        shiftId: (m['shift_id'] as num?)?.toInt(),
        terminalId: (m['terminal_id'] ?? 'ADMIN').toString(),
        depositStage: (m['deposit_stage'] ?? 'closing').toString(),
        reportedAmount: (m['reported_amount'] as num?)?.toDouble() ?? 0.0,
        verifiedAmount: (m['verified_amount'] as num?)?.toDouble(),
        reportedAt:
            DateTime.tryParse((m['reported_at'] ?? '').toString()) ?? DateTime.now(),
        verifiedAt: m['verified_at'] != null
            ? DateTime.tryParse(m['verified_at'].toString())
            : null,
        receivedByAdminId: (m['received_by_admin_id'] as num?)?.toInt(),
        receivedByAdminName: (m['received_by_admin_name'] ?? '').toString(),
        storageLocation: (m['storage_location'] ?? '').toString(),
        custodyHolderName: (m['custody_holder_name'] ?? '').toString(),
        cashierNote: (m['cashier_note'] ?? '').toString(),
        adminNote: (m['admin_note'] ?? '').toString(),
        evidencePhotoUuid: (m['evidence_photo_uuid'] ?? '').toString(),
        evidencePhotoPath: (m['evidence_photo_path'] ?? '').toString(),
        evidenceHash: (m['evidence_hash'] ?? '').toString(),
        verificationStatus:
            (m['verification_status'] ?? 'pending_admin').toString(),
        idempotencyKey: m['idempotency_key'] as String?,
        createdAt:
            DateTime.tryParse((m['created_at'] ?? '').toString()) ?? DateTime.now(),
      );
}

class CashierDiscrepancyCaseModel {
  final int? id;
  final String caseCode;
  final int accountabilitySessionId;
  final int cashierId;
  final String cashierName;
  final String discrepancyType; // 'shortage' | 'surplus'
  final String discrepancyStatus;
  final String settlementStatus;
  final String liabilityDecision;
  final bool liabilityConfirmed;
  final double initialDiscrepancyAmount;
  final double recognizedLiabilityAmount;
  final double paidAmount;
  final double adjustedAmount;
  final double remainingObligation;
  final String investigationCategory;
  final String investigationNote;
  final int? investigatedBy;
  final String investigatedByName;
  final DateTime? investigatedAt;
  final String adjustmentReason;
  final int? adjustedBy;
  final String adjustedByName;
  final DateTime? adjustedAt;
  final String evidencePhotoUuid;
  final String evidencePhotoPath;
  final String evidenceHash;
  final DateTime createdAt;
  final DateTime updatedAt;

  CashierDiscrepancyCaseModel({
    this.id,
    required this.caseCode,
    required this.accountabilitySessionId,
    required this.cashierId,
    required this.cashierName,
    required this.discrepancyType,
    this.discrepancyStatus = DiscrepancyStatus.underInvestigation,
    this.settlementStatus = SettlementStatus.unsettled,
    this.liabilityDecision = LiabilityDecision.pendingReview,
    this.liabilityConfirmed = false,
    required this.initialDiscrepancyAmount,
    this.recognizedLiabilityAmount = 0.0,
    this.paidAmount = 0.0,
    this.adjustedAmount = 0.0,
    double? remainingObligation,
    this.investigationCategory = '',
    this.investigationNote = '',
    this.investigatedBy,
    this.investigatedByName = '',
    this.investigatedAt,
    this.adjustmentReason = '',
    this.adjustedBy,
    this.adjustedByName = '',
    this.adjustedAt,
    this.evidencePhotoUuid = '',
    this.evidencePhotoPath = '',
    this.evidenceHash = '',
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : remainingObligation = remainingObligation ??
            (liabilityConfirmed
                ? (recognizedLiabilityAmount - paidAmount - adjustedAmount)
                    .clamp(0.0, double.infinity)
                : 0.0),
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'case_code': caseCode,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'discrepancy_type': discrepancyType,
        'discrepancy_status': discrepancyStatus,
        'settlement_status': settlementStatus,
        'liability_decision': liabilityDecision,
        'liability_confirmed': liabilityConfirmed ? 1 : 0,
        'initial_discrepancy_amount': initialDiscrepancyAmount,
        'recognized_liability_amount': recognizedLiabilityAmount,
        'paid_amount': paidAmount,
        'adjusted_amount': adjustedAmount,
        'remaining_obligation': remainingObligation,
        'investigation_category': investigationCategory,
        'investigation_note': investigationNote,
        'investigated_by': investigatedBy,
        'investigated_by_name': investigatedByName,
        'investigated_at': investigatedAt?.toIso8601String(),
        'adjustment_reason': adjustmentReason,
        'adjusted_by': adjustedBy,
        'adjusted_by_name': adjustedByName,
        'adjusted_at': adjustedAt?.toIso8601String(),
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_photo_path': evidencePhotoPath,
        'evidence_hash': evidenceHash,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'case_code': caseCode,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'discrepancy_type': discrepancyType,
        'discrepancy_status': discrepancyStatus,
        'settlement_status': settlementStatus,
        'liability_decision': liabilityDecision,
        'liability_confirmed': liabilityConfirmed,
        'initial_discrepancy_amount': initialDiscrepancyAmount,
        'recognized_liability_amount': recognizedLiabilityAmount,
        'paid_amount': paidAmount,
        'adjusted_amount': adjustedAmount,
        'remaining_obligation': remainingObligation,
        'investigation_category': investigationCategory,
        'investigation_note': investigationNote,
        'investigated_by_name': investigatedByName,
        'investigated_at': investigatedAt?.toIso8601String(),
        'adjustment_reason': adjustmentReason,
        'adjusted_by_name': adjustedByName,
        'adjusted_at': adjustedAt?.toIso8601String(),
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_hash': evidenceHash,
        'created_at': createdAt.toIso8601String(),
        'updated_at': updatedAt.toIso8601String(),
      };

  factory CashierDiscrepancyCaseModel.fromMap(Map<String, dynamic> m) =>
      CashierDiscrepancyCaseModel(
        id: (m['id'] as num?)?.toInt(),
        caseCode: (m['case_code'] ?? '').toString(),
        accountabilitySessionId:
            (m['accountability_session_id'] as num).toInt(),
        cashierId: (m['cashier_id'] as num).toInt(),
        cashierName: (m['cashier_name'] ?? 'Kasir').toString(),
        discrepancyType: (m['discrepancy_type'] ?? 'shortage').toString(),
        discrepancyStatus:
            (m['discrepancy_status'] ?? DiscrepancyStatus.underInvestigation)
                .toString(),
        settlementStatus:
            (m['settlement_status'] ?? SettlementStatus.unsettled).toString(),
        liabilityDecision:
            (m['liability_decision'] ?? LiabilityDecision.pendingReview)
                .toString(),
        liabilityConfirmed: m['liability_confirmed'] == true ||
            (m['liability_confirmed'] is num &&
                (m['liability_confirmed'] as num).toInt() == 1),
        initialDiscrepancyAmount:
            (m['initial_discrepancy_amount'] as num?)?.toDouble() ?? 0.0,
        recognizedLiabilityAmount:
            (m['recognized_liability_amount'] as num?)?.toDouble() ?? 0.0,
        paidAmount: (m['paid_amount'] as num?)?.toDouble() ?? 0.0,
        adjustedAmount: (m['adjusted_amount'] as num?)?.toDouble() ?? 0.0,
        remainingObligation:
            (m['remaining_obligation'] as num?)?.toDouble() ?? 0.0,
        investigationCategory: (m['investigation_category'] ?? '').toString(),
        investigationNote: (m['investigation_note'] ?? '').toString(),
        investigatedBy: (m['investigated_by'] as num?)?.toInt(),
        investigatedByName: (m['investigated_by_name'] ?? '').toString(),
        investigatedAt: m['investigated_at'] != null
            ? DateTime.tryParse(m['investigated_at'].toString())
            : null,
        adjustmentReason: (m['adjustment_reason'] ?? '').toString(),
        adjustedBy: (m['adjusted_by'] as num?)?.toInt(),
        adjustedByName: (m['adjusted_by_name'] ?? '').toString(),
        adjustedAt: m['adjusted_at'] != null
            ? DateTime.tryParse(m['adjusted_at'].toString())
            : null,
        evidencePhotoUuid: (m['evidence_photo_uuid'] ?? '').toString(),
        evidencePhotoPath: (m['evidence_photo_path'] ?? '').toString(),
        evidenceHash: (m['evidence_hash'] ?? '').toString(),
        createdAt:
            DateTime.tryParse((m['created_at'] ?? '').toString()) ?? DateTime.now(),
        updatedAt:
            DateTime.tryParse((m['updated_at'] ?? '').toString()) ?? DateTime.now(),
      );
}

class CashierShortagePaymentModel {
  final int? id;
  final String paymentCode;
  final int discrepancyCaseId;
  final int accountabilitySessionId;
  final int cashierId;
  final String cashierName;
  final double amount;
  final String paymentMethod;
  final int submittedByUserId;
  final String submittedByName;
  final DateTime submittedAt;
  final String confirmationStatus; // 'pending_admin' | 'confirmed' | 'rejected'
  final int? confirmedByAdminId;
  final String confirmedByAdminName;
  final DateTime? confirmedAt;
  final String evidencePhotoUuid;
  final String evidencePhotoPath;
  final String evidenceHash;
  final String note;
  final String? idempotencyKey;

  CashierShortagePaymentModel({
    this.id,
    required this.paymentCode,
    required this.discrepancyCaseId,
    required this.accountabilitySessionId,
    required this.cashierId,
    required this.cashierName,
    required this.amount,
    this.paymentMethod = 'tunai',
    required this.submittedByUserId,
    required this.submittedByName,
    required this.submittedAt,
    this.confirmationStatus = 'pending_admin',
    this.confirmedByAdminId,
    this.confirmedByAdminName = '',
    this.confirmedAt,
    this.evidencePhotoUuid = '',
    this.evidencePhotoPath = '',
    this.evidenceHash = '',
    this.note = '',
    this.idempotencyKey,
  });

  bool get isConfirmed => confirmationStatus == 'confirmed';
  bool get isPending => confirmationStatus == 'pending_admin';

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'payment_code': paymentCode,
        'discrepancy_case_id': discrepancyCaseId,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'amount': amount,
        'payment_method': paymentMethod,
        'submitted_by_user_id': submittedByUserId,
        'submitted_by_name': submittedByName,
        'submitted_at': submittedAt.toIso8601String(),
        'confirmation_status': confirmationStatus,
        'confirmed_by_admin_id': confirmedByAdminId,
        'confirmed_by_admin_name': confirmedByAdminName,
        'confirmed_at': confirmedAt?.toIso8601String(),
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_photo_path': evidencePhotoPath,
        'evidence_hash': evidenceHash,
        'note': note,
        if (idempotencyKey != null && idempotencyKey!.trim().isNotEmpty)
          'idempotency_key': idempotencyKey!.trim(),
      };

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'payment_code': paymentCode,
        'discrepancy_case_id': discrepancyCaseId,
        'accountability_session_id': accountabilitySessionId,
        'cashier_id': cashierId,
        'cashier_name': cashierName,
        'amount': amount,
        'payment_method': paymentMethod,
        'submitted_by_name': submittedByName,
        'submitted_at': submittedAt.toIso8601String(),
        'confirmation_status': confirmationStatus,
        'confirmed_by_admin_name': confirmedByAdminName,
        'confirmed_at': confirmedAt?.toIso8601String(),
        'evidence_photo_uuid': evidencePhotoUuid,
        'evidence_hash': evidenceHash,
        'note': note,
      };

  factory CashierShortagePaymentModel.fromMap(Map<String, dynamic> m) =>
      CashierShortagePaymentModel(
        id: (m['id'] as num?)?.toInt(),
        paymentCode: (m['payment_code'] ?? '').toString(),
        discrepancyCaseId: (m['discrepancy_case_id'] as num).toInt(),
        accountabilitySessionId:
            (m['accountability_session_id'] as num).toInt(),
        cashierId: (m['cashier_id'] as num).toInt(),
        cashierName: (m['cashier_name'] ?? 'Kasir').toString(),
        amount: (m['amount'] as num?)?.toDouble() ?? 0.0,
        paymentMethod: (m['payment_method'] ?? 'tunai').toString(),
        submittedByUserId: (m['submitted_by_user_id'] as num?)?.toInt() ?? 0,
        submittedByName: (m['submitted_by_name'] ?? '').toString(),
        submittedAt:
            DateTime.tryParse((m['submitted_at'] ?? '').toString()) ?? DateTime.now(),
        confirmationStatus:
            (m['confirmation_status'] ?? 'pending_admin').toString(),
        confirmedByAdminId: (m['confirmed_by_admin_id'] as num?)?.toInt(),
        confirmedByAdminName: (m['confirmed_by_admin_name'] ?? '').toString(),
        confirmedAt: m['confirmed_at'] != null
            ? DateTime.tryParse(m['confirmed_at'].toString())
            : null,
        evidencePhotoUuid: (m['evidence_photo_uuid'] ?? '').toString(),
        evidencePhotoPath: (m['evidence_photo_path'] ?? '').toString(),
        evidenceHash: (m['evidence_hash'] ?? '').toString(),
        note: (m['note'] ?? '').toString(),
        idempotencyKey: m['idempotency_key'] as String?,
      );
}

class CashierAccountabilityEventModel {
  final int? id;
  final int accountabilitySessionId;
  final String eventType;
  final int actorUserId;
  final String actorName;
  final int? confirmerUserId;
  final String confirmerName;
  final String referenceType;
  final String referenceId;
  final double amount;
  final String note;
  final DateTime createdAt;

  CashierAccountabilityEventModel({
    this.id,
    required this.accountabilitySessionId,
    required this.eventType,
    required this.actorUserId,
    required this.actorName,
    this.confirmerUserId,
    this.confirmerName = '',
    this.referenceType = '',
    this.referenceId = '',
    this.amount = 0.0,
    this.note = '',
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'accountability_session_id': accountabilitySessionId,
        'event_type': eventType,
        'actor_user_id': actorUserId,
        'actor_name': actorName,
        'confirmer_user_id': confirmerUserId,
        'confirmer_name': confirmerName,
        'reference_type': referenceType,
        'reference_id': referenceId,
        'amount': amount,
        'note': note,
        'created_at': createdAt.toIso8601String(),
      };

  factory CashierAccountabilityEventModel.fromMap(Map<String, dynamic> m) =>
      CashierAccountabilityEventModel(
        id: (m['id'] as num?)?.toInt(),
        accountabilitySessionId:
            (m['accountability_session_id'] as num).toInt(),
        eventType: (m['event_type'] ?? '').toString(),
        actorUserId: (m['actor_user_id'] as num?)?.toInt() ?? 0,
        actorName: (m['actor_name'] ?? '').toString(),
        confirmerUserId: (m['confirmer_user_id'] as num?)?.toInt(),
        confirmerName: (m['confirmer_name'] ?? '').toString(),
        referenceType: (m['reference_type'] ?? '').toString(),
        referenceId: (m['reference_id'] ?? '').toString(),
        amount: (m['amount'] as num?)?.toDouble() ?? 0.0,
        note: (m['note'] ?? '').toString(),
        createdAt:
            DateTime.tryParse((m['created_at'] ?? '').toString()) ?? DateTime.now(),
      );
}

class EvidencePhotoModel {
  final int? id;
  final String photoUuid;
  final String sha256Hex;
  final String filePath;
  final int sizeBytes;
  final String sourceOrigin; // 'admin' | 'staff_terminal'
  final int uploadedById;
  final String uploadedByName;
  final String terminalId;
  final int? accountabilitySessionId;
  final String linkedType; // EvidenceLinkType
  final String linkedId;
  final String caption;
  final String? idempotencyKey;
  final DateTime createdAt;

  EvidencePhotoModel({
    this.id,
    required this.photoUuid,
    required this.sha256Hex,
    required this.filePath,
    required this.sizeBytes,
    this.sourceOrigin = 'admin',
    required this.uploadedById,
    required this.uploadedByName,
    this.terminalId = 'ADMIN',
    this.accountabilitySessionId,
    required this.linkedType,
    this.linkedId = '',
    this.caption = '',
    this.idempotencyKey,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'photo_uuid': photoUuid,
        'sha256_hex': sha256Hex,
        'file_path': filePath,
        'size_bytes': sizeBytes,
        'source_origin': sourceOrigin,
        'uploaded_by_id': uploadedById,
        'uploaded_by_name': uploadedByName,
        'terminal_id': terminalId,
        'accountability_session_id': accountabilitySessionId,
        'linked_type': linkedType,
        'linked_id': linkedId,
        'caption': caption,
        if (idempotencyKey != null && idempotencyKey!.trim().isNotEmpty)
          'idempotency_key': idempotencyKey!.trim(),
        'created_at': createdAt.toIso8601String(),
      };

  factory EvidencePhotoModel.fromMap(Map<String, dynamic> m) =>
      EvidencePhotoModel(
        id: (m['id'] as num?)?.toInt(),
        photoUuid: (m['photo_uuid'] ?? '').toString(),
        sha256Hex: (m['sha256_hex'] ?? '').toString(),
        filePath: (m['file_path'] ?? '').toString(),
        sizeBytes: (m['size_bytes'] as num?)?.toInt() ?? 0,
        sourceOrigin: (m['source_origin'] ?? 'admin').toString(),
        uploadedById: (m['uploaded_by_id'] as num?)?.toInt() ?? 0,
        uploadedByName: (m['uploaded_by_name'] ?? '').toString(),
        terminalId: (m['terminal_id'] ?? 'ADMIN').toString(),
        accountabilitySessionId: (m['accountability_session_id'] as num?)?.toInt(),
        linkedType: (m['linked_type'] ?? '').toString(),
        linkedId: (m['linked_id'] ?? '').toString(),
        caption: (m['caption'] ?? '').toString(),
        idempotencyKey: m['idempotency_key'] as String?,
        createdAt:
            DateTime.tryParse((m['created_at'] ?? '').toString()) ?? DateTime.now(),
      );
}
