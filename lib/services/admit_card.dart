import 'dart:convert';

/// Barcode values are identifiers only. Do not follow a scanned URL or trust the
/// name, status or biometrics printed on a card.
class AdmitCard {
  final Map<String, String> fields;
  AdmitCard._(this.fields);

  static const _keys = {
    'id': 'id',
    'candidateid': 'id',
    'studentid': 'studentId',
    'rollno': 'rollNo',
    'rollnumber': 'rollNo',
    'roll': 'rollNo',
    'applicationid': 'applicationId',
    'applicationno': 'applicationId',
    'userid': 'applicationId',
    'registrationno': 'registrationNo',
    'registrationnumber': 'registrationNo',
    'registrationid': 'registrationNo',
    'regno': 'registrationNo',
    'regnumber': 'registrationNo',
    'regnno': 'registrationNo',
    'barcode': 'barcode',
    'examid': 'examId',
    'centerid': 'centerId',
    'shiftid': 'shiftId',
  };
  static final _identifier = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._/-]{0,127}$');
  static const invalid =
      FormatException('No valid candidate ID or roll number in this barcode.');
  static String _normalize(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s_-]'), '');

  static final _photoFile = RegExp(
      r'^(?:photo|thumb|thumbnail|signature)\.(?:jpe?g|jfif|png|webp)$',
      caseSensitive: false);
  static final _registrationFolder = RegExp(r'^\d{13}$');

  /// Some assigned rosters have no registration column. Their reference photo
  /// and thumbnail paths use /<registration number>/photo.jpg. Read only the
  /// complete parent segment, never a substring, query string or local path.
  static String registrationNumber(Map row) {
    for (final key in const [
      'registrationNo',
      'registrationNumber',
      'registrationId',
      'regNo',
      'regNumber',
      'regnNo',
      'registration_no',
      'registration_number',
      'reg_no'
    ]) {
      final value = row[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value.toLowerCase() != 'null') return value;
    }
    final numbers = <String>{};
    for (final key in const [
      'photo',
      'photoUrl',
      'thumbnail',
      'thumbnailUrl'
    ]) {
      final url = row[key];
      if (url is! String ||
          url.length > 4096 ||
          !(url.startsWith('https://') || url.startsWith('http://'))) {
        continue;
      }
      final uri = Uri.tryParse(url);
      if (uri == null || uri.host.isEmpty || uri.pathSegments.length < 2) {
        continue;
      }
      final parts = uri.pathSegments;
      final number = parts[parts.length - 2];
      if (_photoFile.hasMatch(parts.last) &&
          _registrationFolder.hasMatch(number)) {
        numbers.add(number);
      }
    }
    return numbers.length == 1 ? numbers.single : '';
  }

  factory AdmitCard.parse(String value) {
    final raw = value.trim();
    if (raw.isEmpty || raw.length > 4096) throw invalid;
    final fields = <String, String>{};
    void add(String key, dynamic v) {
      final name = _keys[_normalize(key)];
      if (name == null) return;
      if (v is! String && v is! int) throw invalid;
      final id = v.toString().trim();
      if (!_identifier.hasMatch(id) ||
          id.contains('..') ||
          (fields.containsKey(name) && fields[name] != id)) {
        throw invalid;
      }
      fields[name] = id;
    }

    if (raw.startsWith('{')) {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      data.forEach(add);
      for (final key in ['candidate', 'student', 'data']) {
        if (data[key] is Map<String, dynamic>) {
          (data[key] as Map<String, dynamic>).forEach(add);
        }
      }
    } else if (RegExp(r'^https?://', caseSensitive: false).hasMatch(raw)) {
      final uri = Uri.tryParse(raw);
      if (uri == null || uri.host.isEmpty) throw invalid;
      uri.queryParametersAll.forEach((k, values) {
        for (final v in values) {
          add(k, v);
        }
      });
      final parts = uri.pathSegments.where((e) => e.isNotEmpty).toList();
      if (parts.length >= 2 &&
          const [
            'candidate',
            'candidates',
            'student',
            'students',
            'admit-card',
            'admitcard'
          ].contains(parts[parts.length - 2].toLowerCase())) {
        add('id', parts.last);
      }
    } else if (raw.contains(RegExp(r'[:=]'))) {
      for (final part in raw.split(RegExp(r'[&|;,\n]'))) {
        final pair = part.split(RegExp(r'[:=]'));
        if (pair.length == 2) add(pair.first, pair.last);
      }
    } else {
      add('id', raw);
      return AdmitCard._({'any': fields['id']!});
    }
    if (!fields.keys.any(const {
      'id',
      'studentId',
      'rollNo',
      'applicationId',
      'registrationNo',
      'barcode'
    }.contains)) {
      throw invalid;
    }
    return AdmitCard._(fields);
  }

  // An explicit ID must agree with every other supplied identifier.
  bool matches(Map row) {
    String read(String key) {
      if (key == 'registrationNo') return registrationNumber(row);
      if (key == 'barcode') {
        return (row['barcode'] ?? row['barCode'] ?? row['barcodeValue'] ?? '')
            .toString()
            .trim();
      }
      if (key == 'applicationId') {
        return (row[key] ?? row['userId'] ?? '').toString().trim();
      }
      return (row[key] ??
              (key == 'id'
                  ? row['_id'] ?? row['candidateId']
                  : key == 'rollNo'
                      ? row['rollno']
                      : null) ??
              '')
          .toString()
          .trim();
    }

    if (read('id').isEmpty) return false;
    return fields.entries.every((e) {
      if (e.key == 'any') {
        return [
          'id',
          'studentId',
          'rollNo',
          'applicationId',
          'barcode',
          'registrationNo'
        ].any((k) => read(k) == e.value);
      }
      // The enrollment API uses the roster's id as studentId.
      if (e.key == 'studentId' && read('studentId').isEmpty) {
        return read('id') == e.value;
      }
      return read(e.key) == e.value;
    });
  }

  T? find<T>(Iterable<T> rows, Map Function(T) identity) {
    final found = rows.where((row) => matches(identity(row))).take(2).toList();
    if (found.length > 1) {
      throw const FormatException(
          'Multiple matches. Check the roll number and use manual search.');
    }
    return found.firstOrNull;
  }
}
