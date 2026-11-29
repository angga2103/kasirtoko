import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../database/db_helper.dart';
import '../../models/product.dart';
import '../../models/promo.dart';
import '../../models/store_profile.dart';
import '../../providers/pos_provider.dart';
import '../../providers/product_provider.dart';
import '../../providers/settings_provider.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';

class PromoScreen extends StatefulWidget {
  const PromoScreen({super.key});

  @override
  State<PromoScreen> createState() => _PromoScreenState();
}

class _PromoScreenState extends State<PromoScreen> {
  List<PromoModel> _promos = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadPromos();
  }

  Future<void> _loadPromos() async {
    final list = await DatabaseHelper.instance.getActivePromos(includeInactive: true);
    if (!mounted) return;
    setState(() {
      _promos = list;
      _isLoading = false;
    });
  }

  Future<void> _syncPosPromos() async {
    try {
      await Provider.of<PosProvider>(context, listen: false).loadPromos();
    } catch (_) {
      // Safe when PromoScreen is opened/tested without PosProvider in tree.
    }
  }

  Future<void> _openPromoDialog({PromoModel? editing}) async {
    final productProv = Provider.of<ProductProvider>(context, listen: false);
    BusinessType bizType = BusinessType.general;
    try {
      bizType = Provider.of<SettingsProvider>(context, listen: false).businessType;
    } catch (_) {}

    final products = productProv.allProducts.where((p) => !p.isService).toList();
    final categoriesSet = <String>{
      ...productProv.categoriesForBusiness(bizType),
      ...products.map((p) => p.category.trim()).where((c) => c.isNotEmpty),
    };
    if (editing != null && editing.targetCategory.trim().isNotEmpty) {
      categoriesSet.add(editing.targetCategory.trim());
    }
    final categories = categoriesSet.toList()..sort();

    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PromoFormDialog(
        editing: editing,
        products: products,
        categories: categories,
      ),
    );
    if (saved == true && mounted) {
      await _loadPromos();
      await _syncPosPromos();
    }
  }

  String _typeLabel(String promoType) {
    switch (promoType) {
      case 'diskon_persen':
        return 'Diskon Persen (%)';
      case 'potongan_nominal':
        return 'Potongan Nominal (Rp)';
      case 'beli_x_gratis_y':
        return 'Beli X Gratis Y';
      default:
        return promoType;
    }
  }

  String _statusLabel(PromoModel p) {
    if (!p.isActive) return 'Nonaktif';
    if (!p.hasQuotaRemaining) return 'Kuota Habis';
    if (p.isRunning) return 'Aktif Berjalan';
    final now = DateTime.now();
    final startDay = DateTime(p.startDate.year, p.startDate.month, p.startDate.day);
    final endDay = DateTime(p.endDate.year, p.endDate.month, p.endDate.day, 23, 59, 59);
    if (now.isBefore(startDay)) return 'Terjadwal';
    if (now.isAfter(endDay)) return 'Berakhir';
    return 'Di Luar Jam Promo';
  }

  Color _statusColor(PromoModel p) {
    if (!p.isActive) return AppTheme.textMuted;
    if (!p.hasQuotaRemaining) return AppTheme.accentRed;
    if (p.isRunning) return AppTheme.primaryGreen;
    return AppTheme.accentOrange;
  }

  @override
  Widget build(BuildContext context) {
    final activeCount = _promos.where((p) => p.isRunning).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Kelola Promo & Diskon Otomatis'),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openPromoDialog(),
        icon: const Icon(Icons.add_rounded),
        label: const Text('Buat Promo'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _promos.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.local_offer_outlined, size: 64, color: Colors.grey.shade400),
                        const SizedBox(height: 12),
                        const Text(
                          'Belum ada promo terdaftar.\nTambahkan diskon otomatis, potongan nominal, atau Beli X Gratis Y.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: AppTheme.textMuted),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      color: AppTheme.primaryGreenSoft.withValues(alpha: 0.45),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'Total: ${_promos.length} promo • Berjalan saat ini: $activeCount',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.primaryGreen,
                            ),
                          ),
                          const Text(
                            'Promo aktif & auto-apply diterapkan otomatis di kasir Admin & Staff.',
                            style: TextStyle(fontSize: 11.5, color: AppTheme.textSecondary),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 900),
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 88),
                            itemCount: _promos.length,
                            itemBuilder: (context, index) {
                              final p = _promos[index];
                              final statusText = _statusLabel(p);
                              final statusColor = _statusColor(p);
                              String desc = '';
                              if (p.promoType == 'diskon_persen') {
                                final pct = p.discountValue == p.discountValue.truncateToDouble()
                                    ? p.discountValue.toInt().toString()
                                    : p.discountValue.toStringAsFixed(1);
                                desc = 'Diskon $pct%';
                              } else if (p.promoType == 'potongan_nominal') {
                                desc = 'Potongan ${CurrencyHelper.format(p.discountValue)}';
                              } else {
                                desc = 'Beli ${p.buyQty ?? 2} Gratis ${p.getQty ?? 1}';
                              }

                              String scopeText = 'Semua Belanja';
                              if (p.targetProductId != null) {
                                scopeText = 'Produk: ${p.targetProductName ?? "#${p.targetProductId}"}';
                              } else if (p.targetCategory.trim().isNotEmpty) {
                                scopeText = 'Kategori: ${p.targetCategory}';
                              }

                              return Container(
                                margin: const EdgeInsets.only(bottom: 10),
                                padding: const EdgeInsets.all(14),
                                decoration: AppTheme.cardDecoration(
                                  borderColor: p.isRunning
                                      ? AppTheme.primaryGreen.withValues(alpha: 0.45)
                                      : Colors.grey.shade300,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        CircleAvatar(
                                          radius: 20,
                                          backgroundColor:
                                              p.isRunning ? AppTheme.primaryGreenSoft : Colors.grey.shade200,
                                          child: Icon(
                                            Icons.local_offer_rounded,
                                            size: 20,
                                            color: p.isRunning ? AppTheme.primaryGreen : Colors.grey,
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                p.name,
                                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                              ),
                                              const SizedBox(height: 4),
                                              Wrap(
                                                spacing: 6,
                                                runSpacing: 4,
                                                children: [
                                                  _badge(p.effectiveCode, AppTheme.accentIndigo),
                                                  _badge(statusText, statusColor),
                                                  _badge('Prioritas ${p.priority}', AppTheme.textSecondary),
                                                  _badge(
                                                    p.isAutoApply ? 'Auto-Apply' : 'Manual Kasir',
                                                    p.isAutoApply ? AppTheme.primaryGreen : AppTheme.accentOrange,
                                                  ),
                                                  if (p.isStackable) _badge('Stackable', AppTheme.accentBlue),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        Switch(
                                          value: p.isActive,
                                          activeThumbColor: AppTheme.primaryGreen,
                                          onChanged: (val) async {
                                            await DatabaseHelper.instance.togglePromoActive(p.id!, val);
                                            await _loadPromos();
                                            await _syncPosPromos();
                                          },
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      '$desc • ${_typeLabel(p.promoType)}',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: p.isActive ? AppTheme.accentRed : AppTheme.textMuted,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 12,
                                      runSpacing: 4,
                                      children: [
                                        Text('Target: $scopeText', style: const TextStyle(fontSize: 12)),
                                        Text(
                                          p.minPurchase > 0
                                              ? 'Min. Belanja: ${CurrencyHelper.format(p.minPurchase)}'
                                              : 'Tanpa Min. Belanja',
                                          style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 12,
                                      runSpacing: 4,
                                      children: [
                                        Text(
                                          'Tanggal: ${DateHelper.formatShort(p.startDate)} – ${DateHelper.formatShort(p.endDate)}',
                                          style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                                        ),
                                        if (p.startTime.isNotEmpty && p.endTime.isNotEmpty)
                                          Text(
                                            'Jam: ${p.startTime}–${p.endTime}',
                                            style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                                          ),
                                        Text(
                                          p.usageQuota != null
                                              ? 'Kuota: ${p.usedCount}/${p.usageQuota}'
                                              : 'Dipakai: ${p.usedCount}x (Tanpa Kuota)',
                                          style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        TextButton.icon(
                                          icon: const Icon(Icons.edit_outlined, size: 17),
                                          label: const Text('Ubah'),
                                          onPressed: () => _openPromoDialog(editing: p),
                                        ),
                                        const SizedBox(width: 6),
                                        TextButton.icon(
                                          icon: const Icon(Icons.delete_outline, size: 17, color: AppTheme.accentRed),
                                          label: const Text('Hapus', style: TextStyle(color: AppTheme.accentRed)),
                                          onPressed: () async {
                                            final ok = await showDialog<bool>(
                                              context: context,
                                              builder: (dCtx) => AlertDialog(
                                                title: const Text('Hapus Promo?'),
                                                content: Text('Promo "${p.name}" akan dihapus permanen dari aturan kasir.'),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () => Navigator.pop(dCtx, false),
                                                    child: const Text('Batal'),
                                                  ),
                                                  ElevatedButton(
                                                    style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentRed),
                                                    onPressed: () => Navigator.pop(dCtx, true),
                                                    child: const Text('Hapus'),
                                                  ),
                                                ],
                                              ),
                                            );
                                            if (ok == true) {
                                              await DatabaseHelper.instance.deletePromo(p.id!);
                                              await _loadPromos();
                                              await _syncPosPromos();
                                            }
                                          },
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

class _PromoFormDialog extends StatefulWidget {
  final PromoModel? editing;
  final List<ProductModel> products;
  final List<String> categories;

  const _PromoFormDialog({
    this.editing,
    required this.products,
    required this.categories,
  });

  @override
  State<_PromoFormDialog> createState() => _PromoFormDialogState();
}

class _PromoFormDialogState extends State<_PromoFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameCtrl;
  late final TextEditingController _codeCtrl;
  late final TextEditingController _minPurchaseCtrl;
  late final TextEditingController _discountValCtrl;
  late final TextEditingController _buyQtyCtrl;
  late final TextEditingController _getQtyCtrl;
  late final TextEditingController _quotaCtrl;
  late final TextEditingController _priorityCtrl;

  late String _promoType;
  late String _targetScope; // 'all' | 'category' | 'product'
  int? _targetProductId;
  String? _targetCategory;
  late DateTime _startDate;
  late DateTime _endDate;
  TimeOfDay? _startTime;
  TimeOfDay? _endTime;
  late bool _isAutoApply;
  late bool _isStackable;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    final e = widget.editing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _codeCtrl = TextEditingController(text: e?.promoCode ?? '');
    _minPurchaseCtrl = TextEditingController(
      text: e != null ? e.minPurchase.toInt().toString() : '50000',
    );
    _discountValCtrl = TextEditingController(
      text: e != null && e.discountValue > 0 ? e.discountValue.toInt().toString() : '10',
    );
    _buyQtyCtrl = TextEditingController(text: (e?.buyQty ?? 2).toString());
    _getQtyCtrl = TextEditingController(text: (e?.getQty ?? 1).toString());
    _quotaCtrl = TextEditingController(text: e?.usageQuota?.toString() ?? '');
    _priorityCtrl = TextEditingController(text: (e?.priority ?? 10).toString());

    _promoType = e?.promoType ?? 'diskon_persen';
    if (e?.targetProductId != null) {
      _targetScope = 'product';
      _targetProductId = widget.products.any((p) => p.id == e!.targetProductId)
          ? e!.targetProductId
          : (widget.products.isNotEmpty ? widget.products.first.id : null);
    } else if (e != null && e.targetCategory.trim().isNotEmpty) {
      _targetScope = 'category';
      _targetCategory = e.targetCategory.trim();
    } else {
      _targetScope = 'all';
      _targetProductId = widget.products.isNotEmpty ? widget.products.first.id : null;
      _targetCategory = widget.categories.isNotEmpty ? widget.categories.first : null;
    }

    _startDate = e?.startDate ?? DateTime.now();
    _endDate = e?.endDate ?? DateTime.now().add(const Duration(days: 14));
    _startTime = _parseTod(e?.startTime ?? '');
    _endTime = _parseTod(e?.endTime ?? '');
    _isAutoApply = e?.isAutoApply ?? true;
    _isStackable = e?.isStackable ?? false;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _codeCtrl.dispose();
    _minPurchaseCtrl.dispose();
    _discountValCtrl.dispose();
    _buyQtyCtrl.dispose();
    _getQtyCtrl.dispose();
    _quotaCtrl.dispose();
    _priorityCtrl.dispose();
    super.dispose();
  }

  static TimeOfDay? _parseTod(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final parts = clean.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  static String _formatTod(TimeOfDay? tod) {
    if (tod == null) return '';
    return '${tod.hour.toString().padLeft(2, '0')}:${tod.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (!_formKey.currentState!.validate()) return;

    final name = _nameCtrl.text.trim();
    final minPurchase = double.tryParse(_minPurchaseCtrl.text.trim()) ?? 0.0;
    final discountVal = double.tryParse(_discountValCtrl.text.trim()) ?? 0.0;
    final buyQty = int.tryParse(_buyQtyCtrl.text.trim()) ?? 2;
    final getQty = int.tryParse(_getQtyCtrl.text.trim()) ?? 1;
    final quotaRaw = _quotaCtrl.text.trim();
    final usageQuota = quotaRaw.isEmpty ? null : int.tryParse(quotaRaw);
    final priority = int.tryParse(_priorityCtrl.text.trim()) ?? 10;

    if (_promoType == 'diskon_persen' && (discountVal <= 0 || discountVal > 100)) {
      setState(() => _errorMessage = 'Persentase diskon harus di antara 1% sampai 100%.');
      return;
    }
    if (_promoType == 'potongan_nominal' && discountVal <= 0) {
      setState(() => _errorMessage = 'Nominal potongan harus lebih dari Rp 0.');
      return;
    }
    if (_promoType == 'beli_x_gratis_y' && (buyQty < 1 || getQty < 1)) {
      setState(() => _errorMessage = 'Nilai Beli X dan Gratis Y minimal 1.');
      return;
    }
    if (_endDate.isBefore(DateTime(_startDate.year, _startDate.month, _startDate.day))) {
      setState(() => _errorMessage = 'Tanggal selesai tidak boleh sebelum tanggal mulai.');
      return;
    }
    if (_targetScope == 'product' && _targetProductId == null) {
      setState(() => _errorMessage = 'Pilih produk target terlebih dahulu.');
      return;
    }
    if (_targetScope == 'category' && (_targetCategory == null || _targetCategory!.isEmpty)) {
      setState(() => _errorMessage = 'Pilih kategori target terlebih dahulu.');
      return;
    }

    final selectedProduct = _targetScope == 'product'
        ? widget.products.where((p) => p.id == _targetProductId).firstOrNull
        : null;

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final model = PromoModel(
        id: widget.editing?.id,
        promoCode: _codeCtrl.text.trim().toUpperCase(),
        name: name,
        promoType: _promoType,
        minPurchase: minPurchase < 0 ? 0.0 : minPurchase,
        discountValue: _promoType == 'beli_x_gratis_y' ? 0.0 : discountVal,
        buyQty: _promoType == 'beli_x_gratis_y' ? buyQty : null,
        getQty: _promoType == 'beli_x_gratis_y' ? getQty : null,
        targetProductId: _targetScope == 'product' ? _targetProductId : null,
        targetProductName: selectedProduct?.name,
        targetCategory: _targetScope == 'category' ? (_targetCategory ?? '') : '',
        startDate: DateTime(_startDate.year, _startDate.month, _startDate.day),
        endDate: DateTime(_endDate.year, _endDate.month, _endDate.day, 23, 59, 59),
        startTime: _formatTod(_startTime),
        endTime: _formatTod(_endTime),
        usageQuota: usageQuota,
        usedCount: widget.editing?.usedCount ?? 0,
        priority: priority < 1 ? 1 : priority,
        isAutoApply: _isAutoApply,
        isStackable: _isStackable,
        isActive: widget.editing?.isActive ?? true,
      );

      if (widget.editing == null) {
        await DatabaseHelper.instance.insertPromo(model);
      } else {
        await DatabaseHelper.instance.updatePromo(model);
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isSaving = false;
        _errorMessage = 'Gagal menyimpan promo: $e';
      });
    }
  }

  List<Widget> _safeSelectedTexts(List<String> labels) {
    return labels
        .map(
          (label) => Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    const promoTypes = [
      ('diskon_persen', 'Diskon Persentase (%)'),
      ('potongan_nominal', 'Potongan Nominal (Rp)'),
      ('beli_x_gratis_y', 'Beli X Gratis Y (Bonus Barang)'),
    ];
    const targetScopes = [
      ('all', 'Semua Belanja'),
      ('category', 'Khusus Kategori'),
      ('product', 'Khusus Produk Tertentu'),
    ];

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      title: Text(widget.editing == null ? 'Buat Promo Baru' : 'Ubah Aturan Promo'),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 500,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_errorMessage != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.accentRedSoft,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppTheme.accentRed.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: const TextStyle(color: AppTheme.accentRed, fontSize: 12),
                  ),
                ),
              TextFormField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Nama Promo *',
                  hintText: 'Contoh: Diskon Akhir Pekan 10%',
                ),
                validator: (v) => v == null || v.trim().isEmpty ? 'Nama promo wajib diisi' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _codeCtrl,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Kode Promo (Opsional)',
                  hintText: 'Contoh: WEEKEND10',
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _promoType,
                isExpanded: true,
                isDense: false,
                itemHeight: null,
                decoration: const InputDecoration(labelText: 'Jenis Promo'),
                selectedItemBuilder: (_) => _safeSelectedTexts(promoTypes.map((e) => e.$2).toList()),
                items: promoTypes
                    .map((t) => DropdownMenuItem(value: t.$1, child: Text(t.$2)))
                    .toList(),
                onChanged: _isSaving
                    ? null
                    : (v) {
                        if (v != null) setState(() => _promoType = v);
                      },
              ),
              const SizedBox(height: 10),
              if (_promoType == 'beli_x_gratis_y')
                AppBreakpoints.buildResponsivePair(
                  minPairWidth: 360,
                  first: TextFormField(
                    controller: _buyQtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Beli Minimal (X) *'),
                  ),
                  second: TextFormField(
                    controller: _getQtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Gratis Barang (Y) *'),
                  ),
                )
              else
                TextFormField(
                  controller: _discountValCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(
                    labelText: _promoType == 'diskon_persen' ? 'Besar Diskon (%) *' : 'Nominal Potongan (Rp) *',
                    suffixText: _promoType == 'diskon_persen' ? '%' : null,
                    prefixText: _promoType == 'potongan_nominal' ? 'Rp ' : null,
                  ),
                ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _targetScope,
                isExpanded: true,
                isDense: false,
                itemHeight: null,
                decoration: const InputDecoration(labelText: 'Target Promo'),
                selectedItemBuilder: (_) => _safeSelectedTexts(targetScopes.map((e) => e.$2).toList()),
                items: targetScopes
                    .map((s) => DropdownMenuItem(value: s.$1, child: Text(s.$2)))
                    .toList(),
                onChanged: _isSaving
                    ? null
                    : (v) {
                        if (v != null) setState(() => _targetScope = v);
                      },
              ),
              if (_targetScope == 'category') ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: widget.categories.contains(_targetCategory)
                      ? _targetCategory
                      : (widget.categories.isNotEmpty ? widget.categories.first : null),
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(labelText: 'Pilih Kategori Target'),
                  selectedItemBuilder: (_) => _safeSelectedTexts(widget.categories),
                  items: widget.categories
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: _isSaving ? null : (v) => setState(() => _targetCategory = v),
                ),
              ],
              if (_targetScope == 'product') ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<int>(
                  initialValue: widget.products.any((p) => p.id == _targetProductId)
                      ? _targetProductId
                      : (widget.products.isNotEmpty ? widget.products.first.id : null),
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(labelText: 'Pilih Produk Target'),
                  selectedItemBuilder: (_) => _safeSelectedTexts(
                    widget.products.map((p) => '${p.name} (${CurrencyHelper.format(p.sellingPrice)})').toList(),
                  ),
                  items: widget.products
                      .map(
                        (p) => DropdownMenuItem<int>(
                          value: p.id,
                          child: Text('${p.name} (${CurrencyHelper.format(p.sellingPrice)})'),
                        ),
                      )
                      .toList(),
                  onChanged: _isSaving ? null : (v) => setState(() => _targetProductId = v),
                ),
              ],
              const SizedBox(height: 10),
              TextFormField(
                controller: _minPurchaseCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Minimal Pembelian (Rp)',
                  hintText: '0 jika tanpa syarat minimal belanja',
                ),
              ),
              const SizedBox(height: 10),
              AppBreakpoints.buildResponsivePair(
                minPairWidth: 360,
                first: TextFormField(
                  controller: _quotaCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Kuota Pemakaian',
                    hintText: 'Kosong = Tanpa batas',
                  ),
                ),
                second: TextFormField(
                  controller: _priorityCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Prioritas (1 = Tertinggi)',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              AppBreakpoints.buildResponsivePair(
                minPairWidth: 360,
                first: OutlinedButton.icon(
                  icon: const Icon(Icons.calendar_today_rounded, size: 16),
                  label: Text('Mulai: ${DateHelper.formatShort(_startDate)}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _isSaving
                      ? null
                      : () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: _startDate,
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2100),
                          );
                          if (picked != null && mounted) {
                            setState(() => _startDate = picked);
                          }
                        },
                ),
                second: OutlinedButton.icon(
                  icon: const Icon(Icons.event_rounded, size: 16),
                  label: Text('Selesai: ${DateHelper.formatShort(_endDate)}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  onPressed: _isSaving
                      ? null
                      : () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: _endDate,
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2100),
                          );
                          if (picked != null && mounted) {
                            setState(() => _endDate = picked);
                          }
                        },
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.schedule_rounded, size: 16),
                    label: Text(
                      _startTime == null ? 'Jam Mulai: Seharian' : 'Mulai: ${_formatTod(_startTime)}',
                    ),
                    onPressed: _isSaving
                        ? null
                        : () async {
                            final picked = await showTimePicker(
                              context: context,
                              initialTime: _startTime ?? const TimeOfDay(hour: 8, minute: 0),
                            );
                            if (picked != null && mounted) {
                              setState(() {
                                _startTime = picked;
                                _endTime ??= const TimeOfDay(hour: 22, minute: 0);
                              });
                            }
                          },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.schedule_outlined, size: 16),
                    label: Text(
                      _endTime == null ? 'Jam Selesai: Seharian' : 'Selesai: ${_formatTod(_endTime)}',
                    ),
                    onPressed: _isSaving
                        ? null
                        : () async {
                            final picked = await showTimePicker(
                              context: context,
                              initialTime: _endTime ?? const TimeOfDay(hour: 22, minute: 0),
                            );
                            if (picked != null && mounted) {
                              setState(() {
                                _endTime = picked;
                                _startTime ??= const TimeOfDay(hour: 0, minute: 0);
                              });
                            }
                          },
                  ),
                  if (_startTime != null || _endTime != null)
                    TextButton(
                      onPressed: () => setState(() {
                        _startTime = null;
                        _endTime = null;
                      }),
                      child: const Text('Reset Seharian'),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Terapkan Otomatis (Auto-Apply)', style: TextStyle(fontSize: 13)),
                subtitle: const Text('Aktif langsung saat syarat belanja terpenuhi', style: TextStyle(fontSize: 11)),
                value: _isAutoApply,
                onChanged: _isSaving ? null : (v) => setState(() => _isAutoApply = v),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Bisa Digabung (Stackable)', style: TextStyle(fontSize: 13)),
                subtitle: const Text('Dapat digabung dengan promo stackable lain', style: TextStyle(fontSize: 11)),
                value: _isStackable,
                onChanged: _isSaving ? null : (v) => setState(() => _isStackable = v),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        ElevatedButton.icon(
          onPressed: _isSaving ? null : _submit,
          icon: _isSaving
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.save_rounded, size: 17),
          label: Text(_isSaving ? 'Menyimpan...' : 'Simpan Promo'),
        ),
      ],
    );
  }
}
