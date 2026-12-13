import '../utils/work_date_helper.dart';

class ShiftCloseReason {
  static const String normal = 'normal';
  static const String adminForceClose = 'admin_force_close';
  static const String endOfDay = 'end_of_day';
}

class ShiftModel {
  final int? id;
  final int cashierId;
  final String cashierName;
  final int? attendanceId; // Strictly bound to the opening cashier's check-in attendance
  final String workDate;
  final String terminalId;
  final int cashRegisterId;
  final String drawerMode; // 'SHARED_DRAWER' | 'INDIVIDUAL_DRAWER'
  final DateTime startTime;
  final DateTime? endTime;
  final double startingCash;
  final double totalSalesCash;
  final double totalSalesQris;
  final double totalSalesTransfer;
  final double totalSalesKasbon;
  final double totalSalesCredit;
  final double totalCashIn;
  final double totalCashOut;
  final double totalReturnCash;
  final double? actualCash;
  final double? difference;
  final String status; // 'open', 'closed'
  final String note;
  final int? openedByUserId;
  final String openedByUserName;
  final int? closedByUserId;
  final String closedByUserName;
  final String closeReason;

  ShiftModel({
    this.id,
    required this.cashierId,
    required this.cashierName,
    this.attendanceId,
    String? workDate,
    this.terminalId = 'ADMIN',
    this.cashRegisterId = 1,
    this.drawerMode = 'SHARED_DRAWER',
    required this.startTime,
    this.endTime,
    required this.startingCash,
    this.totalSalesCash = 0.0,
    this.totalSalesQris = 0.0,
    this.totalSalesTransfer = 0.0,
    this.totalSalesKasbon = 0.0,
    this.totalSalesCredit = 0.0,
    this.totalCashIn = 0.0,
    this.totalCashOut = 0.0,
    this.totalReturnCash = 0.0,
    this.actualCash,
    this.difference,
    this.status = 'open',
    this.note = '',
    int? openedByUserId,
    String? openedByUserName,
    this.closedByUserId,
    this.closedByUserName = '',
    this.closeReason = ShiftCloseReason.normal,
  })  : workDate = (workDate != null && workDate.trim().isNotEmpty)
            ? workDate.trim()
            : WorkDateHelper.resolveWorkDate(startTime),
        openedByUserId = openedByUserId ?? cashierId,
        openedByUserName = (openedByUserName != null && openedByUserName.trim().isNotEmpty)
            ? openedByUserName.trim()
            : cashierName;

  double get expectedCash =>
      startingCash + totalSalesCash + totalCashIn - totalCashOut - totalReturnCash;

  double get totalAllSales =>
      totalSalesCash + totalSalesQris + totalSalesTransfer + totalSalesKasbon + totalSalesCredit;

  bool get isOpen => status == 'open';

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'cashier_id': cashierId,
      'cashier_name': cashierName,
      'attendance_id': attendanceId,
      'work_date': workDate,
      'terminal_id': terminalId,
      'cash_register_id': cashRegisterId,
      'drawer_mode': drawerMode,
      'start_time': startTime.toIso8601String(),
      'end_time': endTime?.toIso8601String(),
      'starting_cash': startingCash,
      'total_sales_cash': totalSalesCash,
      'total_sales_qris': totalSalesQris,
      'total_sales_transfer': totalSalesTransfer,
      'total_sales_kasbon': totalSalesKasbon,
      'total_sales_credit': totalSalesCredit,
      'total_cash_in': totalCashIn,
      'total_cash_out': totalCashOut,
      'total_return_cash': totalReturnCash,
      'actual_cash': actualCash,
      'difference': difference,
      'status': status,
      'note': note,
      'opened_by_user_id': openedByUserId,
      'opened_by_user_name': openedByUserName,
      'closed_by_user_id': closedByUserId,
      'closed_by_user_name': closedByUserName,
      'close_reason': closeReason,
    };
  }

  factory ShiftModel.fromMap(Map<String, dynamic> map) {
    final rawTerm = (map['terminal_id'] ?? '').toString().trim();
    final start = DateTime.parse(map['start_time'].toString());
    final wd = (map['work_date'] ?? '').toString().trim();
    final cId = (map['cashier_id'] as num?)?.toInt() ?? 1;
    final cName = (map['cashier_name'] ?? 'Kasir').toString();
    final rawOpenedName = (map['opened_by_user_name'] ?? '').toString().trim();
    return ShiftModel(
      id: (map['id'] as num?)?.toInt(),
      cashierId: cId,
      cashierName: cName,
      attendanceId: (map['attendance_id'] as num?)?.toInt(),
      workDate: wd.isNotEmpty ? wd : WorkDateHelper.resolveWorkDate(start),
      terminalId: rawTerm.isNotEmpty ? rawTerm : 'ADMIN',
      cashRegisterId: (map['cash_register_id'] as num?)?.toInt() ?? 1,
      drawerMode: (map['drawer_mode'] ?? 'SHARED_DRAWER').toString(),
      startTime: start,
      endTime: map['end_time'] != null ? DateTime.parse(map['end_time'].toString()) : null,
      startingCash: (map['starting_cash'] as num).toDouble(),
      totalSalesCash: (map['total_sales_cash'] as num?)?.toDouble() ?? 0.0,
      totalSalesQris: (map['total_sales_qris'] as num?)?.toDouble() ?? 0.0,
      totalSalesTransfer: (map['total_sales_transfer'] as num?)?.toDouble() ?? 0.0,
      totalSalesKasbon: (map['total_sales_kasbon'] as num?)?.toDouble() ?? 0.0,
      totalSalesCredit: (map['total_sales_credit'] as num?)?.toDouble() ?? 0.0,
      totalCashIn: (map['total_cash_in'] as num?)?.toDouble() ?? 0.0,
      totalCashOut: (map['total_cash_out'] as num?)?.toDouble() ?? 0.0,
      totalReturnCash: (map['total_return_cash'] as num?)?.toDouble() ?? 0.0,
      actualCash: (map['actual_cash'] as num?)?.toDouble(),
      difference: (map['difference'] as num?)?.toDouble(),
      status: (map['status'] ?? 'open').toString(),
      note: (map['note'] ?? '').toString(),
      openedByUserId: (map['opened_by_user_id'] as num?)?.toInt() ?? cId,
      openedByUserName: rawOpenedName.isNotEmpty ? rawOpenedName : cName,
      closedByUserId: (map['closed_by_user_id'] as num?)?.toInt(),
      closedByUserName: (map['closed_by_user_name'] ?? '').toString(),
      closeReason: (map['close_reason'] ?? ShiftCloseReason.normal).toString(),
    );
  }
}
