import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../database/db_helper.dart';
import '../../models/attendance.dart';
import '../../models/attendance_shift_models.dart';
import '../../models/cash_register.dart';
import '../../models/shift.dart';
import '../../models/user.dart';
import '../../providers/attendance_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/cash_flow_provider.dart';
import '../../providers/settings_provider.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';
import '../../utils/work_date_helper.dart';
import 'attendance_camera_screen.dart';
import 'attendance_history_screen.dart';

class DailyOperationsDashboardScreen extends StatefulWidget {
  final String? initialWorkDate;

  const DailyOperationsDashboardScreen({
    super.key,
    this.initialWorkDate,
  });

  @override
  State<DailyOperationsDashboardScreen> createState() =>
      _DailyOperationsDashboardScreenState();
}

class _DailyOperationsDashboardScreenState
    extends State<DailyOperationsDashboardScreen> {
  String _selectedFilter = 'all';
  CashFlowProvider? _cashFlowRef;
  String _lastOpenShiftSignature = '';
  bool _refreshQueued = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshDashboard();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cf = Provider.of<CashFlowProvider>(context, listen: false);
    if (!identical(_cashFlowRef, cf)) {
      _cashFlowRef?.removeListener(_onCashFlowChanged);
      _cashFlowRef = cf;
      _lastOpenShiftSignature = _computeShiftSignature(cf);
      cf.addListener(_onCashFlowChanged);
    }
  }

  @override
  void dispose() {
    _cashFlowRef?.removeListener(_onCashFlowChanged);
    super.dispose();
  }

  String _computeShiftSignature(CashFlowProvider cf) {
    final ids = cf.openShifts.map((s) => '${s.id}:${s.expectedCash.toStringAsFixed(0)}').join(',');
    return '${cf.openShifts.length}|$ids';
  }

  void _onCashFlowChanged() {
    if (!mounted || _cashFlowRef == null || _refreshQueued) return;
    final nextSig = _computeShiftSignature(_cashFlowRef!);
    if (nextSig != _lastOpenShiftSignature) {
      _lastOpenShiftSignature = nextSig;
      _refreshQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        _refreshQueued = false;
        if (!mounted) return;
        await Provider.of<AttendanceProvider>(context, listen: false)
            .loadDailyOperationsDashboard();
      });
    }
  }

  Future<void> _refreshDashboard({String? workDate}) async {
    if (!mounted) return;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    final cashFlow = Provider.of<CashFlowProvider>(context, listen: false);
    final settings = Provider.of<SettingsProvider>(context, listen: false);

    final targetDate = workDate ??
        widget.initialWorkDate ??
        WorkDateHelper.resolveWorkDate(
          DateTime.now(),
          storeUtcOffsetMinutes: settings.storeUtcOffsetMinutes,
        );

    await Future.wait([
      attProv.loadDailyOperationsDashboard(workDate: targetDate),
      cashFlow.checkOpenShift(cashierId: auth.currentUser?.id, terminalId: 'ADMIN'),
    ]);
    if (mounted) {
      _lastOpenShiftSignature = _computeShiftSignature(cashFlow);
    }
  }

  Future<void> _openCollectiveSheet({
    String initialType = 'masuk',
    List<int>? preselectedIds,
  }) async {
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    final snap = attProv.dailySnapshot;
    if (snap == null) return;

    final result = await showDialog<CollectiveAttendanceBatchResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _CollectiveAttendanceDialog(
        snapshot: snap,
        initialType: initialType,
        preselectedIds: preselectedIds,
      ),
    );
    if (!mounted || result == null) return;

    await _showBatchResultDialog(result);
    await _refreshDashboard(workDate: attProv.selectedWorkDate);
  }

  Future<void> _showBatchResultDialog(CollectiveAttendanceBatchResult result) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Row(
          children: [
            Icon(
              result.rolledBack
                  ? Icons.undo_rounded
                  : result.failedCount > 0
                      ? Icons.warning_amber_rounded
                      : Icons.check_circle_rounded,
              color: result.rolledBack || result.failedCount > 0
                  ? AppTheme.accentOrange
                  : AppTheme.success,
            ),
            const SizedBox(width: 8),
            const Expanded(child: Text('Hasil Pencatatan Absensi Kolektif')),
          ],
        ),
        content: AppBreakpoints.scrollableDialogContent(
          ctx,
          maxWidth: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  _MiniStatChip(
                    label: 'Tercatat',
                    value: '${result.createdCount}',
                    color: AppTheme.success,
                  ),
                  _MiniStatChip(
                    label: 'Dilewati',
                    value: '${result.skippedCount}',
                    color: AppTheme.accentOrange,
                  ),
                  _MiniStatChip(
                    label: 'Gagal',
                    value: '${result.failedCount}',
                    color: AppTheme.accentRed,
                  ),
                ],
              ),
              if (result.rolledBack) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentRedSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Mode Atomik aktif: seluruh batch dibatalkan otomatis karena terdapat kegagalan pada satu atau lebih karyawan.',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.accentRed,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const Divider(height: 20),
              ...result.items.map((item) {
                final Color itemColor;
                final String badge;
                switch (item.outcome) {
                  case CollectiveAttendanceItemOutcome.created:
                    itemColor = result.rolledBack ? Colors.deepOrange : AppTheme.success;
                    badge = result.rolledBack ? 'Dibatalkan' : 'Tercatat';
                    break;
                  case CollectiveAttendanceItemOutcome.skippedAlreadyPresent:
                  case CollectiveAttendanceItemOutcome.skippedNoCheckIn:
                    itemColor = AppTheme.accentOrange;
                    badge = 'Dilewati';
                    break;
                  case CollectiveAttendanceItemOutcome.blockedOpenShift:
                  case CollectiveAttendanceItemOutcome.error:
                    itemColor = AppTheme.accentRed;
                    badge = 'Gagal';
                    break;
                }
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: itemColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: itemColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.employeeName,
                              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                            ),
                            Text(
                              item.message,
                              style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ],
          ),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  Future<void> _openForceCloseShiftDialog(ShiftModel shift) async {
    final closed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ForceCloseShiftDialog(shift: shift),
    );
    if (closed == true && mounted) {
      await _refreshDashboard();
    }
  }

  Future<void> _openCorrectionDialog(AttendanceModel att) async {
    final updated = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _QuickCorrectionDialog(attendance: att),
    );
    if (updated == true && mounted) {
      await _refreshDashboard();
    }
  }

  List<DailyEmployeeOperationalStatus> _filterEmployees(
    DailyOperationsDashboardSnapshot snap,
  ) {
    return snap.employees.where((e) {
      switch (_selectedFilter) {
        case 'absent':
          return e.operationalCategory == OperationalCategory.absent;
        case 'active_shift':
          return e.operationalCategory == OperationalCategory.activeCashierShift;
        case 'non_shift':
          return e.operationalCategory == OperationalCategory.workingNonShift;
        case 'not_checked_out':
          return e.checkIn != null &&
              e.checkOut == null &&
              e.checkIn!.status != 'izin' &&
              e.checkIn!.status != 'sakit';
        case 'excused':
          return e.operationalCategory == OperationalCategory.excused;
        case 'late':
          return e.checkIn?.status == 'terlambat';
        case 'all':
        default:
          return true;
      }
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final attProv = Provider.of<AttendanceProvider>(context);
    final settings = Provider.of<SettingsProvider>(context);
    final user = auth.currentUser;

    final canView = user != null &&
        (user.canViewAllAttendance || user.canViewAllShifts || user.isOwnerOrAdmin);
    if (!canView) {
      return Scaffold(
        appBar: AppBar(title: const Text('Pantau Absensi & Shift')),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Akses khusus Owner, Administrator, dan Supervisor.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }

    final snap = attProv.dailySnapshot;
    final canCollective = user.canRecordCollectiveAttendance;
    final canCorrect = user.canCorrectAttendance;
    final canManageShifts = user.canManageOthersShifts;
    final todayWorkDate = WorkDateHelper.resolveWorkDate(
      DateTime.now(),
      storeUtcOffsetMinutes: settings.storeUtcOffsetMinutes,
    );
    final selectedDate = attProv.selectedWorkDate;
    final parsedSelected = WorkDateHelper.parseWorkDate(selectedDate) ?? DateTime.now();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Pantau Absensi & Shift'),
        actions: [
          IconButton(
            icon: const Icon(Icons.camera_front_rounded),
            tooltip: 'Absen Selfie Pribadi',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AttendanceCameraScreen()),
              );
              await _refreshDashboard();
            },
          ),
          IconButton(
            icon: const Icon(Icons.history_rounded),
            tooltip: 'Rekap & Galeri Absensi',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const AttendanceHistoryScreen(
                    focus: AttendanceReportFocus.discipline,
                  ),
                ),
              );
              await _refreshDashboard();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Muat Ulang',
            onPressed: () => _refreshDashboard(),
          ),
        ],
      ),
      floatingActionButton: canCollective && snap != null
          ? FloatingActionButton.extended(
              key: const ValueKey('fab_collective_attendance'),
              icon: const Icon(Icons.group_add_rounded),
              label: const Text('Absensi Kolektif'),
              onPressed: () => _openCollectiveSheet(),
            )
          : null,
      body: RefreshIndicator(
        onRefresh: () => _refreshDashboard(),
        child: snap == null && attProv.isLoading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1000),
                    child: snap == null
                        ? const Padding(
                            padding: EdgeInsets.all(32),
                            child: Center(child: Text('Memuat ringkasan operasional...')),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildDateAndPolicyHeader(
                                selectedDate: selectedDate,
                                todayWorkDate: todayWorkDate,
                                parsedSelected: parsedSelected,
                                snap: snap,
                              ),
                              const SizedBox(height: 12),
                              _buildKpiSection(snap),
                              if (snap.activeShifts.isNotEmpty) ...[
                                const SizedBox(height: 16),
                                _buildActiveShiftsMonitorCard(
                                  snap,
                                  canManageShifts: canManageShifts,
                                ),
                              ],
                              const SizedBox(height: 16),
                              _buildEmployeeFilterBar(snap, canCollective: canCollective),
                              const SizedBox(height: 10),
                              _buildEmployeeListSection(
                                _filterEmployees(snap),
                                snap: snap,
                                canCollective: canCollective,
                                canCorrect: canCorrect,
                              ),
                            ],
                          ),
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildDateAndPolicyHeader({
    required String selectedDate,
    required String todayWorkDate,
    required DateTime parsedSelected,
    required DailyOperationsDashboardSnapshot snap,
  }) {
    final isToday = selectedDate == todayWorkDate;
    final policyLabel = snap.policy.attendanceRequiredBeforeShift ==
            AttendancePolicyMode.strict
        ? 'Ketat (Wajib Absen)'
        : snap.policy.attendanceRequiredBeforeShift == AttendancePolicyMode.warnOnly
            ? 'Peringatan'
            : 'Fleksibel';
    final drawerLabel = DrawerMode.normalize(snap.policy.drawerMode) ==
            DrawerMode.individualDrawer
        ? 'Laci Terpisah'
        : 'Laci Bersama (SHARED)';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left_rounded),
                tooltip: 'Hari Sebelumnya',
                onPressed: () => _refreshDashboard(
                  workDate: WorkDateHelper.previousWorkDate(selectedDate),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      DateHelper.formatReadable(parsedSelected),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    Text(
                      isToday
                          ? 'Tanggal Kerja Hari Ini ($selectedDate)'
                          : 'Arsip Tanggal $selectedDate',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: isToday ? AppTheme.primaryGreen : AppTheme.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right_rounded),
                tooltip: 'Hari Berikutnya',
                onPressed: isToday
                    ? null
                    : () => _refreshDashboard(
                          workDate: WorkDateHelper.nextWorkDate(selectedDate),
                        ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _MiniStatChip(
                label: 'Kebijakan',
                value: policyLabel,
                color: AppTheme.primaryGreen,
              ),
              _MiniStatChip(
                label: 'Mode Laci',
                value: drawerLabel,
                color: AppTheme.accentIndigo,
              ),
              _MiniStatChip(
                label: 'Jam Masuk',
                value: snap.policy.shiftStartHour,
                color: AppTheme.textSecondary,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildKpiSection(DailyOperationsDashboardSnapshot snap) {
    final cards = [
      (
        key: const ValueKey('kpi_total_employees'),
        label: 'Total Karyawan',
        value: '${snap.totalEmployees}',
        icon: Icons.groups_rounded,
        color: AppTheme.textDark,
        filter: 'all',
      ),
      (
        key: const ValueKey('kpi_present'),
        label: 'Sudah Hadir',
        value: '${snap.presentCount}',
        icon: Icons.how_to_reg_rounded,
        color: AppTheme.success,
        filter: 'all',
      ),
      (
        key: const ValueKey('kpi_absent'),
        label: 'Belum Hadir',
        value: '${snap.absentCount}',
        icon: Icons.person_off_rounded,
        color: snap.absentCount > 0 ? AppTheme.accentOrange : AppTheme.textMuted,
        filter: 'absent',
      ),
      (
        key: const ValueKey('kpi_late'),
        label: 'Terlambat',
        value: '${snap.lateCount}',
        icon: Icons.schedule_rounded,
        color: snap.lateCount > 0 ? AppTheme.accentRed : AppTheme.textMuted,
        filter: 'late',
      ),
      (
        key: const ValueKey('kpi_non_shift'),
        label: 'Tugas Non-Shift',
        value: '${snap.nonShiftWorkingCount}',
        icon: Icons.inventory_2_rounded,
        color: Colors.teal,
        filter: 'non_shift',
      ),
      (
        key: const ValueKey('kpi_active_shifts'),
        label: 'Shift Kasir Aktif',
        value: '${snap.activeCashierShiftsCount}',
        icon: Icons.point_of_sale_rounded,
        color: AppTheme.primaryGreen,
        filter: 'active_shift',
      ),
      (
        key: const ValueKey('kpi_closed_shifts'),
        label: 'Shift Ditutup',
        value: '${snap.closedCashierShiftsCount}',
        icon: Icons.lock_clock_rounded,
        color: AppTheme.accentIndigo,
        filter: 'all',
      ),
      (
        key: const ValueKey('kpi_not_checked_out'),
        label: 'Belum Check-Out',
        value: '${snap.notCheckedOutCount}',
        icon: Icons.logout_rounded,
        color: snap.notCheckedOutCount > 0 ? AppTheme.warning : AppTheme.textMuted,
        filter: 'not_checked_out',
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 800
            ? 4
            : constraints.maxWidth >= 460
                ? 2
                : 2;
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: cards.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            mainAxisExtent: AppBreakpoints.scaledExtent(
              context,
              fixedHeight: 74,
              textHeight: 20,
            ),
          ),
          itemBuilder: (_, idx) {
            final c = cards[idx];
            final selected = _selectedFilter == c.filter && c.filter != 'all';
            return InkWell(
              key: c.key,
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _selectedFilter = c.filter),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: selected ? c.color.withValues(alpha: 0.08) : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: selected ? c.color : AppTheme.borderLight,
                    width: selected ? 1.5 : 1,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: c.color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(c.icon, size: 20, color: c.color),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.value,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: c.color,
                            ),
                          ),
                          Text(
                            c.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildActiveShiftsMonitorCard(
    DailyOperationsDashboardSnapshot snap, {
    required bool canManageShifts,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(borderColor: AppTheme.primaryGreenLight),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.monitor_heart_rounded, color: AppTheme.primaryGreen, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Shift Kasir Sedang Aktif (${snap.activeShifts.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...snap.activeShifts.map((s) {
            final breakdowns = snap.sharedShiftBreakdowns[s.id] ?? const [];
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.lightGreyBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.borderLight),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${s.cashierName} • Terminal ${s.terminalId} (Laci #${s.cashRegisterId})',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Dibuka ${DateHelper.formatTime(s.startTime)} • ${s.drawerMode == DrawerMode.sharedDrawer ? "Laci Bersama" : "Laci Terpisah"} • ${s.attendanceId != null ? "Absen Pembuka #${s.attendanceId}" : "Otorisasi Admin"}',
                            style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                          ),
                        ],
                      ),
                      if (canManageShifts && s.id != null)
                        OutlinedButton.icon(
                          key: ValueKey('force_close_shift_${s.id}'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.accentRed,
                            side: const BorderSide(color: AppTheme.accentRed),
                          ),
                          icon: const Icon(Icons.lock_rounded, size: 16),
                          label: const Text('Tutup & Pulangkan'),
                          onPressed: () => _openForceCloseShiftDialog(s),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      Text('Modal: ${CurrencyHelper.format(s.startingCash)}',
                          style: const TextStyle(fontSize: 12)),
                      Text('Tunai: ${CurrencyHelper.format(s.totalSalesCash)}',
                          style: const TextStyle(fontSize: 12, color: AppTheme.primaryGreen)),
                      Text('QRIS/Tf: ${CurrencyHelper.format(s.totalSalesQris + s.totalSalesTransfer)}',
                          style: const TextStyle(fontSize: 12, color: AppTheme.accentIndigo)),
                      Text(
                        'Ekspektasi Laci: ${CurrencyHelper.format(s.expectedCash)}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  if (breakdowns.isNotEmpty) ...[
                    const Divider(height: 16),
                    const Text(
                      'Akuntabilitas per Kasir (SHARED_DRAWER / Multi-Terminal):',
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    ...breakdowns.map((b) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '• ${b.cashierName} (${b.terminalId}) • ${b.attendanceId != null ? "Absen #${b.attendanceId}" : "Tanpa ID Absen"}',
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              ),
                              Text(
                                '${b.trxCount} trx • ${CurrencyHelper.format(b.totalSales)}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.textDark,
                                ),
                              ),
                            ],
                          ),
                        )),
                  ],
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildEmployeeFilterBar(
    DailyOperationsDashboardSnapshot snap, {
    required bool canCollective,
  }) {
    final filters = [
      (id: 'all', label: 'Semua (${snap.employees.length})'),
      (id: 'absent', label: 'Belum Hadir (${snap.absentCount})'),
      (id: 'active_shift', label: 'Shift Aktif (${snap.activeCashierShiftsCount})'),
      (id: 'non_shift', label: 'Non-Shift (${snap.nonShiftWorkingCount})'),
      (id: 'not_checked_out', label: 'Belum Pulang (${snap.notCheckedOutCount})'),
      (id: 'late', label: 'Terlambat (${snap.lateCount})'),
      (id: 'excused', label: 'Izin/Sakit (${snap.excusedCount})'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'Status Kehadiran & Aktivitas Karyawan',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            if (canCollective)
              ElevatedButton.icon(
                key: const ValueKey('btn_open_collective_sheet'),
                icon: const Icon(Icons.playlist_add_check_rounded, size: 18),
                label: const Text('Catat Absen Kolektif'),
                onPressed: () => _openCollectiveSheet(),
              ),
          ],
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters.map((f) {
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(f.label, style: const TextStyle(fontSize: 12)),
                  selected: _selectedFilter == f.id,
                  onSelected: (_) => setState(() => _selectedFilter = f.id),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildEmployeeListSection(
    List<DailyEmployeeOperationalStatus> items, {
    required DailyOperationsDashboardSnapshot snap,
    required bool canCollective,
    required bool canCorrect,
  }) {
    if (items.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(24),
        decoration: AppTheme.cardDecoration(),
        child: const Text(
          'Tidak ada karyawan yang sesuai filter ini.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.textMuted),
        ),
      );
    }

    return Column(
      children: items.map((s) {
        final emp = s.employee;
        final ci = s.checkIn;
        final co = s.checkOut;

        final Color badgeColor;
        final String badgeText;
        switch (s.operationalCategory) {
          case OperationalCategory.activeCashierShift:
            badgeColor = AppTheme.primaryGreen;
            badgeText = 'Shift Aktif';
            break;
          case OperationalCategory.workingNonShift:
            badgeColor = Colors.teal;
            badgeText = 'Sedang Bertugas';
            break;
          case OperationalCategory.presentNoShiftCashier:
            badgeColor = AppTheme.accentBlue;
            badgeText = 'Hadir (Belum Shift)';
            break;
          case OperationalCategory.closedShiftPendingCheckout:
            badgeColor = AppTheme.accentIndigo;
            badgeText = 'Shift Tutup • Belum Pulang';
            break;
          case OperationalCategory.checkedOutDone:
            badgeColor = AppTheme.success;
            badgeText = 'Selesai Kerja';
            break;
          case OperationalCategory.excused:
            badgeColor = Colors.amber.shade800;
            badgeText = ci?.status == 'sakit' ? 'Sakit' : 'Izin';
            break;
          case OperationalCategory.absent:
          default:
            badgeColor = AppTheme.accentOrange;
            badgeText = 'Belum Hadir';
            break;
        }

        final String activityLine;
        if (s.activeShift != null) {
          final sh = s.activeShift!;
          activityLine =
              '${sh.terminalId} (Laci #${sh.cashRegisterId}) — Shift Aktif • ${s.todayTrxCount} trx (${CurrencyHelper.format(s.todaySalesTotal)})';
        } else if (s.closedShiftsToday.isNotEmpty) {
          activityLine =
              'Menutup ${s.closedShiftsToday.length} shift • ${s.todayTrxCount} trx (${CurrencyHelper.format(s.todaySalesTotal)})';
        } else if (ci != null && !s.isShiftCapableRole && ci.status != 'izin' && ci.status != 'sakit') {
          activityLine =
              '${AppRoles.displayName(emp.role)} — Tidak menggunakan shift kasir';
        } else if (ci != null && s.isShiftCapableRole && ci.status != 'izin' && ci.status != 'sakit') {
          activityLine = 'Hadir • Belum membuka shift kasir';
        } else if (ci != null) {
          activityLine = 'Status khusus: ${ci.status.toUpperCase()}';
        } else {
          activityLine = 'Belum melakukan absensi masuk hari ini';
        }

        final isProxyCheckIn = ci != null &&
            ci.recordedByUserId != null &&
            ci.recordedByUserId != emp.id;

        return Container(
          key: ValueKey('emp_status_card_${emp.id}'),
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: AppTheme.cardDecoration(
            borderColor: s.forgotCheckoutAlert ? AppTheme.warning : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CircleAvatar(
                    backgroundColor: badgeColor.withValues(alpha: 0.14),
                    child: Text(
                      emp.name.isNotEmpty ? emp.name[0].toUpperCase() : '?',
                      style: TextStyle(fontWeight: FontWeight.bold, color: badgeColor),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              emp.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 14,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppTheme.lightGreyBg,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: AppTheme.borderLight),
                              ),
                              child: Text(
                                AppRoles.displayName(emp.role),
                                style: const TextStyle(fontSize: 10.5, color: AppTheme.textSecondary),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: badgeColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                badgeText,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.bold,
                                  color: badgeColor,
                                ),
                              ),
                            ),
                            if (s.forgotCheckoutAlert)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.amber.shade100,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Lupa Check-Out',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.amber.shade900,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        if (ci != null)
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              Text(
                                'Masuk ${DateHelper.formatTime(ci.timestamp)}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                ci.status == 'terlambat'
                                    ? '• Terlambat ${ci.lateMinutes} mnt'
                                    : '• ${ci.status == "tepat_waktu" ? "Tepat Waktu" : ci.status.toUpperCase()}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: ci.status == 'terlambat'
                                      ? AppTheme.accentRed
                                      : AppTheme.success,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '• ${AttendanceMethod.label(ci.attendanceMethod)}',
                                style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                              ),
                            ],
                          ),
                        if (isProxyCheckIn)
                          Text(
                            'Dicatat oleh ${ci.recordedByUserName.isNotEmpty ? ci.recordedByUserName : "Admin"} pada ${DateHelper.formatTime(ci.recordedAt)}${ci.notes.isNotEmpty ? " • ${ci.notes}" : ""}',
                            style: const TextStyle(fontSize: 11, color: AppTheme.accentIndigo),
                          ),
                        if (co != null)
                          Text(
                            'Pulang ${DateHelper.formatTime(co.timestamp)} • ${AttendanceMethod.label(co.attendanceMethod)}',
                            style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                          ),
                        const SizedBox(height: 4),
                        Text(
                          activityLine,
                          style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (canCollective || canCorrect) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (ci == null && canCollective && emp.id != null)
                      OutlinedButton.icon(
                        key: ValueKey('btn_mark_present_${emp.id}'),
                        icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                        label: const Text('Catat Hadir'),
                        onPressed: () => _openCollectiveSheet(
                          initialType: 'masuk',
                          preselectedIds: [emp.id!],
                        ),
                      ),
                    if (ci != null &&
                        co == null &&
                        ci.status != 'izin' &&
                        ci.status != 'sakit' &&
                        canCollective &&
                        emp.id != null)
                      OutlinedButton.icon(
                        key: ValueKey('btn_mark_checkout_${emp.id}'),
                        icon: const Icon(Icons.logout_rounded, size: 16),
                        label: const Text('Catat Pulang'),
                        onPressed: () => _openCollectiveSheet(
                          initialType: 'pulang',
                          preselectedIds: [emp.id!],
                        ),
                      ),
                    if (ci != null && canCorrect && ci.id != null)
                      TextButton.icon(
                        key: ValueKey('btn_correct_att_${emp.id}'),
                        icon: const Icon(Icons.edit_note_rounded, size: 17),
                        label: const Text('Koreksi'),
                        onPressed: () => _openCorrectionDialog(ci),
                      ),
                  ],
                ),
              ],
            ],
          ),
        );
      }).toList(),
    );
  }
}

