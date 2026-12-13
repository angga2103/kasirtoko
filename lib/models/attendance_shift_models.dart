import 'attendance.dart';
import 'cashier_accountability.dart';
import 'shift.dart';
import 'user.dart';

class StoreAttendanceShiftPolicy {
  final String attendanceRequiredBeforeShift;
  final String shiftStartHour;
  final int lateGraceMinutes;
  final String workEndHour;
  final bool requireSelfieForStaff;
  final bool shiftRequireCloseBeforeCheckout;
  final int? storeUtcOffsetMinutes;
  final String drawerMode;

  const StoreAttendanceShiftPolicy({
    this.attendanceRequiredBeforeShift = AttendancePolicyMode.strict,
    this.shiftStartHour = '08:00',
    this.lateGraceMinutes = 0,
    this.workEndHour = '17:00',
    this.requireSelfieForStaff = true,
    this.shiftRequireCloseBeforeCheckout = true,
    this.storeUtcOffsetMinutes,
    this.drawerMode = 'SHARED_DRAWER',
  });
}

class CollectiveAttendanceEntryInput {
  final int employeeId;
  final String type; // 'masuk' | 'pulang'
  final String? status; // Optional override: 'tepat_waktu', 'terlambat', 'izin', 'sakit'
  final DateTime? effectiveTimestamp;
  final String notes;

  const CollectiveAttendanceEntryInput({
    required this.employeeId,
    this.type = 'masuk',
    this.status,
    this.effectiveTimestamp,
    this.notes = '',
  });
}

enum CollectiveAttendanceItemOutcome {
  created,
  skippedAlreadyPresent,
  skippedNoCheckIn,
  blockedOpenShift,
  error,
}

class CollectiveAttendanceItemResult {
  final int employeeId;
  final String employeeName;
  final String type;
  final CollectiveAttendanceItemOutcome outcome;
  final int? attendanceId;
  final String workDate;
  final String message;

  const CollectiveAttendanceItemResult({
    required this.employeeId,
    required this.employeeName,
    required this.type,
    required this.outcome,
    this.attendanceId,
    this.workDate = '',
    required this.message,
  });

  bool get isSuccess => outcome == CollectiveAttendanceItemOutcome.created;
  bool get isSkipped =>
      outcome == CollectiveAttendanceItemOutcome.skippedAlreadyPresent ||
      outcome == CollectiveAttendanceItemOutcome.skippedNoCheckIn;
  bool get isFailed =>
      outcome == CollectiveAttendanceItemOutcome.blockedOpenShift ||
      outcome == CollectiveAttendanceItemOutcome.error;
}

class CollectiveAttendanceBatchResult {
  final bool atomic;
  final bool rolledBack;
  final int totalRequested;
  final int createdCount;
  final int skippedCount;
  final int failedCount;
  final List<CollectiveAttendanceItemResult> items;

  const CollectiveAttendanceBatchResult({
    required this.atomic,
    required this.rolledBack,
    required this.totalRequested,
    required this.createdCount,
    required this.skippedCount,
    required this.failedCount,
    required this.items,
  });

  bool get allSucceeded =>
      !rolledBack && createdCount == totalRequested && failedCount == 0;
}

class SharedDrawerCashierBreakdown {
  final int shiftId;
  final int cashierId;
  final String cashierName;
  final int? attendanceId;
  final String terminalId;
  final int? accountabilitySessionId;
  final int trxCount;
  final double totalSales;
  final double cashSales;
  final double qrisSales;
  final double transferSales;
  final double kasbonSales;
  final double creditUsed;

  const SharedDrawerCashierBreakdown({
    required this.shiftId,
    required this.cashierId,
    required this.cashierName,
    this.attendanceId,
    required this.terminalId,
    this.accountabilitySessionId,
    required this.trxCount,
    required this.totalSales,
    required this.cashSales,
    required this.qrisSales,
    required this.transferSales,
    required this.kasbonSales,
    required this.creditUsed,
  });
}

class OperationalCategory {
  static const String absent = 'absent';
  static const String excused = 'excused';
  static const String presentNoShiftCashier = 'present_no_shift';
  static const String workingNonShift = 'working_non_shift';
  static const String activeCashierShift = 'active_cashier_shift';
  static const String closedShiftPendingCheckout = 'closed_shift_pending_checkout';
  static const String checkedOutDone = 'checked_out_done';
}

class DailyEmployeeOperationalStatus {
  final UserModel employee;
  final AttendanceModel? checkIn;
  final AttendanceModel? checkOut;
  final ShiftModel? activeShift;
  final List<ShiftModel> closedShiftsToday;
  final CashierAccountabilitySessionModel? activeAccountability;
  final double todaySalesTotal;
  final int todayTrxCount;
  final bool isShiftCapableRole;
  final bool forgotCheckoutAlert;
  final bool forgotCloseShiftAlert;
  final String operationalCategory;

  const DailyEmployeeOperationalStatus({
    required this.employee,
    this.checkIn,
    this.checkOut,
    this.activeShift,
    this.closedShiftsToday = const [],
    this.activeAccountability,
    this.todaySalesTotal = 0.0,
    this.todayTrxCount = 0,
    required this.isShiftCapableRole,
    this.forgotCheckoutAlert = false,
    this.forgotCloseShiftAlert = false,
    required this.operationalCategory,
  });

  bool get isPresent => checkIn != null && !checkIn!.isExcusedLeave;
  bool get isAbsent => checkIn == null;
  bool get isExcused => checkIn != null && checkIn!.isExcusedLeave;
  bool get isLate => checkIn != null && checkIn!.isLate;
  bool get hasOpenShift => activeShift != null && activeShift!.isOpen;
  bool get hasCheckedOut => checkOut != null;
}

class DailyOperationsDashboardSnapshot {
  final String workDate;
  final StoreAttendanceShiftPolicy policy;
  final int totalEmployees;
  final int presentCount;
  final int absentCount;
  final int excusedCount;
  final int lateCount;
  final int nonShiftWorkingCount;
  final int activeCashierShiftsCount;
  final int closedCashierShiftsCount;
  final int notCheckedOutCount;
  final List<DailyEmployeeOperationalStatus> employees;
  final List<ShiftModel> activeShifts;
  final List<ShiftModel> closedShiftsToday;
  final Map<int, List<SharedDrawerCashierBreakdown>> sharedShiftBreakdowns;

  const DailyOperationsDashboardSnapshot({
    required this.workDate,
    required this.policy,
    required this.totalEmployees,
    required this.presentCount,
    required this.absentCount,
    required this.excusedCount,
    required this.lateCount,
    required this.nonShiftWorkingCount,
    required this.activeCashierShiftsCount,
    required this.closedCashierShiftsCount,
    required this.notCheckedOutCount,
    required this.employees,
    required this.activeShifts,
    required this.closedShiftsToday,
    required this.sharedShiftBreakdowns,
  });
}
