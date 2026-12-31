import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../models/candidate.dart';
import '../services/api_service.dart';
import '../services/sync_service.dart';
import '../../controller/base_controller.dart';
import '../../services/capture_store.dart';
import '../../services/admit_card.dart';

enum CandidateFilter { all, pending, verified, rejected, recheck }

class VerifierCandidatesController extends BaseController {
  final candidates = <Candidate>[].obs;
  final filter = CandidateFilter.all.obs;
  final searchCtl = TextEditingController();
  final searchQuery = ''.obs;

  List<Candidate> get filtered {
    final f = filter.value.name;
    final q = searchQuery.value.trim().toLowerCase();
    return candidates.where((c) {
      final matchesStatus = f == 'all' || c.status.toLowerCase() == f;
      if (!matchesStatus) return false;
      if (q.isEmpty) return true;
      return c.rollNo.toLowerCase().contains(q) ||
          c.name.toLowerCase().contains(q) ||
          c.applicationId.toLowerCase().contains(q) ||
          c.registrationNo.toLowerCase().contains(q);
    }).toList();
  }

  void onSearchChanged(String value) {
    searchQuery.value = value;
  }

  int get pendingCount => candidates.where((c) => c.isPending).length;

  String? _loadedFor;
  final usingCache = false.obs;
  void resetSession() {
    _loadedFor = null;
    candidates.clear();
    searchCtl.clear();
    searchQuery.value = '';
    filter.value = CandidateFilter.all;
    usingCache.value = false;
  }

  Json _identity(Candidate c, CaptureScope scope) => {
        'id': c.id,
        'studentId': c.studentId,
        'rollNo': c.rollNo,
        'applicationId': c.applicationId,
        'registrationNo': c.registrationNo,
        'barcode': c.barcode,
        'examId': c.examId.isEmpty ? scope.exam : c.examId,
        'centerId': c.centerId.isEmpty ? scope.center : c.centerId,
      };

  bool isPendingSync(String candidateId) {
    if (!Get.isRegistered<VerifierSyncService>()) return false;
    return Get.find<VerifierSyncService>()
        .pending
        .any((p) => p.candidateId == candidateId);
  }

  /// Overlays locally queued submissions onto the roster so refreshing while
  /// offline never reverts a just-submitted candidate back to PENDING.
  void applyPendingOverlay() {
    if (!Get.isRegistered<VerifierSyncService>() || candidates.isEmpty) return;
    final queued = Get.find<VerifierSyncService>().pending;
    if (queued.isEmpty) return;
    final byCandidate = {for (final p in queued) p.candidateId: p};
    bool changed = false;
    for (int i = 0; i < candidates.length; i++) {
      final c = candidates[i];
      final local = byCandidate[c.id];
      if (local == null) continue;
      if (c.status.toLowerCase() != local.verificationStatus.toLowerCase()) {
        candidates[i] = Candidate(
          id: c.id,
          examId: c.examId,
          examName: c.examName,
          examCode: c.examCode,
          rollNo: c.rollNo,
          studentId: c.studentId,
          applicationId: c.applicationId,
          registrationNo: c.registrationNo,
          barcode: c.barcode,
          name: c.name,
          fatherName: c.fatherName,
          motherName: c.motherName,
          mobile: c.mobile,
          email: c.email,
          photo: c.photo,
          centerId: c.centerId,
          centerCode: c.centerCode,
          centerName: c.centerName,
          centerDistrict: c.centerDistrict,
          status: local.verificationStatus,
          attendanceReportId: c.attendanceReportId,
          lastVerifiedAt: local.createdAt,
          biometricObj: c.biometric,
          verificationBiometric: c.verificationBiometric,
        );
        changed = true;
      }
    }
    if (changed) candidates.refresh();
  }

  Future<void> _restore(CaptureScope scope) async {
    if (_loadedFor == scope.key) return;
    resetSession();
    final rows = await (await CaptureStore.instance).roster(scope);
    if (CaptureScope.verifier().key != scope.key || _loadedFor == scope.key)
      return;
    candidates.assignAll(rows.where(scope.accepts).map(Candidate.fromJson));
    applyPendingOverlay();
    _loadedFor = scope.key;
    usingCache.value = candidates.isNotEmpty;
  }

