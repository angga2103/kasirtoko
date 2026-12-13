import 'package:flutter/foundation.dart';
import '../database/attendance_shift_dao.dart';
import '../database/db_helper.dart';
import '../models/attendance.dart';
import '../models/attendance_shift_models.dart';
import '../models/shift.dart';
import '../models/user.dart';
import '../utils/work_date_helper.dart';

class EmployeeDisciplineSummary {
  final int employeeId;
  final String employeeName;
  final int totalPresent;
  final int onTimeCount;
  final int lateCount;
  final int totalLateMinutes;

  EmployeeDisciplineSummary({
    required this.employeeId,
    required this.employeeName,
    required this.totalPresent,
    required this.onTimeCount,
    required this.lateCount,
    required this.totalLateMinutes,
  });

  double get disciplineRate =>
      totalPresent > 0 ? (onTimeCount / totalPresent) * 100 : 100.0;
}

class AttendanceProvider extends ChangeNotifier {
  final AttendanceShiftDao _dao;

  AttendanceProvider({AttendanceShiftDao? dao})
      : _dao = dao ?? AttendanceShiftDao();

  List<AttendanceModel> _attendances = [];
  DailyOperationsDashboardSnapshot? _dailySnapshot;
  String _selectedWorkDate = WorkDateHelper.resolveWorkDate(DateTime.now());
  CollectiveAttendanceBatchResult? _lastCollectiveResult;
  bool _isLoading = false;
  bool _isSavingCollective = false;

  List<AttendanceModel> get attendances => _attendances;
  DailyOperationsDashboardSnapshot? get dailySnapshot => _dailySnapshot;
  String get selectedWorkDate => _selectedWorkDate;
  CollectiveAttendanceBatchResult? get lastCollectiveResult => _lastCollectiveResult;
  bool get isLoading => _isLoading;
  bool get isSavingCollective => _isSavingCollective;

