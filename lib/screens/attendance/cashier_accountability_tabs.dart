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
      'session_id': ?sessionId,
    });
  } catch (_) {}
}

EvidencePhotoModel? _findEvidencePhoto(
  List<EvidencePhotoModel> allPhotos, {
  String photoUuid = '',
  String linkedId = '',
}) {
  if (photoUuid.isNotEmpty) {
    for (final p in allPhotos) {
      if (p.photoUuid == photoUuid) return p;
    }
  }
  if (linkedId.isNotEmpty) {
    for (final p in allPhotos) {
      if (p.linkedId == linkedId) return p;
    }
  }
  return null;
}

Future<void> _showEvidencePreviewDialog(
  BuildContext context, {
  required String title,
  String photoUuid = '',
  String filePath = '',
  String hash = '',
  String linkedId = '',
  List<EvidencePhotoModel> allPhotos = const [],
}) async {
  final matched = _findEvidencePhoto(
    allPhotos,
    photoUuid: photoUuid,
    linkedId: linkedId,
  );
  final path = filePath.isNotEmpty ? filePath : (matched?.filePath ?? '');
  final resolvedHash = hash.isNotEmpty ? hash : (matched?.sha256Hex ?? '');
  final fileExists = path.isNotEmpty && File(path).existsSync();
  String? verifyMsg;
  bool verifyOk = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        title: Text(title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold)),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    height: 220,
                    color: Colors.grey.shade200,
                    child: fileExists
                        ? Image.file(File(path), fit: BoxFit.contain)
                        : const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.image_not_supported_rounded, size: 42, color: Colors.grey),
                              SizedBox(height: 6),
                              Text('File foto bukti tidak tersedia di perangkat ini.',
                                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted)),
                            ],
                          ),
                  ),
                ),
                if (matched != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Diunggah oleh ${matched.uploadedByName} • ${DateHelper.formatFull(matched.createdAt)}',
                    style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                  ),
                ],
                if (resolvedHash.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.verified_user_outlined, size: 16),
                    label: const Text('Cek Keaslian Foto'),
                    onPressed: () async {
                      final ok = await EvidencePhotoService.verifyFileSha256(path, resolvedHash);
                      if (!ctx.mounted) return;
                      setDlg(() {
                        verifyOk = ok;
                        verifyMsg = ok
                            ? 'Foto asli — utuh dan cocok dengan rekaman keamanan.'
                            : 'File foto hilang atau sudah berubah!';
                      });
                    },
                  ),
                ],
                if (verifyMsg != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    verifyMsg!,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: verifyOk ? AppTheme.primaryGreen : AppTheme.accentRed,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Tutup')),
        ],
      ),
    ),
  );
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
  bool _showAdvancedFilters = false;
  bool _showFullKpi = false;

  ({String label, Color color}) _unifiedSessionStatus(
    CashierAccountabilitySessionModel s,
  ) {
    if (s.depositStatus == DepositStatus.pendingAdmin) {
      return (label: 'Menunggu ACC Admin', color: AppTheme.accentBlue);
    }
    if (s.discrepancyStatus == DiscrepancyStatus.underInvestigation) {
      return (label: 'Selisih Perlu Diperiksa', color: AppTheme.accentOrange);
    }
    if (s.discrepancyStatus == DiscrepancyStatus.shortage &&
        s.settlementStatus != SettlementStatus.settled &&
        s.settlementStatus != SettlementStatus.adjustedByAdmin) {
      return (label: 'Kurang / Belum Lunas', color: AppTheme.accentRed);
    }
    if (s.discrepancyStatus == DiscrepancyStatus.surplus &&
        s.settlementStatus != SettlementStatus.settled &&
        s.settlementStatus != SettlementStatus.adjustedByAdmin) {
      return (label: 'Ada Kelebihan (Perlu Cek)', color: AppTheme.accentBlue);
    }
    if (!s.isOpen &&
        (s.settlementStatus == SettlementStatus.settled ||
            s.settlementStatus == SettlementStatus.adjustedByAdmin)) {
      return (label: 'Selesai & Cocok', color: AppTheme.primaryGreen);
    }
    if (s.remainingRecognizedToDeposit > 0.01) {
      return (
        label: s.isOpen ? 'Shift Berjalan' : 'Belum Setor Penuh',
        color: s.isOpen ? Colors.teal : AppTheme.accentOrange,
      );
    }
    return (label: 'Selesai & Cocok', color: AppTheme.primaryGreen);
  }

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
    final pendingPayments =
        ((widget.report['payments'] as List<CashierShortagePaymentModel>?) ?? const [])
            .where((p) => p.isPending)
            .toList();
    final evidencePhotos =
        (widget.report['evidencePhotos'] as List<EvidencePhotoModel>?) ?? const [];
    final sharedRollup =
        (widget.report['sharedStorageRollup'] as List<dynamic>?) ?? const [];
    final branches =
        (widget.report['branches'] as List<String>?) ?? const <String>[];
    final pendingActionCount =
        pendingDeposits.length + pendingExpenses.length + pendingPayments.length;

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
            showAdvanced: _showAdvancedFilters,
            onToggleAdvanced: () =>
                setState(() => _showAdvancedFilters = !_showAdvancedFilters),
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
            _KpiGrid(
              kpis: kpis,
              expanded: _showFullKpi,
              onToggleExpanded: () => setState(() => _showFullKpi = !_showFullKpi),
            ),
            const SizedBox(height: 12),

            if (widget.canAdminVerify && pendingActionCount > 0) ...[
              _SectionTitle(
                'Perlu Tindakan Admin ($pendingActionCount)',
                AppTheme.accentOrange,
              ),
              const SizedBox(height: 6),
              for (final dep in pendingDeposits)
                Builder(
                  builder: (_) {
                    final matchedSess = sessions
                        .where((s) => s.id == dep.accountabilitySessionId)
                        .firstOrNull;
                    final sessPendingExps = pendingExpenses
                        .where((e) => e.accountabilitySessionId == dep.accountabilitySessionId)
                        .toList();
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
                                    'Setoran • ${dep.cashierName}',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                                  ),
                                ),
                                Text(
                                  CurrencyHelper.format(dep.reportedAmount),
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.accentBlue,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              'Wadah: ${dep.storageLocation} • ${DateHelper.formatFull(dep.reportedAt)}',
                              style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                            ),
                            if (dep.cashierNote.isNotEmpty)
                              Text(dep.cashierNote, style: const TextStyle(fontSize: 11.5)),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                ElevatedButton.icon(
                                  icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                                  label: const Text('Terima'),
                                  onPressed: actor == null
                                      ? null
                                      : () => _showVerifyDepositDialog(
                                            actor,
                                            deposit: dep,
                                            session: matchedSess,
                                            sessionPendingExpenses: sessPendingExps,
                                            evidencePhotos: evidencePhotos,
                                          ),
                                ),
                                if (dep.evidencePhotoPath.isNotEmpty || dep.evidencePhotoUuid.isNotEmpty)
                                  OutlinedButton.icon(
                                    icon: const Icon(Icons.photo_outlined, size: 16),
                                    label: const Text('Lihat Foto'),
                                    onPressed: () => _showEvidencePreviewDialog(
                                      context,
                                      title: 'Bukti Setoran • ${dep.cashierName}',
                                      photoUuid: dep.evidencePhotoUuid,
                                      filePath: dep.evidencePhotoPath,
                                      hash: dep.evidenceHash,
                                      linkedId: dep.depositCode,
                                      allPhotos: evidencePhotos,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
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
                                'Pengeluaran • ${exp.cashierName} (${exp.category})',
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
                          'Menunggu persetujuan Admin • ${DateHelper.formatFull(exp.date)}',
                          style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            ElevatedButton.icon(
                              icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                              label: const Text('Setujui'),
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
                            if (exp.evidencePhotoPath.isNotEmpty || exp.evidencePhotoUuid.isNotEmpty)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.photo_outlined, size: 16),
                                label: const Text('Lihat Foto'),
                                onPressed: () => _showEvidencePreviewDialog(
                                  context,
                                  title: 'Bukti Pengeluaran • ${exp.cashierName}',
                                  photoUuid: exp.evidencePhotoUuid,
                                  filePath: exp.evidencePhotoPath,
                                  hash: exp.evidenceHash,
                                  allPhotos: evidencePhotos,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              for (final pay in pendingPayments)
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
                                'Cicilan Selisih • ${pay.cashierName}',
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                              ),
                            ),
                            Text(
                              CurrencyHelper.format(pay.amount),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primaryGreen,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          '${pay.paymentMethod.toUpperCase()} • ${DateHelper.formatFull(pay.submittedAt)}',
                          style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            ElevatedButton.icon(
                              icon: const Icon(Icons.check_rounded, size: 16),
                              label: const Text('Konfirmasi'),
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
                            ),
                            if (pay.evidencePhotoPath.isNotEmpty || pay.evidencePhotoUuid.isNotEmpty)
                              OutlinedButton.icon(
                                icon: const Icon(Icons.photo_outlined, size: 16),
                                label: const Text('Lihat Foto'),
                                onPressed: () => _showEvidencePreviewDialog(
                                  context,
                                  title: 'Bukti Bayar • ${pay.cashierName}',
                                  photoUuid: pay.evidencePhotoUuid,
                                  filePath: pay.evidencePhotoPath,
                                  hash: pay.evidenceHash,
                                  linkedId: pay.paymentCode,
                                  allPhotos: evidencePhotos,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 10),
            ],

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
                      'Ringkasan Wadah Bersama (Tanggung Jawab Terpisah)',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                    ),
                    const SizedBox(height: 6),
                    for (final item in sharedRollup.whereType<Map<String, dynamic>>())
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• ${item['storageLabel']}: ${(item['cashiers'] as Set<String>).join(", ")} | Sisa Wajib Setor: ${CurrencyHelper.format((item['totalExpectedRemaining'] as num?)?.toDouble() ?? 0.0)} (${item['openCount']} aktif)',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],

            _SectionTitle(
              'Sesi Kasir (${sessions.length})',
              AppTheme.textDark,
            ),
            const SizedBox(height: 8),
            if (sessions.isEmpty)
              Container(
                padding: const EdgeInsets.all(24),
                decoration: AppTheme.cardDecoration(),
                child: const Text(
                  'Belum ada data sesi kasir pada filter terpilih.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textMuted),
                ),
              )
            else
              for (final s in sessions) ...[
                Builder(
                  builder: (context) {
                    final statusInfo = _unifiedSessionStatus(s);
                    return Card(
                      margin: const EdgeInsets.only(bottom: 10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _showSessionDetailSheet(s, actor, evidencePhotos),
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
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  _Pill(
                                    s.isOpen ? 'TERBUKA' : 'DITUTUP',
                                    s.isOpen ? AppTheme.primaryGreen : Colors.grey.shade700,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Wadah: ${s.storageLabel}${s.terminalId != 'ADMIN' ? ' • ${s.terminalId}' : ''} • ${DateHelper.formatFull(s.openedAt)}${s.closedAt != null ? " • Selesai: ${DateHelper.formatFull(s.closedAt!)}" : ""}',
                                style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                              ),
                              const Divider(height: 14),
                              Wrap(
                                spacing: 14,
                                runSpacing: 6,
                                children: [
                                  _MetricChip('Modal', s.openingCash),
                                  _MetricChip('Tunai Masuk', s.cashSalesNet, color: AppTheme.primaryGreen),
                                  _MetricChip('Sudah Disetor', s.adminVerifiedDeposit, color: AppTheme.primaryGreen),
                                  _MetricChip(
                                    'Sisa Wajib Setor',
                                    s.remainingRecognizedToDeposit,
                                    color: s.remainingRecognizedToDeposit > 0.01 ? AppTheme.accentRed : AppTheme.primaryGreen,
                                  ),
                                  if (s.nonCashSalesTotal > 0.01)
                                    _MetricChip('Non-Tunai', s.nonCashSalesTotal, color: AppTheme.accentBlue),
                                  if (s.adminCashTopup > 0.01)
                                    _MetricChip('Tambah Kas', s.adminCashTopup, color: Colors.indigo),
                                  if (s.unverifiedCashExpenses > 0.01)
                                    _MetricChip('Blm ACC', s.unverifiedCashExpenses, color: AppTheme.accentOrange),
                                ],
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: Wrap(
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: [
                                    _Pill(statusInfo.label, statusInfo.color),
                                    if (widget.canAdminVerify &&
                                        actor != null &&
                                        !s.isOpen &&
                                        s.remainingRecognizedToDeposit > 0.01 &&
                                        !pendingDeposits.any((d) => d.accountabilitySessionId == s.id))
                                      TextButton.icon(
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        icon: const Icon(Icons.verified_rounded, size: 15),
                                        label: const Text('Terima Setoran', style: TextStyle(fontSize: 11.5)),
                                        onPressed: () {
                                          final sessPendingExps = pendingExpenses
                                              .where((e) => e.accountabilitySessionId == s.id)
                                              .toList();
                                          _showVerifyDepositDialog(
                                            actor,
                                            session: s,
                                            sessionPendingExpenses: sessPendingExps,
                                            evidencePhotos: evidencePhotos,
                                          );
                                        },
                                      )
                                    else
                                      const Text(
                                        'Ketuk untuk detail',
                                        style: TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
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
    List<CashFlowModel> sessionPendingExpenses = const [],
    List<EvidencePhotoModel> evidencePhotos = const [],
  }) async {
    final targetSessId = deposit?.accountabilitySessionId ?? session?.id;
    final matchingPendingExpenses = sessionPendingExpenses
        .where((e) =>
            e.isOut &&
            e.isPendingAdmin &&
            (targetSessId == null || e.accountabilitySessionId == targetSessId))
        .toList();

    final defaultAmt =
        deposit?.reportedAmount ?? session?.remainingRecognizedToDeposit ?? 0.0;
    final amtCtrl = TextEditingController(text: defaultAmt.toInt().toString());
    final noteCtrl = TextEditingController();
    ProcessedEvidencePhoto? pickedPhoto;
    final approvedExpIds = <int>{};
    bool closeOpenSessionFirst = false;
    String inlineChoice = LiabilityDecision.pendingReview; // or '__PAID_NOW__' or LiabilityDecision.*
    String? dialogErr;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final approvedExpSum = matchingPendingExpenses
              .where((e) => e.id != null && approvedExpIds.contains(e.id))
              .fold<double>(0.0, (s, e) => s + e.amount);
          final baseExpected = session != null
              ? session.remainingRecognizedToDeposit
              : (deposit?.reportedAmount ?? 0.0);
          final effectiveExpected =
              (baseExpected - approvedExpSum).clamp(0.0, double.infinity);
          final typedAmt = double.tryParse(
                amtCtrl.text.replaceAll(RegExp(r'[^0-9]'), ''),
              ) ??
              0.0;
          final evaluatesAgainstExpected =
              session != null && (!session.isOpen || closeOpenSessionFirst);
          final compareBaseline = evaluatesAgainstExpected
              ? effectiveExpected
              : (deposit?.reportedAmount ?? effectiveExpected);
          final liveDiff = typedAmt - compareBaseline;
          final canResolveInline =
              (evaluatesAgainstExpected || deposit != null) && liveDiff.abs() > 0.01;
          final isShortage = liveDiff < -0.01;

          final inlineItems = <({String key, String label})>[
            (
              key: LiabilityDecision.pendingReview,
              label: isShortage
                  ? 'Periksa Nanti Dulu (Masuk Tab Selisih)'
                  : 'Periksa Transaksi Lupa Input Dulu (Tab Selisih)',
            ),
            if (isShortage) ...[
              (
                key: '__PAID_NOW__',
                label: 'Kasir Ganti Rugi — Lunas Dibayar Sekarang',
              ),
              (
                key: LiabilityDecision.cashierLiability,
                label: 'Kasir Ganti Rugi (Tagihkan / Bisa Cicil Nanti)',
              ),
              (
                key: LiabilityDecision.storeAdjustment,
                label: 'Dimaklumi / Ditanggung Toko',
              ),
              (
                key: LiabilityDecision.dismissedSystemCause,
                label: 'Salah Input / Masalah Sistem',
              ),
            ] else ...[
              (
                key: LiabilityDecision.surplusVerified,
                label: 'Masukkan sebagai Kelebihan Kas Toko (Selesai)',
              ),
              (
                key: LiabilityDecision.storeAdjustment,
                label: 'Penyesuaian Toko Disetujui Admin',
              ),
            ],
          ];
          if (!inlineItems.any((e) => e.key == inlineChoice)) {
            inlineChoice = LiabilityDecision.pendingReview;
          }

          return AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            title: Text(
              deposit != null
                  ? 'Verifikasi Setoran ${deposit.depositCode}'
                  : 'Terima & Audit Setoran',
            ),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (deposit != null)
                      Text(
                        'Kasir ${deposit.cashierName} melaporkan ${CurrencyHelper.format(deposit.reportedAmount)}',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      )
                    else if (session != null)
                      Text(
                        'Kasir: ${session.cashierName} (${session.sessionCode})',
                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    if (session != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          'Tagihan diakui bersih: ${CurrencyHelper.format(effectiveExpected)}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.primaryGreen,
                          ),
                        ),
                      ),
                    if (session != null && session.isOpen && deposit == null) ...[
                      const SizedBox(height: 4),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Sekaligus tutup sesi kasir ini',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                        value: closeOpenSessionFirst,
                        onChanged: (v) => setDlg(() => closeOpenSessionFirst = v),
                      ),
                    ],
                    if (matchingPendingExpenses.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Material(
                        color: Colors.orange.shade50,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                          side: BorderSide(color: Colors.orange.shade300),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                            Wrap(
                              spacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Ada ${matchingPendingExpenses.length} nota pengeluaran belum ACC:',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.accentOrange,
                                  ),
                                ),
                                TextButton(
                                  style: TextButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    minimumSize: Size.zero,
                                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () {
                                    setDlg(() {
                                      for (final e in matchingPendingExpenses) {
                                        if (e.id != null) approvedExpIds.add(e.id!);
                                      }
                                    });
                                  },
                                  child: const Text('ACC Semua', style: TextStyle(fontSize: 11)),
                                ),
                              ],
                            ),
                            for (final exp in matchingPendingExpenses)
                              CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                value: exp.id != null && approvedExpIds.contains(exp.id),
                                title: Text(
                                  '${exp.category} • ${CurrencyHelper.format(exp.amount)}',
                                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                                ),
                                subtitle: exp.note.isNotEmpty
                                    ? Text(exp.note, style: const TextStyle(fontSize: 10.5))
                                    : null,
                                secondary: (exp.evidencePhotoPath.isNotEmpty ||
                                        exp.evidencePhotoUuid.isNotEmpty)
                                    ? IconButton(
                                        icon: const Icon(Icons.photo_outlined, size: 17),
                                        tooltip: 'Lihat Foto Nota',
                                        onPressed: () => _showEvidencePreviewDialog(
                                          ctx,
                                          title: 'Bukti Pengeluaran • ${exp.cashierName}',
                                          photoUuid: exp.evidencePhotoUuid,
                                          filePath: exp.evidencePhotoPath,
                                          hash: exp.evidenceHash,
                                          allPhotos: evidencePhotos,
                                        ),
                                      )
                                    : null,
                                onChanged: exp.id == null
                                    ? null
                                    : (v) {
                                        setDlg(() {
                                          if (v == true) {
                                            approvedExpIds.add(exp.id!);
                                          } else {
                                            approvedExpIds.remove(exp.id!);
                                          }
                                        });
                                      },
                              ),
                          ],
                        ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: amtCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setDlg(() => dialogErr = null),
                      decoration: const InputDecoration(
                        labelText: 'Nominal Uang Fisik Diterima Admin *',
                        prefixText: 'Rp ',
                      ),
                    ),
                    if (evaluatesAgainstExpected || deposit != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: liveDiff.abs() <= 0.01
                              ? Colors.green.shade50
                              : (isShortage ? Colors.red.shade50 : Colors.blue.shade50),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: liveDiff.abs() <= 0.01
                                ? Colors.green.shade300
                                : (isShortage ? Colors.red.shade300 : Colors.blue.shade300),
                          ),
                        ),
                        child: Text(
                          liveDiff.abs() <= 0.01
                              ? 'PAS (Rp 0) — Status langsung menjadi Selesai & Cocok.'
                              : (isShortage
                                  ? 'SELISIH KURANG ${CurrencyHelper.format(liveDiff.abs())}'
                                  : 'SELISIH LEBIH +${CurrencyHelper.format(liveDiff)}'),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: liveDiff.abs() <= 0.01
                                ? Colors.green.shade800
                                : (isShortage ? Colors.red.shade800 : Colors.blue.shade800),
                          ),
                        ),
                      ),
                    ],
                    if (canResolveInline) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        key: const ValueKey('dropdown_inline_discrepancy_decision'),
                        initialValue: inlineChoice,
                        isExpanded: true,
                        isDense: false,
                        itemHeight: null,
                        decoration: const InputDecoration(
                          labelText: 'Tindakan Selisih Sekaligus',
                          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                        selectedItemBuilder: (_) => inlineItems
                            .map((it) => Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(it.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        items: inlineItems
                            .map((it) => DropdownMenuItem(
                                  value: it.key,
                                  child: Text(it.label, maxLines: 2, overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        onChanged: (v) => setDlg(() {
                          inlineChoice = v ?? LiabilityDecision.pendingReview;
                          dialogErr = null;
                        }),
                      ),
                    ],
                    const SizedBox(height: 8),
                    TextField(
                      controller: noteCtrl,
                      onChanged: (_) {
                        if (dialogErr != null) setDlg(() => dialogErr = null);
                      },
                      decoration: InputDecoration(
                        labelText: (canResolveInline &&
                                (inlineChoice == LiabilityDecision.storeAdjustment ||
                                    inlineChoice == LiabilityDecision.dismissedSystemCause ||
                                    inlineChoice == LiabilityDecision.surplusVerified))
                            ? 'Alasan / Catatan Pemeriksaan Admin (WAJIB) *'
                            : 'Catatan Pemeriksaan Admin (Opsional)',
                      ),
                    ),
                    if (dialogErr != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        dialogErr!,
                        style: const TextStyle(fontSize: 12, color: AppTheme.accentRed),
                      ),
                    ],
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
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: () {
                  final needsReason = canResolveInline &&
                      (inlineChoice == LiabilityDecision.storeAdjustment ||
                          inlineChoice == LiabilityDecision.dismissedSystemCause ||
                          inlineChoice == LiabilityDecision.surplusVerified);
                  if (needsReason && noteCtrl.text.trim().isEmpty) {
                    setDlg(() => dialogErr = 'Alasan / catatan pemeriksaan Admin wajib diisi.');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('Konfirmasi Terima'),
              ),
            ],
          );
        },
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
            accountabilitySessionId: targetSessId,
            linkedType: EvidenceLinkType.deposit,
            linkedId: deposit?.depositCode ?? session?.sessionCode ?? '',
          ),
        );
      }

      String? resolvedDecision;
      var markPaidNow = false;
      if (inlineChoice == '__PAID_NOW__') {
        resolvedDecision = LiabilityDecision.cashierLiability;
        markPaidNow = true;
      } else if (inlineChoice != LiabilityDecision.pendingReview) {
        resolvedDecision = inlineChoice;
      }

      try {
        final res = await _dao.verifyDepositWithInlineAudit(
          depositId: deposit?.id,
          accountabilitySessionId: session?.id,
          verifiedAmount: verifiedAmt,
          admin: admin,
          approvePendingExpenseIds: approvedExpIds.toList(),
          closeOpenSessionFirst: closeOpenSessionFirst,
          adminNote: noteCtrl.text.trim(),
          evidencePhotoUuid: pickedPhoto?.photoUuid ?? '',
          inlineDiscrepancyDecision: resolvedDecision,
          inlineDiscrepancyNote: noteCtrl.text.trim(),
          markShortagePaidNow: markPaidNow,
        );
        if (mounted) {
          _notifyStaffAccountabilityChange(
            context,
            action: res.discrepancyCase != null ? 'discrepancy_decided' : 'deposit_verified',
            cashierId: res.session.cashierId,
            sessionId: res.session.id,
          );
        }
        await widget.onRefresh();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(e.toString().replaceFirst('Bad state: ', '')),
              backgroundColor: AppTheme.accentRed,
            ),
          );
        }
      }
    }
    amtCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showSessionDetailSheet(
    CashierAccountabilitySessionModel s,
    UserModel? actor, [
    List<EvidencePhotoModel> evidencePhotos = const [],
  ]) async {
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
                        final sessPendingExps = flows
                            .where((f) => f.isOut && f.isPendingAdmin)
                            .toList();
                        await _showVerifyDepositDialog(
                          actor,
                          session: sess,
                          sessionPendingExpenses: sessPendingExps,
                          evidencePhotos: evidencePhotos,
                        );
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
                  trailing: (d.evidencePhotoPath.isNotEmpty || d.evidencePhotoUuid.isNotEmpty)
                      ? TextButton(
                          onPressed: () => _showEvidencePreviewDialog(
                            ctx,
                            title: 'Bukti Setoran • ${d.depositCode}',
                            photoUuid: d.evidencePhotoUuid,
                            filePath: d.evidencePhotoPath,
                            hash: d.evidenceHash,
                            linkedId: d.depositCode,
                            allPhotos: evidencePhotos,
                          ),
                          child: const Text('Foto', style: TextStyle(fontSize: 11.5)),
                        )
                      : null,
                ),
              const Divider(height: 16),
              _SectionTitle('Pengeluaran & Tambah Kas (${flows.length})', AppTheme.accentOrange),
              for (final f in flows)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${f.category} • ${CurrencyHelper.format(f.amount)}', style: const TextStyle(fontSize: 12.5)),
                  subtitle: Text('${CashFlowApprovalStatus.label(f.approvalStatus)} • ${f.note}', style: const TextStyle(fontSize: 11)),
                  trailing: (f.evidencePhotoPath.isNotEmpty || f.evidencePhotoUuid.isNotEmpty)
                      ? TextButton(
                          onPressed: () => _showEvidencePreviewDialog(
                            ctx,
                            title: 'Bukti Pengeluaran • ${f.category}',
                            photoUuid: f.evidencePhotoUuid,
                            filePath: f.evidencePhotoPath,
                            hash: f.evidenceHash,
                            allPhotos: evidencePhotos,
                          ),
                          child: const Text('Foto', style: TextStyle(fontSize: 11.5)),
                        )
                      : null,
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
  String _caseFilter = 'active'; // 'active' | 'settled' | 'all'

  bool _isActiveCase(CashierDiscrepancyCaseModel dc) {
    if (dc.liabilityDecision == LiabilityDecision.pendingReview) return true;
    if (dc.remainingObligation > 0.01) return true;
    return dc.settlementStatus != SettlementStatus.settled &&
        dc.settlementStatus != SettlementStatus.adjustedByAdmin;
  }

  String _friendlyDecisionLabel(String raw) {
    switch (raw) {
      case LiabilityDecision.cashierLiability:
        return 'Ditanggung Kasir';
      case LiabilityDecision.storeAdjustment:
        return 'Ditanggung Toko (Pemakluman)';
      case LiabilityDecision.dismissedSystemCause:
        return 'Salah Sistem / Pembulatan';
      case LiabilityDecision.surplusVerified:
        return 'Uang Lebih Masuk Kas Toko';
      case LiabilityDecision.pendingReview:
      default:
        return 'Menunggu Keputusan Admin';
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final actor = auth.currentUser;
    final cases = (widget.report['cases'] as List<CashierDiscrepancyCaseModel>?) ?? const [];
    final pendingPayments =
        ((widget.report['payments'] as List<CashierShortagePaymentModel>?) ?? const [])
            .where((p) => p.isPending)
            .toList();
    final evidencePhotos =
        (widget.report['evidencePhotos'] as List<EvidencePhotoModel>?) ?? const [];

    final activeCases = cases.where(_isActiveCase).toList();
    final settledCases = cases.where((c) => !_isActiveCase(c)).toList();
    final List<CashierDiscrepancyCaseModel> displayedCases;
    switch (_caseFilter) {
      case 'settled':
        displayedCases = settledCases;
        break;
      case 'all':
        displayedCases = cases;
        break;
      case 'active':
      default:
        displayedCases = activeCases;
        break;
    }

    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          if (widget.canAdminDecide && pendingPayments.isNotEmpty) ...[
            _SectionTitle(
              'Cicilan / Pelunasan Menunggu Konfirmasi (${pendingPayments.length})',
              AppTheme.accentBlue,
            ),
            const SizedBox(height: 6),
            for (final pay in pendingPayments)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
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
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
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
                          if (pay.evidencePhotoPath.isNotEmpty || pay.evidencePhotoUuid.isNotEmpty)
                            OutlinedButton.icon(
                              icon: const Icon(Icons.photo_outlined, size: 16),
                              label: const Text('Lihat Foto'),
                              onPressed: () => _showEvidencePreviewDialog(
                                context,
                                title: 'Bukti Bayar • ${pay.cashierName}',
                                photoUuid: pay.evidencePhotoUuid,
                                filePath: pay.evidencePhotoPath,
                                hash: pay.evidenceHash,
                                linkedId: pay.paymentCode,
                                allPhotos: evidencePhotos,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
          ],

          _SectionTitle(
            'Selisih & Pelunasan Kas (${displayedCases.length})',
            AppTheme.textDark,
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: Text(
                  'Perlu Tindakan (${activeCases.length})',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _caseFilter == 'active' ? Colors.white : AppTheme.textDark,
                  ),
                ),
                selected: _caseFilter == 'active',
                selectedColor: AppTheme.primaryGreen,
                onSelected: (_) => setState(() => _caseFilter = 'active'),
              ),
              ChoiceChip(
                label: Text(
                  'Sudah Lunas (${settledCases.length})',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _caseFilter == 'settled' ? Colors.white : AppTheme.textDark,
                  ),
                ),
                selected: _caseFilter == 'settled',
                selectedColor: AppTheme.primaryGreen,
                onSelected: (_) => setState(() => _caseFilter = 'settled'),
              ),
              ChoiceChip(
                label: Text(
                  'Semua (${cases.length})',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: _caseFilter == 'all' ? Colors.white : AppTheme.textDark,
                  ),
                ),
                selected: _caseFilter == 'all',
                selectedColor: AppTheme.primaryGreen,
                onSelected: (_) => setState(() => _caseFilter = 'all'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (widget.loading)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (_caseFilter == 'active' && activeCases.isEmpty && settledCases.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.green.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.green.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_rounded, color: Colors.green.shade700, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Tidak ada selisih aktif atau tanggungan belum lunas (${settledCases.length} arsip sudah selesai disembunyikan agar ringkas).',
                      style: TextStyle(fontSize: 12, color: Colors.green.shade900),
                    ),
                  ),
                ],
              ),
            )
          else if (displayedCases.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: AppTheme.cardDecoration(),
              child: const Text(
                'Belum ada catatan selisih kas pada filter terpilih.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textMuted),
              ),
            )
          else
            for (final dc in displayedCases)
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
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                          ),
                          const SizedBox(width: 6),
                          _Pill(
                            dc.discrepancyType == 'surplus' ? 'KELEBIHAN' : 'KEKURANGAN',
                            dc.discrepancyType == 'surplus' ? AppTheme.accentBlue : AppTheme.accentRed,
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _friendlyDecisionLabel(dc.liabilityDecision),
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
                          _MetricChip('Selisih', dc.initialDiscrepancyAmount, color: AppTheme.accentOrange),
                          _MetricChip('Dibayar / Disesuaikan', dc.paidAmount + dc.adjustedAmount, color: AppTheme.primaryGreen),
                          _MetricChip(
                            'Sisa Tanggungan',
                            dc.remainingObligation,
                            color: dc.remainingObligation > 0.01 ? AppTheme.accentRed : AppTheme.primaryGreen,
                          ),
                        ],
                      ),
                      if (dc.investigationNote.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('Catatan: ${dc.investigationNote}', style: const TextStyle(fontSize: 11.5)),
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
                                    ? 'Putuskan Selisih'
                                    : 'Ubah Keputusan',
                              ),
                              onPressed: () => _showInvestigateDialog(dc, actor),
                            ),
                          if (dc.liabilityConfirmed && dc.remainingObligation > 0.01 && actor != null)
                            OutlinedButton.icon(
                              icon: const Icon(Icons.payments_rounded, size: 16),
                              label: const Text('Bayar / Cicil'),
                              onPressed: () => _showShortagePaymentDialog(dc, actor),
                            ),
                          if (dc.evidencePhotoPath.isNotEmpty || dc.evidencePhotoUuid.isNotEmpty)
                            OutlinedButton.icon(
                              icon: const Icon(Icons.photo_outlined, size: 16),
                              label: const Text('Lihat Foto'),
                              onPressed: () => _showEvidencePreviewDialog(
                                context,
                                title: 'Bukti Selisih • ${dc.caseCode}',
                                photoUuid: dc.evidencePhotoUuid,
                                filePath: dc.evidencePhotoPath,
                                hash: dc.evidenceHash,
                                linkedId: dc.caseCode,
                                allPhotos: evidencePhotos,
                              ),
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
    String causeCategory = DiscrepancyCauseCategory.all.contains(dc.investigationCategory)
        ? dc.investigationCategory
        : DiscrepancyCauseCategory.unknown;
    String decision = dc.discrepancyType == 'surplus'
        ? LiabilityDecision.surplusVerified
        : LiabilityDecision.cashierLiability;
    final noteCtrl = TextEditingController(
      text: dc.liabilityDecision == LiabilityDecision.pendingReview
          ? ''
          : dc.investigationNote,
    );
    final customAmtCtrl =
        TextEditingController(text: dc.initialDiscrepancyAmount.toInt().toString());
    ProcessedEvidencePhoto? pickedPhoto;
    String? errMsg;

    final decisionChoices = [
      if (dc.discrepancyType == 'surplus') LiabilityDecision.surplusVerified,
      LiabilityDecision.cashierLiability,
      LiabilityDecision.storeAdjustment,
      LiabilityDecision.dismissedSystemCause,
    ];
    String decisionChoiceLabel(String d) {
      switch (d) {
        case LiabilityDecision.cashierLiability:
          return 'Kasir Ganti Rugi (Bisa Cicil)';
        case LiabilityDecision.storeAdjustment:
          return 'Ditanggung Toko (Pemakluman)';
        case LiabilityDecision.dismissedSystemCause:
          return 'Salah Sistem / Pembulatan';
        case LiabilityDecision.surplusVerified:
          return 'Uang Lebih Masuk Kas Toko';
        default:
          return LiabilityDecision.label(d);
      }
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: Text('Putuskan Selisih • ${dc.caseCode}'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: decision,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Keputusan Admin',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => decisionChoices
                        .map((d) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(decisionChoiceLabel(d),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    items: decisionChoices
                        .map((d) => DropdownMenuItem(
                              value: d,
                              child: Text(decisionChoiceLabel(d),
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => decision = v ?? decision),
                  ),
                  const SizedBox(height: 10),
                  if (decision == LiabilityDecision.cashierLiability) ...[
                    TextField(
                      controller: customAmtCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Nominal Ganti Rugi Kasir (Rp) *',
                        prefixText: 'Rp ',
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  DropdownButtonFormField<String>(
                    initialValue: causeCategory,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Penyebab (Opsional)',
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
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Alasan / Catatan Pemeriksaan *',
                      hintText: 'Contoh: Salah kembalian Rp 10rb / dimaklumi toko',
                    ),
                    onChanged: (_) {
                      if (errMsg != null) setDlg(() => errMsg = null);
                    },
                  ),
                  if (errMsg != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      errMsg!,
                      style: const TextStyle(fontSize: 12, color: AppTheme.accentRed),
                    ),
                  ],
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.photo_camera_rounded),
                    label: Text(pickedPhoto == null ? 'Foto Bukti (Opsional)' : 'Foto Terlampir'),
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
            ElevatedButton(
              onPressed: () {
                if (noteCtrl.text.trim().isEmpty) {
                  setDlg(() => errMsg = 'Alasan / catatan wajib diisi singkat.');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Simpan Keputusan'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) {
      final unifiedNote = noteCtrl.text.trim();
      final needsAdjReason = decision == LiabilityDecision.storeAdjustment ||
          decision == LiabilityDecision.dismissedSystemCause;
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
          investigationNote: unifiedNote,
          decision: decision,
          customLiabilityAmount: double.tryParse(customAmtCtrl.text.replaceAll(RegExp(r'[^0-9]'), '')),
          adjustmentReason: needsAdjReason ? unifiedNote : '',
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
  final bool showAdvanced;
  final VoidCallback onToggleAdvanced;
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
    required this.showAdvanced,
    required this.onToggleAdvanced,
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
    final advancedActiveCount = (branchFilter != 'semua' ? 1 : 0) +
        (depositStatusFilter != 'semua' ? 1 : 0) +
        (settlementStatusFilter != 'semua' ? 1 : 0);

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
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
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
              ActionChip(
                avatar: Icon(
                  showAdvanced ? Icons.expand_less_rounded : Icons.tune_rounded,
                  size: 16,
                  color: advancedActiveCount > 0 ? AppTheme.primaryGreen : AppTheme.textSecondary,
                ),
                label: Text(
                  advancedActiveCount > 0
                      ? 'Filter Lanjutan ($advancedActiveCount)'
                      : 'Filter Lanjutan',
                  style: TextStyle(
                    fontSize: 12,
                    color: advancedActiveCount > 0 ? AppTheme.primaryGreen : AppTheme.textDark,
                    fontWeight: advancedActiveCount > 0 ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                onPressed: onToggleAdvanced,
              ),
            ],
          ),
          if (showAdvanced) ...[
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
                    decoration: const InputDecoration(labelText: 'Status Pelunasan', contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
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
        ],
      ),
    );
  }
}

class _KpiGrid extends StatelessWidget {
  final Map<String, dynamic> kpis;
  final bool expanded;
  final VoidCallback onToggleExpanded;

  const _KpiGrid({
    required this.kpis,
    required this.expanded,
    required this.onToggleExpanded,
  });

  double _d(String k) => (kpis[k] as num?)?.toDouble() ?? 0.0;
  int _i(String k) => (kpis[k] as num?)?.toInt() ?? 0;

  @override
  Widget build(BuildContext context) {
    final waitingAcc = _d('totalPendingConfirmation') + _d('totalUnverifiedExpenses');
    final unpaidOrShort = _d('totalConfirmedUnpaid') > 0.01
        ? _d('totalConfirmedUnpaid')
        : _d('totalShortage');

    final coreCards = [
      ('Wajib Disetor', CurrencyHelper.format(_d('totalExpectedToReceive')), AppTheme.textDark),
      ('Sudah Diterima', CurrencyHelper.format(_d('totalVerifiedReceived')), AppTheme.primaryGreen),
      ('Menunggu ACC', CurrencyHelper.format(waitingAcc), waitingAcc > 0.01 ? AppTheme.accentOrange : Colors.blueGrey),
      ('Belum Lunas / Selisih', CurrencyHelper.format(unpaidOrShort), unpaidOrShort > 0.01 ? AppTheme.accentRed : AppTheme.primaryGreen),
    ];

    final extraCards = [
      ('Kasir Aktif', '${_i('activeCashiers')}', Colors.teal),
      ('Sesi Terbuka / Tutup', '${_i('openSessions')} / ${_i('closedSessions')}', AppTheme.primaryGreen),
      ('Pengeluaran Blm ACC', CurrencyHelper.format(_d('totalUnverifiedExpenses')), AppTheme.accentOrange),
      ('Total Kelebihan', CurrencyHelper.format(_d('totalSurplus')), AppTheme.accentBlue),
      ('Dalam Pemeriksaan', CurrencyHelper.format(_d('totalUnderInvestigation')), AppTheme.accentOrange),
      ('Sudah Diselesaikan', CurrencyHelper.format(_d('totalSettledObligation')), AppTheme.primaryGreen),
    ];

    final shownCards = expanded ? [...coreCards, ...extraCards] : coreCards;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final maxW = constraints.maxWidth;
            final cols = maxW >= 620 ? 4 : (maxW >= 260 ? 2 : 1);
            final cardW = ((maxW - (8 * (cols - 1))) / cols).clamp(120.0, 260.0);
            return Wrap(
              spacing: 8,
              runSpacing: 8,
              children: shownCards.map((c) {
                return Container(
                  width: cardW,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.$3.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.$3.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.$1,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 10.5, color: AppTheme.textSecondary),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        c.$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: c.$3),
                      ),
                    ],
                  ),
                );
              }).toList(),
            );
          },
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onToggleExpanded,
            icon: Icon(
              expanded ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
              size: 16,
            ),
            label: Text(
              expanded
                  ? 'Sembunyikan rincian angka'
                  : 'Lihat rincian lengkap (${_i('openSessions')} aktif • ${_i('closedSessions')} tutup)',
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
        ),
      ],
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
