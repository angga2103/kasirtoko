import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../models/attendance.dart';
import '../models/attendance_shift_models.dart';
import '../models/cash_register.dart';
import '../models/cashier_accountability.dart';
import '../models/shift.dart';
import '../models/user.dart';
import '../utils/work_date_helper.dart';
import 'db_helper.dart';

class _AtomicBatchRollbackSentinel implements Exception {
  final CollectiveAttendanceBatchResult result;
  _AtomicBatchRollbackSentinel(this.result);
}

/// Integrated Attendance, Multi-Cashier Shift, Register Accountability, and
/// Daily Store Operations DAO (v13+).
class AttendanceShiftDao {
  final DatabaseHelper _dbHelper;
  static const Uuid _uuid = Uuid();

  AttendanceShiftDao({DatabaseHelper? dbHelper})
      : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  static Future<StoreAttendanceShiftPolicy> getPolicyTxn(
    DatabaseExecutor db,
  ) async {
    final rows = await db.query(
      'store_settings',
      where:
          "key IN ('attendance_required_before_shift', 'shift_start_hour', 'attendance_late_grace_minutes', 'attendance_work_end_hour', 'attendance_require_selfie_for_staff', 'shift_require_close_before_checkout', 'store_utc_offset_minutes', 'drawer_mode')",
    );
    final map = <String, String>{
      for (final r in rows)
        (r['key'] ?? '').toString(): (r['value'] ?? '').toString(),
    };
    return StoreAttendanceShiftPolicy(
      attendanceRequiredBeforeShift: AttendancePolicyMode.normalize(
        map['attendance_required_before_shift'],
      ),
      shiftStartHour: (map['shift_start_hour'] ?? '').trim().isNotEmpty
          ? map['shift_start_hour']!.trim()
          : '08:00',
      lateGraceMinutes:
          (int.tryParse(map['attendance_late_grace_minutes'] ?? '0') ?? 0)
              .clamp(0, 180),
      workEndHour: (map['attendance_work_end_hour'] ?? '').trim().isNotEmpty
          ? map['attendance_work_end_hour']!.trim()
          : '17:00',
      requireSelfieForStaff:
          (map['attendance_require_selfie_for_staff'] ?? '1') == '1',
      shiftRequireCloseBeforeCheckout:
          (map['shift_require_close_before_checkout'] ?? '1') == '1',
      storeUtcOffsetMinutes: WorkDateHelper.parseUtcOffsetMinutes(
        map['store_utc_offset_minutes'],
      ),
      drawerMode: DrawerMode.normalize(map['drawer_mode']),
    );
  }

  /// Resolves [employeeId]'s latest active (un-checked-out) check-in attendance,
  /// supporting both same store-calendar `work_date` AND overnight cross-midnight shifts.
  static Future<AttendanceModel?> findActiveOpenCheckInTxn(
    DatabaseExecutor db,
    int employeeId, {
    DateTime? referenceTime,
    int? storeUtcOffsetMinutes,
    String? explicitWorkDate,
    bool includeExcusedLeave = false,
  }) async {
    final ref = referenceTime ?? DateTime.now();
    final refWall = WorkDateHelper.toStoreWallClock(
      ref,
      storeUtcOffsetMinutes: storeUtcOffsetMinutes,
    );
    final todayWd = (explicitWorkDate != null && explicitWorkDate.trim().isNotEmpty)
        ? explicitWorkDate.trim()
        : WorkDateHelper.formatYmd(refWall);

    Future<AttendanceModel?> checkDay(String wd) async {
      final dayRows = await db.query(
        'attendances',
        where: 'employee_id = ? AND work_date = ? AND is_superseded = 0',
        whereArgs: [employeeId, wd],
        orderBy: 'timestamp DESC, id DESC',
      );
      if (dayRows.isEmpty) return null;
      final atts = dayRows.map((r) => AttendanceModel.fromMap(r)).toList();
      final hasOut = atts.any((a) => a.type == 'pulang');
      if (hasOut) return null;
      for (final a in atts) {
        if (a.type == 'masuk') {
          if (!includeExcusedLeave && a.isExcusedLeave) return null;
          return a;
        }
      }
      return null;
    }

    final sameDay = await checkDay(todayWd);
    if (sameDay != null) return sameDay;

    // Cross-midnight shift support: inspect yesterday's unclosed check-in
    if (explicitWorkDate == null) {
      final prevWd = WorkDateHelper.previousWorkDate(todayWd);
      final prevIn = await checkDay(prevWd);
      if (prevIn != null) {
        final inWall = WorkDateHelper.toStoreWallClock(
          prevIn.timestamp,
          storeUtcOffsetMinutes: storeUtcOffsetMinutes,
        );
        final elapsedHours = refWall.difference(inWall).inHours;
        if (!refWall.isBefore(inWall) && elapsedHours <= 20) {
          return prevIn;
        }
        // Also allow if an active open shift explicitly points to yesterday's check-in
        if (prevIn.id != null) {
          final openLinked = await db.query(
            'shifts',
            columns: ['id'],
            where: "status = 'open' AND attendance_id = ?",
            whereArgs: [prevIn.id],
            limit: 1,
          );
          if (openLinked.isNotEmpty) {
            return prevIn;
          }
        }
      }
    }
    return null;
  }

