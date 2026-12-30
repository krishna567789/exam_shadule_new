import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';

import '../../services/capture_store.dart';
import '../../services/phone_copy.dart';
import '../../services/sync_ack.dart';
import '../models/pending_verification.dart';
import 'api_service.dart';
import 'storage_service.dart';

/// Encrypted submission files are the queue. Keep only metadata in memory
/// and read one payload at a time, including records from pre-upgrade Hive.
class VerifierSyncService extends GetxService {
  static VerifierSyncService get to => Get.find<VerifierSyncService>();
  late Box _legacy;
  final pending = <PendingVerification>[].obs;
  final isSyncing = false.obs;
  final queueError = false.obs;
  int get pendingCount => pending.length;
  StreamSubscription<List<ConnectivityResult>>? _connection;
  Timer? _timer;
  bool _again = false;

  Future<VerifierSyncService> init(Box box) async {
    _legacy = box;
    final scope = CaptureScope.verifier();
    if (scope.valid && VerifierStorageService.to.isLoggedIn()) {
      // Bind old unscoped records once to the installed verifier session.
      for (final key in box.keys.toList()) {
        final raw = box.get(key);
        if (raw is String)
          await box.put(key, {'scope': scope.key, 'record': raw});
      }
    }
    return this;
  }

  @override
  void onReady() {
    super.onReady();
    _connection = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((e) => e != ConnectivityResult.none)) syncAll();
    });
    _timer = Timer.periodic(const Duration(minutes: 2), (_) => syncAll());
  }

  bool get _loggedIn =>
      VerifierStorageService.to.isLoggedIn() &&
      (VerifierStorageService.to.getToken()?.isNotEmpty ?? false);

  Future<void> refreshSession() async {
    await syncAll();
  }

  Future<bool> isOnline() async {
    try {
      return (await Connectivity().checkConnectivity())
          .any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  void resetSession() {
    pending.clear();
    queueError.value = false;
  }

  /// Called only after the local commit. The first attempt uses /verify.
  /// Retries use /sync with the original clientSyncId.
  Future<bool> sendQueued(PendingVerification record) async {
    final result = await syncAll(directId: record.clientSyncId);
    return result.success > 0 &&
        !pending.any((r) => r.clientSyncId == record.clientSyncId) &&
        !queueError.value;
  }

  Future<SyncResult> syncAll({String? directId}) async {
    if (isSyncing.value || !_loggedIn) {
      if (isSyncing.value) _again = true;
      return SyncResult(success: 0, failed: 0, remaining: pending.length);
    }
    final scope = CaptureScope.verifier();
    if (!scope.valid)
      return SyncResult(success: 0, failed: 0, remaining: pending.length);
    bool active() => _loggedIn && CaptureScope.verifier().key == scope.key;
    isSyncing.value = true;
    int success = 0, failed = 0;
    bool offline = false;
    try {
      final store = await CaptureStore.instance;
      final jobs = <String, CaptureFolder?>{};
      final headers = <PendingVerification>[];
      bool unreadable = false;
      void add(Json row, CaptureFolder? folder) {
        final item = PendingVerification.fromJson(
            {...row, 'payload': <String, dynamic>{}});
        if (item.candidateId.isEmpty || item.clientSyncId.isEmpty)
          throw const FormatException();
        jobs[item.clientSyncId] = folder;
        headers.add(item);
      }

      for (final entry in _legacy.values.whereType<Map>()) {
        if (entry['scope'] != scope.key) continue;
        try {
          add(jsonDecode(entry['record']), null);
        } catch (_) {
          unreadable = true;
        }
      }
      await for (final f in store.queued(scope)) {
        try {
          final header = (await f.read('candidate'))?['header'];
          final row = header is Json ? header : await f.read('submission');
          if (row != null) add(row, f);
        } catch (_) {
          unreadable = true;
        }
      }
      if (!active()) return SyncResult(success: 0, failed: 0, remaining: 0);
      queueError.value = unreadable;
      headers.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      pending.assignAll(headers);
      offline = jobs.isNotEmpty && !await isOnline();
      if (!offline) {
        for (final item in headers) {
          if (!active()) break;
          final id = item.clientSyncId;
          final folder = jobs[id];
          try {
            final Json row = folder == null
                ? jsonDecode(_legacy.get(id)['record'])
                : (await folder.read('submission'))!;
            final payload = Json.from(row['payload']);
            if (payload['clientSyncId'] != id ||
                payload['candidateId'] != item.candidateId ||
                !active()) throw StateError('Changed session');
            // The phone folder is an extra copy. It must not hold up a sync.
            Future<void> copy(CopyState state) async {
              try {
                await PhoneCopy.verifier(scope, payload,
                        rollNo: item.rollNo, state: state)
                    .save(askPermission: false);
              } catch (_) {}
            }

            await copy(CopyState.pending);
            if (!active()) break;
            final direct = id == directId;
            final res = direct
                ? await VerifierApiService.to.post(
                    VerifierApiService.urlVerify(item.candidateId),
                    Json.from(payload)..remove('candidateId'))
                : await VerifierApiService.to.post(VerifierApiService.urlSync, {
                    'items': [payload]
                  });
            if (!acceptedSubmission(res.statusCode, res.body,
                bulkId: direct ? null : id)) {
              debugPrint('Verification not confirmed: '
                  '${submissionFailure(res.statusCode, res.body)}');
              failed++;
              continue;
            }
            // Mark first: acknowledging unlocks this candidate for recapture.
            await copy(CopyState.synced);
            if (folder == null) {
              await _legacy.delete(id);
            } else {
              await folder.acknowledge();
            }
            if (active()) pending.removeWhere((r) => r.clientSyncId == id);
            success++;
          } catch (_) {
            failed++;
          }
        }
      }
    } catch (_) {
      if (active()) queueError.value = true;
      failed++;
    } finally {
      isSyncing.value = false;
      if (_again) {
        _again = false;
        unawaited(syncAll());
      }
    }
    return SyncResult(
        success: success,
        failed: failed,
        remaining: pending.length,
        offline: offline);
  }

  @override
  void onClose() {
    _timer?.cancel();
    _connection?.cancel();
    super.onClose();
  }
}

class SyncResult {
  final int success;
  final int failed;
  final int remaining;
  final bool offline;
  SyncResult({
    required this.success,
    required this.failed,
    required this.remaining,
    this.offline = false,
  });

  bool get hadWork => success > 0 || failed > 0;
}
