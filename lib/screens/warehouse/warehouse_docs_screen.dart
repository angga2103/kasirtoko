import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../database/db_helper.dart';
import '../../models/customer.dart';
import '../../models/printer_device.dart';
import '../../models/product.dart';
import '../../models/stock_transfer.dart';
import '../../models/transaction.dart';
import '../../models/user.dart';
import '../../models/warehouse_doc.dart';
import '../../providers/auth_provider.dart';
import '../../providers/customer_provider.dart';
import '../../providers/printer_provider.dart';
import '../../providers/product_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/printer/printer_manager.dart';
import '../../services/transfer_packet_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';
import '../../widgets/quantity_stepper.dart';
import '../scanner/barcode_scanner_screen.dart';

T? _tryReadProvider<T>(BuildContext context) {
  try {
    return Provider.of<T>(context, listen: false);
  } catch (_) {
    return null;
  }
}

String _fmtQty(double qty) {
  if (qty == qty.roundToDouble()) {
    return qty.toInt().toString();
  }
  return qty.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

class WarehouseDocsScreen extends StatefulWidget {
  final int initialTabIndex;

  const WarehouseDocsScreen({super.key, this.initialTabIndex = 0});

  @override
  State<WarehouseDocsScreen> createState() => _WarehouseDocsScreenState();
}

class _WarehouseDocsScreenState extends State<WarehouseDocsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  List<StockTransferModel> _transferOutList = [];
  List<StockTransferModel> _transferInList = [];
  List<StockTransferModel> _internalOutList = [];
  List<WarehouseDocModel> _suratJalanList = [];
  String _transferOutStatusFilter = 'semua';
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    final auth = _tryReadProvider<AuthProvider>(context);
    final canManageStock = auth?.hasPermission(AppPermissions.manageStock) ?? false;
    final canAccessPos = auth?.hasPermission(AppPermissions.accessPos) ?? false;

    var startTab = widget.initialTabIndex.clamp(0, 3);
    if (!canManageStock && canAccessPos && widget.initialTabIndex == 0) {
      startTab = 2; // Kasir default ke Surat Jalan Nota
    }
    _tabController = TabController(length: 4, vsync: this, initialIndex: startTab);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
    _loadAll();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    if (mounted) setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        DatabaseHelper.instance.getStockTransfers(transferType: TransferTypes.transferOut),
        DatabaseHelper.instance.getStockTransfers(transferType: TransferTypes.transferIn),
        DatabaseHelper.instance.getStockTransfers(transferType: TransferTypes.internalOut),
        DatabaseHelper.instance.getWarehouseDocs(),
      ]);
      if (!mounted) return;
      setState(() {
        _transferOutList = results[0] as List<StockTransferModel>;
        _transferInList = results[1] as List<StockTransferModel>;
        _internalOutList = results[2] as List<StockTransferModel>;
        _suratJalanList = results[3] as List<WarehouseDocModel>;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showErrorDialog('Gagal memuat data pengiriman & transfer: $e');
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red.shade700 : AppTheme.primaryGreen,
      ),
    );
  }

  Future<void> _showErrorDialog(String message) async {
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            Icon(Icons.error_outline, color: Colors.red.shade700),
            const SizedBox(width: 8),
            const Expanded(child: Text('Verifikasi Gagal')),
          ],
        ),
        content: Text(message),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  Future<String?> _promptVoidReason(String title, String subtitle) async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: AppBreakpoints.scrollableDialogContent(
          ctx,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(subtitle, style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                maxLines: 2,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Alasan Pembatalan (Wajib)',
                  hintText: 'Contoh: Salah pilih barang / batal kirim',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () {
              if (ctrl.text.trim().isEmpty) return;
              Navigator.pop(ctx, ctrl.text.trim());
            },
            child: const Text('Konfirmasi Void'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return reason;
  }

  Color _transferStatusColor(String status) {
    switch (status) {
      case TransferStatuses.sent:
        return Colors.orange.shade700;
      case TransferStatuses.received:
      case TransferStatuses.completed:
        return Colors.green.shade700;
      case TransferStatuses.partialReceived:
        return Colors.deepOrange.shade700;
      case TransferStatuses.cancelled:
        return Colors.red.shade700;
      default:
        return Colors.blueGrey;
    }
  }

  Color _sjStatusColor(String status) {
    switch (status) {
      case 'dikirim':
        return Colors.blue.shade700;
      case 'selesai':
        return Colors.green.shade700;
      case 'dibatalkan':
        return Colors.red.shade700;
      default:
        return Colors.orange.shade700;
    }
  }

  Future<void> _handleScanTransferOutQr() async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(
          title: 'Scan QR Kirim Cabang',
          helperText: 'Arahkan kamera ke QR Code paket (KTTFR1) dari toko asal',
        ),
      ),
    );
    if (scanned == null || scanned.trim().isEmpty || !mounted) return;
    await _openTransferInPreviewFromRaw(scanned);
  }

  Future<void> _handlePickTransferOutFile() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any);
      if (picked == null || picked.path == null || !mounted) return;
      final content = await TransferPacketService.readPacketFile(picked.path!);
      await _openTransferInPreviewFromRaw(content);
    } catch (e) {
      await _showErrorDialog('Gagal membaca file paket transfer: $e');
    }
  }

  Future<void> _handlePasteTransferOutCode() async {
    final ctrl = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tempel Kode Paket Transfer'),
        content: AppBreakpoints.scrollableDialogContent(
          ctx,
          child: TextField(
            controller: ctrl,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: 'Kode KTTFR1:... atau isi JSON .kttrf',
              hintText: 'Tempel teks paket dari WhatsApp / clipboard...',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
          ElevatedButton(
            onPressed: () {
              if (ctrl.text.trim().isEmpty) return;
              Navigator.pop(ctx, ctrl.text.trim());
            },
            child: const Text('Verifikasi Paket'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (raw == null || raw.isEmpty || !mounted) return;
    await _openTransferInPreviewFromRaw(raw);
  }

  Future<void> _openTransferInPreviewFromRaw(String raw) async {
    try {
      final packet = TransferPacketService.decodeAndVerifyTransferOutPacket(raw);
      final preview = await DatabaseHelper.instance.previewBranchTransferReceipt(packet);
      if (!mounted) return;

      final received = await Navigator.push<StockTransferModel>(
        context,
        MaterialPageRoute(
          builder: (_) => _BranchTransferReceiveScreen(preview: preview),
        ),
      );
      if (received != null && mounted) {
        await _tryReadProvider<ProductProvider>(context)?.loadProducts();
        await _loadAll();
        if (!mounted) return;
        await _showAckPacketSheet(received, sourceDocNumber: packet.docNumber);
      }
    } catch (e) {
      await _showErrorDialog(e.toString().replaceFirst('FormatException: ', ''));
    }
  }

  Future<void> _showTransferPacketSheet(StockTransferModel transfer) async {
    final qrPayload = TransferPacketService.encodeTransferOutPacket(transfer);
    final fileJson = TransferPacketService.encodeTransferOutFileJson(transfer);
    final qrTooDense = qrPayload.length > TransferPacketService.qrSafeThresholdChars;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            16,
            20,
            20 + MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Paket Transfer: ${transfer.docNumber}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  'Tujuan: ${transfer.targetBranchName} • ${transfer.items.length} item',
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 14),
                if (!qrTooDense)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: QrImageView(
                        data: qrPayload,
                        version: QrVersions.auto,
                        size: 210,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.orange.shade300),
                    ),
                    child: const Text(
                      'Daftar item cukup banyak sehingga QR terlalu padat. '
                      'Gunakan tombol "Bagikan File .kttrf (WA)" di bawah untuk mengirim ke cabang tujuan.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  icon: const Icon(Icons.share_rounded),
                  label: const Text('Bagikan File .kttrf (WhatsApp / Dokumen)'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primaryGreen,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    try {
                      final file = await TransferPacketService.writeTempPacketFile(
                        fileName: '${transfer.docNumber}.kttrf',
                        content: fileJson,
                      );
                      await SharePlus.instance.share(
                        ShareParams(
                          files: [XFile(file.path)],
                          subject: 'Transfer Stok ${transfer.docNumber}',
                          text:
                              'Paket Kirim Stok ${transfer.docNumber} dari ${transfer.sourceBranchName} '
                              'ke ${transfer.targetBranchName} (${transfer.items.length} barang). '
                              'Buka file ini melalui menu Kirim / Terima -> Terima Cabang di aplikasi KasirToko.',
                        ),
                      );
                    } catch (e) {
                      _showSnack('Gagal membagikan file: $e', isError: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.print_rounded, size: 18),
                  label: const Text('Cetak Dokumen Pengiriman'),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _printStockTransfer(transfer, qrPacketData: qrPayload);
                  },
                ),
                TextButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text(
                    'Opsi Cadangan: Salin Kode Teks Paket',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: qrPayload));
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    _showSnack('Kode paket teks cadangan berhasil disalin.');
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showAckPacketSheet(
    StockTransferModel receiveTransfer, {
    required String sourceDocNumber,
  }) async {
    final ackPayload = TransferPacketService.encodeTransferAckPacket(
      receiveTransfer,
      sourceDocNumber: sourceDocNumber,
    );
    final ackJson = TransferPacketService.encodeTransferAckFileJson(
      receiveTransfer,
      sourceDocNumber: sourceDocNumber,
    );
    final qrTooDense = ackPayload.length > TransferPacketService.qrSafeThresholdChars;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            16,
            20,
            20 + MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.verified_rounded, color: Colors.green.shade700),
                    const SizedBox(width: 6),
                    const Flexible(
                      child: Text(
                        'Bukti Penerimaan (ACK) Siap Dikirim',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${receiveTransfer.docNumber} • Status: ${TransferStatuses.label(receiveTransfer.status)}',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                ),
                const SizedBox(height: 12),
                if (!qrTooDense)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: QrImageView(
                        data: ackPayload,
                        version: QrVersions.auto,
                        size: 200,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  icon: const Icon(Icons.send_rounded),
                  label: const Text('Bagikan Bukti Terima .ktack ke Pengirim'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    try {
                      final file = await TransferPacketService.writeTempPacketFile(
                        fileName: '${receiveTransfer.docNumber}.ktack',
                        content: ackJson,
                      );
                      await SharePlus.instance.share(
                        ShareParams(
                          files: [XFile(file.path)],
                          subject: 'Bukti Terima ${receiveTransfer.docNumber}',
                          text:
                              'Bukti terima barang ${receiveTransfer.docNumber} oleh ${receiveTransfer.receivedByName} '
                              '(${receiveTransfer.targetBranchName}). Buka di menu Kirim Cabang -> Terima ACK.',
                        ),
                      );
                    } catch (e) {
                      _showSnack('Gagal membagikan file ACK: $e', isError: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.print_rounded, size: 18),
                  label: const Text('Cetak Bukti Terima'),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _printStockTransfer(receiveTransfer, qrPacketData: ackPayload);
                  },
                ),
                TextButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  label: const Text(
                    'Opsi Cadangan: Salin Kode Teks Bukti',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: ackPayload));
                    if (!ctx.mounted) return;
                    Navigator.pop(ctx);
                    _showSnack('Kode bukti terima cadangan disalin.');
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _handleImportAck(StockTransferModel outTransfer) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Terima Konfirmasi (ACK) - ${outTransfer.docNumber}',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.qr_code_scanner_rounded, color: AppTheme.accentIndigo),
                title: const Text('Scan QR Bukti Terima'),
                subtitle: const Text('Arahkan kamera ke layar HP toko penerima'),
                onTap: () => Navigator.pop(ctx, 'scan'),
              ),
              ListTile(
                leading: const Icon(Icons.folder_open_rounded, color: Colors.teal),
                title: const Text('Pilih File .ktack dari WhatsApp'),
                subtitle: const Text('Buka file bukti penerimaan yang dikirim toko tujuan'),
                onTap: () => Navigator.pop(ctx, 'file'),
              ),
              Theme(
                data: Theme.of(ctx).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12),
                  title: const Text(
                    'Opsi Cadangan',
                    style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
                  ),
                  children: [
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.content_paste_go_rounded, size: 19),
                      title: const Text('Tempel Kode Teks Manual (KTACK1)'),
                      onTap: () => Navigator.pop(ctx, 'paste'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;

    String? raw;
    try {
      if (choice == 'scan') {
        raw = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder: (_) => const BarcodeScannerScreen(
              title: 'Scan QR Bukti Terima (ACK)',
              helperText: 'Arahkan ke QR KTACK1 dari toko penerima',
            ),
          ),
        );
      } else if (choice == 'file') {
        final picked = await FilePicker.pickFile(type: FileType.any);
        if (picked?.path != null) {
          raw = await TransferPacketService.readPacketFile(picked!.path!);
        }
      } else if (choice == 'paste') {
        final ctrl = TextEditingController();
        raw = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Tempel Kode KTACK1'),
            content: TextField(
              controller: ctrl,
              maxLines: 4,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
                child: const Text('Verifikasi'),
              ),
            ],
          ),
        );
        ctrl.dispose();
      }

      if (raw == null || raw.trim().isEmpty || !mounted) return;
      final ack = TransferPacketService.decodeAndVerifyTransferAckPacket(raw);
      if (ack.transferUuid != outTransfer.transferUuid) {
        await _showErrorDialog(
          'UUID ACK tidak cocok dengan dokumen ${outTransfer.docNumber}. '
          'Pastikan membuka bukti terima milik pengiriman yang tepat.',
        );
        return;
      }

      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Terapkan Bukti Terima Cabang?'),
          content: AppBreakpoints.scrollableDialogContent(
            ctx,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cabang Penerima: ${ack.receivingBranchName}'),
                Text('Penerima: ${ack.receivedByName}'),
                Text('Status: ${TransferStatuses.label(ack.status)}'),
                if (ack.discrepancyNote.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Catatan Selisih: ${ack.discrepancyNote}',
                    style: TextStyle(color: Colors.red.shade700),
                  ),
                ],
                const Divider(),
                for (final item in ack.items)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      '• ${item.productName}: Kirim ${_fmtQty(item.qtySent)}, '
                      'Bagus ${_fmtQty(item.qtyReceivedGood)}, '
                      'Rusak ${_fmtQty(item.qtyDamaged)}, '
                      'Hilang ${_fmtQty(item.qtyMissing)} ${item.unitName}',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Terapkan ACK'),
            ),
          ],
        ),
      );

      if (confirmed == true && mounted) {
        final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
        await DatabaseHelper.instance.applyTransferAckPacket(
          ack,
          userId: user?.id ?? 1,
          userName: user?.name ?? 'Admin',
          userRole: user?.role ?? 'admin',
        );
        _showSnack('Konfirmasi penerimaan cabang berhasil diterapkan.');
        await _loadAll();
      }
    } catch (e) {
      await _showErrorDialog(e.toString().replaceFirst('FormatException: ', ''));
    }
  }

  Future<void> _voidTransfer(StockTransferModel transfer) async {
    final reason = await _promptVoidReason(
      'Batalkan (Void) ${transfer.docNumber}?',
      'Stok yang sudah berkurang/bertambah dari dokumen ini akan dikembalikan otomatis dan dicatat ke Kartu Stok & Audit Log.',
    );
    if (reason == null || !mounted) return;
    try {
      final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
      await DatabaseHelper.instance.voidStockTransfer(
        transfer.id!,
        userId: user?.id ?? 1,
        userName: user?.name ?? 'Admin',
        userRole: user?.role ?? 'admin',
        reason: reason,
      );
      await _tryReadProvider<ProductProvider>(context)?.loadProducts();
      _showSnack('${transfer.docNumber} dibatalkan & stok dikembalikan.');
      await _loadAll();
    } catch (e) {
      await _showErrorDialog(e.toString());
    }
  }

  Future<void> _printStockTransfer(
    StockTransferModel transfer, {
    String? qrPacketData,
  }) async {
    final settings = _tryReadProvider<SettingsProvider>(context);
    final printerProv = _tryReadProvider<PrinterProvider>(context);
    final printer = printerProv?.getPreferredPrinterFor(PrinterCategory.dotMatrix) ??
        printerProv?.defaultPrinter;
    try {
      final res = await PrinterManager.printStockTransfer(
        printer: printer,
        transfer: transfer,
        storeName: settings?.storeName ?? 'TOKO',
        storeAddress: settings?.storeAddress ?? '',
        storePhone: settings?.storePhone ?? '',
        qrPacketData: qrPacketData,
        logoPath: settings?.logoPath,
      );
      if (mounted) {
        _showSnack(res.message, isError: !res.success);
      }
    } catch (e) {
      _showSnack('Gagal mencetak dokumen: $e', isError: true);
    }
  }

  Future<void> _handleScanPosReceiptForSuratJalan() async {
    final scanned = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(
          title: 'Scan Barcode / QR Nota POS',
          helperText: 'Arahkan ke barcode TRX|INV-... pada struk penjualan kasir',
        ),
      ),
    );
    if (scanned == null || scanned.trim().isEmpty || !mounted) return;
    final invoice = TransferPacketService.parsePosReceiptBarcode(scanned);
    if (invoice.isEmpty) {
      _showSnack('Barcode nota POS tidak terbaca.', isError: true);
      return;
    }

    final trx = await DatabaseHelper.instance.getTransactionByInvoice(invoice);
    if (!mounted) return;
    if (trx == null) {
      _showSnack('Nota "$invoice" tidak ditemukan di database transaksi.', isError: true);
      return;
    }
    if (trx.status == 'voided' || trx.status == 'void') {
      await _showErrorDialog(
        'Nota ${trx.invoiceNumber} berstatus VOID / dibatalkan, tidak dapat dibuatkan Surat Jalan.',
      );
      return;
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WarehouseDocFormScreen(
          initialTransaction: trx,
          onSaved: _loadAll,
        ),
      ),
    );
  }

  Future<void> _handlePickRecentPosTransaction() async {
    final trxs = await DatabaseHelper.instance.getRecentTransactions(limit: 40);
    if (!mounted) return;
    final validTrxs =
        trxs.where((t) => t.status != 'voided' && t.status != 'void').toList();

    final selected = await showDialog<TransactionModel>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pilih Nota Penjualan POS'),
        content: SizedBox(
          width: AppBreakpoints.boundedDialogWidth(ctx, maxWidth: 480),
          height: 360,
          child: validTrxs.isEmpty
              ? const Center(child: Text('Belum ada transaksi penjualan aktif.'))
              : ListView.separated(
                  itemCount: validTrxs.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final t = validTrxs[idx];
                    return ListTile(
                      dense: true,
                      title: Text(
                        t.invoiceNumber,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        '${t.customerName} • ${DateHelper.formatFull(t.date)} • ${CurrencyHelper.format(t.grandTotal)}',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.pop(ctx, t),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Tutup')),
        ],
      ),
    );
    if (selected == null || !mounted) return;
    final full = await DatabaseHelper.instance.getTransactionByInvoice(selected.invoiceNumber);
    if (!mounted || full == null) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => WarehouseDocFormScreen(
          initialTransaction: full,
          onSaved: _loadAll,
        ),
      ),
    );
  }

  Future<void> _printSuratJalan(WarehouseDocModel doc) async {
    final settings = _tryReadProvider<SettingsProvider>(context);
    final printerProv = _tryReadProvider<PrinterProvider>(context);
    final printer = printerProv?.getPreferredPrinterFor(PrinterCategory.dotMatrix) ??
        printerProv?.defaultPrinter;
    try {
      final res = await PrinterManager.printWarehouseDoc(
        printer: printer,
        doc: doc,
        storeName: settings?.storeName ?? 'TOKO',
        storeAddress: settings?.storeAddress ?? '',
        storePhone: settings?.storePhone ?? '',
        logoPath: settings?.logoPath,
      );
      if (mounted) _showSnack(res.message, isError: !res.success);
    } catch (e) {
      _showSnack('Gagal mencetak surat jalan: $e', isError: true);
    }
  }

  Widget _buildPermissionRequiredState(String featureName) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline_rounded, size: 48, color: Colors.orange.shade700),
                const SizedBox(height: 12),
                Text(
                  'Akses Terbatas ($featureName)',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  'Menu mutasi stok antar cabang dan pemakaian internal hanya tersedia '
                  'untuk Admin, Supervisor, Owner, Gudang, atau Pengiriman. '
                  'Gunakan tab "Surat Jalan Nota" untuk surat pengantaran pesanan pelanggan.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final canManageStock = auth.hasPermission(AppPermissions.manageStock);
    final canAccessPos = auth.hasPermission(AppPermissions.accessPos);
    final canViewCost = auth.hasPermission(AppPermissions.viewCostPrice);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kirim / Terima & Surat Jalan'),
        backgroundColor: AppTheme.primaryGreen,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            tooltip: 'Muat Ulang',
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          indicatorColor: Colors.amberAccent,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const [
            Tab(icon: Icon(Icons.upload_rounded, size: 18), text: 'Kirim Cabang'),
            Tab(icon: Icon(Icons.download_rounded, size: 18), text: 'Terima Cabang'),
            Tab(icon: Icon(Icons.local_shipping_rounded, size: 18), text: 'Surat Jalan Nota'),
            Tab(icon: Icon(Icons.inventory_2_outlined, size: 18), text: 'Pakai Internal'),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabController,
              children: [
                canManageStock
                    ? _buildTransferOutTab(canViewCost: canViewCost)
                    : _buildPermissionRequiredState('Kirim Cabang'),
                canManageStock
                    ? _buildTransferInTab(canViewCost: canViewCost)
                    : _buildPermissionRequiredState('Terima Cabang'),
                (canAccessPos || canManageStock)
                    ? _buildSuratJalanTab(canManageStock: canManageStock)
                    : _buildPermissionRequiredState('Surat Jalan Nota'),
                canManageStock
                    ? _buildInternalUsageTab(canViewCost: canViewCost)
                    : _buildPermissionRequiredState('Pemakaian Internal'),
              ],
            ),
    );
  }

  Widget _buildTransferOutTab({required bool canViewCost}) {
    final filtered = _transferOutList.where((t) {
      if (_transferOutStatusFilter == 'semua') return true;
      return t.status == _transferOutStatusFilter;
    }).toList();

    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.teal.shade50,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.teal.shade200),
            ),
            child: Row(
              children: [
                Icon(Icons.sync_alt_rounded, color: Colors.teal.shade800),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Mengirim stok toko langsung ke cabang lain. Stok berkurang otomatis saat dikirim, '
                    'lalu bagikan QR atau file .kttrf via WhatsApp.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.add_box_rounded),
                label: const Text('Kirim Barang ke Cabang'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryGreen,
                  foregroundColor: Colors.white,
                ),
                onPressed: () async {
                  final created = await Navigator.push<StockTransferModel>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => _BranchTransferOutFormScreen(onSaved: _loadAll),
                    ),
                  );
                  if (created != null && mounted) {
                    await _showTransferPacketSheet(created);
                  }
                },
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.store_mall_directory_outlined),
                label: const Text('Kontak Cabang'),
                onPressed: () => showDialog(
                  context: context,
                  builder: (_) => const _BranchContactsDialog(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final entry in const [
                  ('semua', 'Semua'),
                  (TransferStatuses.sent, 'Dikirim'),
                  (TransferStatuses.received, 'Diterima'),
                  (TransferStatuses.partialReceived, 'Selisih'),
                  (TransferStatuses.cancelled, 'Dibatalkan'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(entry.$2),
                      selected: _transferOutStatusFilter == entry.$1,
                      onSelected: (_) => setState(() => _transferOutStatusFilter = entry.$1),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (filtered.isEmpty)
            _emptyPlaceholder(
              Icons.local_shipping_outlined,
              'Belum ada pengiriman transfer stok ke cabang lain.',
            )
          else
            for (final t in filtered) _buildTransferCard(t, isOut: true, canViewCost: canViewCost),
        ],
      ),
    );
  }

  Widget _buildTransferInTab({required bool canViewCost}) {
    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Card(
            elevation: 1,
            color: Colors.indigo.shade50,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: Colors.indigo.shade200),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.qr_code_2_rounded, color: Colors.indigo.shade800),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Terima Kiriman Barang dari Cabang Lain',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Opsi Lanjutan',
                        icon: const Icon(Icons.more_vert_rounded),
                        onSelected: (val) {
                          if (val == 'paste') _handlePasteTransferOutCode();
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'paste',
                            child: Row(
                              children: [
                                Icon(Icons.content_paste_go_rounded, size: 18),
                                SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    'Opsi Cadangan: Tempel Kode Teks',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Scan QR Code dari HP pengirim atau pilih file .kttrf yang dikirim lewat WhatsApp. '
                    'Stok, barang baru, dan HPP akan disinkronkan saat konfirmasi.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ElevatedButton.icon(
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: const Text('Scan QR Paket'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.indigo.shade700,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _handleScanTransferOutQr,
                      ),
                      ElevatedButton.icon(
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('Pilih File .kttrf (WA)'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.teal.shade700,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _handlePickTransferOutFile,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Riwayat Penerimaan Cabang',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          if (_transferInList.isEmpty)
            _emptyPlaceholder(
              Icons.inventory_outlined,
              'Belum ada riwayat penerimaan transfer dari cabang lain.',
            )
          else
            for (final t in _transferInList)
              _buildTransferCard(t, isOut: false, canViewCost: canViewCost),
        ],
      ),
    );
  }

  Widget _buildTransferCard(
    StockTransferModel t, {
    required bool isOut,
    required bool canViewCost,
  }) {
    final badgeColor = _transferStatusColor(t.status);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppBreakpoints.spaceBetweenRow(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.docNumber,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                  ),
                  Text(
                    DateHelper.formatFull(t.createdAt),
                    style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  TransferStatuses.label(t.status),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: badgeColor,
                  ),
                ),
              ),
            ),
            const Divider(height: 14),
            Text(
              isOut
                  ? 'Tujuan: ${t.targetBranchName}'
                  : (t.transferType == TransferTypes.internalOut
                      ? 'Pemakai / PIC: ${t.driverName}'
                      : 'Dari Cabang: ${t.sourceBranchName}'),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
            ),
            if (t.driverName.isNotEmpty && t.transferType != TransferTypes.internalOut)
              Text(
                'Pembawa: ${t.driverName}${t.vehicleNumber.isNotEmpty ? ' (${t.vehicleNumber})' : ''}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            const SizedBox(height: 6),
            for (final item in t.items.take(4))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 1.5),
                child: Text(
                  isOut || t.transferType == TransferTypes.internalOut
                      ? '• ${item.productName}: ${_fmtQty(item.qtySent)} ${item.unitName}'
                          '${t.ackApplied ? ' (Bagus: ${_fmtQty(item.qtyReceivedGood)}, Rsk: ${_fmtQty(item.qtyDamaged)}, Hlg: ${_fmtQty(item.qtyMissing)})' : ''}'
                      : '• ${item.productName}: Bagus ${_fmtQty(item.qtyReceivedGood)} / Kirim ${_fmtQty(item.qtySent)} ${item.unitName}'
                          '${item.qtyDamaged > 0 || item.qtyMissing > 0 ? ' [Rsk ${_fmtQty(item.qtyDamaged)}, Hlg ${_fmtQty(item.qtyMissing)}]' : ''}',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            if (t.items.length > 4)
              Text(
                '... dan ${t.items.length - 4} barang lainnya',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            if (canViewCost && t.totalCostValue > 0) ...[
              const SizedBox(height: 4),
              Text(
                'Nilai HPP: ${CurrencyHelper.format(t.totalCostValue)}',
                style: TextStyle(fontSize: 12, color: Colors.teal.shade800, fontWeight: FontWeight.w600),
              ),
            ],
            if (t.isVoided && t.voidReason.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Alasan Void (${t.voidedByName}): ${t.voidReason}',
                  style: TextStyle(fontSize: 12, color: Colors.red.shade700),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (isOut && !t.isVoided)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.qr_code_rounded, size: 16),
                    label: const Text('QR & File'),
                    onPressed: () => _showTransferPacketSheet(t),
                  ),
                if (isOut && !t.isVoided && !t.ackApplied)
                  ElevatedButton.icon(
                    icon: const Icon(Icons.verified_outlined, size: 16),
                    label: const Text('Terima ACK'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => _handleImportAck(t),
                  ),
                if (!isOut && t.transferType == TransferTypes.transferIn && !t.isVoided)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.qr_code_rounded, size: 16),
                    label: const Text('Bukti Terima ACK'),
                    onPressed: () => _showAckPacketSheet(
                      t,
                      sourceDocNumber: t.docNumber,
                    ),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.print_rounded, size: 16),
                  label: const Text('Cetak'),
                  onPressed: () => _printStockTransfer(
                    t,
                    qrPacketData: isOut && !t.isVoided
                        ? TransferPacketService.encodeTransferOutPacket(t)
                        : null,
                  ),
                ),
                if (!t.isVoided && !(isOut && t.ackApplied))
                  TextButton.icon(
                    icon: Icon(Icons.cancel_outlined, size: 16, color: Colors.red.shade700),
                    label: Text('Void', style: TextStyle(color: Colors.red.shade700)),
                    onPressed: () => _voidTransfer(t),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuratJalanTab({required bool canManageStock}) {
    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.deepPurple.shade50,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.deepPurple.shade200),
            ),
            child: Row(
              children: [
                Icon(Icons.local_shipping_rounded, color: Colors.deepPurple.shade700),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Surat Jalan pengantaran pelanggan dari Nota Penjualan POS. '
                    'Tidak memotong stok lagi (stok sudah berkurang di Kasir saat transaksi).',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                icon: const Icon(Icons.qr_code_scanner_rounded),
                label: const Text('Scan Barcode Nota POS'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                ),
                onPressed: _handleScanPosReceiptForSuratJalan,
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.receipt_long_rounded),
                label: const Text('Pilih Nota POS'),
                onPressed: _handlePickRecentPosTransaction,
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.add_rounded),
                label: const Text('Buat Manual'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => WarehouseDocFormScreen(onSaved: _loadAll),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_suratJalanList.isEmpty)
            _emptyPlaceholder(
              Icons.description_outlined,
              'Belum ada Surat Jalan pengiriman nota.',
            )
          else
            for (final doc in _suratJalanList) _buildSuratJalanCard(doc, canManageStock),
        ],
      ),
    );
  }

  Widget _buildSuratJalanCard(WarehouseDocModel doc, bool canManageStock) {
    final isLegacyPickup = doc.docType == 'surat_ambil_barang' || doc.docType == 'ambil_gudang';
    final badgeColor = _sjStatusColor(doc.status);
    final items = doc.parsedItems;
    final auth = _tryReadProvider<AuthProvider>(context);
    final user = auth?.currentUser;

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppBreakpoints.spaceBetweenRow(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    doc.docNumber,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                  ),
                  Text(
                    '${doc.docTitle} • ${DateHelper.formatFull(doc.date)}',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  doc.status.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: badgeColor,
                  ),
                ),
              ),
            ),
            if (isLegacyPickup || doc.invoiceNumber.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (doc.invoiceNumber.isNotEmpty)
                    Chip(
                      label: Text('Nota: ${doc.invoiceNumber}'),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: Colors.blue.shade50,
                    ),
                  if (isLegacyPickup)
                    Chip(
                      label: const Text('Arsip Legacy (Non-Mutasi Stok)'),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: Colors.grey.shade200,
                    ),
                ],
              ),
            ],
            const Divider(height: 12),
            Text(
              'Penerima: ${doc.recipientName}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
            ),
            if (doc.recipientAddress.isNotEmpty)
              Text(doc.recipientAddress, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            if (doc.driverOrPickerName.isNotEmpty || doc.vehicleNumber.isNotEmpty)
              Text(
                'Pengantar: ${doc.driverOrPickerName}'
                '${doc.vehicleNumber.isNotEmpty ? ' (${doc.vehicleNumber})' : ''}',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
              ),
            const SizedBox(height: 6),
            for (final it in items.take(4))
              Text(
                '• ${it.name} (${_fmtQty(it.qty)} ${it.unit})',
                style: const TextStyle(fontSize: 12.5),
              ),
            if (items.length > 4)
              Text(
                '... dan ${items.length - 4} item lain',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
            if (doc.isVoided && doc.cancelReason.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Dibatalkan (${doc.cancelledByName}): ${doc.cancelReason}',
                  style: TextStyle(fontSize: 12, color: Colors.red.shade700),
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (!doc.isLocked && doc.status == 'draft')
                  OutlinedButton.icon(
                    icon: const Icon(Icons.local_shipping_outlined, size: 16),
                    label: const Text('Tandai Dikirim'),
                    onPressed: () async {
                      await DatabaseHelper.instance.updateWarehouseDocStatus(
                        doc.id!,
                        'dikirim',
                        userId: user?.id,
                        userName: user?.name,
                        userRole: user?.role ?? 'kasir',
                      );
                      await _loadAll();
                    },
                  ),
                if (!doc.isLocked && (doc.status == 'draft' || doc.status == 'dikirim'))
                  ElevatedButton.icon(
                    icon: const Icon(Icons.check_circle_outline, size: 16),
                    label: const Text('Selesai'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green.shade700,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () async {
                      await DatabaseHelper.instance.updateWarehouseDocStatus(
                        doc.id!,
                        'selesai',
                        userId: user?.id,
                        userName: user?.name,
                        userRole: user?.role ?? 'kasir',
                      );
                      await _loadAll();
                    },
                  ),
                if (!doc.isLocked && !isLegacyPickup)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Edit'),
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => WarehouseDocFormScreen(
                          docToEdit: doc,
                          onSaved: _loadAll,
                        ),
                      ),
                    ),
                  ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.print_rounded, size: 16),
                  label: const Text('Cetak'),
                  onPressed: () => _printSuratJalan(doc),
                ),
                if (!doc.isVoided && (canManageStock || auth?.hasPermission(AppPermissions.voidTransaction) == true))
                  TextButton.icon(
                    icon: Icon(Icons.cancel_outlined, size: 16, color: Colors.red.shade700),
                    label: Text('Void', style: TextStyle(color: Colors.red.shade700)),
                    onPressed: () async {
                      final reason = await _promptVoidReason(
                        'Batalkan ${doc.docNumber}?',
                        'Surat jalan akan ditandai dibatalkan. Stok produk tidak berubah.',
                      );
                      if (reason == null || !mounted) return;
                      await DatabaseHelper.instance.voidWarehouseDoc(
                        doc.id!,
                        userId: user?.id ?? 1,
                        userName: user?.name ?? 'Admin',
                        userRole: user?.role ?? 'admin',
                        reason: reason,
                      );
                      await _loadAll();
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInternalUsageTab({required bool canViewCost}) {
    return RefreshIndicator(
      onRefresh: _loadAll,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.amber.shade300),
            ),
            child: Row(
              children: [
                Icon(Icons.inventory_2_outlined, color: Colors.amber.shade900),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Catat barang toko yang dipakai untuk operasional, sampel display, atau konsumsi internal. '
                    'Stok berkurang resmi di Kartu Stok.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.remove_circle_outline),
              label: const Text('Catat Pemakaian Internal'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber.shade800,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => _InternalUsageFormScreen(onSaved: _loadAll),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          if (_internalOutList.isEmpty)
            _emptyPlaceholder(
              Icons.inventory_2_outlined,
              'Belum ada catatan pemakaian barang internal.',
            )
          else
            for (final t in _internalOutList)
              _buildTransferCard(t, isOut: false, canViewCost: canViewCost),
        ],
      ),
    );
  }

  Widget _emptyPlaceholder(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: Colors.grey.shade400),
          const SizedBox(height: 10),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey.shade600, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _BranchTransferOutFormScreen extends StatefulWidget {
  final Future<void> Function() onSaved;

  const _BranchTransferOutFormScreen({required this.onSaved});

  @override
  State<_BranchTransferOutFormScreen> createState() => _BranchTransferOutFormScreenState();
}

class _BranchTransferOutFormScreenState extends State<_BranchTransferOutFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _branchNameCtrl = TextEditingController();
  final _branchPhoneCtrl = TextEditingController();
  final _branchAddressCtrl = TextEditingController();
  final _driverCtrl = TextEditingController();
  final _vehicleCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  List<StoreBranchModel> _savedBranches = [];
  List<ProductModel> _products = [];
  final List<StockTransferItemModel> _items = [];
  bool _saveBranchContact = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _loadRefs();
  }

  @override
  void dispose() {
    _branchNameCtrl.dispose();
    _branchPhoneCtrl.dispose();
    _branchAddressCtrl.dispose();
    _driverCtrl.dispose();
    _vehicleCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadRefs() async {
    final branches = await DatabaseHelper.instance.getStoreBranches();
    final products = await DatabaseHelper.instance.getProducts();
    if (!mounted) return;
    setState(() {
      _savedBranches = branches;
      _products = products.where((p) => p.managesStock).toList();
    });
  }

  double _alreadyUsedBaseQty(int productId, {int? ignoreIndex}) {
    var sum = 0.0;
    for (var i = 0; i < _items.length; i++) {
      if (i == ignoreIndex) continue;
      if (_items[i].productId == productId) {
        sum += _items[i].baseQtySent;
      }
    }
    return sum;
  }

  Future<void> _pickAndAddProduct() async {
    final searchCtrl = TextEditingController();
    final picked = await showDialog<ProductModel>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final q = searchCtrl.text.trim().toLowerCase();
          final filtered = _products.where((p) {
            if (p.stock <= 0) return false;
            if (q.isEmpty) return true;
            return p.name.toLowerCase().contains(q) ||
                p.code.toLowerCase().contains(q) ||
                p.barcode.toLowerCase().contains(q);
          }).toList();

          return AlertDialog(
            title: const Text('Pilih Barang untuk Dikirim'),
            content: SizedBox(
              width: AppBreakpoints.boundedDialogWidth(ctx, maxWidth: 460),
              height: 360,
              child: Column(
                children: [
                  TextField(
                    controller: searchCtrl,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Cari nama, SKU, atau barcode...',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setDlgState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(child: Text('Tidak ada produk berstok ditemukan.'))
                        : ListView.separated(
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, idx) {
                              final p = filtered[idx];
                              final remaining =
                                  (p.stock - _alreadyUsedBaseQty(p.id!)).clamp(0.0, p.stock);
                              return ListTile(
                                dense: true,
                                title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text(
                                  'SKU: ${p.code} • Sisa tersedia: ${_fmtQty(remaining)} ${p.baseUnit}',
                                ),
                                enabled: remaining > 0.0001,
                                onTap: () => Navigator.pop(ctx, p),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
            ],
          );
        },
      ),
    );
    searchCtrl.dispose();
    if (picked == null || !mounted) return;

    final remainingBase = (picked.stock - _alreadyUsedBaseQty(picked.id!)).clamp(0.0, picked.stock);
    if (remainingBase <= 0.0001) return;

    final unitOptions = <({String unitName, double factor})>[
      (unitName: picked.baseUnit, factor: 1.0),
      for (final u in picked.units)
        if (u.unitName.toLowerCase() != picked.baseUnit.toLowerCase() && u.conversionFactor > 0)
          (unitName: u.unitName, factor: u.conversionFactor),
    ];

    var selectedUnit = unitOptions.first;
    var qty = 1.0.clamp(0.1, remainingBase);

    final added = await showDialog<StockTransferItemModel>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final maxInUnit = remainingBase / selectedUnit.factor;
          if (qty > maxInUnit) qty = maxInUnit;
          return AlertDialog(
            title: Text(picked.name),
            content: AppBreakpoints.scrollableDialogContent(
              ctx,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Stok tersedia: ${_fmtQty(remainingBase)} ${picked.baseUnit}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 10),
                  if (unitOptions.length > 1)
                    DropdownButtonFormField<String>(
                      initialValue: selectedUnit.unitName,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Satuan Pengiriman',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        for (final u in unitOptions)
                          DropdownMenuItem(
                            value: u.unitName,
                            child: Text('${u.unitName} (1 = ${_fmtQty(u.factor)} ${picked.baseUnit})'),
                          ),
                      ],
                      onChanged: (val) {
                        if (val == null) return;
                        setDlgState(() {
                          selectedUnit = unitOptions.firstWhere((e) => e.unitName == val);
                          final newMax = remainingBase / selectedUnit.factor;
                          qty = (1.0).clamp(0.01, newMax);
                        });
                      },
                    ),
                  const SizedBox(height: 12),
                  const Text('Jumlah Kirim', style: TextStyle(fontSize: 13)),
                  const SizedBox(height: 6),
                  QuantityStepper(
                    value: qty,
                    minValue: 0.1,
                    maxValue: maxInUnit,
                    allowDecimal: true,
                    unitLabel: selectedUnit.unitName,
                    onChanged: (v) => setDlgState(() => qty = v),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Total stok berkurang: ${_fmtQty(qty * selectedUnit.factor)} ${picked.baseUnit}',
                    style: TextStyle(fontSize: 12, color: Colors.teal.shade800),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
              ElevatedButton(
                onPressed: maxInUnit < 0.0001
                    ? null
                    : () => Navigator.pop(
                          ctx,
                          StockTransferItemModel(
                            productId: picked.id,
                            productSku: picked.code,
                            productBarcode: picked.barcode,
                            productName: picked.name,
                            category: picked.category,
                            unitName: selectedUnit.unitName,
                            conversionFactor: selectedUnit.factor,
                            qtySent: qty,
                            costPrice: picked.costPrice,
                            sellingPrice: picked.sellingPrice,
                            baseUnit: picked.baseUnit,
                          ),
                        ),
                child: const Text('Tambahkan'),
              ),
            ],
          );
        },
      ),
    );

    if (added != null && mounted) {
      setState(() => _items.add(added));
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tambahkan minimal 1 barang untuk dikirim.')),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
      final prodProv = _tryReadProvider<ProductProvider>(context);
      final created = await DatabaseHelper.instance.sendBranchTransfer(
        targetBranchName: _branchNameCtrl.text.trim(),
        targetBranchPhone: _branchPhoneCtrl.text.trim(),
        targetBranchAddress: _branchAddressCtrl.text.trim(),
        driverName: _driverCtrl.text.trim(),
        vehicleNumber: _vehicleCtrl.text.trim(),
        note: _noteCtrl.text.trim(),
        items: _items,
        userId: user?.id ?? 1,
        userName: user?.name ?? 'Admin',
        userRole: user?.role ?? 'admin',
        saveBranchContact: _saveBranchContact,
      );
      await prodProv?.loadProducts();
      await widget.onSaved();
      if (mounted) Navigator.pop(context, created);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal mengirim transfer: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kirim Barang ke Cabang'),
        backgroundColor: AppTheme.primaryGreen,
        foregroundColor: Colors.white,
      ),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_savedBranches.isNotEmpty) ...[
                DropdownButtonFormField<int>(
                  initialValue: null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Pilih dari Kontak Cabang Tersimpan',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final b in _savedBranches)
                      DropdownMenuItem(value: b.id, child: Text(b.branchName)),
                  ],
                  onChanged: (id) {
                    final branch = _savedBranches.where((b) => b.id == id).firstOrNull;
                    if (branch == null) return;
                    setState(() {
                      _branchNameCtrl.text = branch.branchName;
                      _branchPhoneCtrl.text = branch.phone;
                      _branchAddressCtrl.text = branch.address;
                    });
                  },
                ),
                const SizedBox(height: 10),
              ],
              AppBreakpoints.buildResponsivePair(
                first: TextFormField(
                  controller: _branchNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nama Toko / Cabang Tujuan *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Wajib diisi' : null,
                ),
                second: TextFormField(
                  controller: _branchPhoneCtrl,
                  decoration: const InputDecoration(
                    labelText: 'No. HP / WhatsApp Cabang',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.phone,
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _branchAddressCtrl,
                decoration: const InputDecoration(
                  labelText: 'Alamat Cabang Tujuan',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              AppBreakpoints.buildResponsivePair(
                first: TextFormField(
                  controller: _driverCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nama Kurir / Pembawa',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                second: TextFormField(
                  controller: _vehicleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'No. Plat / Ekspedisi',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _saveBranchContact,
                onChanged: (v) => setState(() => _saveBranchContact = v ?? true),
                title: const Text(
                  'Simpan tujuan ke buku kontak cabang',
                  style: TextStyle(fontSize: 13),
                ),
              ),
              TextFormField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'Catatan Pengiriman',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text(
                    'Daftar Barang Dikirim',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Tambah Barang'),
                    onPressed: _pickAndAddProduct,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_items.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.grey.shade300),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Belum ada barang dipilih.',
                    textAlign: TextAlign.center,
                  ),
                )
              else
                for (var i = 0; i < _items.length; i++) _buildItemCard(i),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                icon: _isSaving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : const Icon(Icons.send_rounded),
                label: Text(_isSaving ? 'Memproses...' : 'Kirim & Kurangi Stok Toko'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _isSaving ? null : _submit,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildItemCard(int idx) {
    final item = _items[idx];
    final prod = _products.where((p) => p.id == item.productId).firstOrNull;
    final availableBase = prod != null
        ? (prod.stock - _alreadyUsedBaseQty(item.productId!, ignoreIndex: idx))
            .clamp(0.0, prod.stock)
        : 999999.0;
    final maxInUnit = availableBase / item.conversionFactor;

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.productName, style: const TextStyle(fontWeight: FontWeight.bold)),
                      Text(
                        'SKU: ${item.productSku} • 1 ${item.unitName} = ${_fmtQty(item.conversionFactor)} ${item.baseUnit}',
                        style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.delete_outline, color: Colors.red.shade600),
                  onPressed: () => setState(() => _items.removeAt(idx)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            QuantityStepper(
              value: item.qtySent,
              minValue: 0.1,
              maxValue: maxInUnit,
              allowDecimal: true,
              unitLabel: item.unitName,
              onChanged: (v) => setState(() => _items[idx] = item.copyWith(qtySent: v)),
            ),
          ],
        ),
      ),
    );
  }
}

