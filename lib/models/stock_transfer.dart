class TransferTypes {
  static const String transferOut = 'transfer_out';
  static const String transferIn = 'transfer_in';
  static const String internalOut = 'internal_out';

  static String label(String type) {
    switch (type) {
      case transferOut:
        return 'Kirim ke Cabang';
      case transferIn:
        return 'Terima dari Cabang';
      case internalOut:
        return 'Pemakaian Internal';
      default:
        return type;
    }
  }
}

class TransferStatuses {
  static const String sent = 'dikirim';
  static const String received = 'diterima';
  static const String partialReceived = 'diterima_sebagian';
  static const String completed = 'selesai';
  static const String cancelled = 'dibatalkan';

  static String label(String status) {
    switch (status) {
      case sent:
        return 'DIKIRIM';
      case received:
        return 'DITERIMA';
      case partialReceived:
        return 'DITERIMA SEBAGIAN';
      case completed:
        return 'SELESAI';
      case cancelled:
        return 'DIBATALKAN';
      default:
        return status.toUpperCase();
    }
  }
}

class StoreBranchModel {
  final int? id;
  final String branchCode;
  final String branchName;
  final String phone;
  final String address;
  final bool isActive;
  final DateTime createdAt;

  StoreBranchModel({
    this.id,
    this.branchCode = '',
    required this.branchName,
    this.phone = '',
    this.address = '',
    this.isActive = true,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'branch_code': branchCode,
        'branch_name': branchName,
        'phone': phone,
        'address': address,
        'is_active': isActive ? 1 : 0,
        'created_at': createdAt.toIso8601String(),
      };

  factory StoreBranchModel.fromMap(Map<String, dynamic> map) {
    return StoreBranchModel(
      id: map['id'] as int?,
      branchCode: (map['branch_code'] ?? '').toString(),
      branchName: (map['branch_name'] ?? '').toString(),
      phone: (map['phone'] ?? '').toString(),
      address: (map['address'] ?? '').toString(),
      isActive: (map['is_active'] ?? 1) == 1,
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ?? DateTime.now(),
    );
  }
}

class StockTransferItemModel {
  final int? id;
  final int? transferId;
  final int? productId;
  final String productSku;
  final String productBarcode;
  final String productName;
  final String category;
  final String unitName;
  final double conversionFactor;
  final double qtySent;
  final double qtyReceivedGood;
  final double qtyDamaged;
  final double qtyMissing;
  final double costPrice; // Always normalized per BASE unit
  final double sellingPrice; // Selling price in base unit
  final String baseUnit; // Base unit name for accurate cross-branch product creation
  final String itemNote;

  StockTransferItemModel({
    this.id,
    this.transferId,
    this.productId,
    this.productSku = '',
    this.productBarcode = '',
    required this.productName,
    this.category = 'Umum',
    this.unitName = 'Pcs',
    this.conversionFactor = 1.0,
    this.qtySent = 0.0,
    this.qtyReceivedGood = 0.0,
    this.qtyDamaged = 0.0,
    this.qtyMissing = 0.0,
    this.costPrice = 0.0,
    this.sellingPrice = 0.0,
    this.baseUnit = 'Pcs',
    this.itemNote = '',
  });

  double get baseQtySent => qtySent * conversionFactor;
  double get baseQtyReceivedGood => qtyReceivedGood * conversionFactor;
  double get baseQtyDamaged => qtyDamaged * conversionFactor;
  double get baseQtyMissing => qtyMissing * conversionFactor;

