import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../models/cash_flow.dart';
import '../models/cash_register.dart';
import '../models/cashier_accountability.dart';
import '../models/shift.dart';
import '../models/user.dart';
import 'attendance_shift_dao.dart';
import 'db_helper.dart';

class CashierAccountabilityDao {
  final DatabaseHelper _dbHelper;

  CashierAccountabilityDao({DatabaseHelper? dbHelper})
      : _dbHelper = dbHelper ?? DatabaseHelper.instance;

  static String _generateCode(String prefix) {
    final now = DateTime.now();
    final ymd =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final shortId = const Uuid().v4().replaceAll('-', '').substring(0, 6).toUpperCase();
    return '$prefix-$ymd-$shortId';
  }

  static void _requireAdminOrOwner(UserModel actor, String actionLabel) {
    if (!actor.isOwnerOrAdmin) {
      throw StateError('Hanya Owner atau Admin yang berwenang untuk $actionLabel.');
    }
  }

  Future<void> _insertEventAndAuditTxn(
    Transaction txn, {
    required int accountabilitySessionId,
    required String eventType,
    required int actorUserId,
    required String actorName,
    String actorRole = AppRoles.cashier,
    int? confirmerUserId,
    String confirmerName = '',
    String referenceType = '',
    String referenceId = '',
    double amount = 0.0,
    String beforeValue = '',
    String afterValue = '',
    required String note,
  }) async {
    final nowIso = DateTime.now().toIso8601String();
    await txn.insert('cashier_accountability_events', {
      'accountability_session_id': accountabilitySessionId,
      'event_type': eventType,
      'actor_user_id': actorUserId,
      'actor_name': actorName,
      'confirmer_user_id': confirmerUserId,
      'confirmer_name': confirmerName,
      'reference_type': referenceType,
      'reference_id': referenceId,
      'amount': amount,
      'note': note,
      'created_at': nowIso,
    });

    await txn.insert('audit_logs', {
      'timestamp': nowIso,
      'user_id': actorUserId,
      'user_name': actorName,
      'user_role': actorRole,
      'action_type': eventType,
      'module': 'Kasir & Setoran',
      'object_id': referenceId.isNotEmpty
          ? referenceId
          : 'ACCT-$accountabilitySessionId',
      'before_value': beforeValue,
      'after_value': afterValue,
      'details': note,
    });
  }

  // ==================== SESSION LIFECYCLE ====================

  Future<CashierAccountabilitySessionModel?> getOpenSessionForCashier(
    int cashierId,
  ) async {
    final db = await _dbHelper.database;
    return getOpenSessionForCashierTxn(db, cashierId);
  }

