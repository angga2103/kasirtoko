import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../database/db_helper.dart';
import '../../database/sales_relay_dao.dart';
import '../../models/product.dart';
import '../../providers/auth_provider.dart';
import '../../services/sales_relay_service.dart';
import '../../utils/app_theme.dart';
import '../../utils/currency_format.dart';
import '../../utils/date_format.dart';
import '../../utils/relay_url_validator.dart';

/// Halaman Admin POS untuk mengelola Multi-Sales Lapangan, Pairing Perangkat,
/// Alokasi & Transfer Muatan, Setoran Kas, Legacy Bucket, dan Rekonsiliasi.
class SalesRelayScreen extends StatefulWidget {
  final SalesRelayDao? dao;
  final SalesRelayService? service;

  const SalesRelayScreen({super.key, this.dao, this.service});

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
  late final TextEditingController _relayHmacSecretCtrl =
      TextEditingController();

  bool _isLoading = true;
  bool _isBusy = false;
  SalesRelayConfig _config = const SalesRelayConfig();
  List<SalesUserSummary> _salesUsers = const [];
  List<SalesDeviceRow> _devices = const [];
  List<SalesVanLoadRow> _vanLoads = const [];
  List<SalespersonKpiSummary> _kpiSummaries = const [];
  List<SalesRelayAppliedEvent> _appliedEvents = const [];
  List<ProductModel> _products = const [];

  /// `null` = semua sales, `0` = Legacy (`legacy:store`), `>0` = sales tertentu.
  int? _selectedSalesUserId;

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
    _relayHmacSecretCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final config = await _dao.getConfig();
      final salesUsers = await _dao.getActiveSalesUsers(includeInactive: true);
      final devices = await _dao.getSalesDevices();
      final loads = await _dao.getVanLoads();
      final kpis = await _dao.getSalespersonPerformanceSummaries();
      final events = await _dao.getAppliedEvents();
      final prods = await DatabaseHelper.instance.getProducts();
      if (!mounted) return;
      if (config.tokenRecoveryStatus.isNotEmpty) {
        _showSnack(config.tokenRecoveryStatus, isError: true);
      }

      _storeIdCtrl.text = config.storeId;
      _relayUrlCtrl.text = config.relayUrl;
      _relayTokenCtrl.text = config.relayToken;
      _relayHmacSecretCtrl.text = config.relayHmacSecret;

      final validSelected =
          _selectedSalesUserId == null ||
          _selectedSalesUserId == 0 ||
          salesUsers.any((u) => u.id == _selectedSalesUserId);

