import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'capture_store.dart';

/// Shown to staff as-is, so keep messages short and actionable.
class PhoneCopyException implements Exception {
  final String message;
  const PhoneCopyException(this.message);
  @override
  String toString() => message;
}

enum CopyState {
  draft,
  pending,
  synced,

  /// The server kept an earlier attendance. This capture is only on the phone.
  alreadyOnServer
}

/// One folder per login, one folder inside it per candidate:
///   Internal storage/SecureExam/`<Role>_<login id>`/`<roll number>`/
///     upload.json   the same JSON body that is sent to the server
///     live_photo, left_thumb, right_thumb   the images in that body
///     status.json   draft, pending, synced or alreadyOnServer
///
/// Android 11+ needs "All files access" for the top of internal storage. Until
/// that is given the same folders are kept in Documents/SecureExam.
///
/// These files are NOT encrypted and are never read back for an upload.
/// Drafts, the upload queue and retries keep using [CaptureStore].
class PhoneCopy {
  final CaptureScope scope;
  final String candidateId;
  final String rollNo;

  /// Identifies one submission. Empty while capturing.
  final String captureId;
  final CopyState state;

  /// The exact request body.
  final Json body;

  /// File name without extension -> base64, with or without a data URI prefix.
  final Map<String, String?> images;

  const PhoneCopy({
    required this.scope,
    required this.candidateId,
    required this.rollNo,
    required this.state,
    required this.body,
    required this.images,
    this.captureId = '',
  });

  /// [body] is the operator request: `{"attendance_data": [report]}`.
  factory PhoneCopy.operator(CaptureScope scope, Json student, Json body,
      {CopyState? state}) {
    final report = (body['attendance_data'] as List).single as Map;
    final submitted = student['attendanceStatus'] == true;
    return PhoneCopy(
      scope: scope,
      candidateId: (student['id'] ?? student['_id'] ?? '').toString(),
      rollNo: (student['rollNo'] ?? student['rollno'] ?? '').toString(),
      // Records made before capture IDs are told apart by their time.
      captureId: state == CopyState.draft
          ? ''
          : (student['captureId'] ?? student['attendanceTime'] ?? '')
              .toString(),
      state: state ??
          (!submitted
              ? CopyState.draft
              : student['syncStatus'] == true
                  ? CopyState.synced
                  : CopyState.pending),
      body: body,
      images: {
        'live_photo': report['photo']?.toString(),
        'left_thumb': report['left_thumbnail']?.toString(),
        'right_thumb': report['right_thumbnail']?.toString(),
      },
    );
  }

  /// [payload] is one item of the verifier request: `{"items": [payload]}`.
  factory PhoneCopy.verifier(CaptureScope scope, Json payload,
          {required String rollNo, required CopyState state}) =>
      PhoneCopy(
        scope: scope,
        candidateId: payload['candidateId'].toString(),
        rollNo: rollNo,
        captureId: state == CopyState.draft
            ? ''
            : payload['clientSyncId']?.toString() ?? '',
        state: state,
        body: {
          'items': [payload]
        },
        images: {
          'live_photo': payload['livePhoto']?.toString(),
          'left_thumb': payload['leftThumb']?.toString(),
          'right_thumb': payload['rightThumb']?.toString(),
        },
      );

  static const rootName = 'SecureExam';
  static Future<void> _queue = Future.value();

