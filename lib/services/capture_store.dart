import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../verifier/services/storage_service.dart';
import 'storage_service.dart';

typedef Json = Map<String, dynamic>;

/// The API's time format: UTC with milliseconds, 2026-12-27T09:00:00.000Z.
String utcTime(DateTime time) => DateTime.fromMillisecondsSinceEpoch(
        time.millisecondsSinceEpoch,
        isUtc: true)
    .toIso8601String();

/// When the last of these parts was captured, or null without a saved time.
/// Submitting or syncing later never changes it.
String? lastCaptureTime(Iterable<Json?> parts) {
  final times = parts
      .map((part) => DateTime.tryParse(part?['capturedAt']?.toString() ?? ''))
      .whereType<DateTime>()
      .toList()
    ..sort();
  return times.isEmpty ? null : utcTime(times.last);
}

String _hash(String value) => sha256.convert(utf8.encode(value)).toString();

/// Include the assignment in both the storage path and authenticated data.
/// A logout removes credentials, never a queued submission.
class CaptureScope {
  final String role;
  final String user;
  final String exam;
  final String center;
  final String shift;
  CaptureScope(this.role, this.user, this.exam, this.center, [this.shift = '']);
  String get key => _hash(jsonEncode([role, user, exam, center, shift]));
  bool get valid => user.isNotEmpty && exam.isNotEmpty && center.isNotEmpty;

  static String _first(String? id, String? fallback) =>
      id?.trim().isNotEmpty == true ? id!.trim() : fallback?.trim() ?? '';

  factory CaptureScope.operator() {
    final s = StorageService.to;
    return CaptureScope(
        'operator',
        _first(s.getLoginOperatorId(),
            s.getString(StorageService.keyOperatorIdDb)),
        _first(s.getString('exam_id'), s.getString(StorageService.keyExamName)),
        _first(s.getString('center_id'),
            s.getString(StorageService.keyCenterCode)),
        _first(s.getString('shift_id'), s.getString(StorageService.keyShift)));
  }
  factory CaptureScope.verifier() {
    final s = VerifierStorageService.to;
    return CaptureScope(
        'verifier',
        s.getVerifierId() ?? '',
        _first(s.getString(VerifierStorageService.keyExamId),
            s.getString(VerifierStorageService.keyExamCode)),
        _first(s.getString(VerifierStorageService.keyCenterId),
            s.getString(VerifierStorageService.keyCenterCode)));
  }

  bool accepts(Map row) {
    bool agrees(String k, String v) {
      final field = row[k]?.toString().trim() ?? '';
      return field.isEmpty || field == v;
    }

    return valid &&
        agrees('examId', exam) &&
        agrees('centerId', center) &&
        (shift.isEmpty || agrees('shiftId', shift));
  }
}

/// Only the small random key goes in secure storage. The encrypted records
/// live in app-private storage (not cache, Downloads or the photo gallery).
class CaptureStore {
  final Directory root;
  final SecretKey _key;
  final _cipher = AesGcm.with256bits();
  CaptureStore(this.root, this._key);

