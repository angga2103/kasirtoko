import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../database/cashier_accountability_dao.dart';
import '../../models/cash_flow.dart';
import '../../models/cashier_accountability.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/server_provider.dart';
import '../../services/evidence_photo_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';

void _notifyStaffAccountabilityChange(
  BuildContext context, {
  required String action,
  required int cashierId,
  int? sessionId,
}) {
  try {
    Provider.of<PosServerProvider>(context, listen: false)
        .server
        .notifyAccountabilityUpdated({
      'action': action,
      'cashier_id': cashierId,
      if (sessionId != null) 'session_id': sessionId,
    });
  } catch (_) {}
}

class CashierDepositsSupervisionTab extends StatefulWidget {
  final Map<String, dynamic> report;
  final bool loading;
  final String datePreset;
  final DateTime startDate;
  final DateTime endDate;
  final String branchFilter;
  final int? cashierFilter;
  final String depositStatusFilter;
  final String settlementStatusFilter;
  final List<UserModel> cashiers;
  final bool canAdminVerify;
  final void Function(String preset) onDatePresetChanged;
  final void Function(String branch) onBranchChanged;
  final void Function(int? cashierId) onCashierChanged;
  final void Function(String status) onDepositStatusChanged;
  final void Function(String status) onSettlementStatusChanged;
  final Future<void> Function() onRefresh;

  const CashierDepositsSupervisionTab({
    super.key,
    required this.report,
    required this.loading,
    required this.datePreset,
    required this.startDate,
    required this.endDate,
    required this.branchFilter,
    required this.cashierFilter,
    required this.depositStatusFilter,
    required this.settlementStatusFilter,
    required this.cashiers,
    required this.canAdminVerify,
    required this.onDatePresetChanged,
    required this.onBranchChanged,
    required this.onCashierChanged,
    required this.onDepositStatusChanged,
    required this.onSettlementStatusChanged,
    required this.onRefresh,
  });

  @override
  State<CashierDepositsSupervisionTab> createState() =>
      _CashierDepositsSupervisionTabState();
}

