import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../database/db_helper.dart';
import '../../models/inventory_movement.dart';
import '../../models/product.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/product_provider.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';
import '../scanner/barcode_scanner_screen.dart';

class StockCardAuditScreen extends StatefulWidget {
  final ProductModel? initialProduct;
  final String initialCategory;

  const StockCardAuditScreen({
    super.key,
    this.initialProduct,
    this.initialCategory = MovementAuditCategories.all,
  });

  @override
  State<StockCardAuditScreen> createState() => _StockCardAuditScreenState();
}

class _StockCardAuditScreenState extends State<StockCardAuditScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  int? _selectedProductId;
  String _datePreset = 'month';
  late DateTime _startDate;
  late DateTime _endDate;
  late String _category;
  bool _loading = true;
  List<ProductModel> _products = [];
  List<InventoryMovementModel> _movements = [];
  Map<String, double> _summary = const {};

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _startDate = DateTime(now.year, now.month, 1);
    _endDate = DateTime(now.year, now.month, now.day, 23, 59, 59);
    _selectedProductId = widget.initialProduct?.id;
    if (widget.initialProduct != null) {
      _products = [widget.initialProduct!];
    }
    _category = widget.initialCategory;
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadData());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _fmtQty(double q) {
    if (q == q.truncateToDouble()) return q.toInt().toString();
    return q.toStringAsFixed(1);
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final db = DatabaseHelper.instance;
      final results = await Future.wait([
        db.getProducts(),
        db.getInventoryMovements(
          productId: _selectedProductId,
          movementTypes: MovementAuditCategories.typesFor(_category),
          start: _startDate,
          end: _endDate,
          searchQuery: _searchCtrl.text.trim(),
          limit: 250,
        ),
        db.getStockAuditSummary(
          productId: _selectedProductId,
          start: _startDate,
          end: _endDate,
        ),
      ]);
      if (!mounted) return;
      final prods = results[0] as List<ProductModel>;
      if (_selectedProductId != null &&
          !prods.any((p) => p.id == _selectedProductId)) {
        _selectedProductId = null;
      }
      setState(() {
        _products = prods;
        _movements = results[1] as List<InventoryMovementModel>;
        _summary = results[2] as Map<String, double>;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectDatePreset(String preset) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (preset == 'custom') {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2020),
        lastDate: DateTime(now.year + 1),
        initialDateRange: DateTimeRange(
          start: _startDate,
          end: _endDate.isAfter(today) ? today : _endDate,
        ),
      );
      if (picked == null) return;
      _datePreset = 'custom';
      _startDate = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _endDate = DateTime(picked.end.year, picked.end.month, picked.end.day, 23, 59, 59);
    } else {
      _datePreset = preset;
      switch (preset) {
        case 'today':
          _startDate = today;
          _endDate = DateTime(today.year, today.month, today.day, 23, 59, 59);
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
    await _loadData();
  }

  Future<void> _scanProductBarcode() async {
    final code = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => const BarcodeScannerScreen(
          title: 'Scan Produk untuk Audit Stok',
          continuousMode: false,
        ),
      ),
    );
    if (code == null || code.isEmpty || !mounted) return;
    final match = await DatabaseHelper.instance.findProductAndUnitByBarcode(code);
    if (!mounted) return;
    if (match != null && match.product.id != null) {
      setState(() => _selectedProductId = match.product.id);
      await _loadData();
    } else {
      _searchCtrl.text = code;
      await _loadData();
    }
  }

  ProductModel? get _selectedProduct {
    if (_selectedProductId == null) return null;
    for (final p in _products) {
      if (p.id == _selectedProductId) return p;
    }
    return null;
  }

  Future<void> _showRecordStockOutDialog(AuthProvider auth) async {
    final trackedProducts =
        _products.where((p) => p.id != null && p.managesStock).toList();
    if (trackedProducts.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Belum ada produk ber-stok yang bisa dicatat.')),
      );
      return;
    }
    int productId = (_selectedProductId != null &&
            trackedProducts.any((p) => p.id == _selectedProductId))
        ? _selectedProductId!
        : trackedProducts.first.id!;
    String reason = MovementTypes.damagedOut;
    bool moveToDamagedBucket = true;
    final qtyCtrl = TextEditingController(text: '1');
    final noteCtrl = TextEditingController();
    String? errMsg;
    bool saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Catat Stok Keluar (Rusak / Hilang / Dipakai)'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<int>(
                    initialValue: productId,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Pilih Produk',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => trackedProducts
                        .map((p) => Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Text(
                                '${p.name} (Stok: ${_fmtQty(p.stock)})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    items: trackedProducts
                        .map((p) => DropdownMenuItem<int>(
                              value: p.id!,
                              child: Text(
                                '${p.name} (${p.code}) • Sisa ${_fmtQty(p.stock)} ${p.baseUnit}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ))
                        .toList(),
                    onChanged: saving
                        ? null
                        : (v) {
                            if (v != null) setDlg(() => productId = v);
                          },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: reason,
                    isExpanded: true,
                    isDense: false,
                    itemHeight: null,
                    decoration: const InputDecoration(
                      labelText: 'Alasan Stok Keluar',
                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    ),
                    selectedItemBuilder: (_) => const [
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          'Barang Rusak / Pecah / Kadaluarsa',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          'Barang Hilang / Selisih Fisik',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          'Dipakai Keperluan Toko Sendiri',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    items: const [
                      DropdownMenuItem(
                        value: MovementTypes.damagedOut,
                        child: Text('Barang Rusak / Pecah / Kadaluarsa'),
                      ),
                      DropdownMenuItem(
                        value: MovementTypes.lostOut,
                        child: Text('Barang Hilang / Selisih Fisik'),
                      ),
                      DropdownMenuItem(
                        value: MovementTypes.internalOut,
                        child: Text('Dipakai Keperluan Toko Sendiri'),
                      ),
                    ],
                    onChanged: saving
                        ? null
                        : (v) => setDlg(() => reason = v ?? MovementTypes.damagedOut),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: qtyCtrl,
                    enabled: !saving,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Jumlah Keluar (Qty) *',
                    ),
                    onChanged: (_) {
                      if (errMsg != null) setDlg(() => errMsg = null);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    enabled: !saving,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Keterangan / Bukti Kejadian *',
                      hintText: 'Contoh: Botol bocor di rak / dipakai kasir',
                    ),
                    onChanged: (_) {
                      if (errMsg != null) setDlg(() => errMsg = null);
                    },
                  ),
                  if (reason == MovementTypes.damagedOut) ...[
                    const SizedBox(height: 6),
                    Material(
                      type: MaterialType.transparency,
                      child: CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: moveToDamagedBucket,
                        onChanged: saving
                            ? null
                            : (v) => setDlg(() => moveToDamagedBucket = v ?? false),
                        title: const Text(
                          'Simpan di hitungan Stok Rusak (untuk arsip fisik)',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ],
                  if (errMsg != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      errMsg!,
                      style: const TextStyle(fontSize: 12, color: AppTheme.accentRed),
                    ),
                  ],
                ],
              ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      final qty = double.tryParse(
                            qtyCtrl.text.trim().replaceAll(',', '.'),
                          ) ??
                          0.0;
                      final note = noteCtrl.text.trim();
                      if (qty <= 0) {
                        setDlg(() => errMsg = 'Jumlah harus lebih dari 0.');
                        return;
                      }
                      if (note.isEmpty) {
                        setDlg(() => errMsg = 'Keterangan wajib diisi.');
                        return;
                      }
                      setDlg(() {
                        saving = true;
                        errMsg = null;
                      });
                      try {
                        final prodProv = Provider.of<ProductProvider?>(context, listen: false);
                        final actor = auth.currentUser;
                        if (prodProv != null) {
                          await prodProv.recordStockOut(
                            productId: productId,
                            reasonCategory: reason,
                            qty: qty,
                            note: note,
                            moveToDamagedBucket: moveToDamagedBucket,
                            userId: actor?.id ?? 1,
                            userName: actor?.name ?? 'Admin',
                            userRole: actor?.role ?? '',
                          );
                        } else {
                          await DatabaseHelper.instance.recordProductStockOut(
                            productId: productId,
                            reasonCategory: reason,
                            qty: qty,
                            note: note,
                            moveToDamagedBucket: moveToDamagedBucket,
                            userId: actor?.id ?? 1,
                            userName: actor?.name ?? 'Admin',
                            userRole: actor?.role ?? '',
                          );
                        }
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (e) {
                        if (ctx.mounted) {
                          setDlg(() {
                            saving = false;
                            errMsg = e.toString().replaceFirst('Bad state: ', '');
                          });
                        }
                      }
                    },
              child: Text(saving ? 'Menyimpan...' : 'Simpan Mutasi'),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
    noteCtrl.dispose();

    if (saved == true && mounted) {
      await _loadData();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Mutasi stok keluar berhasil dicatat ke Kartu Stok.'),
            backgroundColor: AppTheme.success,
          ),
        );
      }
    }
  }

  ({Color color, IconData icon, String prefix}) _styleForMovement(
    InventoryMovementModel m,
  ) {
    if (m.bucket == 'quarantine' || m.bucket == 'damaged') {
      return (
        color: AppTheme.accentOrange,
        icon: Icons.report_problem_rounded,
        prefix: m.qtyDelta > 0 ? '+' : '',
      );
    }
    if (m.qtyDelta > 0) {
      return (
        color: AppTheme.primaryGreen,
        icon: Icons.south_west_rounded,
        prefix: '+',
      );
    }
    if (m.qtyDelta < 0) {
      final isPromo = m.movementType == MovementTypes.promoOut;
      return (
        color: isPromo ? Colors.pink : AppTheme.accentRed,
        icon: isPromo ? Icons.card_giftcard_rounded : Icons.north_east_rounded,
        prefix: '',
      );
    }
    return (
      color: AppTheme.textMuted,
      icon: Icons.remove_circle_outline_rounded,
      prefix: '',
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final canWriteStock = auth.hasPermission(AppPermissions.manageStock) ||
        auth.hasPermission(AppPermissions.manageProducts) ||
        auth.currentUser?.isOwnerOrAdmin == true;
    final selectedProd = _selectedProduct;
    double sumVal(String k) => (_summary[k] ?? 0.0);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kartu Stok & Audit Mutasi'),
        actions: [
          if (canWriteStock)
            TextButton.icon(
              onPressed: () => _showRecordStockOutDialog(auth),
              icon: const Icon(Icons.output_rounded, color: Colors.white, size: 18),
              label: const Text(
                'Catat Keluar',
                style: TextStyle(color: Colors.white, fontSize: 12.5),
              ),
            ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            _buildFilterCard(),
            const SizedBox(height: 12),
            if (selectedProd != null) ...[
              _buildSelectedProductBanner(selectedProd),
              const SizedBox(height: 12),
            ],
            _buildSummaryCard(sumVal),
            const SizedBox(height: 12),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Riwayat Keluar-Masuk (${_movements.length})',
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
                Text(
                  '${DateHelper.formatShort(_startDate)} - ${DateHelper.formatShort(_endDate)}',
                  style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_movements.isEmpty)
              Container(
                padding: const EdgeInsets.all(24),
                decoration: AppTheme.cardDecoration(),
                child: const Text(
                  'Belum ada pergerakan stok pada filter yang dipilih.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: AppTheme.textMuted, fontSize: 12.5),
                ),
              )
            else
              for (final m in _movements) _buildMovementCard(m),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterCard() {
    final safeSelectedProdId = _products.any((p) => p.id == _selectedProductId)
        ? _selectedProductId
        : null;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int?>(
                  key: ValueKey('filter_prod_${safeSelectedProdId}_${_products.length}'),
                  initialValue: safeSelectedProdId,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(
                    labelText: 'Filter Produk',
                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  selectedItemBuilder: (_) => [
                    const Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text('Semua Produk', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                    ..._products.map((p) => Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(
                            '${p.name} (Stok ${_fmtQty(p.stock)})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        )),
                  ],
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('Semua Produk'),
                    ),
                    ..._products.map((p) => DropdownMenuItem<int?>(
                          value: p.id,
                          child: Text(
                            '${p.name} (${p.code})',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        )),
                  ],
                  onChanged: (v) async {
                    setState(() => _selectedProductId = v);
                    await _loadData();
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: _scanProductBarcode,
                tooltip: 'Scan Barcode Produk',
                style: IconButton.styleFrom(
                  backgroundColor: AppTheme.primaryGreenSoft,
                  foregroundColor: AppTheme.primaryGreen,
                ),
                icon: const Icon(Icons.qr_code_scanner_rounded),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _searchCtrl,
            decoration: InputDecoration(
              hintText: 'Cari no. nota, SKU, atau alasan...',
              prefixIcon: const Icon(Icons.search_rounded, size: 19),
              isDense: true,
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        _loadData();
                      },
                    )
                  : null,
            ),
            onSubmitted: (_) => _loadData(),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final opt in const {
                'today': 'Hari Ini',
                'week': '7 Hari',
                'month': 'Bulan Ini',
                'custom': 'Pilih Tanggal',
              }.entries)
                ChoiceChip(
                  label: Text(
                    opt.value,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: _datePreset == opt.key ? Colors.white : AppTheme.textDark,
                    ),
                  ),
                  selected: _datePreset == opt.key,
                  selectedColor: AppTheme.primaryGreen,
                  onSelected: (_) => _selectDatePreset(opt.key),
                ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final cat in MovementAuditCategories.order) ...[
                  ChoiceChip(
                    label: Text(
                      MovementAuditCategories.label(cat),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _category == cat ? Colors.white : AppTheme.textDark,
                      ),
                    ),
                    selected: _category == cat,
                    selectedColor: AppTheme.accentIndigo,
                    onSelected: (_) async {
                      setState(() => _category = cat);
                      await _loadData();
                    },
                  ),
                  const SizedBox(width: 6),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedProductBanner(ProductModel p) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.primaryGreen.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.primaryGreen.withValues(alpha: 0.25)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${p.name} (${p.code})',
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
              ),
              Text(
                'Saldo Saat Ini • Stok Jual: ${_fmtQty(p.stock)} ${p.baseUnit}',
                style: const TextStyle(fontSize: 12, color: AppTheme.primaryGreen, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          if (p.quarantineStock > 0)
            _bucketChip('Karantina: ${_fmtQty(p.quarantineStock)} ${p.baseUnit}', AppTheme.accentOrange),
          if (p.damagedStock > 0)
            _bucketChip('Rusak: ${_fmtQty(p.damagedStock)} ${p.baseUnit}', AppTheme.accentRed),
        ],
      ),
    );
  }

  Widget _bucketChip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: color),
      ),
    );
  }

  Widget _buildSummaryCard(double Function(String) v) {
    final items = <(String, String, Color)>[
      ('Masuk (+)', _fmtQty(v('totalIn')), AppTheme.primaryGreen),
      ('Keluar (-)', _fmtQty(v('totalOut')), AppTheme.accentRed),
      ('Terjual Normal', _fmtQty(v('saleOut')), AppTheme.textDark),
      ('Promo Gratis', _fmtQty(v('promoOut')), Colors.pink),
      ('Rusak / Hilang', _fmtQty(v('damagedLost')), AppTheme.accentOrange),
      ('Dipakai Toko', _fmtQty(v('internalOut')), Colors.deepPurple),
      ('Retur Masuk (+)', _fmtQty(v('returnIn')), Colors.teal),
      ('Tukar Keluar (-)', _fmtQty(v('exchangeOut')), AppTheme.accentBlue),
      if (v('purchaseIn') > 0) ('Beli Masuk', _fmtQty(v('purchaseIn')), AppTheme.primaryGreen),
      if (v('opnameManualNet').abs() > 0.001)
        ('Opname / Edit', '${v('opnameManualNet') > 0 ? "+" : ""}${_fmtQty(v('opnameManualNet'))}', AppTheme.accentIndigo),
      if (v('transferOut') > 0) ('Kirim Cabang', _fmtQty(v('transferOut')), Colors.brown),
      if (v('promoDiscountTotal') > 0) ('Diskon Promo Rp', CurrencyHelper.format(v('promoDiscountTotal')), Colors.pink),
    ];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ringkasan Keluar-Masuk per Penyebab',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              final maxW = constraints.maxWidth;
              final cols = maxW >= 600 ? 4 : 2;
              final tileW = ((maxW - (8 * (cols - 1))) / cols).clamp(110.0, 240.0);
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: items.map((it) {
                  return Container(
                    width: tileW,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: it.$3.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: it.$3.withValues(alpha: 0.22)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          it.$1,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10.5, color: AppTheme.textSecondary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          it.$2,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold, color: it.$3),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMovementCard(InventoryMovementModel m) {
    final st = _styleForMovement(m);
    final qtyText = m.qtyDelta == 0 && m.bucket == 'none'
        ? '0'
        : '${st.prefix}${_fmtQty(m.qtyDelta)}';
    final isNonSellableBucket = m.bucket == 'quarantine' || m.bucket == 'damaged';
    final bucketDesc = isNonSellableBucket
        ? '${m.bucket == 'quarantine' ? 'Karantina' : 'Stok Rusak'}: ${_fmtQty(m.bucketBefore)} -> ${_fmtQty(m.bucketAfter)}'
        : 'Stok Jual: ${_fmtQty(m.stockBefore)} -> ${_fmtQty(m.stockAfter)}';

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: st.color.withValues(alpha: 0.12),
              child: Icon(st.icon, size: 18, color: st.color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${m.productName} • ${MovementTypes.label(m.movementType)}',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${m.referenceNumber.isNotEmpty ? "Ref: ${m.referenceNumber} • " : ""}$bucketDesc',
                    style: const TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                  ),
                  if (m.note.isNotEmpty)
                    Text(
                      m.note,
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textDark),
                    ),
                  Text(
                    '${m.userName} • ${DateHelper.formatFull(m.createdAt)}',
                    style: const TextStyle(fontSize: 10.5, color: AppTheme.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              qtyText,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 14.5,
                color: st.color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
