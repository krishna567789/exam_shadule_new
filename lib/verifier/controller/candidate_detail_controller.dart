import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import '../models/candidate.dart';
import '../models/pending_verification.dart';
import '../services/api_service.dart';

import '../services/sync_service.dart';
import '../../controller/base_controller.dart';
import '../../services/capture_store.dart';
import '../../services/phone_copy.dart';
import 'candidates_controller.dart';
import 'dashboard_controller.dart';
import '../../controller/device_info_controller.dart';

/// Candidate detail + verification submission.
///
/// Online:  POST /mobile/candidates/:id/verify
/// Queue the encrypted record first and retry via /mobile/sync.
class VerifierCandidateDetailController extends BaseController {
  static const _uuid = Uuid();

  final candidate = Rxn<Candidate>();
  final storageMessage = 'Opening local draft…'.obs;
  final ready = false.obs;
  final folderOpen = false.obs;
  final phonePath = Rxn<String>();
  final phoneError = Rxn<String>();
  CaptureFolder? _folder;
  Timer? _manualTimer;
  Future<void> _manualSaves = Future.value();
  CaptureScope? _scope;
  final _parts = <String, Json>{};
  bool get busy => anyScanInProgress || isLoading || !ready.value;
  final capturedLeftQuality = Rxn<int>();
  final capturedRightQuality = Rxn<int>();
  final capturedLeftImage = Rxn<Uint8List>();
  final capturedRightImage = Rxn<Uint8List>();
  final capturedLeftImageUrl = Rxn<String>();
  final capturedRightImageUrl = Rxn<String>();
  final lastScannedTemplate = Rxn<Uint8List>();
  final livePhotoPath = Rx<String?>(null);
  final capturedDevice = ''.obs;
  final remarksCtl = TextEditingController();

  // Enrolled templates extracted from biometricJsonUrl or candidate data
  final enrolledLeftTemplate = Rxn<Uint8List>();
  final enrolledRightTemplate = Rxn<Uint8List>();
  final isBiometricJsonLoaded = false.obs;
  final enrolledSidesIdentical = false
      .obs; // both left and right enrolled templates are identical on the server
  final matchState = 'waiting'
      .obs; // 'waiting' | 'matched' | 'mismatch' | 'no_template' | 'error'
  final matchScore = Rxn<int>();
  final matchMessage = ''.obs;

  // Which side button is currently busy — spinner shows only on tapped side
  final scanningSide = Rxn<String>();
  final matchingSide = Rxn<String>();

  final isDetailLoading = false.obs;
  final detailErrorMessage = Rxn<String>();

  // Operator decision: 'pending' | 'verified' | 'rejected' | 'recheck'
  final verificationStatus = 'pending'.obs;
  final biometricMatch = false.obs;

  /// Switch: false = Biometric Mode (candidate finger must match), true = Manual Verification (bypasses match)
  final isManualVerification = false.obs;

  DeviceInfoController get _device => Get.find<DeviceInfoController>();

  /// Block other scan/match button while an operation is in progress.
  bool get anyScanInProgress =>
      scanningSide.value != null || matchingSide.value != null;

  bool get isLeftCaptured =>
      (capturedLeftImage.value != null &&
          capturedLeftImage.value!.isNotEmpty) ||
      (capturedLeftImageUrl.value?.trim().isNotEmpty ?? false);

  bool get isRightCaptured =>
      (capturedRightImage.value != null &&
          capturedRightImage.value!.isNotEmpty) ||
      (capturedRightImageUrl.value?.trim().isNotEmpty ?? false);

  // Only captures from the current draft count toward a new submission.
  bool get areBothFingersCaptured =>
      isLeftCaptured &&
      isRightCaptured &&
      _parts.containsKey('left') &&
      _parts.containsKey('right');

  /// Both LEFT and RIGHT finger captures are required in Biometric Mode.
  bool get canSubmitVerification =>
      !busy && (isManualVerification.value || areBothFingersCaptured);

  String get missingFingersLabel {
    if (_parts.isEmpty || (!isLeftCaptured && !isRightCaptured)) {
      return 'LEFT and RIGHT fingers';
    }
    return !isLeftCaptured ? 'LEFT finger' : 'RIGHT finger';
  }

  @override
  void onInit() {
    super.onInit();
    // Do NOT prefill previously captured device scan images.
    // Captured images on device belong only to verified candidates or live scans.
    _device.clearBiometricData();
  }

  void setCandidate(Candidate c) {
    candidate.value = c;
    capturedDevice.value = c.biometric.capturedDevice.isNotEmpty
        ? c.biometric.capturedDevice
        : 'ANDROID-DEVICE';
    detailErrorMessage.value = null;

    final initialStatus = c.status.toLowerCase().trim();
    verificationStatus.value =
        initialStatus.isNotEmpty ? initialStatus : 'pending';

    // Reset biometric match state and templates for the selected candidate
    enrolledLeftTemplate.value = null;
    enrolledRightTemplate.value = null;
    isBiometricJsonLoaded.value = false;
    enrolledSidesIdentical.value = false;
    isManualVerification.value = false;
    capturedLeftQuality.value = null;
    capturedRightQuality.value = null;
    capturedLeftImage.value = null;
    capturedRightImage.value = null;
    capturedLeftImageUrl.value = null;
    capturedRightImageUrl.value = null;
    lastScannedTemplate.value = null;
    _device.clearBiometricData();

    final isVerified = initialStatus == 'verified';

    if (isVerified) {
      matchState.value = 'matched';
      matchScore.value = null;
      matchMessage.value = 'Candidate is already verified.';
      biometricMatch.value = true;
      // Populate captured biometrics ONLY for verified candidate
      _populateCapturedBiometricsFromCandidate(c);
    } else if (initialStatus == 'rejected') {
      matchState.value = 'mismatch';
      matchScore.value = null;
      matchMessage.value = 'Candidate was previously rejected.';
      biometricMatch.value = false;
    } else {
      matchState.value = 'waiting';
      matchScore.value = null;
      matchMessage.value = '';
      biometricMatch.value = false;
    }

    // Check if enrolled templates are already in candidate.biometric
    _extractTemplatesFromBiometric(c.biometric);
  }

