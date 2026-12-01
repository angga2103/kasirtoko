import 'dart:typed_data';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../models/customer_debt.dart';
import '../models/service_order.dart';
import '../models/stock_transfer.dart';
import '../models/warehouse_doc.dart';
import '../utils/currency_format.dart';
import '../utils/date_format.dart';
import 'printer/esc_pos_image_helper.dart';
import 'transfer_packet_service.dart';

class DocumentService {
  static Future<pw.MemoryImage?> _loadLogo(String? logoPath) async {
    final normalized = EscPosImageHelper.loadNormalizedPngBytes(logoPath, maxWidth: 320);
    if (normalized != null && normalized.isNotEmpty) {
      return pw.MemoryImage(normalized);
    }
    return null;
  }

  // Generate and Print / Preview Surat Jalan or Surat Ambil Barang
  static Future<void> printWarehouseDoc({
    required WarehouseDocModel docModel,
    required String storeName,
    required String storeAddress,
    required String storePhone,
    String? logoPath,
  }) async {
    final doc = pw.Document();
    final logoImg = await _loadLogo(logoPath);
    final items = docModel.parsedItems;

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              // Header
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      if (logoImg != null) ...[
                        pw.Container(
                          width: 44,
                          height: 44,
                          margin: const pw.EdgeInsets.only(right: 10),
                          child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                        ),
                      ],
                      pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(
                            storeName,
                            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
                          ),
                          pw.Text(storeAddress, style: const pw.TextStyle(fontSize: 9)),
                          pw.Text('Telp: $storePhone', style: const pw.TextStyle(fontSize: 9)),
                        ],
                      ),
                    ],
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text(
                        docModel.docTitle,
                        style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
                      ),
                      pw.Text('No: ${docModel.docNumber}',
                          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700)),
                      pw.Text('Tanggal: ${DateHelper.formatShort(docModel.date)}',
                          style: const pw.TextStyle(fontSize: 9)),
                      if (docModel.deliveryDate != null)
                        pw.Text('Tgl Kirim: ${DateHelper.formatShort(docModel.deliveryDate!)}',
                            style: const pw.TextStyle(fontSize: 9)),
                      pw.Text('Status: ${docModel.status.toUpperCase()}',
                          style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold)),
                    ],
                  ),
                ],
              ),
              pw.Divider(thickness: 1.5, height: 20),

              // Recipient / Vehicle Info
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text('Tujuan / Penerima:',
                            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                        pw.Text(docModel.recipientName,
                            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                        if (docModel.recipientAddress.isNotEmpty)
                          pw.Text(docModel.recipientAddress, style: const pw.TextStyle(fontSize: 9)),
                        if (docModel.recipientPhone.isNotEmpty)
                          pw.Text('Kontak: ${docModel.recipientPhone}',
                              style: const pw.TextStyle(fontSize: 9)),
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 24),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text('Petugas / Pengemudi:',
                          style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                      pw.Text(
                        docModel.driverOrPickerName.isNotEmpty ? docModel.driverOrPickerName : '-',
                        style: const pw.TextStyle(fontSize: 10),
                      ),
                      if (docModel.vehicleNumber.isNotEmpty)
                        pw.Text('No. Kendaraan: ${docModel.vehicleNumber}',
                            style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                ],
              ),
              pw.SizedBox(height: 16),

              // Items Table
              pw.Table(
                border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
                children: [
                  pw.TableRow(
                    decoration: const pw.BoxDecoration(color: PdfColors.grey200),
                    children: [
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('No',
                            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Nama Barang',
                            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Qty',
                            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Satuan',
                            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
                      ),
                      pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Text('Keterangan',
                            style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9)),
                      ),
                    ],
                  ),
                  for (int i = 0; i < items.length; i++)
                    pw.TableRow(
                      children: [
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Text('${i + 1}', style: const pw.TextStyle(fontSize: 9)),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Text(items[i].name, style: const pw.TextStyle(fontSize: 9)),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Text(
                            items[i].qty == items[i].qty.truncateToDouble()
                                ? items[i].qty.toInt().toString()
                                : items[i].qty.toStringAsFixed(1),
                            style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Text(items[i].unit, style: const pw.TextStyle(fontSize: 9)),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.all(6),
                          child: pw.Text(items[i].note, style: const pw.TextStyle(fontSize: 9)),
                        ),
                      ],
                    ),
                ],
              ),
              pw.SizedBox(height: 12),

              if (docModel.note.isNotEmpty) ...[
                pw.Text('Catatan: ${docModel.note}',
                    style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800)),
                pw.SizedBox(height: 20),
              ],

              pw.Spacer(),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    children: [
                      pw.Text('Penerima', style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 50),
                      pw.Text('( ................................ )',
                          style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.Text('Pengemudi / Pengambil', style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 50),
                      pw.Text('( ................................ )',
                          style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.Text('Petugas Gudang / Kasir', style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 50),
                      pw.Text('( ................................ )',
                          style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => doc.save(),
      name: '${docModel.docType}_${docModel.docNumber}',
    );
  }

  // Generate and Print Formal Invoice Penagihan (Debt Invoice)
  static Future<void> printDebtInvoice({
    required CustomerDebtModel debt,
    required String storeName,
    required String storeAddress,
    required String storePhone,
    String? logoPath,
  }) async {
    final doc = pw.Document();
    final logoImg = await _loadLogo(logoPath);

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(32),
        build: (pw.Context context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Row(
                    children: [
                      if (logoImg != null)
                        pw.Container(
                          width: 42,
                          height: 42,
                          margin: const pw.EdgeInsets.only(right: 10),
                          child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                        ),
                      pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Text(storeName,
                              style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
                          pw.Text(storeAddress, style: const pw.TextStyle(fontSize: 9)),
                          pw.Text('Telp: $storePhone', style: const pw.TextStyle(fontSize: 9)),
                        ],
                      ),
                    ],
                  ),
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Text('SURAT INVOICE PENAGIHAN',
                          style: pw.TextStyle(
                              fontSize: 14,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.red900)),
                      pw.Text('No. Nota: ${debt.invoiceNumber}',
                          style: const pw.TextStyle(fontSize: 10)),
                      pw.Text('Tanggal Nota: ${DateHelper.formatShort(debt.transactionDate)}',
                          style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                ],
              ),
              pw.Divider(thickness: 1.5, height: 20),

              pw.Text('Kepada Yth.',
                  style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
              pw.Text(debt.customerName,
                  style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
              if (debt.customerPhone.isNotEmpty)
                pw.Text('No. Telp / WA: ${debt.customerPhone}',
                    style: const pw.TextStyle(fontSize: 9)),
              pw.SizedBox(height: 16),

              pw.Container(
                padding: const pw.EdgeInsets.all(12),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey400),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Column(
                  children: [
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('Total Tagihan Kasbon', style: const pw.TextStyle(fontSize: 11)),
                        pw.Text(CurrencyHelper.format(debt.totalDebt),
                            style: const pw.TextStyle(fontSize: 11)),
                      ],
                    ),
                    pw.Divider(thickness: 0.5),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('Sudah Dibayar', style: const pw.TextStyle(fontSize: 11)),
                        pw.Text(CurrencyHelper.format(debt.paidDebt),
                            style: const pw.TextStyle(fontSize: 11)),
                      ],
                    ),
                    pw.Divider(thickness: 0.5),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('SISA TAGIHAN',
                            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
                        pw.Text(
                          CurrencyHelper.format(debt.remainingDebt),
                          style: pw.TextStyle(
                              fontSize: 13,
                              fontWeight: pw.FontWeight.bold,
                              color: PdfColors.red800),
                        ),
                      ],
                    ),
                    pw.SizedBox(height: 8),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text('Jatuh Tempo Pembayaran',
                            style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                        pw.Text(DateHelper.formatShort(debt.dueDate),
                            style: pw.TextStyle(
                                fontSize: 10,
                                fontWeight: pw.FontWeight.bold,
                                color: PdfColors.red800)),
                      ],
                    ),
                  ],
                ),
              ),

              pw.Spacer(),
              pw.Text(
                'Mohon melakukan pelunasan ke toko atau transfer ke rekening resmi kami sebelum tanggal jatuh tempo.',
                style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey800),
              ),
              pw.SizedBox(height: 20),

              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Column(
                    children: [
                      pw.Text('Pelanggan', style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 45),
                      pw.Text('( ${debt.customerName} )', style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                  pw.Column(
                    children: [
                      pw.Text('Hormat Kami / Bagian Keuangan',
                          style: const pw.TextStyle(fontSize: 9)),
                      pw.SizedBox(height: 45),
                      pw.Text('( ................................ )',
                          style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => doc.save(),
      name: 'Invoice_Tagihan_${debt.invoiceNumber}',
    );
  }

  // Generate and Print Nota Servis (Thermal 58/80mm or A4 Laser)
  static Future<void> printServiceOrderNote({
    required ServiceOrderModel order,
    required String storeName,
    required String storeAddress,
    required String storePhone,
    String? logoPath,
    String? thermalPaperSize, // null = A4, '58mm' or '80mm'
  }) async {
    final doc = pw.Document();
    final logoImg = await _loadLogo(logoPath);

    final isThermal = thermalPaperSize == '58mm' || thermalPaperSize == '80mm';
    final pageFormat = isThermal
        ? PdfPageFormat(
            (thermalPaperSize == '80mm' ? 72 : 58) * PdfPageFormat.mm,
            double.infinity,
            marginAll: 2.5 * PdfPageFormat.mm,
          )
        : PdfPageFormat.a4;

    final fs = isThermal ? 8.0 : 10.0;

    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        margin: isThermal ? null : const pw.EdgeInsets.all(32),
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Center(
                child: pw.Column(
                  children: [
                    if (logoImg != null) ...[
                      pw.Container(
                        width: isThermal ? 32 : 46,
                        height: isThermal ? 32 : 46,
                        child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                      ),
                      pw.SizedBox(height: 4),
                    ],
                    pw.Text(storeName, style: pw.TextStyle(fontSize: fs + 4, fontWeight: pw.FontWeight.bold)),
                    if (storeAddress.isNotEmpty)
                      pw.Text(storeAddress, style: pw.TextStyle(fontSize: fs - 1), textAlign: pw.TextAlign.center),
                    if (storePhone.isNotEmpty)
                      pw.Text('Telp: $storePhone', style: pw.TextStyle(fontSize: fs - 1)),
                    pw.SizedBox(height: 4),
                    pw.Text('NOTA PENERIMAAN & SERVIS',
                        style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold)),
                  ],
                ),
              ),
              pw.Divider(thickness: 1),
              pw.Text('No. Tiket   : ${order.ticketNumber}',
                  style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
              pw.Text('Tgl Masuk   : ${DateHelper.formatFull(order.createdAt)}', style: pw.TextStyle(fontSize: fs)),
              pw.Text('Status      : ${ServiceStatus.label(order.status)}',
                  style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
              pw.Text('Pelanggan   : ${order.customerName} (${order.customerPhone})', style: pw.TextStyle(fontSize: fs)),
              pw.Divider(thickness: 0.5),
              pw.Text('Perangkat   : ${order.deviceType} ${order.brand} ${order.model}',
                  style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
              if (order.imeiSn.isNotEmpty)
                pw.Text('IMEI / SN   : ${order.imeiSn}', style: pw.TextStyle(fontSize: fs)),
              if (order.accessories.isNotEmpty)
                pw.Text('Kelengkapan : ${order.accessories}', style: pw.TextStyle(fontSize: fs)),
              if (order.physicalCondition.isNotEmpty)
                pw.Text('Kondisi     : ${order.physicalCondition}', style: pw.TextStyle(fontSize: fs)),
              pw.Text('Keluhan     : ${order.complaint}', style: pw.TextStyle(fontSize: fs)),
              pw.Text('Teknisi     : ${order.technicianName}', style: pw.TextStyle(fontSize: fs)),
              pw.Divider(thickness: 0.5),

              if (order.parts.isNotEmpty) ...[
                pw.Text('Rincian Sparepart:', style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
                for (final part in order.parts)
                  pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    children: [
                      pw.Expanded(
                        child: pw.Text('${part.qty.toInt()} ${part.unitName} ${part.productName}',
                            style: pw.TextStyle(fontSize: fs)),
                      ),
                      pw.Text(CurrencyHelper.format(part.subtotal), style: pw.TextStyle(fontSize: fs)),
                    ],
                  ),
                pw.Divider(thickness: 0.5),
              ],

              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Estimasi Biaya', style: pw.TextStyle(fontSize: fs)),
                  pw.Text(CurrencyHelper.format(order.estimatedCost), style: pw.TextStyle(fontSize: fs)),
                ],
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Biaya Jasa', style: pw.TextStyle(fontSize: fs)),
                  pw.Text(CurrencyHelper.format(order.serviceFee), style: pw.TextStyle(fontSize: fs)),
                ],
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('TOTAL BIAYA', style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold)),
                  pw.Text(
                    CurrencyHelper.format(order.totalCost > 0 ? order.totalCost : order.estimatedCost),
                    style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold),
                  ),
                ],
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('DP / Sudah Bayar', style: pw.TextStyle(fontSize: fs)),
                  pw.Text(CurrencyHelper.format(order.paidAmount), style: pw.TextStyle(fontSize: fs)),
                ],
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('SISA PEMBAYARAN', style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
                  pw.Text(CurrencyHelper.format(order.remainingPayment),
                      style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold)),
                ],
              ),
              pw.SizedBox(height: 8),
              pw.Center(
                child: pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: 'SRV|${order.ticketNumber}',
                  width: isThermal ? 42 : 60,
                  height: isThermal ? 42 : 60,
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Center(
                child: pw.Text(
                  'Garansi Servis ${order.warrantyDays} Hari • Simpan nota ini untuk pengambilan perangkat.',
                  style: pw.TextStyle(fontSize: fs - 1.5),
                  textAlign: pw.TextAlign.center,
                ),
              ),
            ],
          );
        },
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => doc.save(),
      name: 'Nota_Servis_${order.ticketNumber}',
    );
  }

  static Future<void> printAnalyticsReportPdf({
    required String storeName,
    required String storeAddress,
    required String periodLabel,
    required Map<String, dynamic> analytics,
    bool includeProfit = true,
    String? logoPath,
  }) async {
    final doc = pw.Document();
    final logoImg = await _loadLogo(logoPath);
    final sales = Map<String, dynamic>.from(analytics['sales'] as Map? ?? {});
    final profit = Map<String, dynamic>.from(analytics['profit'] as Map? ?? {});
    final prods = Map<String, dynamic>.from(analytics['products'] as Map? ?? {});
    final topSelling = (prods['topSelling'] as List? ?? []).take(15).toList();

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (_) => [
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Row(
                children: [
                  if (logoImg != null) ...[
                    pw.Container(width: 40, height: 40, child: pw.Image(logoImg, fit: pw.BoxFit.contain)),
                    pw.SizedBox(width: 10),
                  ],
                  pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(storeName, style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
                      pw.Text(storeAddress, style: const pw.TextStyle(fontSize: 9)),
                    ],
                  ),
                ],
              ),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text('LAPORAN ANALITIK PENJUALAN', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
                  pw.Text('Periode: $periodLabel', style: const pw.TextStyle(fontSize: 9)),
                ],
              ),
            ],
          ),
          pw.Divider(height: 18),
          pw.Text('Ringkasan Penjualan', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headers: ['Metrik', 'Nilai'],
            data: [
              ['Total Omzet Kotor', CurrencyHelper.format((sales['totalRevenue'] as num?)?.toDouble() ?? 0.0)],
              ['Total Diskon', CurrencyHelper.format((sales['totalDiscount'] as num?)?.toDouble() ?? 0.0)],
              ['Total Retur', CurrencyHelper.format((sales['totalReturn'] as num?)?.toDouble() ?? 0.0)],
              ['Penjualan Bersih', CurrencyHelper.format((sales['netSales'] as num?)?.toDouble() ?? 0.0)],
              ['Jumlah Transaksi', '${sales['trxCount'] ?? 0} Nota'],
              ['Rata-rata Transaksi', CurrencyHelper.format((sales['avgTrxValue'] as num?)?.toDouble() ?? 0.0)],
              ['Tunai / QRIS / Transfer / Kasbon',
                  '${CurrencyHelper.format((sales['cashSales'] as num?)?.toDouble() ?? 0.0)} / ${CurrencyHelper.format((sales['qrisSales'] as num?)?.toDouble() ?? 0.0)} / ${CurrencyHelper.format((sales['transferSales'] as num?)?.toDouble() ?? 0.0)} / ${CurrencyHelper.format((sales['kasbonSales'] as num?)?.toDouble() ?? 0.0)}'],
              if (includeProfit) ...[
                ['Total HPP', CurrencyHelper.format((profit['totalHpp'] as num?)?.toDouble() ?? 0.0)],
                ['Laba Kotor', CurrencyHelper.format((profit['grossProfit'] as num?)?.toDouble() ?? 0.0)],
              ],
            ],
            headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
            cellStyle: const pw.TextStyle(fontSize: 9),
          ),
          pw.SizedBox(height: 16),
          pw.Text('Top Produk Terlaris', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headers: ['Produk', 'Kategori', 'Terjual', 'Omzet', if (includeProfit) 'Laba'],
            data: [
              for (final p in topSelling)
                [
                  p['name'].toString(),
                  p['category'].toString(),
                  '${((p['qtySold'] as num?)?.toDouble() ?? 0).toStringAsFixed(0)} ${p['unit'] ?? ""}',
                  CurrencyHelper.format((p['revenue'] as num?)?.toDouble() ?? 0.0),
                  if (includeProfit) CurrencyHelper.format((p['profit'] as num?)?.toDouble() ?? 0.0),
                ],
            ],
            headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
            cellStyle: const pw.TextStyle(fontSize: 8.5),
          ),
        ],
      ),
    );

    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => doc.save(),
      name: 'Laporan_Bisnis_$periodLabel',
    );
  }

  /// Menyusun dokumen PDF A4 untuk Transfer Stok Antar Cabang & Pemakaian Internal.
  static Future<Uint8List> buildStockTransferPdfBytes({
    required StockTransferModel transfer,
    required String storeName,
    required String storeAddress,
    required String storePhone,
    String? qrPacketData,
    String? logoPath,
  }) async {
    final doc = pw.Document();
    final logoImg = await _loadLogo(logoPath);
    final isReceiveOrAck =
        transfer.transferType == TransferTypes.transferIn || transfer.ackApplied;
    final showQr = qrPacketData != null &&
        qrPacketData.isNotEmpty &&
        qrPacketData.length <= TransferPacketService.qrSafeThresholdChars;

    String fmtQty(double v) =>
        v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (pw.Context context) {
          return [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    if (logoImg != null)
                      pw.Container(
                        width: 42,
                        height: 42,
                        margin: const pw.EdgeInsets.only(right: 10),
                        child: pw.Image(logoImg, fit: pw.BoxFit.contain),
                      ),
                    pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(
                          storeName.toUpperCase(),
                          style: pw.TextStyle(
                            fontSize: 15,
                            fontWeight: pw.FontWeight.bold,
                          ),
                        ),
                        if (storeAddress.isNotEmpty)
                          pw.Text(storeAddress, style: const pw.TextStyle(fontSize: 9)),
                        if (storePhone.isNotEmpty)
                          pw.Text('Telp: $storePhone',
                              style: const pw.TextStyle(fontSize: 9)),
                      ],
                    ),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text(
                      TransferTypes.label(transfer.transferType).toUpperCase(),
                      style: pw.TextStyle(
                        fontSize: 13,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.blue900,
                      ),
                    ),
                    pw.Text(
                      'No: ${transfer.docNumber}',
                      style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                    ),
                    pw.Text(
                      'Status: ${TransferStatuses.label(transfer.status)}',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                    pw.Text(
                      DateHelper.formatFull(transfer.createdAt),
                      style: const pw.TextStyle(fontSize: 8.5),
                    ),
                  ],
                ),
              ],
            ),
            pw.Divider(thickness: 1.4, height: 18),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Text(
                        'Asal: ${transfer.sourceBranchName}',
                        style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold),
                      ),
                      pw.Text(
                        'Tujuan: ${transfer.targetBranchName}',
                        style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
                      ),
                      if (transfer.targetBranchAddress.isNotEmpty)
                        pw.Text(
                          'Alamat: ${transfer.targetBranchAddress}',
                          style: const pw.TextStyle(fontSize: 9),
                        ),
                      if (transfer.targetBranchPhone.isNotEmpty)
                        pw.Text(
                          'Telp: ${transfer.targetBranchPhone}',
                          style: const pw.TextStyle(fontSize: 9),
                        ),
                      if (transfer.driverName.isNotEmpty ||
                          transfer.vehicleNumber.isNotEmpty)
                        pw.Text(
                          'Pembawa / PIC: ${transfer.driverName}'
                          '${transfer.vehicleNumber.isNotEmpty ? ' (${transfer.vehicleNumber})' : ''}',
                          style: const pw.TextStyle(fontSize: 9),
                        ),
                    ],
                  ),
                ),
                if (showQr)
                  pw.Container(
                    padding: const pw.EdgeInsets.all(4),
                    decoration: pw.BoxDecoration(
                      border: pw.Border.all(color: PdfColors.grey400),
                      borderRadius: pw.BorderRadius.circular(4),
                    ),
                    child: pw.Column(
                      children: [
                        pw.BarcodeWidget(
                          barcode: pw.Barcode.qrCode(),
                          data: qrPacketData,
                          width: 72,
                          height: 72,
                        ),
                        pw.SizedBox(height: 2),
                        pw.Text(
                          'Scan di KasirToko',
                          style: const pw.TextStyle(fontSize: 7),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            pw.SizedBox(height: 12),
            pw.TableHelper.fromTextArray(
              headers: isReceiveOrAck
                  ? ['No', 'SKU / Barcode', 'Nama Barang', 'Satuan', 'Kirim', 'Bagus', 'Rusak', 'Hilang']
                  : ['No', 'SKU / Barcode', 'Nama Barang', 'Satuan', 'Qty', 'Ket'],
              data: [
                for (var i = 0; i < transfer.items.length; i++)
                  if (isReceiveOrAck)
                    [
                      '${i + 1}',
                      transfer.items[i].productBarcode.isNotEmpty
                          ? transfer.items[i].productBarcode
                          : transfer.items[i].productSku,
                      transfer.items[i].productName,
                      transfer.items[i].unitName,
                      fmtQty(transfer.items[i].qtySent),
                      fmtQty(transfer.items[i].qtyReceivedGood),
                      fmtQty(transfer.items[i].qtyDamaged),
                      fmtQty(transfer.items[i].qtyMissing),
                    ]
                  else
                    [
                      '${i + 1}',
                      transfer.items[i].productBarcode.isNotEmpty
                          ? transfer.items[i].productBarcode
                          : transfer.items[i].productSku,
                      transfer.items[i].productName,
                      transfer.items[i].unitName,
                      fmtQty(transfer.items[i].qtySent),
                      transfer.items[i].itemNote.isNotEmpty ? transfer.items[i].itemNote : '-',
                    ],
              ],
              headerStyle: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headerDecoration: const pw.BoxDecoration(color: PdfColors.grey200),
            ),
            if (transfer.note.isNotEmpty) ...[
              pw.SizedBox(height: 10),
              pw.Text('Catatan: ${transfer.note}', style: const pw.TextStyle(fontSize: 9)),
            ],
            if (transfer.discrepancyNote.isNotEmpty) ...[
              pw.SizedBox(height: 4),
              pw.Text(
                'Catatan Selisih: ${transfer.discrepancyNote}',
                style: pw.TextStyle(fontSize: 9, color: PdfColors.red900),
              ),
            ],
            pw.SizedBox(height: 24),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                pw.Column(
                  children: [
                    pw.Text('Pengirim', style: const pw.TextStyle(fontSize: 9)),
                    pw.SizedBox(height: 36),
                    pw.Text(
                      '(${transfer.sentByName.isNotEmpty ? transfer.sentByName : transfer.createdByName})',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
                pw.Column(
                  children: [
                    pw.Text('Pembawa / Driver', style: const pw.TextStyle(fontSize: 9)),
                    pw.SizedBox(height: 36),
                    pw.Text(
                      '(${transfer.driverName.isNotEmpty ? transfer.driverName : '__________________'})',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
                pw.Column(
                  children: [
                    pw.Text('Penerima Cabang', style: const pw.TextStyle(fontSize: 9)),
                    pw.SizedBox(height: 36),
                    pw.Text(
                      '(${transfer.receivedByName.isNotEmpty ? transfer.receivedByName : '__________________'})',
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ],
                ),
              ],
            ),
          ];
        },
      ),
    );

    return doc.save();
  }

  /// Mencetak atau menyimpan PDF dokumen Transfer Stok Antar Cabang / Pemakaian Internal.
  static Future<void> printStockTransferDoc({
    required StockTransferModel transfer,
    required String storeName,
    required String storeAddress,
    required String storePhone,
    String? qrPacketData,
    String? logoPath,
  }) async {
    final bytes = await buildStockTransferPdfBytes(
      transfer: transfer,
      storeName: storeName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      qrPacketData: qrPacketData,
      logoPath: logoPath,
    );
    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => bytes,
      name: '${transfer.docNumber}.pdf',
    );
  }
}
