import 'dart:convert';

class AppRoles {
  static const String owner = 'owner';
  static const String admin = 'admin';
  static const String supervisor = 'supervisor';
  static const String cashier = 'cashier';
  static const String warehouse = 'warehouse';
  static const String technician = 'technician';
  static const String delivery = 'delivery';
  static const String sales = 'sales';

  static const List<String> all = [
    owner,
    admin,
    supervisor,
    cashier,
    warehouse,
    technician,
    delivery,
    sales,
  ];

  static String displayName(String role) {
    switch (role) {
      case owner:
        return 'Pemilik (Owner)';
      case admin:
        return 'Administrator';
      case supervisor:
        return 'Supervisor';
      case cashier:
        return 'Kasir';
      case warehouse:
        return 'Staff Gudang';
      case technician:
        return 'Teknisi / Staff Servis';
      case delivery:
        return 'Staff Pengiriman';
      case sales:
        return 'Sales Lapangan';
      default:
        return role;
    }
  }

  static int defaultMaxActiveSessions(String role) {
    switch (role) {
      case supervisor:
      case admin:
        return 2;
      case owner:
        return 3;
      case cashier:
      case warehouse:
      case technician:
      case delivery:
      case sales:
      default:
        return 1;
    }
  }
}

class AppPermissions {
  static const String viewDashboard = 'view_dashboard';
  static const String accessPos = 'access_pos';
  static const String applyDiscount = 'apply_discount';
  static const String voidTransaction = 'void_transaction';
  static const String manageProducts = 'manage_products';
  static const String manageStock = 'manage_stock';
  static const String managePurchases = 'manage_purchases';
  static const String viewReports = 'view_reports';
  static const String viewCostPrice = 'view_cost_price';
  static const String viewProfit = 'view_profit';
  static const String manageCustomers = 'manage_customers';
  static const String manageService = 'manage_service';
  static const String managePrinters = 'manage_printers';
  static const String manageStoreSettings = 'manage_store_settings';
  static const String manageEmployees = 'manage_employees';
  static const String openCashDrawer = 'open_cash_drawer';
  static const String viewAllAttendance = 'view_all_attendance';
  static const String recordCollectiveAttendance = 'record_collective_attendance';
  static const String correctAttendance = 'correct_attendance';
  static const String viewAllShifts = 'view_all_shifts';
  static const String manageOthersShifts = 'manage_others_shifts';

  static const Map<String, String> labels = {
    viewDashboard: 'Dashboard & Ringkasan',
    accessPos: 'Akses Kasir (POS)',
    applyDiscount: 'Beri Diskon Manual & Promo',
    voidTransaction: 'Pembatalan / Retur Transaksi',
    manageProducts: 'Kelola Produk & Harga Jual',
    manageStock: 'Stok Opname & Kadaluarsa',
    managePurchases: 'Pembelian / Restock Supplier',
    viewReports: 'Lihat Laporan Penjualan & Audit',
    viewCostPrice: 'Lihat Harga Modal (HPP)',
    viewProfit: 'Lihat Keuntungan / Laba',
    manageCustomers: 'Pelanggan & Kasbon',
    manageService: 'Modul Jasa Servis',
    managePrinters: 'Pengaturan Printer & Struk',
    manageStoreSettings: 'Pengaturan Toko & Backup',
    manageEmployees: 'Manajemen Karyawan & Hak Akses',
    openCashDrawer: 'Buka Laci Kasir Manual',
    viewAllAttendance: 'Pantau Absensi Seluruh Karyawan',
    recordCollectiveAttendance: 'Absenkan Karyawan Lain (Kolektif)',
    correctAttendance: 'Koreksi Data & Jam Absensi',
    viewAllShifts: 'Pantau Seluruh Shift & Rekap Per Kasir',
    manageOthersShifts: 'Buka / Tutup Paksa Shift Kasir Lain',
  };

  static Map<String, bool> allTrue() => {
        for (final key in labels.keys) key: true,
      };

