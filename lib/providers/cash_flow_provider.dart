import 'package:flutter/foundation.dart';
import '../database/attendance_shift_dao.dart';
import '../database/cashier_accountability_dao.dart';
import '../database/db_helper.dart';
import '../models/attendance.dart';
import '../models/cash_flow.dart';
import '../models/cashier_accountability.dart';
import '../models/shift.dart';
import '../models/user.dart';

class CashFlowProvider extends ChangeNotifier {
  final CashierAccountabilityDao _acctDao = CashierAccountabilityDao();
  ShiftModel? _currentShift;
  AttendanceModel? _activeCheckIn;
  CashierAccountabilitySessionModel? _activeAccountabilitySession;
  List<ShiftModel> _openShifts = [];
  List<ShiftModel> _shiftHistory = [];
  List<CashFlowModel> _cashFlows = [];
  bool _isLoading = false;

  ShiftModel? get currentShift => _currentShift;
  AttendanceModel? get activeCheckIn => _activeCheckIn;
  CashierAccountabilitySessionModel? get activeAccountabilitySession =>
      _activeAccountabilitySession;
  List<ShiftModel> get openShifts => _openShifts;
  List<ShiftModel> get shiftHistory => _shiftHistory;
  List<CashFlowModel> get cashFlows => _cashFlows;
  bool get isLoading => _isLoading;
  bool get isShiftOpen => _currentShift != null && _currentShift!.isOpen;
  bool get isAccountabilityOpen =>
      _activeAccountabilitySession != null && _activeAccountabilitySession!.isOpen;
  bool get hasActiveCashSession => isShiftOpen || isAccountabilityOpen;

  Future<void> checkOpenShift({
    int? cashierId,
    String? terminalId,
    int? cashRegisterId,
  }) async {
    _isLoading = true;
    notifyListeners();

    try {
      final results = await Future.wait([
        DatabaseHelper.instance.getOpenShifts(),
        DatabaseHelper.instance.getCurrentOpenShift(
          cashierId: cashierId,
          terminalId: terminalId,
          cashRegisterId: cashRegisterId,
        ),
        DatabaseHelper.instance.getShiftHistory(limit: 20),
      ]);
      _openShifts = results[0] as List<ShiftModel>;
      _currentShift = results[1] as ShiftModel?;
      _shiftHistory = results[2] as List<ShiftModel>;
      final targetCashierId = cashierId ?? _currentShift?.cashierId;
      if (targetCashierId != null) {
        _activeAccountabilitySession =
            await _acctDao.getOpenSessionForCashier(targetCashierId);
        final db = await DatabaseHelper.instance.database;
        final policy = await AttendanceShiftDao.getPolicyTxn(db);
        _activeCheckIn = await AttendanceShiftDao.findActiveOpenCheckInTxn(
          db,
          targetCashierId,
          storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
        );
      } else {
        _activeCheckIn = null;
      }
      if (_currentShift != null) {
        _cashFlows = await DatabaseHelper.instance.getCashFlowsForShift(_currentShift!.id!);
      } else {
        _cashFlows = await DatabaseHelper.instance.getRecentCashFlows(limit: 30);
      }
    } catch (_) {
      // Ignore transient DB closure if a widget screen disposes mid-refresh in tests
    }

    _isLoading = false;
    notifyListeners();
  }

  Future<void> startShift({
    required int cashierId,
    required String cashierName,
    required double startingCash,
    String terminalId = 'ADMIN',
    int? cashRegisterId,
    UserModel? adminAuthorizer,
    String adminOverrideReason = '',
  }) async {
    final mode = await DatabaseHelper.instance.getDrawerMode();
    final reg = await DatabaseHelper.instance.resolveAuthorizedCashRegister(
      cashierId: cashierId,
      terminalId: terminalId,
      requestedRegisterId: cashRegisterId,
    );

    final shift = ShiftModel(
      cashierId: cashierId,
      cashierName: cashierName,
      terminalId: terminalId,
      cashRegisterId: reg.id ?? 1,
      drawerMode: mode,
      startTime: DateTime.now(),
      startingCash: startingCash,
      status: 'open',
      openedByUserId: adminAuthorizer?.id ?? cashierId,
      openedByUserName: adminAuthorizer?.name ?? cashierName,
    );

    final id = await DatabaseHelper.instance.openShift(
      shift,
      adminAuthorizer: adminAuthorizer,
      adminOverrideReason: adminOverrideReason,
    );
    await checkOpenShift(
      cashierId: cashierId,
      terminalId: terminalId,
      cashRegisterId: shift.cashRegisterId,
    );
    _currentShift ??= ShiftModel(
      id: id,
      cashierId: cashierId,
      cashierName: cashierName,
      terminalId: terminalId,
      cashRegisterId: shift.cashRegisterId,
      drawerMode: mode,
      startTime: shift.startTime,
      startingCash: startingCash,
      status: 'open',
      openedByUserId: adminAuthorizer?.id ?? cashierId,
      openedByUserName: adminAuthorizer?.name ?? cashierName,
    );
    notifyListeners();
  }

