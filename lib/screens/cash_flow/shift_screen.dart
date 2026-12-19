import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../database/cashier_accountability_dao.dart';
import '../../database/db_helper.dart';
import '../../models/attendance.dart';
import '../../models/cash_register.dart';
import '../../models/cashier_accountability.dart';
import '../../models/shift.dart';
import '../../providers/attendance_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/cash_flow_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/evidence_photo_service.dart';
import '../../services/whatsapp_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';
import '../attendance/admin_override_dialog.dart';
import '../attendance/attendance_camera_screen.dart';
import '../attendance/daily_operations_dashboard_screen.dart';

class ShiftScreen extends StatefulWidget {
  const ShiftScreen({super.key});

  @override
  State<ShiftScreen> createState() => _ShiftScreenState();
}

class _ShiftScreenState extends State<ShiftScreen> {
  final TextEditingController _startingCashCtrl = TextEditingController(text: '100000');
  final TextEditingController _actualCashCtrl = TextEditingController();
  final TextEditingController _closeNoteCtrl = TextEditingController();
  final TextEditingController _customDepositCtrl = TextEditingController();
  bool _alsoCloseAccountability = true;
  bool _depositAllPhysical = true;
  bool _ownerSelfConfirmClose = false;

  AttendanceProvider? _tryReadAttendance({bool listen = false}) {
    try {
      return Provider.of<AttendanceProvider>(context, listen: listen);
    } catch (_) {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final auth = Provider.of<AuthProvider>(context, listen: false);
      Provider.of<CashFlowProvider>(context, listen: false).checkOpenShift(
        cashierId: auth.currentUser?.id,
        terminalId: 'ADMIN',
      );
      if (auth.currentUser?.canViewAllShifts == true ||
          auth.currentUser?.canViewAllAttendance == true) {
        _tryReadAttendance()?.loadDailyOperationsDashboard();
      }
    });
  }

  Future<void> _handleOpenShiftPressed(
    CashFlowProvider cashFlow,
    AuthProvider auth,
  ) async {
    final startCash =
        double.tryParse(_startingCashCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ??
            0.0;
    final user = auth.currentUser;
    final cashierId = user?.id ?? 1;
    final cashierName = user?.name ?? 'Kasir';

    try {
      await cashFlow.startShift(
        cashierId: cashierId,
        cashierName: cashierName,
        startingCash: startCash,
        terminalId: 'ADMIN',
      );
      await auth.logAction(
        'buka_shift',
        'Buka shift kasir $cashierName dengan modal: ${CurrencyHelper.format(startCash)}',
        module: 'shift',
      );
      if (mounted) {
        await _tryReadAttendance()?.loadDailyOperationsDashboard();
      }
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Bad state: ', '');
      if (!msg.contains('ATTENDANCE_REQUIRED')) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), backgroundColor: AppTheme.accentRed),
        );
        return;
      }

      // Attendance policy strictly requires check-in before shift: offer Selfie OR Admin PIN Override
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Row(
            children: [
              Icon(Icons.how_to_reg_rounded, color: AppTheme.accentOrange),
              SizedBox(width: 8),
              Expanded(child: Text('Absensi Masuk Diperlukan')),
            ],
          ),
          content: Text(
            'Kasir "$cashierName" belum melakukan absensi masuk hari ini.\n\n'
            'Sesuai kebijakan toko (Ketat), kasir harus absen masuk dulu atau mendapat otorisasi PIN Admin/Owner/Supervisor.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, null),
              child: const Text('Batal'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('btn_shift_override_pin'),
              icon: const Icon(Icons.admin_panel_settings_rounded, size: 17),
              label: const Text('Otorisasi Admin (PIN)'),
              onPressed: () => Navigator.pop(ctx, 'override'),
            ),
            ElevatedButton.icon(
              key: const ValueKey('btn_shift_go_checkin'),
              icon: const Icon(Icons.camera_front_rounded, size: 17),
              label: const Text('Absen Selfie Sekarang'),
              onPressed: () => Navigator.pop(ctx, 'checkin'),
            ),
          ],
        ),
      );

      if (!mounted || choice == null) return;
      if (choice == 'checkin') {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const AttendanceCameraScreen()),
        );
        if (!mounted) return;
        await cashFlow.checkOpenShift(cashierId: cashierId, terminalId: 'ADMIN');
      } else if (choice == 'override') {
        final overrideRes = await showAdminOverrideDialog(
          context,
          title: 'Otorisasi Buka Shift Tanpa Absen Mandiri',
          subtitle:
              'Masukkan PIN Owner, Admin, atau Supervisor untuk mengesahkan kehadiran & membuka shift kasir "$cashierName".',
          permissionCheck: (u) =>
              u.canRecordCollectiveAttendance || u.canManageOthersShifts,
          deniedMessage:
              'Akun tersebut tidak memiliki wewenang mengotorisasi pembukaan shift.',
          defaultReason: 'Otorisasi buka shift darurat oleh Admin',
          confirmLabel: 'Sahkan & Buka Shift',
        );
        if (overrideRes == null || !mounted) return;
        try {
          await cashFlow.startShift(
            cashierId: cashierId,
            cashierName: cashierName,
            startingCash: startCash,
            terminalId: 'ADMIN',
            adminAuthorizer: overrideRes.authorizer,
            adminOverrideReason: overrideRes.reason,
          );
          await auth.logAction(
            'buka_shift_oleh_admin',
            'Buka shift $cashierName diotorisasi oleh ${overrideRes.authorizer.name} (${overrideRes.reason})',
            module: 'shift',
          );
          if (mounted) {
            await _tryReadAttendance()?.loadDailyOperationsDashboard();
          }
        } catch (err2) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(err2.toString().replaceFirst('Bad state: ', '')),
                backgroundColor: AppTheme.accentRed,
              ),
            );
          }
        }
      }
    }
  }

  @override
  void dispose() {
    _startingCashCtrl.dispose();
    _actualCashCtrl.dispose();
    _closeNoteCtrl.dispose();
    _customDepositCtrl.dispose();
    super.dispose();
  }

  Future<void> _executeUnifiedShiftClose({
    required CashFlowProvider cashFlow,
    required AuthProvider auth,
    required SettingsProvider settings,
    required ShiftModel shift,
    required bool closeDrawerShift,
    required bool alsoCloseAccountability,
  }) async {
    final actor = auth.currentUser;
    if (actor == null) return;
    final count =
        double.tryParse(_actualCashCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
    final note = _closeNoteCtrl.text.trim();
    if (closeDrawerShift && (count - shift.expectedCash).abs() > 0.01 && note.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Terdapat selisih kas laci. Catatan penjelasan wajib diisi sebelum menutup shift.',
          ),
          backgroundColor: AppTheme.accentRed,
        ),
      );
      return;
    }

    final useSelfConfirm = actor.isOwnerOrAdmin && _ownerSelfConfirmClose;
    double? customDep;
    if (alsoCloseAccountability && !useSelfConfirm && !_depositAllPhysical) {
      customDep = double.tryParse(
            _customDepositCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''),
          ) ??
          0.0;
    }

    try {
      final endResult = await cashFlow.endShiftUnified(
        actor: actor,
        actualCashCount: count,
        note: note,
        closeDrawerShift: closeDrawerShift,
        alsoCloseAccountability: alsoCloseAccountability,
        reportedDepositAmount: customDep,
        reportAllPhysicalAsDeposit: useSelfConfirm || _depositAllPhysical,
        ownerSelfConfirm: useSelfConfirm,
        approvePendingExpensesOnSelfConfirm: useSelfConfirm,
      );

      final closedShift = endResult['shift'] as ShiftModel?;
      final closedSess = endResult['closedSession'] as CashierAccountabilitySessionModel?;
      final autoConfirmed = endResult['autoConfirmedDeposit'] == true;
      final totalTrx = (endResult['totalTransactions'] as int?) ?? 0;
      final totalGrossProfit =
          (endResult['totalGrossProfit'] as num?)?.toDouble() ?? 0.0;

      if (closedShift != null) {
        await auth.logAction(
          'tutup_shift',
          'Tutup shift kasir ${closedShift.cashierName}: Fisik: ${CurrencyHelper.format(count)}, Selisih: ${CurrencyHelper.format(closedShift.difference ?? 0.0)}'
              '${closedSess != null ? " + Sesi ${closedSess.sessionCode}${autoConfirmed ? " (Disahkan)" : ""}" : ""}',
          module: 'shift',
          objectId: 'SHIFT-${closedShift.id}',
        );
      } else if (closedSess != null) {
        await auth.logAction(
          'tutup_sesi_kasir',
          'Tutup sesi pribadi ${closedSess.sessionCode} tanpa menutup laci bersama (Fisik: ${CurrencyHelper.format(count)})',
          module: 'shift',
          objectId: closedSess.sessionCode,
        );
      }

      _actualCashCtrl.clear();
      _closeNoteCtrl.clear();
      _customDepositCtrl.clear();

      if (!mounted) return;
      await _tryReadAttendance()?.loadDailyOperationsDashboard();
      if (!mounted) return;

      final summaryLines = <String>[
        if (closedShift != null) 'Total $totalTrx transaksi tercatat pada shift ini.',
        if (closedSess != null)
          autoConfirmed
              ? 'Sesi setoran ${closedSess.sessionCode} langsung disahkan masuk kas toko.'
              : 'Sesi setoran ${closedSess.sessionCode} ikut ditutup & siap diperiksa Admin.',
        if (closedShift != null)
          '\nIngin langsung kirim ringkasan laporan shift ini ke WhatsApp Owner?',
      ];

      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(closedShift != null ? 'Shift & Setoran Ditutup' : 'Sesi Kas Ditutup'),
          content: Text(summaryLines.join('\n')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Tutup'),
            ),
            OutlinedButton.icon(
              key: const ValueKey('btn_post_shift_checkout'),
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Lanjut Absen Pulang'),
              onPressed: () async {
                Navigator.pop(ctx);
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const AttendanceCameraScreen(
                      initialType: 'pulang',
                    ),
                  ),
                );
              },
            ),
            if (closedShift != null)
              ElevatedButton.icon(
                icon: const Icon(Icons.share_rounded),
                label: const Text('Kirim ke WA Owner'),
                onPressed: () async {
                  Navigator.pop(ctx);
                  await WhatsAppService.sendShiftReportToAdmin(
                    shift: closedShift,
                    ownerPhone: settings.ownerPhone,
                    storeName: settings.storeName,
                    totalTransactions: totalTrx,
                    totalGrossProfit: totalGrossProfit,
                  );
                },
              ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e
                  .toString()
                  .replaceFirst('Bad state: ', '')
                  .replaceFirst('ArgumentError: ', ''),
            ),
            backgroundColor: AppTheme.accentRed,
          ),
        );
      }
    }
  }

  Future<void> _showAdminCorrectDialog(ShiftModel closedShift) async {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final cashFlow = Provider.of<CashFlowProvider>(context, listen: false);
    final admin = auth.currentUser;
    if (admin == null || !admin.isOwnerOrAdmin) return;

    final cashCtrl = TextEditingController(
      text: (closedShift.actualCash ?? closedShift.expectedCash).toInt().toString(),
    );
    final noteCtrl = TextEditingController();
    String? errMsg;
    bool saving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDState) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.admin_panel_settings_rounded, color: AppTheme.accentOrange),
              SizedBox(width: 8),
              Expanded(child: Text('Koreksi Audit Shift Tertutup')),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Shift #${closedShift.id} • Kasir: ${closedShift.cashierName}\nKas Sistem: ${CurrencyHelper.format(closedShift.expectedCash)}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: cashCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Nominal Kas Fisik Terkoreksi (Rp) *',
                      prefixText: 'Rp ',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Alasan Koreksi Owner/Admin *',
                      hintText: 'Wajib diisi untuk jejak audit',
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
                      final newCash = double.tryParse(cashCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''));
                      if (newCash == null) {
                        setDState(() => errMsg = 'Nominal kas tidak valid.');
                        return;
                      }
                      if (noteCtrl.text.trim().isEmpty) {
                        setDState(() => errMsg = 'Alasan koreksi wajib diisi.');
                        return;
                      }
                      setDState(() {
                        saving = true;
                        errMsg = null;
                      });
                      try {
                        await DatabaseHelper.instance.adminCorrectShift(
                          shiftId: closedShift.id!,
                          newActualCash: newCash,
                          correctionNote: noteCtrl.text.trim(),
                          admin: admin,
                        );
                        await cashFlow.checkOpenShift();
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Koreksi shift tercatat dalam audit log.'),
                              backgroundColor: AppTheme.success,
                            ),
                          );
                        }
                      } catch (e) {
                        setDState(() {
                          saving = false;
                          errMsg = e.toString().replaceFirst('Bad state: ', '').replaceFirst('ArgumentError: ', '');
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
        cashCtrl.dispose();
        noteCtrl.dispose();
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final cashFlow = Provider.of<CashFlowProvider>(context);
    final auth = Provider.of<AuthProvider>(context);
    final settings = Provider.of<SettingsProvider>(context, listen: false);
    final shift = cashFlow.currentShift;
    final closedHistory = cashFlow.shiftHistory.where((s) => !s.isOpen).toList();
    final isOwnerOrAdmin = auth.currentUser?.isOwnerOrAdmin == true;
    final canViewAllShifts = auth.currentUser?.canViewAllShifts == true || isOwnerOrAdmin;
    final activeCheckIn = cashFlow.activeCheckIn;
    final checkInPolicy = AttendancePolicyMode.normalize(settings.attendanceRequiredBeforeShift);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Manajemen Shift Kasir'),
        actions: [
          if (canViewAllShifts || auth.currentUser?.canViewAllAttendance == true)
            IconButton(
              icon: const Icon(Icons.groups_rounded),
              tooltip: 'Dashboard Absensi & Multi-Kasir',
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const DailyOperationsDashboardScreen(),
                  ),
                );
                if (!mounted) return;
                await cashFlow.checkOpenShift(
                  cashierId: auth.currentUser?.id,
                  terminalId: 'ADMIN',
                );
              },
            ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildAttendancePreCheckBanner(
                  cashFlow: cashFlow,
                  auth: auth,
                  activeCheckIn: activeCheckIn,
                  policy: checkInPolicy,
                ),
                const SizedBox(height: 12),
                if (cashFlow.isShiftOpen && shift != null) ...[
                  // Active Shift Summary Card
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.primaryGreen.withValues(alpha: 0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Expanded(
                              child: Text(
                                'Shift Aktif',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.green.shade100,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'TERBUKA',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.green.shade800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text('Kasir: ${shift.cashierName}', style: const TextStyle(fontSize: 13)),
                        Text(
                          'Laci Kas: #${shift.cashRegisterId} • Terminal: ${shift.terminalId} • ${shift.drawerMode == DrawerMode.individualDrawer ? "Laci Terpisah" : "Laci Bersama"}',
                          style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                        Text('Mulai: ${DateHelper.formatFull(shift.startTime)}',
                            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                        const Divider(height: 20),

                        _buildShiftRow('Modal Awal (Kas Floating)', CurrencyHelper.format(shift.startingCash)),
                        _buildShiftRow('Penjualan Tunai', CurrencyHelper.format(shift.totalSalesCash)),
                        _buildShiftRow('Penjualan QRIS', CurrencyHelper.format(shift.totalSalesQris)),
                        _buildShiftRow('Penjualan Transfer', CurrencyHelper.format(shift.totalSalesTransfer)),
                        _buildShiftRow('Penjualan Kasbon', CurrencyHelper.format(shift.totalSalesKasbon)),
                        _buildShiftRow('Kas Masuk Lain', '+${CurrencyHelper.format(shift.totalCashIn)}'),
                        _buildShiftRow('Pengeluaran / Pembelian Kas Laci', '-${CurrencyHelper.format(shift.totalCashOut)}'),
                        _buildShiftRow('Retur Tunai', '-${CurrencyHelper.format(shift.totalReturnCash)}'),
                        const Divider(height: 16),
                        _buildShiftRow(
                          'Ekspektasi Uang Tunai di Laci',
                          CurrencyHelper.format(shift.expectedCash),
                          isBold: true,
                          highlightColor: AppTheme.primaryGreen,
                        ),
                        if (cashFlow.isAccountabilityOpen &&
                            cashFlow.activeAccountabilitySession != null) ...[
                          const Divider(height: 16),
                          Builder(
                            builder: (_) {
                              final sess = cashFlow.activeAccountabilitySession!;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        'Kartu Setoran: ${sess.sessionCode}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                      Text(
                                        'Wajib Setor: ${CurrencyHelper.format(sess.remainingRecognizedToDeposit)}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: sess.remainingRecognizedToDeposit > 0.01
                                              ? AppTheme.accentOrange
                                              : AppTheme.primaryGreen,
                                        ),
                                      ),
                                      if (sess.unverifiedCashExpenses > 0.01)
                                        Text(
                                          '(Nota Blm ACC: ${CurrencyHelper.format(sess.unverifiedCashExpenses)})',
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: AppTheme.accentOrange,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.receipt_long_rounded, size: 16),
                                        label: const Text('Ajukan Pengeluaran'),
                                        onPressed: auth.currentUser == null
                                            ? null
                                            : () => _showExpenseDialog(context, cashFlow, auth, sess),
                                      ),
                                      OutlinedButton.icon(
                                        icon: const Icon(Icons.payments_outlined, size: 16),
                                        label: const Text('Lapor Setoran'),
                                        onPressed: auth.currentUser == null
                                            ? null
                                            : () => _showDepositDialog(context, cashFlow, auth, sess),
                                      ),
                                    ],
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Close Shift Card
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Material(
                      type: MaterialType.transparency,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                        const Text(
                          'Rekonsiliasi Tutup Shift',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppTheme.textDark),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Hitung fisik uang tunai di laci kasir. Jika ada selisih dari kas sistem, catatan penjelasan wajib diisi.',
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _actualCashCtrl,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          decoration: const InputDecoration(
                            labelText: 'Nominal Uang Tunai Fisik di Laci *',
                            prefixText: 'Rp ',
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        const SizedBox(height: 10),
                        Builder(
                          builder: (_) {
                            final count = double.tryParse(_actualCashCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
                            final hasDiff = _actualCashCtrl.text.isNotEmpty && (count - shift.expectedCash).abs() > 0.01;
                            return TextField(
                              controller: _closeNoteCtrl,
                              decoration: InputDecoration(
                                labelText: hasDiff
                                    ? 'Catatan Keterangan Selisih (WAJIB DIISI) *'
                                    : 'Catatan Kasir (Opsional)',
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 16),

                        if (_actualCashCtrl.text.isNotEmpty) ...[
                          Builder(
                            builder: (context) {
                              final count = double.tryParse(_actualCashCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
                              final diff = count - shift.expectedCash;
                              final isBalanced = diff.abs() <= 0.01;
                              final isOver = diff > 0;

                              return Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: isBalanced
                                      ? Colors.green.shade50
                                      : (isOver ? Colors.blue.shade50 : Colors.red.shade50),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: isBalanced ? Colors.green : (isOver ? Colors.blue : Colors.red),
                                  ),
                                ),
                                child: AppBreakpoints.spaceBetweenRow(
                                  const Text('Status Selisih:', style: TextStyle(fontWeight: FontWeight.bold)),
                                  Text(
                                    isBalanced
                                        ? 'SESUAI (Rp 0)'
                                        : (isOver
                                            ? 'LEBIH (+${CurrencyHelper.format(diff)})'
                                            : 'KURANG (${CurrencyHelper.format(diff)})'),
                                    textAlign: TextAlign.right,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14,
                                      color: isBalanced
                                          ? Colors.green.shade800
                                          : (isOver ? Colors.blue.shade800 : Colors.red.shade800),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                        ],

                        Builder(
                          builder: (_) {
                            final activeUser = auth.currentUser;
                            final sess = cashFlow.activeAccountabilitySession;
                            final hasOpenAcct = cashFlow.isAccountabilityOpen && sess != null;
                            final isSharedOtherCashier = hasOpenAcct &&
                                shift.drawerMode == DrawerMode.sharedDrawer &&
                                activeUser != null &&
                                shift.cashierId != activeUser.id;
                            final canSubmitClose = _actualCashCtrl.text.trim().isNotEmpty;

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (isSharedOtherCashier) ...[
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    margin: const EdgeInsets.only(bottom: 10),
                                    decoration: BoxDecoration(
                                      color: Colors.teal.shade50,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: Colors.teal.shade200),
                                    ),
                                    child: Text(
                                      'Laci bersama dibuka oleh ${shift.cashierName}. Anda dapat menutup tugas setoran pribadi (${sess.sessionCode}) tanpa menutup laci toko.',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ] else if (hasOpenAcct) ...[
                                  SwitchListTile(
                                    key: const ValueKey('switch_close_with_accountability'),
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(
                                      'Sekaligus tutup & lapor setoran (${sess.sessionCode})',
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    subtitle: const Text(
                                      'Agar tidak perlu menutup kartu setoran terpisah setelah tutup shift',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                    value: _alsoCloseAccountability,
                                    onChanged: (v) => setState(() => _alsoCloseAccountability = v),
                                  ),
                                ],
                                if (hasOpenAcct && (_alsoCloseAccountability || isSharedOtherCashier)) ...[
                                  if (isOwnerOrAdmin)
                                    SwitchListTile(
                                      key: const ValueKey('switch_owner_self_confirm'),
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      title: const Text(
                                        'Langsung sahkan masuk kas toko',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      subtitle: const Text(
                                        'Setoran otomatis berstatus Selesai & Cocok bila uang sesuai',
                                        style: TextStyle(fontSize: 11),
                                      ),
                                      value: _ownerSelfConfirmClose,
                                      onChanged: (v) =>
                                          setState(() => _ownerSelfConfirmClose = v),
                                    ),
                                  if (!(isOwnerOrAdmin && _ownerSelfConfirmClose)) ...[
                                    SwitchListTile(
                                      key: const ValueKey('switch_deposit_all_physical'),
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      title: const Text(
                                        'Setor seluruh uang fisik di atas ke Admin',
                                        style: TextStyle(fontSize: 12.5),
                                      ),
                                      value: _depositAllPhysical,
                                      onChanged: (v) =>
                                          setState(() => _depositAllPhysical = v),
                                    ),
                                    if (!_depositAllPhysical) ...[
                                      const SizedBox(height: 6),
                                      TextField(
                                        controller: _customDepositCtrl,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Nominal Setor Penutup (Rp)',
                                          prefixText: 'Rp ',
                                          helperText:
                                              'Isi bila sebagian uang disisakan sebagai modal laci besok',
                                        ),
                                      ),
                                    ],
                                  ],
                                ],
                                const SizedBox(height: 12),
                                if (isSharedOtherCashier) ...[
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton(
                                      key: const ValueKey('btn_close_personal_shared_only'),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppTheme.primaryGreen,
                                      ),
                                      onPressed: !canSubmitClose
                                          ? null
                                          : () => _executeUnifiedShiftClose(
                                                cashFlow: cashFlow,
                                                auth: auth,
                                                settings: settings,
                                                shift: shift,
                                                closeDrawerShift: false,
                                                alsoCloseAccountability: true,
                                              ),
                                      child: const Text('TUTUP TUGAS & SETOR SAYA (LACI TETAP BUKA)'),
                                    ),
                                  ),
                                  if (isOwnerOrAdmin ||
                                      activeUser.canManageOthersShifts) ...[
                                    const SizedBox(height: 8),
                                    OutlinedButton(
                                      onPressed: !canSubmitClose
                                          ? null
                                          : () => _executeUnifiedShiftClose(
                                                cashFlow: cashFlow,
                                                auth: auth,
                                                settings: settings,
                                                shift: shift,
                                                closeDrawerShift: true,
                                                alsoCloseAccountability: true,
                                              ),
                                      child: Text(
                                        'Tutup Shift Laci Toko (${shift.cashierName})',
                                      ),
                                    ),
                                  ],
                                ] else ...[
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: AppTheme.accentOrange,
                                      ),
                                      onPressed: !canSubmitClose
                                          ? null
                                          : () => _executeUnifiedShiftClose(
                                                cashFlow: cashFlow,
                                                auth: auth,
                                                settings: settings,
                                                shift: shift,
                                                closeDrawerShift: true,
                                                alsoCloseAccountability:
                                                    hasOpenAcct && _alsoCloseAccountability,
                                              ),
                                      child: const Text('TUTUP SHIFT KASIR SEKARANG'),
                                    ),
                                  ),
                                ],
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                    ),
                  ),
                ] else ...[
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.point_of_sale_rounded, size: 54, color: AppTheme.primaryGreen),
                        const SizedBox(height: 12),
                        const Text(
                          'Shift Kasir Sedang Tertutup',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Masukkan modal uang kembalian awal di laci untuk memulai penjualan hari ini.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _startingCashCtrl,
                          keyboardType: TextInputType.number,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                          decoration: const InputDecoration(
                            labelText: 'Modal Awal Kas (Laci)',
                            prefixText: 'Rp ',
                          ),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton(
                            key: const ValueKey('btn_open_shift_now'),
                            onPressed: () => _handleOpenShiftPressed(cashFlow, auth),
                            child: const Text('BUKA SHIFT SEKARANG', style: TextStyle(fontSize: 16)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                if (canViewAllShifts && cashFlow.openShifts.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildMultiCashierOpenShiftsCard(cashFlow, auth),
                ],
                if (!cashFlow.isShiftOpen && cashFlow.isAccountabilityOpen) ...[
                  const SizedBox(height: 16),
                  _buildPersonalAccountabilityCard(
                    context: context,
                    cashFlow: cashFlow,
                    auth: auth,
                  ),
                ] else if (!cashFlow.isAccountabilityOpen) ...[
                  const SizedBox(height: 16),
                  Container(
                    decoration: AppTheme.cardDecoration(),
                    clipBehavior: Clip.antiAlias,
                    child: Material(
                      type: MaterialType.transparency,
                      child: Theme(
                        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                          leading: const Icon(
                            Icons.account_balance_wallet_outlined,
                            color: AppTheme.primaryGreen,
                          ),
                          title: const Text(
                            'Kasir Keliling / Tanpa Laci? (Kas Pribadi)',
                            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                          ),
                          subtitle: const Text(
                            'Opsional: gunakan hanya jika kasir memegang dompet atau tas pinggang terpisah dari laci utama.',
                            style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                          ),
                          children: [
                            const SizedBox(height: 6),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                icon: const Icon(Icons.add_circle_outline_rounded),
                                label: const Text('Buka Sesi Kasir Pribadi (Dompet / Cash Box)'),
                                onPressed: auth.currentUser == null
                                    ? null
                                    : () => _showOpenPersonalSessionDialog(context, cashFlow, auth),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 24),
                const Text(
                  'Riwayat Shift Tertutup',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: AppTheme.textDark),
                ),
                const SizedBox(height: 8),
                if (closedHistory.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: AppTheme.cardDecoration(),
                    child: const Text('Belum ada riwayat shift yang ditutup.', textAlign: TextAlign.center, style: TextStyle(color: AppTheme.textMuted)),
                  )
                else
                  ...closedHistory.map((s) {
                    final diff = s.difference ?? 0.0;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    'Shift #${s.id} • ${s.cashierName}',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.grey.shade200,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text('TERTUTUP (TERKUNCI)', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '${DateHelper.formatFull(s.startTime)} → ${s.endTime != null ? DateHelper.formatFull(s.endTime!) : "-"}',
                              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 14,
                              runSpacing: 4,
                              children: [
                                Text('Omzet Total: ${CurrencyHelper.format(s.totalAllSales)}', style: const TextStyle(fontSize: 11.5)),
                                Text('Kas Sistem: ${CurrencyHelper.format(s.expectedCash)}', style: const TextStyle(fontSize: 11.5)),
                                Text('Kas Fisik: ${CurrencyHelper.format(s.actualCash ?? 0)}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
                                Text(
                                  'Selisih: ${diff >= 0 ? "+" : ""}${CurrencyHelper.format(diff)}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.bold,
                                    color: diff.abs() <= 0.01 ? AppTheme.primaryGreen : AppTheme.accentRed,
                                  ),
                                ),
                              ],
                            ),
                            if (s.note.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text('Catatan: ${s.note}', style: const TextStyle(fontSize: 11, fontStyle: FontStyle.italic)),
                            ],
                            if (isOwnerOrAdmin)
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton.icon(
                                  onPressed: () => _showAdminCorrectDialog(s),
                                  icon: const Icon(Icons.edit_note_rounded, size: 17, color: AppTheme.accentOrange),
                                  label: const Text('Koreksi Audit Owner/Admin', style: TextStyle(fontSize: 11.5, color: AppTheme.accentOrange)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAttendancePreCheckBanner({
    required CashFlowProvider cashFlow,
    required AuthProvider auth,
    required AttendanceModel? activeCheckIn,
    required String policy,
  }) {
    final checkedIn = activeCheckIn != null;
    final bgColor = checkedIn
        ? Colors.green.shade50
        : policy == AttendancePolicyMode.strict
            ? Colors.orange.shade50
            : AppTheme.lightGreyBg;
    final borderColor = checkedIn
        ? AppTheme.success
        : policy == AttendancePolicyMode.strict
            ? AppTheme.accentOrange
            : AppTheme.borderLight;

    return Container(
      key: const ValueKey('shift_attendance_status_banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                checkedIn ? Icons.verified_user_rounded : Icons.person_pin_circle_rounded,
                color: checkedIn ? AppTheme.success : AppTheme.accentOrange,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      checkedIn
                          ? 'Absen Masuk Aktif: ${DateHelper.formatTime(activeCheckIn.timestamp)}'
                          : 'Kasir Belum Absen Masuk Hari Ini',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                    Text(
                      checkedIn
                          ? '${AttendanceMethod.label(activeCheckIn.attendanceMethod)} • ${activeCheckIn.status == "terlambat" ? "Terlambat ${activeCheckIn.lateMinutes}m" : "Tepat Waktu"}'
                          : policy == AttendancePolicyMode.strict
                              ? 'Kebijakan Ketat: Wajib absen masuk atau otorisasi PIN Admin untuk membuka shift.'
                              : 'Disarankan melakukan absensi masuk terlebih dahulu.',
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (!checkedIn) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.camera_front_rounded, size: 16),
                label: const Text('Absen Selfie'),
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const AttendanceCameraScreen()),
                  );
                  if (!mounted) return;
                  await cashFlow.checkOpenShift(
                    cashierId: auth.currentUser?.id,
                    terminalId: 'ADMIN',
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMultiCashierOpenShiftsCard(
    CashFlowProvider cashFlow,
    AuthProvider auth,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: AppTheme.cardDecoration(borderColor: AppTheme.primaryGreenLight),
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
                'Pantau Semua Shift Aktif (${cashFlow.openShifts.length})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              TextButton.icon(
                icon: const Icon(Icons.dashboard_rounded, size: 17),
                label: const Text('Buka Dashboard'),
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const DailyOperationsDashboardScreen(),
                    ),
                  );
                  if (!mounted) return;
                  await cashFlow.checkOpenShift(
                    cashierId: auth.currentUser?.id,
                    terminalId: 'ADMIN',
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...cashFlow.openShifts.map((s) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    const Icon(Icons.point_of_sale_rounded, size: 17, color: AppTheme.primaryGreen),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${s.cashierName} • Terminal ${s.terminalId} (Laci #${s.cashRegisterId}) • ${s.attendanceId != null ? "Absen #${s.attendanceId}" : "Override"}',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                    Text(
                      CurrencyHelper.format(s.expectedCash),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  Widget _buildShiftRow(String label, String value, {bool isBold = false, Color? highlightColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: AppBreakpoints.spaceBetweenRow(
        Text(
          label,
          style: TextStyle(
            fontSize: isBold ? 13 : 12,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        Text(
          value,
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: isBold ? 14 : 12,
            fontWeight: isBold ? FontWeight.bold : FontWeight.normal,
            color: highlightColor ?? AppTheme.textDark,
          ),
        ),
      ),
    );
  }

  Widget _buildPersonalAccountabilityCard({
    required BuildContext context,
    required CashFlowProvider cashFlow,
    required AuthProvider auth,
  }) {
    final user = auth.currentUser;
    final sess = cashFlow.activeAccountabilitySession;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.account_balance_wallet_rounded,
                  color: AppTheme.primaryGreen, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Sesi Setoran Kasir Aktif',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                ),
              ),
            ],
          ),
          if (sess != null && sess.isOpen) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppTheme.primaryGreenSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                sess.sessionCode,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.primaryGreen,
                ),
              ),
            ),
          ],
          const SizedBox(height: 6),
          const Text(
            'Shift laci belum dibuka/sudah tutup, sementara kartu setoran kasir masih aktif. Tutup & hitung uang fisik di bawah agar catatan setoran bersih.',
            style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 12),
          if (sess == null || !sess.isOpen) ...[
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.add_circle_outline_rounded),
                label: const Text('Buka Sesi Kasir Pribadi (Dompet / Cash Box)'),
                onPressed: user == null
                    ? null
                    : () => _showOpenPersonalSessionDialog(context, cashFlow, auth),
              ),
            ),
          ] else ...[
            _buildShiftRow('Wadah Penyimpanan', sess.storageLabel),
            _buildShiftRow('Modal Awal', CurrencyHelper.format(sess.openingCash)),
            _buildShiftRow(
              'Penjualan Tunai Bersih',
              CurrencyHelper.format(sess.cashSalesNet),
              highlightColor: AppTheme.primaryGreen,
            ),
            if (sess.adminCashTopup > 0)
              _buildShiftRow(
                'Tambahan Kas Admin',
                CurrencyHelper.format(sess.adminCashTopup),
                highlightColor: AppTheme.accentBlue,
              ),
            if (sess.approvedCashExpenses > 0)
              _buildShiftRow(
                'Pengeluaran Disetujui',
                '-${CurrencyHelper.format(sess.approvedCashExpenses)}',
                highlightColor: AppTheme.accentRed,
              ),
            if (sess.unverifiedCashExpenses > 0)
              _buildShiftRow(
                'Pengeluaran Menunggu Admin',
                CurrencyHelper.format(sess.unverifiedCashExpenses),
                highlightColor: AppTheme.accentOrange,
              ),
            const Divider(height: 14),
            _buildShiftRow(
              'Saldo Diakui Harus Disetor',
              CurrencyHelper.format(sess.remainingRecognizedToDeposit),
              isBold: true,
              highlightColor: AppTheme.primaryGreen,
            ),
            if (sess.unverifiedCashExpenses > 0)
              _buildShiftRow(
                'Provisional (Stlh Pengeluaran Belum Verif)',
                CurrencyHelper.format(sess.provisionalRemainingAfterUnverified),
                highlightColor: AppTheme.accentOrange,
              ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.receipt_long_rounded, size: 17),
                  label: const Text('Ajukan Pengeluaran'),
                  onPressed: user == null
                      ? null
                      : () => _showExpenseDialog(context, cashFlow, auth, sess),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.payments_outlined, size: 17),
                  label: const Text('Lapor Setoran'),
                  onPressed: user == null
                      ? null
                      : () => _showDepositDialog(context, cashFlow, auth, sess),
                ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.lock_clock_rounded, size: 17),
                  label: const Text('Tutup Sesi Kas'),
                  style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentOrange),
                  onPressed: user == null
                      ? null
                      : () => _showClosePersonalSessionDialog(context, cashFlow, auth, sess),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _showOpenPersonalSessionDialog(
    BuildContext context,
    CashFlowProvider cashFlow,
    AuthProvider auth,
  ) async {
    final user = auth.currentUser;
    if (user == null) return;
    String selectedType = StorageContainerType.waistBag;
    final labelCtrl = TextEditingController();
    final openingCtrl = TextEditingController(text: '0');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Buka Sesi Pertanggungjawaban Kas'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: selectedType,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Lokasi / Wadah Penyimpanan Uang',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => StorageContainerType.all
                        .map((t) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(StorageContainerType.label(t),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    items: StorageContainerType.all
                        .map((t) => DropdownMenuItem(
                              value: t,
                              child: Text(StorageContainerType.label(t),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => selectedType = v ?? StorageContainerType.cashBox),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: labelCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Keterangan Wadah (Opsional, cth. Tas Pinggang)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: openingCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Modal Awal Diterima (Rp)',
                      prefixText: 'Rp ',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Buka Sesi')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final openAmt = double.tryParse(openingCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      await cashFlow.startPersonalAccountabilitySession(
        cashierId: user.id ?? 1,
        cashierName: user.name,
        storageType: selectedType,
        storageLabel: labelCtrl.text.trim().isEmpty ? null : labelCtrl.text.trim(),
        openingCash: openAmt,
      );
    }
    labelCtrl.dispose();
    openingCtrl.dispose();
  }

  Future<void> _showExpenseDialog(
    BuildContext context,
    CashFlowProvider cashFlow,
    AuthProvider auth,
    CashierAccountabilitySessionModel sess,
  ) async {
    final user = auth.currentUser!;
    final amtCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    const cats = [
      'Beli Es / Air Galon / Plastik',
      'Listrik / Internet / Pulsa',
      'Transportasi & Bensin',
      'Kebersihan & Perlengkapan',
      'Operasional Lainnya',
    ];
    String category = cats.first;
    ProcessedEvidencePhoto? pickedPhoto;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Catat / Ajukan Pengeluaran Kas'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Kategori Pengeluaran',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => cats
                        .map((c) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(c, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    items: cats
                        .map((c) => DropdownMenuItem(
                              value: c,
                              child: Text(c, maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => category = v ?? cats.first),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: amtCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Nominal Pengeluaran *', prefixText: 'Rp '),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'Keterangan / Keperluan *'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null
                        ? 'Lampirkan Foto Nota (Kamera / Galeri)'
                        : 'Foto Terlampir (${pickedPhoto!.sha256Hex.substring(0, 8)}...)'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'exp');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Simpan')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final amt = double.tryParse(amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      if (amt > 0) {
        final dao = CashierAccountabilityDao();
        if (pickedPhoto != null) {
          await dao.registerEvidencePhoto(
            photo: EvidencePhotoModel(
              photoUuid: pickedPhoto!.photoUuid,
              sha256Hex: pickedPhoto!.sha256Hex,
              filePath: pickedPhoto!.filePath,
              sizeBytes: pickedPhoto!.sizeBytes,
              sourceOrigin: 'admin',
              uploadedById: user.id ?? 1,
              uploadedByName: user.name,
              accountabilitySessionId: sess.id,
              linkedType: EvidenceLinkType.expense,
            ),
          );
        }
        await dao.submitCashExpense(
          cashierId: user.id ?? 1,
          cashierName: user.name,
          category: category,
          amount: amt,
          note: noteCtrl.text.trim(),
          accountabilitySessionId: sess.id,
          submittedByAdmin: user.isOwnerOrAdmin,
          adminActor: user.isOwnerOrAdmin ? user : null,
          evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
        );
        await cashFlow.checkOpenShift(cashierId: user.id);
      }
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showDepositDialog(
    BuildContext context,
    CashFlowProvider cashFlow,
    AuthProvider auth,
    CashierAccountabilitySessionModel sess,
  ) async {
    final user = auth.currentUser!;
    final amtCtrl =
        TextEditingController(text: sess.remainingRecognizedToDeposit.toInt().toString());
    final noteCtrl = TextEditingController();
    ProcessedEvidencePhoto? pickedPhoto;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Laporkan Setoran Kasir'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: amtCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Nominal Setoran (Rp) *', prefixText: 'Rp '),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'Catatan Penyerahan (Opsional)'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null
                        ? 'Lampirkan Foto Uang / Bukti Setor'
                        : 'Foto Terlampir (${pickedPhoto!.sizeBytes ~/ 1024} KB)'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'dep');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Kirim Laporan Setoran')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final amt = double.tryParse(amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      if (amt > 0) {
        final dao = CashierAccountabilityDao();
        if (pickedPhoto != null) {
          await dao.registerEvidencePhoto(
            photo: EvidencePhotoModel(
              photoUuid: pickedPhoto!.photoUuid,
              sha256Hex: pickedPhoto!.sha256Hex,
              filePath: pickedPhoto!.filePath,
              sizeBytes: pickedPhoto!.sizeBytes,
              sourceOrigin: 'admin',
              uploadedById: user.id ?? 1,
              uploadedByName: user.name,
              accountabilitySessionId: sess.id,
              linkedType: EvidenceLinkType.deposit,
            ),
          );
        }
        await dao.reportDeposit(
          accountabilitySessionId: sess.id!,
          cashierId: user.id ?? 1,
          cashierName: user.name,
          reportedAmount: amt,
          storageLocation: sess.storageLabel,
          cashierNote: noteCtrl.text.trim(),
          evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
        );
        await cashFlow.checkOpenShift(cashierId: user.id);
      }
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showClosePersonalSessionDialog(
    BuildContext context,
    CashFlowProvider cashFlow,
    AuthProvider auth,
    CashierAccountabilitySessionModel sess,
  ) async {
    final user = auth.currentUser!;
    final countedCtrl = TextEditingController();
    final depCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    ProcessedEvidencePhoto? pickedPhoto;
    bool depositAll = true;
    bool ownerSelfConfirm = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Tutup & Selesaikan Sesi Kas'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Tagihan diakui saat ini: ${CurrencyHelper.format(sess.remainingRecognizedToDeposit)}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.primaryGreen,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: countedCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Uang Fisik Dihitung (Rp) *',
                      prefixText: 'Rp ',
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (user.isOwnerOrAdmin)
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Langsung sahkan masuk kas toko',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      value: ownerSelfConfirm,
                      onChanged: (v) => setDlg(() => ownerSelfConfirm = v),
                    ),
                  if (!ownerSelfConfirm) ...[
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Setor seluruh uang fisik di atas ke Admin',
                        style: TextStyle(fontSize: 12.5),
                      ),
                      value: depositAll,
                      onChanged: (v) => setDlg(() => depositAll = v),
                    ),
                    if (!depositAll) ...[
                      TextField(
                        controller: depCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Nominal Setor Penutup (Opsional)',
                          prefixText: 'Rp ',
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ],
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'Catatan Penutupan Sesi'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null ? 'Foto Bukti Tutup Sesi (Opsional)' : 'Foto Terlampir'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'close');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tutup Sesi Kasir')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final counted = double.tryParse(countedCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      final double? dep = ownerSelfConfirm
          ? counted
          : (depositAll
              ? counted
              : double.tryParse(depCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')));
      final dao = CashierAccountabilityDao();
      if (pickedPhoto != null) {
        await dao.registerEvidencePhoto(
          photo: EvidencePhotoModel(
            photoUuid: pickedPhoto!.photoUuid,
            sha256Hex: pickedPhoto!.sha256Hex,
            filePath: pickedPhoto!.filePath,
            sizeBytes: pickedPhoto!.sizeBytes,
            sourceOrigin: 'admin',
            uploadedById: user.id ?? 1,
            uploadedByName: user.name,
            accountabilitySessionId: sess.id,
            linkedType: EvidenceLinkType.deposit,
          ),
        );
      }
      await cashFlow.endShiftUnified(
        actor: user,
        actualCashCount: counted,
        note: noteCtrl.text.trim(),
        closeDrawerShift: false,
        alsoCloseAccountability: true,
        accountabilitySessionId: sess.id,
        reportedDepositAmount: dep,
        reportAllPhysicalAsDeposit: ownerSelfConfirm || depositAll,
        ownerSelfConfirm: user.isOwnerOrAdmin && ownerSelfConfirm,
        approvePendingExpensesOnSelfConfirm: user.isOwnerOrAdmin && ownerSelfConfirm,
        storageLocation: sess.storageLabel,
        evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
      );
    }
    countedCtrl.dispose();
    depCtrl.dispose();
    noteCtrl.dispose();
  }
}
