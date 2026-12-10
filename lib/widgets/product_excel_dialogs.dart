import 'package:flutter/material.dart';

import '../database/product_excel_dao.dart';
import '../models/user.dart';
import '../providers/auth_provider.dart';
import '../providers/product_provider.dart';
import '../services/excel_service.dart';
import '../utils/app_theme.dart';
import '../utils/currency_format.dart';

Future<ProductExcelImportSummary?> showProductExcelImportPreviewDialog(
  BuildContext context, {
  required ProductExcelParseResult parseResult,
  required ProductProvider productProvider,
  required AuthProvider authProvider,
}) {
  return showDialog<ProductExcelImportSummary>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ProductExcelImportPreviewDialog(
      parseResult: parseResult,
      productProvider: productProvider,
      authProvider: authProvider,
    ),
  );
}

class ProductExcelImportPreviewDialog extends StatefulWidget {
  final ProductExcelParseResult parseResult;
  final ProductProvider productProvider;
  final AuthProvider authProvider;

  const ProductExcelImportPreviewDialog({
    super.key,
    required this.parseResult,
    required this.productProvider,
    required this.authProvider,
  });

  @override
  State<ProductExcelImportPreviewDialog> createState() =>
      _ProductExcelImportPreviewDialogState();
}

class _ProductExcelImportPreviewDialogState
    extends State<ProductExcelImportPreviewDialog> {
  ExcelImportConflictMode _mode = ExcelImportConflictMode.skipDuplicates;
  ExcelImportPreview? _preview;
  bool _loading = true;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _loading = true;
      _errorText = null;
    });
    try {
      final preview = await widget.productProvider.previewExcelImport(
        widget.parseResult,
        mode: _mode,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorText = 'Gagal memeriksa duplikat data: $e';
        _loading = false;
      });
    }
  }

  Future<void> _confirmImport() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      final user = widget.authProvider.currentUser;
      final canEditCost = widget.authProvider.hasPermission(AppPermissions.viewCostPrice);
      final summary = await widget.productProvider.executeExcelImport(
        widget.parseResult,
        mode: _mode,
        preserveExistingCostOnUpdate: !canEditCost,
        userId: user?.id ?? 1,
        userName: user?.name ?? 'Admin',
        userRole: user?.role ?? AppRoles.admin,
      );
      if (!mounted) return;
      Navigator.of(context).pop(summary);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorText = 'Gagal menyimpan impor produk: $e';
      });
    }
  }

  Widget _buildStatChip({
    required String label,
    required int count,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        '$label: $count',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildModeOption({
    required ExcelImportConflictMode value,
    required String title,
    required String subtitle,
  }) {
    final selected = _mode == value;
    return InkWell(
      onTap: (_submitting || _loading)
          ? null
          : () {
              if (_mode == value) return;
              setState(() => _mode = value);
              _loadPreview();
            },
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.primaryGreen.withValues(alpha: 0.08)
              : AppTheme.lightGreyBg,
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(
            color: selected ? AppTheme.primaryGreen : AppTheme.borderLight,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 20,
              color: selected ? AppTheme.primaryGreen : AppTheme.textMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textDark,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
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
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final actionable = preview?.actionableCount ?? 0;

    return AlertDialog(
      title: const Text('Preview Impor Produk Excel'),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 500,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'File: ${widget.parseResult.fileName} (${widget.parseResult.sheetName})',
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
            const SizedBox(height: 10),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (preview != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _buildStatChip(
                    label: 'Baru',
                    count: preview.createCount,
                    color: AppTheme.primaryGreen,
                  ),
                  if (preview.updateCount > 0)
                    _buildStatChip(
                      label: 'Update Info',
                      count: preview.updateCount,
                      color: AppTheme.accentBlue,
                    ),
                  _buildStatChip(
                    label: 'Duplikat/Konflik',
                    count: preview.totalSkippedDuplicateOrConflict,
                    color: AppTheme.accentOrange,
                  ),
                  if (preview.parseIssues.isNotEmpty)
                    _buildStatChip(
                      label: 'Gagal Format',
                      count: preview.parseIssues.length,
                      color: AppTheme.accentRed,
                    ),
                ],
              ),
              if (preview.autoGeneratedSkuCount > 0) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryGreenSoft.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: Text(
                    '${preview.autoGeneratedSkuCount} produk tanpa Kode SKU akan otomatis diberi SKU acak unik (PRD-XXXXXX).',
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppTheme.textDark,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              const Text(
                'Kebijakan Anti-Duplikat (Nama & Barcode Sama):',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              _buildModeOption(
                value: ExcelImportConflictMode.skipDuplicates,
                title: 'Lewati Produk Duplikat (Direkomendasikan)',
                subtitle:
                    'Produk dengan Nama atau Barcode sama tidak ditambah ganda & stok lama tetap aman.',
              ),
              const SizedBox(height: 6),
              _buildModeOption(
                value: ExcelImportConflictMode.updateExistingInfo,
                title: 'Perbarui Info & Harga Produk Cocok',
                subtitle:
                    'Update harga/kategori produk yang cocok tanpa membuat produk baru dan tanpa mengubah stok.',
              ),
              if (preview.items.any((i) => i.willWriteToDb)) ...[
                const SizedBox(height: 12),
                Text(
                  'Contoh Produk Siap Diproses (${preview.items.where((i) => i.willWriteToDb).length}):',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                for (final item
                    in preview.items.where((i) => i.willWriteToDb).take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.lightGreyBg,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(color: AppTheme.borderLight),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Baris ${item.row.rowNumber}: ${item.row.name}',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            'SKU: ${item.assignedSku}${item.skuWasAutoGenerated ? " (Acak Otomatis)" : ""} • Jual ${CurrencyHelper.format(item.row.sellingPrice)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              if (preview.skippedAndConflictItems.isNotEmpty ||
                  preview.parseIssues.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Baris Dilewati / Gagal (${preview.skippedAndConflictItems.length + preview.parseIssues.length}):',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppTheme.accentOrange,
                  ),
                ),
                const SizedBox(height: 6),
                for (final item in preview.skippedAndConflictItems.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• Baris ${item.row.rowNumber} (${item.row.name}): ${item.reason}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                for (final issue in preview.parseIssues.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• ${issue.formatted}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.accentRed,
                      ),
                    ),
                  ),
              ],
            ],
            if (_errorText != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorText!,
                style: const TextStyle(fontSize: 12, color: AppTheme.accentRed),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Batal'),
        ),
        ElevatedButton.icon(
          onPressed: (_loading || _submitting || actionable == 0)
              ? null
              : _confirmImport,
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.check_rounded, size: 18),
          label: Text(_submitting ? 'Memproses...' : 'Impor $actionable Produk'),
        ),
      ],
    );
  }
}

Future<void> showProductExcelImportResultDialog(
  BuildContext context,
  ProductExcelImportSummary summary,
) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Hasil Impor Excel Produk'),
      content: AppBreakpoints.scrollableDialogContent(
        ctx,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('• Produk baru ditambahkan: ${summary.insertedCount}'),
            if (summary.autoGeneratedSkuCount > 0)
              Text('  (SKU acak otomatis: ${summary.autoGeneratedSkuCount})'),
            if (summary.updatedCount > 0)
              Text('• Produk diperbarui info/harga: ${summary.updatedCount}'),
            Text('• Duplikat database dilewati: ${summary.skippedDuplicateDbCount}'),
            Text('• Duplikat dalam file dilewati: ${summary.skippedDuplicateFileCount}'),
            if (summary.conflictCount > 0)
              Text('• Konflik data dilewati: ${summary.conflictCount}'),
            if (summary.parseFailedCount > 0)
              Text('• Baris gagal format: ${summary.parseFailedCount}'),
            if (summary.details.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text(
                'Catatan Baris Dilewati / Gagal:',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              for (final detail in summary.details.take(15))
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    '• $detail',
                    style: const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        ElevatedButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Selesai'),
        ),
      ],
    ),
  );
}