  Future<void> recordCashFlow({
    required String type,
    required String category,
    required double amount,
    required String note,
    required String cashierName,
    int? cashierId,
    int? accountabilitySessionId,
    String paymentMethod = 'tunai',
    String accountName = 'Laci Kasir',
    String sourceType = 'manual',
    String sourceId = '',
    bool isInternalTransfer = false,
    String approvalStatus = CashFlowApprovalStatus.approved,
    String evidencePhotoUuid = '',
    String evidencePhotoPath = '',
    String evidenceHash = '',
  }) async {
    final flow = CashFlowModel(
      shiftId: (paymentMethod == 'tunai' && accountName == 'Laci Kasir') ? _currentShift?.id : null,
      cashierId: cashierId ?? _activeAccountabilitySession?.cashierId ?? _currentShift?.cashierId,
      accountabilitySessionId: accountabilitySessionId ?? _activeAccountabilitySession?.id,
      terminalId: _currentShift?.terminalId ?? 'ADMIN',
      cashRegisterId: _currentShift?.cashRegisterId ?? 1,
      type: type,
      category: category,
      amount: amount,
      paymentMethod: paymentMethod,
      accountName: accountName,
      sourceType: sourceType,
      sourceId: sourceId,
      isInternalTransfer: isInternalTransfer,
      approvalStatus: approvalStatus,
      evidencePhotoUuid: evidencePhotoUuid,
      evidencePhotoPath: evidencePhotoPath,
      evidenceHash: evidenceHash,
      note: note,
      date: DateTime.now(),
      cashierName: cashierName,
    );

    await DatabaseHelper.instance.insertCashFlow(flow);
    await checkOpenShift(
      cashierId: cashierId ?? _currentShift?.cashierId,
      terminalId: _currentShift?.terminalId,
      cashRegisterId: _currentShift?.cashRegisterId,
    );
  }

  Future<CashierAccountabilitySessionModel> startPersonalAccountabilitySession({
    required int cashierId,
    required String cashierName,
    required String storageType,
    String? storageLabel,
    double openingCash = 0.0,
    String notes = '',
  }) async {
    final res = await _acctDao.openSession(
      cashierId: cashierId,
      cashierName: cashierName,
      terminalId: _currentShift?.terminalId ?? 'ADMIN',
      shiftId: _currentShift?.id,
      cashRegisterId: _currentShift?.cashRegisterId,
      storageType: storageType,
      storageLabel: storageLabel,
      openingCash: openingCash,
      notes: notes,
    );
    await checkOpenShift(cashierId: cashierId);
    return res.session;
  }

  Future<Map<String, dynamic>> getActiveShiftStats() async {
    if (_currentShift == null) {
      return {'totalTransactions': 0, 'totalGrossProfit': 0.0};
    }
    return await DatabaseHelper.instance.getShiftStats(_currentShift!);
  }

