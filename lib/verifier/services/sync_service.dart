import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:intl/intl.dart';

import '../../services/capture_store.dart';
import '../../services/phone_copy.dart';
import '../../services/sync_ack.dart';
import '../controller/candidates_controller.dart';
import '../controller/dashboard_controller.dart';
import '../models/pending_verification.dart';
import 'api_service.dart';
import 'storage_service.dart';

/// Encrypted submission files are the queue. Keep only metadata in memory
/// and read one payload at a time, including records from pre-upgrade Hive.
class VerifierSyncService extends GetxService with WidgetsBindingObserver {
  static VerifierSyncService get to => Get.find<VerifierSyncService>();
  late Box _legacy;
  final pending = <PendingVerification>[].obs;
  final isSyncing = false.obs;
  final queueError = false.obs;
  final lastSyncTime = ''.obs;
  final lastSyncError = ''.obs;
  final itemErrors = <String, String>{}.obs;
  final recoveredCount = 0.obs;
  int get pendingCount => pending.length;
  StreamSubscription<List<ConnectivityResult>>? _connection;
  Timer? _timer;
  bool _again = false;
  bool _againIgnoreBackoff = false;
  int _consecutiveFailures = 0;
  DateTime? _nextRetryAt;
  bool _observerAttached = false;

  Future<VerifierSyncService> init(Box box) async {
    _legacy = box;
    final scope = CaptureScope.verifier();
    if (scope.valid && VerifierStorageService.to.isLoggedIn()) {
      await _bindLegacyIfNeeded(scope);
    }
    return this;
  }

  Future<void> _bindLegacyIfNeeded(CaptureScope scope) async {
    if (!scope.valid || !VerifierStorageService.to.isLoggedIn()) return;
    // Bind old unscoped records once to the installed verifier session.
    for (final key in _legacy.keys.toList()) {
      final raw = _legacy.get(key);
      if (raw is String) {
        await _legacy.put(key, {'scope': scope.key, 'record': raw});
      }
    }
  }