class _CollectiveAttendanceDialog extends StatefulWidget {
  final DailyOperationsDashboardSnapshot snapshot;
  final String initialType;
  final List<int>? preselectedIds;

  const _CollectiveAttendanceDialog({
    required this.snapshot,
    required this.initialType,
    this.preselectedIds,
  });

  @override
  State<_CollectiveAttendanceDialog> createState() =>
      _CollectiveAttendanceDialogState();
}

class _CollectiveAttendanceDialogState
    extends State<_CollectiveAttendanceDialog> {
  late String _type;
  String? _statusOverride; // null => auto
  final Set<int> _selectedIds = {};
  late DateTime _effectiveTimestamp;
  final TextEditingController _notesCtrl = TextEditingController();
  bool _atomic = false;
  bool _overrideOpenShift = false;
  bool _submitting = false;
  String? _errMsg;

  @override
  void initState() {
    super.initState();
    _type = widget.initialType;
    _effectiveTimestamp = DateTime.now();
    if (widget.preselectedIds != null) {
      _selectedIds.addAll(widget.preselectedIds!);
    } else {
      _selectDefaultEligible();
    }
  }

  void _selectDefaultEligible() {
    _selectedIds.clear();
    for (final s in widget.snapshot.employees) {
      final id = s.employee.id;
      if (id == null) continue;
      if (_type == 'masuk' && s.checkIn == null) {
        _selectedIds.add(id);
      } else if (_type == 'pulang' && s.checkIn != null && s.checkOut == null) {
        _selectedIds.add(id);
      }
    }
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickEffectiveTime() async {
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final wall = WorkDateHelper.toStoreWallClock(
      _effectiveTimestamp,
      storeUtcOffsetMinutes: settings.storeUtcOffsetMinutes,
    );
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: wall.hour, minute: wall.minute),
    );
    if (picked == null || !mounted) return;
    final workDt = WorkDateHelper.parseWorkDate(widget.snapshot.workDate) ?? wall;
    final offsetMin = settings.storeUtcOffsetMinutes;
    DateTime updated;
    if (offsetMin == null) {
      updated = DateTime(
        workDt.year,
        workDt.month,
        workDt.day,
        picked.hour,
        picked.minute,
      );
    } else {
      updated = DateTime.utc(
        workDt.year,
        workDt.month,
        workDt.day,
        picked.hour,
        picked.minute,
      ).subtract(Duration(minutes: offsetMin));
    }
    setState(() => _effectiveTimestamp = updated);
  }

  Future<void> _submit() async {
    if (_selectedIds.isEmpty) {
      setState(() => _errMsg = 'Pilih minimal 1 karyawan terlebih dahulu.');
      return;
    }

    final auth = Provider.of<AuthProvider>(context, listen: false);
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    final actor = auth.currentUser;
    if (actor == null) return;

    setState(() {
      _submitting = true;
      _errMsg = null;
    });

    try {
      final entries = _selectedIds.map((empId) {
        return CollectiveAttendanceEntryInput(
          employeeId: empId,
          type: _type,
          status: _type == 'masuk' ? _statusOverride : 'pulang',
          effectiveTimestamp: _effectiveTimestamp,
          notes: _notesCtrl.text.trim(),
        );
      }).toList();

      final result = await attProv.recordCollectiveAttendance(
        actor: actor,
        entries: entries,
        atomic: _atomic,
        overrideOpenShiftOnCheckout: _type == 'pulang' && _overrideOpenShift,
        sharedReason: _notesCtrl.text.trim(),
        terminalId: 'ADMIN',
      );
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errMsg = e.toString().replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final canManageShifts = auth.currentUser?.canManageOthersShifts == true;
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final wall = WorkDateHelper.toStoreWallClock(
      _effectiveTimestamp,
      storeUtcOffsetMinutes: settings.storeUtcOffsetMinutes,
    );

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('Pencatatan Absensi Kolektif'),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 540,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tidak mewajibkan selfie/liveness. Identitas admin pencatat dan waktu pencatatan aktual tersimpan di database & audit log.',
              style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    key: const ValueKey('collective_type_masuk'),
                    label: const Center(child: Text('Absen Masuk')),
                    selected: _type == 'masuk',
                    onSelected: (_) {
                      setState(() {
                        _type = 'masuk';
                        _selectDefaultEligible();
                      });
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    key: const ValueKey('collective_type_pulang'),
                    label: const Center(child: Text('Absen Pulang')),
                    selected: _type == 'pulang',
                    onSelected: (_) {
                      setState(() {
                        _type = 'pulang';
                        _selectDefaultEligible();
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.access_time_rounded, size: 17),
                    label: Text('Jam Efektif: ${DateHelper.formatTime(wall)}'),
                    onPressed: _pickEffectiveTime,
                  ),
                ),
                if (_type == 'masuk') ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<String?>(
                      initialValue: _statusOverride,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Status Kehadiran',
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      items: const [
                        DropdownMenuItem(value: null, child: Text('Otomatis Jam Toko')),
                        DropdownMenuItem(value: 'tepat_waktu', child: Text('Tepat Waktu')),
                        DropdownMenuItem(value: 'terlambat', child: Text('Terlambat')),
                        DropdownMenuItem(value: 'izin', child: Text('Izin')),
                        DropdownMenuItem(value: 'sakit', child: Text('Sakit')),
                      ],
                      onChanged: (v) => setState(() => _statusOverride = v),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('collective_notes_field'),
              controller: _notesCtrl,
              decoration: const InputDecoration(
                labelText: 'Alasan / Catatan Pencatatan',
                hintText: 'Contoh: Absen kolektif pagi / tugas luar',
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: () => setState(_selectDefaultEligible),
                  child: Text(
                    _type == 'masuk' ? 'Pilih Semua Belum Hadir' : 'Pilih Semua Belum Pulang',
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _selectedIds.clear()),
                  child: const Text('Kosongkan Pilihan'),
                ),
              ],
            ),
            Container(
              constraints: const BoxConstraints(maxHeight: 240),
              decoration: BoxDecoration(
                border: Border.all(color: AppTheme.borderLight),
                borderRadius: BorderRadius.circular(10),
              ),
              child: ListView(
                shrinkWrap: true,
                children: widget.snapshot.employees.map((s) {
                  final empId = s.employee.id;
                  if (empId == null) return const SizedBox.shrink();
                  final isChecked = _selectedIds.contains(empId);
                  final statusSummary = s.activeShift != null
                      ? 'Shift Aktif (${s.activeShift!.terminalId})'
                      : s.checkOut != null
                          ? 'Sudah Pulang'
                          : s.checkIn != null
                              ? 'Sudah Hadir (${DateHelper.formatTime(s.checkIn!.timestamp)})'
                              : 'Belum Hadir';
                  return CheckboxListTile(
                    key: ValueKey('collective_emp_$empId'),
                    dense: true,
                    value: isChecked,
                    title: Text('${s.employee.name} (${AppRoles.displayName(s.employee.role)})'),
                    subtitle: Text(statusSummary, style: const TextStyle(fontSize: 11.5)),
                    onChanged: (val) {
                      setState(() {
                        if (val == true) {
                          _selectedIds.add(empId);
                        } else {
                          _selectedIds.remove(empId);
                        }
                      });
                    },
                  );
                }).toList(),
              ),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Mode Atomik (Batalkan semua jika ada 1 gagal)'),
              value: _atomic,
              onChanged: (v) => setState(() => _atomic = v),
            ),
            if (_type == 'pulang' && canManageShifts)
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Paksa Check-Out walau Shift Masih Aktif'),
                subtitle: const Text('Mencatat pelanggaran/otorisasi ke audit log'),
                value: _overrideOpenShift,
                onChanged: (v) => setState(() => _overrideOpenShift = v),
              ),
            if (_errMsg != null) ...[
              const SizedBox(height: 6),
              Text(
                _errMsg!,
                style: const TextStyle(color: AppTheme.accentRed, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(null),
          child: const Text('Batal'),
        ),
        ElevatedButton.icon(
          key: const ValueKey('collective_submit_btn'),
          icon: const Icon(Icons.check_rounded),
          label: Text(
            _submitting
                ? 'Menyimpan...'
                : 'Simpan (${_selectedIds.length} Karyawan)',
          ),
          onPressed: _submitting ? null : _submit,
        ),
      ],
    );
  }
}