class _BranchTransferReceiveScreen extends StatefulWidget {
  final TransferReceivePreview preview;

  const _BranchTransferReceiveScreen({required this.preview});

  @override
  State<_BranchTransferReceiveScreen> createState() => _BranchTransferReceiveScreenState();
}

class _BranchTransferReceiveScreenState extends State<_BranchTransferReceiveScreen> {
  late List<StockTransferItemModel> _editableItems;
  final _discrepancyNoteCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _editableItems = widget.preview.items
        .map((e) => e.packetItem.copyWith(
              qtyReceivedGood: e.packetItem.qtySent,
              qtyDamaged: 0.0,
              qtyMissing: 0.0,
            ))
        .toList();
    _noteCtrl.text = widget.preview.packet.note;
  }

  @override
  void dispose() {
    _discrepancyNoteCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirmReceive() async {
    setState(() => _isSaving = true);
    try {
      final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
      final received = await DatabaseHelper.instance.receiveBranchTransferFromPacket(
        packet: widget.preview.packet,
        receivedItems: _editableItems,
        userId: user?.id ?? 1,
        userName: user?.name ?? 'Admin',
        userRole: user?.role ?? 'admin',
        discrepancyNote: _discrepancyNoteCtrl.text.trim(),
        note: _noteCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, received);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal konfirmasi terima: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final packet = preview.packet;
    final canViewCost =
        _tryReadProvider<AuthProvider>(context)?.hasPermission(AppPermissions.viewCostPrice) ??
            false;

    return Scaffold(
      appBar: AppBar(
        title: Text('Konfirmasi Terima (${packet.docNumber})'),
        backgroundColor: Colors.indigo.shade700,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!preview.canConfirm)
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade300),
                ),
                child: Text(
                  preview.isOwnOutgoingTransfer
                      ? 'PERINGATAN: Paket ini dikirim oleh toko ini sendiri. Tidak dapat diterima ke stok cabang asal.'
                      : 'PERINGATAN: Paket ${packet.docNumber} sudah pernah diterima sebagai ${preview.existingReceiveDocNumber}. Tidak dapat diterima dua kali.',
                  style: TextStyle(
                    color: Colors.red.shade900,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.verified_user_rounded, color: Colors.green.shade700, size: 18),
                        const SizedBox(width: 6),
                        const Expanded(
                          child: Text(
                            'Checksum SHA-256 Terverifikasi',
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text('Asal Pengiriman: ${packet.sourceBranchName}'),
                    Text('Tanggal Kirim: ${DateHelper.formatFull(packet.sentAt)}'),
                    if (packet.driverName.isNotEmpty) Text('Pembawa: ${packet.driverName}'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (preview.newProductsCount > 0)
                          Chip(
                            backgroundColor: Colors.blue.shade50,
                            label: Text('${preview.newProductsCount} Produk Baru Auto-Dibuat'),
                          ),
                        if (preview.costUpdatesCount > 0)
                          Chip(
                            backgroundColor: Colors.amber.shade50,
                            label: Text('${preview.costUpdatesCount} Produk Auto-Update HPP'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (var i = 0; i < preview.items.length; i++)
              _buildPreviewItemCard(i, preview.items[i], canViewCost),
            const SizedBox(height: 12),
            TextField(
              controller: _discrepancyNoteCtrl,
              decoration: const InputDecoration(
                labelText: 'Catatan Selisih / Kerusakan (Opsional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              decoration: const InputDecoration(
                labelText: 'Catatan Penerimaan',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              icon: _isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.check_circle_rounded),
              label: Text(
                _isSaving ? 'Menyimpan...' : 'Konfirmasi Terima & Tambah Stok Toko',
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: (!preview.canConfirm || _isSaving) ? null : _confirmReceive,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewItemCard(
    int idx,
    TransferReceiveItemPreview info,
    bool canViewCost,
  ) {
    final editable = _editableItems[idx];
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppBreakpoints.spaceBetweenRow(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    editable.productName,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  Text(
                    'Dikirim: ${_fmtQty(editable.qtySent)} ${editable.unitName} '
                    '(1 ${editable.unitName} = ${_fmtQty(editable.conversionFactor)} ${editable.baseUnit})',
                    style: TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                ],
              ),
              Chip(
                visualDensity: VisualDensity.compact,
                backgroundColor:
                    info.willCreateProduct ? Colors.blue.shade50 : Colors.green.shade50,
                label: Text(
                  info.willCreateProduct
                      ? 'PRODUK BARU'
                      : 'COCOK (${info.matchMethod.toUpperCase()})',
                  style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold),
                ),
              ),
            ),
            if (canViewCost && info.willUpdateCostPrice) ...[
              const SizedBox(height: 4),
              Text(
                'HPP Diperbarui Otomatis: ${CurrencyHelper.format(info.currentCostPrice)} -> ${CurrencyHelper.format(info.newCostPrice)}',
                style: TextStyle(
                  fontSize: 12,
                  color: Colors.amber.shade900,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const Divider(height: 14),
            const Text('Qty Diterima Bagus (Masuk Stok Jual)', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 4),
            QuantityStepper(
              value: editable.qtyReceivedGood,
              minValue: 0,
              maxValue: editable.qtySent * 2,
              allowDecimal: true,
              unitLabel: editable.unitName,
              onChanged: (v) {
                setState(() {
                  final rem = (editable.qtySent - v - editable.qtyDamaged)
                      .clamp(0.0, editable.qtySent);
                  _editableItems[idx] = editable.copyWith(
                    qtyReceivedGood: v,
                    qtyMissing: rem,
                  );
                });
              },
            ),
            const SizedBox(height: 8),
            AppBreakpoints.buildResponsivePair(
              first: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Qty Rusak (Stok Rusak)', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  QuantityStepper(
                    value: editable.qtyDamaged,
                    minValue: 0,
                    maxValue: editable.qtySent,
                    allowDecimal: true,
                    compact: true,
                    unitLabel: editable.unitName,
                    onChanged: (v) {
                      setState(() {
                        final good = (editable.qtySent - v - editable.qtyMissing)
                            .clamp(0.0, editable.qtySent);
                        _editableItems[idx] = editable.copyWith(
                          qtyDamaged: v,
                          qtyReceivedGood: good,
                        );
                      });
                    },
                  ),
                ],
              ),
              second: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Qty Hilang / Kurang', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  QuantityStepper(
                    value: editable.qtyMissing,
                    minValue: 0,
                    maxValue: editable.qtySent,
                    allowDecimal: true,
                    compact: true,
                    unitLabel: editable.unitName,
                    onChanged: (v) {
                      setState(() {
                        final good = (editable.qtySent - v - editable.qtyDamaged)
                            .clamp(0.0, editable.qtySent);
                        _editableItems[idx] = editable.copyWith(
                          qtyMissing: v,
                          qtyReceivedGood: good,
                        );
                      });
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InternalUsageFormScreen extends StatefulWidget {
  final Future<void> Function() onSaved;

  const _InternalUsageFormScreen({required this.onSaved});

  @override
  State<_InternalUsageFormScreen> createState() => _InternalUsageFormScreenState();
}

class _InternalUsageFormScreenState extends State<_InternalUsageFormScreen> {
  final _usedByCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  List<ProductModel> _products = [];
  final List<StockTransferItemModel> _items = [];
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _usedByCtrl.text = _tryReadProvider<AuthProvider>(context)?.currentUser?.name ?? '';
    _loadProducts();
  }

  @override
  void dispose() {
    _usedByCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProducts() async {
    final products = await DatabaseHelper.instance.getProducts();
    if (!mounted) return;
    setState(() {
      _products = products.where((p) => p.managesStock && p.stock > 0).toList();
    });
  }

  Future<void> _pickProduct() async {
    final picked = await showDialog<ProductModel>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pilih Barang Pemakaian Internal'),
        content: SizedBox(
          width: AppBreakpoints.boundedDialogWidth(ctx, maxWidth: 420),
          height: 340,
          child: _products.isEmpty
              ? const Center(child: Text('Tidak ada barang berstok.'))
              : ListView.separated(
                  itemCount: _products.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final p = _products[idx];
                    return ListTile(
                      dense: true,
                      title: Text(p.name),
                      subtitle: Text('Stok: ${_fmtQty(p.stock)} ${p.baseUnit}'),
                      onTap: () => Navigator.pop(ctx, p),
                    );
                  },
                ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _items.add(
        StockTransferItemModel(
          productId: picked.id,
          productSku: picked.code,
          productBarcode: picked.barcode,
          productName: picked.name,
          category: picked.category,
          unitName: picked.baseUnit,
          conversionFactor: 1.0,
          qtySent: 1.0,
          costPrice: picked.costPrice,
          sellingPrice: picked.sellingPrice,
          baseUnit: picked.baseUnit,
        ),
      );
    });
  }

  Future<void> _submit() async {
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Pilih minimal 1 barang.')),
      );
      return;
    }
    setState(() => _isSaving = true);
    try {
      final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
      final prodProv = _tryReadProvider<ProductProvider>(context);
      await DatabaseHelper.instance.recordInternalStockUsage(
        usedByName: _usedByCtrl.text.trim(),
        note: _noteCtrl.text.trim(),
        items: _items,
        userId: user?.id ?? 1,
        userName: user?.name ?? 'Admin',
        userRole: user?.role ?? 'admin',
      );
      await prodProv?.loadProducts();
      await widget.onSaved();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal menyimpan: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Catat Pemakaian Internal'),
        backgroundColor: Colors.amber.shade800,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _usedByCtrl,
              decoration: const InputDecoration(
                labelText: 'Penanggung Jawab / Pemakai',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _noteCtrl,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'Keperluan / Keterangan',
                hintText: 'Contoh: Sampel etalase / Operasional toko',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Daftar Barang', style: TextStyle(fontWeight: FontWeight.bold)),
                ElevatedButton.icon(
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Tambah'),
                  onPressed: _pickProduct,
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (var i = 0; i < _items.length; i++)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _items[i].productName,
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.delete_outline, color: Colors.red.shade600),
                            onPressed: () => setState(() => _items.removeAt(i)),
                          ),
                        ],
                      ),
                      QuantityStepper(
                        value: _items[i].qtySent,
                        minValue: 0.1,
                        maxValue: _products.where((p) => p.id == _items[i].productId).firstOrNull?.stock ?? 99999,
                        allowDecimal: true,
                        unitLabel: _items[i].unitName,
                        onChanged: (v) => setState(() => _items[i] = _items[i].copyWith(qtySent: v)),
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              icon: const Icon(Icons.save_rounded),
              label: Text(_isSaving ? 'Menyimpan...' : 'Simpan & Kurangi Stok'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber.shade800,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: _isSaving ? null : _submit,
            ),
          ],
        ),
      ),
    );
  }
}

class _BranchContactsDialog extends StatefulWidget {
  const _BranchContactsDialog();

  @override
  State<_BranchContactsDialog> createState() => _BranchContactsDialogState();
}

class _BranchContactsDialogState extends State<_BranchContactsDialog> {
  List<StoreBranchModel> _branches = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final rows = await DatabaseHelper.instance.getStoreBranches(activeOnly: false);
    if (!mounted) return;
    setState(() {
      _branches = rows;
      _loading = false;
    });
  }

  Future<void> _addOrEdit({StoreBranchModel? existing}) async {
    final nameCtrl = TextEditingController(text: existing?.branchName ?? '');
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');
    final addrCtrl = TextEditingController(text: existing?.address ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? 'Tambah Kontak Cabang' : 'Edit Kontak Cabang'),
        content: AppBreakpoints.scrollableDialogContent(
          ctx,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Nama Toko / Cabang *',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: phoneCtrl,
                decoration: const InputDecoration(
                  labelText: 'No. HP / WA',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: addrCtrl,
                decoration: const InputDecoration(
                  labelText: 'Alamat',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Batal')),
          ElevatedButton(
            onPressed: () {
              if (nameCtrl.text.trim().isEmpty) return;
              Navigator.pop(ctx, true);
            },
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
    if (saved == true) {
      await DatabaseHelper.instance.saveStoreBranch(
        StoreBranchModel(
          id: existing?.id,
          branchName: nameCtrl.text.trim(),
          phone: phoneCtrl.text.trim(),
          address: addrCtrl.text.trim(),
        ),
      );
      await _load();
    }
    nameCtrl.dispose();
    phoneCtrl.dispose();
    addrCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Buku Kontak Toko / Cabang'),
      content: SizedBox(
        width: AppBreakpoints.boundedDialogWidth(context, maxWidth: 440),
        height: 300,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _branches.isEmpty
                ? const Center(child: Text('Belum ada kontak cabang tersimpan.'))
                : ListView.separated(
                    itemCount: _branches.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (_, idx) {
                      final b = _branches[idx];
                      return ListTile(
                        dense: true,
                        title: Text(b.branchName),
                        subtitle: Text('${b.phone} ${b.address}'.trim()),
                        trailing: Wrap(
                          spacing: 4,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              onPressed: () => _addOrEdit(existing: b),
                            ),
                            IconButton(
                              icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade600),
                              onPressed: () async {
                                await DatabaseHelper.instance.deleteStoreBranch(b.id!);
                                await _load();
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.add_rounded),
          label: const Text('Tambah Cabang'),
          onPressed: () => _addOrEdit(),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Tutup'),
        ),
      ],
    );
  }
}

class WarehouseDocFormScreen extends StatefulWidget {
  final WarehouseDocModel? docToEdit;
  final TransactionModel? initialTransaction;
  final VoidCallback onSaved;

  const WarehouseDocFormScreen({
    super.key,
    this.docToEdit,
    this.initialTransaction,
    required this.onSaved,
  });

  @override
  State<WarehouseDocFormScreen> createState() => _WarehouseDocFormScreenState();
}

class _WarehouseDocFormScreenState extends State<WarehouseDocFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _docNumCtrl = TextEditingController();
  final _recipientCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _driverCtrl = TextEditingController();
  final _vehicleCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  late String _docType;
  late String _status;
  int? _transactionId;
  String _invoiceNumber = '';
  List<WarehouseDocItem> _items = [];
  List<ProductModel> _products = [];
  List<CustomerModel> _customers = [];
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final edit = widget.docToEdit;
    final trx = widget.initialTransaction;
    if (edit != null) {
      _docType = edit.docType;
      _status = edit.status;
      _transactionId = edit.transactionId;
      _invoiceNumber = edit.invoiceNumber;
      _docNumCtrl.text = edit.docNumber;
      _recipientCtrl.text = edit.recipientName;
      _addressCtrl.text = edit.recipientAddress;
      _phoneCtrl.text = edit.recipientPhone;
      _driverCtrl.text = edit.driverOrPickerName;
      _vehicleCtrl.text = edit.vehicleNumber;
      _noteCtrl.text = edit.note;
      _items = List<WarehouseDocItem>.from(edit.parsedItems);
    } else if (trx != null) {
      _docType = 'surat_jalan';
      _status = 'draft';
      _transactionId = trx.id;
      _invoiceNumber = trx.invoiceNumber;
      _docNumCtrl.text = _generateDocNum();
      _recipientCtrl.text = trx.customerName;
      _phoneCtrl.text = trx.customerPhone;
      _noteCtrl.text = 'Pengiriman pesanan Nota ${trx.invoiceNumber}';
      _items = trx.items
          .where((e) => e.qty > 0)
          .map(
            (e) => WarehouseDocItem(
              productId: e.productId,
              name: e.productName,
              qty: e.qty,
              unit: e.unitName,
            ),
          )
          .toList();
    } else {
      _docType = 'surat_jalan';
      _status = 'draft';
      _docNumCtrl.text = _generateDocNum();
    }

    Future.microtask(_loadRefs);
  }

  String _generateDocNum() {
    final now = DateTime.now();
    return 'SJ-${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
  }

  Future<void> _loadRefs() async {
    try {
      final prodProv = _tryReadProvider<ProductProvider>(context);
      final custProv = _tryReadProvider<CustomerProvider>(context);
      if (prodProv != null && prodProv.products.isEmpty) {
        await prodProv.loadProducts();
      }
      if (custProv != null && custProv.customers.isEmpty) {
        await custProv.loadCustomers();
      }
      if (!mounted) return;
      setState(() {
        _products = prodProv?.products ?? [];
        _customers = custProv?.customers ?? [];
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    _docNumCtrl.dispose();
    _recipientCtrl.dispose();
    _addressCtrl.dispose();
    _phoneCtrl.dispose();
    _driverCtrl.dispose();
    _vehicleCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanReceiptBarcode() async {
    final raw = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(
          title: 'Scan Barcode Nota POS',
          helperText: 'Arahkan ke barcode TRX|INV-... pada struk penjualan',
        ),
      ),
    );
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    final invoice = TransferPacketService.parsePosReceiptBarcode(raw);
    final trx = await DatabaseHelper.instance.getTransactionByInvoice(invoice);
    if (!mounted) return;
    if (trx == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nota "$invoice" tidak ditemukan.')),
      );
      return;
    }
    if (trx.status == 'voided' || trx.status == 'void') {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Nota ${trx.invoiceNumber} berstatus VOID.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    setState(() {
      _transactionId = trx.id;
      _invoiceNumber = trx.invoiceNumber;
      _recipientCtrl.text = trx.customerName;
      _phoneCtrl.text = trx.customerPhone;
      if (_noteCtrl.text.trim().isEmpty) {
        _noteCtrl.text = 'Pengiriman pesanan Nota ${trx.invoiceNumber}';
      }
      _items = trx.items
          .where((e) => e.qty > 0)
          .map(
            (e) => WarehouseDocItem(
              productId: e.productId,
              name: e.productName,
              qty: e.qty,
              unit: e.unitName,
            ),
          )
          .toList();
    });
  }

  Future<void> _addItemDialog() async {
    if (_products.isEmpty) {
      try {
        final dbProds = await DatabaseHelper.instance.getProducts();
        if (mounted) setState(() => _products = dbProds);
      } catch (_) {}
    }
    if (!mounted) return;

    final customNameCtrl = TextEditingController();
    final picked = await showDialog<WarehouseDocItem>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tambah Item Surat Jalan'),
        content: SizedBox(
          width: AppBreakpoints.boundedDialogWidth(ctx, maxWidth: 420),
          height: 320,
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: customNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Atau ketik nama barang manual',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: () {
                      if (customNameCtrl.text.trim().isEmpty) return;
                      Navigator.pop(
                        ctx,
                        WarehouseDocItem(name: customNameCtrl.text.trim(), qty: 1),
                      );
                    },
                    child: const Text('Pakai'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.separated(
                  itemCount: _products.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                    final p = _products[idx];
                    return ListTile(
                      dense: true,
                      title: Text(p.name),
                      subtitle: Text('Satuan: ${p.baseUnit}'),
                      onTap: () => Navigator.pop(
                        ctx,
                        WarehouseDocItem(
                          productId: p.id,
                          name: p.name,
                          qty: 1,
                          unit: p.baseUnit,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    customNameCtrl.dispose();
    if (picked != null && mounted) {
      setState(() => _items.add(picked));
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Minimal 1 barang wajib diisi pada Surat Jalan.')),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final user = _tryReadProvider<AuthProvider>(context)?.currentUser;
      final doc = WarehouseDocModel(
        id: widget.docToEdit?.id,
        docNumber: _docNumCtrl.text.trim(),
        docType: _docType,
        date: widget.docToEdit?.date ?? DateTime.now(),
        recipientName: _recipientCtrl.text.trim(),
        recipientAddress: _addressCtrl.text.trim(),
        recipientPhone: _phoneCtrl.text.trim(),
        driverOrPickerName: _driverCtrl.text.trim(),
        vehicleNumber: _vehicleCtrl.text.trim(),
        note: _noteCtrl.text.trim(),
        status: _status,
        itemsJson: jsonEncode(_items.map((e) => e.toMap()).toList()),
        transactionId: _transactionId,
        invoiceNumber: _invoiceNumber,
        createdById: widget.docToEdit?.createdById ?? user?.id,
        createdByName:
            widget.docToEdit?.createdByName ?? (user?.name ?? ''),
      );

      if (widget.docToEdit == null) {
        await DatabaseHelper.instance.insertWarehouseDoc(
          doc,
          userId: user?.id,
          userName: user?.name,
          userRole: user?.role ?? 'kasir',
        );
      } else {
        await DatabaseHelper.instance.updateWarehouseDoc(
          doc,
          userId: user?.id,
          userName: user?.name,
          userRole: user?.role ?? 'admin',
        );
      }
      widget.onSaved();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Gagal menyimpan dokumen: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.docToEdit?.isLocked ?? false;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.docToEdit == null ? 'Buat Surat Jalan Nota' : 'Edit Surat Jalan'),
        backgroundColor: Colors.deepPurple,
        foregroundColor: Colors.white,
      ),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  ElevatedButton.icon(
                    icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                    label: const Text('Scan Barcode Nota POS'),
                    onPressed: locked ? null : _scanReceiptBarcode,
                  ),
                  if (_invoiceNumber.isNotEmpty)
                    Chip(
                      label: Text('Tertaut Nota: $_invoiceNumber'),
                      backgroundColor: Colors.blue.shade50,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              AppBreakpoints.buildResponsivePair(
                first: TextFormField(
                  controller: _docNumCtrl,
                  readOnly: locked,
                  decoration: const InputDecoration(
                    labelText: 'Nomor Surat Jalan *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Wajib diisi' : null,
                ),
                second: DropdownButtonFormField<String>(
                  initialValue: _status,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Status Dokumen',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'draft', child: Text('Draft / Disiapkan')),
                    DropdownMenuItem(value: 'dikirim', child: Text('Dalam Pengiriman')),
                    DropdownMenuItem(value: 'selesai', child: Text('Selesai Diterima')),
                  ],
                  onChanged: locked ? null : (v) => setState(() => _status = v ?? 'draft'),
                ),
              ),
              const SizedBox(height: 10),
              if (_customers.isNotEmpty) ...[
                DropdownButtonFormField<int>(
                  initialValue: null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Pilih dari Pelanggan (Opsional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final c in _customers)
                      DropdownMenuItem(value: c.id, child: Text(c.name)),
                  ],
                  onChanged: locked
                      ? null
                      : (id) {
                          final cust = _customers.where((c) => c.id == id).firstOrNull;
                          if (cust == null) return;
                          setState(() {
                            _recipientCtrl.text = cust.name;
                            _phoneCtrl.text = cust.phone;
                            _addressCtrl.text = cust.address;
                          });
                        },
                ),
                const SizedBox(height: 10),
              ],
              AppBreakpoints.buildResponsivePair(
                first: TextFormField(
                  controller: _recipientCtrl,
                  readOnly: locked,
                  decoration: const InputDecoration(
                    labelText: 'Nama Penerima / Pelanggan *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Wajib diisi' : null,
                ),
                second: TextFormField(
                  controller: _phoneCtrl,
                  readOnly: locked,
                  decoration: const InputDecoration(
                    labelText: 'No. Telepon Penerima',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.phone,
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _addressCtrl,
                readOnly: locked,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Alamat Pengiriman',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              AppBreakpoints.buildResponsivePair(
                first: TextFormField(
                  controller: _driverCtrl,
                  readOnly: locked,
                  decoration: const InputDecoration(
                    labelText: 'Nama Pengirim / Kurir',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                second: TextFormField(
                  controller: _vehicleCtrl,
                  readOnly: locked,
                  decoration: const InputDecoration(
                    labelText: 'No. Polisi / Kendaraan',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _noteCtrl,
                readOnly: locked,
                decoration: const InputDecoration(
                  labelText: 'Catatan',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text(
                    'Barang yang Diantar',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Tambah Item'),
                    onPressed: locked ? null : _addItemDialog,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < _items.length; i++)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _items[i].name,
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                            if (!locked)
                              IconButton(
                                icon: Icon(Icons.delete_outline, color: Colors.red.shade600),
                                onPressed: () => setState(() => _items.removeAt(i)),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        QuantityStepper(
                          value: _items[i].qty,
                          minValue: 1,
                          maxValue: 99999,
                          allowDecimal: true,
                          unitLabel: _items[i].unit,
                          onChanged: locked
                              ? (_) {}
                              : (v) => setState(() => _items[i].qty = v),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 18),
              ElevatedButton.icon(
                icon: const Icon(Icons.save_rounded),
                label: Text(_isSaving ? 'Menyimpan...' : 'Simpan Surat Jalan'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: (locked || _isSaving) ? null : _save,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