  static Future<CashierAccountabilitySessionModel?> getOpenSessionForCashierTxn(
    DatabaseExecutor db,
    int cashierId,
  ) async {
    final rows = await db.query(
      'cashier_accountability_sessions',
      where: "cashier_id = ? AND session_state = 'open'",
      whereArgs: [cashierId],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return CashierAccountabilitySessionModel.fromMap(rows.first);
  }

  Future<CashierAccountabilitySessionModel?> getSessionById(int id) async {
    final db = await _dbHelper.database;
    final rows = await db.query(
      'cashier_accountability_sessions',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return CashierAccountabilitySessionModel.fromMap(rows.first);
  }

  /// Opens a new per-cashier digital accountability session without requiring physical hardware.
  /// Idempotent when [openIdempotencyKey] is reused.
  Future<({CashierAccountabilitySessionModel session, bool idempotentReplay})>
      openSession({
    required int cashierId,
    required String cashierName,
    String terminalId = 'ADMIN',
    int? shiftId,
    int? attendanceId,
    int? cashRegisterId,
    String storageType = StorageContainerType.cashBox,
    String? storageLabel,
    double openingCash = 0.0,
    String notes = '',
    String? openIdempotencyKey,
  }) async {
    if (openingCash < 0) {
      throw StateError('Saldo awal kasir tidak boleh negatif.');
    }
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final cleanIdem = openIdempotencyKey?.trim();
      final existing = await getOpenSessionForCashierTxn(txn, cashierId);
      if (existing != null) {
        if (cleanIdem != null &&
            cleanIdem.isNotEmpty &&
            existing.notes.contains('[IDEM:$cleanIdem]')) {
          return (session: existing, idempotentReplay: true);
        }
        throw StateError(
          'Kasir "$cashierName" masih memiliki sesi pertanggungjawaban aktif (#${existing.sessionCode}). Tutup sesi tersebut terlebih dahulu sebelum membuka sesi baru.',
        );
      }

      if (cleanIdem != null && cleanIdem.isNotEmpty) {
        final byIdem = await txn.query(
          'cashier_accountability_sessions',
          where: 'notes LIKE ?',
          whereArgs: ['%[IDEM:$cleanIdem]%'],
          limit: 1,
        );
        if (byIdem.isNotEmpty) {
          return (
            session: CashierAccountabilitySessionModel.fromMap(byIdem.first),
            idempotentReplay: true,
          );
        }
      }

      final branchRows = await txn.query(
        'store_settings',
        where: 'key = ?',
        whereArgs: ['branch_name'],
        limit: 1,
      );
      final branchName = branchRows.isNotEmpty &&
              (branchRows.first['value'] ?? '').toString().trim().isNotEmpty
          ? branchRows.first['value'].toString().trim()
          : 'Cabang Utama';

      final normType = StorageContainerType.normalize(storageType);
      final normLabel = (storageLabel != null && storageLabel.trim().isNotEmpty)
          ? storageLabel.trim()
          : StorageContainerType.label(normType);

      final userRows = await txn.query(
        'users',
        columns: ['role'],
        where: 'id = ?',
        whereArgs: [cashierId],
        limit: 1,
      );
      final actorRole = userRows.isNotEmpty
          ? (userRows.first['role'] ?? AppRoles.cashier).toString()
          : AppRoles.cashier;

      final now = DateTime.now();
      final policy = await AttendanceShiftDao.getPolicyTxn(txn);
      final resolvedAttendanceId = attendanceId ??
          (await AttendanceShiftDao.findActiveOpenCheckInTxn(
            txn,
            cashierId,
            referenceTime: now,
            storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
          ))
              ?.id;
      final composedNote = (cleanIdem != null && cleanIdem.isNotEmpty)
          ? '${notes.trim()} [IDEM:$cleanIdem]'.trim()
          : notes.trim();
      final draft = CashierAccountabilitySessionModel(
        sessionCode: _generateCode('KAS'),
        cashierId: cashierId,
        cashierName: cashierName,
        terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : 'ADMIN',
        shiftId: shiftId,
        attendanceId: resolvedAttendanceId,
        cashRegisterId: cashRegisterId,
        branchName: branchName,
        storageType: normType,
        storageLabel: normLabel,
        openedAt: now,
        openingCash: openingCash,
        recognizedExpectedCash: openingCash,
        provisionalExpectedAfterUnverified: openingCash,
        notes: composedNote,
        updatedAt: now,
      );

      final insertedId = await txn.insert('cashier_accountability_sessions', draft.toMap());
      await recalculateSessionTotalsTxn(txn, insertedId);
      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: insertedId,
        eventType: 'buka_sesi_kasir',
        actorUserId: cashierId,
        actorName: cashierName,
        actorRole: actorRole,
        referenceType: 'accountability_session',
        referenceId: draft.sessionCode,
        amount: openingCash,
        afterValue:
            'storage=$normType($normLabel), opening=${openingCash.toInt()}, terminal=${draft.terminalId}',
        note:
            'Kasir $cashierName membuka sesi pertanggungjawaban ${draft.sessionCode} ($normLabel) dengan saldo awal Rp ${openingCash.toInt()}.',
      );

      final saved = (await txn.query(
        'cashier_accountability_sessions',
        where: 'id = ?',
        whereArgs: [insertedId],
        limit: 1,
      ))
          .first;
      return (
        session: CashierAccountabilitySessionModel.fromMap(saved),
        idempotentReplay: false,
      );
    });
  }

  /// Resolves or safely auto-creates a cashier's personal accountability session inside [txn]
  /// when a cashier works under an open store shift (e.g. SHARED_DRAWER) or passes [requestedSessionId].
  static Future<CashierAccountabilitySessionModel> resolveOrCreateActiveSessionTxn(
    Transaction txn, {
    required int cashierId,
    required String cashierName,
    String terminalId = 'ADMIN',
    int? shiftId,
    int? attendanceId,
    int? cashRegisterId,
    int? requestedSessionId,
  }) async {
    if (requestedSessionId != null) {
      final rows = await txn.query(
        'cashier_accountability_sessions',
        where: 'id = ?',
        whereArgs: [requestedSessionId],
        limit: 1,
      );
      if (rows.isEmpty) {
        throw StateError('Sesi pertanggungjawaban kas #$requestedSessionId tidak ditemukan.');
      }
      final sess = CashierAccountabilitySessionModel.fromMap(rows.first);
      if (sess.cashierId != cashierId) {
        throw StateError(
          'Sesi pertanggungjawaban #${sess.sessionCode} milik ${sess.cashierName}, bukan $cashierName.',
        );
      }
      if (!sess.isOpen) {
        throw StateError('Sesi pertanggungjawaban #${sess.sessionCode} sudah ditutup.');
      }
      return sess;
    }

    final existing = await getOpenSessionForCashierTxn(txn, cashierId);
    if (existing != null) {
      if (existing.attendanceId == null && attendanceId != null) {
        await txn.update(
          'cashier_accountability_sessions',
          {'attendance_id': attendanceId},
          where: 'id = ?',
          whereArgs: [existing.id],
        );
        return CashierAccountabilitySessionModel.fromMap({
          ...existing.toMap(),
          'id': existing.id,
          'attendance_id': attendanceId,
        });
      }
      return existing;
    }

    final branchRows = await txn.query(
      'store_settings',
      where: 'key = ?',
      whereArgs: ['branch_name'],
      limit: 1,
    );
    final branchName = branchRows.isNotEmpty &&
            (branchRows.first['value'] ?? '').toString().trim().isNotEmpty
        ? branchRows.first['value'].toString().trim()
        : 'Cabang Utama';

    final modeRows = await txn.query(
      'store_settings',
      where: 'key = ?',
      whereArgs: ['drawer_mode'],
      limit: 1,
    );
    final drawerMode = modeRows.isNotEmpty
        ? DrawerMode.normalize(modeRows.first['value']?.toString())
        : DrawerMode.sharedDrawer;

    double initialOpening = 0.0;
    String containerType = StorageContainerType.cashBox;
    String containerLabel = StorageContainerType.label(containerType);
    if (shiftId != null) {
      final sRows = await txn.query('shifts', where: 'id = ?', whereArgs: [shiftId], limit: 1);
      if (sRows.isNotEmpty) {
        final sCashierId = (sRows.first['cashier_id'] as num?)?.toInt();
        final sStarting = (sRows.first['starting_cash'] as num?)?.toDouble() ?? 0.0;
        if (sCashierId == cashierId) {
          initialOpening = sStarting;
        }
      }
      containerType = drawerMode == DrawerMode.sharedDrawer
          ? StorageContainerType.sharedStorage
          : StorageContainerType.physicalDrawer;
      containerLabel = StorageContainerType.label(containerType);
    }

    final now = DateTime.now();
    final policy = await AttendanceShiftDao.getPolicyTxn(txn);
    final resolvedAttendanceId = attendanceId ??
        (await AttendanceShiftDao.findActiveOpenCheckInTxn(
          txn,
          cashierId,
          referenceTime: now,
          storeUtcOffsetMinutes: policy.storeUtcOffsetMinutes,
        ))
            ?.id;
    final model = CashierAccountabilitySessionModel(
      sessionCode: _generateCode('KAS'),
      cashierId: cashierId,
      cashierName: cashierName,
      terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : 'ADMIN',
      shiftId: shiftId,
      attendanceId: resolvedAttendanceId,
      cashRegisterId: cashRegisterId,
      branchName: branchName,
      storageType: containerType,
      storageLabel: containerLabel,
      openedAt: now,
      openingCash: initialOpening,
      recognizedExpectedCash: initialOpening,
      provisionalExpectedAfterUnverified: initialOpening,
      updatedAt: now,
    );
    final newId = await txn.insert('cashier_accountability_sessions', model.toMap());
    await txn.insert('cashier_accountability_events', {
      'accountability_session_id': newId,
      'event_type': 'buka_sesi_kasir',
      'actor_user_id': cashierId,
      'actor_name': cashierName,
      'confirmer_user_id': null,
      'confirmer_name': '',
      'reference_type': 'accountability_session',
      'reference_id': model.sessionCode,
      'amount': initialOpening,
      'note': 'Sesi pertanggungjawaban digital dibuka untuk $cashierName ($containerLabel).',
      'created_at': now.toIso8601String(),
    });
    final row = (await txn.query(
      'cashier_accountability_sessions',
      where: 'id = ?',
      whereArgs: [newId],
      limit: 1,
    ))
        .first;
    return CashierAccountabilitySessionModel.fromMap(row);
  }

  /// Deterministically recalculates a cashier accountability session's figures inside [txn].
  /// Keeps closed historical sales frozen unless explicitly reviewing pending expenses or deposits.
  static Future<CashierAccountabilitySessionModel> recalculateSessionTotalsTxn(
    Transaction txn,
    int sessionId,
  ) async {
    final sRows = await txn.query(
      'cashier_accountability_sessions',
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );
    if (sRows.isEmpty) {
      throw StateError('Sesi pertanggungjawaban #$sessionId tidak ditemukan.');
    }
    final current = CashierAccountabilitySessionModel.fromMap(sRows.first);

    double cashSalesNet = current.cashSalesNet;
    double nonCashSalesTotal = current.nonCashSalesTotal;
    double otherCashIn = current.otherCashIn;
    double cashRefunds = current.cashRefunds;

    if (current.isOpen) {
      final salesAgg = await txn.rawQuery('''
        SELECT
          COALESCE(SUM(
            CASE
              WHEN payment_method = 'tunai' AND COALESCE(cash_amount, 0) = 0 AND COALESCE(payment_breakdown_json, '') = ''
                THEN MAX(0, grand_total - COALESCE(credit_used, 0))
              ELSE COALESCE(cash_amount, 0)
            END
          ), 0) AS cash_sales_net,
          COALESCE(SUM(
            COALESCE(qris_amount, 0) + COALESCE(transfer_amount, 0) + COALESCE(kasbon_amount, 0) + COALESCE(credit_used, 0) +
            CASE
              WHEN payment_method IN ('qris', 'transfer', 'kasbon') AND COALESCE(qris_amount, 0) = 0 AND COALESCE(transfer_amount, 0) = 0 AND COALESCE(kasbon_amount, 0) = 0 AND COALESCE(payment_breakdown_json, '') = ''
                THEN MAX(0, grand_total - COALESCE(credit_used, 0))
              ELSE 0
            END
          ), 0) AS non_cash_sales_total
        FROM transactions
        WHERE accountability_session_id = ? AND status != 'voided'
      ''', [sessionId]);
      cashSalesNet = (salesAgg.first['cash_sales_net'] as num?)?.toDouble() ?? 0.0;
      nonCashSalesTotal =
          (salesAgg.first['non_cash_sales_total'] as num?)?.toDouble() ?? 0.0;

      final inAgg = await txn.rawQuery('''
        SELECT COALESCE(SUM(amount), 0) AS other_in
        FROM cash_flows
        WHERE accountability_session_id = ?
          AND type = 'in'
          AND payment_method = 'tunai'
          AND COALESCE(approval_status, 'legacy_pre_v9') IN ('approved', 'legacy_pre_v9')
          AND is_internal_transfer = 0
          AND source_type NOT IN ('admin_cash_topup', 'retur_void', 'kasir_setoran_diterima', 'pelunasan_kekurangan_kasir')
      ''', [sessionId]);
      otherCashIn = (inAgg.first['other_in'] as num?)?.toDouble() ?? 0.0;

      final refAgg = await txn.rawQuery('''
        SELECT
          COALESCE(SUM(CASE WHEN type = 'out' AND source_type IN ('retur', 'void_reversal', 'retur_void') THEN amount ELSE 0 END), 0) AS ref_out,
          COALESCE(SUM(CASE WHEN type = 'in' AND source_type = 'retur_void' THEN amount ELSE 0 END), 0) AS ref_in_rev
        FROM cash_flows
        WHERE accountability_session_id = ?
          AND payment_method = 'tunai'
          AND COALESCE(approval_status, 'legacy_pre_v9') IN ('approved', 'legacy_pre_v9')
      ''', [sessionId]);
      final refOut = (refAgg.first['ref_out'] as num?)?.toDouble() ?? 0.0;
      final refInRev = (refAgg.first['ref_in_rev'] as num?)?.toDouble() ?? 0.0;
      cashRefunds = (refOut - refInRev).clamp(0.0, double.infinity);
    }

    // Always evaluate admin topups, approved/unverified cash expenses, and deposits cleanly
    final topupAgg = await txn.rawQuery('''
      SELECT COALESCE(SUM(amount), 0) AS topup_in
      FROM cash_flows
      WHERE accountability_session_id = ?
        AND type = 'in'
        AND payment_method = 'tunai'
        AND approval_status = 'approved'
        AND source_type = 'admin_cash_topup'
    ''', [sessionId]);
    final adminCashTopup =
        (topupAgg.first['topup_in'] as num?)?.toDouble() ?? 0.0;

    final expAgg = await txn.rawQuery('''
      SELECT
        COALESCE(SUM(CASE WHEN COALESCE(approval_status, 'legacy_pre_v9') IN ('approved', 'legacy_pre_v9') THEN amount ELSE 0 END), 0) AS approved_out,
        COALESCE(SUM(CASE WHEN approval_status = 'pending_admin' THEN amount ELSE 0 END), 0) AS unverified_out
      FROM cash_flows
      WHERE accountability_session_id = ?
        AND type = 'out'
        AND payment_method = 'tunai'
        AND is_internal_transfer = 0
        AND source_type NOT IN ('retur', 'void_reversal', 'retur_void')
    ''', [sessionId]);
    final approvedExpenses =
        (expAgg.first['approved_out'] as num?)?.toDouble() ?? 0.0;
    final unverifiedExpenses =
        (expAgg.first['unverified_out'] as num?)?.toDouble() ?? 0.0;

    final depAgg = await txn.rawQuery('''
      SELECT
        COALESCE(SUM(CASE WHEN verification_status != 'rejected' THEN reported_amount ELSE 0 END), 0) AS rep_sum,
        COALESCE(SUM(CASE WHEN verification_status = 'confirmed' THEN COALESCE(verified_amount, 0) ELSE 0 END), 0) AS ver_sum,
        COALESCE(SUM(CASE WHEN verification_status = 'pending_admin' THEN 1 ELSE 0 END), 0) AS pending_cnt,
        COALESCE(SUM(CASE WHEN verification_status = 'needs_review' THEN 1 ELSE 0 END), 0) AS review_cnt
      FROM cashier_deposits
      WHERE accountability_session_id = ?
    ''', [sessionId]);
    final reportedDeposit =
        (depAgg.first['rep_sum'] as num?)?.toDouble() ?? 0.0;
    final verifiedDeposit =
        (depAgg.first['ver_sum'] as num?)?.toDouble() ?? 0.0;
    final pendingDepCount =
        (depAgg.first['pending_cnt'] as num?)?.toInt() ?? 0;
    final reviewDepCount =
        (depAgg.first['review_cnt'] as num?)?.toInt() ?? 0;

    final recognizedExpected = current.openingCash +
        cashSalesNet +
        otherCashIn +
        adminCashTopup -
        cashRefunds -
        approvedExpenses;
    final provisionalExpected = recognizedExpected - unverifiedExpenses;

    // Derive Discrepancy & Settlement statuses strictly from discrepancy cases
    final caseRows = await txn.query(
      'cashier_discrepancy_cases',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'id DESC',
    );
    final cases = caseRows.map((e) => CashierDiscrepancyCaseModel.fromMap(e)).toList();

    String discrepancyStatus = DiscrepancyStatus.none;
    String settlementStatus = SettlementStatus.unsettled;
    if (cases.isNotEmpty) {
      final hasUnderReview = cases.any(
        (c) => c.discrepancyStatus == DiscrepancyStatus.underInvestigation,
      );
      final hasShortage = cases.any(
        (c) => c.discrepancyStatus == DiscrepancyStatus.shortage,
      );
      final hasSurplus = cases.any(
        (c) => c.discrepancyStatus == DiscrepancyStatus.surplus,
      );
      if (hasUnderReview) {
        discrepancyStatus = DiscrepancyStatus.underInvestigation;
      } else if (hasShortage) {
        discrepancyStatus = DiscrepancyStatus.shortage;
      } else if (hasSurplus) {
        discrepancyStatus = DiscrepancyStatus.surplus;
      } else {
        discrepancyStatus = DiscrepancyStatus.none;
      }

      if (cases.every((c) => c.settlementStatus == SettlementStatus.adjustedByAdmin)) {
        settlementStatus = SettlementStatus.adjustedByAdmin;
      } else if (cases.every((c) =>
          c.settlementStatus == SettlementStatus.settled ||
          c.settlementStatus == SettlementStatus.adjustedByAdmin)) {
        settlementStatus = SettlementStatus.settled;
      } else if (cases.any((c) =>
          c.settlementStatus == SettlementStatus.partialPaid ||
          c.paidAmount > 0.01)) {
        settlementStatus = SettlementStatus.partialPaid;
      } else {
        settlementStatus = SettlementStatus.unsettled;
      }
    }

    String depositStatus;
    if (reviewDepCount > 0) {
      depositStatus = DepositStatus.needsReview;
    } else if (pendingDepCount > 0) {
      depositStatus = DepositStatus.pendingAdmin;
    } else if (verifiedDeposit <= 0.01 && recognizedExpected > 0.01) {
      depositStatus = DepositStatus.unsubmitted;
    } else if (verifiedDeposit + 0.01 < recognizedExpected &&
        discrepancyStatus != DiscrepancyStatus.none) {
      depositStatus = DepositStatus.needsReview;
    } else if (verifiedDeposit + 0.01 < recognizedExpected) {
      depositStatus = DepositStatus.partial;
    } else if (!current.isOpen || verifiedDeposit > 0.01 || recognizedExpected <= 0.01) {
      depositStatus = current.isOpen ? DepositStatus.partial : DepositStatus.accepted;
    } else {
      depositStatus = DepositStatus.unsubmitted;
    }

    if (cases.isEmpty) {
      settlementStatus = depositStatus == DepositStatus.accepted
          ? SettlementStatus.settled
          : SettlementStatus.unsettled;
    }

    double recognizedDiff = current.recognizedDifference;
    if (!current.isOpen) {
      if (verifiedDeposit > 0.01 || (depositStatus == DepositStatus.accepted && pendingDepCount == 0)) {
        recognizedDiff = verifiedDeposit - recognizedExpected;
      } else if (current.cashierCountedCash != null) {
        recognizedDiff = current.cashierCountedCash! - recognizedExpected;
      }
    }

    final nowIso = DateTime.now().toIso8601String();
    await txn.update(
      'cashier_accountability_sessions',
      {
        'cash_sales_net': cashSalesNet,
        'other_cash_in': otherCashIn,
        'admin_cash_topup': adminCashTopup,
        'non_cash_sales_total': nonCashSalesTotal,
        'cash_refunds': cashRefunds,
        'approved_cash_expenses': approvedExpenses,
        'unverified_cash_expenses': unverifiedExpenses,
        'recognized_expected_cash': recognizedExpected,
        'provisional_expected_after_unverified': provisionalExpected,
        'cashier_reported_deposit': reportedDeposit,
        'admin_verified_deposit': verifiedDeposit,
        'recognized_difference': recognizedDiff,
        'deposit_status': depositStatus,
        'discrepancy_status': discrepancyStatus,
        'settlement_status': settlementStatus,
        'updated_at': nowIso,
      },
      where: 'id = ?',
      whereArgs: [sessionId],
    );

    final refreshed = (await txn.query(
      'cashier_accountability_sessions',
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    ))
        .first;
    return CashierAccountabilitySessionModel.fromMap(refreshed);
  }

  // ==================== EVIDENCE PHOTOS (IDEMPOTENT + SHA-256) ====================

  Future<EvidencePhotoModel> registerEvidencePhoto({
    required EvidencePhotoModel photo,
  }) async {
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final cleanIdem = photo.idempotencyKey?.trim();
      if (cleanIdem != null && cleanIdem.isNotEmpty) {
        final byIdem = await txn.query(
          'evidence_photos',
          where: 'idempotency_key = ?',
          whereArgs: [cleanIdem],
          limit: 1,
        );
        if (byIdem.isNotEmpty) {
          return EvidencePhotoModel.fromMap(byIdem.first);
        }
      }
      final byUuid = await txn.query(
        'evidence_photos',
        where: 'photo_uuid = ?',
        whereArgs: [photo.photoUuid],
        limit: 1,
      );
      if (byUuid.isNotEmpty) {
        return EvidencePhotoModel.fromMap(byUuid.first);
      }

      final id = await txn.insert('evidence_photos', photo.toMap());
      await txn.insert('audit_logs', {
        'timestamp': DateTime.now().toIso8601String(),
        'user_id': photo.uploadedById,
        'user_name': photo.uploadedByName,
        'user_role': photo.sourceOrigin == 'admin' ? AppRoles.admin : AppRoles.cashier,
        'action_type': 'unggah_foto_bukti',
        'module': 'Kasir & Setoran',
        'object_id': photo.photoUuid,
        'before_value': '',
        'after_value':
            'sha256=${photo.sha256Hex}, type=${photo.linkedType}, bytes=${photo.sizeBytes}',
        'details':
            'Foto bukti (${EvidenceLinkType.label(photo.linkedType)}) diunggah oleh ${photo.uploadedByName} [SHA-256: ${photo.sha256Hex.substring(0, 12)}...].',
      });
      final inserted = (await txn.query(
        'evidence_photos',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      ))
          .first;
      return EvidencePhotoModel.fromMap(inserted);
    });
  }

  Future<void> _linkEvidencePhotoTxn(
    Transaction txn, {
    required String photoUuid,
    required String linkedType,
    required String linkedId,
    int? accountabilitySessionId,
  }) async {
    if (photoUuid.trim().isEmpty) return;
    await txn.update(
      'evidence_photos',
      {
        'linked_type': linkedType,
        'linked_id': linkedId,
        'accountability_session_id': ?accountabilitySessionId,
      },
      where: 'photo_uuid = ?',
      whereArgs: [photoUuid.trim()],
    );
  }

  Future<EvidencePhotoModel?> getEvidenceByUuid(String photoUuid) async {
    if (photoUuid.trim().isEmpty) return null;
    final db = await _dbHelper.database;
    final rows = await db.query(
      'evidence_photos',
      where: 'photo_uuid = ?',
      whereArgs: [photoUuid.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return EvidencePhotoModel.fromMap(rows.first);
  }

  Future<List<EvidencePhotoModel>> listEvidencePhotos({
    String? linkedType,
    int limit = 150,
  }) async {
    final db = await _dbHelper.database;
    final rows = linkedType != null && linkedType.isNotEmpty
        ? await db.query(
            'evidence_photos',
            where: 'linked_type = ?',
            whereArgs: [linkedType],
            orderBy: 'created_at DESC, id DESC',
            limit: limit,
          )
        : await db.query(
            'evidence_photos',
            orderBy: 'created_at DESC, id DESC',
            limit: limit,
          );
    return rows.map((e) => EvidencePhotoModel.fromMap(e)).toList();
  }

  // ==================== EXPENSES & ADMIN TOPUP (DUAL-TRACK) ====================

  /// Records a cash expense either from Staff (strictly forced to `pending_admin`)
  /// or directly by Admin (`approved`). Idempotent via [idempotencyKey].
  Future<({CashFlowModel flow, bool idempotentReplay})> submitCashExpense({
    required int cashierId,
    required String cashierName,
    required String category,
    required double amount,
    required String note,
    String terminalId = 'ADMIN',
    int? accountabilitySessionId,
    bool submittedByAdmin = false,
    UserModel? adminActor,
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
    if (amount <= 0) {
      throw StateError('Nominal pengeluaran harus lebih dari Rp 0.');
    }
    if (submittedByAdmin && adminActor != null) {
      _requireAdminOrOwner(adminActor, 'menyetujui pengeluaran kas langsung');
    }

    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final cleanIdem = idempotencyKey.trim();
      if (cleanIdem.isNotEmpty) {
        final existing = await txn.query(
          'cash_flows',
          where: 'idempotency_key = ?',
          whereArgs: [cleanIdem],
          limit: 1,
        );
        if (existing.isNotEmpty) {
          return (flow: CashFlowModel.fromMap(existing.first), idempotentReplay: true);
        }
      }

      final session = await resolveOrCreateActiveSessionTxn(
        txn,
        cashierId: cashierId,
        cashierName: cashierName,
        terminalId: terminalId,
        requestedSessionId: accountabilitySessionId,
      );

      String resolvedPhotoPath = '';
      String resolvedPhotoHash = '';
      if (evidencePhotoUuid.trim().isNotEmpty) {
        final evRows = await txn.query(
          'evidence_photos',
          where: 'photo_uuid = ?',
          whereArgs: [evidencePhotoUuid.trim()],
          limit: 1,
        );
        if (evRows.isNotEmpty) {
          resolvedPhotoPath = (evRows.first['file_path'] ?? '').toString();
          resolvedPhotoHash = (evRows.first['sha256_hex'] ?? '').toString();
        }
      }

      final now = DateTime.now();
      final status = submittedByAdmin
          ? CashFlowApprovalStatus.approved
          : CashFlowApprovalStatus.pendingAdmin;

      final model = CashFlowModel(
        shiftId: session.shiftId,
        cashierId: cashierId,
        accountabilitySessionId: session.id,
        terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : session.terminalId,
        cashRegisterId: session.cashRegisterId ?? 1,
        type: 'out',
        category: category.trim().isEmpty ? 'Operasional Toko' : category.trim(),
        amount: amount,
        paymentMethod: 'tunai',
        accountName: session.storageLabel,
        sourceType: submittedByAdmin ? 'manual' : 'staff_expense',
        sourceId: session.sessionCode,
        isInternalTransfer: false,
        approvalStatus: status,
        approvedBy: submittedByAdmin ? adminActor?.id : null,
        approvedByName: submittedByAdmin ? (adminActor?.name ?? 'Admin') : '',
        approvedAt: submittedByAdmin ? now : null,
        evidencePhotoUuid: evidencePhotoUuid.trim(),
        evidencePhotoPath: resolvedPhotoPath,
        evidenceHash: resolvedPhotoHash,
        idempotencyKey: cleanIdem.isNotEmpty ? cleanIdem : null,
        note: note.trim(),
        date: now,
        cashierName: cashierName,
      );

      final cfId = await txn.insert('cash_flows', model.toMap());
      if (evidencePhotoUuid.trim().isNotEmpty) {
        await _linkEvidencePhotoTxn(
          txn,
          photoUuid: evidencePhotoUuid,
          linkedType: EvidenceLinkType.expense,
          linkedId: 'CF-$cfId',
          accountabilitySessionId: session.id,
        );
      }
      if (submittedByAdmin && session.shiftId != null) {
        await txn.rawUpdate(
          'UPDATE shifts SET total_cash_out = total_cash_out + ? WHERE id = ?',
          [amount, session.shiftId],
        );
      }

      await recalculateSessionTotalsTxn(txn, session.id!);
      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: session.id!,
        eventType: submittedByAdmin ? 'setujui_pengeluaran_kas' : 'pengajuan_pengeluaran_staff',
        actorUserId: submittedByAdmin ? (adminActor?.id ?? cashierId) : cashierId,
        actorName: submittedByAdmin ? (adminActor?.name ?? 'Admin') : cashierName,
        actorRole: submittedByAdmin ? (adminActor?.role ?? AppRoles.admin) : AppRoles.cashier,
        referenceType: 'cash_flow',
        referenceId: 'CF-$cfId',
        amount: amount,
        afterValue: 'status=$status, category=${model.category}, amount=${amount.toInt()}',
        note: submittedByAdmin
            ? 'Pengeluaran tunai langsung disetujui untuk $cashierName: ${model.category} Rp ${amount.toInt()} (${note.trim()})'
            : 'Pengeluaran fisik dicatat (belum diverifikasi Admin) oleh $cashierName: ${model.category} Rp ${amount.toInt()} (${note.trim()})',
      );

      final inserted = (await txn.query('cash_flows', where: 'id = ?', whereArgs: [cfId], limit: 1)).first;
      return (flow: CashFlowModel.fromMap(inserted), idempotentReplay: false);
    });
  }

  /// Admin approves or rejects a Staff unverified cash expense.
  /// Approving shifts it from `unverified_cash_expenses` to `approved_cash_expenses`
  /// and automatically re-evaluates pending discrepancy investigations on the session.
  Future<CashFlowModel> reviewPendingExpenseByAdmin({
    required int cashFlowId,
    required bool approve,
    required UserModel admin,
    String note = '',
  }) async {
    _requireAdminOrOwner(admin, 'memverifikasi pengeluaran kas Staff');
    if (!approve && note.trim().isEmpty) {
      throw StateError('Alasan penolakan pengeluaran wajib diisi.');
    }

    final db = await _dbHelper.database;
    return db.transaction(
      (txn) => _reviewPendingExpenseTxn(
        txn,
        cashFlowId: cashFlowId,
        approve: approve,
        admin: admin,
        note: note,
      ),
    );
  }

  Future<CashFlowModel> _reviewPendingExpenseTxn(
    Transaction txn, {
    required int cashFlowId,
    required bool approve,
    required UserModel admin,
    String note = '',
  }) async {
      final rows = await txn.query('cash_flows', where: 'id = ?', whereArgs: [cashFlowId], limit: 1);
      if (rows.isEmpty) throw StateError('Data pengeluaran kas #$cashFlowId tidak ditemukan.');
      final cf = CashFlowModel.fromMap(rows.first);

      final targetStatus = approve ? CashFlowApprovalStatus.approved : CashFlowApprovalStatus.rejected;
      if (cf.approvalStatus == targetStatus) {
        return cf; // Idempotent replay
      }
      if (!cf.isPendingAdmin) {
        throw StateError('Pengeluaran #$cashFlowId sudah diproses (${CashFlowApprovalStatus.label(cf.approvalStatus)}).');
      }

      final nowIso = DateTime.now().toIso8601String();
      await txn.update(
        'cash_flows',
        {
          'approval_status': targetStatus,
          'approved_by': admin.id,
          'approved_by_name': admin.name,
          'approved_at': nowIso,
          if (!approve) 'rejection_reason': note.trim(),
        },
        where: 'id = ?',
        whereArgs: [cashFlowId],
      );

      if (approve && cf.shiftId != null) {
        final sRows = await txn.query('shifts', columns: ['status'], where: 'id = ?', whereArgs: [cf.shiftId], limit: 1);
        if (sRows.isNotEmpty && sRows.first['status'] == 'open') {
          await txn.rawUpdate(
            'UPDATE shifts SET total_cash_out = total_cash_out + ? WHERE id = ?',
            [cf.amount, cf.shiftId],
          );
        }
      }

      if (cf.accountabilitySessionId != null) {
        final updatedSess = await recalculateSessionTotalsTxn(txn, cf.accountabilitySessionId!);
        if (approve && !updatedSess.isOpen) {
          await _reconcileInvestigationAfterApprovedExpenseTxn(txn, updatedSess, admin, cf);
          await recalculateSessionTotalsTxn(txn, cf.accountabilitySessionId!);
        }
        await _insertEventAndAuditTxn(
          txn,
          accountabilitySessionId: cf.accountabilitySessionId!,
          eventType: approve ? 'setujui_pengeluaran_kas' : 'tolak_pengeluaran_kas',
          actorUserId: admin.id ?? 0,
          actorName: admin.name,
          actorRole: admin.role,
          confirmerUserId: admin.id,
          confirmerName: admin.name,
          referenceType: 'cash_flow',
          referenceId: 'CF-$cashFlowId',
          amount: cf.amount,
          beforeValue: 'status=pending_admin',
          afterValue: 'status=$targetStatus',
          note: approve
              ? 'Admin ${admin.name} menyetujui pengeluaran ${cf.category} Rp ${cf.amount.toInt()} milik ${cf.cashierName}.'
              : 'Admin ${admin.name} menolak pengeluaran ${cf.category} Rp ${cf.amount.toInt()}: ${note.trim()}',
        );
      }

      final refreshed = (await txn.query('cash_flows', where: 'id = ?', whereArgs: [cashFlowId], limit: 1)).first;
      return CashFlowModel.fromMap(refreshed);
  }

  Future<void> _reconcileInvestigationAfterApprovedExpenseTxn(
    Transaction txn,
    CashierAccountabilitySessionModel session,
    UserModel admin,
    CashFlowModel approvedExpense,
  ) async {
    final openCases = await txn.query(
      'cashier_discrepancy_cases',
      where: 'accountability_session_id = ? AND liability_decision = ?',
      whereArgs: [session.id, LiabilityDecision.pendingReview],
    );
    if (openCases.isEmpty) return;
    final currentDiff = (session.adminVerifiedDeposit > 0 || session.depositStatus == DepositStatus.accepted)
        ? session.adminVerifiedDeposit - session.recognizedExpectedCash
        : (session.cashierCountedCash ?? session.recognizedExpectedCash) - session.recognizedExpectedCash;
    if (currentDiff.abs() <= 0.01) {
      final nowIso = DateTime.now().toIso8601String();
      for (final r in openCases) {
        final dc = CashierDiscrepancyCaseModel.fromMap(r);
        await txn.update(
          'cashier_discrepancy_cases',
          {
            'discrepancy_status': DiscrepancyStatus.none,
            'settlement_status': SettlementStatus.adjustedByAdmin,
            'liability_decision': LiabilityDecision.dismissedSystemCause,
            'liability_confirmed': 0,
            'recognized_liability_amount': 0.0,
            'adjusted_amount': dc.initialDiscrepancyAmount,
            'remaining_obligation': 0.0,
            'investigation_category': DiscrepancyCauseCategory.unrecordedExpense,
            'investigation_note':
                'Tertutup otomatis setelah pengeluaran CF-${approvedExpense.id} (Rp ${approvedExpense.amount.toInt()}) disetujui Admin.',
            'adjustment_reason': 'Pengeluaran kas operasional disetujui Admin',
            'adjusted_by': admin.id,
            'adjusted_by_name': admin.name,
            'adjusted_at': nowIso,
            'updated_at': nowIso,
          },
          where: 'id = ?',
          whereArgs: [dc.id],
        );
      }
    }
  }

  /// Records Admin cash injection / topup into a cashier's accountability session.
  Future<CashFlowModel> addAdminCashTopup({
    required int accountabilitySessionId,
    required double amount,
    required UserModel admin,
    String note = '',
    String idempotencyKey = '',
  }) async {
    _requireAdminOrOwner(admin, 'menambahkan modal tunai kasir');
    if (amount <= 0) throw StateError('Nominal tambahan kas harus > Rp 0.');
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final cleanIdem = idempotencyKey.trim();
      if (cleanIdem.isNotEmpty) {
        final existing = await txn.query('cash_flows', where: 'idempotency_key = ?', whereArgs: [cleanIdem], limit: 1);
        if (existing.isNotEmpty) return CashFlowModel.fromMap(existing.first);
      }
      final sRows = await txn.query(
        'cashier_accountability_sessions',
        where: 'id = ?',
        whereArgs: [accountabilitySessionId],
        limit: 1,
      );
      if (sRows.isEmpty) throw StateError('Sesi kasir tidak ditemukan.');
      final sess = CashierAccountabilitySessionModel.fromMap(sRows.first);
      if (!sess.isOpen) throw StateError('Tidak dapat menambah modal ke sesi kasir yang sudah ditutup.');

      final now = DateTime.now();
      final model = CashFlowModel(
        shiftId: sess.shiftId,
        cashierId: sess.cashierId,
        accountabilitySessionId: sess.id,
        terminalId: sess.terminalId,
        cashRegisterId: sess.cashRegisterId ?? 1,
        type: 'in',
        category: 'Tambahan Kas Admin',
        amount: amount,
        paymentMethod: 'tunai',
        accountName: sess.storageLabel,
        sourceType: 'admin_cash_topup',
        sourceId: sess.sessionCode,
        isInternalTransfer: false,
        approvalStatus: CashFlowApprovalStatus.approved,
        approvedBy: admin.id,
        approvedByName: admin.name,
        approvedAt: now,
        idempotencyKey: cleanIdem.isNotEmpty ? cleanIdem : null,
        note: note.trim().isNotEmpty ? note.trim() : 'Tambahan kas dari ${admin.name}',
        date: now,
        cashierName: sess.cashierName,
      );
      final id = await txn.insert('cash_flows', model.toMap());
      if (sess.shiftId != null) {
        await txn.rawUpdate('UPDATE shifts SET total_cash_in = total_cash_in + ? WHERE id = ?', [amount, sess.shiftId]);
      }
      await recalculateSessionTotalsTxn(txn, sess.id!);
      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: sess.id!,
        eventType: 'tambah_kas_admin',
        actorUserId: admin.id ?? 0,
        actorName: admin.name,
        actorRole: admin.role,
        confirmerUserId: admin.id,
        confirmerName: admin.name,
        referenceType: 'cash_flow',
        referenceId: 'CF-$id',
        amount: amount,
        afterValue: 'topup=${amount.toInt()}',
        note: 'Admin ${admin.name} menambahkan uang tunai Rp ${amount.toInt()} ke sesi ${sess.cashierName}.',
      );
      final inserted = (await txn.query('cash_flows', where: 'id = ?', whereArgs: [id], limit: 1)).first;
      return CashFlowModel.fromMap(inserted);
    });
  }

  // ==================== DEPOSITS & CLOSING ====================

  /// Reports a staged or follow-up deposit from cashier to Admin (`pending_admin`).
  /// Staff cannot self-confirm receipt (`verifiedAmount` remains null).
  Future<({CashierDepositModel deposit, CashierAccountabilitySessionModel session, bool idempotentReplay})>
      reportDeposit({
    required int accountabilitySessionId,
    required int cashierId,
    required String cashierName,
    required double reportedAmount,
    String terminalId = 'ADMIN',
    String depositStage = 'partial_mid_shift',
    String storageLocation = '',
    String custodyHolderName = '',
    String cashierNote = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
    if (reportedAmount <= 0) {
      throw StateError('Nominal setoran harus lebih dari Rp 0.');
    }
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final cleanIdem = idempotencyKey.trim();
      if (cleanIdem.isNotEmpty) {
        final dup = await txn.query(
          'cashier_deposits',
          where: 'idempotency_key = ?',
          whereArgs: [cleanIdem],
          limit: 1,
        );
        if (dup.isNotEmpty) {
          final existingDep = CashierDepositModel.fromMap(dup.first);
          final sess = await recalculateSessionTotalsTxn(txn, existingDep.accountabilitySessionId);
          return (deposit: existingDep, session: sess, idempotentReplay: true);
        }
      }

      final sRows = await txn.query(
        'cashier_accountability_sessions',
        where: 'id = ?',
        whereArgs: [accountabilitySessionId],
        limit: 1,
      );
      if (sRows.isEmpty) throw StateError('Sesi pertanggungjawaban tidak ditemukan.');
      final sess = CashierAccountabilitySessionModel.fromMap(sRows.first);
      if (sess.cashierId != cashierId) {
        throw StateError('Tidak dapat melaporkan setoran atas nama kasir lain.');
      }

      String resolvedPath = '';
      String resolvedHash = '';
      if (evidencePhotoUuid.trim().isNotEmpty) {
        final evRows = await txn.query(
          'evidence_photos',
          where: 'photo_uuid = ?',
          whereArgs: [evidencePhotoUuid.trim()],
          limit: 1,
        );
        if (evRows.isNotEmpty) {
          resolvedPath = (evRows.first['file_path'] ?? '').toString();
          resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
        }
      }

      final now = DateTime.now();
      final dep = CashierDepositModel(
        depositCode: _generateCode('STR'),
        accountabilitySessionId: accountabilitySessionId,
        cashierId: cashierId,
        cashierName: cashierName,
        shiftId: sess.shiftId,
        terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : sess.terminalId,
        depositStage: depositStage,
        reportedAmount: reportedAmount,
        reportedAt: now,
        storageLocation: storageLocation.trim().isNotEmpty ? storageLocation.trim() : sess.storageLabel,
        custodyHolderName: custodyHolderName.trim(),
        cashierNote: cashierNote.trim(),
        evidencePhotoUuid: evidencePhotoUuid.trim(),
        evidencePhotoPath: resolvedPath,
        evidenceHash: resolvedHash,
        verificationStatus: 'pending_admin',
        idempotencyKey: cleanIdem.isNotEmpty ? cleanIdem : null,
        createdAt: now,
      );

      final depId = await txn.insert('cashier_deposits', dep.toMap());
      if (evidencePhotoUuid.trim().isNotEmpty) {
        await _linkEvidencePhotoTxn(
          txn,
          photoUuid: evidencePhotoUuid,
          linkedType: EvidenceLinkType.deposit,
          linkedId: dep.depositCode,
          accountabilitySessionId: accountabilitySessionId,
        );
      }
      final updatedSess = await recalculateSessionTotalsTxn(txn, accountabilitySessionId);

      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: accountabilitySessionId,
        eventType: 'setoran_kasir_lapor',
        actorUserId: cashierId,
        actorName: cashierName,
        referenceType: 'deposit',
        referenceId: dep.depositCode,
        amount: reportedAmount,
        afterValue:
            'reported=${reportedAmount.toInt()}, stage=$depositStage, location=${dep.storageLocation}',
        note:
            '$cashierName melaporkan setoran ${dep.depositCode} sebesar Rp ${reportedAmount.toInt()} (${dep.storageLocation}). Menunggu konfirmasi Admin.',
      );

      final inserted = (await txn.query('cashier_deposits', where: 'id = ?', whereArgs: [depId], limit: 1)).first;
      return (
        deposit: CashierDepositModel.fromMap(inserted),
        session: updatedSess,
        idempotentReplay: false,
      );
    });
  }

  /// Closes a cashier's personal accountability session independently (even if deposit is still
  /// unconfirmed by Admin or has discrepancies). NEVER blocks other cashiers.
  Future<({CashierAccountabilitySessionModel session, CashierDepositModel? closingDeposit, bool idempotentReplay, bool sharedShiftKeptOpen})>
      closeSession({
    required int accountabilitySessionId,
    required int actorUserId,
    required String actorName,
    required double countedCash,
    double? reportedDepositAmount,
    String terminalId = 'ADMIN',
    String storageLocation = '',
    String note = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
    if (countedCash < 0) throw StateError('Nominal hitung uang fisik tidak boleh negatif.');
    if (reportedDepositAmount != null && reportedDepositAmount < 0) {
      throw StateError('Nominal setoran tidak boleh negatif.');
    }

    final db = await _dbHelper.database;
    return db.transaction(
      (txn) => _closeSessionTxn(
        txn,
        accountabilitySessionId: accountabilitySessionId,
        actorUserId: actorUserId,
        actorName: actorName,
        countedCash: countedCash,
        reportedDepositAmount: reportedDepositAmount,
        terminalId: terminalId,
        storageLocation: storageLocation,
        note: note,
        evidencePhotoUuid: evidencePhotoUuid,
        idempotencyKey: idempotencyKey,
      ),
    );
  }

  Future<({CashierAccountabilitySessionModel session, CashierDepositModel? closingDeposit, bool idempotentReplay, bool sharedShiftKeptOpen})>
      _closeSessionTxn(
    Transaction txn, {
    required int accountabilitySessionId,
    required int actorUserId,
    required String actorName,
    required double countedCash,
    double? reportedDepositAmount,
    String terminalId = 'ADMIN',
    String storageLocation = '',
    String note = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
      final cleanIdem = idempotencyKey.trim();
      if (cleanIdem.isNotEmpty) {
        final dup = await txn.query(
          'cashier_accountability_sessions',
          where: 'close_idempotency_key = ?',
          whereArgs: [cleanIdem],
          limit: 1,
        );
        if (dup.isNotEmpty) {
          final existingSess = CashierAccountabilitySessionModel.fromMap(dup.first);
          final depRows = await txn.query(
            'cashier_deposits',
            where: 'idempotency_key = ?',
            whereArgs: ['CLOSEDEP:$cleanIdem'],
            limit: 1,
          );
          return (
            session: existingSess,
            closingDeposit:
                depRows.isNotEmpty ? CashierDepositModel.fromMap(depRows.first) : null,
            idempotentReplay: true,
            sharedShiftKeptOpen: false,
          );
        }
      }

      final preSess = await recalculateSessionTotalsTxn(txn, accountabilitySessionId);
      final userRows = await txn.query('users', columns: ['role'], where: 'id = ?', whereArgs: [actorUserId], limit: 1);
      final actorRole = userRows.isNotEmpty ? (userRows.first['role'] ?? AppRoles.cashier).toString() : AppRoles.cashier;
      final isAdminOrOwner = actorRole == AppRoles.owner || actorRole == AppRoles.admin;
      if (preSess.cashierId != actorUserId && !isAdminOrOwner) {
        throw StateError('Kasir tidak berwenang menutup sesi milik kasir lain.');
      }
      if (!preSess.isOpen) {
        throw StateError('Sesi ${preSess.sessionCode} sudah ditutup sebelumnya.');
      }

      final nowIso = DateTime.now().toIso8601String();
      await txn.update(
        'cashier_accountability_sessions',
        {
          'session_state': 'closed',
          'closed_at': nowIso,
          'cashier_counted_cash': countedCash,
          if (cleanIdem.isNotEmpty) 'close_idempotency_key': cleanIdem,
          if (note.trim().isNotEmpty) 'notes': '${preSess.notes} ${note.trim()}'.trim(),
        },
        where: 'id = ?',
        whereArgs: [accountabilitySessionId],
      );

      CashierDepositModel? closingDep;
      final depAmt = reportedDepositAmount ?? 0.0;
      if (depAmt > 0.0) {
        String resolvedPath = '';
        String resolvedHash = '';
        if (evidencePhotoUuid.trim().isNotEmpty) {
          final evRows = await txn.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [evidencePhotoUuid.trim()], limit: 1);
          if (evRows.isNotEmpty) {
            resolvedPath = (evRows.first['file_path'] ?? '').toString();
            resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
          }
        }
        final depModel = CashierDepositModel(
          depositCode: _generateCode('STR'),
          accountabilitySessionId: accountabilitySessionId,
          cashierId: preSess.cashierId,
          cashierName: preSess.cashierName,
          shiftId: preSess.shiftId,
          terminalId: terminalId.trim().isNotEmpty ? terminalId.trim() : preSess.terminalId,
          depositStage: 'closing',
          reportedAmount: depAmt,
          reportedAt: DateTime.parse(nowIso),
          storageLocation: storageLocation.trim().isNotEmpty ? storageLocation.trim() : preSess.storageLabel,
          cashierNote: note.trim(),
          evidencePhotoUuid: evidencePhotoUuid.trim(),
          evidencePhotoPath: resolvedPath,
          evidenceHash: resolvedHash,
          verificationStatus: 'pending_admin',
          idempotencyKey: cleanIdem.isNotEmpty ? 'CLOSEDEP:$cleanIdem' : null,
          createdAt: DateTime.parse(nowIso),
        );
        final depId = await txn.insert('cashier_deposits', depModel.toMap());
        if (evidencePhotoUuid.trim().isNotEmpty) {
          await _linkEvidencePhotoTxn(
            txn,
            photoUuid: evidencePhotoUuid,
            linkedType: EvidenceLinkType.deposit,
            linkedId: depModel.depositCode,
            accountabilitySessionId: accountabilitySessionId,
          );
        }
        final insertedDep = (await txn.query('cashier_deposits', where: 'id = ?', whereArgs: [depId], limit: 1)).first;
        closingDep = CashierDepositModel.fromMap(insertedDep);
      }

      // Evaluate cashier physical count vs recognized expected remaining cash.
      // Note: discrepancy is created strictly in `pending_review` (`under_investigation`),
      // NEVER automatically turned into personal cashier debt!
      final remainingExpected = preSess.remainingRecognizedToDeposit;
      final countDiff = countedCash - remainingExpected;
      if (countDiff.abs() > 0.01) {
        await _ensureInvestigationCaseTxn(
          txn,
          session: preSess,
          signedDiscrepancy: countDiff,
          note: note.trim().isNotEmpty
              ? 'Selisih hitung fisik saat tutup sesi: ${note.trim()}'
              : 'Selisih hitung fisik saat tutup sesi kasir',
          evidencePhotoUuid: evidencePhotoUuid.trim(),
        );
      }

      // Close associated legacy register shift ONLY if NO other cashier still has an open accountability session on it!
      bool sharedShiftKeptOpen = false;
      if (preSess.shiftId != null) {
        final otherOpenOnShift = await txn.query(
          'cashier_accountability_sessions',
          columns: ['id'],
          where: "shift_id = ? AND session_state = 'open' AND id != ?",
          whereArgs: [preSess.shiftId, accountabilitySessionId],
          limit: 1,
        );
        final shRows = await txn.query('shifts', where: 'id = ?', whereArgs: [preSess.shiftId], limit: 1);
        if (shRows.isNotEmpty && shRows.first['status'] == 'open') {
          final shiftDrawerMode = (shRows.first['drawer_mode'] ?? DrawerMode.sharedDrawer).toString();
          if (otherOpenOnShift.isNotEmpty ||
              (shiftDrawerMode == DrawerMode.sharedDrawer &&
                  (shRows.first['cashier_id'] as num?)?.toInt() != preSess.cashierId)) {
            sharedShiftKeptOpen = true;
          } else {
            final expectedShift = (shRows.first['starting_cash'] as num).toDouble() +
                ((shRows.first['total_sales_cash'] as num?)?.toDouble() ?? 0.0) +
                ((shRows.first['total_cash_in'] as num?)?.toDouble() ?? 0.0) -
                ((shRows.first['total_cash_out'] as num?)?.toDouble() ?? 0.0) -
                ((shRows.first['total_return_cash'] as num?)?.toDouble() ?? 0.0);
            final totalCashCountedForShift = preSess.adminVerifiedDeposit + countedCash;
            await txn.update(
              'shifts',
              {
                'end_time': nowIso,
                'actual_cash': totalCashCountedForShift,
                'difference': totalCashCountedForShift - expectedShift,
                'status': 'closed',
                'note': note.trim(),
              },
              where: "id = ? AND status = 'open'",
              whereArgs: [preSess.shiftId],
            );
          }
        }
      }

      final updated = await recalculateSessionTotalsTxn(txn, accountabilitySessionId);
      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: accountabilitySessionId,
        eventType: 'tutup_sesi_kasir',
        actorUserId: actorUserId,
        actorName: actorName,
        actorRole: actorRole,
        referenceType: 'accountability_session',
        referenceId: updated.sessionCode,
        amount: countedCash,
        afterValue:
            'counted=${countedCash.toInt()}, reported_dep=${depAmt.toInt()}, deposit_status=${updated.depositStatus}, discrepancy=${updated.discrepancyStatus}',
        note:
            'Sesi ${updated.sessionCode} ditutup oleh $actorName. Hitung fisik Rp ${countedCash.toInt()}, setor dilaporkan Rp ${depAmt.toInt()}.',
      );

      return (
        session: updated,
        closingDeposit: closingDep,
        idempotentReplay: false,
        sharedShiftKeptOpen: sharedShiftKeptOpen,
      );
  }

  Future<void> _ensureInvestigationCaseTxn(
    Transaction txn, {
    required CashierAccountabilitySessionModel session,
    required double signedDiscrepancy,
    required String note,
    String evidencePhotoUuid = '',
  }) async {
    final existingRows = await txn.query(
      'cashier_discrepancy_cases',
      where: 'accountability_session_id = ? AND liability_decision = ?',
      whereArgs: [session.id, LiabilityDecision.pendingReview],
      limit: 1,
    );
    final absAmt = signedDiscrepancy.abs();
    final type = signedDiscrepancy < 0 ? 'shortage' : 'surplus';
    final nowIso = DateTime.now().toIso8601String();
    if (existingRows.isNotEmpty) {
      final existingId = (existingRows.first['id'] as num).toInt();
      await txn.update(
        'cashier_discrepancy_cases',
        {
          'discrepancy_type': type,
          'initial_discrepancy_amount': absAmt,
          'discrepancy_status': DiscrepancyStatus.underInvestigation,
          'investigation_note': note,
          'updated_at': nowIso,
        },
        where: 'id = ?',
        whereArgs: [existingId],
      );
      return;
    }

    String resolvedPath = '';
    String resolvedHash = '';
    if (evidencePhotoUuid.isNotEmpty) {
      final evRows = await txn.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [evidencePhotoUuid], limit: 1);
      if (evRows.isNotEmpty) {
        resolvedPath = (evRows.first['file_path'] ?? '').toString();
        resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
      }
    }

    final caseModel = CashierDiscrepancyCaseModel(
      caseCode: _generateCode('SLS'),
      accountabilitySessionId: session.id!,
      cashierId: session.cashierId,
      cashierName: session.cashierName,
      discrepancyType: type,
      discrepancyStatus: DiscrepancyStatus.underInvestigation,
      settlementStatus: SettlementStatus.unsettled,
      liabilityDecision: LiabilityDecision.pendingReview,
      liabilityConfirmed: false,
      initialDiscrepancyAmount: absAmt,
      recognizedLiabilityAmount: 0.0,
      remainingObligation: 0.0,
      investigationNote: note,
      evidencePhotoUuid: evidencePhotoUuid,
      evidencePhotoPath: resolvedPath,
      evidenceHash: resolvedHash,
      createdAt: DateTime.parse(nowIso),
      updatedAt: DateTime.parse(nowIso),
    );
    await txn.insert('cashier_discrepancy_cases', caseModel.toMap());
  }

  /// Admin physically counts and confirms receipt of a cashier's deposit (`pending_admin` -> `confirmed`).
  /// Also allows Admin to directly record+confirm an ad-hoc deposit if kasir handed money at desk.
  Future<({CashierDepositModel deposit, CashierAccountabilitySessionModel session, bool idempotentReplay})>
      verifyDepositByAdmin({
    int? depositId,
    int? accountabilitySessionId,
    required double verifiedAmount,
    required UserModel admin,
    String adminNote = '',
    String storageLocation = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
    _requireAdminOrOwner(admin, 'mengonfirmasi penerimaan setoran');
    if (verifiedAmount < 0) throw StateError('Nominal diterima Admin tidak boleh negatif.');

    final db = await _dbHelper.database;
    return db.transaction(
      (txn) => _verifyDepositTxn(
        txn,
        depositId: depositId,
        accountabilitySessionId: accountabilitySessionId,
        verifiedAmount: verifiedAmount,
        admin: admin,
        adminNote: adminNote,
        storageLocation: storageLocation,
        evidencePhotoUuid: evidencePhotoUuid,
        idempotencyKey: idempotencyKey,
      ),
    );
  }

  Future<({CashierDepositModel deposit, CashierAccountabilitySessionModel session, bool idempotentReplay})>
      _verifyDepositTxn(
    Transaction txn, {
    int? depositId,
    int? accountabilitySessionId,
    required double verifiedAmount,
    required UserModel admin,
    String adminNote = '',
    String storageLocation = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
      final cleanIdem = idempotencyKey.trim();
      late CashierDepositModel targetDep;

      if (depositId != null) {
        final rows = await txn.query('cashier_deposits', where: 'id = ?', whereArgs: [depositId], limit: 1);
        if (rows.isEmpty) throw StateError('Catatan setoran #$depositId tidak ditemukan.');
        targetDep = CashierDepositModel.fromMap(rows.first);
        if (targetDep.isConfirmed) {
          final sess = await recalculateSessionTotalsTxn(txn, targetDep.accountabilitySessionId);
          return (deposit: targetDep, session: sess, idempotentReplay: true);
        }
      } else {
        if (accountabilitySessionId == null) {
          throw StateError('accountabilitySessionId wajib diisi saat mencatat penerimaan setoran langsung.');
        }
        if (cleanIdem.isNotEmpty) {
          final dup = await txn.query('cashier_deposits', where: 'idempotency_key = ?', whereArgs: [cleanIdem], limit: 1);
          if (dup.isNotEmpty) {
            final existingDep = CashierDepositModel.fromMap(dup.first);
            final sess = await recalculateSessionTotalsTxn(txn, existingDep.accountabilitySessionId);
            return (deposit: existingDep, session: sess, idempotentReplay: true);
          }
        }
        final sRows = await txn.query('cashier_accountability_sessions', where: 'id = ?', whereArgs: [accountabilitySessionId], limit: 1);
        if (sRows.isEmpty) throw StateError('Sesi pertanggungjawaban tidak ditemukan.');
        final sess = CashierAccountabilitySessionModel.fromMap(sRows.first);
        final now = DateTime.now();
        final newDep = CashierDepositModel(
          depositCode: _generateCode('STR'),
          accountabilitySessionId: accountabilitySessionId,
          cashierId: sess.cashierId,
          cashierName: sess.cashierName,
          shiftId: sess.shiftId,
          terminalId: sess.terminalId,
          depositStage: sess.isOpen ? 'partial_mid_shift' : 'closing',
          reportedAmount: verifiedAmount,
          reportedAt: now,
          storageLocation: storageLocation.trim().isNotEmpty ? storageLocation.trim() : sess.storageLabel,
          verificationStatus: 'pending_admin',
          idempotencyKey: cleanIdem.isNotEmpty ? cleanIdem : null,
          createdAt: now,
        );
        final newId = await txn.insert('cashier_deposits', newDep.toMap());
        final inserted = (await txn.query('cashier_deposits', where: 'id = ?', whereArgs: [newId], limit: 1)).first;
        targetDep = CashierDepositModel.fromMap(inserted);
      }

      String resolvedPath = targetDep.evidencePhotoPath;
      String resolvedHash = targetDep.evidenceHash;
      String resolvedUuid = targetDep.evidencePhotoUuid;
      if (evidencePhotoUuid.trim().isNotEmpty) {
        final evRows = await txn.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [evidencePhotoUuid.trim()], limit: 1);
        if (evRows.isNotEmpty) {
          resolvedUuid = evidencePhotoUuid.trim();
          resolvedPath = (evRows.first['file_path'] ?? '').toString();
          resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
          await _linkEvidencePhotoTxn(
            txn,
            photoUuid: resolvedUuid,
            linkedType: EvidenceLinkType.deposit,
            linkedId: targetDep.depositCode,
            accountabilitySessionId: targetDep.accountabilitySessionId,
          );
        }
      }

      final nowIso = DateTime.now().toIso8601String();
      final diffReportedVsVerified = verifiedAmount - targetDep.reportedAmount;
      await txn.update(
        'cashier_deposits',
        {
          'verified_amount': verifiedAmount,
          'verified_at': nowIso,
          'received_by_admin_id': admin.id,
          'received_by_admin_name': admin.name,
          if (storageLocation.trim().isNotEmpty) 'storage_location': storageLocation.trim(),
          'admin_note': adminNote.trim(),
          'evidence_photo_uuid': resolvedUuid,
          'evidence_photo_path': resolvedPath,
          'evidence_hash': resolvedHash,
          'verification_status': 'confirmed',
        },
        where: 'id = ?',
        whereArgs: [targetDep.id],
      );

      var updatedSess = await recalculateSessionTotalsTxn(txn, targetDep.accountabilitySessionId);

      // Check whether session is closed (with all pending deposits cleared) & still has discrepancy,
      // OR verified physical money differs from what cashier reported
      final pendingDeposits = await txn.query(
        'cashier_deposits',
        columns: ['id'],
        where: "accountability_session_id = ? AND verification_status = 'pending_admin'",
        whereArgs: [updatedSess.id],
        limit: 1,
      );
      if (!updatedSess.isOpen && pendingDeposits.isEmpty) {
        final finalDiff = updatedSess.adminVerifiedDeposit - updatedSess.recognizedExpectedCash;
        if (finalDiff.abs() > 0.01) {
          await _ensureInvestigationCaseTxn(
            txn,
            session: updatedSess,
            signedDiscrepancy: finalDiff,
            note: adminNote.trim().isNotEmpty
                ? 'Selisih verifikasi setoran Admin: ${adminNote.trim()}'
                : 'Selisih antara total diterima Admin (Rp ${updatedSess.adminVerifiedDeposit.toInt()}) vs saldo diakui sistem (Rp ${updatedSess.recognizedExpectedCash.toInt()}).',
            evidencePhotoUuid: resolvedUuid,
          );
        } else {
          // Verified matches recognized expected 100%: close any temporary open-review case from blind close!
          await _closeMatchingPendingReviewCaseTxn(txn, updatedSess, admin);
        }
        updatedSess = await recalculateSessionTotalsTxn(txn, updatedSess.id!);
      } else if (diffReportedVsVerified.abs() > 0.01) {
        await _ensureInvestigationCaseTxn(
          txn,
          session: updatedSess,
          signedDiscrepancy: diffReportedVsVerified,
          note:
              'Selisih penerimaan setoran ${targetDep.depositCode}: dilaporkan Rp ${targetDep.reportedAmount.toInt()}, diterima Rp ${verifiedAmount.toInt()}. ${adminNote.trim()}'.trim(),
          evidencePhotoUuid: resolvedUuid,
        );
        updatedSess = await recalculateSessionTotalsTxn(txn, updatedSess.id!);
      }

      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: targetDep.accountabilitySessionId,
        eventType: 'konfirmasi_setoran_admin',
        actorUserId: admin.id ?? 0,
        actorName: admin.name,
        actorRole: admin.role,
        confirmerUserId: admin.id,
        confirmerName: admin.name,
        referenceType: 'deposit',
        referenceId: targetDep.depositCode,
        amount: verifiedAmount,
        beforeValue: 'reported=${targetDep.reportedAmount.toInt()}, status=${targetDep.verificationStatus}',
        afterValue: 'verified=${verifiedAmount.toInt()}, status=confirmed',
        note:
            'Admin ${admin.name} mengonfirmasi setoran ${targetDep.depositCode} dari ${targetDep.cashierName}: diterima Rp ${verifiedAmount.toInt()} (dilaporkan Rp ${targetDep.reportedAmount.toInt()}).',
      );

      final refreshedDep = (await txn.query('cashier_deposits', where: 'id = ?', whereArgs: [targetDep.id], limit: 1)).first;
      return (
        deposit: CashierDepositModel.fromMap(refreshedDep),
        session: updatedSess,
        idempotentReplay: false,
      );
  }

  Future<void> _closeMatchingPendingReviewCaseTxn(
    Transaction txn,
    CashierAccountabilitySessionModel session,
    UserModel admin,
  ) async {
    final openCases = await txn.query(
      'cashier_discrepancy_cases',
      where: 'accountability_session_id = ? AND liability_decision = ?',
      whereArgs: [session.id, LiabilityDecision.pendingReview],
    );
    if (openCases.isEmpty) return;
    final nowIso = DateTime.now().toIso8601String();
    for (final r in openCases) {
      final dc = CashierDiscrepancyCaseModel.fromMap(r);
      await txn.update(
        'cashier_discrepancy_cases',
        {
          'discrepancy_status': DiscrepancyStatus.none,
          'settlement_status': SettlementStatus.settled,
          'liability_decision': LiabilityDecision.dismissedSystemCause,
          'liability_confirmed': 0,
          'recognized_liability_amount': 0.0,
          'remaining_obligation': 0.0,
          'investigation_note': 'Sesuai setelah setoran fisik diterima penuh oleh Admin.',
          'investigated_by': admin.id,
          'investigated_by_name': admin.name,
          'investigated_at': nowIso,
          'updated_at': nowIso,
        },
        where: 'id = ?',
        whereArgs: [dc.id],
      );
    }
  }

  // ==================== DISCREPANCY INVESTIGATION & SHORTAGE PAYMENTS ====================

  /// Mandatory Admin investigation step BEFORE any discrepancy can become a personal cashier obligation.
  Future<CashierDiscrepancyCaseModel> investigateAndDecideDiscrepancy({
    required int discrepancyCaseId,
    required UserModel admin,
    required String causeCategory,
    required String investigationNote,
    required String decision, // LiabilityDecision
    double? customLiabilityAmount,
    String adjustmentReason = '',
    String evidencePhotoUuid = '',
  }) async {
    _requireAdminOrOwner(admin, 'memeriksa & memutuskan selisih kas');
    if (investigationNote.trim().isEmpty) {
      throw StateError('Catatan hasil pemeriksaan Admin wajib diisi.');
    }
    if (!LiabilityDecision.all.contains(decision) ||
        decision == LiabilityDecision.pendingReview) {
      throw StateError('Keputusan pemeriksaan selisih tidak valid.');
    }
    if ((decision == LiabilityDecision.storeAdjustment ||
            decision == LiabilityDecision.dismissedSystemCause) &&
        adjustmentReason.trim().isEmpty) {
      throw StateError('Alasan penyesuaian yang disetujui Admin wajib diisi.');
    }

    final db = await _dbHelper.database;
    return db.transaction(
      (txn) => _investigateAndDecideDiscrepancyTxn(
        txn,
        discrepancyCaseId: discrepancyCaseId,
        admin: admin,
        causeCategory: causeCategory,
        investigationNote: investigationNote,
        decision: decision,
        customLiabilityAmount: customLiabilityAmount,
        adjustmentReason: adjustmentReason,
        evidencePhotoUuid: evidencePhotoUuid,
      ),
    );
  }

  Future<CashierDiscrepancyCaseModel> _investigateAndDecideDiscrepancyTxn(
    Transaction txn, {
    required int discrepancyCaseId,
    required UserModel admin,
    required String causeCategory,
    required String investigationNote,
    required String decision, // LiabilityDecision
    double? customLiabilityAmount,
    String adjustmentReason = '',
    String evidencePhotoUuid = '',
  }) async {
      final rows = await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [discrepancyCaseId], limit: 1);
      if (rows.isEmpty) throw StateError('Kasus selisih #$discrepancyCaseId tidak ditemukan.');
      final dc = CashierDiscrepancyCaseModel.fromMap(rows.first);

      String resolvedUuid = dc.evidencePhotoUuid;
      String resolvedPath = dc.evidencePhotoPath;
      String resolvedHash = dc.evidenceHash;
      if (evidencePhotoUuid.trim().isNotEmpty) {
        final evRows = await txn.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [evidencePhotoUuid.trim()], limit: 1);
        if (evRows.isNotEmpty) {
          resolvedUuid = evidencePhotoUuid.trim();
          resolvedPath = (evRows.first['file_path'] ?? '').toString();
          resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
          await _linkEvidencePhotoTxn(
            txn,
            photoUuid: resolvedUuid,
            linkedType: EvidenceLinkType.discrepancy,
            linkedId: dc.caseCode,
            accountabilitySessionId: dc.accountabilitySessionId,
          );
        }
      }

      final nowIso = DateTime.now().toIso8601String();
      late String newDiscStatus;
      late String newSettleStatus;
      late bool liabilityConfirmed;
      late double recognizedLiability;
      late double adjustedAmt;
      late double remaining;

      if (decision == LiabilityDecision.cashierLiability) {
        liabilityConfirmed = true;
        recognizedLiability = (customLiabilityAmount ?? dc.initialDiscrepancyAmount)
            .clamp(0.0, double.infinity);
        adjustedAmt = dc.adjustedAmount;
        remaining = (recognizedLiability - dc.paidAmount - adjustedAmt).clamp(0.0, double.infinity);
        newDiscStatus = dc.discrepancyType == 'surplus'
            ? DiscrepancyStatus.surplus
            : DiscrepancyStatus.shortage;
        if (remaining <= 0.01) {
          newSettleStatus = SettlementStatus.settled;
        } else if (dc.paidAmount > 0.01) {
          newSettleStatus = SettlementStatus.partialPaid;
        } else {
          newSettleStatus = SettlementStatus.unsettled;
        }
      } else if (decision == LiabilityDecision.surplusVerified) {
        liabilityConfirmed = false;
        recognizedLiability = 0.0;
        adjustedAmt = dc.initialDiscrepancyAmount;
        remaining = 0.0;
        newDiscStatus = DiscrepancyStatus.surplus;
        newSettleStatus = SettlementStatus.adjustedByAdmin;
      } else {
        liabilityConfirmed = false;
        recognizedLiability = 0.0;
        adjustedAmt = dc.initialDiscrepancyAmount;
        remaining = 0.0;
        newDiscStatus = dc.discrepancyType == 'surplus'
            ? DiscrepancyStatus.surplus
            : DiscrepancyStatus.shortage;
        newSettleStatus = SettlementStatus.adjustedByAdmin;
      }

      await txn.update(
        'cashier_discrepancy_cases',
        {
          'discrepancy_status': newDiscStatus,
          'settlement_status': newSettleStatus,
          'liability_decision': decision,
          'liability_confirmed': liabilityConfirmed ? 1 : 0,
          'recognized_liability_amount': recognizedLiability,
          'adjusted_amount': adjustedAmt,
          'remaining_obligation': remaining,
          'investigation_category': causeCategory,
          'investigation_note': investigationNote.trim(),
          'investigated_by': admin.id,
          'investigated_by_name': admin.name,
          'investigated_at': nowIso,
          if (adjustmentReason.trim().isNotEmpty) 'adjustment_reason': adjustmentReason.trim(),
          if (!liabilityConfirmed) 'adjusted_by': admin.id,
          if (!liabilityConfirmed) 'adjusted_by_name': admin.name,
          if (!liabilityConfirmed) 'adjusted_at': nowIso,
          'evidence_photo_uuid': resolvedUuid,
          'evidence_photo_path': resolvedPath,
          'evidence_hash': resolvedHash,
          'updated_at': nowIso,
        },
        where: 'id = ?',
        whereArgs: [discrepancyCaseId],
      );

      await recalculateSessionTotalsTxn(txn, dc.accountabilitySessionId);

      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: dc.accountabilitySessionId,
        eventType: liabilityConfirmed ? 'tetapkan_kewajiban' : 'penyesuaian_selisih_admin',
        actorUserId: admin.id ?? 0,
        actorName: admin.name,
        actorRole: admin.role,
        confirmerUserId: admin.id,
        confirmerName: admin.name,
        referenceType: 'discrepancy_case',
        referenceId: dc.caseCode,
        amount: liabilityConfirmed ? recognizedLiability : adjustedAmt,
        beforeValue: 'decision=${dc.liabilityDecision}, status=${dc.discrepancyStatus}',
        afterValue: 'decision=$decision, status=$newDiscStatus, settlement=$newSettleStatus',
        note:
            'Pemeriksaan ${dc.caseCode} (${DiscrepancyCauseCategory.label(causeCategory)}): ${investigationNote.trim()} -> ${LiabilityDecision.label(decision)}.',
      );

      final refreshed = (await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [discrepancyCaseId], limit: 1)).first;
      return CashierDiscrepancyCaseModel.fromMap(refreshed);
  }

  /// Submits a staged or full shortage repayment. Must be confirmed by Admin before reducing remaining obligation.
  Future<({CashierShortagePaymentModel payment, CashierDiscrepancyCaseModel discrepancyCase, bool idempotentReplay})>
      recordShortagePayment({
    required int discrepancyCaseId,
    required double amount,
    required int actorUserId,
    required String actorName,
    String paymentMethod = 'tunai',
    bool autoConfirmByAdmin = false,
    UserModel? adminActor,
    String note = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
    if (amount <= 0) throw StateError('Nominal pembayaran kekurangan harus > Rp 0.');
    if (autoConfirmByAdmin && adminActor != null) {
      _requireAdminOrOwner(adminActor, 'mengonfirmasi pembayaran kekurangan');
    }

    final db = await _dbHelper.database;
    return db.transaction(
      (txn) => _recordShortagePaymentTxn(
        txn,
        discrepancyCaseId: discrepancyCaseId,
        amount: amount,
        actorUserId: actorUserId,
        actorName: actorName,
        paymentMethod: paymentMethod,
        autoConfirmByAdmin: autoConfirmByAdmin,
        adminActor: adminActor,
        note: note,
        evidencePhotoUuid: evidencePhotoUuid,
        idempotencyKey: idempotencyKey,
      ),
    );
  }

  Future<({CashierShortagePaymentModel payment, CashierDiscrepancyCaseModel discrepancyCase, bool idempotentReplay})>
      _recordShortagePaymentTxn(
    Transaction txn, {
    required int discrepancyCaseId,
    required double amount,
    required int actorUserId,
    required String actorName,
    String paymentMethod = 'tunai',
    bool autoConfirmByAdmin = false,
    UserModel? adminActor,
    String note = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
  }) async {
      final cleanIdem = idempotencyKey.trim();
      if (cleanIdem.isNotEmpty) {
        final dup = await txn.query('cashier_shortage_payments', where: 'idempotency_key = ?', whereArgs: [cleanIdem], limit: 1);
        if (dup.isNotEmpty) {
          final pay = CashierShortagePaymentModel.fromMap(dup.first);
          final cRow = (await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [pay.discrepancyCaseId], limit: 1)).first;
          return (
            payment: pay,
            discrepancyCase: CashierDiscrepancyCaseModel.fromMap(cRow),
            idempotentReplay: true,
          );
        }
      }

      final cRows = await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [discrepancyCaseId], limit: 1);
      if (cRows.isEmpty) throw StateError('Kasus selisih #$discrepancyCaseId tidak ditemukan.');
      final dc = CashierDiscrepancyCaseModel.fromMap(cRows.first);
      if (!dc.liabilityConfirmed || dc.liabilityDecision != LiabilityDecision.cashierLiability) {
        throw StateError(
          'Kasus selisih ${dc.caseCode} masih dalam pemeriksaan Admin (${LiabilityDecision.label(dc.liabilityDecision)}) dan belum ditetapkan sebagai kewajiban kasir.',
        );
      }
      if (dc.remainingObligation <= 0.01) {
        throw StateError('Kewajiban pada kasus ${dc.caseCode} sudah lunas.');
      }
      if (amount > dc.remainingObligation + 0.01) {
        throw StateError(
          'Nominal pembayaran (Rp ${amount.toInt()}) melebihi sisa kewajiban (Rp ${dc.remainingObligation.toInt()}).',
        );
      }

      String resolvedPath = '';
      String resolvedHash = '';
      if (evidencePhotoUuid.trim().isNotEmpty) {
        final evRows = await txn.query('evidence_photos', where: 'photo_uuid = ?', whereArgs: [evidencePhotoUuid.trim()], limit: 1);
        if (evRows.isNotEmpty) {
          resolvedPath = (evRows.first['file_path'] ?? '').toString();
          resolvedHash = (evRows.first['sha256_hex'] ?? '').toString();
        }
      }

      final now = DateTime.now();
      final status = (autoConfirmByAdmin && adminActor != null) ? 'confirmed' : 'pending_admin';
      final payModel = CashierShortagePaymentModel(
        paymentCode: _generateCode('PBR'),
        discrepancyCaseId: discrepancyCaseId,
        accountabilitySessionId: dc.accountabilitySessionId,
        cashierId: dc.cashierId,
        cashierName: dc.cashierName,
        amount: amount,
        paymentMethod: paymentMethod,
        submittedByUserId: actorUserId,
        submittedByName: actorName,
        submittedAt: now,
        confirmationStatus: status,
        confirmedByAdminId: status == 'confirmed' ? adminActor?.id : null,
        confirmedByAdminName: status == 'confirmed' ? (adminActor?.name ?? '') : '',
        confirmedAt: status == 'confirmed' ? now : null,
        evidencePhotoUuid: evidencePhotoUuid.trim(),
        evidencePhotoPath: resolvedPath,
        evidenceHash: resolvedHash,
        note: note.trim(),
        idempotencyKey: cleanIdem.isNotEmpty ? cleanIdem : null,
      );
      final payId = await txn.insert('cashier_shortage_payments', payModel.toMap());
      if (evidencePhotoUuid.trim().isNotEmpty) {
        await _linkEvidencePhotoTxn(
          txn,
          photoUuid: evidencePhotoUuid,
          linkedType: EvidenceLinkType.shortagePayment,
          linkedId: payModel.paymentCode,
          accountabilitySessionId: dc.accountabilitySessionId,
        );
      }

      if (status == 'confirmed') {
        await _applyConfirmedShortagePaymentTxn(txn, discrepancyCaseId);
        await recalculateSessionTotalsTxn(txn, dc.accountabilitySessionId);
      }

      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: dc.accountabilitySessionId,
        eventType: status == 'confirmed' ? 'konfirmasi_bayar_kekurangan' : 'lapor_bayar_kekurangan',
        actorUserId: actorUserId,
        actorName: actorName,
        actorRole: (autoConfirmByAdmin && adminActor != null) ? adminActor.role : AppRoles.cashier,
        confirmerUserId: status == 'confirmed' ? adminActor?.id : null,
        confirmerName: status == 'confirmed' ? (adminActor?.name ?? '') : '',
        referenceType: 'shortage_payment',
        referenceId: payModel.paymentCode,
        amount: amount,
        afterValue: 'status=$status, amount=${amount.toInt()}, case=${dc.caseCode}',
        note: status == 'confirmed'
            ? 'Pembayaran kekurangan ${payModel.paymentCode} (Rp ${amount.toInt()}) dikonfirmasi oleh ${adminActor?.name ?? actorName}.'
            : '$actorName melaporkan pembayaran kekurangan ${payModel.paymentCode} sebesar Rp ${amount.toInt()} (menunggu konfirmasi Admin).',
      );

      final insertedPay = (await txn.query('cashier_shortage_payments', where: 'id = ?', whereArgs: [payId], limit: 1)).first;
      final refreshedCase = (await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [discrepancyCaseId], limit: 1)).first;
      return (
        payment: CashierShortagePaymentModel.fromMap(insertedPay),
        discrepancyCase: CashierDiscrepancyCaseModel.fromMap(refreshedCase),
        idempotentReplay: false,
      );
  }

  /// Atomic 1-step Admin flow: optionally approves pending cash expenses,
  /// confirms physical deposit receipt, and (when discrepancy exists and chosen)
  /// immediately resolves the discrepancy / marks shortage paid in one transaction.
  Future<({
    CashierDepositModel deposit,
    CashierAccountabilitySessionModel session,
    CashierDiscrepancyCaseModel? discrepancyCase,
    CashierShortagePaymentModel? shortagePayment,
    int approvedExpenseCount,
    bool idempotentReplay,
  })> verifyDepositWithInlineAudit({
    int? depositId,
    int? accountabilitySessionId,
    required double verifiedAmount,
    required UserModel admin,
    List<int> approvePendingExpenseIds = const [],
    bool closeOpenSessionFirst = false,
    String adminNote = '',
    String storageLocation = '',
    String evidencePhotoUuid = '',
    String idempotencyKey = '',
    String? inlineDiscrepancyDecision,
    String inlineCauseCategory = DiscrepancyCauseCategory.unknown,
    String inlineDiscrepancyNote = '',
    bool markShortagePaidNow = false,
    String shortagePaymentMethod = 'tunai',
  }) async {
    _requireAdminOrOwner(admin, 'mengonfirmasi penerimaan & audit setoran');
    if (verifiedAmount < 0) {
      throw StateError('Nominal diterima Admin tidak boleh negatif.');
    }
    final resolvedInlineDecision =
        (inlineDiscrepancyDecision != null &&
                inlineDiscrepancyDecision != LiabilityDecision.pendingReview)
            ? inlineDiscrepancyDecision
            : null;
    final resolvedInlineNote =
        inlineDiscrepancyNote.trim().isNotEmpty ? inlineDiscrepancyNote.trim() : adminNote.trim();
    if (resolvedInlineDecision != null) {
      if (!LiabilityDecision.all.contains(resolvedInlineDecision)) {
        throw StateError('Keputusan pemeriksaan selisih tidak valid.');
      }
      if ((resolvedInlineDecision == LiabilityDecision.storeAdjustment ||
              resolvedInlineDecision == LiabilityDecision.dismissedSystemCause ||
              resolvedInlineDecision == LiabilityDecision.surplusVerified) &&
          resolvedInlineNote.isEmpty) {
        throw StateError('Alasan / catatan pemeriksaan Admin wajib diisi.');
      }
    }

    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      var approvedCount = 0;
      for (final expId in approvePendingExpenseIds) {
        final existingRows = await txn.query(
          'cash_flows',
          columns: ['approval_status'],
          where: 'id = ?',
          whereArgs: [expId],
          limit: 1,
        );
        if (existingRows.isNotEmpty &&
            existingRows.first['approval_status'] == CashFlowApprovalStatus.pendingAdmin) {
          await _reviewPendingExpenseTxn(
            txn,
            cashFlowId: expId,
            approve: true,
            admin: admin,
            note: adminNote,
          );
          approvedCount++;
        }
      }

      if (closeOpenSessionFirst && accountabilitySessionId != null) {
        final sRows = await txn.query(
          'cashier_accountability_sessions',
          where: 'id = ?',
          whereArgs: [accountabilitySessionId],
          limit: 1,
        );
        if (sRows.isNotEmpty &&
            (sRows.first['session_state'] ?? '').toString() == 'open') {
          await _closeSessionTxn(
            txn,
            accountabilitySessionId: accountabilitySessionId,
            actorUserId: admin.id ?? 1,
            actorName: admin.name,
            countedCash: verifiedAmount,
            reportedDepositAmount: null,
            storageLocation: storageLocation,
            note: adminNote,
            evidencePhotoUuid: evidencePhotoUuid,
          );
        }
      }

      final depRes = await _verifyDepositTxn(
        txn,
        depositId: depositId,
        accountabilitySessionId: accountabilitySessionId,
        verifiedAmount: verifiedAmount,
        admin: admin,
        adminNote: adminNote,
        storageLocation: storageLocation,
        evidencePhotoUuid: evidencePhotoUuid,
        idempotencyKey: idempotencyKey,
      );

      CashierDiscrepancyCaseModel? resolvedCase;
      CashierShortagePaymentModel? resolvedPay;

      if (!depRes.idempotentReplay && resolvedInlineDecision != null) {
        final pendingCaseRows = await txn.query(
          'cashier_discrepancy_cases',
          where: 'accountability_session_id = ? AND liability_decision = ?',
          whereArgs: [depRes.session.id, LiabilityDecision.pendingReview],
          orderBy: 'id DESC',
          limit: 1,
        );
        if (pendingCaseRows.isNotEmpty) {
          final caseId = (pendingCaseRows.first['id'] as num).toInt();
          final reasonText = resolvedInlineNote.isNotEmpty
              ? resolvedInlineNote
              : 'Diputuskan langsung oleh ${admin.name} saat menerima setoran.';
          resolvedCase = await _investigateAndDecideDiscrepancyTxn(
            txn,
            discrepancyCaseId: caseId,
            admin: admin,
            causeCategory: inlineCauseCategory,
            investigationNote: reasonText,
            decision: resolvedInlineDecision,
            adjustmentReason:
                (resolvedInlineDecision == LiabilityDecision.storeAdjustment ||
                        resolvedInlineDecision == LiabilityDecision.dismissedSystemCause)
                    ? reasonText
                    : '',
            evidencePhotoUuid: evidencePhotoUuid,
          );
          if (resolvedInlineDecision == LiabilityDecision.cashierLiability &&
              markShortagePaidNow &&
              resolvedCase.remainingObligation > 0.01) {
            final payRes = await _recordShortagePaymentTxn(
              txn,
              discrepancyCaseId: resolvedCase.id!,
              amount: resolvedCase.remainingObligation,
              actorUserId: admin.id ?? 1,
              actorName: admin.name,
              paymentMethod: shortagePaymentMethod,
              autoConfirmByAdmin: true,
              adminActor: admin,
              note: 'Dilunasi langsung saat pemeriksaan setoran: $reasonText',
              evidencePhotoUuid: evidencePhotoUuid,
            );
            resolvedPay = payRes.payment;
            resolvedCase = payRes.discrepancyCase;
          }
        }
      }

      final latestSess = await recalculateSessionTotalsTxn(txn, depRes.session.id!);
      return (
        deposit: depRes.deposit,
        session: latestSess,
        discrepancyCase: resolvedCase,
        shortagePayment: resolvedPay,
        approvedExpenseCount: approvedCount,
        idempotentReplay: depRes.idempotentReplay,
      );
    });
  }

  /// Atomic 1-step Closing flow: closes the drawer shift (when [shiftId] is provided)
  /// AND atomically closes the cashier's personal accountability session (`KAS-...`),
  /// optionally reporting deposit and (strictly for Owner/Admin) self-confirming settlement.
  Future<({
    ShiftModel? closedShift,
    CashierAccountabilitySessionModel? closedSession,
    CashierDepositModel? closingDeposit,
    bool sharedShiftKeptOpen,
    bool autoConfirmedDeposit,
  })> closeShiftAndAccountabilityUnified({
    int? shiftId,
    required UserModel actor,
    required double actualCashCount,
    String note = '',
    String closeReason = ShiftCloseReason.normal,
    bool alsoCloseAccountability = true,
    int? accountabilitySessionId,
    double? reportedDepositAmount,
    bool reportAllPhysicalAsDeposit = true,
    bool ownerSelfConfirm = false,
    bool approvePendingExpensesOnSelfConfirm = false,
    String storageLocation = '',
    String evidencePhotoUuid = '',
  }) async {
    if (actualCashCount < 0) {
      throw StateError('Nominal hitung uang fisik tidak boleh negatif.');
    }
    if (reportedDepositAmount != null && reportedDepositAmount < 0) {
      throw StateError('Nominal setoran tidak boleh negatif.');
    }
    if (ownerSelfConfirm) {
      _requireAdminOrOwner(actor, 'mengesahkan setoran langsung masuk kas toko');
    }

    final db = await _dbHelper.database;
    final res = await db.transaction((txn) async {
      ShiftModel? closedShift;
      int targetCashierId = actor.id ?? 1;

      if (shiftId != null) {
        final rows = await txn.query('shifts', where: 'id = ?', whereArgs: [shiftId], limit: 1);
        if (rows.isEmpty) {
          throw StateError('Shift tidak ditemukan.');
        }
        final preShift = ShiftModel.fromMap(rows.first);
        if (!preShift.isOpen) {
          throw StateError('Shift ini sudah ditutup dan tidak dapat diubah kembali.');
        }
        if (actor.id != preShift.cashierId &&
            !actor.canManageOthersShifts &&
            !actor.isOwnerOrAdmin) {
          throw StateError('Anda tidak berwenang menutup shift milik kasir lain.');
        }
        targetCashierId = preShift.cashierId;
      }

      CashierAccountabilitySessionModel? targetSess;
      if (alsoCloseAccountability) {
        if (accountabilitySessionId != null) {
          final r = await txn.query(
            'cashier_accountability_sessions',
            where: "id = ? AND session_state = 'open'",
            whereArgs: [accountabilitySessionId],
            limit: 1,
          );
          if (r.isNotEmpty) {
            targetSess = CashierAccountabilitySessionModel.fromMap(r.first);
          }
        } else {
          targetSess = await getOpenSessionForCashierTxn(txn, targetCashierId);
        }

        // Approve pending expenses BEFORE closing the drawer shift so shifts.total_cash_out
        // and ShiftModel.expectedCash reflect approved expenses prior to difference validation.
        if (targetSess != null &&
            targetSess.isOpen &&
            ownerSelfConfirm &&
            approvePendingExpensesOnSelfConfirm) {
          final pendingExps = await txn.query(
            'cash_flows',
            columns: ['id'],
            where: "accountability_session_id = ? AND type = 'out' AND approval_status = 'pending_admin'",
            whereArgs: [targetSess.id],
          );
          for (final row in pendingExps) {
            await _reviewPendingExpenseTxn(
              txn,
              cashFlowId: (row['id'] as num).toInt(),
              approve: true,
              admin: actor,
              note: note,
            );
          }
        }
      }

      if (shiftId != null) {
        final rows = await txn.query('shifts', where: 'id = ?', whereArgs: [shiftId], limit: 1);
        final current = ShiftModel.fromMap(rows.first);

        final liveDiff = actualCashCount - current.expectedCash;
        if (liveDiff.abs() > 0.01 && note.trim().isEmpty) {
          throw StateError(
            'Terdapat selisih kas sebesar Rp ${liveDiff.toInt()}. Keterangan wajib diisi.',
          );
        }

        final nowIso = DateTime.now().toIso8601String();
        final closerId = actor.id ?? current.cashierId;
        final closerName = actor.name.trim();
        await txn.update(
          'shifts',
          {
            'end_time': nowIso,
            'actual_cash': actualCashCount,
            'difference': liveDiff,
            'status': 'closed',
            'note': note.trim(),
            'closed_by_user_id': closerId,
            'closed_by_user_name': closerName,
            'close_reason': closeReason,
          },
          where: "id = ? AND status = 'open'",
          whereArgs: [shiftId],
        );

        if (closeReason == ShiftCloseReason.adminForceClose ||
            actor.id != current.cashierId) {
          await txn.insert('audit_logs', {
            'timestamp': nowIso,
            'user_id': actor.id ?? 0,
            'user_name': closerName,
            'user_role': actor.role,
            'action_type': closeReason == ShiftCloseReason.adminForceClose
                ? 'tutup_paksa_shift_admin'
                : 'tutup_shift_oleh_admin',
            'module': 'Kas & Shift',
            'object_id': 'SHIFT-$shiftId',
            'before_value': 'status=open, expected=${current.expectedCash.toInt()}',
            'after_value':
                'status=closed, actual=${actualCashCount.toInt()}, diff=${liveDiff.toInt()}, reason=$closeReason',
            'details':
                '$closerName menutup shift #${current.id} (${current.cashierName}): ${note.trim()}',
          });
        }

        final updatedRows = await txn.query('shifts', where: 'id = ?', whereArgs: [shiftId], limit: 1);
        closedShift = ShiftModel.fromMap(updatedRows.first);
      }

      CashierAccountabilitySessionModel? closedSess;
      CashierDepositModel? closingDep;
      var sharedShiftKeptOpen = false;
      var autoConfirmed = false;

      if (alsoCloseAccountability) {
        if (targetSess != null && targetSess.isOpen) {
          final double? effectiveDepAmt = reportedDepositAmount ??
              (reportAllPhysicalAsDeposit ? actualCashCount : null);

          final closeRes = await _closeSessionTxn(
            txn,
            accountabilitySessionId: targetSess.id!,
            actorUserId: actor.id ?? targetCashierId,
            actorName: actor.name,
            countedCash: actualCashCount,
            reportedDepositAmount: effectiveDepAmt,
            terminalId: targetSess.terminalId,
            storageLocation: storageLocation,
            note: note,
            evidencePhotoUuid: evidencePhotoUuid,
          );
          closedSess = closeRes.session;
          closingDep = closeRes.closingDeposit;
          sharedShiftKeptOpen = closeRes.sharedShiftKeptOpen;

          if (ownerSelfConfirm) {
            if (closingDep != null) {
              final verRes = await _verifyDepositTxn(
                txn,
                depositId: closingDep.id,
                verifiedAmount: closingDep.reportedAmount,
                admin: actor,
                adminNote: note.trim().isNotEmpty
                    ? note.trim()
                    : 'Disahkan masuk kas toko langsung saat tutup shift oleh ${actor.name}',
                storageLocation: storageLocation,
                evidencePhotoUuid: evidencePhotoUuid,
              );
              closingDep = verRes.deposit;
              closedSess = verRes.session;
              autoConfirmed = true;
            } else if (closedSess.remainingRecognizedToDeposit > 0.01 || actualCashCount > 0) {
              final verRes = await _verifyDepositTxn(
                txn,
                accountabilitySessionId: closedSess.id,
                verifiedAmount: actualCashCount,
                admin: actor,
                adminNote: note.trim().isNotEmpty
                    ? note.trim()
                    : 'Disahkan masuk kas toko langsung saat tutup shift oleh ${actor.name}',
                storageLocation: storageLocation,
                evidencePhotoUuid: evidencePhotoUuid,
              );
              closingDep = verRes.deposit;
              closedSess = verRes.session;
              autoConfirmed = true;
            } else if (closedSess.depositStatus == DepositStatus.accepted) {
              autoConfirmed = true;
            }
          }
        }
      }

      return (
        closedShift: closedShift,
        closedSession: closedSess,
        closingDeposit: closingDep,
        sharedShiftKeptOpen: sharedShiftKeptOpen,
        autoConfirmedDeposit: autoConfirmed,
      );
    });

    if (res.closedShift != null && shiftId != null) {
      _dbHelper.onMultiDeviceEvent?.call('shift_changed', {'shift_id': shiftId, 'status': 'closed'});
    }
    return res;
  }

  Future<CashierShortagePaymentModel> confirmShortagePaymentByAdmin({
    required int paymentId,
    required bool approve,
    required UserModel admin,
    String note = '',
  }) async {
    _requireAdminOrOwner(admin, 'mengonfirmasi pembayaran kekurangan');
    final db = await _dbHelper.database;
    return db.transaction((txn) async {
      final pRows = await txn.query('cashier_shortage_payments', where: 'id = ?', whereArgs: [paymentId], limit: 1);
      if (pRows.isEmpty) throw StateError('Pembayaran #$paymentId tidak ditemukan.');
      final pay = CashierShortagePaymentModel.fromMap(pRows.first);
      final targetStatus = approve ? 'confirmed' : 'rejected';
      if (pay.confirmationStatus == targetStatus) return pay;
      if (!pay.isPending) {
        throw StateError('Pembayaran ${pay.paymentCode} sudah diproses (${pay.confirmationStatus}).');
      }

      final nowIso = DateTime.now().toIso8601String();
      await txn.update(
        'cashier_shortage_payments',
        {
          'confirmation_status': targetStatus,
          'confirmed_by_admin_id': admin.id,
          'confirmed_by_admin_name': admin.name,
          'confirmed_at': nowIso,
          if (note.trim().isNotEmpty) 'note': '${pay.note} [${admin.name}: ${note.trim()}]'.trim(),
        },
        where: 'id = ?',
        whereArgs: [paymentId],
      );

      if (approve) {
        await _applyConfirmedShortagePaymentTxn(txn, pay.discrepancyCaseId);
        await recalculateSessionTotalsTxn(txn, pay.accountabilitySessionId);
      }

      await _insertEventAndAuditTxn(
        txn,
        accountabilitySessionId: pay.accountabilitySessionId,
        eventType: 'konfirmasi_bayar_kekurangan',
        actorUserId: admin.id ?? 0,
        actorName: admin.name,
        actorRole: admin.role,
        confirmerUserId: admin.id,
        confirmerName: admin.name,
        referenceType: 'shortage_payment',
        referenceId: pay.paymentCode,
        amount: pay.amount,
        beforeValue: 'status=pending_admin',
        afterValue: 'status=$targetStatus',
        note: approve
            ? 'Admin ${admin.name} mengonfirmasi pelunasan ${pay.paymentCode} sebesar Rp ${pay.amount.toInt()}.'
            : 'Admin ${admin.name} menolak laporan pembayaran ${pay.paymentCode}: ${note.trim()}',
      );

      final refreshed = (await txn.query('cashier_shortage_payments', where: 'id = ?', whereArgs: [paymentId], limit: 1)).first;
      return CashierShortagePaymentModel.fromMap(refreshed);
    });
  }

  Future<void> _applyConfirmedShortagePaymentTxn(Transaction txn, int caseId) async {
    final cRow = (await txn.query('cashier_discrepancy_cases', where: 'id = ?', whereArgs: [caseId], limit: 1)).first;
    final dc = CashierDiscrepancyCaseModel.fromMap(cRow);

    final agg = await txn.rawQuery('''
      SELECT COALESCE(SUM(amount), 0) AS total_paid
      FROM cashier_shortage_payments
      WHERE discrepancy_case_id = ? AND confirmation_status = 'confirmed'
    ''', [caseId]);
    final paidSum = (agg.first['total_paid'] as num?)?.toDouble() ?? 0.0;
    final rem = (dc.recognizedLiabilityAmount - paidSum - dc.adjustedAmount).clamp(0.0, double.infinity);
    final newStatus = rem <= 0.01
        ? SettlementStatus.settled
        : (paidSum > 0.01 ? SettlementStatus.partialPaid : SettlementStatus.unsettled);

    await txn.update(
      'cashier_discrepancy_cases',
      {
        'paid_amount': paidSum,
        'remaining_obligation': rem,
        'settlement_status': newStatus,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [caseId],
    );
  }

  // ==================== READ / SUPERVISION QUERIES ====================

  /// Returns read-only accountability state scoped STRICTLY to [cashierId] for Staff view.
  Future<Map<String, dynamic>> getPersonalSummaryForCashier(int cashierId) async {
    final db = await _dbHelper.database;
    final openSess = await getOpenSessionForCashierTxn(db, cashierId);
    final recentSessionsRows = await db.query(
      'cashier_accountability_sessions',
      where: 'cashier_id = ?',
      whereArgs: [cashierId],
      orderBy: 'opened_at DESC, id DESC',
      limit: 20,
    );
    final sessions =
        recentSessionsRows.map((e) => CashierAccountabilitySessionModel.fromMap(e)).toList();

    final depRows = await db.query(
      'cashier_deposits',
      where: 'cashier_id = ?',
      whereArgs: [cashierId],
      orderBy: 'reported_at DESC, id DESC',
      limit: 30,
    );
    final expRows = await db.query(
      'cash_flows',
      where: "cashier_id = ? AND type = 'out' AND source_type IN ('staff_expense', 'manual')",
      whereArgs: [cashierId],
      orderBy: 'date DESC, id DESC',
      limit: 30,
    );
    final caseRows = await db.query(
      'cashier_discrepancy_cases',
      where: 'cashier_id = ?',
      whereArgs: [cashierId],
      orderBy: 'created_at DESC, id DESC',
      limit: 30,
    );
    final payRows = await db.query(
      'cashier_shortage_payments',
      where: 'cashier_id = ?',
      whereArgs: [cashierId],
      orderBy: 'submitted_at DESC, id DESC',
      limit: 30,
    );

    final cases = caseRows.map((e) => CashierDiscrepancyCaseModel.fromMap(e)).toList();
    final totalConfirmedUnpaid = cases
        .where((c) => c.liabilityConfirmed)
        .fold<double>(0.0, (s, c) => s + c.remainingObligation);
    final totalUnderReview = cases
        .where((c) => c.liabilityDecision == LiabilityDecision.pendingReview)
        .fold<double>(0.0, (s, c) => s + c.initialDiscrepancyAmount);

    return {
      'open_session': openSess?.toApiJson(),
      'sessions': sessions.map((e) => e.toApiJson()).toList(),
      'deposits': depRows.map((e) => CashierDepositModel.fromMap(e).toApiJson()).toList(),
      'expenses': expRows.map((e) {
        final cf = CashFlowModel.fromMap(e);
        return {
          'id': cf.id,
          'accountability_session_id': cf.accountabilitySessionId,
          'category': cf.category,
          'amount': cf.amount,
          'approval_status': cf.approvalStatus,
          'approved_by_name': cf.approvedByName,
          'rejection_reason': cf.rejectionReason,
          'evidence_photo_uuid': cf.evidencePhotoUuid,
          'evidence_hash': cf.evidenceHash,
          'note': cf.note,
          'date': cf.date.toIso8601String(),
        };
      }).toList(),
      'discrepancies': cases.map((e) => e.toApiJson()).toList(),
      'shortage_payments': payRows.map((e) => CashierShortagePaymentModel.fromMap(e).toApiJson()).toList(),
      'total_confirmed_obligation': totalConfirmedUnpaid,
      'total_under_investigation': totalUnderReview,
    };
  }

  /// Admin supervision dashboard data with date range, branch, cashier, deposit & settlement filters.
  Future<Map<String, dynamic>> getSupervisionReport({
    DateTime? start,
    DateTime? end,
    String? branchName,
    int? cashierId,
    String? depositStatus,
    String? settlementStatus,
  }) async {
    final db = await _dbHelper.database;
    final whereParts = <String>[];
    final args = <dynamic>[];
    if (start != null) {
      whereParts.add('opened_at >= ?');
      args.add(DateTime(start.year, start.month, start.day).toIso8601String());
    }
    if (end != null) {
      whereParts.add('opened_at <= ?');
      args.add(DateTime(end.year, end.month, end.day, 23, 59, 59, 999).toIso8601String());
    }
    if (branchName != null && branchName.trim().isNotEmpty && branchName != 'semua') {
      whereParts.add('branch_name = ?');
      args.add(branchName.trim());
    }
    if (cashierId != null) {
      whereParts.add('cashier_id = ?');
      args.add(cashierId);
    }
    if (depositStatus != null && depositStatus.isNotEmpty && depositStatus != 'semua') {
      whereParts.add('deposit_status = ?');
      args.add(depositStatus);
    }
    if (settlementStatus != null && settlementStatus.isNotEmpty && settlementStatus != 'semua') {
      whereParts.add('settlement_status = ?');
      args.add(settlementStatus);
    }

    final sessionRows = await db.query(
      'cashier_accountability_sessions',
      where: whereParts.isEmpty ? null : whereParts.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'opened_at DESC, id DESC',
    );
    final sessions =
        sessionRows.map((e) => CashierAccountabilitySessionModel.fromMap(e)).toList();

    final sessionIds = sessions.map((e) => e.id).whereType<int>().toList();
    List<CashierDepositModel> deposits = [];
    List<CashierDiscrepancyCaseModel> cases = [];
    List<CashierShortagePaymentModel> payments = [];
    List<CashFlowModel> pendingExpenses = [];

    if (sessionIds.isNotEmpty) {
      final ph = List.filled(sessionIds.length, '?').join(',');
      deposits = (await db.rawQuery(
        'SELECT * FROM cashier_deposits WHERE accountability_session_id IN ($ph) ORDER BY reported_at DESC, id DESC',
        sessionIds,
      ))
          .map((e) => CashierDepositModel.fromMap(e))
          .toList();

      cases = (await db.rawQuery(
        'SELECT * FROM cashier_discrepancy_cases WHERE accountability_session_id IN ($ph) ORDER BY created_at DESC, id DESC',
        sessionIds,
      ))
          .map((e) => CashierDiscrepancyCaseModel.fromMap(e))
          .toList();

      payments = (await db.rawQuery(
        'SELECT * FROM cashier_shortage_payments WHERE accountability_session_id IN ($ph) ORDER BY submitted_at DESC, id DESC',
        sessionIds,
      ))
          .map((e) => CashierShortagePaymentModel.fromMap(e))
          .toList();

      pendingExpenses = (await db.rawQuery(
        "SELECT * FROM cash_flows WHERE accountability_session_id IN ($ph) AND type = 'out' AND approval_status = 'pending_admin' ORDER BY date DESC, id DESC",
        sessionIds,
      ))
          .map((e) => CashFlowModel.fromMap(e))
          .toList();
    }

    // Also include global pending expenses that might predate filter boundary so Admin never misses them
    final allPendingExpenses = (await db.query(
      'cash_flows',
      where: "type = 'out' AND approval_status = 'pending_admin'",
      orderBy: 'date DESC, id DESC',
    ))
        .map((e) => CashFlowModel.fromMap(e))
        .toList();

    // Shared custody container rollup (shows combined balance per storage label without mixing per-cashier duties)
    final Map<String, Map<String, dynamic>> sharedStorageRollup = {};
    for (final s in sessions.where((e) => e.storageType == StorageContainerType.sharedStorage)) {
      final key = s.storageLabel;
      final entry = sharedStorageRollup.putIfAbsent(
        key,
        () => {
          'storageLabel': key,
          'cashiers': <String>{},
          'totalExpectedRemaining': 0.0,
          'totalPendingDeposits': 0.0,
          'openCount': 0,
        },
      );
      (entry['cashiers'] as Set<String>).add(s.cashierName);
      entry['totalExpectedRemaining'] =
          (entry['totalExpectedRemaining'] as double) + s.remainingRecognizedToDeposit;
      if (s.isOpen) entry['openCount'] = (entry['openCount'] as int) + 1;
    }

    final activeCashierCount = sessions.where((s) => s.isOpen).map((s) => s.cashierId).toSet().length;
    final openSessionCount = sessions.where((s) => s.isOpen).length;
    final closedSessionCount = sessions.where((s) => !s.isOpen).length;
    final totalExpectedToReceive =
        sessions.fold<double>(0.0, (sum, s) => sum + s.recognizedExpectedCash);
    final totalVerifiedReceived =
        sessions.fold<double>(0.0, (sum, s) => sum + s.adminVerifiedDeposit);
    final totalPendingConfirmation = deposits
        .where((d) => d.isPending)
        .fold<double>(0.0, (sum, d) => sum + d.reportedAmount);
    final totalUnverifiedExpenses =
        sessions.fold<double>(0.0, (sum, s) => sum + s.unverifiedCashExpenses);

    final totalShortage = cases
        .where((c) => c.discrepancyType == 'shortage')
        .fold<double>(0.0, (sum, c) => sum + c.initialDiscrepancyAmount);
    final totalSurplus = cases
        .where((c) => c.discrepancyType == 'surplus')
        .fold<double>(0.0, (sum, c) => sum + c.initialDiscrepancyAmount);
    final totalUnderInvestigation = cases
        .where((c) => c.liabilityDecision == LiabilityDecision.pendingReview)
        .fold<double>(0.0, (sum, c) => sum + c.initialDiscrepancyAmount);
    final totalConfirmedUnpaid = cases
        .where((c) => c.liabilityConfirmed)
        .fold<double>(0.0, (sum, c) => sum + c.remainingObligation);
    final totalSettledObligation = cases.fold<double>(
      0.0,
      (sum, c) => sum + (c.liabilityConfirmed ? c.paidAmount : c.adjustedAmount),
    );

    final branches = (await db.rawQuery(
      'SELECT DISTINCT branch_name FROM cashier_accountability_sessions ORDER BY branch_name ASC',
    ))
        .map((r) => (r['branch_name'] ?? '').toString())
        .where((b) => b.isNotEmpty)
        .toList();

    final evidencePhotos = await listEvidencePhotos(limit: 120);

    return {
      'sessions': sessions,
      'deposits': deposits,
      'cases': cases,
      'payments': payments,
      'pendingExpenses': pendingExpenses,
      'allPendingExpenses': allPendingExpenses,
      'evidencePhotos': evidencePhotos,
      'branches': branches,
      'sharedStorageRollup': sharedStorageRollup.values.toList(),
      'kpis': {
        'activeCashiers': activeCashierCount,
        'openSessions': openSessionCount,
        'closedSessions': closedSessionCount,
        'totalExpectedToReceive': totalExpectedToReceive,
        'totalVerifiedReceived': totalVerifiedReceived,
        'totalPendingConfirmation': totalPendingConfirmation,
        'totalUnverifiedExpenses': totalUnverifiedExpenses,
        'totalShortage': totalShortage,
        'totalSurplus': totalSurplus,
        'totalUnderInvestigation': totalUnderInvestigation,
        'totalConfirmedUnpaid': totalConfirmedUnpaid,
        'totalSettledObligation': totalSettledObligation,
      },
    };
  }

  /// Detailed timeline & breakdown for one session (transactions summary, flows, deposits, cases, events).
  Future<Map<String, dynamic>> getSessionDetail(int sessionId) async {
    final db = await _dbHelper.database;
    final sRow = (await db.query(
      'cashier_accountability_sessions',
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    ))
        .first;
    final session = CashierAccountabilitySessionModel.fromMap(sRow);

    final txRows = await db.query(
      'transactions',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'date DESC, id DESC',
    );
    final cfRows = await db.query(
      'cash_flows',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'date DESC, id DESC',
    );
    final depRows = await db.query(
      'cashier_deposits',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'reported_at DESC, id DESC',
    );
    final caseRows = await db.query(
      'cashier_discrepancy_cases',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'created_at DESC, id DESC',
    );
    final payRows = await db.query(
      'cashier_shortage_payments',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'submitted_at DESC, id DESC',
    );
    final evtRows = await db.query(
      'cashier_accountability_events',
      where: 'accountability_session_id = ?',
      whereArgs: [sessionId],
      orderBy: 'created_at DESC, id DESC',
    );

    return {
      'session': session,
      'transactions': txRows,
      'cashFlows': cfRows.map((e) => CashFlowModel.fromMap(e)).toList(),
      'deposits': depRows.map((e) => CashierDepositModel.fromMap(e)).toList(),
      'cases': caseRows.map((e) => CashierDiscrepancyCaseModel.fromMap(e)).toList(),
      'payments': payRows.map((e) => CashierShortagePaymentModel.fromMap(e)).toList(),
      'events': evtRows.map((e) => CashierAccountabilityEventModel.fromMap(e)).toList(),
    };
  }
}
