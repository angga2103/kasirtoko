import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/product_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/excel_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../widgets/product_excel_dialogs.dart';
import '../scanner/barcode_scanner_screen.dart';
import 'barcode_generator_screen.dart';
import 'product_form_screen.dart';
import 'stock_card_audit_screen.dart';

class ProductListScreen extends StatefulWidget {
  const ProductListScreen({super.key});

  @override
  State<ProductListScreen> createState() => _ProductListScreenState();
}

class _ProductListScreenState extends State<ProductListScreen> {
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanToSearch(ProductProvider productProv) async {
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(
          title: 'Cari Produk via Barcode',
          continuousMode: false,
        ),
      ),
    );
    if (code != null && code.isNotEmpty && mounted) {
      _searchCtrl.text = code;
      await productProv.loadProducts(query: code);
    }
  }

  Future<void> _handleExcelImport(
    ProductProvider productProv,
    AuthProvider auth,
  ) async {
    final parseResult = await ExcelService.pickAndParseProductsExcelDetailed();
    if (!mounted || parseResult.cancelled) return;

    if (parseResult.hasFatalError) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(parseResult.fatalError!),
          backgroundColor: AppTheme.accentRed,
        ),
      );
      return;
    }

    if (parseResult.rows.isEmpty && parseResult.issues.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('File Excel tidak berisi baris data produk.'),
          backgroundColor: AppTheme.accentOrange,
        ),
      );
      return;
    }

    final summary = await showProductExcelImportPreviewDialog(
      context,
      parseResult: parseResult,
      productProvider: productProv,
      authProvider: auth,
    );
    if (!mounted || summary == null) return;

    await showProductExcelImportResultDialog(context, summary);
  }

  Future<void> _handleDownloadTemplate() async {
    try {
      final path = await ExcelService.exportProductTemplateExcel();
      if (!mounted || path.isEmpty) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Template Excel Produk (.xlsx) & panduan kolom siap dibagikan/disimpan.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal membuat template Excel: $e'),
          backgroundColor: AppTheme.accentRed,
        ),
      );
    }
  }

  Future<void> _handleExcelExport(
    ProductProvider productProv, {
    required bool includeCostPrice,
  }) async {
    final toExport = productProv.allProducts.isNotEmpty
        ? productProv.allProducts
        : productProv.products;
    if (toExport.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Belum ada produk untuk diekspor. Gunakan Unduh Template Excel untuk mulai.',
          ),
        ),
      );
      return;
    }
    try {
      final path = await ExcelService.exportProductsToExcel(
        toExport,
        includeCostPrice: includeCostPrice,
      );
      if (!mounted || path.isEmpty) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Berhasil mengekspor ${toExport.length} produk ke Excel (.xlsx).',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal mengekspor Excel: $e'),
          backgroundColor: AppTheme.accentRed,
        ),
      );
    }
  }

  Widget _buildMenuRow(IconData icon, Color color, String label) {
    return Row(
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Expanded(child: Text(label)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final productProv = Provider.of<ProductProvider>(context);
    final auth = Provider.of<AuthProvider>(context);
    final settings = Provider.of<SettingsProvider>(context);

    final canManage = auth.hasPermission(AppPermissions.manageProducts);
    final canSeeCost = auth.hasPermission(AppPermissions.viewCostPrice);
    final categories = productProv.categoriesForBusiness(settings.businessType);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Master Produk & Stok'),
        actions: [
          IconButton(
            icon: const Icon(Icons.fact_check_outlined),
            tooltip: 'Kartu Stok & Audit Mutasi',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const StockCardAuditScreen()),
            ),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (val) async {
              if (val == 'kartu_stok') {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const StockCardAuditScreen()),
                );
              } else if (val == 'download_template_excel') {
                await _handleDownloadTemplate();
              } else if (val == 'import_excel') {
                await _handleExcelImport(productProv, auth);
              } else if (val == 'export_excel') {
                await _handleExcelExport(
                  productProv,
                  includeCostPrice: canSeeCost,
                );
              } else if (val == 'cetak_barcode') {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const BarcodeGeneratorScreen()),
                );
              }
            },
            itemBuilder: (ctx) => [
              PopupMenuItem(
                value: 'kartu_stok',
                child: _buildMenuRow(
                  Icons.fact_check_outlined,
                  AppTheme.primaryGreen,
                  'Kartu Stok & Audit Mutasi',
                ),
              ),
              if (canManage) ...[
                PopupMenuItem(
                  value: 'download_template_excel',
                  child: _buildMenuRow(
                    Icons.table_view_rounded,
                    Colors.teal,
                    'Unduh Template Excel (.xlsx)',
                  ),
                ),
                PopupMenuItem(
                  value: 'import_excel',
                  child: _buildMenuRow(
                    Icons.file_upload_rounded,
                    Colors.green,
                    'Impor Massal Excel (.xlsx)',
                  ),
                ),
              ],
              PopupMenuItem(
                value: 'export_excel',
                child: _buildMenuRow(
                  Icons.file_download_rounded,
                  Colors.blue,
                  'Ekspor Katalog ke Excel (.xlsx)',
                ),
              ),
              PopupMenuItem(
                value: 'cetak_barcode',
                child: _buildMenuRow(
                  Icons.qr_code_2_rounded,
                  Colors.cyan,
                  'Cetak Label Barcode',
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: Colors.white,
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    decoration: InputDecoration(
                      hintText: 'Cari kode, nama, IMEI, atau barcode...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchCtrl.clear();
                                productProv.loadProducts(query: '');
                              },
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                    onChanged: (val) => productProv.loadProducts(query: val),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  onPressed: () => _scanToSearch(productProv),
                  icon: const Icon(Icons.qr_code_scanner_rounded, color: AppTheme.primaryGreen),
                  tooltip: 'Scan Barcode',
                ),
              ],
            ),
          ),

          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(vertical: 4),
            color: Colors.white,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              itemCount: categories.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final cat = categories[index];
                final isSelected = cat == productProv.selectedCategory;
                return ChoiceChip(
                  label: Text(cat, style: TextStyle(fontSize: 12, color: isSelected ? Colors.white : AppTheme.textDark)),
                  selected: isSelected,
                  selectedColor: AppTheme.primaryGreen,
                  backgroundColor: AppTheme.lightGreyBg,
                  onSelected: (_) => productProv.loadProducts(category: cat),
                );
              },
            ),
          ),
          const Divider(height: 1),

          Expanded(
            child: productProv.isLoading
                ? const Center(child: CircularProgressIndicator())
                : productProv.products.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.inventory_2_outlined,
                                size: 42,
                                color: AppTheme.textMuted,
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                'Belum ada produk ditemukan.',
                                textAlign: TextAlign.center,
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              if (canManage && productProv.allProducts.isEmpty) ...[
                                const SizedBox(height: 6),
                                const Text(
                                  'Tambahkan satu per satu atau impor ratusan produk sekaligus lewat Excel (.xlsx).',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                                ),
                                const SizedBox(height: 14),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: _handleDownloadTemplate,
                                      icon: const Icon(Icons.table_view_rounded, size: 18),
                                      label: const Text('Unduh Template Excel'),
                                    ),
                                    ElevatedButton.icon(
                                      onPressed: () => _handleExcelImport(productProv, auth),
                                      icon: const Icon(Icons.file_upload_rounded, size: 18),
                                      label: const Text('Impor dari Excel'),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(12),
                        itemCount: productProv.products.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final p = productProv.products[index];
                          final hasImg = p.imagePath != null &&
                              p.imagePath!.isNotEmpty &&
                              File(p.imagePath!).existsSync();

                          return InkWell(
                            onTap: canManage
                                ? () {
                                    Navigator.push(
                                      context,
                                      MaterialPageRoute(builder: (_) => ProductFormScreen(productToEdit: p)),
                                    );
                                  }
                                : null,
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: AppTheme.cardDecoration(
                                borderColor: p.isLowStock
                                    ? AppTheme.accentOrange.withValues(alpha: 0.6)
                                    : AppTheme.borderLight,
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 50,
                                    height: 50,
                                    decoration: BoxDecoration(
                                      color: p.isService
                                          ? Colors.purple.withValues(alpha: 0.12)
                                          : AppTheme.primaryGreen.withValues(alpha: 0.08),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: hasImg
                                        ? Image.file(File(p.imagePath!), fit: BoxFit.cover)
                                        : Icon(
                                            p.isService ? Icons.build_circle_rounded : Icons.inventory_2_rounded,
                                            color: p.isService ? Colors.purple : AppTheme.primaryGreen,
                                            size: 24,
                                          ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          p.name,
                                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                                        ),
                                        Text(
                                          '${p.code} • ${p.category} • ${p.baseUnit}${p.barcode.isNotEmpty ? " • [${p.barcode}]" : ""}',
                                          style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                                        ),
                                        if (p.conditionType == 'bekas' || p.imeiOrSn.isNotEmpty)
                                          Text(
                                            '${p.conditionType.toUpperCase()}${p.imeiOrSn.isNotEmpty ? " • SN/IMEI: ${p.imeiOrSn}" : ""}',
                                            style: const TextStyle(fontSize: 10.5, color: AppTheme.accentIndigo),
                                          ),
                                        if (p.units.isNotEmpty)
                                          Text(
                                            'Multi Satuan: ${p.units.map((u) => u.unitName).join(', ')}',
                                            style: const TextStyle(fontSize: 10, color: Colors.teal),
                                          ),
                                        if (p.managesStock && (p.quarantineStock > 0 || p.damagedStock > 0 || auth.hasPermission(AppPermissions.manageStock) || auth.hasPermission(AppPermissions.viewReports))) ...[
                                          const SizedBox(height: 4),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 4,
                                            children: [
                                              if (p.quarantineStock > 0)
                                                Text(
                                                  'Karantina: ${p.quarantineStock.toInt()}',
                                                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.accentOrange),
                                                ),
                                              if (p.damagedStock > 0)
                                                Text(
                                                  'Rusak: ${p.damagedStock.toInt()}',
                                                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppTheme.accentRed),
                                                ),
                                              InkWell(
                                                onTap: () => Navigator.push(
                                                  context,
                                                  MaterialPageRoute(
                                                    builder: (_) => StockCardAuditScreen(initialProduct: p),
                                                  ),
                                                ),
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: AppTheme.primaryGreenSoft,
                                                    borderRadius: BorderRadius.circular(5),
                                                  ),
                                                  child: const Text(
                                                    'Kartu Stok',
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.w700,
                                                      color: AppTheme.primaryGreen,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Text(
                                        CurrencyHelper.format(p.sellingPrice),
                                        style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13.5,
                                          color: AppTheme.primaryGreen,
                                        ),
                                      ),
                                      if (canSeeCost)
                                        Text(
                                          'HPP: ${CurrencyHelper.format(p.costPrice)}',
                                          style: const TextStyle(fontSize: 10, color: AppTheme.textMuted),
                                        ),
                                      const SizedBox(height: 3),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: p.isService
                                              ? Colors.purple.shade50
                                              : (p.isLowStock
                                                  ? AppTheme.accentOrange.withValues(alpha: 0.15)
                                                  : Colors.grey.shade100),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          p.isService
                                              ? 'JASA'
                                              : (p.isLowStock
                                                  ? 'Sisa ${p.stock.toInt()} (Menipis)'
                                                  : 'Stok: ${p.stock.toInt()}'),
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.bold,
                                            color: p.isService
                                                ? Colors.purple
                                                : (p.isLowStock ? AppTheme.accentOrange : AppTheme.textMuted),
                                          ),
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
          ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              backgroundColor: AppTheme.primaryGreen,
              icon: const Icon(Icons.add, color: Colors.white),
              label: const Text('Tambah Produk', style: TextStyle(color: Colors.white)),
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ProductFormScreen()),
                );
              },
            )
          : null,
    );
  }
}
