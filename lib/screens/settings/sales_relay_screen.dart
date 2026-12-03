import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../database/db_helper.dart';
import '../../database/sales_relay_dao.dart';
import '../../models/product.dart';
import '../../providers/auth_provider.dart';
import '../../services/sales_relay_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';

/// Halaman Admin (`KasirToko`) untuk menghubungkan toko ke Server Relay
/// (Cloudflare Worker + D1), memuat stok kanvas ke tim Sales Lapangan, menarik
/// setoran/kasbon/retur lapangan secara idempoten, dan menutup rute sales.
class SalesRelayScreen extends StatefulWidget {
  final SalesRelayDao? dao;
  final SalesRelayService? service;

  const SalesRelayScreen({
    super.key,
    this.dao,
    this.service,
  });

  @override
  State<SalesRelayScreen> createState() => _SalesRelayScreenState();
}

class _SalesRelayScreenState extends State<SalesRelayScreen> {
  late final SalesRelayDao _dao = widget.dao ?? SalesRelayDao();
  late final SalesRelayService _service =
      widget.service ?? SalesRelayService(dao: _dao);

  late final TextEditingController _storeIdCtrl = TextEditingController();
  late final TextEditingController _relayUrlCtrl = TextEditingController();
  late final TextEditingController _relayTokenCtrl = TextEditingController();