  static Future<CaptureStore>? _instance;
  static Future<CaptureStore> get instance => _instance ??= _open();
  static Future<CaptureStore> _open() async {
    try {
      const vault =
          FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: false));
      const name = 'exam_capture_key_v1';
      final root = Directory(p.join(
          (await getApplicationSupportDirectory()).path, 'biometric_v1'));
      var encoded = await vault.read(key: name);
      if (encoded == null) {
        if (await root.exists() && !await root.list().isEmpty) {
          throw StateError('Device key unavailable. Existing files retained.');
        }
        encoded = base64Encode(
            await (await AesGcm.with256bits().newSecretKey()).extractBytes());
        await vault.write(key: name, value: encoded);
        if (await vault.read(key: name) != encoded)
          throw StateError('Key save failed');
      }
      return CaptureStore(root, SecretKey(base64Decode(encoded)));
    } catch (_) {
      _instance = null;
      rethrow;
    }
  }

  Directory _folder(CaptureScope scope) {
    if (!scope.valid) throw StateError('Missing exam assignment');
    return Directory(p.join(root.path, scope.key));
  }

  Future<void> _write(File file, String context, Json value) async {
    final bytes = await _cipher.encrypt(utf8.encode(jsonEncode(value)),
        secretKey: _key, aad: utf8.encode(context));
    await file.parent.create(recursive: true);
    // A failed/torn write leaves the previous committed file intact.
    final tmp = File('${file.path}.${const Uuid().v4()}.tmp');
    try {
      await tmp.writeAsBytes(bytes.concatenation(), flush: true);
      await tmp.rename(file.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<Json?> _read(File file, String context) async {
    if (!await file.exists()) return null;
    return _decode(await file.readAsBytes(), context);
  }

  Future<Json> _decode(List<int> encrypted, String context) async {
    final sealed =
        SecretBox.fromConcatenation(encrypted, nonceLength: 12, macLength: 16);
    final bytes = await _cipher.decrypt(sealed,
        secretKey: _key, aad: utf8.encode(context));
    return jsonDecode(utf8.decode(bytes)) as Json;
  }

  /// Read legacy rows as-is. New Hive rows contain a second encrypted copy
  /// so a missing folder file cannot silently discard an offline submission.
  Future<Json> operatorRecord(CaptureScope scope, Map row) async {
    final backup = row['captureBackup'];
    if (backup == null) return Json.from(row);
    if (row['captureScope'] != scope.key) throw StateError('Wrong session');
    final f = folder(scope, (row['id'] ?? row['_id']).toString());
    final data =
        await _decode((backup as List).cast<int>(), f._context('submission'));
    if (data['captureId'] != row['captureId'])
      throw StateError('Wrong capture');
    return {
      ...data,
      'syncStatus': row['syncStatus'],
      'syncFailed': row['syncFailed']
    };
  }

  Future<void> cacheRoster(CaptureScope scope, List<Json> rows) => _write(
      File(p.join(_folder(scope).path, 'roster.bin')),
      scope.key,
      {'rows': rows});

  Future<List<Json>> roster(CaptureScope scope) async {
    final data =
        await _read(File(p.join(_folder(scope).path, 'roster.bin')), scope.key);
    return (data?['rows'] as List? ?? []).cast<Json>();
  }

  CaptureFolder folder(CaptureScope scope, String id) {
    if (id.trim().isEmpty) throw StateError('Candidate ID is required');
    return CaptureFolder._(
        this, scope.key, Directory(p.join(_folder(scope).path, _hash(id))));
  }

  Future<CaptureFolder> begin(CaptureScope scope, Json identity) async {
    if (!scope.accepts(identity)) throw StateError('Wrong assignment');
    final f = folder(scope, identity['id'] as String);
    final existing = await f.read('candidate');
    if (existing == null) {
      await f._save('candidate',
          {...identity, 'startedAt': DateTime.now().toUtc().toIso8601String()});
    } else if (existing['id'] != identity['id'] ||
        existing['rollNo'] != identity['rollNo']) {
      throw StateError('Candidate identity has changed');
    }
    return f;
  }

  Stream<CaptureFolder> queued(CaptureScope scope) async* {
    final dir = _folder(scope);
    if (!await dir.exists()) return;
    await for (final sub in dir.list(followLinks: false)) {
      if (sub is Directory) {
        final f = CaptureFolder._(this, scope.key, sub);
        if (await f.pending) yield f;
      }
    }
  }

  Future<bool> hasQueued(CaptureScope scope) async {
    if (!scope.valid) return false;
    await for (final _ in queued(scope)) {
      return true;
    }
    return false;
  }

  /// Capture / clientSync IDs already acknowledged by the server for [scope].
  /// Reads only `submitted-*` folders so lost local list flags can be repaired
  /// without re-uploading accepted records.
  Future<Set<String>> submittedCaptureIds(CaptureScope scope,
      {String? candidateId}) async {
    final ids = <String>{};
    if (!scope.valid) return ids;
    final dir = _folder(scope);
    if (!await dir.exists()) return ids;
    if (candidateId != null && candidateId.trim().isNotEmpty) {
      ids.addAll(await folder(scope, candidateId).submittedIds());
      return ids;
    }
    await for (final sub in dir.list(followLinks: false)) {
      if (sub is! Directory) continue;
      final f = CaptureFolder._(this, scope.key, sub);
      ids.addAll(await f.submittedIds());
    }
    return ids;
  }

  /// Imports a validated pending copy recovered from internal storage into the
  /// encrypted atomic queue. Never overwrites an already queued capture.
  Future<CaptureFolder> importQueued(
      CaptureScope scope, Json identity, Json record) async {
    if (!scope.accepts(identity)) throw StateError('Wrong assignment');
    final id = (identity['id'] ?? '').toString().trim();
    if (id.isEmpty) throw StateError('Candidate ID is required');
    final f = folder(scope, id);
    if (await f.pending) return f;
    final existing = await f.read('candidate');
    if (existing == null) {
      await f._save('candidate', {
        ...identity,
        'startedAt': DateTime.now().toUtc().toIso8601String(),
        'recoveredFromPhoneCopy': true,
      });
    } else if (existing['id'] != identity['id']) {
      throw StateError('Candidate identity has changed');
    }
    await f.submit(record);
    return f;
  }
}

class CaptureFolder {
  final CaptureStore _store;
  final String _scope;
  final Directory _dir;
  CaptureFolder._(this._store, this._scope, this._dir);
  Directory get _active => Directory(p.join(_dir.path, 'active'));
  String _context(String key) => '$_scope/${p.basename(_dir.path)}/$key';
  File _file(String key) {
    if (!const {
      'candidate',
      'photo',
      'left',
      'right',
      'manual',
      'submission',
      'reference'
    }.contains(key)) {
      throw ArgumentError.value(key);
    }
    return File(
        p.join(key == 'reference' ? _dir.path : _active.path, '$key.bin'));
  }

  Future<Json?> read(String key) => _store._read(_file(key), _context(key));
  Future<void> _save(String key, Json value) =>
      _store._write(_file(key), _context(key), value);
  Future<bool> get pending => _file('submission').exists();
  Future<void> cacheReference(Json data) => _save('reference', data);

  /// Returns the part as saved, with the time of this capture.
  Future<Json> savePart(String part, Json value) async {
    if (!const {'left', 'right', 'photo'}.contains(part) || await pending) {
      throw StateError('Finish pending sync before recapturing.');
    }
    final saved = {...value, 'capturedAt': utcTime(DateTime.now())};
    await _save(part, saved);
    return saved;
  }

  /// Manual mode and remarks survive an app restart like any other step.
  Future<void> saveManual(Json value) async {
    if (await pending) throw StateError('Already queued');
    await _save('manual', value);
  }

  /// The submission file itself is the durable queue entry. A draft with only
  /// one finger can never be uploaded by the background worker.
  Future<void> submit(Json record) async {
    if (await pending) throw StateError('Already queued');
    if (record.containsKey('clientSyncId')) {
      // Populate the small queue header first. Only submission.bin commits it.
      // Listing many offline captures should not decode megabytes of images.
      final candidate = await read('candidate');
      if (candidate == null) throw StateError('Missing local identity');
      await _save('candidate',
          {...candidate, 'header': Json.from(record)..remove('payload')});
    }
    await _save('submission', record);
  }

  Future<Json> operatorRow(Json student) async {
    final summary = Json.from(student);
    for (final field in [
      'leftThumbBase64',
      'rightThumbBase64',
      'livePhotoBase64',
      'biometricData',
      'biometricTemplate'
    ]) {
      summary.remove(field);
    }
    summary['captureBackup'] = await _file('submission').readAsBytes();
    return summary;
  }

  /// One atomic directory rename retires the item from the outbox and keeps
  /// both original captures and the exact submission available on the device.
  Future<void> acknowledge() async {
    await _active.rename(p.join(_dir.path, 'submitted-${const Uuid().v4()}'));
  }

  /// Reads capture/clientSync IDs from already-acknowledged `submitted-*`
  /// directories for this candidate without modifying them.
  Future<Set<String>> submittedIds() async {
    final ids = <String>{};
    if (!await _dir.exists()) return ids;
    await for (final entry in _dir.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (!name.startsWith('submitted-')) continue;
      try {
        final candFile = File(p.join(entry.path, 'candidate.bin'));
        if (await candFile.exists()) {
          final cand = await _store._read(candFile, _context('candidate'));
          final header = cand?['header'];
          if (header is Map) {
            final cid = (header['clientSyncId'] ?? header['captureId'] ?? '')
                .toString()
                .trim();
            if (cid.isNotEmpty) {
              ids.add(cid);
              continue;
            }
          }
        }
        final subFile = File(p.join(entry.path, 'submission.bin'));
        if (await subFile.exists()) {
          final sub = await _store._read(subFile, _context('submission'));
          final cid = (sub?['clientSyncId'] ?? sub?['captureId'] ?? '')
              .toString()
              .trim();
          if (cid.isNotEmpty) ids.add(cid);
        }
      } catch (_) {
        // Ignore an unreadable archive folder; never break sync reconciliation.
      }
    }
    return ids;
  }
}