      setState(() {
        _config = config;
        _salesUsers = salesUsers;
        _devices = devices;
        _vanLoads = loads;
        _kpiSummaries = kpis;
        _appliedEvents = events;
        _products = prods;
        if (!validSelected) {
          _selectedSalesUserId = null;
        }
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      _showSnack('Gagal memuat data Relay Sales: $e', isError: true);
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
      final urlErr = RelayUrlValidator.validateOptionalHttpsInput(relayUrl);
      if (urlErr != null) {
        _showSnack(urlErr, isError: true);
        return null;
      }
    }
    final next = _config.copyWith(
      storeId: _storeIdCtrl.text.trim(),
      relayUrl: relayUrl,
      relayToken: _relayTokenCtrl.text.trim(),
      relayHmacSecret: _relayHmacSecretCtrl.text.trim(),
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

  Future<void> _handleRefreshDevices() async {
    setState(() => _isBusy = true);
    try {
      final cfg = await _saveConfigFromInputs();
      if (cfg == null) return;
      final count = await _service.syncDevicesFromRemote(cfg);
      await _loadData();
      _showSnack('Daftar perangkat diperbarui ($count perangkat ditemukan).');
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _handleGeneratePairingCode(SalesUserSummary sales) async {
    setState(() => _isBusy = true);
    try {
      final cfg = await _saveConfigFromInputs();
      if (cfg == null) return;
      final created = await _service.createPairingCode(
        cfg,
        salesUserId: sales.id,
        salespersonName: sales.name,
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Kode Pairing Sales'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Berikan kode ini kepada ${sales.name} untuk menghubungkan HP Sales:',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryGreenSoft,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppTheme.primaryGreen),
                  ),
                  child: SelectableText(
                    created.pairingCode,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 3,
                      color: AppTheme.primaryGreen,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'ID Toko: ${cfg.storeId}\n'
                  'Kode Perangkat: ${created.deviceCode}\n'
                  'Berlaku s/d: ${DateHelper.formatFull(created.expiresAt.toLocal())}\n'
                  '(Sekali pakai. Memasangkan HP baru akan otomatis mencabut HP lama milik ${sales.name}.)',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: created.pairingCode));
                _showSnack('Kode pairing disalin ke clipboard.');
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('Salin Kode'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _handleRevokeDevice(SalesDeviceRow device) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cabut Akses Perangkat?'),
        content: SingleChildScrollView(
          child: Text(
            'Perangkat "${device.deviceName}" (${device.deviceCode}) milik ${device.salespersonName} '
            'tidak akan bisa menarik snapshot atau mengirim transaksi baru.\n\n'
            'Data transaksi lokal di HP tersebut tidak akan dihapus.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.accentRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Cabut Akses'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _isBusy = true);
    try {
      final cfg = await _saveConfigFromInputs();
      if (cfg == null) return;
      final actor = _currentActor();
      if (cfg.isConfigured) {
        await _service.revokeRemoteDevice(
          cfg,
          deviceId: device.deviceId,
          actorUserId: actor.id,
          actorName: actor.name,
        );
      }
      await _dao.revokeSalesDevice(
        device.deviceId,
        actorUserId: actor.id,
        actorName: actor.name,
      );
      await _loadData();
      _showSnack(
        'Akses perangkat ${device.deviceCode} (${device.salespersonName}) dicabut.',
      );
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

    final activeSales = _salesUsers.where((u) => u.isActive).toList();
    int selectedSalesId;
    if (_selectedSalesUserId != null && _selectedSalesUserId! > 0) {
      selectedSalesId = _selectedSalesUserId!;
    } else if (activeSales.isNotEmpty) {
      selectedSalesId = activeSales.first.id;
    } else {
      selectedSalesId = 0;
    }

    var selectedProductId = candidates.first.id;
    final qtyCtrl = TextEditingController(text: '10');
    final opIdempKey = 'dispatch_${DateTime.now().microsecondsSinceEpoch}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Muat Barang ke Sales'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (activeSales.isNotEmpty) ...[
                  const Text(
                    'Sales Tujuan',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<int>(
                    value: selectedSalesId,
                    isExpanded: true,
                    items: activeSales
                        .map(
                          (u) => DropdownMenuItem<int>(
                            value: u.id,
                            child: Text(
                              '${u.name} (${u.username})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) {
                        setDialogState(() => selectedSalesId = v);
                      }
                    },
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.warning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Belum ada akun role Sales Lapangan terdaftar. Muatan akan masuk ke bucket Legacy (tim lapangan bersama).',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                const Text(
                  'Produk Gudang',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<int>(
                  value: selectedProductId,
                  isExpanded: true,
                  items: candidates
                      .map(
                        (p) => DropdownMenuItem<int>(
                          value: p.id,
                          child: Text(
                            '${p.name} (stok ${p.stock.toInt()})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) =>
                      setDialogState(() => selectedProductId = val),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Jumlah Muat (unit)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Muat ke Sales'),
            ),
          ],
        ),
      ),
    );

    final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
    qtyCtrl.dispose();
    final pickedProductId = selectedProductId;

    if (confirmed != true || pickedProductId == null || qty <= 0) {
      if (confirmed == true && qty <= 0) {
        _showSnack('Jumlah muat harus lebih dari 0.', isError: true);
      }
      return;
    }

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      await _dao.dispatchLoadToSalesVan(
        [(productId: pickedProductId, qty: qty)],
        salesUserId: selectedSalesId,
        idempotencyKey: opIdempKey,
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

  Future<void> _showTransferDialog() async {
    final activeSales = _salesUsers.where((u) => u.isActive).toList();
    if (activeSales.length < 2) {
      _showSnack(
        'Minimal diperlukan 2 akun Sales aktif untuk transfer stok antar-sales.',
        isError: true,
      );
      return;
    }

    final transferableLoads = _vanLoads
        .where((l) => l.salesUserId > 0 && l.remainingQty > 0)
        .toList();
    if (transferableLoads.isEmpty) {
      _showSnack('Belum ada stok di van Sales untuk ditransfer.', isError: true);
      return;
    }

    var fromSalesId =
        (_selectedSalesUserId != null &&
                _selectedSalesUserId! > 0 &&
                transferableLoads.any(
                  (l) => l.salesUserId == _selectedSalesUserId,
                ))
            ? _selectedSalesUserId!
            : transferableLoads.first.salesUserId;

    var toSalesId = activeSales
        .firstWhere((u) => u.id != fromSalesId, orElse: () => activeSales.first)
        .id;

    List<SalesVanLoadRow> sourceItems(int sid) => transferableLoads
        .where((l) => l.salesUserId == sid && l.remainingQty > 0)
        .toList();

    var currentSourceItems = sourceItems(fromSalesId);
    var selectedProductId = currentSourceItems.isNotEmpty
        ? currentSourceItems.first.productId
        : transferableLoads.first.productId;

    final qtyCtrl = TextEditingController(text: '1');
    final noteCtrl = TextEditingController();
    final opIdempKey = 'transfer_${DateTime.now().microsecondsSinceEpoch}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          currentSourceItems = sourceItems(fromSalesId);
          if (currentSourceItems.isNotEmpty &&
              !currentSourceItems.any((l) => l.productId == selectedProductId)) {
            selectedProductId = currentSourceItems.first.productId;
          }
          final toCandidates =
              activeSales.where((u) => u.id != fromSalesId).toList();
          if (toCandidates.isNotEmpty &&
              !toCandidates.any((u) => u.id == toSalesId)) {
            toSalesId = toCandidates.first.id;
          }

          return AlertDialog(
            title: const Text('Transfer Stok Antar-Sales'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Dari Sales Asal',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<int>(
                    value: fromSalesId,
                    isExpanded: true,
                    items: activeSales
                        .where((u) => sourceItems(u.id).isNotEmpty)
                        .map(
                          (u) => DropdownMenuItem<int>(
                            value: u.id,
                            child: Text(u.name, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setDialogState(() {
                          fromSalesId = val;
                        });
                      }
                    },
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Ke Sales Tujuan',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<int>(
                    value: toSalesId,
                    isExpanded: true,
                    items: toCandidates
                        .map(
                          (u) => DropdownMenuItem<int>(
                            value: u.id,
                            child: Text(u.name, overflow: TextOverflow.ellipsis),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setDialogState(() => toSalesId = val);
                      }
                    },
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Barang',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<int>(
                    value: currentSourceItems.isNotEmpty
                        ? selectedProductId
                        : null,
                    isExpanded: true,
                    items: currentSourceItems
                        .map(
                          (l) => DropdownMenuItem<int>(
                            value: l.productId,
                            child: Text(
                              '${l.productName} (sisa ${l.remainingQty})',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setDialogState(() => selectedProductId = val);
                      }
                    },
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: qtyCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Jumlah Transfer (unit)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Catatan (opsional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: currentSourceItems.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: const Text('Transfer'),
              ),
            ],
          );
        },
      ),
    );

    final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
    final note = noteCtrl.text.trim();
    qtyCtrl.dispose();
    noteCtrl.dispose();

    if (confirmed != true) return;
    if (qty <= 0) {
      _showSnack('Jumlah transfer harus > 0.', isError: true);
      return;
    }

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      await _dao.transferVanStockBetweenSales(
        fromSalesUserId: fromSalesId,
        toSalesUserId: toSalesId,
        items: [(productId: selectedProductId, qty: qty)],
        note: note,
        idempotencyKey: opIdempKey,
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack('Berhasil mentransfer $qty unit antar-sales tanpa mengubah stok gudang.');
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showDiscrepancyDialog() async {
    final activeLoads = _vanLoads.where((l) => l.remainingQty > 0).toList();
    if (activeLoads.isEmpty) {
      _showSnack('Tidak ada stok tersisa di muatan Sales.', isError: true);
      return;
    }

    var selectedLoad = (_selectedSalesUserId != null &&
            activeLoads.any((l) => l.salesUserId == _selectedSalesUserId))
        ? activeLoads.firstWhere((l) => l.salesUserId == _selectedSalesUserId)
        : activeLoads.first;
    var selectedType = VanDiscrepancyType.damaged;
    var movePhysical = true;
    final qtyCtrl = TextEditingController(text: '1');
    final noteCtrl = TextEditingController();
    final opIdempKey = 'disc_${DateTime.now().microsecondsSinceEpoch}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Catat Barang Rusak / Hilang'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButtonFormField<String>(
                  value: '${selectedLoad.salesUserId}:${selectedLoad.productId}',
                  isExpanded: true,
                  items: activeLoads
                      .map(
                        (l) => DropdownMenuItem<String>(
                          value: '${l.salesUserId}:${l.productId}',
                          child: Text(
                            '${l.salespersonName} — ${l.productName} (${l.remainingQty})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    final match = activeLoads.firstWhere(
                      (l) => '${l.salesUserId}:${l.productId}' == val,
                    );
                    setDialogState(() => selectedLoad = match);
                  },
                  decoration: const InputDecoration(
                    labelText: 'Sales & Produk',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<VanDiscrepancyType>(
                  value: selectedType,
                  isExpanded: true,
                  items: VanDiscrepancyType.values
                      .map(
                        (t) => DropdownMenuItem<VanDiscrepancyType>(
                          value: t,
                          child: Text(t.label, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setDialogState(() => selectedType = val);
                    }
                  },
                  decoration: const InputDecoration(
                    labelText: 'Jenis Selisih',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: qtyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Jumlah (unit)',
                    border: OutlineInputBorder(),
                  ),
                ),
                if (selectedType == VanDiscrepancyType.damaged) ...[
                  const SizedBox(height: 6),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: movePhysical,
                    onChanged: (v) =>
                        setDialogState(() => movePhysical = v ?? true),
                    title: const Text(
                      'Fisik barang rusak diserahkan ke gudang rusak',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: noteCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Keterangan',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );

    final qty = int.tryParse(qtyCtrl.text.trim()) ?? 0;
    final note = noteCtrl.text.trim();
    qtyCtrl.dispose();
    noteCtrl.dispose();

    if (confirmed != true) return;
    if (qty <= 0) {
      _showSnack('Jumlah harus lebih dari 0.', isError: true);
      return;
    }

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      await _dao.recordVanStockDiscrepancy(
        salesUserId: selectedLoad.salesUserId,
        productId: selectedLoad.productId,
        qty: qty,
        type: selectedType,
        moveDamagedPhysicalToWarehouse: movePhysical,
        note: note,
        idempotencyKey: opIdempKey,
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack(
        '${selectedType.label} dicatat untuk ${selectedLoad.salespersonName} ($qty unit).',
      );
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showHandoverDialog() async {
    final pendingLoads = _vanLoads.where((l) => l.hasPendingHandover).toList();
    if (pendingLoads.isEmpty) {
      _showSnack('Tidak ada retur fisik dari lapangan yang menunggu serah terima.');
      return;
    }

    final salesIdsWithPending = <int>{
      for (final l in pendingLoads) l.salesUserId,
    }.toList()
      ..sort();

    var targetSalesId =
        (_selectedSalesUserId != null &&
                salesIdsWithPending.contains(_selectedSalesUserId))
            ? _selectedSalesUserId!
            : salesIdsWithPending.first;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final rows = pendingLoads
              .where((l) => l.salesUserId == targetSalesId)
              .toList();
          final goodTotal = rows.fold<int>(
            0,
            (s, r) => s + r.returnedGoodPendingQty,
          );
          final damagedTotal = rows.fold<int>(
            0,
            (s, r) => s + r.returnedDamagedPendingQty,
          );

          return AlertDialog(
            title: const Text('Konfirmasi Serah Fisik Retur'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<int>(
                    value: targetSalesId,
                    isExpanded: true,
                    items: salesIdsWithPending.map((id) {
                      final name = pendingLoads
                          .firstWhere((l) => l.salesUserId == id)
                          .salespersonName;
                      return DropdownMenuItem<int>(
                        value: id,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      );
                    }).toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => targetSalesId = v);
                    },
                    decoration: const InputDecoration(
                      labelText: 'Pilih Sales',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Barang retur layak jual masuk stok gudang: $goodTotal unit\n'
                    'Barang retur rusak masuk catatan gudang rusak: $damagedTotal unit',
                    style: const TextStyle(fontSize: 13),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Batal'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Konfirmasi Terima Fisik'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true) return;
    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      final res = await _dao.confirmReturnHandover(
        salesUserId: targetSalesId,
        idempotencyKey: 'handover_${DateTime.now().microsecondsSinceEpoch}',
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack(
        'Serah terima retur dikonfirmasi: ${res.goodConfirmed} layak jual ke gudang, ${res.damagedConfirmed} rusak.',
      );
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showReassignLegacyDialog() async {
    final activeSales = _salesUsers.where((u) => u.isActive).toList();
    if (activeSales.isEmpty) {
      _showSnack(
        'Buat minimal 1 karyawan dengan role Sales Lapangan terlebih dahulu.',
        isError: true,
      );
      return;
    }

    var targetSalesId = activeSales.first.id;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Pindahkan Stok Legacy ke Sales'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Seluruh sisa muatan Legacy (ID 0) akan dipindahkan ke bucket Sales terpilih agar dikelola sebagai muatan Multi-Sales.',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  value: targetSalesId,
                  isExpanded: true,
                  items: activeSales
                      .map(
                        (u) => DropdownMenuItem<int>(
                          value: u.id,
                          child: Text(
                            '${u.name} (${u.username})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => targetSalesId = v);
                  },
                  decoration: const InputDecoration(
                    labelText: 'Sales Penerima',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Pindahkan'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      final moved = await _dao.reassignLegacyVanLoad(
        targetSalesUserId: targetSalesId,
        idempotencyKey: 'legacy_move_${DateTime.now().microsecondsSinceEpoch}',
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack('Berhasil memindahkan $moved unit stok Legacy ke Sales.');
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showCashDepositDialog({
    required int salesUserId,
    required String salespersonName,
    required double suggestedAmount,
  }) async {
    final amountCtrl = TextEditingController(
      text: suggestedAmount > 0 ? suggestedAmount.toStringAsFixed(0) : '',
    );
    final noteCtrl = TextEditingController();
    var paymentMethod = 'tunai';
    final opIdempKey = 'deposit_${DateTime.now().microsecondsSinceEpoch}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Terima Setoran — $salespersonName'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Saldo uang Sales diperkirakan: ${CurrencyHelper.format(suggestedAmount)}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Nominal Setoran (Rp)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: paymentMethod,
                  isExpanded: true,
                  items: const [
                    DropdownMenuItem(value: 'tunai', child: Text('Tunai')),
                    DropdownMenuItem(
                      value: 'transfer',
                      child: Text('Transfer Bank'),
                    ),
                  ],
                  onChanged: (v) {
                    if (v != null) setDialogState(() => paymentMethod = v);
                  },
                  decoration: const InputDecoration(
                    labelText: 'Metode Setoran',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Catatan Setoran',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Catat Setoran'),
            ),
          ],
        ),
      ),
    );

    final amount = double.tryParse(amountCtrl.text.trim()) ?? 0;
    final note = noteCtrl.text.trim();
    amountCtrl.dispose();
    noteCtrl.dispose();

    if (confirmed != true) return;
    if (amount <= 0) {
      _showSnack('Nominal setoran harus lebih dari 0.', isError: true);
      return;
    }

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      await _dao.recordSalesCashDeposit(
        salesUserId: salesUserId,
        amount: amount,
        paymentMethod: paymentMethod,
        note: note,
        idempotencyKey: opIdempKey,
        userId: actor.id,
        userName: actor.name,
      );
      await _loadData();
      _showSnack(
        'Setoran ${CurrencyHelper.format(amount)} dari $salespersonName dicatat.',
      );
    } catch (e) {
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _handleSettleRemainder({int? explicitSalesUserId}) async {
    int targetSalesId;
    if (explicitSalesUserId != null) {
      targetSalesId = explicitSalesUserId;
    } else if (_selectedSalesUserId != null) {
      targetSalesId = _selectedSalesUserId!;
    } else {
      final withStock = _vanLoads
          .where((l) => l.remainingQty > 0 || l.hasPendingHandover)
          .toList();
      final uniqueIds = <int>{for (final l in withStock) l.salesUserId}.toList()
        ..sort();
      if (uniqueIds.isEmpty) {
        _showSnack('Tidak ada sisa muatan yang perlu dikembalikan.');
        return;
      }
      if (uniqueIds.length == 1) {
        targetSalesId = uniqueIds.first;
      } else {
        var picked = uniqueIds.first;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, setDialogState) => AlertDialog(
              title: const Text('Pilih Sales untuk Kembalikan Sisa'),
              content: SingleChildScrollView(
                child: DropdownButtonFormField<int>(
                  value: picked,
                  isExpanded: true,
                  items: uniqueIds.map((id) {
                    final name = withStock
                        .firstWhere((l) => l.salesUserId == id)
                        .salespersonName;
                    return DropdownMenuItem<int>(
                      value: id,
                      child: Text(name, overflow: TextOverflow.ellipsis),
                    );
                  }).toList(),
                  onChanged: (v) {
                    if (v != null) setDialogState(() => picked = v);
                  },
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Batal'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Kembalikan ke Gudang'),
                ),
              ],
            ),
          ),
        );
        if (ok != true) return;
        targetSalesId = picked;
      }
    }

    setState(() => _isBusy = true);
    try {
      final actor = _currentActor();
      final restored = await _dao.settleUnsoldVanLoadToShelf(
        salesUserId: targetSalesId,
        idempotencyKey: 'settle_${targetSalesId}_${DateTime.now().microsecondsSinceEpoch}',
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
      _showSnack(e.toString().replaceFirst('Bad state: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _showReconciliationDialog() async {
    setState(() => _isBusy = true);
    try {
      final report = await _dao.reconcileAllStockTotals(
        salesUserId: _selectedSalesUserId,
      );
      if (!mounted) return;
      setState(() => _isBusy = false);

      final prodNames = <int, String>{
        for (final p in _products)
          if (p.id != null) p.id!: p.name,
        for (final e in report.vanEntries) e.productId: e.productName,
      };

      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Rekonsiliasi Stok Global'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: report.allBalanced
                        ? AppTheme.primaryGreenSoft
                        : AppTheme.accentRedSoft,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    report.allBalanced
                        ? 'Semua bucket van (${report.vanEntries.length} entri) cocok 100% dengan ledger mutasi.'
                        : '${report.unbalancedEntries.length} entri memiliki selisih antara sisa van dan ledger mutasi!',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: report.allBalanced
                          ? AppTheme.primaryGreen
                          : AppTheme.accentRed,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (report.vanEntries.isEmpty)
                  const Text(
                    'Belum ada riwayat muatan kanvas yang direkonsiliasi.',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  )
                else ...[
                  const Text(
                    'Ringkasan Gudang vs Total Van:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  ...report.totalVanRemainingByProduct.entries.map((entry) {
                    final pid = entry.key;
                    final vanQty = entry.value;
                    final whQty =
                        report.warehouseSellableStockByProduct[pid] ?? 0;
                    final total =
                        report.totalSellableStockByProduct[pid] ??
                        (whQty + vanQty);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${prodNames[pid] ?? "Produk #$pid"}: Gudang ${whQty.toStringAsFixed(0)} + Van $vanQty = Total ${total.toStringAsFixed(0)}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    );
                  }),
                  const SizedBox(height: 10),
                  const Text(
                    'Detail Bucket Sales:',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  ...report.vanEntries.map(
                    (e) => Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.lightGreyBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: e.isBalanced
                              ? AppTheme.borderLight
                              : AppTheme.accentRed,
                        ),
                      ),
                      child: Text(
                        '${e.salespersonName} — ${e.productName}\n'
                        'Tercatat: ${e.recordedRemainingQty} | Ledger: ${e.ledgerNetQty} '
                        '${e.isBalanced ? "(Cocok)" : "(Selisih ${e.discrepancyDelta})"}\n'
                        'Muat:${e.dispatchedQty} Jual:${e.soldQty} Tukar:${e.exchangeOutQty} '
                        'Rusak:${e.damagedOutQty} Hilang:${e.lostOutQty}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _isBusy = false);
      _showSnack('$e', isError: true);
    }
  }

  List<SalesVanLoadRow> get _filteredLoads {
    if (_selectedSalesUserId == null) return _vanLoads;
    return _vanLoads
        .where((l) => l.salesUserId == _selectedSalesUserId)
        .toList();
  }

  List<SalespersonKpiSummary> get _filteredKpis {
    if (_selectedSalesUserId == null) return _kpiSummaries;
    return _kpiSummaries
        .where((k) => k.salesUserId == _selectedSalesUserId)
        .toList();
  }

  List<SalesRelayAppliedEvent> get _filteredEvents {
    if (_selectedSalesUserId == null) return _appliedEvents;
    return _appliedEvents
        .where((e) => e.salesUserId == _selectedSalesUserId)
        .toList();
  }

  List<SalesVanLoadRow> get _legacyRemainingLoads => _vanLoads
      .where(
        (l) =>
            l.salesUserId == 0 && (l.remainingQty > 0 || l.hasPendingHandover),
      )
      .toList();

  Widget _buildConfigCard() {
    final syncedLabel = _config.lastSyncedAt == null
        ? 'Belum pernah sinkron'
        : DateHelper.formatFull(_config.lastSyncedAt!);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Konfigurasi Relay Server',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _config.isConfigured
                      ? AppTheme.primaryGreenSoft
                      : AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _config.isConfigured ? 'Siap Sinkron' : 'Belum Dikonfigurasi',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _config.isConfigured
                        ? AppTheme.primaryGreen
                        : AppTheme.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Snapshot v${_config.lastSnapshotVersion} • Terakhir: $syncedLabel',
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
            decoration: const InputDecoration(
              labelText: 'URL Server Relay (Cloudflare Worker)',
              hintText: 'https://kasirtoko-sales-relay.subdomain.workers.dev',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _relayTokenCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Token Relay Admin',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _relayHmacSecretCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Secret HMAC Relay Admin (Otomatis / Opsional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _handleSaveConfig,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('Simpan Pengaturan'),
              ),
              ElevatedButton.icon(
                onPressed: _isBusy ? null : _handleSyncNow,
                icon: const Icon(Icons.sync, size: 18),
                label: const Text('Sinkron & Terbitkan Snapshot'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLegacyBanner() {
    final legacy = _legacyRemainingLoads;
    if (legacy.isEmpty) return const SizedBox.shrink();

    final totalUnits = legacy.fold<int>(0, (s, l) => s + l.remainingQty);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.warning),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.warning_amber_rounded, color: AppTheme.accentOrange),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Muatan Legacy (ID 0): masih tersisa $totalUnits unit dari mode pra-Multi-Sales.',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Pindahkan stok Legacy ke salah satu Sales Lapangan aktif atau kembalikan sisanya ke rak gudang.',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: _isBusy ? null : _showReassignLegacyDialog,
                icon: const Icon(Icons.drive_file_move_outline, size: 16),
                label: const Text('Pindahkan ke Sales'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy
                    ? null
                    : () => _handleSettleRemainder(explicitSalesUserId: 0),
                icon: const Icon(Icons.inventory_outlined, size: 16),
                label: const Text('Kembalikan Legacy ke Gudang'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSalesAndDevicesCard() {
    final hasLegacy = _vanLoads.any((l) => l.salesUserId == 0);
    final visibleUsers = _selectedSalesUserId == null
        ? _salesUsers
        : _salesUsers.where((u) => u.id == _selectedSalesUserId).toList();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                'Sales Lapangan & Perangkat',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              OutlinedButton.icon(
                onPressed: (_isBusy || !_config.isConfigured)
                    ? null
                    : _handleRefreshDevices,
                icon: const Icon(Icons.devices_outlined, size: 16),
                label: const Text('Refresh Perangkat'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Semua Sales'),
                selected: _selectedSalesUserId == null,
                onSelected: (_) => setState(() => _selectedSalesUserId = null),
              ),
              ..._salesUsers.map((u) {
                final activeDev = _devices
                    .where((d) => d.salesUserId == u.id && d.isActive)
                    .length;
                final remQty = _vanLoads
                    .where((l) => l.salesUserId == u.id)
                    .fold<int>(0, (s, l) => s + l.remainingQty);
                return ChoiceChip(
                  label: Text('${u.name} ($remQty u • $activeDev HP)'),
                  selected: _selectedSalesUserId == u.id,
                  onSelected: (_) => setState(() => _selectedSalesUserId = u.id),
                );
              }),
              if (hasLegacy)
                ChoiceChip(
                  label: const Text('Legacy (ID 0)'),
                  selected: _selectedSalesUserId == 0,
                  onSelected: (_) => setState(() => _selectedSalesUserId = 0),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_salesUsers.isEmpty)
            const Text(
              'Belum ada karyawan ber-role Sales Lapangan. Tambahkan user role `sales` di menu Manajemen Karyawan.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            )
          else if (visibleUsers.isEmpty)
            const Text(
              'Filter sedang menampilkan bucket Legacy (ID 0).',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            )
          else
            ...visibleUsers.map((sales) {
              final salesDevices = _devices
                  .where((d) => d.salesUserId == sales.id)
                  .toList();
              return Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.borderLight),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              sales.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            Text(
                              '@${sales.username}${sales.phone.isNotEmpty ? " • ${sales.phone}" : ""}'
                              '${sales.isActive ? "" : " • NONAKTIF"}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ],
                        ),
                        ElevatedButton.icon(
                          onPressed: (_isBusy || !sales.isActive)
                              ? null
                              : () => _handleGeneratePairingCode(sales),
                          icon: const Icon(Icons.qr_code_2, size: 16),
                          label: const Text('Buat Kode Pairing'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (salesDevices.isEmpty)
                      const Text(
                        'Belum ada perangkat dipasangkan.',
                        style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                      )
                    else
                      ...salesDevices.map((dev) {
                        final seen = dev.lastSeenAt == null
                            ? 'Belum sinkron'
                            : DateHelper.formatFull(dev.lastSeenAt!.toLocal());
                        return Container(
                          width: double.infinity,
                          margin: const EdgeInsets.only(top: 6),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: dev.isActive
                                  ? AppTheme.primaryGreen.withValues(alpha: 0.4)
                                  : AppTheme.accentRed.withValues(alpha: 0.4),
                            ),
                          ),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${dev.deviceName} (${dev.deviceCode})',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    'Status: ${dev.isActive ? "Aktif" : "Dicabut (Revoked)"} • Terakhir aktif: $seen',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: dev.isActive
                                          ? AppTheme.primaryGreen
                                          : AppTheme.accentRed,
                                    ),
                                  ),
                                ],
                              ),
                              if (dev.isActive)
                                TextButton.icon(
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppTheme.accentRed,
                                  ),
                                  onPressed: _isBusy
                                      ? null
                                      : () => _handleRevokeDevice(dev),
                                  icon: const Icon(Icons.block, size: 15),
                                  label: const Text('Cabut Akses'),
                                ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildKpiSummaryCard() {
    final kpis = _filteredKpis;
    if (kpis.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Ringkasan Muatan & Setoran Sales',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          ...kpis.map(
            (k) => Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.lightGreyBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppTheme.borderLight),
              ),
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
                        k.salespersonName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      if (!k.isLegacyBucket)
                        OutlinedButton.icon(
                          onPressed: _isBusy
                              ? null
                              : () => _showCashDepositDialog(
                                    salesUserId: k.salesUserId,
                                    salespersonName: k.salespersonName,
                                    suggestedAmount: k.cashHeldBySales > 0
                                        ? k.cashHeldBySales
                                        : 0,
                                  ),
                          icon: const Icon(Icons.payments_outlined, size: 15),
                          label: const Text('Terima Setoran'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 6,
                    children: [
                      _miniStat('Sisa Van', '${k.totalRemainingUnits} u'),
                      _miniStat(
                        'Nilai Van',
                        CurrencyHelper.format(k.vanValueSelling),
                      ),
                      _miniStat(
                        'Omzet',
                        CurrencyHelper.format(k.totalSalesAmount),
                      ),
                      _miniStat(
                        'Kredit/Kasbon',
                        CurrencyHelper.format(k.creditSalesAmount),
                      ),
                      _miniStat(
                        'Wajib Setor',
                        CurrencyHelper.format(k.estimatedCashDeposit),
                      ),
                      _miniStat(
                        'Disetor',
                        CurrencyHelper.format(k.totalDeposited),
                      ),
                      _miniStat(
                        'Dipegang Sales',
                        CurrencyHelper.format(k.cashHeldBySales),
                      ),
                      if (k.damagedUnits > 0 || k.lostUnits > 0)
                        _miniStat(
                          'Rusak/Hilang',
                          '${k.damagedUnits}/${k.lostUnits}',
                        ),
                      if (k.reconciliationDeltaUnits != 0)
                        _miniStat(
                          'Selisih Stok',
                          '${k.reconciliationDeltaUnits}',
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

  Widget _miniStat(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Text(
        '$label: $value',
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _buildVanLoadCard() {
    final loads = _filteredLoads;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Muatan Kanvas Sales Aktif',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: _isBusy ? null : _showDispatchDialog,
                icon: const Icon(Icons.add_box_outlined, size: 16),
                label: const Text('Muat Barang'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _showTransferDialog,
                icon: const Icon(Icons.swap_horiz, size: 16),
                label: const Text('Transfer Antar-Sales'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _showDiscrepancyDialog,
                icon: const Icon(Icons.report_problem_outlined, size: 16),
                label: const Text('Catat Rusak/Hilang'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _showHandoverDialog,
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('Serah Fisik Retur'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : () => _handleSettleRemainder(),
                icon: const Icon(Icons.assignment_return_outlined, size: 16),
                label: const Text('Kembalikan Sisa'),
              ),
              OutlinedButton.icon(
                onPressed: _isBusy ? null : _showReconciliationDialog,
                icon: const Icon(Icons.balance, size: 16),
                label: const Text('Rekonsiliasi Global'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (loads.isEmpty)
            const Text(
              'Belum ada barang dimuat ke Sales Lapangan.',
              style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
            )
          else
            ...loads.map(
              (item) => Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.lightGreyBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.productName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Sisa ${item.remainingQty}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryGreen,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Sales: ${item.salespersonName} • Kode: ${item.productCode} • '
                      'Dimuat: ${item.loadedQty} • Terjual: ${item.soldQty} • '
                      'Harga: ${CurrencyHelper.format(item.price)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                    ),
                    if (item.hasPendingHandover)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Menunggu serah fisik retur: ${item.returnedGoodPendingQty} baik, ${item.returnedDamagedPendingQty} rusak',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.accentOrange,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAppliedEventsCard() {
    final events = _filteredEvents;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Riwayat Sinkronisasi Sales',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          if (events.isEmpty)
            const Text(
              'Belum ada transaksi/event dari HP Sales yang masuk.',
              style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
            )
          else
            ...events.take(20).map(
              (ev) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${ev.salespersonName}: ${ev.summary}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '${ev.eventType} • ${DateHelper.formatFull(ev.appliedAt)}',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sinkron Sales Lapangan (Relay)')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadData,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _buildConfigCard(),
                  const SizedBox(height: 16),
                  _buildLegacyBanner(),
                  _buildSalesAndDevicesCard(),
                  const SizedBox(height: 16),
                  _buildKpiSummaryCard(),
                  if (_filteredKpis.isNotEmpty) const SizedBox(height: 16),
                  _buildVanLoadCard(),
                  const SizedBox(height: 16),
                  _buildAppliedEventsCard(),
                ],
              ),
            ),
    );
  }
}
