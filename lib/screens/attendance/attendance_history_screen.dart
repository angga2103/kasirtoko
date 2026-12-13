import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../database/cashier_accountability_dao.dart';
import '../../database/db_helper.dart';
import '../../models/attendance.dart';
import '../../models/cashier_accountability.dart';
import '../../models/user.dart';
import '../../providers/attendance_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/whatsapp_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/date_format.dart';
import 'cashier_accountability_tabs.dart';
import 'daily_operations_dashboard_screen.dart';

enum AttendanceReportFocus {
  all,
  discipline,
  deposits,
}

class AttendanceHistoryScreen extends StatefulWidget {
  final int initialTabIndex;
  final AttendanceReportFocus focus;

  const AttendanceHistoryScreen({
    super.key,
    this.initialTabIndex = 0,
    this.focus = AttendanceReportFocus.all,
  });

  @override
  State<AttendanceHistoryScreen> createState() => _AttendanceHistoryScreenState();
}

class _AttendanceHistoryScreenState extends State<AttendanceHistoryScreen>
    with TickerProviderStateMixin {
  late TabController _tabController;
  final CashierAccountabilityDao _acctDao = CashierAccountabilityDao();

  bool _loadingSupervision = true;
  Map<String, dynamic> _supervisionReport = const {};
  List<UserModel> _cashiers = const [];
  String _datePreset = 'month';
  late DateTime _startDate;
  late DateTime _endDate;
  String _branchFilter = 'semua';
  int? _cashierFilter;
  String _depositStatusFilter = 'semua';
  String _settlementStatusFilter = 'semua';
  String _photoSubFilter = 'semua'; // 'semua' | 'absensi' | 'bukti_kasir'
  int? _loadedForUserId;
  String? _loadedForUserRole;
  bool _initialLoaded = false;

  int get _tabCount => widget.focus == AttendanceReportFocus.all ? 4 : 2;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _startDate = DateTime(now.year, now.month, 1);
    _endDate = DateTime(now.year, now.month, now.day, 23, 59, 59);
    _tabController = TabController(
      length: _tabCount,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, _tabCount - 1),
    );
  }

  @override
  void didUpdateWidget(covariant AttendanceHistoryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus) {
      final oldController = _tabController;
      _tabController = TabController(
        length: _tabCount,
        vsync: this,
        initialIndex: widget.initialTabIndex.clamp(0, _tabCount - 1),
      );
      WidgetsBinding.instance.addPostFrameCallback((_) => oldController.dispose());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final user = Provider.of<AuthProvider>(context).currentUser;
    if (!_initialLoaded ||
        _loadedForUserId != user?.id ||
        _loadedForUserRole != user?.role) {
      final firstTime = !_initialLoaded;
      _initialLoaded = true;
      _loadedForUserId = user?.id;
      _loadedForUserRole = user?.role;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (firstTime) {
          Provider.of<AttendanceProvider>(context, listen: false).loadAttendances();
        }
        _loadSupervisionData();
      });
    }
  }

  Future<void> _loadSupervisionData() async {
    if (!mounted) return;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final user = auth.currentUser;
    final canViewAll = user?.canViewAllAttendance == true || user?.isOwnerOrAdmin == true;
    final effectiveCashierId = canViewAll ? _cashierFilter : (user?.id ?? -1);

    setState(() => _loadingSupervision = true);
    try {
      final results = await Future.wait([
        _acctDao.getSupervisionReport(
          start: _startDate,
          end: _endDate,
          branchName: _branchFilter,
          cashierId: effectiveCashierId,
          depositStatus: _depositStatusFilter,
          settlementStatus: _settlementStatusFilter,
        ),
        DatabaseHelper.instance.getUsers(),
      ]);
      if (!mounted) return;
      setState(() {
        _supervisionReport = results[0] as Map<String, dynamic>;
        _cashiers = (results[1] as List<UserModel>).where((u) => u.isActive).toList();
        _loadingSupervision = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingSupervision = false);
    }
  }

  Future<void> _applyDatePreset(String preset) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (preset == 'custom') {
      final range = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: DateTime(now.year + 1),
        initialDateRange: DateTimeRange(
          start: _startDate,
          end: _endDate.isAfter(today) ? today : _endDate,
        ),
      );
      if (range == null) return;
      _datePreset = 'custom';
      _startDate = DateTime(range.start.year, range.start.month, range.start.day);
      _endDate = DateTime(range.end.year, range.end.month, range.end.day, 23, 59, 59);
    } else {
      _datePreset = preset;
      switch (preset) {
        case 'today':
          _startDate = today;
          _endDate = DateTime(today.year, today.month, today.day, 23, 59, 59);
          break;
        case 'yesterday':
          final y = today.subtract(const Duration(days: 1));
          _startDate = y;
          _endDate = DateTime(y.year, y.month, y.day, 23, 59, 59);
          break;
        case 'week':
          _startDate = today.subtract(const Duration(days: 6));
          _endDate = DateTime(today.year, today.month, today.day, 23, 59, 59);
          break;
        case 'month':
        default:
          _startDate = DateTime(today.year, today.month, 1);
          _endDate = DateTime(today.year, today.month, today.day, 23, 59, 59);
          break;
      }
    }
    await _loadSupervisionData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _showAdminCorrectDialog(AttendanceModel att) async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final attProv = Provider.of<AttendanceProvider>(context, listen: false);
    final admin = auth.currentUser;
    if (admin == null || !admin.isOwnerOrAdmin) return;

    String status = att.status == 'terlambat' ? 'terlambat' : 'tepat_waktu';
    final lateCtrl = TextEditingController(text: att.lateMinutes.toString());
    final noteCtrl = TextEditingController(text: att.correctionNote);
    String? errMsg;
    bool saving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDState) => AlertDialog(
          title: Text('Koreksi Admin • ${att.employeeName}', style: const TextStyle(fontSize: 16)),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Absen ${att.type.toUpperCase()} • ${DateHelper.formatFull(att.timestamp)}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: status,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Status Kedisiplinan Terkoreksi',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => const ['TEPAT WAKTU', 'TERLAMBAT']
                        .map(
                          (l) => Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                          ),
                        )
                        .toList(),
                    items: const [
                      DropdownMenuItem(value: 'tepat_waktu', child: Text('TEPAT WAKTU', maxLines: 1, overflow: TextOverflow.ellipsis)),
                      DropdownMenuItem(value: 'terlambat', child: Text('TERLAMBAT', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      setDState(() {
                        status = v ?? 'tepat_waktu';
                        if (status == 'tepat_waktu') lateCtrl.text = '0';
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: lateCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Menit Keterlambatan'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Alasan Koreksi Owner/Admin *',
                      hintText: 'Misal: Izin dinas / kendala teknis',
                    ),
                  ),
                  if (errMsg != null) ...[
                    const SizedBox(height: 8),
                    Text(errMsg!, style: const TextStyle(color: AppTheme.accentRed, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Batal')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final lateMin = int.tryParse(lateCtrl.text.trim()) ?? 0;
                      if (noteCtrl.text.trim().isEmpty) {
                        setDState(() => errMsg = 'Alasan koreksi wajib diisi.');
                        return;
                      }
                      setDState(() {
                        saving = true;
                        errMsg = null;
                      });
                      try {
                        await DatabaseHelper.instance.correctAttendanceByAdmin(
                          attendanceId: att.id!,
                          newStatus: status,
                          newLateMinutes: status == 'tepat_waktu' ? 0 : lateMin,
                          correctionNote: noteCtrl.text.trim(),
                          admin: admin,
                        );
                        await attProv.loadAttendances();
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Koreksi absensi berhasil disimpan & dicatat di Log Audit.'),
                              backgroundColor: AppTheme.success,
                            ),
                          );
                        }
                      } catch (e) {
                        setDState(() {
                          saving = false;
                          errMsg = e.toString().replaceFirst('Bad state: ', '');
                        });
                      }
                    },
              child: Text(saving ? 'Menyimpan...' : 'Simpan Koreksi'),
            ),
          ],
        ),
      ),
    ).whenComplete(() {
      Future.delayed(const Duration(milliseconds: 350), () {
        lateCtrl.dispose();
        noteCtrl.dispose();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final attProv = Provider.of<AttendanceProvider>(context);
    final settings = Provider.of<SettingsProvider>(context);
    final auth = Provider.of<AuthProvider>(context);
    final user = auth.currentUser;
    final isOwnerOrAdmin = user?.isOwnerOrAdmin == true;
    final canViewAllAttendance = user?.canViewAllAttendance == true || isOwnerOrAdmin;
    final canCorrectAttendance = user?.canCorrectAttendance == true;
    final canViewDashboard =
        canViewAllAttendance || user?.canViewAllShifts == true || user?.canRecordCollectiveAttendance == true;

    final depositsTab = CashierDepositsSupervisionTab(
      report: _supervisionReport,
      loading: _loadingSupervision,
      datePreset: _datePreset,
      startDate: _startDate,
      endDate: _endDate,
      branchFilter: _branchFilter,
      cashierFilter: isOwnerOrAdmin ? _cashierFilter : auth.currentUser?.id,
      depositStatusFilter: _depositStatusFilter,
      settlementStatusFilter: _settlementStatusFilter,
      cashiers: _cashiers,
      canAdminVerify: isOwnerOrAdmin,
      onDatePresetChanged: _applyDatePreset,
      onBranchChanged: (v) {
        _branchFilter = v;
        _loadSupervisionData();
      },
      onCashierChanged: (id) {
        _cashierFilter = id;
        _loadSupervisionData();
      },
      onDepositStatusChanged: (s) {
        _depositStatusFilter = s;
        _loadSupervisionData();
      },
      onSettlementStatusChanged: (s) {
        _settlementStatusFilter = s;
        _loadSupervisionData();
      },
      onRefresh: _loadSupervisionData,
    );
    final discrepancyTab = DiscrepancySettlementTab(
      report: _supervisionReport,
      loading: _loadingSupervision,
      canAdminDecide: isOwnerOrAdmin,
      onRefresh: _loadSupervisionData,
    );

    final String appBarTitle;
    final List<Tab> tabs;
    final List<Widget> tabViews;
    switch (widget.focus) {
      case AttendanceReportFocus.discipline:
        appBarTitle = 'Rekap Absensi & Kedisiplinan';
        tabs = const [
          Tab(text: 'Rekap Kedisiplinan'),
          Tab(text: 'Foto Absensi Selfie'),
        ];
        tabViews = [
          _buildDisciplineSummaryTab(attProv),
          _buildPhotoLogsTab(
            attProv,
            settings,
            canViewAllAttendance,
            canCorrectAttendance: canCorrectAttendance,
            attendanceOnly: true,
          ),
        ];
        break;
      case AttendanceReportFocus.deposits:
        appBarTitle = 'Setoran & Selisih Kasir';
        tabs = const [
          Tab(text: 'Setoran & Kas'),
          Tab(text: 'Selisih & Pelunasan'),
        ];
        tabViews = [
          depositsTab,
          discrepancyTab,
        ];
        break;
      case AttendanceReportFocus.all:
        appBarTitle = 'Kedisiplinan & Setoran Kasir';
        tabs = const [
          Tab(text: 'Rekap Kedisiplinan'),
          Tab(text: 'Setoran & Kas'),
          Tab(text: 'Selisih & Pelunasan'),
          Tab(text: 'Galeri Foto & Bukti'),
        ];
        tabViews = [
          _buildDisciplineSummaryTab(attProv),
          depositsTab,
          discrepancyTab,
          _buildPhotoLogsTab(
            attProv,
            settings,
            canViewAllAttendance,
            canCorrectAttendance: canCorrectAttendance,
          ),
        ];
        break;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(appBarTitle),
        actions: [
          if (canViewDashboard)
            IconButton(
              icon: const Icon(Icons.groups_rounded),
              tooltip: 'Dashboard Kehadiran & Shift',
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const DailyOperationsDashboardScreen(),
                  ),
                );
                if (mounted) {
                  await attProv.loadAttendances();
                  await _loadSupervisionData();
                }
              },
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: _tabCount > 2,
          tabAlignment: _tabCount > 2 ? TabAlignment.start : TabAlignment.fill,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          indicatorColor: AppTheme.accentOrange,
          tabs: tabs,
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: tabViews,
      ),
    );
  }

  Widget _buildDisciplineSummaryTab(AttendanceProvider attProv) {
    final summaries = attProv.getWeeklyDisciplineSummary();

    if (summaries.isEmpty) {
      return const Center(child: Text('Belum ada data absensi untuk direkap.'));
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: summaries.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final s = summaries[index];
        final rate = s.disciplineRate;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      s.employeeName,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: rate >= 80 ? Colors.green.shade100 : Colors.red.shade100,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'Kedisiplinan: ${rate.toStringAsFixed(0)}%',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: rate >= 80 ? Colors.green.shade800 : Colors.red.shade800,
                        ),
                      ),
                    ),
                  ],
                ),
                const Divider(height: 20),

                Row(
                  children: [
                    Expanded(
                      child: _buildSummaryItem('Total Masuk', '${s.totalPresent} Hari', Colors.blue),
                    ),
                    Expanded(
                      child: _buildSummaryItem('Tepat Waktu', '${s.onTimeCount} Hari', Colors.green),
                    ),
                    Expanded(
                      child: _buildSummaryItem('Terlambat', '${s.lateCount} Kali', Colors.red),
                    ),
                  ],
                ),
                if (s.totalLateMinutes > 0) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Akumulasi Keterlambatan: ${s.totalLateMinutes} Menit',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppTheme.accentRed),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSummaryItem(String label, String value, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.textMuted)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: color)),
      ],
    );
  }

  Widget _buildPhotoLogsTab(
    AttendanceProvider attProv,
    SettingsProvider settings,
    bool canViewAllAttendance, {
    bool canCorrectAttendance = false,
    bool attendanceOnly = false,
  }) {
    final allEvidence =
        (_supervisionReport['evidencePhotos'] as List<EvidencePhotoModel>?) ?? const [];
    final currentUserId = Provider.of<AuthProvider>(context, listen: false).currentUser?.id;
    final evidencePhotos = canViewAllAttendance
        ? allEvidence
        : allEvidence.where((e) => e.uploadedById == currentUserId).toList();
    final attendances = canViewAllAttendance
        ? attProv.attendances
        : attProv.attendances.where((a) => a.employeeId == currentUserId).toList();

    return RefreshIndicator(
      onRefresh: () async {
        await attProv.loadAttendances();
        await _loadSupervisionData();
      },
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          if (!attendanceOnly) ...[
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final opt in const {
                  'semua': 'Semua Foto',
                  'bukti_kasir': 'Bukti Setoran / Kasir',
                  'absensi': 'Foto Absensi Selfie',
                }.entries)
                  ChoiceChip(
                    label: Text(
                      opt.value,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _photoSubFilter == opt.key ? Colors.white : AppTheme.textDark,
                      ),
                    ),
                    selected: _photoSubFilter == opt.key,
                    selectedColor: AppTheme.primaryGreen,
                    onSelected: (_) => setState(() => _photoSubFilter = opt.key),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (_photoSubFilter == 'semua' || _photoSubFilter == 'bukti_kasir')
              EvidencePhotoGallerySection(photos: evidencePhotos),
          ],
          if (attendanceOnly || _photoSubFilter == 'semua' || _photoSubFilter == 'absensi') ...[
            if (attendances.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: Text('Belum ada foto absensi yang tersimpan.')),
              )
            else ...[
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Foto Absensi Selfie & Hash',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                ),
              ),
              for (final a in attendances) ...[
                _buildAttendancePhotoCard(
                  a,
                  settings,
                  canCorrectAttendance: canCorrectAttendance,
                ),
                const SizedBox(height: 10),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildAttendancePhotoCard(
      AttendanceModel a, SettingsProvider settings, {required bool canCorrectAttendance}) {
    final photoFile = File(a.photoPath);

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 72,
                    height: 96,
                    color: Colors.grey.shade200,
                    child: photoFile.existsSync()
                        ? Image.file(photoFile, fit: BoxFit.cover)
                        : const Icon(Icons.person, size: 36, color: Colors.grey),
                  ),
                ),
                const SizedBox(width: 12),

                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              a.employeeName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: a.isLate ? Colors.red.shade100 : Colors.green.shade100,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              a.isLate ? 'TERLAMBAT' : 'TEPAT WAKTU',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.bold,
                                color: a.isLate ? Colors.red.shade800 : Colors.green.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${a.type.toUpperCase()} • ${DateHelper.formatFull(a.timestamp)}',
                        style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Token: ${a.challengeCode} • Hash: ${a.validationHash}',
                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: Colors.amber),
                      ),
                      Text(
                        '${AttendanceMethod.label(a.attendanceMethod)} • ${AttendanceVerificationStatus.label(a.verificationStatus)}${a.deviceInfo.isNotEmpty ? " • ${a.deviceInfo}" : ""}',
                        style: const TextStyle(fontSize: 10.5, color: AppTheme.textMuted),
                      ),
                      if (a.recordedByUserName.isNotEmpty && a.recordedByUserId != a.employeeId)
                        Text(
                          'Dicatat oleh: ${a.recordedByUserName}',
                          style: const TextStyle(fontSize: 10.5, color: AppTheme.accentIndigo),
                        ),
                      if (a.notes.isNotEmpty)
                        Text(
                          'Catatan: ${a.notes}',
                          style: const TextStyle(fontSize: 10.5, color: AppTheme.textSecondary),
                        ),
                      if (a.isCorrected)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Dikoreksi Admin: ${a.correctionNote}',
                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: AppTheme.accentOrange),
                          ),
                        ),
                    ],
                  ),
                ),

                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.share_rounded, color: Colors.green),
                      tooltip: 'Kirim Ulang ke WA Owner',
                      onPressed: () async {
                        await WhatsAppService.sendAttendanceToAdmin(
                          attendance: a,
                          ownerPhone: settings.ownerPhone,
                          storeName: settings.storeName,
                        );
                      },
                    ),
                    if (canCorrectAttendance && a.id != null)
                      IconButton(
                        icon: const Icon(Icons.edit_note_rounded, color: AppTheme.accentOrange),
                        tooltip: 'Koreksi Audit Admin',
                        onPressed: () => _showAdminCorrectDialog(a),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
  }
}