class _ForceCloseShiftDialog extends StatefulWidget {
  final ShiftModel shift;

  const _ForceCloseShiftDialog({required this.shift});

  @override
  State<_ForceCloseShiftDialog> createState() => _ForceCloseShiftDialogState();
}

class _ForceCloseShiftDialogState extends State<_ForceCloseShiftDialog> {
  late final TextEditingController _cashCtrl;
  final TextEditingController _noteCtrl = TextEditingController(
    text: 'Ditutup Admin melalui Dashboard Operasional',
  );
  bool _alsoCheckOut = true;
  bool _saving = false;
  String? _errMsg;

  @override
  void initState() {
    super.initState();
    _cashCtrl = TextEditingController(
      text: widget.shift.expectedCash.toStringAsFixed(0),
    );
  }

  @override
  void dispose() {
    _cashCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final actualCash =
        double.tryParse(_cashCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''));
    final note = _noteCtrl.text.trim();
    if (actualCash == null) {
      setState(() => _errMsg = 'Nominal uang fisik wajib valid.');
      return;
    }
    if (note.isEmpty) {
      setState(() => _errMsg = 'Alasan penutupan shift oleh Admin wajib diisi.');
      return;
    }

    final auth = Provider.of<AuthProvider>(context, listen: false);
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    final admin = auth.currentUser;
    if (admin == null || widget.shift.id == null) return;