  Future<void> loadCandidates() async {
    final scope = CaptureScope.verifier();
    try {
      showLoading(withDialog: false);
      try {
        await _restore(scope);
      } catch (_) {
        showError('Local candidate list unavailable. Check device storage.');
      }
      if (CaptureScope.verifier().key != scope.key) return;
      if (candidates.isNotEmpty) hideLoading();
      final res =
          await VerifierApiService.to.get(VerifierApiService.urlCandidates);
      if (CaptureScope.verifier().key != scope.key) return;
      if (res.statusCode != 200) throw StateError('List unavailable');
      final rows = _rows(jsonDecode(res.body)).where(scope.accepts).toList();
      candidates.assignAll(
          rows.map(Candidate.fromJson).where((c) => c.id.isNotEmpty));
      applyPendingOverlay();
      _loadedFor = scope.key;
      usingCache.value = false;
      try {
        await (await CaptureStore.instance).cacheRoster(scope, rows);
      } catch (_) {
        showError('Could not save candidate list for offline use.');
      }
    } catch (_) {
      if (CaptureScope.verifier().key != scope.key) return;
      usingCache.value = candidates.isNotEmpty;
      if (candidates.isEmpty)
        showError('Connect once to load the candidate list.');
    } finally {
      hideLoading();
    }
  }

  Future<Candidate?> resolveCard(AdmitCard card) async {
    final scope = CaptureScope.verifier();
    await _restore(scope);
    if (scope.key != CaptureScope.verifier().key) return null;
    Candidate? match(Iterable<Candidate> rows) =>
        card.find(rows, (c) => _identity(c, scope));
    final local = match(candidates);
    if (local != null) return local;
    // Use only the authenticated, assigned roster. A card never selects an
    // arbitrary endpoint or supplies candidate details.
    final response = await VerifierApiService.to
        .get(VerifierApiService.urlCandidates)
        .timeout(const Duration(seconds: 12));
    if (response.statusCode != 200) throw StateError('Roster unavailable');
    final rows = _rows(jsonDecode(response.body)).where(scope.accepts).toList();
    if (scope.key != CaptureScope.verifier().key) return null;
    candidates
        .assignAll(rows.map(Candidate.fromJson).where((c) => c.id.isNotEmpty));
    _loadedFor = scope.key;
    usingCache.value = false;
    final found = match(candidates);
    if (found != null) {
      await (await CaptureStore.instance).cacheRoster(scope, rows);
      return found;
    }
    // A paginated list may omit an assigned candidate. Only accept an exact
    // match returned by the authenticated API for this exam and center.
    final id = card.fields['id'] ?? card.fields['any'];
    final roll = card.fields['rollNo'] ?? card.fields['any'];
    for (final byId in [true, false]) {
      if (byId ? id == null || id.contains('/') : roll == null) continue;
      if (scope.key != CaptureScope.verifier().key) return null;
      final result = await VerifierApiService.to
          .get(
            byId
                ? VerifierApiService.urlCandidateDetail(id!)
                : VerifierApiService.urlCandidateSearch,
            queryParams: byId ? null : {'rollNo': roll!},
          )
          .timeout(const Duration(seconds: 8));
      if (result.statusCode != 200) continue;
      final extra = _rows(jsonDecode(result.body))
          .where((row) =>
              scope.accepts(row) &&
              row['examId']?.toString() == scope.exam &&
              row['centerId']?.toString() == scope.center)
          .toList();
      final candidate = match(extra.map(Candidate.fromJson));
      if (scope.key != CaptureScope.verifier().key) return null;
      if (candidate != null) {
        rows.add(
            extra.firstWhere((r) => Candidate.fromJson(r).id == candidate.id));
        candidates.add(candidate);
        await (await CaptureStore.instance).cacheRoster(scope, rows);
        return candidate;
      }
    }
    await (await CaptureStore.instance).cacheRoster(scope, rows);
    return null;
  }

  Future<void> searchByRoll(String rollNo) async {
    final q = rollNo.trim();
    if (q.isEmpty) return loadCandidates();
    onSearchChanged(q);
    final scope = CaptureScope.verifier();
    try {
      final res = await VerifierApiService.to.get(
          VerifierApiService.urlCandidateSearch,
          queryParams: {'rollNo': q});
      if (scope.key != CaptureScope.verifier().key || res.statusCode != 200)
        return;
      for (final row in _rows(jsonDecode(res.body)).where(scope.accepts)) {
        final c = Candidate.fromJson(row);
        if (c.id.isNotEmpty && !candidates.any((e) => e.id == c.id))
          candidates.add(c);
      }
    } catch (_) {
      if (candidates.isEmpty) await loadCandidates();
    }
  }

  void clearSearch() {
    searchCtl.clear();
    searchQuery.value = '';
    if (candidates.isEmpty) {
      loadCandidates();
    }
  }

  List<Json> _rows(dynamic body) {
    dynamic data = body is Map ? body['data'] : body;
    if (data is Map)
      data = data['candidates'] ?? data['students'] ?? data['items'] ?? [data];
    if (data is! List) throw const FormatException('Invalid list');
    return data.whereType<Json>().toList();
  }

  @override
  void onClose() {
    searchCtl.dispose();
    super.onClose();
  }
}