  static Map<String, bool> defaultForRole(String role) {
    switch (role) {
      case AppRoles.owner:
        return allTrue();
      case AppRoles.admin:
        return {
          viewDashboard: true,
          accessPos: true,
          applyDiscount: true,
          voidTransaction: true,
          manageProducts: true,
          manageStock: true,
          managePurchases: true,
          viewReports: true,
          viewCostPrice: true,
          viewProfit: true,
          manageCustomers: true,
          manageService: true,
          managePrinters: true,
          manageStoreSettings: true,
          manageEmployees: false,
          openCashDrawer: true,
          viewAllAttendance: true,
          recordCollectiveAttendance: true,
          correctAttendance: true,
          viewAllShifts: true,
          manageOthersShifts: true,
        };
      case AppRoles.supervisor:
        return {
          viewDashboard: true,
          accessPos: true,
          applyDiscount: true,
          voidTransaction: true,
          manageProducts: true,
          manageStock: true,
          managePurchases: true,
          viewReports: true,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: true,
          manageService: true,
          managePrinters: true,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: true,
          viewAllAttendance: true,
          recordCollectiveAttendance: true,
          correctAttendance: false,
          viewAllShifts: true,
          manageOthersShifts: true,
        };
      case AppRoles.cashier:
        return {
          viewDashboard: true,
          accessPos: true,
          applyDiscount: false,
          voidTransaction: false,
          manageProducts: false,
          manageStock: false,
          managePurchases: false,
          viewReports: false,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: true,
          manageService: true,
          managePrinters: false,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: false,
          viewAllAttendance: false,
          recordCollectiveAttendance: false,
          correctAttendance: false,
          viewAllShifts: false,
          manageOthersShifts: false,
        };
      case AppRoles.warehouse:
        return {
          viewDashboard: true,
          accessPos: false,
          applyDiscount: false,
          voidTransaction: false,
          manageProducts: true,
          manageStock: true,
          managePurchases: true,
          viewReports: false,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: false,
          manageService: false,
          managePrinters: false,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: false,
          viewAllAttendance: false,
          recordCollectiveAttendance: false,
          correctAttendance: false,
          viewAllShifts: false,
          manageOthersShifts: false,
        };
      case AppRoles.technician:
        return {
          viewDashboard: true,
          accessPos: false,
          applyDiscount: false,
          voidTransaction: false,
          manageProducts: false,
          manageStock: false,
          managePurchases: false,
          viewReports: false,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: true,
          manageService: true,
          managePrinters: false,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: false,
          viewAllAttendance: false,
          recordCollectiveAttendance: false,
          correctAttendance: false,
          viewAllShifts: false,
          manageOthersShifts: false,
        };
      case AppRoles.delivery:
        return {
          viewDashboard: true,
          accessPos: false,
          applyDiscount: false,
          voidTransaction: false,
          manageProducts: false,
          manageStock: true,
          managePurchases: false,
          viewReports: false,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: true,
          manageService: false,
          managePrinters: false,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: false,
          viewAllAttendance: false,
          recordCollectiveAttendance: false,
          correctAttendance: false,
          viewAllShifts: false,
          manageOthersShifts: false,
        };
      case AppRoles.sales:
        return {
          viewDashboard: true,
          accessPos: false,
          applyDiscount: false,
          voidTransaction: false,
          manageProducts: false,
          manageStock: false,
          managePurchases: false,
          viewReports: false,
          viewCostPrice: false,
          viewProfit: false,
          manageCustomers: true,
          manageService: false,
          managePrinters: false,
          manageStoreSettings: false,
          manageEmployees: false,
          openCashDrawer: false,
          viewAllAttendance: false,
          recordCollectiveAttendance: false,
          correctAttendance: false,
          viewAllShifts: false,
          manageOthersShifts: false,
        };
      default:
        return defaultForRole(AppRoles.cashier);
    }
  }
}

class UserModel {
  final int? id;
  final String name;
  final String username;
  final String passwordHash;
  final String passwordSalt;
  final String pin; // Legacy masked field (empty for hashed users)
  final String pinHash;
  final String pinSalt;
  final String hashVersion;
  final String pinLookupHash;
  final int failedPinCount;
  final DateTime? pinLockedUntil;
  final String role;
  final String phone;
  final String? photoPath;
  final Map<String, bool> permissions;
  final bool isActive;
  final int? maxActiveSessions;

  UserModel({
    this.id,
    required this.name,
    this.username = '',
    this.passwordHash = '',
    this.passwordSalt = '',
    this.pin = '',
    this.pinHash = '',
    this.pinSalt = '',
    this.hashVersion = 'v2_pbkdf2_sha256',
    this.pinLookupHash = '',
    this.failedPinCount = 0,
    this.pinLockedUntil,
    required this.role,
    this.phone = '',
    this.photoPath,
    Map<String, bool>? permissions,
    this.isActive = true,
    this.maxActiveSessions,
  }) : permissions = permissions ?? AppPermissions.defaultForRole(role);

  bool get isOwner => role == AppRoles.owner;
  bool get isAdmin => role == AppRoles.admin || isOwner;
  bool get isOwnerOrAdmin => isOwner || isAdmin;
  bool get isSupervisor => role == AppRoles.supervisor || isAdmin;
  bool get isCashier => role == AppRoles.cashier;
  bool get isWarehouse => role == AppRoles.warehouse;
  bool get isTechnician => role == AppRoles.technician;
  bool get isDelivery => role == AppRoles.delivery;
  bool get isSales => role == AppRoles.sales;

  String get roleDisplay => AppRoles.displayName(role);

  bool isPinLocked([DateTime? now]) {
    if (pinLockedUntil == null) return false;
    return (now ?? DateTime.now()).isBefore(pinLockedUntil!);
  }

  bool hasPermission(String permissionKey) {
    if (isOwner) return true;
    return permissions[permissionKey] ?? false;
  }