    setState(() {
      _saving = true;
      _errMsg = null;
    });

    try {
      await attProv.adminForceCloseShiftAndCheckout(
        shiftId: widget.shift.id!,
        admin: admin,
        actualCash: actualCash,
        note: note,
        alsoRecordCheckOut: _alsoCheckOut,
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _errMsg = e.toString().replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('Tutup Shift Kasir (Admin)'),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Kasir: ${widget.shift.cashierName} (${widget.shift.terminalId})',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            Text(
              'Ekspektasi kas di laci: ${CurrencyHelper.format(widget.shift.expectedCash)}',
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _cashCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Uang Fisik Dihitung (Rp) *',
                prefixText: 'Rp ',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Alasan Penutupan & Audit Note *',
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('Sekaligus catat Absen Pulang kasir ini'),
              value: _alsoCheckOut,
              onChanged: (v) => setState(() => _alsoCheckOut = v),
            ),
            if (_errMsg != null) ...[
              const SizedBox(height: 6),
              Text(_errMsg!, style: const TextStyle(color: AppTheme.accentRed, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentRed),
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Menyimpan...' : 'Tutup Shift Sekarang'),
        ),
      ],
    );
  }
}

class _QuickCorrectionDialog extends StatefulWidget {
  final AttendanceModel attendance;

