import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../models/cash_register.dart';
import '../../models/operational_models.dart';
import '../../models/paired_terminal.dart';
import '../../models/print_job.dart';
import '../../models/user.dart';
import '../../providers/auth_provider.dart';
import '../../providers/printer_provider.dart';
import '../../providers/server_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/server_lifecycle_bridge.dart';
import '../../utils/app_theme.dart';
import 'backup_management_screen.dart';

class MultiDeviceServerScreen extends StatefulWidget {
  const MultiDeviceServerScreen({super.key});

  @override
  State<MultiDeviceServerScreen> createState() => _MultiDeviceServerScreenState();
}

class _MultiDeviceServerScreenState extends State<MultiDeviceServerScreen> {
  final TextEditingController _portCtrl = TextEditingController(text: '8443');
  String _printQueueFilter = 'action'; // 'action' | 'failed' | 'done' | 'all'

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<PosServerProvider>(context, listen: false).refreshStatus();
      Provider.of<SettingsProvider>(context, listen: false).refreshRegistersAndAssignments();
      Provider.of<PrinterProvider>(context, listen: false).loadPrinters();
    });
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    super.dispose();
  }

  Future<void> _showCreatePairingDialog(
    PosServerProvider srvProv,
    SettingsProvider setProv,
    AuthProvider authProv,
  ) async {
    final nameCtrl = TextEditingController(text: 'Kasir Staff ${srvProv.terminals.length + 1}');
    int? selectedRegisterId =
        setProv.cashRegisters.isNotEmpty ? setProv.cashRegisters.first.id : null;
    bool allowAutoDrawer = false;
    bool allowManualDrawer = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          title: const Text('Tambah Terminal Staff Baru'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Nama Terminal / Meja Kasir',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int?>(
                  initialValue: selectedRegisterId,
                  isExpanded: true,
                  isDense: false,
                  itemHeight: null,
                  decoration: const InputDecoration(
                    labelText: 'Laci Kas yang Ditugaskan',
                    border: OutlineInputBorder(),
                    contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  ),
                  selectedItemBuilder: (_) {
                    final activeRegs = setProv.cashRegisters.where((r) => r.isActive).toList();
                    final labels = [
                      'Otomatis / Default Toko',
                      ...activeRegs.map((r) => '${r.registerCode} — ${r.name}'),
                    ];
                    return labels
                        .map(
                          (l) => Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                          ),
                        )
                        .toList();
                  },
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text(
                        'Otomatis / Default Toko',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...setProv.cashRegisters
                        .where((r) => r.isActive)
                        .map((r) => DropdownMenuItem<int?>(
                              value: r.id,
                              child: Text(
                                '${r.registerCode} — ${r.name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            )),
                  ],
                  onChanged: (v) => setDlgState(() => selectedRegisterId = v),
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Izinkan Buka Laci Otomatis (Pembayaran Tunai)',
                      style: TextStyle(fontSize: 13)),
                  value: allowAutoDrawer,
                  onChanged: (v) => setDlgState(() => allowAutoDrawer = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Izinkan Buka Laci Manual (Butuh Permission Kasir)',
                      style: TextStyle(fontSize: 13)),
                  value: allowManualDrawer,
                  onChanged: (v) => setDlgState(() => allowManualDrawer = v),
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
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.qr_code_2_rounded),
              label: const Text('Buat QR Pairing'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;
    await srvProv.createPairingBanner(
      suggestedName: nameCtrl.text.trim(),
      assignedRegisterId: selectedRegisterId,
      allowAutoOpenDrawer: allowAutoDrawer,
      allowManualOpenDrawer: allowManualDrawer,
      actorName: authProv.currentUser?.name ?? 'Admin',
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    if (!auth.hasPermission(AppPermissions.manageStoreSettings)) {
      return Scaffold(
        appBar: AppBar(title: const Text('Server Multi-Perangkat')),
        body: const Center(
          child: Text('Hanya Admin / Owner berwenang yang dapat mengelola server multi-perangkat.'),
        ),
      );
    }

    final srvProv = Provider.of<PosServerProvider>(context);
    final setProv = Provider.of<SettingsProvider>(context);
    final prnProv = Provider.of<PrinterProvider>(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Server POS LAN & Terminal Staff'),
        actions: [
          IconButton(
            tooltip: 'Muat Ulang Status',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => srvProv.refreshStatus(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => srvProv.refreshStatus(),
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            _buildServerStatusCard(srvProv, setProv),
            if (srvProv.activePairing != null) ...[
              const SizedBox(height: 14),
              _buildActivePairingCard(srvProv, srvProv.activePairing!),
            ],
            const SizedBox(height: 14),
            _buildNetworkFailoverCard(srvProv, auth),
            const SizedBox(height: 14),
            _buildActiveSessionsSection(srvProv, auth),
            const SizedBox(height: 14),
            _buildTerminalsSection(srvProv, setProv, prnProv, auth),
            const SizedBox(height: 14),
            _buildPrintJobsSection(srvProv),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildServerStatusCard(PosServerProvider srvProv, SettingsProvider setProv) {
    final running = srvProv.isRunning;
    final identity = srvProv.identity;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: running
                      ? AppTheme.success.withValues(alpha: 0.12)
                      : Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  running ? Icons.wifi_tethering_rounded : Icons.wifi_tethering_off_rounded,
                  color: running ? AppTheme.success : AppTheme.textMuted,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      running
                          ? 'Server Multi-HP Aktif (Port ${srvProv.port})'
                          : 'Server Multi-HP Nonaktif',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${setProv.drawerMode == DrawerMode.individualDrawer ? "Laci Terpisah" : "1 Laci Bersama"} • ${srvProv.connectedSockets.length} HP tersambung',
                      style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
              Switch(
                value: running,
                onChanged: srvProv.isBusy
                    ? null
                    : (val) async {
                        if (val) {
                          final parsedPort = int.tryParse(_portCtrl.text.trim()) ?? 8443;
                          await srvProv.startServer(port: parsedPort);
                        } else {
                          await srvProv.stopServer();
                        }
                      },
              ),
            ],
          ),
          if (!running) ...[
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final textScale = AppBreakpoints.textScaleFactor(context, max: 1.5);
                final portField = TextField(
                  controller: _portCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Port HTTPS',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                );
                const hintText = Text(
                  'Aktifkan Wi-Fi atau Hotspot Android sebelum menyalakan server agar terminal Staff dapat tersambung.',
                  style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                );
                if (constraints.maxWidth < 300 * textScale) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [portField, const SizedBox(height: 8), hintText],
                  );
                }
                return Row(
                  children: [
                    SizedBox(width: 116, child: portField),
                    const SizedBox(width: 10),
                    const Expanded(child: hintText),
                  ],
                );
              },
            ),
          ],
          if (srvProv.lastError != null) ...[
            const SizedBox(height: 8),
            Text(srvProv.lastError!,
                style: const TextStyle(color: AppTheme.accentRed, fontSize: 12)),
          ],
          const Divider(height: 22),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _networkStateChip(srvProv.networkState),
              if (running)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryGreen.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Koneksi Latar Android Otomatis Aktif',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.primaryGreen,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Alamat IP Wi-Fi Admin: ${srvProv.localIps.join(", ")}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                onPressed: () => _showCreatePairingDialog(
                  srvProv,
                  setProv,
                  Provider.of<AuthProvider>(context, listen: false),
                ),
                icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                label: const Text('Pairing Terminal Baru'),
              ),
              if (!srvProv.fgsStatus.ignoringBatteryOptimizations)
                OutlinedButton.icon(
                  onPressed: () => ServerLifecycleBridge.requestIgnoreBatteryOptimizations(),
                  icon: const Icon(Icons.battery_saver_rounded, size: 18, color: Colors.orange),
                  label: const Text('Nonaktifkan Batasi Baterai'),
                ),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const BackupManagementScreen()),
                  );
                },
                icon: const Icon(Icons.backup_rounded, size: 18),
                label: const Text('Backup .ktbak'),
              ),
            ],
          ),
          if (identity != null || srvProv.serverId.isNotEmpty) ...[
            const SizedBox(height: 10),
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: Material(
                color: Colors.blueGrey.shade50,
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  leading: const Icon(Icons.verified_user_outlined, size: 18, color: AppTheme.primaryGreen),
                  title: const Text(
                    'Info Teknis & Keamanan TLS',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  children: [
                    if (srvProv.serverId.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Server ID: ${srvProv.serverId}',
                          style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                        ),
                      ),
                    if (identity != null) ...[
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'PIN Checksum TLS Sertifikat: ${identity.shortPin}',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ),
                      const SizedBox(height: 3),
                      SelectableText(
                        'SHA-256: ${identity.sha256Hex}',
                        style: const TextStyle(fontSize: 10.5, fontFamily: 'monospace'),
                      ),
                      if (identity.nextSha256Hex != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Rotasi Sertifikat Disiapkan -> Next: ${identity.nextSha256Hex!.substring(0, 12).toUpperCase()}',
                          style: const TextStyle(fontSize: 11, color: Colors.deepOrange),
                        ),
                      ],
                      if (running) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              await srvProv.stageCertificateRotation();
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Sertifikat TLS berikutnya disiapkan untuk rotasi bertahap.'),
                                ),
                              );
                            },
                            icon: const Icon(Icons.autorenew_rounded, size: 16),
                            label: const Text('Siapkan Rotasi TLS'),
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _networkStateChip(AdminNetworkState state) {
    final Color bg;
    final Color fg;
    switch (state) {
      case AdminNetworkState.routerOnline:
        bg = AppTheme.success.withValues(alpha: 0.14);
        fg = AppTheme.success;
      case AdminNetworkState.hotspotBackup:
        bg = Colors.orange.withValues(alpha: 0.14);
        fg = Colors.orange.shade800;
      case AdminNetworkState.offline:
        bg = AppTheme.accentRed.withValues(alpha: 0.12);
        fg = AppTheme.accentRed;
      case AdminNetworkState.serverUnavailable:
        bg = Colors.grey.shade200;
        fg = Colors.grey.shade700;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        state.displayLabel,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: fg),
      ),
    );
  }

  Future<void> _showEditEndpointDialog(
    PosServerProvider srvProv,
    AuthProvider auth,
    String profileType,
    ServerNetworkEndpointModel? current,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _NetworkEndpointDialog(
        srvProv: srvProv,
        actorName: auth.currentUser?.name ?? 'Admin',
        profileType: profileType,
        current: current,
      ),
    );
    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Konfigurasi jaringan failover disimpan & disinkronkan ke terminal Staff.'),
          backgroundColor: AppTheme.success,
        ),
      );
    }
  }

  Future<void> _quickAutoDetect(
    PosServerProvider srvProv,
    AuthProvider auth,
    String profileType,
  ) async {
    final probe = await srvProv.detectNetworkProfiles();
    if (!mounted) return;
    final isPrimary = profileType == 'primary_router';
    final detectedIp = isPrimary ? probe.routerIp : probe.hotspotIp;
    if (detectedIp.isEmpty) {
      final msg = isPrimary
          ? 'IP Router belum terdeteksi. Pastikan HP Admin terhubung ke Wi-Fi Router toko, atau atur IP manual.'
          : (probe.hotspotActive
              ? 'Hotspot HP aktif, namun Android belum mengekspos IP antarmuka (umumnya 192.168.43.1). Gunakan form Atur/Simpan untuk mengisi IP Hotspot.'
              : 'Hotspot HP belum aktif. Nyalakan Hotspot HP Admin terlebih dahulu atau buka Atur IP untuk memakai IP default 192.168.43.1.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), backgroundColor: AppTheme.accentOrange),
      );
      return;
    }

    final current = isPrimary ? srvProv.primaryRouterEndpoint : srvProv.backupHotspotEndpoint;
    await srvProv.saveNetworkEndpoint(
      profileType: profileType,
      label: isPrimary ? 'Router Toko Utama' : 'Hotspot HP Admin (Cadangan)',
      host: detectedIp,
      port: current?.port ?? srvProv.port,
      expectedSsid: isPrimary
          ? (probe.routerSsid.isNotEmpty ? probe.routerSsid : (current?.expectedSsid ?? ''))
          : (current?.expectedSsid ?? ''),
      priority: isPrimary ? 1 : 2,
      actorName: auth.currentUser?.name ?? 'Admin',
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${isPrimary ? "IP Router" : "IP Hotspot"} terdeteksi & disimpan: $detectedIp:${current?.port ?? srvProv.port}',
        ),
        backgroundColor: AppTheme.success,
      ),
    );
  }

  Future<void> _quickTestEndpoint(
    PosServerProvider srvProv,
    String label,
    ServerNetworkEndpointModel? endpoint,
  ) async {
    final host = endpoint?.host.trim() ?? '';
    final port = endpoint?.port ?? srvProv.port;
    final res = await srvProv.testLocalEndpointConnection(host: host, port: port);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label: ${res.message}'),
        backgroundColor: res.ok ? AppTheme.success : AppTheme.accentRed,
      ),
    );
  }

  Widget _buildNetworkFailoverCard(PosServerProvider srvProv, AuthProvider auth) {
    final primary = srvProv.primaryRouterEndpoint;
    final backup = srvProv.backupHotspotEndpoint;
    final netState = srvProv.networkState;
    final primaryConfigured = primary != null && primary.effectiveUrl.isNotEmpty;
    final backupConfigured = backup != null && backup.effectiveUrl.isNotEmpty;
    final routerActive = netState == AdminNetworkState.routerOnline &&
        (primary?.host.trim().isEmpty == true || srvProv.localIps.contains(primary?.host.trim()));
    final hotspotActive = netState == AdminNetworkState.hotspotBackup;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Icon(Icons.router_rounded, color: AppTheme.primaryGreen, size: 20),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Konfigurasi Jaringan Router & Hotspot',
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                  ),
                ],
              ),
              _networkStateChip(netState),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _endpointStatusPill(
                label: 'Router Utama',
                status: routerActive ? 'Aktif' : (primaryConfigured ? 'Siaga' : 'Belum Diatur'),
                color: routerActive ? AppTheme.success : (primaryConfigured ? AppTheme.accentBlue : AppTheme.textMuted),
              ),
              _endpointStatusPill(
                label: 'Hotspot Cadangan',
                status: hotspotActive ? 'Aktif' : (backupConfigured ? 'Siaga' : 'Belum Diatur'),
                color: hotspotActive ? AppTheme.accentOrange : (backupConfigured ? AppTheme.primaryGreen : AppTheme.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildEndpointTile(
            title: '1. Router Utama (${primary?.expectedSsid.isNotEmpty == true ? primary!.expectedSsid : "Wi-Fi Toko"})',
            subtitle: primaryConfigured
                ? '${primary.effectiveUrl}${routerActive ? " • Terhubung" : ""}'
                : 'Belum diatur (tekan Deteksi IP Router atau Atur manual)',
            isPrimary: true,
            detectLabel: 'Deteksi IP Router',
            onDetect: () => _quickAutoDetect(srvProv, auth, 'primary_router'),
            onTest: primaryConfigured
                ? () => _quickTestEndpoint(srvProv, 'Router Utama', primary)
                : null,
            onEdit: () => _showEditEndpointDialog(srvProv, auth, 'primary_router', primary),
          ),
          const SizedBox(height: 8),
          _buildEndpointTile(
            title: '2. Hotspot Cadangan (${backup?.expectedSsid.isNotEmpty == true ? backup!.expectedSsid : "Hotspot HP Admin"})',
            subtitle: backupConfigured
                ? '${backup.effectiveUrl}${hotspotActive ? " • Mode Hotspot Aktif" : ""}'
                : 'Belum diatur (umumnya https://192.168.43.1:8443)',
            isPrimary: false,
            detectLabel: 'Deteksi IP Hotspot',
            onDetect: () => _quickAutoDetect(srvProv, auth, 'backup_hotspot'),
            onTest: backupConfigured
                ? () => _quickTestEndpoint(srvProv, 'Hotspot Cadangan', backup)
                : null,
            onEdit: () => _showEditEndpointDialog(srvProv, auth, 'backup_hotspot', backup),
          ),
          const SizedBox(height: 10),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: Material(
              color: Colors.amber.shade50,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: BorderSide(color: Colors.amber.shade200),
              ),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                leading: Icon(Icons.help_outline_rounded, color: Colors.orange.shade800, size: 20),
                title: const Text(
                  'Panduan Pengaturan Hotspot Cadangan (Jika Router Mati)',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold, color: Colors.black87),
                ),
                children: const [
                  Text(
                    '1. Pastikan profil Router Utama disimpan saat Wi-Fi toko terhubung (Deteksi IP Router).\n'
                    '2. Untuk cadangan, nyalakan Hotspot Pribadi di HP Admin, lalu tekan "Deteksi IP Hotspot" & "Simpan Konfigurasi" (pada kebanyakan HP Android IP-nya 192.168.43.1 atau sesuai sub-jaringan hotspot perangkat).\n'
                    '3. Saat router toko padam: nyalakan Hotspot HP Admin, pastikan Server POS berstatus AKTIF, lalu pindahkan Wi-Fi HP Staff ke Hotspot HP Admin.\n'
                    '4. HP Staff otomatis menemukan & memverifikasi sertifikat Server Admin tanpa pairing ulang.\n'
                    '5. Saat router menyala lagi: sambungkan kembali HP Admin & HP Staff ke Wi-Fi Router Utama; HP Staff akan otomatis failback ke Router Utama.',
                    style: TextStyle(fontSize: 11.5, color: Colors.black87, height: 1.45),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _endpointStatusPill({
    required String label,
    required String status,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        '$label: $status',
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }

  Widget _buildEndpointTile({
    required String title,
    required String subtitle,
    required bool isPrimary,
    required String detectLabel,
    required VoidCallback onDetect,
    VoidCallback? onTest,
    required VoidCallback onEdit,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isPrimary ? Icons.wifi_rounded : Icons.wifi_tethering_rounded,
                size: 18,
                color: isPrimary ? AppTheme.primaryGreen : Colors.orange.shade700,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: onDetect,
                icon: const Icon(Icons.radar_rounded, size: 15),
                label: Text(detectLabel, style: const TextStyle(fontSize: 11.5)),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 32),
                ),
              ),
              if (onTest != null)
                OutlinedButton.icon(
                  onPressed: onTest,
                  icon: const Icon(Icons.network_check_rounded, size: 15),
                  label: const Text('Tes Koneksi', style: TextStyle(fontSize: 11.5)),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    minimumSize: const Size(0, 32),
                  ),
                ),
              TextButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: const Text('Atur Manual', style: TextStyle(fontSize: 11.5)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 32),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActiveSessionsSection(PosServerProvider srvProv, AuthProvider auth) {
    final sessions = srvProv.activeSessions;
    final actor = auth.currentUser?.name ?? 'Admin';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sesi Akun Aktif di HP Staff (${sessions.length})',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          const SizedBox(height: 4),
          const Text(
            'Kebijakan batas sesi atomik: login melebihi batas akan ditolak tanpa otomatis mengeluarkan HP yang sedang aktif.',
            style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 10),
          if (sessions.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Text('Tidak ada sesi kasir aktif saat ini.', style: TextStyle(color: AppTheme.textMuted)),
            )
          else
            ...sessions.map((detail) {
              final s = detail.session;
              final sessionId = s.id;
              return Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.smartphone_rounded, size: 18, color: AppTheme.primaryGreen),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${detail.cashierName} (${AppRoles.displayName(detail.cashierRole)})',
                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Terminal: ${detail.terminalName} • Perangkat: ${s.deviceName.isNotEmpty ? s.deviceName : detail.deviceModel}',
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                    ),
                    Text(
                      'Aktif sejak: ${s.issuedAt.length >= 19 ? s.issuedAt.substring(0, 19).replaceFirst("T", " ") : s.issuedAt}'
                      '${s.lastSeenAt.isNotEmpty ? " • Terakhir: ${s.lastSeenAt.length >= 19 ? s.lastSeenAt.substring(11, 19) : s.lastSeenAt}" : ""}',
                      style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (sessionId != null)
                          OutlinedButton.icon(
                            onPressed: () async {
                              await srvProv.revokeSession(sessionId, actorName: actor);
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Sesi ${detail.cashierName} pada ${detail.terminalName} dicabut.')),
                              );
                            },
                            icon: const Icon(Icons.logout_rounded, size: 16, color: AppTheme.accentRed),
                            label: const Text('Cabut Sesi', style: TextStyle(fontSize: 12, color: AppTheme.accentRed)),
                          ),
                        TextButton.icon(
                          onPressed: () async {
                            final count = await srvProv.revokeAllCashierSessions(
                              s.cashierId,
                              actorName: actor,
                            );
                            if (!mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('$count sesi milik ${detail.cashierName} dicabut.')),
                            );
                          },
                          icon: const Icon(Icons.phonelink_erase_rounded, size: 16, color: AppTheme.accentRed),
                          label: const Text('Cabut Semua Akun', style: TextStyle(fontSize: 12, color: AppTheme.accentRed)),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildActivePairingCard(PosServerProvider srvProv, ActivePairingBanner banner) {
    final primaryIp = banner.serverIps.isNotEmpty ? banner.serverIps.first : '127.0.0.1';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.primaryGreenSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.primaryGreen),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.qr_code_scanner_rounded, color: AppTheme.primaryGreen),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'QR Pairing Aktif (Sekali Pakai • 5 Menit)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: srvProv.clearActivePairing,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Center(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: QrImageView(
                data: banner.qrPayloadJson,
                version: QrVersions.auto,
                size: 190,
              ),
            ),
          ),
          const SizedBox(height: 12),
          const Text('Atau Masukkan Secara Manual di POS Staff:',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5)),
          const SizedBox(height: 4),
          SelectableText('Alamat Server : https://$primaryIp:${banner.port}'),
          SelectableText('Kode Pairing  : ${banner.ticket.pairingCode}'),
          SelectableText('Checksum Cert : ${banner.shortPin}'),
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(
                text: '$primaryIp:${banner.port} | Code: ${banner.ticket.pairingCode} | Pin: ${banner.shortPin}',
              ));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Info pairing disalin ke clipboard.')),
              );
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('Salin Info Pairing'),
          ),
        ],
      ),
    );
  }

  Widget _buildTerminalsSection(
    PosServerProvider srvProv,
    SettingsProvider setProv,
    PrinterProvider prnProv,
    AuthProvider authProv,
  ) {
    final terminals = srvProv.terminals;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Terminal Terdaftar (${terminals.length})',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
          ),
          const SizedBox(height: 4),
          const Text(
            'Tidak ada batasan tetap jumlah terminal. Performa praktis bergantung kapasitas Wi-Fi/Hotspot.',
            style: TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
          ),
          const SizedBox(height: 10),
          if (terminals.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text('Belum ada terminal Staff yang dipasangkan.'),
              ),
            )
          else
            ...terminals.map((t) => _buildTerminalRow(t, srvProv, setProv, prnProv, authProv)),
        ],
      ),
    );
  }

  Widget _buildTerminalRow(
    PairedTerminalModel t,
    PosServerProvider srvProv,
    SettingsProvider setProv,
    PrinterProvider prnProv,
    AuthProvider authProv,
  ) {
    final online = srvProv.isTerminalOnline(t.terminalId);
    final actor = authProv.currentUser?.name ?? 'Admin';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: t.isRevoked ? Colors.red.shade50 : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: t.isRevoked
                  ? Colors.red.shade200
                  : (online ? AppTheme.success : Colors.grey.shade300),
            ),
          ),
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.point_of_sale_rounded,
                color: t.isRevoked
                    ? AppTheme.accentRed
                    : (online ? AppTheme.success : AppTheme.textMuted),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t.terminalName} (${t.terminalId})',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5),
                    ),
                    Text(
                      'Model: ${t.deviceModel.isEmpty ? "-" : t.deviceModel} • Laci #${t.assignedRegisterId ?? "-"}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5, color: AppTheme.textMuted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: t.isRevoked
                      ? AppTheme.accentRed
                      : (online ? AppTheme.success : Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  t.isRevoked ? 'DICABUT' : (online ? 'ONLINE' : 'OFFLINE'),
                  style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          if (!t.isRevoked) ...[
            const SizedBox(height: 8),
            AppBreakpoints.buildResponsivePair(
              minPairWidth: 420,
              spacing: 8,
              first: DropdownButtonFormField<int?>(
                initialValue: setProv.cashRegisters.any((r) => r.id == t.assignedRegisterId)
                    ? t.assignedRegisterId
                    : null,
                isExpanded: true,
                isDense: false,
                itemHeight: null,
                decoration: const InputDecoration(
                  labelText: 'Laci Kasir',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                selectedItemBuilder: (_) {
                  final activeRegs = setProv.cashRegisters.where((r) => r.isActive).toList();
                  final labels = [
                    'Default / Ikut Kasir',
                    ...activeRegs.map((r) => '${r.registerCode} — ${r.name}'),
                  ];
                  return labels
                      .map(
                        (l) => Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                        ),
                      )
                      .toList();
                },
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text(
                      'Default / Ikut Kasir',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ...setProv.cashRegisters
                      .where((r) => r.isActive)
                      .map((r) => DropdownMenuItem<int?>(
                            value: r.id,
                            child: Text(
                              '${r.registerCode} — ${r.name}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          )),
                ],
                onChanged: (v) => srvProv.updateTerminalPolicy(
                  terminalId: t.terminalId,
                  assignedRegisterId: v,
                  clearAssignedRegister: v == null,
                  actorName: actor,
                ),
              ),
              second: DropdownButtonFormField<int?>(
                initialValue: prnProv.printers.any((p) => p.id == t.defaultPrinterId)
                    ? t.defaultPrinterId
                    : null,
                isExpanded: true,
                isDense: false,
                itemHeight: null,
                decoration: const InputDecoration(
                  labelText: 'Printer Default',
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
                selectedItemBuilder: (_) {
                  final labels = [
                    'Ikut Default Admin',
                    ...prnProv.printers.map((p) => p.name),
                  ];
                  return labels
                      .map(
                        (l) => Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(l, maxLines: 1, overflow: TextOverflow.ellipsis, softWrap: false),
                        ),
                      )
                      .toList();
                },
                items: [
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text(
                      'Ikut Default Admin',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ...prnProv.printers.map((p) => DropdownMenuItem<int?>(
                        value: p.id,
                        child: Text(
                          p.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      )),
                ],
                onChanged: (v) => srvProv.updateTerminalPolicy(
                  terminalId: t.terminalId,
                  defaultPrinterId: v,
                  clearDefaultPrinter: v == null,
                  actorName: actor,
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Buka Laci Otomatis (Transaksi Tunai)', style: TextStyle(fontSize: 12)),
                    value: t.allowAutoOpenDrawer,
                    onChanged: (v) => srvProv.updateTerminalPolicy(
                      terminalId: t.terminalId,
                      allowAutoOpenDrawer: v,
                      actorName: actor,
                    ),
                  ),
                  SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Buka Laci Manual (Perlu Izin Kasir)', style: TextStyle(fontSize: 12)),
                    value: t.allowManualOpenDrawer,
                    onChanged: (v) => srvProv.updateTerminalPolicy(
                      terminalId: t.terminalId,
                      allowManualOpenDrawer: v,
                      actorName: actor,
                    ),
                  ),
                ],
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () async {
                  await srvProv.revokeTerminal(t.terminalId, actorName: actor);
                },
                icon: const Icon(Icons.block_rounded, color: AppTheme.accentRed, size: 18),
                label: const Text(
                  'Cabut Akses Terminal',
                  style: TextStyle(color: AppTheme.accentRed),
                ),
              ),
            ),
          ],
        ],
      ),
    ),
    ),
    );
  }

  String _printJobStatusLabel(String status) {
    switch (status) {
      case PrintJobStatus.queued:
        return 'Mengantre';
      case PrintJobStatus.processing:
        return 'Mencetak';
      case PrintJobStatus.retrying:
        return 'Mencoba Ulang';
      case PrintJobStatus.failed:
        return 'Gagal';
      case PrintJobStatus.submitted:
        return 'Selesai';
      case PrintJobStatus.cancelled:
        return 'Dibatalkan';
      default:
        return status;
    }
  }

  Color _printJobStatusColor(String status) {
    switch (status) {
      case PrintJobStatus.failed:
        return AppTheme.accentRed;
      case PrintJobStatus.submitted:
        return AppTheme.success;
      case PrintJobStatus.cancelled:
        return Colors.grey.shade600;
      default:
        return AppTheme.accentOrange;
    }
  }

  Widget _buildPrintJobsSection(PosServerProvider srvProv) {
    final jobs = srvProv.printJobs;
    final activeCount = jobs
        .where((j) =>
            j.status == PrintJobStatus.queued ||
            j.status == PrintJobStatus.processing ||
            j.status == PrintJobStatus.retrying)
        .length;
    final failedCount = jobs.where((j) => j.status == PrintJobStatus.failed).length;
    final doneCount = jobs
        .where((j) => j.status == PrintJobStatus.submitted || j.status == PrintJobStatus.cancelled)
        .length;

    final filtered = jobs.where((j) {
      switch (_printQueueFilter) {
        case 'action':
          return j.status != PrintJobStatus.submitted && j.status != PrintJobStatus.cancelled;
        case 'failed':
          return j.status == PrintJobStatus.failed;
        case 'done':
          return j.status == PrintJobStatus.submitted || j.status == PrintJobStatus.cancelled;
        case 'all':
        default:
          return true;
      }
    }).toList();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: AppTheme.cardDecoration(),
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
                'Antrean Printer Terpusat',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (activeCount > 0)
                    _endpointStatusPill(label: 'Antre', status: '$activeCount', color: AppTheme.accentOrange),
                  if (failedCount > 0)
                    _endpointStatusPill(label: 'Gagal', status: '$failedCount', color: AppTheme.accentRed),
                  _endpointStatusPill(label: 'Selesai', status: '$doneCount', color: AppTheme.success),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final item in [
                  ('action', 'Perlu Tindakan (${activeCount + failedCount})'),
                  ('failed', 'Gagal ($failedCount)'),
                  ('done', 'Selesai ($doneCount)'),
                  ('all', 'Semua (${jobs.length})'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(item.$2, style: const TextStyle(fontSize: 11.5)),
                      visualDensity: VisualDensity.compact,
                      selected: _printQueueFilter == item.$1,
                      onSelected: (_) => setState(() => _printQueueFilter = item.$1),
                    ),
                  ),
              ],
            ),
          ),
          if (failedCount > 0 || doneCount > 0) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (failedCount > 0)
                  ElevatedButton.icon(
                    onPressed: () async {
                      final count = await srvProv.retryAllFailedPrintJobs();
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('$count struk gagal dimasukkan kembali ke antrean.')),
                      );
                    },
                    icon: const Icon(Icons.replay_rounded, size: 16),
                    label: Text('Cetak Ulang Semua Gagal ($failedCount)', style: const TextStyle(fontSize: 12)),
                  ),
                if (doneCount > 0)
                  OutlinedButton.icon(
                    onPressed: () async {
                      final deleted = await srvProv.clearCompletedPrintJobs();
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('$deleted riwayat cetak selesai dibersihkan.')),
                      );
                    },
                    icon: const Icon(Icons.cleaning_services_outlined, size: 16),
                    label: Text('Bersihkan Selesai ($doneCount)', style: const TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          if (jobs.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Text('Belum ada antrean cetak dari HP Staff.', style: TextStyle(color: AppTheme.textMuted, fontSize: 12.5)),
            )
          else if (filtered.isEmpty && _printQueueFilter == 'action')
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.green.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.green.shade200),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline_rounded, size: 18, color: Colors.green.shade700),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Tidak ada antrean macet atau gagal ($doneCount riwayat selesai tidak ditampilkan agar tetap ringkas).',
                      style: TextStyle(fontSize: 12, color: Colors.green.shade900),
                    ),
                  ),
                ],
              ),
            )
          else if (filtered.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Text('Tidak ada data pada filter ini.', style: TextStyle(color: AppTheme.textMuted, fontSize: 12.5)),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: Material(
                type: MaterialType.transparency,
                child: ListView.separated(
                  shrinkWrap: true,
                  physics: filtered.length <= 3 ? const NeverScrollableScrollPhysics() : null,
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, idx) {
                  final job = filtered[idx];
                  final stColor = _printJobStatusColor(job.status);
                  final canRetry = job.status == PrintJobStatus.failed;
                  final canCancel =
                      job.status == PrintJobStatus.queued || job.status == PrintJobStatus.retrying;
                  return ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${job.invoiceNumber.isNotEmpty ? job.invoiceNumber : job.jobType} • ${job.terminalId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12.5),
                    ),
                    subtitle: Text(
                      '${_printJobStatusLabel(job.status)} • Percobaan: ${job.attempts}'
                      '${job.drawerPulseSent ? ' • Buka Laci 1x' : ''}'
                      '${job.errorMessage.isNotEmpty ? '\n${job.errorMessage}' : ''}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: stColor == AppTheme.accentRed ? stColor : AppTheme.textMuted),
                    ),
                    trailing: canRetry
                        ? TextButton(
                            onPressed: () => srvProv.retryPrintJob(job.jobUuid),
                            child: const Text('Cetak Ulang', style: TextStyle(fontSize: 12)),
                          )
                        : (canCancel
                            ? TextButton(
                                onPressed: () => srvProv.cancelPrintJob(job.jobUuid),
                                child: const Text('Batalkan', style: TextStyle(fontSize: 12, color: AppTheme.accentRed)),
                              )
                            : Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                decoration: BoxDecoration(
                                  color: stColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  _printJobStatusLabel(job.status),
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: stColor),
                                ),
                              )),
                  );
                },
              ),
              ),
            ),
        ],
      ),
    );
  }
}