  bool _isLoading = true;
  bool _isBusy = false;
  SalesRelayConfig _config = const SalesRelayConfig();
  List<SalesVanLoadRow> _vanLoads = const [];
  List<SalesRelayAppliedEvent> _appliedEvents = const [];
  List<ProductModel> _products = const [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _storeIdCtrl.dispose();
    _relayUrlCtrl.dispose();
    _relayTokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final config = await _dao.getConfig();
      final loads = await _dao.getVanLoads();
      final events = await _dao.getAppliedEvents();
      final prods = await DatabaseHelper.instance.getProducts();
      if (!mounted) return;
      _storeIdCtrl.text = config.storeId;
      _relayUrlCtrl.text = config.relayUrl;
      _relayTokenCtrl.text = config.relayToken;
      setState(() {
        _config = config;
        _vanLoads = loads;
        _appliedEvents = events;
        _products = prods.where((p) => p.isActive && !p.isService).toList();
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  ({int id, String name}) _currentActor() {
    try {
      final user = Provider.of<AuthProvider>(context, listen: false).currentUser;
      return (id: user?.id ?? 1, name: user?.name ?? 'Admin');
    } catch (_) {
      return (id: 1, name: 'Admin');
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? AppTheme.accentRed : AppTheme.primaryGreen,
      ),
    );
  }

  Future<SalesRelayConfig?> _saveConfigFromInputs() async {
    final relayUrl = _relayUrlCtrl.text.trim();
    if (relayUrl.isNotEmpty) {
      final parsed = Uri.tryParse(relayUrl);
      if (parsed == null || !parsed.hasScheme || !parsed.hasAuthority) {
        _showSnack('Format URL Server Relay tidak valid.', isError: true);
        return null;
      }
    }
    final next = _config.copyWith(
      storeId: _storeIdCtrl.text.trim(),
      relayUrl: relayUrl,
      relayToken: _relayTokenCtrl.text.trim(),
    );
    await _dao.saveConfig(next);
    await _loadData();
    return next;
  }

  Future<void> _handleSaveConfig() async {
    setState(() => _isBusy = true);
    try {
      final saved = await _saveConfigFromInputs();
      if (saved != null) {
        _showSnack('Konfigurasi Relay Sales disimpan.');
      }
    } catch (e) {
      _showSnack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _handleSyncNow() async {
    setState(() => _isBusy = true);
    try {
      final cfg = await _saveConfigFromInputs();
      if (cfg == null) return;
      final actor = _currentActor();
      final result = await _service.syncFullWithRelay(
        cfg,
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack(result.message);
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showDispatchDialog() async {
    final candidates = _products.where((p) => p.stock > 0).toList();
    if (candidates.isEmpty) {
      _showSnack('Tidak ada produk ber-stok siap muat.', isError: true);
      return;
    }

    int? selectedId = candidates.first.id;
    final qtyCtrl = TextEditingController(text: '10');

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dCtx, setDState) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Muat Barang ke Mobil Sales'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<int>(
                    initialValue: selectedId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Pilih Produk Toko',
                      border: OutlineInputBorder(),
                    ),
                    items: candidates
                        .map(
                          (p) => DropdownMenuItem<int>(
                            value: p.id,
                            child: Text(
                              '${p.name} (Stok: ${p.stock.toStringAsFixed(0)} ${p.baseUnit})',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) => setDState(() => selectedId = val),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: qtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Jumlah Dimuat ke Sales',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dCtx).pop(true),
              child: const Text('Muat ke Sales'),
            ),
          ],
        ),
      ),
    );

    final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
    qtyCtrl.dispose();
    if (confirmed != true || selectedId == null || qty <= 0) return;

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      await _dao.dispatchLoadToSalesVan(
        [(productId: selectedId!, qty: qty)],
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack('Berhasil memuat $qty unit ke muatan Sales Lapangan.');
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _handleSettleRemainder() async {
    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      final restored = await _dao.settleUnsoldVanLoadToShelf(
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack(
        restored > 0
            ? 'Sisa $restored unit muatan dikembalikan ke stok toko.'
            : 'Tidak ada sisa muatan yang perlu dikembalikan.',
      );
    } catch (e) {
      _showSnack('$e', isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sinkron Sales Lapangan (Relay)'),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildConfigCard(),
                const SizedBox(height: 14),
                _buildVanLoadsCard(),
                const SizedBox(height: 14),
                _buildAppliedHistoryCard(),
              ],
            ),
    );
  }

  Widget _buildConfigCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Koneksi Cloudflare Worker + D1 Relay',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          const SizedBox(height: 4),
          Text(
            _config.lastSyncedAt != null
                ? 'Terakhir sinkron: ${DateHelper.formatFull(_config.lastSyncedAt!)} • Snapshot v${_config.lastSnapshotVersion}'
                : 'Sales lapangan tetap bisa bekerja offline meski HP Admin ini mati.',
            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _storeIdCtrl,
            decoration: const InputDecoration(
              labelText: 'ID Toko (Store ID)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _relayUrlCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'URL Worker Relay',
              hintText: 'https://kasirtoko-sales-relay.subdomain.workers.dev',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _relayTokenCtrl,
            decoration: const InputDecoration(
              labelText: 'Token Relay Toko',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: _isBusy ? null : _handleSyncNow,
                icon: const Icon(Icons.sync_rounded, size: 18),
                label: Text(_isBusy ? 'Memproses...' : 'Tarik Setoran & Terbitkan Snapshot'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _handleSaveConfig,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('Simpan Konfigurasi'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildVanLoadsCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              const Text(
                'Muatan Kanvas Sales Aktif',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ElevatedButton.icon(
                    onPressed: _isBusy ? null : _showDispatchDialog,
                    icon: const Icon(Icons.local_shipping_outlined, size: 17),
                    label: const Text('Muat Barang'),
                  ),
                  if (_vanLoads.any((l) => l.remainingQty > 0))
                    OutlinedButton.icon(
                      onPressed: _isBusy ? null : _handleSettleRemainder,
                      icon: const Icon(Icons.assignment_returned_outlined, size: 17),
                      label: const Text('Kembalikan Sisa'),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_vanLoads.isEmpty)
            const Text(
              'Belum ada muatan aktif di tim Sales Lapangan.',
              style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
            )
          else
            ..._vanLoads.map(
              (item) => Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          item.productName,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          CurrencyHelper.format(item.price),
                          style: const TextStyle(
                            color: AppTheme.primaryGreen,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Dimuat: ${item.loadedQty} ${item.unit} • Terjual: ${item.soldQty} • Sisa di Sales: ${item.remainingQty}',
                      style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAppliedHistoryCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Riwayat Event Sales Masuk',
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          const SizedBox(height: 8),
          if (_appliedEvents.isEmpty)
            const Text(
              'Belum ada transaksi lapangan yang disinkronkan.',
              style: TextStyle(fontSize: 12.5, color: AppTheme.textMuted),
            )
          else
            ..._appliedEvents.take(20).map(
              (ev) => Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ev.summary,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${ev.salespersonName} • ${ev.eventType} • ${DateHelper.formatFull(ev.appliedAt)}',
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