  const _QuickCorrectionDialog({required this.attendance});

  @override
  State<_QuickCorrectionDialog> createState() => _QuickCorrectionDialogState();
}

class _QuickCorrectionDialogState extends State<_QuickCorrectionDialog> {
  late String _status;
  late final TextEditingController _lateCtrl;
  late final TextEditingController _noteCtrl;
  late DateTime _effectiveTimestamp;
  bool _saving = false;
  String? _errMsg;

  @override
  void initState() {
    super.initState();
    _status = widget.attendance.status;
    _effectiveTimestamp = widget.attendance.timestamp;
    _lateCtrl = TextEditingController(
      text: widget.attendance.lateMinutes.toString(),
    );
    _noteCtrl = TextEditingController(text: widget.attendance.correctionNote);
  }

  @override
  void dispose() {
    _lateCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final admin = Provider.of<AuthProvider>(context, listen: false).currentUser;
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    if (admin == null || widget.attendance.id == null) return;
    if (_noteCtrl.text.trim().isEmpty) {
      setState(() => _errMsg = 'Alasan koreksi wajib diisi.');
      return;
    }

    setState(() {
      _saving = true;
      _errMsg = null;
    });

    try {
      final lateMin = int.tryParse(_lateCtrl.text.trim()) ?? 0;
      await DatabaseHelper.instance.correctAttendanceByAdmin(
        attendanceId: widget.attendance.id!,
        newStatus: _status,
        newLateMinutes: _status == 'tepat_waktu' ? 0 : lateMin,
        correctionNote: _noteCtrl.text.trim(),
        admin: admin,
        newEffectiveTimestamp: _effectiveTimestamp,
      );
      await attProv.loadAttendances();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _errMsg = e.toString().replaceFirst('Bad state: ', '');
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final wall = WorkDateHelper.toStoreWallClock(
      _effectiveTimestamp,
      storeUtcOffsetMinutes: settings.storeUtcOffsetMinutes,
    );
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text('Koreksi Absen — ${widget.attendance.employeeName}'),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Status Kehadiran'),
              items: const [
                DropdownMenuItem(value: 'tepat_waktu', child: Text('Tepat Waktu')),
                DropdownMenuItem(value: 'terlambat', child: Text('Terlambat')),
                DropdownMenuItem(value: 'izin', child: Text('Izin')),
                DropdownMenuItem(value: 'sakit', child: Text('Sakit')),
                DropdownMenuItem(value: 'koreksi_admin', child: Text('Koreksi Admin')),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _status = v);
              },
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.access_time_rounded, size: 17),
              label: Text('Jam Efektif: ${DateHelper.formatTime(wall)}'),
              onPressed: () async {
                final picked = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay(hour: wall.hour, minute: wall.minute),
                );
                if (picked != null && mounted) {
                  setState(() {
                    _effectiveTimestamp = DateTime(
                      _effectiveTimestamp.year,
                      _effectiveTimestamp.month,
                      _effectiveTimestamp.day,
                      picked.hour,
                      picked.minute,
                    );
                  });
                }
              },
            ),
            if (_status == 'terlambat') ...[
              const SizedBox(height: 10),
              TextField(
                controller: _lateCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Menit Terlambat'),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Alasan Koreksi Audit *'),
            ),
            if (_errMsg != null) ...[
              const SizedBox(height: 6),
              Text(_errMsg!, style: const TextStyle(color: AppTheme.accentRed, fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        ElevatedButton(
          onPressed: _saving ? null : _submit,
          child: Text(_saving ? 'Menyimpan...' : 'Simpan Koreksi'),
        ),
      ],
    );
  }
}

class _MiniStatChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const _MiniStatChip({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: RichText(
        text: TextSpan(
          style: TextStyle(fontSize: 11.5, color: color),
          children: [
            TextSpan(text: '$label: '),
            TextSpan(
              text: value,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }
}