  bool get canViewAllAttendance =>
      isOwner || hasPermission(AppPermissions.viewAllAttendance);
  bool get canRecordCollectiveAttendance =>
      isOwner || hasPermission(AppPermissions.recordCollectiveAttendance);
  bool get canCorrectAttendance =>
      isOwner || hasPermission(AppPermissions.correctAttendance);
  bool get canViewAllShifts =>
      isOwner || hasPermission(AppPermissions.viewAllShifts);
  bool get canManageOthersShifts =>
      isOwner || hasPermission(AppPermissions.manageOthersShifts);

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'name': name,
      'username': username.isNotEmpty ? username : null,
      'password_hash': passwordHash,
      'password_salt': passwordSalt,
      'pin': pin,
      'pin_hash': pinHash,
      'pin_salt': pinSalt,
      'hash_version': hashVersion,
      'pin_lookup_hash': pinLookupHash,
      'failed_pin_count': failedPinCount,
      'pin_locked_until': pinLockedUntil?.toIso8601String(),
      'role': role,
      'phone': phone,
      'photo_path': photoPath,
      'permissions_json': jsonEncode(permissions),
      'is_active': isActive ? 1 : 0,
      'max_active_sessions': maxActiveSessions,
    };
  }

  factory UserModel.fromMap(Map<String, dynamic> map) {
    final role = (map['role'] ?? AppRoles.cashier).toString();
    Map<String, bool> perms = AppPermissions.defaultForRole(role);
    final rawJson = map['permissions_json'] as String?;
    if (rawJson != null && rawJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
        for (final entry in decoded.entries) {
          perms[entry.key] = entry.value == true;
        }
      } catch (_) {}
    }

    final rawHashVer = (map['hash_version'] ?? '').toString();
    final pinHash = (map['pin_hash'] ?? '').toString();
    final pwHash = (map['password_hash'] ?? '').toString();
    final inferredVersion = rawHashVer.isNotEmpty
        ? rawHashVer
        : ((pinHash.startsWith(r'$pbkdf2-sha256$') || pwHash.startsWith(r'$pbkdf2-sha256$'))
            ? 'v2_pbkdf2_sha256'
            : 'legacy_v1');

    return UserModel(
      id: map['id'] as int?,
      name: (map['name'] ?? '').toString(),
      username: (map['username'] ?? '').toString(),
      passwordHash: pwHash,
      passwordSalt: (map['password_salt'] ?? '').toString(),
      pin: (map['pin'] ?? '').toString(),
      pinHash: pinHash,
      pinSalt: (map['pin_salt'] ?? '').toString(),
      hashVersion: inferredVersion,
      pinLookupHash: (map['pin_lookup_hash'] ?? '').toString(),
      failedPinCount: (map['failed_pin_count'] as num?)?.toInt() ?? 0,
      pinLockedUntil: map['pin_locked_until'] != null
          ? DateTime.tryParse(map['pin_locked_until'].toString())
          : null,
      role: role,
      phone: (map['phone'] ?? '').toString(),
      photoPath: map['photo_path'] as String?,
      permissions: perms,
      isActive: (map['is_active'] ?? 1) == 1,
      maxActiveSessions: (map['max_active_sessions'] as num?)?.toInt(),
    );
  }

  UserModel copyWith({
    int? id,
    String? name,
    String? username,
    String? passwordHash,
    String? passwordSalt,
    String? pin,
    String? pinHash,
    String? pinSalt,
    String? hashVersion,
    String? pinLookupHash,
    int? failedPinCount,
    DateTime? pinLockedUntil,
    bool clearPinLockedUntil = false,
    String? role,
    String? phone,
    String? photoPath,
    Map<String, bool>? permissions,
    bool? isActive,
    int? maxActiveSessions,
    bool clearMaxActiveSessions = false,
  }) {
    return UserModel(
      id: id ?? this.id,
      name: name ?? this.name,
      username: username ?? this.username,
      passwordHash: passwordHash ?? this.passwordHash,
      passwordSalt: passwordSalt ?? this.passwordSalt,
      pin: pin ?? this.pin,
      pinHash: pinHash ?? this.pinHash,
      pinSalt: pinSalt ?? this.pinSalt,
      hashVersion: hashVersion ?? this.hashVersion,
      pinLookupHash: pinLookupHash ?? this.pinLookupHash,
      failedPinCount: failedPinCount ?? this.failedPinCount,
      pinLockedUntil: clearPinLockedUntil ? null : (pinLockedUntil ?? this.pinLockedUntil),
      role: role ?? this.role,
      phone: phone ?? this.phone,
      photoPath: photoPath ?? this.photoPath,
      permissions: permissions ?? Map<String, bool>.from(this.permissions),
      isActive: isActive ?? this.isActive,
      maxActiveSessions: clearMaxActiveSessions ? null : (maxActiveSessions ?? this.maxActiveSessions),
    );
  }
}
