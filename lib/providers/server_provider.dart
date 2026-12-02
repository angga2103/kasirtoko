import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../database/db_helper.dart';
import '../database/multi_device_dao.dart';
import '../models/operational_models.dart';
import '../models/paired_terminal.dart';
import '../models/print_job.dart';
import '../models/terminal_session.dart';
import '../services/server/lan_pos_server.dart';
import '../services/server/tls_certificate_manager.dart';
import '../services/server_lifecycle_bridge.dart';

class ActivePairingBanner {
  final PairingTicket ticket;
  final String qrPayloadJson;
  final List<String> serverIps;
  final int port;
  final String certSha256;
  final String shortPin;

  const ActivePairingBanner({
    required this.ticket,
    required this.qrPayloadJson,
    required this.serverIps,
    required this.port,
    required this.certSha256,
    required this.shortPin,
  });
}

class PosServerProvider extends ChangeNotifier {
  final DatabaseHelper _dbHelper;
  final MultiDeviceDao _dao;
  late final LanPosServer _server;

  bool _isBusy = false;
  int _port = 8443;
  List<String> _localIps = [];
  List<PairedTerminalModel> _terminals = [];
  List<TerminalSessionDetailModel> _activeSessions = [];
  List<ServerNetworkEndpointModel> _networkEndpoints = [];
  List<PrintJobModel> _printJobs = [];
  String _serverId = '';
  ServerLifecycleStatus _fgsStatus = const ServerLifecycleStatus();
  ActivePairingBanner? _activePairing;
  String? _lastError;
  Timer? _refreshTimer;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  PosServerProvider({
    DatabaseHelper? dbHelper,
    MultiDeviceDao? dao,
    LanPosServer? server,
  })  : _dbHelper = dbHelper ?? DatabaseHelper.instance,
        _dao = dao ?? MultiDeviceDao(dbHelper: dbHelper) {
    _server = server ??
        LanPosServer(
          dbHelper: _dbHelper,
          dao: _dao,
          onConnectionsChanged: _onServerConnectionsChanged,
        );
    _server.activeNetworkModeResolver = () =>
        networkState == AdminNetworkState.hotspotBackup ? 'backup_hotspot' : 'primary_router';
  }

  bool get isBusy => _isBusy;
  bool get isRunning => _server.isRunning;
  int get port => _server.isRunning ? _server.port : _port;
  String get serverId => _serverId.isNotEmpty ? _serverId : _server.serverId;
  List<String> get localIps => _localIps;
  List<PairedTerminalModel> get terminals => _terminals;
  List<TerminalSessionDetailModel> get activeSessions => _activeSessions;
  List<ServerNetworkEndpointModel> get networkEndpoints => _networkEndpoints;
  ServerNetworkEndpointModel? get primaryRouterEndpoint =>
      _networkEndpoints.where((e) => e.profileType == 'primary_router').firstOrNull;
  ServerNetworkEndpointModel? get backupHotspotEndpoint =>
      _networkEndpoints.where((e) => e.profileType == 'backup_hotspot').firstOrNull;
  List<PrintJobModel> get printJobs => _printJobs;
  List<ConnectedTerminalSnapshot> get connectedSockets => _server.connectedTerminals;
  ServerLifecycleStatus get fgsStatus => _fgsStatus;
  TlsServerIdentity? get identity => _server.identity;
  ActivePairingBanner? get activePairing => _activePairing;
  String? get lastError => _lastError;
  LanPosServer get server => _server;

  AdminNetworkState get networkState {
    final hasLanIp = _localIps.any((ip) => ip != '127.0.0.1' && ip.isNotEmpty);
    if (!hasLanIp) return AdminNetworkState.offline;
    if (!isRunning) return AdminNetworkState.serverUnavailable;

    final primaryHost = primaryRouterEndpoint?.host.trim() ?? '';
    final backupHost = backupHotspotEndpoint?.host.trim() ?? '';
    final matchesPrimary = primaryHost.isNotEmpty && _localIps.contains(primaryHost);
    if (matchesPrimary) return AdminNetworkState.routerOnline;

    final hasHotspotIp = _localIps.any((ip) =>
        (backupHost.isNotEmpty && ip == backupHost) ||
        ip.startsWith('192.168.43.') ||
        ip.startsWith('192.168.137.') ||
        ip.startsWith('172.20.10.'));
    final hasNonHotspotIp = _localIps.any((ip) =>
        ip != '127.0.0.1' &&
        !ip.startsWith('192.168.43.') &&
        !ip.startsWith('192.168.137.') &&
        !ip.startsWith('172.20.10.') &&
        (backupHost.isEmpty || ip != backupHost));

    if (hasHotspotIp && !hasNonHotspotIp) {
      return AdminNetworkState.hotspotBackup;
    }
    return AdminNetworkState.routerOnline;
  }