class _CashierDepositsSupervisionTabState
    extends State<CashierDepositsSupervisionTab> {
  final _dao = CashierAccountabilityDao();

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final actor = auth.currentUser;
    final kpis =
        (widget.report['kpis'] as Map<String, dynamic>?) ?? const <String, dynamic>{};
    final sessions =
        (widget.report['sessions'] as List<CashierAccountabilitySessionModel>?) ??
            const [];
    final pendingDeposits =
        ((widget.report['deposits'] as List<CashierDepositModel>?) ?? const [])
            .where((d) => d.isPending)
            .toList();
    final pendingExpenses =
        (widget.report['allPendingExpenses'] as List<CashFlowModel>?) ?? const [];
    final sharedRollup =
        (widget.report['sharedStorageRollup'] as List<dynamic>?) ?? const [];
    final branches =
        (widget.report['branches'] as List<String>?) ?? const <String>[];

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          _FilterBar(
            datePreset: widget.datePreset,
            startDate: widget.startDate,
            endDate: widget.endDate,
            branchFilter: widget.branchFilter,
            branches: branches,
            cashierFilter: widget.cashierFilter,
            cashiers: widget.cashiers,
            canSelectCashier: widget.canAdminVerify,
            depositStatusFilter: widget.depositStatusFilter,
            settlementStatusFilter: widget.settlementStatusFilter,
            onDatePresetChanged: widget.onDatePresetChanged,
            onBranchChanged: widget.onBranchChanged,
            onCashierChanged: widget.onCashierChanged,
            onDepositStatusChanged: widget.onDepositStatusChanged,
            onSettlementStatusChanged: widget.onSettlementStatusChanged,
          ),
          const SizedBox(height: 12),

          if (widget.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            _KpiGrid(kpis: kpis),
            const SizedBox(height: 12),

            if (sharedRollup.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blueGrey.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.blueGrey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Ringkasan Wadah Penyimpanan Bersama (Tanggung Jawab Kasir Tetap Terpisah)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                    ),
                    const SizedBox(height: 6),
                    for (final item in sharedRollup.whereType<Map<String, dynamic>>())
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• ${item['storageLabel']}: ${(item['cashiers'] as Set<String>).join(", ")} | Sisa Diakui: ${CurrencyHelper.format((item['totalExpectedRemaining'] as num?)?.toDouble() ?? 0.0)} (${item['openCount']} sesi aktif)',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            if (widget.canAdminVerify && pendingExpenses.isNotEmpty) ...[
              _SectionTitle(
                'Pengajuan Pengeluaran Staff Menunggu Verifikasi (${pendingExpenses.length})',
                Colors.orange,
              ),
              const SizedBox(height: 6),
              for (final exp in pendingExpenses)
                Card(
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
                                '${exp.cashierName} • ${exp.category}',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                              ),
                            ),
                            Text(
                              CurrencyHelper.format(exp.amount),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppTheme.accentOrange,
                              ),
                            ),
                          ],
                        ),
                        if (exp.note.isNotEmpty)
                          Text(exp.note, style: const TextStyle(fontSize: 12)),
                        Text(
                          'Status: Belum Diverifikasi Admin (belum mengurangi saldo resmi) • ${DateHelper.formatFull(exp.date)}',
                          style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                        ),
                        if (exp.evidencePhotoPath.isNotEmpty)
                          Text(
                            'Foto Hash: ${exp.evidenceHash.length >= 12 ? exp.evidenceHash.substring(0, 12) : exp.evidenceHash}...',
                            style: const TextStyle(fontSize: 10.5, color: AppTheme.accentBlue),
                          ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            ElevatedButton.icon(
                              icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                              label: const Text('Setujui & Kurangi Saldo'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppTheme.primaryGreen,
                              ),
                              onPressed: actor == null
                                  ? null
                                  : () => _handleReviewExpense(actor, exp, true),
                            ),
                            OutlinedButton.icon(
                              icon: const Icon(Icons.cancel_outlined, size: 16, color: AppTheme.accentRed),
                              label: const Text('Tolak'),
                              onPressed: actor == null
                                  ? null
                                  : () => _handleReviewExpense(actor, exp, false),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 10),
            ],

            if (widget.canAdminVerify && pendingDeposits.isNotEmpty) ...[
              _SectionTitle(
                'Setoran Menunggu Konfirmasi Admin (${pendingDeposits.length})',
                AppTheme.accentBlue,
              ),
              const SizedBox(height: 6),
              for (final dep in pendingDeposits)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    title: Text(
                      '${dep.cashierName} • ${dep.depositCode}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      'Dilaporkan: ${CurrencyHelper.format(dep.reportedAmount)} • Wadah: ${dep.storageLocation}\n${DateHelper.formatFull(dep.reportedAt)}${dep.cashierNote.isNotEmpty ? "\nCatatan: ${dep.cashierNote}" : ""}',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: ElevatedButton(
                      onPressed: actor == null
                          ? null
                          : () => _showVerifyDepositDialog(actor, deposit: dep),
                      child: const Text('Terima'),
                    ),
                  ),
                ),
              const SizedBox(height: 10),
            ],

            _SectionTitle(
              'Daftar Sesi Pertanggungjawaban Kasir (${sessions.length})',
              AppTheme.textDark,
            ),
            const SizedBox(height: 8),
            if (sessions.isEmpty)
              Container(
                padding: const EdgeInsets.all(24),
                decoration: AppTheme.cardDecoration(),
                child: const Text(
                  'Belum ada data sesi pertanggungjawaban kasir pada filter terpilih.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textMuted),
                ),
              )
            else
              for (final s in sessions)
                Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _showSessionDetailSheet(s, actor),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${s.cashierName} • ${s.sessionCode}',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                ),
                              ),
                              _Pill(
                                s.isOpen ? 'TERBUKA' : 'DITUTUP',
                                s.isOpen ? AppTheme.primaryGreen : Colors.grey.shade700,
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Wadah: ${s.storageLabel} • Terminal: ${s.terminalId} • ${s.branchName}\nDibuka: ${DateHelper.formatFull(s.openedAt)}${s.closedAt != null ? " • Ditutup: ${DateHelper.formatFull(s.closedAt!)}" : ""}',
                            style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                          ),
                          const Divider(height: 14),
                          Wrap(
                            spacing: 14,
                            runSpacing: 6,
                            children: [
                              _MetricChip('Modal', s.openingCash),
                              _MetricChip('Tunai Bersih', s.cashSalesNet, color: AppTheme.primaryGreen),
                              _MetricChip('Non-Tunai', s.nonCashSalesTotal, color: AppTheme.accentBlue),
                              if (s.adminCashTopup > 0)
                                _MetricChip('Tambah Kas', s.adminCashTopup, color: Colors.indigo),
                              _MetricChip('Harus Disetor', s.recognizedExpectedCash, color: AppTheme.textDark),
                              if (s.unverifiedCashExpenses > 0)
                                _MetricChip('Blm Verif Admin', s.unverifiedCashExpenses, color: AppTheme.accentOrange),
                              _MetricChip('Diterima Admin', s.adminVerifiedDeposit, color: AppTheme.primaryGreen),
                              _MetricChip(
                                'Sisa Disetor',
                                s.remainingRecognizedToDeposit,
                                color: s.remainingRecognizedToDeposit > 0.01 ? AppTheme.accentRed : AppTheme.primaryGreen,
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              _Pill(DepositStatus.label(s.depositStatus), Colors.teal),
                              _Pill(DiscrepancyStatus.label(s.discrepancyStatus),
                                  s.discrepancyStatus == DiscrepancyStatus.none ? Colors.grey : AppTheme.accentOrange),
                              _Pill(
                                SettlementStatus.label(
                                  s.settlementStatus,
                                  discrepancyStatus: s.discrepancyStatus,
                                ),
                                s.settlementStatus == SettlementStatus.settled ||
                                        s.settlementStatus == SettlementStatus.adjustedByAdmin
                                    ? AppTheme.primaryGreen
                                    : AppTheme.accentRed,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }

  Future<void> _handleReviewExpense(
    UserModel admin,
    CashFlowModel exp,
    bool approve,
  ) async {
    String note = '';
    if (!approve) {
      final ctrl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Alasan Penolakan Pengeluaran'),
          content: TextField(
            controller: ctrl,
            decoration: const InputDecoration(labelText: 'Alasan penolakan *'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tolak Pengeluaran')),
          ],
        ),
      );
      note = ctrl.text.trim();
      ctrl.dispose();
      if (ok != true) return;
      if (note.isEmpty) note = 'Ditolak oleh Admin ${admin.name}';
    }
    try {
      await _dao.reviewPendingExpenseByAdmin(
        cashFlowId: exp.id!,
        approve: approve,
        admin: admin,
        note: note,
      );
      if (mounted) {
        _notifyStaffAccountabilityChange(
          context,
          action: approve ? 'expense_approved' : 'expense_rejected',
          cashierId: exp.cashierId ?? 0,
          sessionId: exp.accountabilitySessionId,
        );
      }
      await widget.onRefresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Bad state: ', '')), backgroundColor: AppTheme.accentRed),
        );
      }
    }
  }

  Future<void> _showVerifyDepositDialog(
    UserModel admin, {
    CashierDepositModel? deposit,
    CashierAccountabilitySessionModel? session,
  }) async {
    final defaultAmt = deposit?.reportedAmount ?? session?.remainingRecognizedToDeposit ?? 0.0;
    final amtCtrl = TextEditingController(text: defaultAmt.toInt().toString());
    final noteCtrl = TextEditingController();
    ProcessedEvidencePhoto? pickedPhoto;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: Text(deposit != null
              ? 'Verifikasi Setoran ${deposit.depositCode}'
              : 'Catat & Terima Setoran Langsung'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (deposit != null)
                    Text(
                      'Kasir ${deposit.cashierName} melaporkan Rp ${deposit.reportedAmount.toInt()}',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: amtCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Nominal Uang Fisik Diterima Admin *',
                      prefixText: 'Rp ',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'Catatan Pemeriksaan Admin'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null
                        ? 'Foto Bukti Penerimaan Setoran (Kamera/Galeri)'
                        : 'Foto Terlampir (${pickedPhoto!.sizeBytes ~/ 1024} KB)'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'adm_dep');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Konfirmasi Terima')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final verifiedAmt = double.tryParse(amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      if (pickedPhoto != null) {
        await _dao.registerEvidencePhoto(
          photo: EvidencePhotoModel(
            photoUuid: pickedPhoto!.photoUuid,
            sha256Hex: pickedPhoto!.sha256Hex,
            filePath: pickedPhoto!.filePath,
            sizeBytes: pickedPhoto!.sizeBytes,
            sourceOrigin: 'admin',
            uploadedById: admin.id ?? 1,
            uploadedByName: admin.name,
            accountabilitySessionId: deposit?.accountabilitySessionId ?? session?.id,
            linkedType: EvidenceLinkType.deposit,
            linkedId: deposit?.depositCode ?? session?.sessionCode ?? '',
          ),
        );
      }
      final res = await _dao.verifyDepositByAdmin(
        depositId: deposit?.id,
        accountabilitySessionId: session?.id,
        verifiedAmount: verifiedAmt,
        admin: admin,
        adminNote: noteCtrl.text.trim(),
        evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
      );
      if (mounted) {
        _notifyStaffAccountabilityChange(
          context,
          action: 'deposit_verified',
          cashierId: res.session.cashierId,
          sessionId: res.session.id,
        );
      }
      await widget.onRefresh();
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showSessionDetailSheet(
    CashierAccountabilitySessionModel s,
    UserModel? actor,
  ) async {
    final detail = await _dao.getSessionDetail(s.id!);
    if (!mounted) return;
    final sess = detail['session'] as CashierAccountabilitySessionModel;
    final trxs = (detail['transactions'] as List).cast<Map<String, dynamic>>();
    final flows = (detail['cashFlows'] as List<CashFlowModel>);
    final deps = (detail['deposits'] as List<CashierDepositModel>);
    final events = (detail['events'] as List<CashierAccountabilityEventModel>);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.78,
          maxChildSize: 0.94,
          builder: (ctx, sc) => ListView(
            controller: sc,
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Detail Sesi ${sess.sessionCode} • ${sess.cashierName}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              Text(
                'Wadah: ${sess.storageLabel} • Terminal: ${sess.terminalId}',
                style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
              ),
              const Divider(height: 18),
              if (widget.canAdminVerify && actor != null) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (sess.isOpen)
                      OutlinedButton.icon(
                        icon: const Icon(Icons.add_card_rounded, size: 16),
                        label: const Text('Tambah Kas Admin'),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _showAdminTopupDialog(sess, actor);
                        },
                      ),
                    ElevatedButton.icon(
                      icon: const Icon(Icons.verified_rounded, size: 16),
                      label: const Text('Terima Setoran Langsung'),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _showVerifyDepositDialog(actor, session: sess);
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              _SectionTitle('Transaksi Penjualan (${trxs.length})', AppTheme.primaryGreen),
              const SizedBox(height: 4),
              if (trxs.isEmpty)
                const Text('Belum ada transaksi pada sesi ini.', style: TextStyle(fontSize: 12, color: AppTheme.textMuted))
              else
                for (final t in trxs.take(25))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${t['invoice_number']} (${t['payment_method'].toString().toUpperCase()})', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    subtitle: Text('Tunai: ${CurrencyHelper.format((t['cash_amount'] as num?)?.toDouble() ?? 0)} | Non-Tunai: ${CurrencyHelper.format(((t['qris_amount'] as num?)?.toDouble() ?? 0) + ((t['transfer_amount'] as num?)?.toDouble() ?? 0))}', style: const TextStyle(fontSize: 11)),
                    trailing: Text(CurrencyHelper.format((t['grand_total'] as num?)?.toDouble() ?? 0), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                  ),
              const Divider(height: 16),
              _SectionTitle('Riwayat Setoran (${deps.length})', Colors.teal),
              for (final d in deps)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${d.depositCode} • Dilaporkan ${CurrencyHelper.format(d.reportedAmount)}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                  subtitle: Text('Diterima Admin: ${d.verifiedAmount != null ? CurrencyHelper.format(d.verifiedAmount!) : "-"} (${d.verificationStatus})', style: const TextStyle(fontSize: 11)),
                ),
              const Divider(height: 16),
              _SectionTitle('Pengeluaran & Tambah Kas (${flows.length})', AppTheme.accentOrange),
              for (final f in flows)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${f.category} • ${CurrencyHelper.format(f.amount)}', style: const TextStyle(fontSize: 12.5)),
                  subtitle: Text('${CashFlowApprovalStatus.label(f.approvalStatus)} • ${f.note}', style: const TextStyle(fontSize: 11)),
                ),
              const Divider(height: 16),
              _SectionTitle('Jejak Audit Kejadian (${events.length})', AppTheme.textDark),
              for (final ev in events)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '• [${DateHelper.formatFull(ev.createdAt)}] ${ev.note}',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showAdminTopupDialog(
    CashierAccountabilitySessionModel sess,
    UserModel admin,
  ) async {
    final amtCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Tambah Kas ke ${sess.cashierName}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amtCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Nominal Tambahan Kas (Rp) *', prefixText: 'Rp '),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(labelText: 'Keterangan (cth. Tambahan uang kembalian)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tambahkan')),
        ],
      ),
    );
    if (ok == true) {
      final amt = double.tryParse(amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      if (amt > 0) {
        await _dao.addAdminCashTopup(
          accountabilitySessionId: sess.id!,
          amount: amt,
          admin: admin,
          note: noteCtrl.text.trim(),
        );
        if (mounted) {
          _notifyStaffAccountabilityChange(
            context,
            action: 'admin_cash_topup',
            cashierId: sess.cashierId,
            sessionId: sess.id,
          );
        }
        await widget.onRefresh();
      }
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }
}