  @override
  void onReady() {
    super.onReady();
    try {
      WidgetsBinding.instance.addObserver(this);
      _observerAttached = true;
    } catch (_) {}
    _connection = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((e) => e != ConnectivityResult.none)) {
        syncAll(ignoreBackoff: true);
      }
    });
    _timer = Timer.periodic(
        const Duration(minutes: 2), (_) => syncAll(respectBackoff: true));
    if (_loggedIn) {
      unawaited(syncAll(ignoreBackoff: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _loggedIn) {
      syncAll(ignoreBackoff: true);
    }
  }

  bool get _loggedIn =>
      VerifierStorageService.to.isLoggedIn() &&
      (VerifierStorageService.to.getToken()?.isNotEmpty ?? false);

  Future<void> refreshSession() async {
    await syncAll(ignoreBackoff: true);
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
    lastSyncError.value = '';
    itemErrors.clear();
    recoveredCount.value = 0;
    _consecutiveFailures = 0;
    _nextRetryAt = null;
  }

  String _formatClock(DateTime dt) => DateFormat('hh:mm a').format(dt);

  /// Called only after the local commit. The first attempt uses /verify.
  /// Retries use /sync with the original clientSyncId.
  Future<bool> sendQueued(PendingVerification record) async {
    final result =
        await syncAll(directId: record.clientSyncId, ignoreBackoff: true);
    return result.success > 0 &&
        !pending.any((r) => r.clientSyncId == record.clientSyncId) &&
        !queueError.value;
  }

  Future<int> _reconcilePhoneCopies({
    required CaptureStore store,
    required CaptureScope scope,
    required Map<String, CaptureFolder?> jobs,
    required List<PendingVerification> headers,
    required void Function(Json row, CaptureFolder? folder) add,
    required bool Function() active,
  }) async {
    int recovered = 0;
    final submittedIds = await store.submittedCaptureIds(scope);
    if (!active()) return 0;
    final copies = await PhoneCopy.scanMatchingCopies(scope);
    if (!active()) return 0;

    for (final copy in copies) {
      if (!active()) break;
      if (copy.state != CopyState.pending) continue;
      if (submittedIds.contains(copy.captureId)) {
        await copy.markState(CopyState.synced);
        continue;
      }
      if (jobs.containsKey(copy.captureId)) continue;
      final list = copy.body['items'];
      if (list is! List || list.length != 1 || list.single is! Map) continue;
      final payload = Map<String, dynamic>.from(list.single as Map);
      if ((payload['candidateId'] ?? '').toString() != copy.candidateId ||
          (payload['clientSyncId'] ?? '').toString() != copy.captureId) {
        continue;
      }
      final recordJson = <String, dynamic>{
        'clientSyncId': copy.captureId,
        'candidateId': copy.candidateId,
        'rollNo': copy.rollNo,
        'candidateName':
            (payload['candidateName'] ?? payload['name'] ?? copy.rollNo)
                .toString(),
        'verificationStatus':
            (payload['verificationStatus'] ?? 'verified').toString(),
        'payload': payload,
        'createdAt': (copy.updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
      };
      try {
        final imported = await store.importQueued(
          scope,
          {
            'id': copy.candidateId,
            'rollNo': copy.rollNo,
            'examId': scope.exam,
            'centerId': scope.center,
          },
          recordJson,
        );
        add(recordJson, imported);
        recovered++;
      } catch (_) {}
    }
    return recovered;
  }

  Future<SyncResult> syncAll({
    String? directId,
    bool ignoreBackoff = false,
    bool respectBackoff = false,
  }) async {
    if (isSyncing.value || !_loggedIn) {
      if (isSyncing.value) {
        _again = true;
        if (ignoreBackoff || directId != null || !respectBackoff) {
          _againIgnoreBackoff = true;
        }
      }
      return SyncResult(success: 0, failed: 0, remaining: pending.length);
    }
    if (respectBackoff &&
        directId == null &&
        !ignoreBackoff &&
        _nextRetryAt != null &&
        DateTime.now().isBefore(_nextRetryAt!)) {
      return SyncResult(success: 0, failed: 0, remaining: pending.length);
    }
    final scope = CaptureScope.verifier();
    if (!scope.valid) {
      return SyncResult(success: 0, failed: 0, remaining: pending.length);
    }
    bool active() => _loggedIn && CaptureScope.verifier().key == scope.key;
    isSyncing.value = true;
    int success = 0, failed = 0, recovered = 0;
    bool offline = false;
    String lastReason = '';
    try {
      await _bindLegacyIfNeeded(scope);
      final store = await CaptureStore.instance;
      final jobs = <String, CaptureFolder?>{};
      final headers = <PendingVerification>[];
      bool unreadable = false;
      void add(Json row, CaptureFolder? folder) {
        final item = PendingVerification.fromJson(
            {...row, 'payload': <String, dynamic>{}});
        if (item.candidateId.isEmpty || item.clientSyncId.isEmpty) {
          throw const FormatException();
        }
        if (jobs.containsKey(item.clientSyncId)) return;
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
      recovered = await _reconcilePhoneCopies(
        store: store,
        scope: scope,
        jobs: jobs,
        headers: headers,
        add: add,
        active: active,
      );
      if (recovered > 0) recoveredCount.value += recovered;
      if (!active()) return SyncResult(success: 0, failed: 0, remaining: 0);
      queueError.value = unreadable;
      headers.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      pending.assignAll(headers);
      if (Get.isRegistered<VerifierCandidatesController>()) {
        Get.find<VerifierCandidatesController>().applyPendingOverlay();
      }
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
              final reason = submissionFailure(res.statusCode, res.body);
              debugPrint('Verification not confirmed: $reason');
              lastReason = reason;
              itemErrors[id] = reason;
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
            if (active()) {
              pending.removeWhere((r) => r.clientSyncId == id);
              itemErrors.remove(id);
            }
            success++;
          } catch (e) {
            final msg = e is TimeoutException
                ? 'Server took too long to reply'
                : 'No connection or unreadable record';
            lastReason = msg;
            itemErrors[id] = msg;
            failed++;
          }
        }
      } else {
        lastReason = 'No internet — waiting to auto-sync';
      }
      if (active()) {
        lastSyncTime.value = _formatClock(DateTime.now());
        if (offline || failed > 0) {
          if (!offline) {
            _consecutiveFailures++;
            final minutes = (1 << _consecutiveFailures).clamp(2, 15);
            _nextRetryAt = DateTime.now().add(Duration(minutes: minutes));
          }
          lastSyncError.value = lastReason;
        } else {
          _consecutiveFailures = 0;
          _nextRetryAt = null;
          lastSyncError.value = '';
        }
        if (success > 0) {
          if (Get.isRegistered<VerifierCandidatesController>()) {
            Get.find<VerifierCandidatesController>().applyPendingOverlay();
          }
          if (Get.isRegistered<VerifierDashboardController>()) {
            Get.find<VerifierDashboardController>().loadDashboard();
          }
        }
      }
    } catch (_) {
      if (active()) {
        queueError.value = true;
        lastSyncError.value = 'Check local storage and retry.';
      }
      failed++;
    } finally {
      isSyncing.value = false;
      if (_again) {
        final ignore = _againIgnoreBackoff;
        _again = false;
        _againIgnoreBackoff = false;
        unawaited(syncAll(ignoreBackoff: ignore));
      } else {
        _again = false;
        _againIgnoreBackoff = false;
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
    if (_observerAttached) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _observerAttached = false;
    }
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
