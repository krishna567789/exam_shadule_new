import 'dart:convert';

/// Why the server did not confirm a submission: HTTP status, its own message
/// and the response shape. Values other than flags, counts and messages are
/// left out so candidate data never reaches a log or the screen.
String submissionFailure(int httpStatus, String body) {
  String short(String s) => s.length > 300 ? '${s.substring(0, 300)}…' : s;
  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return 'HTTP $httpStatus, not a JSON response';
  }
  const text = {'message', 'msg', 'error', 'reason', 'status'};
  // The rejected record's own reason matters more than the summary.
  if (decoded is Map) {
    final data = decoded['data'] is Map ? decoded['data'] as Map : const {};
    for (final list in [
      for (final m in [decoded, data])
        for (final key in ['results', 'errors', 'failed']) m[key]
    ]) {
      if (list is! List) continue;
      for (final item in list.whereType<Map>()) {
        for (final key in [
          'errorReason',
          'error',
          'reason',
          'message',
          'msg'
        ]) {
          final value = item[key];
          if (value is String && value.trim().isNotEmpty) {
            return 'Server rejected it: ${short(value.trim())}';
          }
        }
      }
    }
  }
  String shape(dynamic v, [int depth = 0]) {
    if (v is Map) {
      if (depth > 3) return '{…}';
      return '{${v.entries.map((e) {
        final show = e.value is String && text.contains(e.key);
        return '${e.key}: ${show ? e.value : shape(e.value, depth + 1)}';
      }).join(', ')}}';
    }
    if (v is List) {
      return v.isEmpty ? '[]' : '[${v.length}× ${shape(v.first, depth + 1)}]';
    }
    if (v is bool || v == null) return '$v';
    if (v is num) return v.abs() < 1000 ? '$v' : 'number';
    return 'text';
  }

  return 'HTTP $httpStatus ${short(shape(decoded))}';
}

/// The server already holds this candidate's attendance and will refuse every
/// retry. It keeps its own record: the refused capture is NOT stored there.
bool attendanceAlreadyRecorded(int httpStatus, String body) {
  if (httpStatus != 200 && httpStatus != 201 && httpStatus != 409) return false;
  try {
    final decoded = jsonDecode(body);
    final results = decoded is Map ? decoded['results'] : null;
    // One record per request. Do not apply one record's answer to another.
    if (results is! List || results.length != 1 || results.single is! Map) {
      return false;
    }
    return RegExp(r'attendance has already been (completed|recorded|marked)',
            caseSensitive: false)
        .hasMatch(results.single['errorReason']?.toString() ?? '');
  } catch (_) {
    return false;
  }
}

/// Never treat a proxy HTML page, malformed JSON, or a partial failure
/// returned with HTTP 200 as a receipt.
bool acceptedSubmission(int httpStatus, String body, {String? bulkId}) {
  if (httpStatus != 200 && httpStatus != 201) return false;
  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return false;
  }
  if (decoded is! Map || decoded.isEmpty) return false;
  final data = decoded['data'] is Map ? decoded['data'] as Map : decoded;
  // Attendance reply. One record per request, so the counts are decisive.
  final summary = decoded['summary'];
  if (bulkId == null && summary is Map && summary['failed'] is int) {
    int count(String key) => summary[key] is int ? summary[key] as int : 0;
    return count('failed') == 0 &&
        count('synced') + count('already_synced') == 1;
  }
  for (final m in [decoded, data]) {
    for (final field in ['success', 'status', 'ok']) {
      final value = m[field]?.toString().toLowerCase();
      if (const ['false', '0', 'error', 'failed', 'failure', 'rejected']
          .contains(value)) return false;
    }
    for (final key in [
      'failed',
      'errors',
      'error',
      'failedCount',
      'failures'
    ]) {
      final v = m[key];
      if (v == null ||
          v == 0 ||
          v == false ||
          v == '' ||
          v == '0' ||
          (v is List && v.isEmpty) ||
          (v is Map && v.isEmpty)) continue;
      return false;
    }
  }
  if (bulkId != null) {
    for (final name in [
      'synced',
      'duplicates',
      'duplicate',
      'alreadySynced',
      'already_synced'
    ]) {
      final result = data[name];
      if (result is List &&
          result
              .any((e) => e is Map ? e['clientSyncId'] == bulkId : e == bulkId))
        return true;
    }
    // Only one item per request. Require a positive, unambiguous count.
    return data['synced'] == 1 || data['duplicates'] == 1;
  }
  return [decoded, data].any((m) =>
      m['status'] == true ||
      m['success'] == true ||
      m['ok'] == true ||
      m['status'] == 'success' ||
      m['id'] != null ||
      m['_id'] != null ||
      m['insertedCount'] == 1 ||
      m['updatedCount'] == 1);
}