  /// Remarks are saved shortly after typing stops, the switch at once.
  void onRemarksChanged(String _) {
    _manualTimer?.cancel();
    _manualTimer = Timer(const Duration(milliseconds: 600), _saveManualDraft);
  }

  /// Writes run one after another so the latest choice is always the one kept.
  void _saveManualDraft() {
    _manualTimer?.cancel();
    final folder = _folder;
    if (folder == null || !ready.value) return;
    final draft = {
      'isManual': isManualVerification.value,
      'remarks': remarksCtl.text,
    };
    // Nothing captured and manual mode off: there is no copy to update.
    final phone = _parts.isEmpty && !isManualVerification.value
        ? null
        : _autoSaveToPhone();
    _manualSaves = _manualSaves.then((_) async {
      await phone;
      try {
        await folder.saveManual(draft);
      } catch (_) {
        if (!isClosed && ready.value) {
          storageMessage.value =
              'Manual mode and remarks were not saved. Check free space.';
        }
      }
    });
  }

  /// One folder per candidate, in the upload format. See [PhoneCopy].
  /// The payload is built before the first await: the screen may close.
  Future<String> saveToPhone() async {
    final c = candidate.value;
    final folder = _folder;
    final scope = _scope;
    if (c == null || folder == null || scope == null) {
      throw const PhoneCopyException('Open the candidate again, then save.');
    }
    final empty = _parts.isEmpty && !isManualVerification.value;
    final Json draft = {...buildPayload(), 'candidateId': c.id};
    final submitted = (await folder.read('submission'))?['payload'];
    if (submitted == null && empty) {
      throw const PhoneCopyException(
          'Nothing to save yet. Capture a finger first.');
    }
    return PhoneCopy.verifier(scope, submitted is Json ? submitted : draft,
            rollNo: c.rollNo,
            state: submitted is Json ? CopyState.pending : CopyState.draft)
        .save();
  }