class _NetworkEndpointDialog extends StatefulWidget {
  final PosServerProvider srvProv;
  final String actorName;
  final String profileType;
  final ServerNetworkEndpointModel? current;

  const _NetworkEndpointDialog({
    required this.srvProv,
    required this.actorName,
    required this.profileType,
    required this.current,
  });

  @override
  State<_NetworkEndpointDialog> createState() => _NetworkEndpointDialogState();
}

class _NetworkEndpointDialogState extends State<_NetworkEndpointDialog> {
  late final TextEditingController _hostCtrl;
  late final TextEditingController _portCtrl;
  late final TextEditingController _ssidCtrl;
  bool _isBusy = false;
  bool? _probeOk;
  String? _statusMessage;

  bool get _isPrimary => widget.profileType == 'primary_router';

  @override
  void initState() {
    super.initState();
    _hostCtrl = TextEditingController(text: widget.current?.host ?? '');
    _portCtrl = TextEditingController(
      text: (widget.current?.port ?? widget.srvProv.port).toString(),
    );
    _ssidCtrl = TextEditingController(text: widget.current?.expectedSsid ?? '');
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _ssidCtrl.dispose();
    super.dispose();
  }

  Future<void> _detect() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final probe = await widget.srvProv.detectNetworkProfiles();
    if (!mounted) return;
    final detectedIp = _isPrimary ? probe.routerIp : probe.hotspotIp;
    if (detectedIp.isNotEmpty) {
      _hostCtrl.text = detectedIp;
      if (_isPrimary && probe.routerSsid.isNotEmpty) {
        _ssidCtrl.text = probe.routerSsid;
      }
      setState(() {
        _isBusy = false;
        _probeOk = true;
        _statusMessage = _isPrimary
            ? 'IP Router terdeteksi: $detectedIp${probe.routerSsid.isNotEmpty ? " (${probe.routerSsid})" : ""}'
            : 'IP Hotspot HP terdeteksi: $detectedIp';
      });
    } else {
      if (!_isPrimary && _hostCtrl.text.trim().isEmpty) {
        _hostCtrl.text = '192.168.43.1';
      }
      setState(() {
        _isBusy = false;
        _probeOk = false;
        _statusMessage = _isPrimary
            ? 'IP Router belum ditemukan. Sambungkan HP Admin ke Wi-Fi Router toko atau isi IP manual.'
            : (probe.hotspotActive
                ? 'Hotspot HP aktif. Diisi IP default Android (192.168.43.1); silakan verifikasi dengan Tes Koneksi setelah Staff tersambung.'
                : 'Hotspot HP belum aktif. Diisi contoh IP 192.168.43.1 — aktifkan Hotspot lalu tekan Tes Koneksi.');
      });
    }
  }

  Future<void> _testConnection() async {
    if (_isBusy) return;
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final port = int.tryParse(_portCtrl.text.trim()) ?? widget.srvProv.port;
    final res = await widget.srvProv.testLocalEndpointConnection(
      host: _hostCtrl.text.trim(),
      port: port,
    );
    if (!mounted) return;
    setState(() {
      _isBusy = false;
      _probeOk = res.ok;
      _statusMessage = res.message;
    });
  }

  Future<void> _save() async {
    if (_isBusy) return;
    setState(() => _isBusy = true);
    final port = int.tryParse(_portCtrl.text.trim()) ?? 8443;
    await widget.srvProv.saveNetworkEndpoint(
      profileType: widget.profileType,
      label: _isPrimary ? 'Router Toko Utama' : 'Hotspot HP Admin (Cadangan)',
      host: _hostCtrl.text.trim(),
      port: port > 0 ? port : 8443,
      expectedSsid: _ssidCtrl.text.trim(),
      priority: _isPrimary ? 1 : 2,
      actorName: widget.actorName,
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text(
        _isPrimary ? 'Profil Jaringan Router Utama' : 'Profil Hotspot HP Admin Cadangan',
      ),
      content: AppBreakpoints.scrollableDialogContent(
        context,
        maxWidth: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _isBusy ? null : _detect,
                  icon: const Icon(Icons.radar_rounded, size: 16),
                  label: Text(_isPrimary ? 'Deteksi IP Router' : 'Deteksi IP Hotspot'),
                ),
                OutlinedButton.icon(
                  onPressed: _isBusy ? null : _testConnection,
                  icon: const Icon(Icons.network_check_rounded, size: 16),
                  label: const Text('Tes Koneksi'),
                ),
              ],
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _probeOk == true ? AppTheme.primaryGreenSoft : Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _probeOk == true ? AppTheme.primaryGreen : Colors.orange.shade300,
                  ),
                ),
                child: Text(
                  _statusMessage!,
                  style: TextStyle(
                    fontSize: 12,
                    color: _probeOk == true ? AppTheme.primaryGreen : Colors.black87,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _hostCtrl,
              decoration: InputDecoration(
                labelText: _isPrimary ? 'IP Lokal HP Admin di Router' : 'IP Hotspot HP Admin (cth. 192.168.43.1)',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _portCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Port HTTPS Server',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ssidCtrl,
              decoration: InputDecoration(
                labelText: _isPrimary ? 'Nama Wi-Fi Router (SSID Opsional)' : 'Nama Hotspot HP Admin (Opsional)',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isBusy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Batal'),
        ),
        ElevatedButton.icon(
          onPressed: _isBusy ? null : _save,
          icon: const Icon(Icons.save_rounded, size: 17),
          label: const Text('Simpan Konfigurasi'),
        ),
      ],
    );
  }
}