  StockTransferItemModel copyWith({
    int? id,
    int? transferId,
    int? productId,
    String? productSku,
    String? productBarcode,
    String? productName,
    String? category,
    String? unitName,
    double? conversionFactor,
    double? qtySent,
    double? qtyReceivedGood,
    double? qtyDamaged,
    double? qtyMissing,
    double? costPrice,
    double? sellingPrice,
    String? baseUnit,
    String? itemNote,
  }) {
    return StockTransferItemModel(
      id: id ?? this.id,
      transferId: transferId ?? this.transferId,
      productId: productId ?? this.productId,
      productSku: productSku ?? this.productSku,
      productBarcode: productBarcode ?? this.productBarcode,
      productName: productName ?? this.productName,
      category: category ?? this.category,
      unitName: unitName ?? this.unitName,
      conversionFactor: conversionFactor ?? this.conversionFactor,
      qtySent: qtySent ?? this.qtySent,
      qtyReceivedGood: qtyReceivedGood ?? this.qtyReceivedGood,
      qtyDamaged: qtyDamaged ?? this.qtyDamaged,
      qtyMissing: qtyMissing ?? this.qtyMissing,
      costPrice: costPrice ?? this.costPrice,
      sellingPrice: sellingPrice ?? this.sellingPrice,
      baseUnit: baseUnit ?? this.baseUnit,
      itemNote: itemNote ?? this.itemNote,
    );
  }

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        if (transferId != null) 'transfer_id': transferId,
        'product_id': productId,
        'product_sku': productSku,
        'product_barcode': productBarcode,
        'product_name': productName,
        'category': category,
        'unit_name': unitName,
        'conversion_factor': conversionFactor,
        'qty_sent': qtySent,
        'qty_received_good': qtyReceivedGood,
        'qty_damaged': qtyDamaged,
        'qty_missing': qtyMissing,
        'cost_price': costPrice,
        'selling_price': sellingPrice,
        'base_unit': baseUnit,
        'item_note': itemNote,
      };

  factory StockTransferItemModel.fromMap(Map<String, dynamic> map) {
    return StockTransferItemModel(
      id: map['id'] as int?,
      transferId: map['transfer_id'] as int?,
      productId: map['product_id'] as int?,
      productSku: (map['product_sku'] ?? '').toString(),
      productBarcode: (map['product_barcode'] ?? '').toString(),
      productName: (map['product_name'] ?? '').toString(),
      category: (map['category'] ?? 'Umum').toString(),
      unitName: (map['unit_name'] ?? 'Pcs').toString(),
      conversionFactor: (map['conversion_factor'] as num?)?.toDouble() ?? 1.0,
      qtySent: (map['qty_sent'] as num?)?.toDouble() ?? 0.0,
      qtyReceivedGood: (map['qty_received_good'] as num?)?.toDouble() ?? 0.0,
      qtyDamaged: (map['qty_damaged'] as num?)?.toDouble() ?? 0.0,
      qtyMissing: (map['qty_missing'] as num?)?.toDouble() ?? 0.0,
      costPrice: (map['cost_price'] as num?)?.toDouble() ?? 0.0,
      sellingPrice: (map['selling_price'] as num?)?.toDouble() ?? 0.0,
      baseUnit: (map['base_unit'] ?? 'Pcs').toString(),
      itemNote: (map['item_note'] ?? '').toString(),
    );
  }
}

class StockTransferModel {
  final int? id;
  final String transferUuid;
  final String docNumber;
  final String transferType; // TransferTypes
  final String sourceBranchName;
  final String sourceBranchPhone;
  final String targetBranchName;
  final String targetBranchPhone;
  final String targetBranchAddress;
  final String driverName;
  final String vehicleNumber;
  final String status; // TransferStatuses
  final String packetChecksum;
  final bool ackApplied;
  final String discrepancyNote;
  final String note;
  final int createdById;
  final String createdByName;
  final int? sentById;
  final String sentByName;
  final int? receivedById;
  final String receivedByName;
  final int? voidedById;
  final String voidedByName;
  final String voidReason;
  final DateTime createdAt;
  final DateTime? sentAt;
  final DateTime? receivedAt;
  final DateTime? voidedAt;
  List<StockTransferItemModel> items;

  StockTransferModel({
    this.id,
    required this.transferUuid,
    required this.docNumber,
    required this.transferType,
    this.sourceBranchName = '',
    this.sourceBranchPhone = '',
    this.targetBranchName = '',
    this.targetBranchPhone = '',
    this.targetBranchAddress = '',
    this.driverName = '',
    this.vehicleNumber = '',
    this.status = TransferStatuses.sent,
    this.packetChecksum = '',
    this.ackApplied = false,
    this.discrepancyNote = '',
    this.note = '',
    this.createdById = 1,
    this.createdByName = 'Admin',
    this.sentById,
    this.sentByName = '',
    this.receivedById,
    this.receivedByName = '',
    this.voidedById,
    this.voidedByName = '',
    this.voidReason = '',
    DateTime? createdAt,
    this.sentAt,
    this.receivedAt,
    this.voidedAt,
    List<StockTransferItemModel>? items,
  })  : createdAt = createdAt ?? DateTime.now(),
        items = items ?? [];