  /// Resolves the latest check-in record on [workDate] (even if already checked out),
  /// useful for linking reopened shifts or inspecting daily status.
  static Future<AttendanceModel?> findCheckInOnWorkDateTxn(
    DatabaseExecutor db,
    int employeeId,
    String workDate, {
    bool includeExcusedLeave = false,
  }) async {
    final rows = await db.query(
      'attendances',
      where:
          "employee_id = ? AND work_date = ? AND type = 'masuk' AND is_superseded = 0",
      whereArgs: [employeeId, workDate],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final att = AttendanceModel.fromMap(rows.first);
    if (!includeExcusedLeave && att.isExcusedLeave) return null;
    return att;
  }

  static Future<DateTime?> getMaxSystemActivityTimestampTxn(
    DatabaseExecutor db,
  ) async {
    final dates = <DateTime>[];
    for (final q in const [
      'SELECT MAX(COALESCE(NULLIF(recorded_at, \'\'), timestamp)) as dt FROM attendances',
      'SELECT MAX(date) as dt FROM transactions',
      'SELECT MAX(timestamp) as dt FROM audit_logs',
    ]) {
      final r = await db.rawQuery(q);
      final raw = r.first['dt']?.toString();
      if (raw != null && raw.isNotEmpty) {
        final parsed = DateTime.tryParse(raw);
        if (parsed != null) dates.add(parsed);
      }
    }
    if (dates.isEmpty) return null;
    dates.sort();
    return dates.last;
  }

  static Future<List<Map<String, dynamic>>> findOpenShiftsForCashierTxn(
    DatabaseExecutor db,
    int cashierId,
  ) async {
    return db.query(
      'shifts',
      where: "cashier_id = ? AND status = 'open'",
      whereArgs: [cashierId],
      orderBy: 'id DESC',
    );
  }

  /// Records single or multi-employee collective attendance by authorized Admin / Supervisor / Owner.
  ///
  /// - Never sets `isLivenessPassed = true` or `'verified_liveness'` on Admin proxy entries.
  /// - Records `recorded_by_user_id`, `recorded_by_user_name`, `recorded_at`, `timestamp` (effective),
  ///   and writes structured entries to `audit_logs`.
  /// - Supports `atomic: true` (rollback all if any entry fails/skips) AND `atomic: false`
  ///   (commits valid rows cleanly while returning transparent per-employee status).
  Future<CollectiveAttendanceBatchResult> recordCollectiveAttendanceByAdmin({
    required UserModel actor,
    required List<CollectiveAttendanceEntryInput> entries,
    bool atomic = false,
    bool overrideOpenShiftOnCheckout = false,
    String sharedReason = '',
    String terminalId = 'ADMIN',
  }) async {
    if (!actor.canRecordCollectiveAttendance) {
      throw StateError(
        'Akun Anda tidak memiliki izin untuk mencatat absensi karyawan lain.',
      );
    }
    if (entries.isEmpty) {
      throw StateError('Pilih minimal 1 karyawan untuk pencatatan absensi.');
    }

    final db = await _dbHelper.database;
    try {
      return await db.transaction((txn) async {
        final policy = await getPolicyTxn(txn);
        final nowReal = DateTime.now();

        // Validate real system clock on recordedAt (never blocks backdated effective event times!)
        final latestSys = await getMaxSystemActivityTimestampTxn(txn);
        if (latestSys != null &&
            nowReal.isBefore(latestSys.subtract(const Duration(minutes: 2)))) {
          throw StateError(
            'Waktu perangkat sistem terdeteksi mundur dari aktivitas terakhir di database. Sinkronkan jam perangkat terlebih dahulu.',
          );
        }

        final results = <CollectiveAttendanceItemResult>[];
        int createdCount = 0;
        int skippedCount = 0;
        int failedCount = 0;

        for (final entry in entries) {
          final userRows = await txn.query(
            'users',
            where: 'id = ?',
            whereArgs: [entry.employeeId],
            limit: 1,
          );
          if (userRows.isEmpty) {
            failedCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: entry.employeeId,
                employeeName: 'ID #${entry.employeeId}',
                type: entry.type,
                outcome: CollectiveAttendanceItemOutcome.error,
                message: 'Karyawan #${entry.employeeId} tidak ditemukan.',
              ),
            );
            continue;
          }
          final emp = UserModel.fromMap(userRows.first);
          if (!emp.isActive) {
            failedCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: entry.employeeId,
                employeeName: emp.name,
                type: entry.type,
                outcome: CollectiveAttendanceItemOutcome.error,
                message: 'Akun ${emp.name} berstatus nonaktif.',
              ),
            );
            continue;
          }

          final effectiveTime = entry.effectiveTimestamp ?? nowReal;
          final effectiveWall = WorkDateHelper.toStoreWallClock(
            effectiveTime,
            storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
          );
          final realWall = WorkDateHelper.toStoreWallClock(
            nowReal,
            storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
          );
          if (effectiveWall.isAfter(realWall.add(const Duration(minutes: 5)))) {
            failedCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: emp.id!,
                employeeName: emp.name,
                type: entry.type,
                outcome: CollectiveAttendanceItemOutcome.error,
                message: 'Waktu absensi efektif tidak boleh di masa depan.',
              ),
            );
            continue;
          }