  /// The encrypted capture is already safe. A failure here is only reported.
  Future<void> _autoSaveToPhone() async {
    String? path, error;
    try {
      path = await saveToPhone();
    } on PhoneCopyException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Phone folder not updated. Tap to try again.';
    }
    if (isClosed) return;
    phonePath.value = path;
    phoneError.value = error;
  }

  void toggleManualVerification(bool val) {
    _applyManual(val);
    _saveManualDraft();
  }

  void _applyManual(bool val) {
    isManualVerification.value = val;
    if (val) {
      verificationStatus.value = 'verified';
      if (matchState.value != 'matched') {
        matchState.value = lastScannedTemplate.value != null
            ? 'manual_captured'
            : 'manual_mode';
        matchMessage.value =
            'Manual verification mode enabled. Biometric matching is bypassed.';
      }
    } else {
      if (matchState.value == 'manual_mode' ||
          matchState.value == 'manual_captured') {
        if (biometricMatch.value) {
          matchState.value = 'matched';
          verificationStatus.value = 'verified';
        } else {
          matchState.value =
              lastScannedTemplate.value != null ? 'mismatch' : 'waiting';
          final initialStatus =
              candidate.value?.status.toLowerCase().trim() ?? 'pending';
          verificationStatus.value = lastScannedTemplate.value != null
              ? 'rejected'
              : (initialStatus.isNotEmpty ? initialStatus : 'pending');
        }
      }
    }
  }

  /// If base64 contains newlines or data-URI prefix, plain base64Decode fails.
  Uint8List? _decodeTemplate(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'^data:[a-zA-Z/+-]+;base64,'), '')
        .replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return null;
    try {
      final bytes = base64Decode(cleaned);
      // Empty or too small blob cannot be a valid template — filling it would cause false rejection
      if (bytes.length < 48) {
        print(
            "⚠️ Biometric blob too short to be a template: ${bytes.length} bytes");
        return null;
      }
      return bytes;
    } catch (e) {
      print("Template base64 decode failed (${cleaned.length} chars): $e");
      return null;
    }
  }

  /// Clean and decode base64 fingerprint image (PNG/BMP/WSQ) to Uint8List.
  Uint8List? _decodeImageBytes(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('/') ||
        trimmed.startsWith('assets/')) {
      return null;
    }
    String cleaned = trimmed;
    final commaIdx = cleaned.indexOf(',');
    if (cleaned.startsWith('data:') && commaIdx != -1) {
      cleaned = cleaned.substring(commaIdx + 1);
    }
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), '');
    if (cleaned.isEmpty) return null;

    final padRemainder = cleaned.length % 4;
    if (padRemainder > 0) {
      cleaned += '=' * (4 - padRemainder);
    }

    try {
      final bytes = base64Decode(cleaned);
      if (bytes.length > 50) return bytes;
    } catch (e) {
      print("Fingerprint base64 decode note (${cleaned.length} chars): $e");
    }
    return null;
  }

  void _populateCapturedBiometricsFromCandidate(Candidate c) {
    final isVerified = c.status.toLowerCase().trim() == 'verified';
    // Candidates who are NOT verified must NOT have captured finger images pre-populated
    // "jo candidate verified hai unka hi capture on device me finger ka image ayega"
    if (!isVerified) {
      capturedLeftImage.value = null;
      capturedLeftImageUrl.value = null;
      capturedLeftQuality.value = null;
      capturedRightImage.value = null;
      capturedRightImageUrl.value = null;
      capturedRightQuality.value = null;
      return;
    }

    // 1. Left Thumb for verified candidate
    final verBio = c.verificationBiometric;
    final leftThumb = (verBio != null && verBio.leftThumb.isNotEmpty)
        ? verBio.leftThumb
        : c.biometric.leftThumb;
    final leftQuality = verBio?.leftQuality ?? c.biometric.leftQuality;

    if (leftThumb.isNotEmpty) {
      capturedLeftImageUrl.value = leftThumb;
      final bytes = _decodeImageBytes(leftThumb);
      if (bytes != null) capturedLeftImage.value = bytes;
      if (leftQuality != null) {
        capturedLeftQuality.value = leftQuality;
      }
    }

    // 2. Right Thumb for verified candidate
    final rightThumb = (verBio != null && verBio.rightThumb.isNotEmpty)
        ? verBio.rightThumb
        : c.biometric.rightThumb;
    final rightQuality = verBio?.rightQuality ?? c.biometric.rightQuality;

    if (rightThumb.isNotEmpty) {
      capturedRightImageUrl.value = rightThumb;
      final bytes = _decodeImageBytes(rightThumb);
      if (bytes != null) capturedRightImage.value = bytes;
      if (rightQuality != null) {
        capturedRightQuality.value = rightQuality;
      }
    }
  }

  void _extractBiometricDataFromMap(Map<String, dynamic> rootMap) {
    String? leftTplStr;
    String? rightTplStr;
    String? leftImgStr;
    String? rightImgStr;
    int? leftQuality;
    int? rightQuality;
    int? bioScore;

    String? findString(Map m, List<String> keys) {
      for (final k in keys) {
        if (m[k] != null && m[k].toString().trim().isNotEmpty) {
          return m[k].toString().trim();
        }
      }
      return null;
    }

    int? findInt(Map m, List<String> keys) {
      for (final k in keys) {
        if (m[k] != null) {
          final val = int.tryParse(m[k].toString().trim());
          if (val != null) return val;
        }
      }
      return null;
    }

    // Deep recursive search in map
    void searchMap(Map<String, dynamic> map, [String parentKey = '']) {
      final pLower = parentKey.toLowerCase().replaceAll('_', '');

      map.forEach((k, v) {
        final keyLower = k.toLowerCase().replaceAll('_', '');
        final combined = '${pLower}_$keyLower';
        final isLeft = combined.contains('left') || keyLower.contains('left');
        final isRight =
            combined.contains('right') || keyLower.contains('right');

        if (v is String && v.trim().isNotEmpty) {
          final isTemplate =
              keyLower.contains('template') || keyLower == 'isotemplate';
          final isImage = keyLower.contains('bmp') ||
              keyLower.contains('wsq') ||
              keyLower.contains('thumb') ||
              keyLower.contains('finger') ||
              keyLower.contains('image');

          // Left template
          if (isTemplate && isLeft) {
            leftTplStr ??= v;
          } else if (isTemplate && isRight) {
            rightTplStr ??= v;
          } else if (isTemplate && !isRight) {
            leftTplStr ??= v;
          }

          // Left image
          if (isImage && isLeft && v.length > 50) {
            if (keyLower.contains('bmp') || leftImgStr == null) {
              leftImgStr = v;
            }
          }
          // Right image
          else if (isImage && isRight && v.length > 50) {
            if (keyLower.contains('bmp') || rightImgStr == null) {
              rightImgStr = v;
            }
          }
        } else if (v is num) {
          final isQuality =
              keyLower.contains('quality') || keyLower.contains('score');
          if (isQuality && isLeft) {
            leftQuality ??= v.toInt();
          } else if (isQuality && isRight) {
            rightQuality ??= v.toInt();
          } else if (isQuality && !isRight && leftQuality == null) {
            leftQuality ??= v.toInt();
          }
          if (keyLower.contains('biometricscore') || keyLower == 'score') {
            bioScore ??= v.toInt();
          }
        } else if (v is Map) {
          searchMap(Map<String, dynamic>.from(v), k);
        } else if (v is List) {
          for (final item in v) {
            if (item is Map) searchMap(Map<String, dynamic>.from(item), k);
          }
        }
      });
    }

    searchMap(rootMap);

    // Direct root / nested key checks
    leftTplStr ??= findString(rootMap, [
      'Left_TemplateBase64',
      'Left_Template',
      'left_template',
      'leftTemplate',
      'leftTemplateBase64',
      'TemplateBase64'
    ]);
    rightTplStr ??= findString(rootMap, [
      'Right_TemplateBase64',
      'Right_Template',
      'right_template',
      'rightTemplate',
      'rightTemplateBase64'
    ]);

    leftImgStr ??= findString(rootMap, [
      'Left_BMPBase64',
      'Left_WSQImage',
      'leftThumb',
      'left_thumb',
      'leftThumbUrl',
      'leftThumbImage',
      'leftThumbBase64'
    ]);
    rightImgStr ??= findString(rootMap, [
      'Right_BMPBase64',
      'Right_WSQImage',
      'rightThumb',
      'right_thumb',
      'rightThumbUrl',
      'rightThumbImage',
      'rightThumbBase64'
    ]);

    leftQuality ??= findInt(rootMap, [
      'Left_ImageQuality',
      'left_image_quality',
      'Left_Quality',
      'leftQuality',
      'ImageQuality'
    ]);
    rightQuality ??= findInt(rootMap, [
      'Right_ImageQuality',
      'right_image_quality',
      'Right_Quality',
      'rightQuality'
    ]);

    bioScore ??=
        findInt(rootMap, ['biometricScore', 'score', 'biometric_score']);

    // Apply Enrolled Templates
    if (leftTplStr != null && enrolledLeftTemplate.value == null) {
      final bytes = _decodeTemplate(leftTplStr!);
      if (bytes != null) {
        enrolledLeftTemplate.value = bytes;
        isBiometricJsonLoaded.value = true;
        print("✅ Enrolled Left Template ${bytes.length} bytes");
      }
    }
    if (rightTplStr != null && enrolledRightTemplate.value == null) {
      final bytes = _decodeTemplate(rightTplStr!);
      if (bytes != null) {
        enrolledRightTemplate.value = bytes;
        isBiometricJsonLoaded.value = true;
        print("✅ Enrolled Right Template ${bytes.length} bytes");
      }
    }

    // Apply Captured Images & Quality (ONLY for verified candidates and if no live scan done in this session)
    final isVerified =
        candidate.value?.status.toLowerCase().trim() == 'verified' ||
            verificationStatus.value == 'verified';

    if (isVerified && lastScannedTemplate.value == null) {
      if (leftImgStr != null && leftImgStr!.isNotEmpty) {
        capturedLeftImageUrl.value = leftImgStr;
        final bytes = _decodeImageBytes(leftImgStr!);
        if (bytes != null) {
          capturedLeftImage.value = bytes;
          print("✅ Captured Left Finger Image decoded (${bytes.length} bytes)");
        }
      }
      if (leftQuality != null) {
        capturedLeftQuality.value = leftQuality;
      }

      if (rightImgStr != null && rightImgStr!.isNotEmpty) {
        capturedRightImageUrl.value = rightImgStr;
        final bytes = _decodeImageBytes(rightImgStr!);
        if (bytes != null) {
          capturedRightImage.value = bytes;
          print(
              "✅ Captured Right Finger Image decoded (${bytes.length} bytes)");
        }
      }
      if (rightQuality != null) {
        capturedRightQuality.value = rightQuality;
      }

      if (bioScore != null && matchScore.value == null) {
        matchScore.value = bioScore;
      }
    }

    _checkEnrolledSanity();
  }

  bool _sameBytes(Uint8List? a, Uint8List? b) {
    if (a == null || b == null || a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _checkEnrolledSanity() {
    final identical =
        _sameBytes(enrolledLeftTemplate.value, enrolledRightTemplate.value);
    enrolledSidesIdentical.value = identical;
    if (identical) {
      print(
          "⚠️ Enrolled LEFT and RIGHT templates are byte-identical — corrupted enrolment record");
    }
  }

  void _extractTemplatesFromBiometric(CandidateBiometric bio) {
    if (bio.leftTemplateBase64.isNotEmpty &&
        enrolledLeftTemplate.value == null) {
      enrolledLeftTemplate.value = _decodeTemplate(bio.leftTemplateBase64);
      if (enrolledLeftTemplate.value != null)
        isBiometricJsonLoaded.value = true;
    }
    if (bio.rightTemplateBase64.isNotEmpty &&
        enrolledRightTemplate.value == null) {
      enrolledRightTemplate.value = _decodeTemplate(bio.rightTemplateBase64);
      if (enrolledRightTemplate.value != null)
        isBiometricJsonLoaded.value = true;
    }
    _checkEnrolledSanity();
  }

  Future<void> _fetchBiometricJson(Candidate c) async {
    final bioUrl = c.biometric.biometricJsonUrl.trim();
    if (bioUrl.isEmpty) {
      print("ℹ️ No biometricJsonUrl provided for candidate ${c.name}");
      return;
    }

    try {
      String fullUrl = bioUrl;
      if (!fullUrl.startsWith('http://') && !fullUrl.startsWith('https://')) {
        fullUrl =
            '${VerifierApiService.baseUrl}/${fullUrl.replaceFirst(RegExp(r'^/+'), '')}';
      }
      final uri = Uri.parse(fullUrl);
      if (uri.scheme != 'https') return;
      final res = uri.origin == Uri.parse(VerifierApiService.baseUrl).origin
          ? await VerifierApiService.to
              .get(fullUrl)
              .timeout(const Duration(seconds: 10))
          : await http.get(uri).timeout(const Duration(seconds: 10));
      if (isClosed || candidate.value?.id != c.id) return;
      if (res.statusCode == 200) {
        final dynamic decoded = jsonDecode(res.body);
        Map<String, dynamic> rootMap = {};
        if (decoded is Map<String, dynamic>) {
          rootMap = decoded;
        } else if (decoded is List &&
            decoded.isNotEmpty &&
            decoded.first is Map<String, dynamic>) {
          rootMap = decoded.first as Map<String, dynamic>;
        }

        // Deep search and extraction for templates, captured images, and qualities
        _extractBiometricDataFromMap(rootMap);

        final fetchedBio = CandidateBiometric.fromJson(rootMap);
        _extractTemplatesFromBiometric(fetchedBio);
        _checkEnrolledSanity();

        final mergedBio = CandidateBiometric(
          biometricJsonUrl: c.biometric.biometricJsonUrl,
          leftThumb: c.biometric.leftThumb.isNotEmpty
              ? c.biometric.leftThumb
              : fetchedBio.leftThumb,
          rightThumb: c.biometric.rightThumb.isNotEmpty
              ? c.biometric.rightThumb
              : fetchedBio.rightThumb,
          leftTemplateBase64: c.biometric.leftTemplateBase64.isNotEmpty
              ? c.biometric.leftTemplateBase64
              : fetchedBio.leftTemplateBase64,
          rightTemplateBase64: c.biometric.rightTemplateBase64.isNotEmpty
              ? c.biometric.rightTemplateBase64
              : fetchedBio.rightTemplateBase64,
          livePhoto: c.biometric.livePhoto.isNotEmpty
              ? c.biometric.livePhoto
              : fetchedBio.livePhoto,
          biometricTime: c.biometric.biometricTime.isNotEmpty
              ? c.biometric.biometricTime
              : fetchedBio.biometricTime,
          attendanceTime: c.biometric.attendanceTime.isNotEmpty
              ? c.biometric.attendanceTime
              : fetchedBio.attendanceTime,
          capturedDevice: c.biometric.capturedDevice.isNotEmpty
              ? c.biometric.capturedDevice
              : fetchedBio.capturedDevice,
          status: c.biometric.status.isNotEmpty
              ? c.biometric.status
              : fetchedBio.status,
          leftQuality: fetchedBio.leftQuality ?? c.biometric.leftQuality,
          rightQuality: fetchedBio.rightQuality ?? c.biometric.rightQuality,
        );

        candidate.value = Candidate(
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
          status: c.status,
          attendanceReportId: c.attendanceReportId,
          lastVerifiedAt: c.lastVerifiedAt,
          biometricObj: mergedBio,
          verificationBiometric: c.verificationBiometric,
        );
        await _saveReference();
      }
    } catch (e) {
      // Keep the previously saved matching reference when offline.
    }
  }

  Future<void> _saveReference() async {
    final c = candidate.value;
    if (_folder == null ||
        c == null ||
        isClosed ||
        (enrolledLeftTemplate.value == null &&
            enrolledRightTemplate.value == null)) return;
    try {
      await _folder!.cacheReference({
        'rollNo': c.rollNo,
        'url': c.biometric.biometricJsonUrl,
        if (enrolledLeftTemplate.value != null)
          'left': base64Encode(enrolledLeftTemplate.value!),
        if (enrolledRightTemplate.value != null)
          'right': base64Encode(enrolledRightTemplate.value!),
      });
    } catch (_) {
      storageMessage.value =
          'Could not cache matching templates for offline use.';
    }
  }

  Future<void> _openDraft(Candidate c) async {
    final scope = CaptureScope.verifier();
    _scope = scope;
    if (!scope.accepts({'examId': c.examId, 'centerId': c.centerId})) {
      storageMessage.value = 'Candidate outside this assignment.';
      return;
    }
    try {
      final folder = await (await CaptureStore.instance).begin(scope, {
        'id': c.id,
        'name': c.name,
        'rollNo': c.rollNo,
      });
      if (isClosed) return;
      _folder = folder;
      folderOpen.value = true;
      if (await folder.pending) {
        storageMessage.value =
            'Already submitted. Sync the queued record before recapturing.';
        return;
      }
      final ref = await folder.read('reference');
      if (ref != null &&
          ref['rollNo'] == c.rollNo &&
          (c.biometric.biometricJsonUrl.isEmpty ||
              ref['url'] == c.biometric.biometricJsonUrl)) {
        enrolledLeftTemplate.value ??= _decodeTemplate(ref['left'] ?? '');
        enrolledRightTemplate.value ??= _decodeTemplate(ref['right'] ?? '');
        _checkEnrolledSanity();
      }
      for (final side in ['left', 'right']) {
        final part = await folder.read(side);
        if (part != null) _parts[side] = part;
      }
      final manual = await folder.read('manual');
      if (isClosed) return;
      if (manual != null) {
        remarksCtl.text = manual['remarks'] ?? '';
        if (manual['isManual'] == true) _applyManual(true);
      }
      if (_parts.isNotEmpty) {
        // Restore only this unfinished session. A prior completed verification
        // is never a substitute for either of the current live captures.
        _clearCaptured();
        final sides = _parts.keys.toList()
          ..sort((a, b) => (_parts[a]!['capturedAt'] as String)
              .compareTo(_parts[b]!['capturedAt']));
        for (final side in sides) {
          final part = _parts.remove(side)!;
          _parts[side] = part;
          _applyPart(side, part);
        }
        storageMessage.value =
            'Draft restored. Review the captured fingers before submitting.';
        await _matchPart(sides.last);
        // Bring the phone folder up to date if the app closed in between.
        await _autoSaveToPhone();
      } else {
        storageMessage.value = isManualVerification.value
            ? 'Manual verification draft restored. Review before submitting.'
            : 'Each finger is saved on this device.';
      }
      ready.value = true;
    } catch (_) {
      storageMessage.value =
          'Cannot read the local draft. Check storage and reopen this candidate.';
    }
  }

  Future<void> loadDetail(String candidateId) async {
    if (isDetailLoading.value || isClosed) return;
    isDetailLoading.value = true;
    detailErrorMessage.value = null;
    try {
      final local = candidate.value;
      if (local != null && _folder == null) await _openDraft(local);
      if (isClosed) return;
      if (local != null) {
        await _saveReference();
        if (local.biometric.biometricJsonUrl.isNotEmpty)
          _fetchBiometricJson(local);
      }
      final res = await VerifierApiService.to
          .get(VerifierApiService.urlCandidateDetail(candidateId));
      if (isClosed || res.statusCode != 200) return;
      final body = jsonDecode(res.body);
      final data = body is Map ? body['data'] ?? body : body;
      if (data is! Json) return;
      final loaded = Candidate.fromJson(data);
      if (loaded.id != candidateId ||
          !CaptureScope.verifier().accepts(data) ||
          (local != null &&
              loaded.rollNo.isNotEmpty &&
              loaded.rollNo != local.rollNo)) {
        ready.value = false;
        storageMessage.value =
            'Candidate details changed. Refresh the list before scanning.';
        return;
      }
      if (local == null) {
        setCandidate(loaded);
        await _openDraft(loaded);
      } else if (_parts.isEmpty &&
          !anyScanInProgress &&
          !isLoading &&
          !isManualVerification.value) {
        candidate.value = loaded;
        _extractTemplatesFromBiometric(loaded.biometric);
      }
      _extractBiometricDataFromMap(data);
      await _saveReference();
      if (loaded.biometric.biometricJsonUrl !=
          local?.biometric.biometricJsonUrl) {
        await _fetchBiometricJson(loaded);
      }
      if (!busy && _parts.isNotEmpty && matchState.value == 'no_template') {
        await _matchPart(_parts.keys.last);
      }
    } catch (_) {
      // A network failure must not discard the local draft.
    } finally {
      if (candidate.value == null)
        detailErrorMessage.value =
            'Candidate unavailable. Refresh the assigned list.';
      isDetailLoading.value = false;
    }
  }

  void _clearCaptured() {
    capturedLeftQuality.value = capturedRightQuality.value = null;
    capturedLeftImage.value = capturedRightImage.value = null;
    capturedLeftImageUrl.value = capturedRightImageUrl.value = null;
  }

  void _applyPart(String side, Json part) {
    final left = side == 'left';
    (left ? capturedLeftQuality : capturedRightQuality).value = part['quality'];
    (left ? capturedLeftImage : capturedRightImage).value =
        base64Decode(part['image']);
    capturedDevice.value = part['serialNumber'] ?? capturedDevice.value;
    lastScannedTemplate.value = base64Decode(part['template']);
  }

  Future<void> _matchPart(String side) async {
    final part = _parts[side]!;
    biometricMatch.value = false;
    matchScore.value = null;
    verificationStatus.value =
        isManualVerification.value ? 'verified' : 'pending';
    lastScannedTemplate.value = base64Decode(part['template']);
    await matchCapturedFinger(lastScannedTemplate.value!,
        side: side,
        isoTemplate: part['iso'] == null ? null : base64Decode(part['iso']));
  }

  Future<void> scanFinger({required String side}) async {
    if (busy || _folder == null || _scope?.key != CaptureScope.verifier().key)
      return;
    scanningSide.value = side;
    matchState.value = 'waiting';
    matchMessage.value = 'Place the $side thumb firmly on the sensor…';
    try {
      final ok =
          await _device.scanFingerPrint(scanType: side, showToasts: false);
      if (!ok) {
        matchState.value = 'error';
        matchMessage.value =
            _device.lastScanError ?? 'Scan unsuccessful. Try again.';
        return;
      }
      final part = _device.capturedPart(side);
      await _folder!.savePart(side, part);
      if (isClosed) return;
      if (_parts.isEmpty) _clearCaptured();
      _parts.remove(side);
      _parts[side] = part;
      _applyPart(side, part);
      storageMessage.value = '${_parts.length} of 2 fingers saved on device.';
      scanningSide.value = null;
      await _matchPart(side);
      await _autoSaveToPhone();
    } catch (_) {
      matchState.value = 'error';
      matchMessage.value =
          'Could not save the new scan. Check free space and try again.';
    } finally {
      scanningSide.value = null;
    }
  }

  Future<void> matchCapturedFinger(Uint8List scannedTemplate,
      {required String side, Uint8List? isoTemplate}) async {
    matchingSide.value = side;
    try {
      // If templates not fetched yet, try immediate fetch
      if (enrolledLeftTemplate.value == null &&
          enrolledRightTemplate.value == null &&
          candidate.value != null) {
        if (await VerifierSyncService.to.isOnline())
          await _fetchBiometricJson(candidate.value!);
      }

      // 1. Strict side-to-side match: left scan → enrolled LEFT only, right scan → enrolled RIGHT only
      final enrolledForSide = side == 'left'
          ? enrolledLeftTemplate.value
          : enrolledRightTemplate.value;
      final thumbName = side == 'left' ? 'LEFT Thumb' : 'RIGHT Thumb';

      if (enrolledForSide == null) {
        if (isManualVerification.value) {
          matchState.value = 'manual_captured';
          matchMessage.value =
              "$thumbName captured (Manual Mode: enrolled template not found)";
          verificationStatus.value = 'verified';
          return;
        }
        matchState.value = 'no_template';
        matchMessage.value =
            "Candidate's $thumbName is not enrolled — $side finger cannot be verified. Please perform manual verification.";
        showError(
            "$thumbName enrolled template not found in biometric JSON. Please perform manual verification.");
        return;
      }

      final Uint8List primaryTemplate = enrolledForSide;
      final String matchDescription =
          "Enrolled ${side == 'left' ? 'Left' : 'Right'} Thumb";

      // In older enrolment records, both hands might have stored the same template
      final otherTemplate = side == 'left'
          ? enrolledRightTemplate.value
          : enrolledLeftTemplate.value;
      final sameBothHands = _sameBytes(otherTemplate, primaryTemplate);
      final dataCaution = sameBothHands
          ? ' (Stored templates for LEFT and RIGHT are identical — invalid enrolment data, please re-enrol candidate)'
          : '';

      // 2. Perform native matching via SecuGen FDx SDK (format-aware: SG400 / ISO 19794-2 / ANSI)
      final matchResult = await _device.matchFingerprint(
        scannedTemplate,
        primaryTemplate,
        liveIsoTemplate: isoTemplate,
      );
      bool isMatch = matchResult['matched'] == true;
      int score = matchResult['score'] as int? ?? 0;
      bool technicalError = matchResult['technicalError'] == true;

      matchScore.value = score;
      final formatNote = _templateFormatNote(matchResult);

      // 3. AUTO STATUS CHANGE BASED ON MATCH RESULT
      if (isMatch) {
        matchState.value = 'matched';
        biometricMatch.value = true;
        verificationStatus.value = 'verified'; // AUTO STATUS: VERIFIED
        matchMessage.value =
            "$thumbName MATCHED ($matchDescription, score: $score)";
      } else if (isManualVerification.value) {
        // Switch is ON: Manual Mode — Candidate's finger captured, match bypassed
        matchState.value = 'manual_captured';
        biometricMatch.value = false;
        verificationStatus.value = 'verified';
        matchMessage.value =
            "$thumbName captured (Manual Mode: Score $score%, match not required)";
      } else if (technicalError || sameBothHands) {
        // Format/SDK failure or invalid enrolment data — not a genuine mismatch, avoid auto-rejecting
        matchState.value = 'error';
        biometricMatch.value = false;
        matchMessage.value = sameBothHands
            ? "Stored templates for LEFT and RIGHT are identical on the server — $side finger verification not possible. Please re-enrol and sync candidate.$formatNote"
            : "Could not complete matching with enrolled template$formatNote$dataCaution. Status unchanged — please perform manual verification.";
        showError(sameBothHands
            ? "Enrolment data is invalid (both hands share the same template). Please re-enrol candidate — do not mark as REJECTED."
            : "Biometric Alert: Could not match enrolled template$dataCaution. Do not mark candidate as REJECTED.");
      } else {
        matchState.value = 'mismatch';
        biometricMatch.value = false;
        verificationStatus.value = 'rejected'; // AUTO STATUS: REJECTED
        matchMessage.value =
            "$thumbName MISMATCH (finger did not match $matchDescription)$formatNote$dataCaution";
        // showError(
        //   "Biometric Mismatch: $thumbName does NOT match $matchDescription. Status auto-set to REJECTED.",
        // );
      }
    } catch (e) {
      matchState.value = 'error';
      matchMessage.value = "Matching error: $e";
      print("Matching error: $e");
    } finally {
      matchingSide.value = null;
    }
  }

  String _templateFormatNote(Map<String, dynamic> r) {
    final fmt = (r['enrolledFormat']?.toString().isNotEmpty ?? false)
        ? r['enrolledFormat']
        : 'unknown';
    return ' [enrolled: $fmt/${r['enrolledSize']}B, live ISO: ${r['liveIsoSize']}B]';
  }

  Map<String, dynamic> buildPayload() {
    final c = candidate.value!;
    final isMatch = biometricMatch.value;
    final isManual = isManualVerification.value;
    final result = isMatch ? 'MATCH' : (isManual ? 'MANUAL' : 'NO_MATCH');

    double score;
    if (matchScore.value != null) {
      score = matchScore.value!.toDouble();
    } else {
      final q = [capturedLeftQuality.value, capturedRightQuality.value]
          .whereType<int>();
      score = q.isEmpty ? 0 : q.reduce((a, b) => a + b) / q.length;
    }

    String b64(Uint8List? bytes) =>
        bytes == null || bytes.isEmpty ? '' : base64Encode(bytes);

    String freshOrStored(Uint8List? captured, String stored) {
      final fresh = b64(captured);
      return fresh.isNotEmpty ? fresh : stored.trim();
    }

    String livePhoto = '';
    final path = livePhotoPath.value;
    if (path != null && path.isNotEmpty) {
      try {
        final f = File(path);
        if (f.existsSync()) livePhoto = base64Encode(f.readAsBytesSync());
      } catch (_) {}
    }
    if (livePhoto.isEmpty) livePhoto = c.biometric.livePhoto.trim();

    String finalRemarks = remarksCtl.text.trim();
    if (isManual && finalRemarks.isEmpty) {
      finalRemarks = 'Manual Verification';
    }

    return {
      'clientSyncId': 'ANDROID-${_uuid.v4()}',
      'verificationStatus': verificationStatus.value,
      'biometricMatch': isMatch || isManual,
      'isManual': isManual,
      'manualVerification': isManual,
      'biometricScore': score,
      'biometricResult': result,
      'leftThumb':
          freshOrStored(capturedLeftImage.value, c.biometric.leftThumb),
      'rightThumb':
          freshOrStored(capturedRightImage.value, c.biometric.rightThumb),
      'livePhoto': livePhoto,
      'biometricData': {
        'template': b64(lastScannedTemplate.value),
        'score': score,
        'result': result,
        'isManual': isManual,
      },
      'capturedDevice': 'ANDROID-DEVICE',
      'deviceId': _parts.isEmpty ? '' : capturedDevice.value,
      'remarks': finalRemarks,
    };
  }

  Future<void> submitVerification() async {
    if (busy || _folder == null || _scope?.key != CaptureScope.verifier().key)
      return;
    final c = candidate.value;
    if (c == null) {
      showError('Candidate not loaded');
      return;
    }

    // Both LEFT and RIGHT biometric finger captures are required in Biometric Mode
    if (!isManualVerification.value && !areBothFingersCaptured) {
      showError(
        "Both fingers capture required. Please capture $missingFingersLabel before submitting, or turn ON Manual Verification.",
      );
      return;
    }

    // Validation when candidate is still in pending status:
    if (verificationStatus.value == 'pending') {
      showError(
        "Please complete verification (scan candidate finger or select status) before submitting.",
      );
      return;
    }

    // Validation when switch is OFF (Biometric Mode):
    // Verifier candidate ka finger lega aur match hona zaroori hai!
    if (!isManualVerification.value && verificationStatus.value == 'verified') {
      if (!biometricMatch.value) {
        showError(
          "Biometric match required to verify candidate. Please scan candidate's finger on the device, or turn ON Manual Verification.",
        );
        return;
      }
    }
    showLoading(withDialog: false);
    try {
      _manualTimer?.cancel();
      await _manualSaves;
      final payload = buildPayload();
      final record = PendingVerification(
        clientSyncId: payload['clientSyncId'],
        candidateId: c.id,
        rollNo: c.rollNo,
        candidateName: c.name,
        verificationStatus: payload['verificationStatus'],
        payload: {...payload, 'candidateId': c.id},
        createdAt: DateTime.now().toUtc().toIso8601String(),
      );
      await _folder!.submit(record.toJson());
      ready.value = false;
      storageMessage.value =
          'Saved on device. Waiting for server confirmation.';
      _markLocalVerified(c);
      await _autoSaveToPhone();
      final sent = await VerifierSyncService.to
          .sendQueued(record)
          .timeout(const Duration(seconds: 25), onTimeout: () => false);
      if (!isClosed) {
        _autoBackWithFeedback(
            sent ? 'Submitted' : 'Saved on device',
            sent
                ? 'Candidate ${c.rollNo} submitted successfully.'
                : 'Verification saved & auto-syncing in background.');
      }
    } catch (_) {
      showError(ready.value
          ? 'Submission was not saved. Check storage and retry.'
          : 'Saved on device. Retry from the sync queue.');
    } finally {
      hideLoading();
    }
  }

  void _autoBackWithFeedback(String title, String message,
      {bool isError = false}) {
    // 1. First pop the VerifierCandidateDetailScreen
    if (Get.key.currentState?.canPop() ?? false) {
      Get.key.currentState?.pop();
    } else if (Get.context != null && Navigator.canPop(Get.context!)) {
      Navigator.pop(Get.context!);
    } else {
      Get.back();
    }

    // 2. Refresh dashboard summary in background if registered
    if (Get.isRegistered<VerifierDashboardController>()) {
      Get.find<VerifierDashboardController>().loadDashboard();
    }

    // 3. Show feedback snackbar on the returned screen
    Future.delayed(const Duration(milliseconds: 200), () {
      if (isError) {
        showError(message);
      } else {
        showSuccess(title, message);
      }
    });
  }

  void _markLocalVerified(Candidate c) {
    String b64(Uint8List? bytes) =>
        bytes == null || bytes.isEmpty ? '' : base64Encode(bytes);
    String freshOrStored(Uint8List? captured, String stored) {
      final fresh = b64(captured);
      return fresh.isNotEmpty ? fresh : stored.trim();
    }

    final updated = Candidate(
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
      status: verificationStatus.value,
      attendanceReportId: c.attendanceReportId,
      lastVerifiedAt: DateTime.now().toIso8601String(),
      biometricObj: c.biometric,
      verificationBiometric: CandidateBiometric(
        leftThumb:
            freshOrStored(capturedLeftImage.value, c.biometric.leftThumb),
        rightThumb:
            freshOrStored(capturedRightImage.value, c.biometric.rightThumb),
        leftQuality: capturedLeftQuality.value,
        rightQuality: capturedRightQuality.value,
        status: verificationStatus.value,
      ),
    );

    candidate.value = updated;
    if (Get.isRegistered<VerifierCandidatesController>()) {
      final ctl = Get.find<VerifierCandidatesController>();
      final idx = ctl.candidates.indexWhere((cand) => cand.id == c.id);
      if (idx != -1) {
        ctl.candidates[idx] = updated;
        ctl.candidates.refresh();
      }
    }
  }

  @override
  void onClose() {
    // Leaving right after typing must not drop the last remark.
    if (_manualTimer?.isActive ?? false) _saveManualDraft();
    remarksCtl.dispose();
    capturedLeftImage.value = null;
    capturedRightImage.value = null;
    capturedLeftImageUrl.value = null;
    capturedRightImageUrl.value = null;
    _device.clearBiometricData();
    super.onClose();
  }
}
