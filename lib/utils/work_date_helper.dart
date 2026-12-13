/// Store-timezone-aware calendar `work_date` & shift lateness helpers.
///
/// Always formats calendar dates (`YYYY-MM-DD`) in the configured store wall-clock
/// timezone rather than raw UTC, preventing early-morning shifts (e.g. 00:00–06:59 WIB)
/// from drifting onto the previous UTC date.
class WorkDateHelper {
  WorkDateHelper._();

  static const String autoOffsetSetting = 'auto';

  /// Parses `store_utc_offset_minutes` from `store_settings`.
  /// Returns `null` when `'auto'` (use device local timezone).
  static int? parseUtcOffsetMinutes(String? raw) {
    final trimmed = (raw ?? '').trim().toLowerCase();
    if (trimmed.isEmpty || trimmed == autoOffsetSetting) return null;
    final parsed = int.tryParse(trimmed);
    if (parsed == null) return null;
    if (parsed < -720 || parsed > 840) return null;
    return parsed;
  }

  /// Converts [dt] into a wall-clock [DateTime] representing local time at the store.
  static DateTime toStoreWallClock(
    DateTime dt, {
    int? storeUtcOffsetMinutes,
  }) {
    if (storeUtcOffsetMinutes == null) {
      final local = dt.isUtc ? dt.toLocal() : dt;
      return DateTime(
        local.year,
        local.month,
        local.day,
        local.hour,
        local.minute,
        local.second,
        local.millisecond,
        local.microsecond,
      );
    }
    final shifted = dt.toUtc().add(Duration(minutes: storeUtcOffsetMinutes));
    return DateTime(
      shifted.year,
      shifted.month,
      shifted.day,
      shifted.hour,
      shifted.minute,
      shifted.second,
      shifted.millisecond,
      shifted.microsecond,
    );
  }

  /// Current store wall-clock [DateTime].
  static DateTime storeNow({int? storeUtcOffsetMinutes, DateTime? now}) {
    return toStoreWallClock(
      now ?? DateTime.now(),
      storeUtcOffsetMinutes: storeUtcOffsetMinutes,
    );
  }

  /// Formats a wall-clock [DateTime] as `YYYY-MM-DD`.
  static String formatYmd(DateTime wallClock) {
    final y = wallClock.year.toString().padLeft(4, '0');
    final m = wallClock.month.toString().padLeft(2, '0');
    final d = wallClock.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Resolves `work_date` (`YYYY-MM-DD`) in store timezone for [dt].
  static String resolveWorkDate(
    DateTime dt, {
    int? storeUtcOffsetMinutes,
  }) {
    return formatYmd(
      toStoreWallClock(dt, storeUtcOffsetMinutes: storeUtcOffsetMinutes),
    );
  }

  /// Safely parses an ISO timestamp string and converts it to store wall-clock.
  static DateTime? tryParseStoreWallClock(
    String? raw, {
    int? storeUtcOffsetMinutes,
  }) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) return null;
    return toStoreWallClock(parsed, storeUtcOffsetMinutes: storeUtcOffsetMinutes);
  }

  /// Parses `'YYYY-MM-DD'` back to midnight wall-clock [DateTime].
  static DateTime? parseWorkDate(String? workDate) {
    final clean = (workDate ?? '').trim();
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(clean)) return null;
    final parts = clean.split('-');
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static String previousWorkDate(String workDate) {
    final parsed = parseWorkDate(workDate);
    if (parsed == null) return workDate;
    return formatYmd(DateTime(parsed.year, parsed.month, parsed.day - 1));
  }

  static String nextWorkDate(String workDate) {
    final parsed = parseWorkDate(workDate);
    if (parsed == null) return workDate;
    return formatYmd(DateTime(parsed.year, parsed.month, parsed.day + 1));
  }

  /// Evaluates lateness against [shiftStartHour] (e.g. `'08:00'`) with optional [graceMinutes].
  ///
  /// When arriving after `scheduledStart + graceMinutes`, [lateMinutes] captures full
  /// minutes elapsed since `scheduledStart` (matching standard Indonesian HR tardiness rules).
  static ({bool isLate, int lateMinutes}) evaluateLateness({
    required DateTime effectiveTimestamp,
    required String shiftStartHour,
    int graceMinutes = 0,
    int? storeUtcOffsetMinutes,
    String? workDateOverride,
  }) {
    final wall = toStoreWallClock(
      effectiveTimestamp,
      storeUtcOffsetMinutes: storeUtcOffsetMinutes,
    );
    final workDateBase = workDateOverride != null
        ? parseWorkDate(workDateOverride)
        : DateTime(wall.year, wall.month, wall.day);
    if (workDateBase == null) {
      return (isLate: false, lateMinutes: 0);
    }

    final parts = shiftStartHour.trim().split(':');
    final hour = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 8).clamp(0, 23) : 8;
    final min = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0).clamp(0, 59) : 0;

    final scheduledStart = DateTime(
      workDateBase.year,
      workDateBase.month,
      workDateBase.day,
      hour,
      min,
    );
    final graceDeadline = scheduledStart.add(Duration(minutes: graceMinutes.clamp(0, 180)));

    if (wall.isAfter(graceDeadline)) {
      final diff = wall.difference(scheduledStart).inMinutes;
      return (isLate: true, lateMinutes: diff < 1 ? 1 : diff);
    }
    return (isLate: false, lateMinutes: 0);
  }
}