  /// Returns the candidate folder's path. Throws [PhoneCopyException].
  /// Saves run one at a time so a capture and a sync cannot mix their files.
  /// Only pass [askPermission] while the staff member is using the screen.
  Future<String> save({bool askPermission = true}) {
    final result = _queue.then((_) => _save(askPermission));
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<String> _save(bool askPermission) async {
    try {
      try {
        return await _writeAnywhere();
      } on FileSystemException {
        // Android 10 and older need permission. Android 11+ does not.
        if (askPermission &&
            Platform.isAndroid &&
            await Permission.storage.request().isGranted) {
          return await _writeAnywhere();
        }
        rethrow;
      }
    } on PhoneCopyException {
      rethrow;
    } catch (_) {
      throw const PhoneCopyException(
          'Phone folder not updated. Check free space and storage permission.');
    }
  }

  Future<String> _writeAnywhere() async {
    final volume = await _volume();
    if (volume == null) return _write(await getApplicationDocumentsDirectory());
    if (await _mainStorageAllowed()) {
      try {
        await _moveOldFolders(volume);
        return await _write(volume);
      } on FileSystemException catch (e) {
        if (e.osError?.errorCode == 28) rethrow; // No space left.
      }
    }
    return _write(Directory(p.join(volume.path, 'Documents')));
  }

  /// The top of internal storage, or null when this is not Android.
  static Future<Directory?> _volume() async {
    if (!Platform.isAndroid) return null;
    // <volume>/Android/data/<package>/files
    final own = (await getExternalStorageDirectory())?.path ?? '';
    final end = own.indexOf('/Android/');
    if (end <= 0) {
      throw const PhoneCopyException('Phone storage is not available.');
    }
    return Directory(own.substring(0, end));
  }

  static Future<bool> _mainStorageAllowed() async =>
      await Permission.manageExternalStorage.isGranted ||
      await Permission.storage.isGranted;

  /// False on Android 10 and older, where this permission does not exist.
  static Future<bool> canAskForMainStorage() async {
    if (!Platform.isAndroid) return false;
    final status = await Permission.manageExternalStorage.status;
    return status.isDenied || status.isPermanentlyDenied;
  }

  /// Opens the system setting. Returns the folder's path once allowed.
  static Future<String?> requestMainStorage() async {
    if (!await Permission.manageExternalStorage.request().isGranted) {
      return null;
    }
    final volume = await _volume();
    if (volume == null) return null;
    final moved = _queue.then((_) => _moveOldFolders(volume));
    _queue = moved.then((_) {}, onError: (_) {});
    await moved;
    return p.join(volume.path, rootName);
  }

  static bool _moved = false;
  static Future<void> _moveOldFolders(Directory volume) async {
    if (_moved) return;
    await mergeFolders(Directory(p.join(volume.path, 'Documents', rootName)),
        Directory(p.join(volume.path, rootName)));
    _moved = true;
  }

  /// Moves login and candidate folders. One that already exists in [to] stays
  /// where it is: nothing is overwritten or deleted.
  static Future<void> mergeFolders(Directory from, Directory to) async {
    if (!await from.exists()) return;
    await to.create(recursive: true);
    // Hide the images at the new place before the first one arrives.
    final hidden = File(p.join(to.path, '.nomedia'));
    if (!await hidden.exists()) await hidden.create();

    Future<void> move(Directory source, Directory target, int depth) async {
      for (final item in await source.list(followLinks: false).toList()) {
        if (item is! Directory) continue;
        final next = Directory(p.join(target.path, p.basename(item.path)));
        try {
          if (!await next.exists()) {
            await item.rename(next.path);
          } else if (depth == 0) {
            await move(item, next, 1);
            if (await item.list().isEmpty) await item.delete();
          }
        } on FileSystemException {
          // Leave this one in Documents. It is still a complete copy.
        }
      }
    }

    await move(from, to, 0);
    try {
      final left = await from.list(followLinks: false).toList();
      if (left.every((e) => e is File && p.basename(e.path) == '.nomedia')) {
        for (final e in left) {
          await e.delete();
        }
        await from.delete();
      }
    } on FileSystemException {
      // An empty folder may remain.
    }
  }

  Future<String> _write(Directory parent) async {
    final root = Directory(p.join(parent.path, rootName));
    await root.create(recursive: true);
    try {
      // Keep candidate photos and fingerprints out of the gallery.
      final hidden = File(p.join(root.path, '.nomedia'));
      if (!await hidden.exists()) await hidden.create();
    } on FileSystemException {
      // Already there from an earlier installation.
    }
    final role = scope.role.isEmpty
        ? 'User'
        : scope.role[0].toUpperCase() + scope.role.substring(1);
    final base = p.join(root.path, '${role}_${_safe(scope.user)}',
        _safe(rollNo.trim().isEmpty ? candidateId : rollNo));

    // Android does not let a reinstalled app change files of the previous
    // installation, and two exams can share a roll number. Neither may be
    // overwritten, so continue in the next free folder.
    FileSystemException? last;
    for (var n = 1; n <= 9; n++) {
      final folder = Directory(n == 1 ? base : '${base}_$n');
      try {
        await folder.create(recursive: true);
        final status = await _status(folder);
        if (status != null &&
            (status['candidateId'] != candidateId ||
                status['examId'] != scope.exam ||
                status['centerId'] != scope.center ||
                status['shiftId'] != scope.shift)) {
          continue;
        }
        await _update(folder, status);
        return folder.path;
      } on FileSystemException catch (e) {
        last = e;
        if (e.osError?.errorCode == 28) rethrow; // No space left.
      }
    }
    throw last ?? const FileSystemException('No usable folder');
  }

  Future<Json?> _status(Directory folder) async {
    final file = File(p.join(folder.path, 'status.json'));
    if (!await file.exists()) return null;
    try {
      return jsonDecode(await file.readAsString()) as Json;
    } on FormatException {
      return null;
    }
  }

  Future<void> _update(Directory folder, Json? old) async {
    final upload = File(p.join(folder.path, 'upload.json'));
    final same = captureId.isNotEmpty && old?['captureId'] == captureId;
    final text = jsonEncode(body);
    if (!same || !await upload.exists() || await upload.readAsString() != text) {
      // Recapturing after a submission keeps the submitted JSON beside it.
      if (!same &&
          old != null &&
          old['state'] != 'draft' &&
          await upload.exists()) {
        final stamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
        var target = File(p.join(folder.path, 'previous_$stamp.json'));
        for (var n = 2; await target.exists(); n++) {
          target = File(p.join(folder.path, 'previous_${stamp}_$n.json'));
        }
        await upload.rename(target.path);
      }
      await _replace(upload, utf8.encode(text));
      for (final entry in images.entries) {
        final bytes = _decode(entry.value);
        if (bytes == null) continue;
        final name = '${entry.key}.${_extension(bytes)}';
        await _replace(File(p.join(folder.path, name)), bytes);
      }
    } else if (old?['state'] == state.name) {
      return;
    }
    await _replace(
        File(p.join(folder.path, 'status.json')),
        utf8.encode(const JsonEncoder.withIndent('  ').convert({
          'candidateId': candidateId,
          'rollNo': rollNo,
          'examId': scope.exam,
          'centerId': scope.center,
          'shiftId': scope.shift,
          'captureId': captureId,
          'state': state.name,
          'updatedAt': DateTime.now().toIso8601String(),
        })));
  }

  /// A failed write leaves the previous complete file in place.
  static Future<void> _replace(File file, List<int> bytes) async {
    final tmp = File('${file.path}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  static Uint8List? _decode(String? raw) {
    // Server records can hold a URL here. There is no local image then.
    final text = raw?.trim() ?? '';
    if (text.isEmpty || text.startsWith('http')) return null;
    try {
      final bytes =
          base64Decode(text.split(',').last.replaceAll(RegExp(r'\s+'), ''));
      return bytes.isEmpty ? null : bytes;
    } on FormatException {
      return null; // The original text is still in upload.json.
    }
  }

  static String _extension(Uint8List b) {
    bool starts(List<int> magic) =>
        b.length >= magic.length &&
        Iterable.generate(magic.length).every((i) => b[i] == magic[i]);
    if (starts(const [0xFF, 0xD8])) return 'jpg';
    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'png';
    if (starts(const [0x42, 0x4D])) return 'bmp';
    return 'bin';
  }

  static String _safe(String value) {
    final name = value.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return name.isEmpty ? 'unknown' : name;
  }
}