          final combinedNote = entry.notes.trim().isNotEmpty
              ? entry.notes.trim()
              : sharedReason.trim();
          final isBackdated = realWall.difference(effectiveWall).inMinutes > 10;
          if ((isBackdated || entry.status == 'izin' || entry.status == 'sakit') &&
              combinedNote.isEmpty) {
            failedCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: emp.id!,
                employeeName: emp.name,
                type: entry.type,
                outcome: CollectiveAttendanceItemOutcome.error,
                message:
                    'Catatan/alasan wajib diisi untuk pencatatan mundur waktu atau status izin/sakit.',
              ),
            );
            continue;
          }

          if (entry.type == 'masuk') {
            final workDate = WorkDateHelper.resolveWorkDate(
              effectiveTime,
              storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
            );
            final existingRows = await txn.query(
              'attendances',
              where:
                  "employee_id = ? AND work_date = ? AND type = 'masuk' AND is_superseded = 0",
              whereArgs: [emp.id, workDate],
              limit: 1,
            );
            if (existingRows.isNotEmpty) {
              final existingAtt = AttendanceModel.fromMap(existingRows.first);
              final hhmm =
                  '${existingAtt.timestamp.hour.toString().padLeft(2, '0')}:${existingAtt.timestamp.minute.toString().padLeft(2, '0')}';
              skippedCount++;
              results.add(
                CollectiveAttendanceItemResult(
                  employeeId: emp.id!,
                  employeeName: emp.name,
                  type: 'masuk',
                  outcome: CollectiveAttendanceItemOutcome.skippedAlreadyPresent,
                  attendanceId: existingAtt.id,
                  workDate: workDate,
                  message:
                      'Sudah tercatat MASUK ($workDate pukul $hhmm). Gunakan Koreksi Absensi jika ingin mengubah.',
                ),
              );
              continue;
            }

            final String resolvedStatus;
            final int lateMinutes;
            if (entry.status == 'izin' || entry.status == 'sakit') {
              resolvedStatus = entry.status!;
              lateMinutes = 0;
            } else {
              final lateness = WorkDateHelper.evaluateLateness(
                effectiveTimestamp: effectiveTime,
                shiftStartHour: policy.shiftStartHour,
                graceMinutes: policy.lateGraceMinutes,
                storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
                workDateOverride: workDate,
              );
              if (entry.status == 'tepat_waktu' && lateness.isLate) {
                resolvedStatus = 'tepat_waktu';
                lateMinutes = 0;
              } else {
                resolvedStatus =
                    lateness.isLate ? 'terlambat' : 'tepat_waktu';
                lateMinutes = lateness.lateMinutes;
              }
            }

            final token =
                'ADM-${_uuid.v4().replaceAll('-', '').substring(0, 8).toUpperCase()}';
            final att = AttendanceModel(
              employeeId: emp.id!,
              employeeName: emp.name,
              timestamp: effectiveTime,
              workDate: workDate,
              type: 'masuk',
              status: resolvedStatus,
              lateMinutes: lateMinutes,
              challengeCode: token,
              validationHash: '#ADM-$token',
              photoPath: '',
              isLivenessPassed: false, // Explicitly no fake liveness
              deviceInfo: 'Admin Collective ($terminalId)',
              attendanceMethod: AttendanceMethod.adminCollective,
              recordedByUserId: actor.id,
              recordedByUserName: actor.name,
              recordedAt: nowReal,
              verificationStatus: AttendanceVerificationStatus.adminVerified,
              notes: combinedNote,
              terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : 'ADMIN',
            );
            final attId = await txn.insert('attendances', att.toMap());
            await txn.insert('audit_logs', {
              'timestamp': nowReal.toIso8601String(),
              'user_id': actor.id ?? 0,
              'user_name': actor.name,
              'user_role': actor.role,
              'action_type': 'absensi_kolektif_admin',
              'module': 'Absensi',
              'object_id': 'ATT-$attId',
              'before_value': 'status=belum_hadir, work_date=$workDate',
              'after_value':
                  'status=$resolvedStatus, late=$lateMinutes, effective=${effectiveTime.toIso8601String()}, method=${AttendanceMethod.adminCollective}',
              'details':
                  '${actor.name} mencatat kehadiran MASUK ${emp.name} ($resolvedStatus, tanggal kerja $workDate)${combinedNote.isNotEmpty ? ": $combinedNote" : ""}',
            });
            createdCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: emp.id!,
                employeeName: emp.name,
                type: 'masuk',
                outcome: CollectiveAttendanceItemOutcome.created,
                attendanceId: attId,
                workDate: workDate,
                message: 'Hadir dicatat ($resolvedStatus).',
              ),
            );
          } else if (entry.type == 'pulang') {
            final openIn = await findActiveOpenCheckInTxn(
              txn,
              emp.id!,
              referenceTime: effectiveTime,
              storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
              includeExcusedLeave: false,
            );
            if (openIn == null) {
              skippedCount++;
              results.add(
                CollectiveAttendanceItemResult(
                  employeeId: emp.id!,
                  employeeName: emp.name,
                  type: 'pulang',
                  outcome: CollectiveAttendanceItemOutcome.skippedNoCheckIn,
                  message:
                      'Belum ada absensi MASUK aktif (atau sudah absen PULANG).',
                ),
              );
              continue;
            }
            if (effectiveTime.isBefore(openIn.timestamp)) {
              failedCount++;
              results.add(
                CollectiveAttendanceItemResult(
                  employeeId: emp.id!,
                  employeeName: emp.name,
                  type: 'pulang',
                  outcome: CollectiveAttendanceItemOutcome.error,
                  message:
                      'Waktu pulang tidak boleh mendahului jam masuk (${openIn.timestamp.hour.toString().padLeft(2, '0')}:${openIn.timestamp.minute.toString().padLeft(2, '0')}).',
                ),
              );
              continue;
            }

            final openShifts = await findOpenShiftsForCashierTxn(txn, emp.id!);
            if (policy.shiftRequireCloseBeforeCheckout &&
                openShifts.isNotEmpty) {
              final activeShiftId = (openShifts.first['id'] as num).toInt();
              if (!overrideOpenShiftOnCheckout) {
                failedCount++;
                results.add(
                  CollectiveAttendanceItemResult(
                    employeeId: emp.id!,
                    employeeName: emp.name,
                    type: 'pulang',
                    outcome: CollectiveAttendanceItemOutcome.blockedOpenShift,
                    workDate: openIn.workDate,
                    message:
                        'Shift Kasir #$activeShiftId masih aktif. Tutup shift terlebih dahulu atau gunakan otorisasi tutup paksa Admin.',
                  ),
                );
                continue;
              }
              if (!actor.canManageOthersShifts && !actor.isOwnerOrAdmin) {
                failedCount++;
                results.add(
                  CollectiveAttendanceItemResult(
                    employeeId: emp.id!,
                    employeeName: emp.name,
                    type: 'pulang',
                    outcome: CollectiveAttendanceItemOutcome.blockedOpenShift,
                    workDate: openIn.workDate,
                    message:
                        'Anda tidak memiliki izin manage_others_shifts untuk override check-out saat shift masih aktif.',
                  ),
                );
                continue;
              }
              if (combinedNote.isEmpty) {
                failedCount++;
                results.add(
                  CollectiveAttendanceItemResult(
                    employeeId: emp.id!,
                    employeeName: emp.name,
                    type: 'pulang',
                    outcome: CollectiveAttendanceItemOutcome.blockedOpenShift,
                    workDate: openIn.workDate,
                    message:
                        'Alasan wajib diisi untuk otorisasi absen pulang saat shift #$activeShiftId masih aktif.',
                  ),
                );
                continue;
              }
            }

            final token =
                'ADMOUT-${_uuid.v4().replaceAll('-', '').substring(0, 8).toUpperCase()}';
            final attOut = AttendanceModel(
              employeeId: emp.id!,
              employeeName: emp.name,
              timestamp: effectiveTime,
              workDate: openIn.workDate,
              type: 'pulang',
              status: 'pulang',
              lateMinutes: 0,
              challengeCode: token,
              validationHash: '#ADM-$token',
              photoPath: '',
              isLivenessPassed: false,
              deviceInfo: 'Admin Collective ($terminalId)',
              attendanceMethod: AttendanceMethod.adminCollective,
              recordedByUserId: actor.id,
              recordedByUserName: actor.name,
              recordedAt: nowReal,
              verificationStatus: AttendanceVerificationStatus.adminVerified,
              notes: combinedNote,
              terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : 'ADMIN',
            );
            final outId = await txn.insert('attendances', attOut.toMap());
            final actionType = (overrideOpenShiftOnCheckout && openShifts.isNotEmpty)
                ? 'absensi_pulang_paksa_shift_aktif'
                : 'absensi_kolektif_admin';
            await txn.insert('audit_logs', {
              'timestamp': nowReal.toIso8601String(),
              'user_id': actor.id ?? 0,
              'user_name': actor.name,
              'user_role': actor.role,
              'action_type': actionType,
              'module': 'Absensi',
              'object_id': 'ATT-$outId',
              'before_value':
                  'work_date=${openIn.workDate}, check_in_id=${openIn.id}, open_shifts=${openShifts.length}',
              'after_value':
                  'type=pulang, effective=${effectiveTime.toIso8601String()}, override=$overrideOpenShiftOnCheckout',
              'details':
                  '${actor.name} mencatat PULANG ${emp.name} (work_date=${openIn.workDate})${combinedNote.isNotEmpty ? ": $combinedNote" : ""}',
            });
            createdCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: emp.id!,
                employeeName: emp.name,
                type: 'pulang',
                outcome: CollectiveAttendanceItemOutcome.created,
                attendanceId: outId,
                workDate: openIn.workDate,
                message: 'Absen pulang dicatat.',
              ),
            );
          } else {
            failedCount++;
            results.add(
              CollectiveAttendanceItemResult(
                employeeId: emp.id!,
                employeeName: emp.name,
                type: entry.type,
                outcome: CollectiveAttendanceItemOutcome.error,
                message: 'Jenis absensi tidak dikenal: ${entry.type}',
              ),
            );
          }
        }

        final batchResult = CollectiveAttendanceBatchResult(
          atomic: atomic,
          rolledBack: atomic && (failedCount > 0 || skippedCount > 0),
          totalRequested: entries.length,
          createdCount: createdCount,
          skippedCount: skippedCount,
          failedCount: failedCount,
          items: results,
        );

        if (batchResult.rolledBack) {
          throw _AtomicBatchRollbackSentinel(batchResult);
        }

        return batchResult;
      });
    } on _AtomicBatchRollbackSentinel catch (rollback) {
      return CollectiveAttendanceBatchResult(
        atomic: true,
        rolledBack: true,
        totalRequested: rollback.result.totalRequested,
        createdCount: 0,
        skippedCount: rollback.result.skippedCount,
        failedCount: rollback.result.failedCount,
        items: rollback.result.items,
      );
    }
  }

  /// Ensures an active check-in attendance exists for [shift.cashierId] when
  /// [adminAuthorizer] provides explicit override authorization upon shift opening.
  static Future<int?> authorizeMissingAttendanceForShiftTxn(
    DatabaseExecutor txn, {
    required ShiftModel shift,
    required UserModel adminAuthorizer,
    required String overrideReason,
    required StoreAttendanceShiftPolicy policy,
  }) async {
    if (!adminAuthorizer.canRecordCollectiveAttendance &&
        !adminAuthorizer.canManageOthersShifts) {
      throw StateError(
        'Akun ${adminAuthorizer.name} tidak memiliki izin otorisasi absensi buka shift.',
      );
    }
    if (overrideReason.trim().isEmpty) {
      throw StateError(
        'Alasan otorisasi Admin wajib diisi saat membukakan shift tanpa absensi masuk.',
      );
    }

    final nowReal = DateTime.now();
    final workDate = WorkDateHelper.resolveWorkDate(
      shift.startTime,
      storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
    );

    final existingSameDayIn = await txn.query(
      'attendances',
      where:
          "employee_id = ? AND work_date = ? AND type = 'masuk' AND is_superseded = 0",
      whereArgs: [shift.cashierId, workDate],
      limit: 1,
    );

    int? linkedAttendanceId;
    if (existingSameDayIn.isEmpty) {
      final lateness = WorkDateHelper.evaluateLateness(
        effectiveTimestamp: shift.startTime,
        shiftStartHour: policy.shiftStartHour,
        graceMinutes: policy.lateGraceMinutes,
        storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
        workDateOverride: workDate,
      );
      final token =
          'AUTHSHIFT-${_uuid.v4().replaceAll('-', '').substring(0, 8).toUpperCase()}';
      final status = lateness.isLate ? 'terlambat' : 'tepat_waktu';
      final att = AttendanceModel(
        employeeId: shift.cashierId,
        employeeName: shift.cashierName,
        timestamp: shift.startTime,
        workDate: workDate,
        type: 'masuk',
        status: status,
        lateMinutes: lateness.lateMinutes,
        challengeCode: token,
        validationHash: '#AUTHSHIFT-$token',
        photoPath: '',
        isLivenessPassed: false, // Never fake liveness
        deviceInfo: 'Admin Shift Override (${shift.terminalId})',
        attendanceMethod: AttendanceMethod.shiftAuthOverride,
        recordedByUserId: adminAuthorizer.id,
        recordedByUserName: adminAuthorizer.name,
        recordedAt: nowReal,
        verificationStatus: AttendanceVerificationStatus.adminVerified,
        notes: 'Otorisasi Admin buka shift: ${overrideReason.trim()}',
        terminalId: shift.terminalId,
      );
      linkedAttendanceId = await txn.insert('attendances', att.toMap());
      await txn.insert('audit_logs', {
        'timestamp': nowReal.toIso8601String(),
        'user_id': adminAuthorizer.id ?? 0,
        'user_name': adminAuthorizer.name,
        'user_role': adminAuthorizer.role,
        'action_type': 'absensi_otorisasi_buka_shift',
        'module': 'Absensi',
        'object_id': 'ATT-$linkedAttendanceId',
        'before_value': 'attendance=belum_hadir, work_date=$workDate',
        'after_value':
            'attendance_id=$linkedAttendanceId, status=$status, method=${AttendanceMethod.shiftAuthOverride}',
        'details':
            '${adminAuthorizer.name} mengotorisasi kehadiran MASUK ${shift.cashierName} saat membuka shift: ${overrideReason.trim()}',
      });
    } else {
      linkedAttendanceId = (existingSameDayIn.first['id'] as num?)?.toInt();
      await txn.insert('audit_logs', {
        'timestamp': nowReal.toIso8601String(),
        'user_id': adminAuthorizer.id ?? 0,
        'user_name': adminAuthorizer.name,
        'user_role': adminAuthorizer.role,
        'action_type': 'override_shift_tanpa_absen',
        'module': 'Shift',
        'object_id': 'USER-${shift.cashierId}',
        'before_value': 'work_date=$workDate (sudah pulang / non-active)',
        'after_value': 'linked_attendance_id=$linkedAttendanceId',
        'details':
            '${adminAuthorizer.name} mengizinkan pembukaan shift tambahan untuk ${shift.cashierName}: ${overrideReason.trim()}',
      });
    }
    return linkedAttendanceId;
  }

  /// Resolves today's or closed shifts & employee operational breakdown for
  /// Owner / Admin / Supervisor real-time monitoring dashboard.
  Future<DailyOperationsDashboardSnapshot> getDailyOperationsDashboardSnapshot({
    String? workDate,
  }) async {
    final db = await _dbHelper.database;
    final policy = await getPolicyTxn(db);
    final nowWall = WorkDateHelper.storeNow(
      storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
    );
    final targetWd = (workDate != null && workDate.trim().isNotEmpty)
        ? workDate.trim()
        : WorkDateHelper.formatYmd(nowWall);
    final isTodayQuery = targetWd == WorkDateHelper.formatYmd(nowWall);

    // 1. Load employees (active + any user currently holding an open shift)
    final allUsersRows = await db.query(
      'users',
      orderBy: 'is_active DESC, id ASC',
    );
    final allUsers = allUsersRows.map((m) => UserModel.fromMap(m)).toList();

    // 2. Load non-superseded attendances for workDate
    final attRows = await db.query(
      'attendances',
      where: 'work_date = ? AND is_superseded = 0',
      whereArgs: [targetWd],
      orderBy: 'timestamp ASC, id ASC',
    );
    final attsByEmp = <int, List<AttendanceModel>>{};
    for (final r in attRows) {
      final att = AttendanceModel.fromMap(r);
      attsByEmp.putIfAbsent(att.employeeId, () => []).add(att);
    }

    // 3. Load open shifts globally + shifts closed on targetWd
    final openShiftRows = await db.query(
      'shifts',
      where: "status = 'open'",
      orderBy: 'id ASC',
    );
    final openShifts = openShiftRows.map((m) => ShiftModel.fromMap(m)).toList();

    final closedShiftRows = await db.query(
      'shifts',
      where: "status != 'open' AND work_date = ?",
      whereArgs: [targetWd],
      orderBy: 'id DESC',
    );
    final closedShiftsToday =
        closedShiftRows.map((m) => ShiftModel.fromMap(m)).toList();

    // 4. Open personal accountability sessions (captures SHARED_DRAWER co-cashiers too)
    final openAcctRows = await db.query(
      'cashier_accountability_sessions',
      where: "session_state = 'open'",
      orderBy: 'id ASC',
    );
    final openAcctByCashier = <int, CashierAccountabilitySessionModel>{};
    for (final r in openAcctRows) {
      final s = CashierAccountabilitySessionModel.fromMap(r);
      openAcctByCashier.putIfAbsent(s.cashierId, () => s);
    }

    // 5. Query per-cashier transactions today / on open shifts for metrics & SHARED_DRAWER breakdown
    final allRelevantShiftIds = <int>{
      for (final s in openShifts)
        if (s.id != null) s.id!,
      for (final s in closedShiftsToday)
        if (s.id != null) s.id!,
    };
    final sharedShiftBreakdowns = <int, List<SharedDrawerCashierBreakdown>>{};
    final trxCountByCashier = <int, int>{};
    final salesTotalByCashier = <int, double>{};

    if (allRelevantShiftIds.isNotEmpty) {
      final placeholders = List.filled(allRelevantShiftIds.length, '?').join(',');
      final breakdownRows = await db.rawQuery('''
        SELECT
          shift_id,
          cashier_id,
          cashier_name,
          MAX(attendance_id) AS attendance_id,
          terminal_id,
          MAX(accountability_session_id) AS accountability_session_id,
          COUNT(*) AS trx_count,
          COALESCE(SUM(grand_total), 0) AS total_sales,
          COALESCE(SUM(COALESCE(cash_amount, 0)), 0) AS cash_sales,
          COALESCE(SUM(COALESCE(qris_amount, 0)), 0) AS qris_sales,
          COALESCE(SUM(COALESCE(transfer_amount, 0)), 0) AS transfer_sales,
          COALESCE(SUM(COALESCE(kasbon_amount, 0)), 0) AS kasbon_sales,
          COALESCE(SUM(COALESCE(credit_used, 0)), 0) AS credit_used
        FROM transactions
        WHERE status != 'voided' AND shift_id IN ($placeholders)
        GROUP BY shift_id, cashier_id, terminal_id
        ORDER BY shift_id ASC, total_sales DESC
      ''', allRelevantShiftIds.toList());

      for (final r in breakdownRows) {
        final sId = (r['shift_id'] as num).toInt();
        final cId = (r['cashier_id'] as num).toInt();
        final cnt = (r['trx_count'] as num).toInt();
        final tot = (r['total_sales'] as num).toDouble();
        sharedShiftBreakdowns.putIfAbsent(sId, () => []).add(
              SharedDrawerCashierBreakdown(
                shiftId: sId,
                cashierId: cId,
                cashierName: (r['cashier_name'] ?? 'Kasir').toString(),
                attendanceId: (r['attendance_id'] as num?)?.toInt(),
                terminalId: (r['terminal_id'] ?? 'ADMIN').toString(),
                accountabilitySessionId:
                    (r['accountability_session_id'] as num?)?.toInt(),
                trxCount: cnt,
                totalSales: tot,
                cashSales: (r['cash_sales'] as num).toDouble(),
                qrisSales: (r['qris_sales'] as num).toDouble(),
                transferSales: (r['transfer_sales'] as num).toDouble(),
                kasbonSales: (r['kasbon_sales'] as num).toDouble(),
                creditUsed: (r['credit_used'] as num).toDouble(),
              ),
            );
      }
    }

    // Also aggregate daily sales per cashier strictly on targetWd
    final dayStartIso = '${targetWd}T00:00:00';
    final dayEndIso = '${targetWd}T23:59:59.999999';
    final dailySalesRows = await db.rawQuery('''
      SELECT
        cashier_id,
        COUNT(*) AS trx_count,
        COALESCE(SUM(grand_total), 0) AS total_sales
      FROM transactions
      WHERE status != 'voided' AND date >= ? AND date <= ?
      GROUP BY cashier_id
    ''', [dayStartIso, dayEndIso]);
    for (final r in dailySalesRows) {
      final cId = (r['cashier_id'] as num).toInt();
      trxCountByCashier[cId] = (r['trx_count'] as num).toInt();
      salesTotalByCashier[cId] = (r['total_sales'] as num).toDouble();
    }

    // Parse work end hour to flag forgot-checkout alerts cleanly
    final endParts = policy.workEndHour.split(':');
    final endHour = endParts.isNotEmpty ? (int.tryParse(endParts[0]) ?? 17) : 17;
    final endMin = endParts.length > 1 ? (int.tryParse(endParts[1]) ?? 0) : 0;
    final targetDateParsed = WorkDateHelper.parseWorkDate(targetWd) ?? nowWall;
    final scheduledWorkEnd = DateTime(
      targetDateParsed.year,
      targetDateParsed.month,
      targetDateParsed.day,
      endHour.clamp(0, 23),
      endMin.clamp(0, 59),
    );
    final pastWorkEnd = isTodayQuery
        ? nowWall.isAfter(scheduledWorkEnd)
        : targetWd.compareTo(WorkDateHelper.formatYmd(nowWall)) < 0;

    // 6. Build per-employee status cards
    final statuses = <DailyEmployeeOperationalStatus>[];
    int presentCount = 0;
    int absentCount = 0;
    int excusedCount = 0;
    int lateCount = 0;
    int nonShiftWorkingCount = 0;
    int notCheckedOutCount = 0;

    final openShiftCashierIds = openShifts.map((s) => s.cashierId).toSet();

    for (final emp in allUsers) {
      final empId = emp.id;
      if (empId == null) continue;
      // Exclude inactive employees unless they somehow hold an active shift or attendance on targetWd
      final empAtts = attsByEmp[empId] ?? const [];
      final hasOpenShift = openShiftCashierIds.contains(empId);
      if (!emp.isActive && empAtts.isEmpty && !hasOpenShift) continue;

      AttendanceModel? checkIn;
      AttendanceModel? checkOut;
      for (final a in empAtts) {
        if (a.type == 'masuk') checkIn = a;
        if (a.type == 'pulang') checkOut = a;
      }

      // Cross-midnight helper: if today has no checkIn, check if open shift links an active yesterday check-in
      ShiftModel? activeShift;
      for (final s in openShifts) {
        if (s.cashierId == empId) {
          activeShift = s;
          break;
        }
      }
      if (checkIn == null && isTodayQuery && activeShift?.attendanceId != null) {
        final linkedRows = await db.query(
          'attendances',
          where: 'id = ? AND is_superseded = 0',
          whereArgs: [activeShift!.attendanceId],
          limit: 1,
        );
        if (linkedRows.isNotEmpty) {
          checkIn = AttendanceModel.fromMap(linkedRows.first);
          final outSameWd = await db.query(
            'attendances',
            where:
                "employee_id = ? AND work_date = ? AND type = 'pulang' AND is_superseded = 0",
            whereArgs: [empId, checkIn.workDate],
            limit: 1,
          );
          if (outSameWd.isNotEmpty) {
            checkOut = AttendanceModel.fromMap(outSameWd.first);
          }
        }
      }

      final empClosedToday =
          closedShiftsToday.where((s) => s.cashierId == empId).toList();
      final isShiftCapableRole = emp.hasPermission(AppPermissions.accessPos);

      final openAcct = openAcctByCashier[empId];
      // Identify co-cashier working under another user's SHARED_DRAWER open shift
      ShiftModel? coCashierSharedShift;
      if (activeShift == null && openAcct?.shiftId != null) {
        for (final s in openShifts) {
          if (s.id == openAcct!.shiftId) {
            coCashierSharedShift = s;
            break;
          }
        }
      }

      final effectiveOpenShift = activeShift ?? coCashierSharedShift;
      final bool isPresent = checkIn != null && !checkIn.isExcusedLeave;
      final bool isExcused = checkIn != null && checkIn.isExcusedLeave;

      if (emp.isActive) {
        if (isPresent) {
          presentCount++;
          if (checkIn.isLate) lateCount++;
          if (checkOut == null) notCheckedOutCount++;
        } else if (isExcused) {
          excusedCount++;
        } else {
          absentCount++;
        }
      }

      final bool staleShift = activeShift != null &&
          nowWall
                  .difference(
                    WorkDateHelper.toStoreWallClock(
                      activeShift.startTime,
                      storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
                    ),
                  )
                  .inHours >=
              14;
      final bool forgotCheckout =
          isPresent && checkOut == null && pastWorkEnd;

      final String category;
      if (isExcused) {
        category = OperationalCategory.excused;
      } else if (!isPresent) {
        category = OperationalCategory.absent;
      } else if (checkOut != null) {
        category = OperationalCategory.checkedOutDone;
      } else if (effectiveOpenShift != null) {
        category = OperationalCategory.activeCashierShift;
      } else if (empClosedToday.isNotEmpty) {
        category = OperationalCategory.closedShiftPendingCheckout;
      } else if (!isShiftCapableRole) {
        category = OperationalCategory.workingNonShift;
        if (emp.isActive) nonShiftWorkingCount++;
      } else {
        category = OperationalCategory.presentNoShiftCashier;
      }

      statuses.add(
        DailyEmployeeOperationalStatus(
          employee: emp,
          checkIn: checkIn,
          checkOut: checkOut,
          activeShift: effectiveOpenShift,
          closedShiftsToday: empClosedToday,
          activeAccountability: openAcct,
          todaySalesTotal: salesTotalByCashier[empId] ?? 0.0,
          todayTrxCount: trxCountByCashier[empId] ?? 0,
          isShiftCapableRole: isShiftCapableRole,
          forgotCheckoutAlert: forgotCheckout,
          forgotCloseShiftAlert: staleShift,
          operationalCategory: category,
        ),
      );
    }

    return DailyOperationsDashboardSnapshot(
      workDate: targetWd,
      policy: policy,
      totalEmployees: allUsers.where((u) => u.isActive).length,
      presentCount: presentCount,
      absentCount: absentCount,
      excusedCount: excusedCount,
      lateCount: lateCount,
      nonShiftWorkingCount: nonShiftWorkingCount,
      activeCashierShiftsCount: openShifts.length,
      closedCashierShiftsCount: closedShiftsToday.length,
      notCheckedOutCount: notCheckedOutCount,
      employees: statuses,
      activeShifts: openShifts,
      closedShiftsToday: closedShiftsToday,
      sharedShiftBreakdowns: sharedShiftBreakdowns,
    );
  }

  /// Resolves an employee's active shift + daily attendance summary for POS/Camera/Shift UIs.
  Future<({
    AttendanceModel? activeCheckIn,
    AttendanceModel? todayCheckOut,
    ShiftModel? activeShift,
    StoreAttendanceShiftPolicy policy,
  })> getEmployeeCurrentStatus(int employeeId, {DateTime? now}) async {
    final db = await _dbHelper.database;
    final policy = await getPolicyTxn(db);
    final ref = now ?? DateTime.now();
    final activeIn = await findActiveOpenCheckInTxn(
      db,
      employeeId,
      referenceTime: ref,
      storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
      includeExcusedLeave: true,
    );
    AttendanceModel? checkOut;
    if (activeIn == null) {
      final todayWd = WorkDateHelper.resolveWorkDate(
        ref,
        storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
      );
      final outRows = await db.query(
        'attendances',
        where:
            "employee_id = ? AND work_date = ? AND type = 'pulang' AND is_superseded = 0",
        whereArgs: [employeeId, todayWd],
        orderBy: 'id DESC',
        limit: 1,
      );
      if (outRows.isNotEmpty) {
        checkOut = AttendanceModel.fromMap(outRows.first);
      }
    }
    final openShiftRows = await findOpenShiftsForCashierTxn(db, employeeId);
    final activeShift =
        openShiftRows.isNotEmpty ? ShiftModel.fromMap(openShiftRows.first) : null;
    final todayIn = activeIn ??
        await findCheckInOnWorkDateTxn(
          db,
          employeeId,
          WorkDateHelper.resolveWorkDate(
            ref,
            storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
          ),
          includeExcusedLeave: true,
        );
    return (
      activeCheckIn: todayIn,
      todayCheckOut: checkOut,
      activeShift: activeShift,
      policy: policy,
    );
  }

  /// Admin/Owner recovery workflow: forcefully closes an employee's forgotten/open shift
  /// (with full audit log & variance calculation) and optionally checks them out.
  Future<({ShiftModel closedShift, int? checkOutAttendanceId})>
      adminForceCloseShiftAndCheckout({
    required int shiftId,
    required UserModel admin,
    required double actualCash,
    required String note,
    bool alsoRecordCheckOut = true,
    DateTime? checkOutTimestamp,
  }) async {
    if (!admin.canManageOthersShifts && !admin.isOwnerOrAdmin) {
      throw StateError(
        'Hanya Owner / Admin / Supervisor berwenang yang dapat menutup paksa shift kasir.',
      );
    }
    if (alsoRecordCheckOut && !admin.canRecordCollectiveAttendance) {
      throw StateError(
        'Akun ${admin.name} tidak memiliki izin record_collective_attendance untuk mencatat absen pulang sekaligus.',
      );
    }
    if (note.trim().isEmpty) {
      throw StateError('Alasan penutupan paksa shift wajib diisi untuk jejak audit.');
    }

    await _dbHelper.closeShift(
      shiftId,
      actualCash,
      0.0,
      note.trim(),
      closedBy: admin,
      closeReason: ShiftCloseReason.adminForceClose,
    );

    final db = await _dbHelper.database;
    final shiftRow = (await db.query('shifts', where: 'id = ?', whereArgs: [shiftId], limit: 1))
        .first;
    final closedShift = ShiftModel.fromMap(shiftRow);

    int? outAttId;
    if (alsoRecordCheckOut) {
      final batch = await recordCollectiveAttendanceByAdmin(
        actor: admin,
        entries: [
          CollectiveAttendanceEntryInput(
            employeeId: closedShift.cashierId,
            type: 'pulang',
            effectiveTimestamp: checkOutTimestamp ?? DateTime.now(),
            notes: 'Otomatis setelah tutup paksa Shift #$shiftId: ${note.trim()}',
          ),
        ],
        atomic: false,
        terminalId: closedShift.terminalId,
      );
      if (batch.items.isNotEmpty && batch.items.first.isSuccess) {
        outAttId = batch.items.first.attendanceId;
      }
    }

    return (closedShift: closedShift, checkOutAttendanceId: outAttId);
  }
}