class DiscrepancySettlementTab extends StatefulWidget {
  final Map<String, dynamic> report;
  final bool loading;
  final bool canAdminDecide;
  final Future<void> Function() onRefresh;

  const DiscrepancySettlementTab({
    super.key,
    required this.report,
    required this.loading,
    required this.canAdminDecide,
    required this.onRefresh,
  });

  @override
  State<DiscrepancySettlementTab> createState() => _DiscrepancySettlementTabState();
}

class _DiscrepancySettlementTabState extends State<DiscrepancySettlementTab> {
  final _dao = CashierAccountabilityDao();

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final actor = auth.currentUser;
    final cases = (widget.report['cases'] as List<CashierDiscrepancyCaseModel>?) ?? const [];
    final pendingPayments =
        ((widget.report['payments'] as List<CashierShortagePaymentModel>?) ?? const [])
            .where((p) => p.isPending)
            .toList();

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          if (widget.canAdminDecide && pendingPayments.isNotEmpty) ...[
            _SectionTitle(
              'Cicilan / Pelunasan Kekurangan Menunggu Konfirmasi (${pendingPayments.length})',
              AppTheme.accentBlue,
            ),
            const SizedBox(height: 6),
            for (final pay in pendingPayments)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${pay.cashierName} • ${pay.paymentCode}',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            Text(
                              'Nominal: ${CurrencyHelper.format(pay.amount)} (${pay.paymentMethod.toUpperCase()}) • ${DateHelper.formatFull(pay.submittedAt)}',
                              style: const TextStyle(fontSize: 11.5),
                            ),
                            if (pay.note.isNotEmpty)
                              Text(pay.note, style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary)),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        onPressed: actor == null
                            ? null
                            : () async {
                                await _dao.confirmShortagePaymentByAdmin(
                                  paymentId: pay.id!,
                                  approve: true,
                                  admin: actor,
                                );
                                if (context.mounted) {
                                  _notifyStaffAccountabilityChange(
                                    context,
                                    action: 'shortage_payment_confirmed',
                                    cashierId: pay.cashierId,
                                    sessionId: pay.accountabilitySessionId,
                                  );
                                }
                                await widget.onRefresh();
                              },
                        child: const Text('Konfirmasi'),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
          ],

          _SectionTitle(
            'Daftar Pemeriksaan Selisih & Penyelesaian (${cases.length})',
            AppTheme.textDark,
          ),
          const SizedBox(height: 8),
          if (widget.loading)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (cases.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: AppTheme.cardDecoration(),
              child: const Text(
                'Belum ada catatan selisih kas pada periode terpilih.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textMuted),
              ),
            )
          else
            for (final dc in cases)
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${dc.cashierName} • ${dc.caseCode}',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                          ),
                          _Pill(
                            dc.discrepancyType == 'surplus' ? 'KELEBIHAN' : 'KEKURANGAN',
                            dc.discrepancyType == 'surplus' ? AppTheme.accentBlue : AppTheme.accentRed,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Keputusan: ${LiabilityDecision.label(dc.liabilityDecision)}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: dc.liabilityDecision == LiabilityDecision.pendingReview
                              ? AppTheme.accentOrange
                              : AppTheme.textDark,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 12,
                        runSpacing: 6,
                        children: [
                          _MetricChip('Selisih Awal', dc.initialDiscrepancyAmount, color: AppTheme.accentOrange),
                          _MetricChip('Kewajiban Diakui', dc.recognizedLiabilityAmount, color: AppTheme.accentRed),
                          _MetricChip('Sudah Dibayar', dc.paidAmount, color: AppTheme.primaryGreen),
                          if (dc.adjustedAmount > 0)
                            _MetricChip('Penyesuaian Admin', dc.adjustedAmount, color: AppTheme.accentBlue),
                          _MetricChip('Sisa Kewajiban', dc.remainingObligation,
                              color: dc.remainingObligation > 0.01 ? AppTheme.accentRed : AppTheme.primaryGreen),
                        ],
                      ),
                      if (dc.investigationNote.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('Catatan Pemeriksaan: ${dc.investigationNote}', style: const TextStyle(fontSize: 11.5)),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (widget.canAdminDecide && actor != null)
                            ElevatedButton.icon(
                              icon: const Icon(Icons.fact_check_rounded, size: 16),
                              label: Text(
                                dc.liabilityDecision == LiabilityDecision.pendingReview
                                    ? 'Periksa & Putuskan Selisih'
                                    : 'Ubah Keputusan Pemeriksaan',
                              ),
                              onPressed: () => _showInvestigateDialog(dc, actor),
                            ),
                          if (dc.liabilityConfirmed && dc.remainingObligation > 0.01 && actor != null)
                            OutlinedButton.icon(
                              icon: const Icon(Icons.payments_rounded, size: 16),
                              label: const Text('Catat Pembayaran Kekurangan'),
                              onPressed: () => _showShortagePaymentDialog(dc, actor),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Future<void> _showInvestigateDialog(
    CashierDiscrepancyCaseModel dc,
    UserModel admin,
  ) async {
    String causeCategory = dc.investigationCategory;
    String decision = dc.discrepancyType == 'surplus'
        ? LiabilityDecision.surplusVerified
        : LiabilityDecision.cashierLiability;
    final noteCtrl = TextEditingController(text: dc.investigationNote);
    final adjCtrl = TextEditingController(text: dc.adjustmentReason);
    final customAmtCtrl =
        TextEditingController(text: dc.initialDiscrepancyAmount.toInt().toString());
    ProcessedEvidencePhoto? pickedPhoto;

    final decisionChoices = [
      LiabilityDecision.cashierLiability,
      LiabilityDecision.storeAdjustment,
      LiabilityDecision.dismissedSystemCause,
      if (dc.discrepancyType == 'surplus') LiabilityDecision.surplusVerified,
    ];

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: Text('Pemeriksaan Selisih • ${dc.caseCode}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: causeCategory,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Kategori Penyebab Selisih',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => DiscrepancyCauseCategory.all
                        .map((c) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(DiscrepancyCauseCategory.label(c),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    items: DiscrepancyCauseCategory.all
                        .map((c) => DropdownMenuItem(
                              value: c,
                              child: Text(DiscrepancyCauseCategory.label(c),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => causeCategory = v ?? DiscrepancyCauseCategory.unknown),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: decision,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Keputusan Resmi Admin',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => decisionChoices
                        .map((d) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(LiabilityDecision.label(d),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    items: decisionChoices
                        .map((d) => DropdownMenuItem(
                              value: d,
                              child: Text(LiabilityDecision.label(d),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => decision = v ?? LiabilityDecision.cashierLiability),
                  ),
                  const SizedBox(height: 10),
                  if (decision == LiabilityDecision.cashierLiability) ...[
                    TextField(
                      controller: customAmtCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Nominal Kewajiban Diakui (Rp) *',
                        prefixText: 'Rp ',
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(labelText: 'Catatan Hasil Pemeriksaan *'),
                  ),
                  if (decision == LiabilityDecision.storeAdjustment ||
                      decision == LiabilityDecision.dismissedSystemCause) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: adjCtrl,
                      decoration: const InputDecoration(labelText: 'Alasan Penyesuaian Admin *'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null ? 'Foto Bukti Pemeriksaan (Opsional)' : 'Foto Terlampir'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'disc');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Simpan Keputusan')),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        if (pickedPhoto != null) {
          await _dao.registerEvidencePhoto(
            photo: EvidencePhotoModel(
              photoUuid: pickedPhoto!.photoUuid,
              sha256Hex: pickedPhoto!.sha256Hex,
              filePath: pickedPhoto!.filePath,
              sizeBytes: pickedPhoto!.sizeBytes,
              sourceOrigin: 'admin',
              uploadedById: admin.id ?? 1,
              uploadedByName: admin.name,
              accountabilitySessionId: dc.accountabilitySessionId,
              linkedType: EvidenceLinkType.discrepancy,
              linkedId: dc.caseCode,
            ),
          );
        }
        await _dao.investigateAndDecideDiscrepancy(
          discrepancyCaseId: dc.id!,
          admin: admin,
          causeCategory: causeCategory,
          investigationNote: noteCtrl.text.trim(),
          decision: decision,
          customLiabilityAmount: double.tryParse(customAmtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')),
          adjustmentReason: adjCtrl.text.trim(),
          evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
        );
        if (mounted) {
          _notifyStaffAccountabilityChange(
            context,
            action: 'discrepancy_decided',
            cashierId: dc.cashierId,
            sessionId: dc.accountabilitySessionId,
          );
        }
        await widget.onRefresh();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(e.toString().replaceFirst('Bad state: ', '')), backgroundColor: AppTheme.accentRed),
          );
        }
      }
    }
    noteCtrl.dispose();
    adjCtrl.dispose();
    customAmtCtrl.dispose();
  }

  Future<void> _showShortagePaymentDialog(
    CashierDiscrepancyCaseModel dc,
    UserModel actor,
  ) async {
    final amtCtrl = TextEditingController(text: dc.remainingObligation.toInt().toString());
    final noteCtrl = TextEditingController();
    String method = 'tunai';
    ProcessedEvidencePhoto? pickedPhoto;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: Text('Bayar Kekurangan • ${dc.caseCode}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Sisa kewajiban: ${CurrencyHelper.format(dc.remainingObligation)}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: amtCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Nominal Pembayaran (Bertahap / Lunas) *',
                      prefixText: 'Rp ',
                    ),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: method,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Metode Pembayaran',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    items: const [
                      DropdownMenuItem(value: 'tunai', child: Text('Tunai')),
                      DropdownMenuItem(value: 'transfer', child: Text('Transfer Bank')),
                      DropdownMenuItem(value: 'qris', child: Text('QRIS')),
                    ],
                    onChanged: (v) => setDlg(() => method = v ?? 'tunai'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'Catatan Pelunasan'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null ? 'Foto Bukti Bayar (Kamera/Galeri)' : 'Foto Terlampir'),
                    onPressed: () async {
                      final p = await EvidencePhotoService.pickOrCapture(ctx, prefix: 'pay');
                      if (p != null && ctx.mounted) setDlg(() => pickedPhoto = p);
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Simpan Pembayaran')),
          ],
        ),
      ),
    );
    if (ok == true) {
      final amt = double.tryParse(amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0.0;
      if (amt > 0) {
        if (pickedPhoto != null) {
          await _dao.registerEvidencePhoto(
            photo: EvidencePhotoModel(
              photoUuid: pickedPhoto!.photoUuid,
              sha256Hex: pickedPhoto!.sha256Hex,
              filePath: pickedPhoto!.filePath,
              sizeBytes: pickedPhoto!.sizeBytes,
              sourceOrigin: actor.isOwnerOrAdmin ? 'admin' : 'pos',
              uploadedById: actor.id ?? 1,
              uploadedByName: actor.name,
              accountabilitySessionId: dc.accountabilitySessionId,
              linkedType: EvidenceLinkType.shortagePayment,
              linkedId: dc.caseCode,
            ),
          );
        }
        await _dao.recordShortagePayment(
          discrepancyCaseId: dc.id!,
          amount: amt,
          actorUserId: actor.id ?? 1,
          actorName: actor.name,
          paymentMethod: method,
          autoConfirmByAdmin: actor.isOwnerOrAdmin && widget.canAdminDecide,
          adminActor: actor.isOwnerOrAdmin && widget.canAdminDecide ? actor : null,
          note: noteCtrl.text.trim(),
          evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
        );
        if (mounted) {
          _notifyStaffAccountabilityChange(
            context,
            action: 'shortage_payment_recorded',
            cashierId: dc.cashierId,
            sessionId: dc.accountabilitySessionId,
          );
        }
        await widget.onRefresh();
      }
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }
}

class EvidencePhotoGallerySection extends StatelessWidget {
  final List<EvidencePhotoModel> photos;
  const EvidencePhotoGallerySection({super.key, required this.photos});

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: AppTheme.cardDecoration(),
        child: const Text(
          'Belum ada foto bukti setoran, pengeluaran, atau pemeriksaan selisih.',
          style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            'Foto Bukti Setoran, Pengeluaran & Selisih (${photos.length})',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
          ),
        ),
        for (final ep in photos)
          Card(
            margin: const EdgeInsets.only(bottom: 10),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ep.filePath.isNotEmpty && File(ep.filePath).existsSync()
                        ? Image.file(
                            File(ep.filePath),
                            width: 72,
                            height: 72,
                            fit: BoxFit.cover,
                          )
                        : Container(
                            width: 72,
                            height: 72,
                            color: Colors.grey.shade200,
                            child: const Icon(Icons.image_not_supported_rounded),
                          ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                EvidenceLinkType.label(ep.linkedType),
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                              ),
                            ),
                            _Pill(ep.sourceOrigin.toUpperCase(), AppTheme.accentBlue),
                          ],
                        ),
                        Text(
                          'Pengunggah: ${ep.uploadedByName} (${ep.terminalId}) • ${DateHelper.formatFull(ep.createdAt)}',
                          style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                        ),
                        if (ep.linkedId.isNotEmpty)
                          Text('Terkait: ${ep.linkedId}', style: const TextStyle(fontSize: 11)),
                        Text(
                          'SHA-256: ${ep.sha256Hex}',
                          style: const TextStyle(fontSize: 10, fontFamily: 'monospace', color: AppTheme.textMuted),
                        ),
                        const SizedBox(height: 4),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.verified_user_outlined, size: 15),
                          label: const Text('Verifikasi Integritas SHA-256', style: TextStyle(fontSize: 11.5)),
                          onPressed: () async {
                            final ok = await EvidencePhotoService.verifyFileSha256(
                              ep.filePath,
                              ep.sha256Hex,
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'Hash SHA-256 Cocok ✓ File bukti utuh dan belum diubah.'
                                        : 'File tidak ditemukan atau hash SHA-256 tidak cocok!',
                                  ),
                                  backgroundColor: ok ? AppTheme.primaryGreen : AppTheme.accentRed,
                                ),
                              );
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _FilterBar extends StatelessWidget {
  final String datePreset;
  final DateTime startDate;
  final DateTime endDate;
  final String branchFilter;
  final List<String> branches;
  final int? cashierFilter;
  final List<UserModel> cashiers;
  final bool canSelectCashier;
  final String depositStatusFilter;
  final String settlementStatusFilter;
  final void Function(String preset) onDatePresetChanged;
  final void Function(String branch) onBranchChanged;
  final void Function(int? cashierId) onCashierChanged;
  final void Function(String status) onDepositStatusChanged;
  final void Function(String status) onSettlementStatusChanged;

  const _FilterBar({
    required this.datePreset,
    required this.startDate,
    required this.endDate,
    required this.branchFilter,
    required this.branches,
    required this.cashierFilter,
    required this.cashiers,
    required this.canSelectCashier,
    required this.depositStatusFilter,
    required this.settlementStatusFilter,
    required this.onDatePresetChanged,
    required this.onBranchChanged,
    required this.onCashierChanged,
    required this.onDepositStatusChanged,
    required this.onSettlementStatusChanged,
  });

  @override
  Widget build(BuildContext context) {
    final dateChoices = const {
      'today': 'Hari Ini',
      'yesterday': 'Kemarin',
      'week': 'Minggu Ini',
      'month': 'Bulan Ini',
      'custom': 'Pilih Rentang',
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: dateChoices.entries.map((e) {
              final selected = datePreset == e.key;
              return ChoiceChip(
                label: Text(e.value, style: TextStyle(fontSize: 11.5, color: selected ? Colors.white : AppTheme.textDark)),
                selected: selected,
                selectedColor: AppTheme.primaryGreen,
                onSelected: (_) => onDatePresetChanged(e.key),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (branches.isNotEmpty)
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String>(
                    initialValue: branchFilter,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(labelText: 'Cabang', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                    items: [
                      const DropdownMenuItem(value: 'semua', child: Text('Semua Cabang')),
                      ...branches.map((b) => DropdownMenuItem(value: b, child: Text(b, overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: (v) => onBranchChanged(v ?? 'semua'),
                  ),
                ),
              if (canSelectCashier)
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<int?>(
                    initialValue: cashierFilter,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(labelText: 'Kasir', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Semua Kasir')),
                      ...cashiers.map((c) => DropdownMenuItem<int?>(value: c.id, child: Text(c.name, overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: onCashierChanged,
                  ),
                ),
              SizedBox(
                width: 185,
                child: DropdownButtonFormField<String>(
                  initialValue: depositStatusFilter,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(labelText: 'Status Setoran', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                  items: [
                    const DropdownMenuItem(value: 'semua', child: Text('Semua Status')),
                    ...DepositStatus.all.map((s) => DropdownMenuItem(value: s, child: Text(DepositStatus.label(s), overflow: TextOverflow.ellipsis))),
                  ],
                  onChanged: (v) => onDepositStatusChanged(v ?? 'semua'),
                ),
              ),
              SizedBox(
                width: 185,
                child: DropdownButtonFormField<String>(
                  initialValue: settlementStatusFilter,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(labelText: 'Penyelesaian', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                  items: [
                    const DropdownMenuItem(value: 'semua', child: Text('Semua Status')),
                    ...SettlementStatus.all.map((s) => DropdownMenuItem(value: s, child: Text(SettlementStatus.label(s), overflow: TextOverflow.ellipsis))),
                  ],
                  onChanged: (v) => onSettlementStatusChanged(v ?? 'semua'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _KpiGrid extends StatelessWidget {
  final Map<String, dynamic> kpis;
  const _KpiGrid({required this.kpis});

  double _d(String k) => (kpis[k] as num?)?.toDouble() ?? 0.0;
  int _i(String k) => (kpis[k] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final cards = [
      ('Kasir Aktif', '${_i('activeCashiers')}', Colors.teal),
      ('Sesi Terbuka', '${_i('openSessions')}', AppTheme.primaryGreen),
      ('Sesi Ditutup', '${_i('closedSessions')}', Colors.blueGrey),
      ('Total Wajib Disetor', CurrencyHelper.format(_d('totalExpectedToReceive')), AppTheme.textDark),
      ('Diterima Admin', CurrencyHelper.format(_d('totalVerifiedReceived')), AppTheme.primaryGreen),
      ('Tunggu Konfirmasi', CurrencyHelper.format(_d('totalPendingConfirmation')), AppTheme.accentBlue),
      ('Pengeluaran Blm Verif', CurrencyHelper.format(_d('totalUnverifiedExpenses')), AppTheme.accentOrange),
      ('Total Kekurangan', CurrencyHelper.format(_d('totalShortage')), AppTheme.accentRed),
      ('Total Kelebihan', CurrencyHelper.format(_d('totalSurplus')), AppTheme.accentBlue),
      ('Dalam Pemeriksaan', CurrencyHelper.format(_d('totalUnderInvestigation')), AppTheme.accentOrange),
      ('Kewajiban Blm Lunas', CurrencyHelper.format(_d('totalConfirmedUnpaid')), AppTheme.accentRed),
      ('Diselesaikan / Lunas', CurrencyHelper.format(_d('totalSettledObligation')), AppTheme.primaryGreen),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: cards.map((c) {
        return Container(
          width: 158,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.$3.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.$3.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(c.$1, style: const TextStyle(fontSize: 10.5, color: AppTheme.textSecondary)),
              const SizedBox(height: 2),
              Text(c.$2, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: c.$3)),
            ],
          ),
        );
      }).toList(),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  final Color color;
  const _SectionTitle(this.text, this.color);

  @override
  Widget build(BuildContext context) {
    return Text(text, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: color));
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final Color color;
  const _Pill(this.label, this.color);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: color)),
    );
  }
}

class _MetricChip extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  const _MetricChip(this.label, this.amount, {this.color = AppTheme.textDark});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(fontSize: 10, color: AppTheme.textMuted)),
        Text(
          CurrencyHelper.format(amount),
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: color),
        ),
      ],
    );
  }
}
