import '../utils/work_date_helper.dart';

class AttendanceMethod {
  static const String selfieLiveness = 'selfie_liveness';
  static const String lanSelfie = 'lan_selfie';
  static const String adminCollective = 'admin_collective';
  static const String adminCorrection = 'admin_correction';
  static const String shiftAuthOverride = 'shift_auth_override';

  static const List<String> all = [
    selfieLiveness,
    lanSelfie,
    adminCollective,
    adminCorrection,
    shiftAuthOverride,
  ];

  static bool isAdminProxy(String method) =>
      method == adminCollective ||
      method == adminCorrection ||
      method == shiftAuthOverride;

  static String label(String method) {
    switch (method) {
      case lanSelfie:
        return 'Mandiri (HP Staff)';
      case adminCollective:
        return 'Kolektif Admin';
      case adminCorrection:
        return 'Koreksi Admin';
      case shiftAuthOverride:
        return 'Otorisasi Admin (Buka Shift)';
      case selfieLiveness:
      default:
        return 'Mandiri (Selfie Liveness)';
    }
  }
}

class AttendanceVerificationStatus {
  static const String verifiedLiveness = 'verified_liveness';
  static const String verifiedFallback = 'verified_fallback';
  static const String adminVerified = 'admin_verified';
  static const String corrected = 'corrected';

  static String label(String status) {
    switch (status) {
      case verifiedLiveness:
        return 'Lolos Liveness Wajah';
      case verifiedFallback:
        return 'Mandiri (Tanpa Kamera)';
      case adminVerified:
        return 'Diverifikasi Admin/Supervisor';
      case corrected:
        return 'Dikoreksi Admin';
      default:
        return status;
    }
  }
}

class AttendancePolicyMode {
  static const String strict = 'strict';
  static const String warnOnly = 'warn_only';
  static const String disabled = 'disabled';

  static const List<String> all = [strict, warnOnly, disabled];

  static String normalize(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    if (all.contains(clean)) return clean;
    return strict;
  }
}

class AttendanceModel {
  final int? id;
  final int employeeId;
  final String employeeName;
  final DateTime timestamp; // Effective attendance event time
  final String workDate; // Store-local YYYY-MM-DD work day
  final String type; // 'masuk', 'pulang'
  final String status; // 'tepat_waktu', 'terlambat', 'izin', 'sakit', 'pulang', 'koreksi_admin'
  final int lateMinutes;
  final String challengeCode;
  final String validationHash;
  final String photoPath;
  final bool isLivenessPassed;
  final String deviceInfo;
  final bool isCorrected;
  final String correctionNote;
  final String attendanceMethod;
  final int? recordedByUserId;
  final String recordedByUserName;
  final DateTime recordedAt; // Actual wall-clock time saved to DB
  final String verificationStatus;
  final String notes;
  final int? shiftId;
  final String terminalId;
  final bool isSuperseded;

  AttendanceModel({
    this.id,
    required this.employeeId,
    required this.employeeName,
    required this.timestamp,
    String? workDate,
    required this.type,
    required this.status,
    this.lateMinutes = 0,
    required this.challengeCode,
    required this.validationHash,
    required this.photoPath,
    bool isLivenessPassed = true,
    this.deviceInfo = '',
    this.isCorrected = false,
    this.correctionNote = '',
    this.attendanceMethod = AttendanceMethod.selfieLiveness,
    int? recordedByUserId,
    String? recordedByUserName,
    DateTime? recordedAt,
    String? verificationStatus,
    this.notes = '',
    this.shiftId,
    this.terminalId = 'ADMIN',
    this.isSuperseded = false,
  })  : workDate = (workDate != null && workDate.trim().isNotEmpty)
            ? workDate.trim()
            : WorkDateHelper.resolveWorkDate(timestamp),
        // Never grant fake liveness status on Admin collective/correction records.
        isLivenessPassed =
            AttendanceMethod.isAdminProxy(attendanceMethod) ? false : isLivenessPassed,
        recordedByUserId = recordedByUserId ?? employeeId,
        recordedByUserName = (recordedByUserName != null && recordedByUserName.trim().isNotEmpty)
            ? recordedByUserName.trim()
            : employeeName,
        recordedAt = recordedAt ?? timestamp,
        verificationStatus = (verificationStatus != null && verificationStatus.trim().isNotEmpty)
            ? verificationStatus.trim()
            : _resolveDefaultVerificationStatus(
                method: attendanceMethod,
                livenessPassed:
                    AttendanceMethod.isAdminProxy(attendanceMethod) ? false : isLivenessPassed,
                isCorrected: isCorrected,
              );