  Future<void> loadAttendances({
    String? workDate,
    int limit = 300,
    bool includeDashboardSnapshot = true,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      if (workDate != null && workDate.trim().isNotEmpty) {
        _selectedWorkDate = workDate.trim();
      }
      _attendances = await DatabaseHelper.instance.getRecentAttendances(limit: limit);
      if (includeDashboardSnapshot) {
        _dailySnapshot = await _dao.getDailyOperationsDashboardSnapshot(
          workDate: _selectedWorkDate,
        );
      }
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> loadDailyOperationsDashboard({String? workDate}) async {
    if (workDate != null && workDate.trim().isNotEmpty) {
      _selectedWorkDate = workDate.trim();
    }
    _isLoading = true;
    notifyListeners();
    try {
      _dailySnapshot = await _dao.getDailyOperationsDashboardSnapshot(
        workDate: _selectedWorkDate,
      );
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<({
    AttendanceModel? activeCheckIn,
    AttendanceModel? todayCheckOut,
    ShiftModel? activeShift,
    StoreAttendanceShiftPolicy policy,
  })> getEmployeeCurrentStatus(int employeeId, {DateTime? now}) {
    return _dao.getEmployeeCurrentStatus(employeeId, now: now);
  }

  Future<String?> validateAttendanceAttempt({
    required int employeeId,
    required String type,
    DateTime? timestamp,
    bool overrideOpenShiftOnCheckout = false,
  }) async {
    final now = timestamp ?? DateTime.now();
    final db = await DatabaseHelper.instance.database;
    final policy = await AttendanceShiftDao.getPolicyTxn(db);
    final maxSys = await DatabaseHelper.instance.getMaxSystemActivityTimestamp();
    if (maxSys != null && now.isBefore(maxSys.subtract(const Duration(minutes: 2)))) {
      return 'Waktu perangkat mundur dari aktivitas terakhir di sistem. Sinkronkan jam perangkat terlebih dahulu.';
    }

    final todayWd = WorkDateHelper.resolveWorkDate(
      now,
      storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
    );

    if (type == 'masuk') {
      final existingIn = await AttendanceShiftDao.findCheckInOnWorkDateTxn(
        db,
        employeeId,
        todayWd,
        includeExcusedLeave: true,
      );
      if (existingIn != null) {
        final hhmm =
            '${existingIn.timestamp.hour.toString().padLeft(2, '0')}:${existingIn.timestamp.minute.toString().padLeft(2, '0')}';
        return 'Anda sudah absen MASUK hari ini pukul $hhmm. Tidak diperbolehkan absen masuk dua kali.';
      }
      return null;
    }

    if (type == 'pulang') {
      final activeIn = await AttendanceShiftDao.findActiveOpenCheckInTxn(
        db,
        employeeId,
        referenceTime: now,
        storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
        includeExcusedLeave: false,
      );
      if (activeIn == null) {
        final todayLogs = await DatabaseHelper.instance.getAttendancesTodayForEmployee(employeeId, now);
        final hasOut = todayLogs.any((a) => a.type == 'pulang');
        if (hasOut) {
          final firstOut = todayLogs.firstWhere((a) => a.type == 'pulang');
          final hhmm =
              '${firstOut.timestamp.hour.toString().padLeft(2, '0')}:${firstOut.timestamp.minute.toString().padLeft(2, '0')}';
          return 'Anda sudah absen PULANG hari ini pukul $hhmm.';
        }
        return 'Anda belum melakukan absensi MASUK hari ini. Lakukan absen masuk terlebih dahulu.';
      }

      if (policy.shiftRequireCloseBeforeCheckout && !overrideOpenShiftOnCheckout) {
        final openShifts = await AttendanceShiftDao.findOpenShiftsForCashierTxn(db, employeeId);
        if (openShifts.isNotEmpty) {
          final activeShiftId = (openShifts.first['id'] as num).toInt();
          return 'SHIFT_OPEN_CHECKOUT_BLOCKED: Anda masih memiliki Shift Kasir Aktif (#$activeShiftId). Tutup shift terlebih dahulu sebelum absen pulang.';
        }
      }
    }
    return null;
  }

  Future<int> recordAttendance(
    AttendanceModel attendance, {
    UserModel? adminOverrideActor,
    String overrideReason = '',
  }) async {
    final newId = await DatabaseHelper.instance.insertAttendance(
      attendance,
      adminOverrideActor: adminOverrideActor,
      overrideReason: overrideReason,
    );
    await loadAttendances(workDate: attendance.workDate);
    return newId;
  }

  Future<CollectiveAttendanceBatchResult> recordCollectiveAttendance({
    required UserModel actor,
    required List<CollectiveAttendanceEntryInput> entries,
    bool atomic = false,
    bool overrideOpenShiftOnCheckout = false,
    String sharedReason = '',
    String terminalId = 'ADMIN',
  }) async {
    _isSavingCollective = true;
    notifyListeners();
    try {
      final result = await _dao.recordCollectiveAttendanceByAdmin(
        actor: actor,
        entries: entries,
        atomic: atomic,
        overrideOpenShiftOnCheckout: overrideOpenShiftOnCheckout,
        sharedReason: sharedReason,
        terminalId: terminalId,
      );
      _lastCollectiveResult = result;
      if (result.createdCount > 0) {
        DatabaseHelper.instance.onMultiDeviceEvent?.call('attendance_changed', {
          'action': 'collective',
          'created_count': result.createdCount,
          'recorded_by': actor.id,
        });
      }
      await loadAttendances();
      return result;
    } finally {
      _isSavingCollective = false;
      notifyListeners();
    }
  }

  Future<({ShiftModel closedShift, int? checkOutAttendanceId})>
      adminForceCloseShiftAndCheckout({
    required int shiftId,
    required UserModel admin,
    required double actualCash,
    required String note,
    bool alsoRecordCheckOut = true,
    DateTime? checkOutTimestamp,
  }) async {
    final res = await _dao.adminForceCloseShiftAndCheckout(
      shiftId: shiftId,
      admin: admin,
      actualCash: actualCash,
      note: note,
      alsoRecordCheckOut: alsoRecordCheckOut,
      checkOutTimestamp: checkOutTimestamp,
    );
    await loadAttendances();
    return res;
  }

  // Calculate Discipline Report Summary across loaded records (excluding excused/superseded check-ins)
  List<EmployeeDisciplineSummary> getWeeklyDisciplineSummary() {
    final Map<int, List<AttendanceModel>> grouped = {};
    for (final att in _attendances) {
      if (att.isSuperseded) continue;
      grouped.putIfAbsent(att.employeeId, () => []).add(att);
    }

    final summaries = <EmployeeDisciplineSummary>[];
    grouped.forEach((empId, list) {
      final name = list.first.employeeName;
      final presentEntries =
          list.where((a) => a.type == 'masuk' && !a.isExcusedLeave).toList();
      final total = presentEntries.length;
      final onTime = presentEntries.where((a) => !a.isLate).length;
      final lateList = presentEntries.where((a) => a.isLate);
      final lateCount = lateList.length;
      final totalLateMins = lateList.fold(0, (sum, a) => sum + a.lateMinutes);

      summaries.add(
        EmployeeDisciplineSummary(
          employeeId: empId,
          employeeName: name,
          totalPresent: total,
          onTimeCount: onTime,
          lateCount: lateCount,
          totalLateMinutes: totalLateMins,
        ),
      );
    });

    return summaries;
  }
}