  bool get isVoided => status == TransferStatuses.cancelled;
  bool get hasDiscrepancy => items.any((i) => i.qtyDamaged > 0.0001 || i.qtyMissing > 0.0001);

  double get totalCostValue => items.fold(
        0.0,
        (sum, i) =>
            sum +
            ((transferType == TransferTypes.transferIn ? i.baseQtyReceivedGood : i.baseQtySent) *
                i.costPrice),
      );

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'transfer_uuid': transferUuid,
        'doc_number': docNumber,
        'transfer_type': transferType,
        'source_branch_name': sourceBranchName,
        'source_branch_phone': sourceBranchPhone,
        'target_branch_name': targetBranchName,
        'target_branch_phone': targetBranchPhone,
        'target_branch_address': targetBranchAddress,
        'driver_name': driverName,
        'vehicle_number': vehicleNumber,
        'status': status,
        'packet_checksum': packetChecksum,
        'ack_applied': ackApplied ? 1 : 0,
        'discrepancy_note': discrepancyNote,
        'note': note,
        'created_by_id': createdById,
        'created_by_name': createdByName,
        if (sentById != null) 'sent_by_id': sentById,
        'sent_by_name': sentByName,
        if (receivedById != null) 'received_by_id': receivedById,
        'received_by_name': receivedByName,
        if (voidedById != null) 'voided_by_id': voidedById,
        'voided_by_name': voidedByName,
        'void_reason': voidReason,
        'created_at': createdAt.toIso8601String(),
        'sent_at': sentAt?.toIso8601String(),
        'received_at': receivedAt?.toIso8601String(),
        'voided_at': voidedAt?.toIso8601String(),
      };

  factory StockTransferModel.fromMap(Map<String, dynamic> map) {
    return StockTransferModel(
      id: map['id'] as int?,
      transferUuid: (map['transfer_uuid'] ?? '').toString(),
      docNumber: (map['doc_number'] ?? '').toString(),
      transferType: (map['transfer_type'] ?? TransferTypes.transferOut).toString(),
      sourceBranchName: (map['source_branch_name'] ?? '').toString(),
      sourceBranchPhone: (map['source_branch_phone'] ?? '').toString(),
      targetBranchName: (map['target_branch_name'] ?? '').toString(),
      targetBranchPhone: (map['target_branch_phone'] ?? '').toString(),
      targetBranchAddress: (map['target_branch_address'] ?? '').toString(),
      driverName: (map['driver_name'] ?? '').toString(),
      vehicleNumber: (map['vehicle_number'] ?? '').toString(),
      status: (map['status'] ?? TransferStatuses.sent).toString(),
      packetChecksum: (map['packet_checksum'] ?? '').toString(),
      ackApplied: (map['ack_applied'] ?? 0) == 1,
      discrepancyNote: (map['discrepancy_note'] ?? '').toString(),
      note: (map['note'] ?? '').toString(),
      createdById: (map['created_by_id'] as num?)?.toInt() ?? 1,
      createdByName: (map['created_by_name'] ?? 'Admin').toString(),
      sentById: (map['sent_by_id'] as num?)?.toInt(),
      sentByName: (map['sent_by_name'] ?? '').toString(),
      receivedById: (map['received_by_id'] as num?)?.toInt(),
      receivedByName: (map['received_by_name'] ?? '').toString(),
      voidedById: (map['voided_by_id'] as num?)?.toInt(),
      voidedByName: (map['voided_by_name'] ?? '').toString(),
      voidReason: (map['void_reason'] ?? '').toString(),
      createdAt: DateTime.tryParse((map['created_at'] ?? '').toString()) ?? DateTime.now(),
      sentAt: map['sent_at'] != null ? DateTime.tryParse(map['sent_at'].toString()) : null,
      receivedAt: map['received_at'] != null ? DateTime.tryParse(map['received_at'].toString()) : null,
      voidedAt: map['voided_at'] != null ? DateTime.tryParse(map['voided_at'].toString()) : null,
    );
  }
}