  static String _resolveDefaultVerificationStatus({
    required String method,
    required bool livenessPassed,
    required bool isCorrected,
  }) {
    if (method == AttendanceMethod.adminCorrection || isCorrected) {
      return AttendanceVerificationStatus.corrected;
    }
    if (AttendanceMethod.isAdminProxy(method)) {
      return AttendanceVerificationStatus.adminVerified;
    }
    return livenessPassed
        ? AttendanceVerificationStatus.verifiedLiveness
        : AttendanceVerificationStatus.verifiedFallback;
  }

  bool get isLate => status == 'terlambat';
  bool get isAdminProxy => AttendanceMethod.isAdminProxy(attendanceMethod);
  bool get isExcusedLeave => status == 'izin' || status == 'sakit';

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'employee_id': employeeId,
      'employee_name': employeeName,
      'timestamp': timestamp.toIso8601String(),
      'work_date': workDate,
      'type': type,
      'status': status,
      'late_minutes': lateMinutes,
      'challenge_code': challengeCode,
      'validation_hash': validationHash,
      'photo_path': photoPath,
      'is_liveness_passed': isLivenessPassed ? 1 : 0,
      'device_info': deviceInfo,
      'is_corrected': isCorrected ? 1 : 0,
      'correction_note': correctionNote,
      'attendance_method': attendanceMethod,
      'recorded_by_user_id': recordedByUserId,
      'recorded_by_user_name': recordedByUserName,
      'recorded_at': recordedAt.toIso8601String(),
      'verification_status': verificationStatus,
      'notes': notes,
      'shift_id': shiftId,
      'terminal_id': terminalId,
      'is_superseded': isSuperseded ? 1 : 0,
    };
  }

  Map<String, dynamic> toApiJson() => {
        'id': id,
        'employee_id': employeeId,
        'employee_name': employeeName,
        'timestamp': timestamp.toIso8601String(),
        'work_date': workDate,
        'type': type,
        'status': status,
        'late_minutes': lateMinutes,
        'is_liveness_passed': isLivenessPassed,
        'is_corrected': isCorrected,
        'correction_note': correctionNote,
        'attendance_method': attendanceMethod,
        'recorded_by_user_id': recordedByUserId,
        'recorded_by_user_name': recordedByUserName,
        'recorded_at': recordedAt.toIso8601String(),
        'verification_status': verificationStatus,
        'notes': notes,
        'shift_id': shiftId,
        'terminal_id': terminalId,
      };

  factory AttendanceModel.fromMap(Map<String, dynamic> map) {
    final ts = DateTime.parse(map['timestamp'].toString());
    final method = (map['attendance_method'] ?? AttendanceMethod.selfieLiveness).toString();
    final rawLive = (map['is_liveness_passed'] ?? 1) == 1;
    final corrected = (map['is_corrected'] ?? 0) == 1;
    final recRaw = (map['recorded_at'] ?? '').toString().trim();
    final recAt = recRaw.isNotEmpty ? (DateTime.tryParse(recRaw) ?? ts) : ts;
    final wdRaw = (map['work_date'] ?? '').toString().trim();
    final empId = (map['employee_id'] as num).toInt();
    final empName = (map['employee_name'] ?? 'Karyawan').toString();
    final rawRecName = (map['recorded_by_user_name'] ?? '').toString().trim();

    return AttendanceModel(
      id: (map['id'] as num?)?.toInt(),
      employeeId: empId,
      employeeName: empName,
      timestamp: ts,
      workDate: wdRaw.isNotEmpty ? wdRaw : WorkDateHelper.resolveWorkDate(ts),
      type: (map['type'] ?? 'masuk').toString(),
      status: (map['status'] ?? 'tepat_waktu').toString(),
      lateMinutes: (map['late_minutes'] as num?)?.toInt() ?? 0,
      challengeCode: (map['challenge_code'] ?? '').toString(),
      validationHash: (map['validation_hash'] ?? '').toString(),
      photoPath: (map['photo_path'] ?? '').toString(),
      isLivenessPassed: AttendanceMethod.isAdminProxy(method) ? false : rawLive,
      deviceInfo: (map['device_info'] ?? '').toString(),
      isCorrected: corrected,
      correctionNote: (map['correction_note'] ?? '').toString(),
      attendanceMethod: method,
      recordedByUserId: (map['recorded_by_user_id'] as num?)?.toInt() ?? empId,
      recordedByUserName: rawRecName.isNotEmpty ? rawRecName : empName,
      recordedAt: recAt,
      verificationStatus: (map['verification_status'] ?? '').toString(),
      notes: (map['notes'] ?? '').toString(),
      shiftId: (map['shift_id'] as num?)?.toInt(),
      terminalId: (map['terminal_id'] ?? 'ADMIN').toString(),
      isSuperseded: (map['is_superseded'] ?? 0) == 1,
    );
  }
}