  bool isTerminalOnline(String terminalId) =>
      _server.connectedTerminals.any((c) => c.terminalId == terminalId);

  Future<void> initialize() async {
    await refreshStatus();
    if (_fgsStatus.shouldRun && !_server.isRunning) {
      await startServer(port: _port);
    }
  }

  Future<void> refreshStatus() async {
    _serverId = await _dbHelper.getOrCreateServerId();
    _localIps = await _collectLocalIpv4Addresses();
    _server.updateAdvertisedIps(_localIps);
    _fgsStatus = await ServerLifecycleBridge.getStatus();
    _terminals = await _dao.listTerminals(includeRevoked: true);
    _activeSessions = await _dao.listTerminalSessions(includeInactive: false, limit: 100);
    _networkEndpoints = await _dbHelper.getServerNetworkEndpoints();
    _printJobs = await _dao.listPrintJobs(limit: 50);
    if (_server.isRunning) {
      final storeName = await _dbHelper.getSetting('store_name', defaultValue: 'KasirToko POS');
      await ServerLifecycleBridge.updateForegroundServerInfo(
        storeName: storeName,
        port: _server.port,
        connectedCount: _server.connectedTerminals.length,
        serverLive: true,
      );
    }
    notifyListeners();
  }

  Future<bool> startServer({int port = 8443}) async {
    if (_isBusy) return _server.isRunning;
    _isBusy = true;
    _lastError = null;
    notifyListeners();

    try {
      _port = port;
      _localIps = await _collectLocalIpv4Addresses();
      final storeName = await _dbHelper.getSetting('store_name', defaultValue: 'KasirToko POS');
      _fgsStatus = await ServerLifecycleBridge.startForegroundServerShell(
        storeName: storeName,
        port: port,
      );
      await _server.start(port: port, extraIpAddresses: _localIps);
      await ServerLifecycleBridge.updateForegroundServerInfo(
        storeName: storeName,
        port: _server.port,
        connectedCount: _server.connectedTerminals.length,
        serverLive: true,
      );

      _refreshTimer?.cancel();
      _refreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(refreshStatus());
      });
      await refreshStatus();
      return true;
    } catch (e) {
      _lastError = 'Gagal menjalankan server POS: $e';
      notifyListeners();
      return false;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  Future<void> stopServer() async {
    if (_isBusy) return;
    _isBusy = true;
    _lastError = null;
    notifyListeners();
    try {
      _refreshTimer?.cancel();
      _refreshTimer = null;
      _activePairing = null;
      await _server.stop();
      _fgsStatus = await ServerLifecycleBridge.stopForegroundServerShell();
      await refreshStatus();
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  Future<ActivePairingBanner> createPairingBanner({
    String suggestedName = '',
    int? assignedRegisterId,
    bool allowAutoOpenDrawer = false,
    bool allowManualOpenDrawer = false,
    String actorName = 'Admin',
  }) async {
    if (!_server.isRunning) {
      await startServer(port: _port);
    }
    _localIps = await _collectLocalIpv4Addresses();
    final ticket = await _dao.createPairingToken(
      suggestedName: suggestedName,
      assignedRegisterId: assignedRegisterId,
      allowAutoOpenDrawer: allowAutoOpenDrawer,
      allowManualOpenDrawer: allowManualOpenDrawer,
      actorName: actorName,
    );
    final storeName = await _dbHelper.getSetting('store_name', defaultValue: 'KasirToko POS');
    final certSha = _server.identity?.sha256Hex ?? '';
    final shortPin = _server.identity?.shortPin ?? '';
    _networkEndpoints = await _dbHelper.getServerNetworkEndpoints();
    final payload = {
      'v': 2,
      'server_id': serverId,
      'store_name': storeName,
      'ips': _localIps,
      'endpoints': _networkEndpoints
          .where((e) => e.isActive && e.effectiveUrl.isNotEmpty)
          .map((e) => e.toApiJson())
          .toList(),
      'port': _server.port,
      'pairing_code': ticket.pairingCode,
      'cert_sha256': certSha,
      'short_pin': shortPin,
      'expires_at': ticket.expiresAt,
    };

    _activePairing = ActivePairingBanner(
      ticket: ticket,
      qrPayloadJson: jsonEncode(payload),
      serverIps: _localIps,
      port: _server.port,
      certSha256: certSha,
      shortPin: shortPin,
    );
    notifyListeners();
    return _activePairing!;
  }

  void clearActivePairing() {
    _activePairing = null;
    notifyListeners();
  }

  Future<void> updateTerminalPolicy({
    required String terminalId,
    String? terminalName,
    int? assignedRegisterId,
    bool clearAssignedRegister = false,
    int? defaultPrinterId,
    bool clearDefaultPrinter = false,
    bool? allowAutoOpenDrawer,
    bool? allowManualOpenDrawer,
    String actorName = 'Admin',
  }) async {
    await _dao.updateTerminalPolicy(
      terminalId: terminalId,
      terminalName: terminalName,
      assignedRegisterId: assignedRegisterId,
      clearAssignedRegister: clearAssignedRegister,
      defaultPrinterId: defaultPrinterId,
      clearDefaultPrinter: clearDefaultPrinter,
      allowAutoOpenDrawer: allowAutoOpenDrawer,
      allowManualOpenDrawer: allowManualOpenDrawer,
      actorName: actorName,
    );
    await refreshStatus();
  }

  Future<void> revokeTerminal(String terminalId, {String actorName = 'Admin'}) async {
    await _dao.revokeTerminal(terminalId, actorName: actorName);
    await refreshStatus();
  }

  Future<void> revokeSession(
    int sessionId, {
    String actorName = 'Admin',
    String reason = 'Sesi perangkat dicabut oleh Admin',
  }) async {
    await _dao.revokeSessionById(sessionId, actorName: actorName, reason: reason);
    await refreshStatus();
  }

  Future<int> revokeAllCashierSessions(
    int cashierId, {
    String actorName = 'Admin',
    String reason = 'Seluruh sesi akun dicabut oleh Admin',
  }) async {
    final count = await _dao.revokeAllSessionsForCashier(
      cashierId,
      actorName: actorName,
      reason: reason,
    );
    await refreshStatus();
    return count;
  }

  Future<void> saveNetworkEndpoint({
    required String profileType,
    required String label,
    required String host,
    int port = 8443,
    String expectedSsid = '',
    int priority = 1,
    bool isActive = true,
    String notes = '',
    String actorName = 'Admin',
  }) async {
    final cleanHost = host.trim();
    final endpoint = ServerNetworkEndpointModel(
      profileType: profileType,
      label: label,
      baseUrl: cleanHost.isNotEmpty ? 'https://$cleanHost:$port' : '',
      host: cleanHost,
      port: port,
      expectedSsid: expectedSsid.trim(),
      priority: priority,
      isActive: isActive,
      notes: notes,
      updatedAt: DateTime.now().toIso8601String(),
    );
    await _dbHelper.upsertServerNetworkEndpoint(endpoint, actorName: actorName);
    await refreshStatus();
  }

  /// Mendeteksi IP Router Utama & IP Hotspot HP Admin secara otomatis dari
  /// layer Android ConnectivityManager/WifiManager beserta fallback antarmuka OS.
  Future<NetworkProfileProbe> detectNetworkProfiles() async {
    final native = await ServerLifecycleBridge.detectNetworkProfiles();
    final ips = <String>{...native.ips};
    String routerIp = native.routerIp.trim();
    String hotspotIp = native.hotspotIp.trim();

    if (routerIp.isEmpty || hotspotIp.isEmpty || ips.isEmpty) {
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLinkLocal: false,
          includeLoopback: false,
        );
        for (final intf in interfaces) {
          final lower = intf.name.toLowerCase();
          if (lower.startsWith('rmnet') ||
              lower.startsWith('ccmni') ||
              lower.startsWith('tun') ||
              lower.startsWith('ppp')) {
            continue;
          }
          for (final addr in intf.addresses) {
            final ip = addr.address.trim();
            if (ip.isEmpty || addr.isLoopback) continue;
            ips.add(ip);
            final looksHotspot = lower.contains('ap') ||
                lower.contains('swlan') ||
                lower.contains('softap') ||
                lower.contains('rndis') ||
                lower == 'wlan1' ||
                lower == 'wlan2' ||
                ip.startsWith('192.168.43.') ||
                ip.startsWith('192.168.49.') ||
                ip.startsWith('192.168.137.') ||
                ip.startsWith('172.20.10.');
            if (looksHotspot) {
              if (hotspotIp.isEmpty) hotspotIp = ip;
            } else if (routerIp.isEmpty) {
              routerIp = ip;
            }
          }
        }
      } catch (_) {}
    }

    return NetworkProfileProbe(
      routerIp: routerIp,
      routerSsid: native.routerSsid,
      hotspotIp: hotspotIp,
      hotspotActive: native.hotspotActive || hotspotIp.isNotEmpty,
      ips: ips.toList(),
    );
  }

  /// Menguji apakah endpoint HTTPS lokal `[host]:[port]` merespons `/api/v1/health`
  /// dengan TLS fingerprint server Admin yang sesuai.
  Future<({bool ok, String message})> testLocalEndpointConnection({
    required String host,
    required int port,
  }) async {
    final cleanHost = host.trim();
    if (cleanHost.isEmpty) {
      return (ok: false, message: 'Masukkan IP terlebih dahulu sebelum menguji koneksi.');
    }
    if (!isRunning) {
      return (
        ok: false,
        message: 'Server POS LAN belum dijalankan. Tekan "Jalankan Server POS" terlebih dahulu.',
      );
    }

    final expectedSha = _server.identity?.sha256Hex.toLowerCase() ?? '';
    final effectivePort = port > 0 ? port : _port;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4)
      ..badCertificateCallback = (cert, _, _) {
        if (expectedSha.isEmpty) return true;
        final actual = sha256.convert(cert.der).toString().toLowerCase();
        return actual == expectedSha;
      };

    try {
      final uri = Uri.https('$cleanHost:$effectivePort', '/api/v1/health');
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
      final res = await req.close().timeout(const Duration(seconds: 4));
      final bodyText = await utf8.decodeStream(res).timeout(const Duration(seconds: 3));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = jsonDecode(bodyText);
        if (decoded is Map && (decoded['server_id'] ?? '').toString() == serverId) {
          return (
            ok: true,
            message: 'Koneksi HTTPS terverifikasi ke https://$cleanHost:$effectivePort',
          );
        }
        return (
          ok: true,
          message: 'Server merespons pada https://$cleanHost:$effectivePort (HTTP ${res.statusCode}).',
        );
      }
      return (
        ok: false,
        message: 'Endpoint merespons status HTTP ${res.statusCode}.',
      );
    } catch (e) {
      return (
        ok: false,
        message:
            'Tidak dapat menjangkau https://$cleanHost:$effectivePort ($e). Pastikan Wi-Fi/Hotspot aktif pada antarmuka IP tersebut.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<void> stageCertificateRotation() async {
    await _server.stageCertificateRotation(extraIpAddresses: _localIps);
    await refreshStatus();
  }

  Future<void> retryPrintJob(String jobUuid) async {
    final job = await _dao.retryPrintJob(jobUuid);
    _server.printWorker.scheduleDrain(printerId: job.printerId);
    await refreshStatus();
  }

  Future<void> cancelPrintJob(String jobUuid) async {
    await _dao.cancelPrintJob(jobUuid);
    await refreshStatus();
  }

  Future<int> retryAllFailedPrintJobs() async {
    final res = await _dao.retryAllFailedPrintJobs();
    if (res.count > 0) {
      for (final pid in res.printerIds) {
        _server.printWorker.scheduleDrain(printerId: pid);
      }
      await refreshStatus();
    }
    return res.count;
  }

  Future<int> clearCompletedPrintJobs() async {
    final deleted = await _dao.clearCompletedPrintJobs();
    if (deleted > 0) {
      await refreshStatus();
    }
    return deleted;
  }

  void _onServerConnectionsChanged() {
    unawaited(refreshStatus());
  }

  Future<List<String>> _collectLocalIpv4Addresses() async {
    final ips = <String>[];
    try {
      final fgsIps = await ServerLifecycleBridge.getActiveLocalIps();
      if (fgsIps.isNotEmpty &&
          !fgsIps.contains('Menunggu') &&
          !fgsIps.contains('Tidak tersedia')) {
        for (final part in fgsIps.split(',')) {
          final clean = part.trim();
          if (clean.isNotEmpty && !ips.contains(clean)) {
            ips.add(clean);
          }
        }
      }
    } catch (_) {}

    if (ips.isEmpty) {
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLinkLocal: false,
          includeLoopback: false,
        );
        for (final intf in interfaces) {
          for (final addr in intf.addresses) {
            if (!addr.isLoopback && !ips.contains(addr.address)) {
              ips.add(addr.address);
            }
          }
        }
      } catch (_) {}
    }

    if (ips.isEmpty) {
      ips.add('127.0.0.1');
    }
    return ips;
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _server.printWorker.dispose();
    super.dispose();
  }
}