  Future<Map<String, dynamic>?> endShift({
    required double actualCashCount,
    required String note,
    UserModel? closedBy,
    String closeReason = ShiftCloseReason.normal,
  }) async {
    if (_currentShift == null) return null;

    // Reload latest shift values from DB first so calculations match all cash flows & transactions
    final latestShift = await DatabaseHelper.instance.getCurrentOpenShift(
          cashierId: _currentShift!.cashierId,
          terminalId: _currentShift!.terminalId,
          cashRegisterId: _currentShift!.cashRegisterId,
        ) ??
        _currentShift!;
    final stats = await DatabaseHelper.instance.getShiftStats(latestShift);
    final expected = latestShift.expectedCash;
    final diff = actualCashCount - expected;

    await DatabaseHelper.instance.closeShift(
      latestShift.id!,
      actualCashCount,
      diff,
      note,
      closedBy: closedBy,
      closeReason: closeReason,
    );

    final closedSnapshot = ShiftModel(
      id: latestShift.id,
      cashierId: latestShift.cashierId,
      cashierName: latestShift.cashierName,
      terminalId: latestShift.terminalId,
      cashRegisterId: latestShift.cashRegisterId,
      drawerMode: latestShift.drawerMode,
      startTime: latestShift.startTime,
      endTime: DateTime.now(),
      startingCash: latestShift.startingCash,
      totalSalesCash: latestShift.totalSalesCash,
      totalSalesQris: latestShift.totalSalesQris,
      totalSalesTransfer: latestShift.totalSalesTransfer,
      totalSalesKasbon: latestShift.totalSalesKasbon,
      totalSalesCredit: latestShift.totalSalesCredit,
      totalCashIn: latestShift.totalCashIn,
      totalCashOut: latestShift.totalCashOut,
      totalReturnCash: latestShift.totalReturnCash,
      actualCash: actualCashCount,
      difference: diff,
      status: 'closed',
      note: note,
    );

    _currentShift = null;
    _openShifts = await DatabaseHelper.instance.getOpenShifts();
    _shiftHistory = await DatabaseHelper.instance.getShiftHistory(limit: 20);
    _cashFlows = await DatabaseHelper.instance.getRecentCashFlows(limit: 20);
    notifyListeners();

    return {
      'shift': closedSnapshot,
      'totalTransactions': stats['totalTransactions'],
      'totalGrossProfit': stats['totalGrossProfit'],
    };
  }

  /// Unified 1-step close: closes the active drawer shift (when [closeDrawerShift] is true)
  /// AND atomically closes the cashier's personal accountability session (`KAS-...`),
  /// optionally submitting deposit & (strictly for Owner/Admin) self-confirming settlement.
  Future<Map<String, dynamic>> endShiftUnified({
    required UserModel actor,
    required double actualCashCount,
    required String note,
    bool closeDrawerShift = true,
    String closeReason = ShiftCloseReason.normal,
    bool alsoCloseAccountability = true,
    int? accountabilitySessionId,
    double? reportedDepositAmount,
    bool reportAllPhysicalAsDeposit = true,
    bool ownerSelfConfirm = false,
    bool approvePendingExpensesOnSelfConfirm = false,
    String storageLocation = '',
    String evidencePhotoUuid = '',
  }) async {
    final targetShift = closeDrawerShift ? _currentShift : null;
    ShiftModel? latestShift;
    Map<String, dynamic> stats = const {'totalTransactions': 0, 'totalGrossProfit': 0.0};
    if (targetShift != null && targetShift.id != null) {
      latestShift = await DatabaseHelper.instance.getCurrentOpenShift(
            cashierId: targetShift.cashierId,
            terminalId: targetShift.terminalId,
            cashRegisterId: targetShift.cashRegisterId,
          ) ??
          targetShift;
      stats = await DatabaseHelper.instance.getShiftStats(latestShift);
    }

    final res = await _acctDao.closeShiftAndAccountabilityUnified(
      shiftId: latestShift?.id,
      actor: actor,
      actualCashCount: actualCashCount,
      note: note,
      closeReason: closeReason,
      alsoCloseAccountability: alsoCloseAccountability,
      accountabilitySessionId: accountabilitySessionId ?? _activeAccountabilitySession?.id,
      reportedDepositAmount: reportedDepositAmount,
      reportAllPhysicalAsDeposit: reportAllPhysicalAsDeposit,
      ownerSelfConfirm: ownerSelfConfirm,
      approvePendingExpensesOnSelfConfirm: approvePendingExpensesOnSelfConfirm,
      storageLocation: storageLocation,
      evidencePhotoUuid: evidencePhotoUuid,
    );

    if (res.closedShift != null) {
      _currentShift = null;
    }
    if (res.closedSession != null) {
      _activeAccountabilitySession = null;
    }
    await checkOpenShift(
      cashierId: actor.id,
      terminalId: _currentShift?.terminalId ?? 'ADMIN',
      cashRegisterId: _currentShift?.cashRegisterId,
    );

    return {
      'shift': res.closedShift,
      'closedSession': res.closedSession,
      'closingDeposit': res.closingDeposit,
      'sharedShiftKeptOpen': res.sharedShiftKeptOpen,
      'autoConfirmedDeposit': res.autoConfirmedDeposit,
      'totalTransactions': stats['totalTransactions'],
      'totalGrossProfit': stats['totalGrossProfit'],
    };
  }
}
