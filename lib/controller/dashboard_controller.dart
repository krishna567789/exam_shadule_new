import 'dart:convert';
import 'package:exam_shadule_new/services/storage_service.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:hive_flutter/hive_flutter.dart';
import '../services/capture_store.dart';
import '../services/phone_copy.dart';
import '../services/sync_ack.dart';
import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../models/operator_profile_model.dart';
import '../services/api_service.dart';
import '../services/notification_service.dart';

class DashboardController extends GetxController {
  final RxBool isLoading = false.obs;
  final RxString centerName = ''.obs;
  final RxString centerCode = ''.obs;
  final RxString examName = ''.obs;
  final RxString shift = ''.obs;
  final RxString shiftStart = ''.obs;
  final RxString shiftEnd = ''.obs;
  final RxString shiftDisplay = ''.obs;
  final RxString operatorName = ''.obs;
  final RxString operatorPhone = ''.obs;
  final RxString operatorEmail = ''.obs;
  final RxString operatorCityState = ''.obs;
  final RxString fatherName = ''.obs;
  final RxString operatorId = ''.obs;
  final RxString operatorRole = ''.obs;
  final RxString operatorAddress = ''.obs;
  final RxString operatorPhoto = ''.obs;
  final RxString operatorAadharFront = ''.obs;
  final RxString operatorAadharBack = ''.obs;
  final RxBool isProfileLoading = false.obs;
  final RxString centerCapacity = ''.obs;

  // Global Stats
  final RxInt globalTotal = 0.obs;
  final RxInt globalPresent = 0.obs;
  final RxInt globalAbsent = 0.obs;

  // Local Device Stats
  final RxInt localTotal = 0.obs;
  final RxInt localPresent = 0.obs;
  final RxInt localAbsent = 0.obs;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _isBackgroundSyncRunning = false;
  bool _runAgain = false;
  Timer? _retry;

  @override
  void onInit() {
    super.onInit();
    getStoredData();
    fetchOperatorProfile();
    _initConnectivityListener();
    backgroundSync();
    _retry =
        Timer.periodic(const Duration(minutes: 2), (_) => backgroundSync());
  }

  void _initConnectivityListener() {
    _connectivitySubscription = Connectivity()
        .onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
      if (results.any((r) => r != ConnectivityResult.none)) backgroundSync();
    });
  }

  @override
  void onClose() {
    _retry?.cancel();
    _connectivitySubscription?.cancel();
    super.onClose();
  }

  String _cleanShiftName(dynamic rawVal) {
    if (rawVal == null) return '';
    if (rawVal is Map) {
      var sVal = rawVal['shift'] ??
          rawVal['shiftCode'] ??
          rawVal['shiftName'] ??
          rawVal['name'] ??
          rawVal['code'];
      if (sVal != null) return sVal.toString().trim();
    }
    String str = rawVal.toString().trim();
    if (str.startsWith('{') && str.contains('shift')) {
      final match =
          RegExp(r'(?:shiftCode|shiftName|shift):\s*([^,}]+)').firstMatch(str);
      if (match != null) {
        return match.group(1)?.trim() ?? '';
      }
    }
    return str;
  }

  String _formatTime(String str) {
    if (str.isEmpty || str == 'N/A') return '';
    try {
      DateTime dt = DateTime.parse(str).toLocal();
      int hour = dt.hour;
      int minute = dt.minute;
      String period = hour >= 12 ? 'PM' : 'AM';
      hour = hour % 12;
      if (hour == 0) hour = 12;
      String minStr = minute < 10 ? '0$minute' : '$minute';
      String hourStr = hour < 10 ? '0$hour' : '$hour';
      return '$hourStr:$minStr $period';
    } catch (_) {
      return str;
    }
  }

  String _storedOrFallback(String? val, String fallback) {
    final s = val?.trim() ?? '';
    return (s.isNotEmpty && s.toLowerCase() != 'null') ? s : fallback;
  }

  void getStoredData() {
    operatorName.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyOperatorName), 'N/A');
    operatorPhone.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyOperatorPhone), 'N/A');
    operatorEmail.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyOperatorEmail), 'N/A');
    operatorCityState.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyOperatorCityState),
        'N/A');
    fatherName.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyFatherName), 'N/A');
    operatorId.value = _storedOrFallback(
        StorageService.to.getString(StorageService.keyLoginOperatorId), 'N/A');

    String? code = StorageService.to.getString(StorageService.keyCenterCode);
    centerCode.value = (code != null &&
            code.trim().isNotEmpty &&
            code.trim().toLowerCase() != 'null')
        ? code.trim()
        : '';

    String? name = StorageService.to.getString(StorageService.keyCenterName);
    if (name != null &&
        name.trim().isNotEmpty &&
        name.trim().toLowerCase() != 'null' &&
        name.trim().toLowerCase() != operatorName.value.trim().toLowerCase()) {
      centerName.value = name.trim();
    } else {
      centerName.value = '';
    }

    String? storedExam =
        StorageService.to.getString(StorageService.keyExamName);
    if (storedExam != null &&
        storedExam.trim().isNotEmpty &&
        storedExam.trim().toLowerCase() != 'null') {
      examName.value = storedExam.trim();
    } else {
      examName.value = '';
    }

    String sName = _cleanShiftName(
        StorageService.to.getString(StorageService.keyShift) ?? '');
    String sStartTime =
        StorageService.to.getString(StorageService.keyShiftStartTime) ?? '';
    String sEndTime =
        StorageService.to.getString(StorageService.keyShiftEndTime) ?? '';

    if (sName.isNotEmpty) {
      StorageService.to.setString(StorageService.keyShift, sName);
    }

    shift.value = sName;
    shiftStart.value = sStartTime;
    shiftEnd.value = sEndTime;

    String formattedShift = '';
    if (sStartTime.isNotEmpty && sEndTime.isNotEmpty) {
      String tStr = '${_formatTime(sStartTime)} - ${_formatTime(sEndTime)}';
      if (sName.isNotEmpty && sName != 'N/A') {
        formattedShift = '$sName ($tStr)';
      } else {
        formattedShift = tStr;
      }
    } else if (sName.isNotEmpty && sName != 'N/A') {
      formattedShift = sName;
    }

    shiftDisplay.value = formattedShift.isNotEmpty ? formattedShift : 'N/A';

    operatorRole.value =
        _storedOrFallback(StorageService.to.getOperatorRole(), 'operator');
    operatorAddress.value =
        _storedOrFallback(StorageService.to.getOperatorAddress(), 'N/A');
    operatorPhoto.value = StorageService.to.getOperatorPhoto() ?? '';
    operatorAadharFront.value =
        StorageService.to.getOperatorAadharFront() ?? '';
    operatorAadharBack.value = StorageService.to.getOperatorAadharBack() ?? '';

    int? capacity = StorageService.to.getInt(StorageService.keyCenterCapacity);
    centerCapacity.value = capacity != null ? capacity.toString() : 'N/A';

    // Global Stats from API response
    globalTotal.value =
        StorageService.to.getInt(StorageService.keyGlobalTotal) ?? 0;
    globalPresent.value =
        StorageService.to.getInt(StorageService.keyGlobalPresent) ?? 0;
    globalAbsent.value =
        StorageService.to.getInt(StorageService.keyGlobalAbsent) ?? 0;

    refreshLocalStats();
  }

  Future<void> fetchOperatorProfile() async {
    try {
      isProfileLoading.value = true;
      print("--- FETCHING OPERATOR PROFILE (MY-PROFILE) ---");
      final response = await ApiService.to.getMyProfile();

      if (response.statusCode == 200) {
        var responseData = json.decode(response.body);
        var res = OperatorProfileResponse.fromJson(responseData);
        if (res.status && res.data?.profile != null) {
          var profile = res.data!.profile!;
          await StorageService.to.saveOperatorProfile(profile);
          await StorageService.to.setBool(
              StorageService.keyIsProfileCompleted, res.profileCompleted);

          if (profile.name.isNotEmpty) operatorName.value = profile.name;
          if (profile.fatherName.isNotEmpty)
            fatherName.value = profile.fatherName;
          if (profile.mobileNumber.isNotEmpty)
            operatorPhone.value = profile.mobileNumber;
          if (profile.email.isNotEmpty &&
              profile.email.toLowerCase() != 'null') {
            operatorEmail.value = profile.email;
          } else {
            operatorEmail.value = _storedOrFallback(
              StorageService.to.getString(StorageService.keyOperatorEmail),
              'N/A',
            );
          }
          if (profile.address.isNotEmpty)
            operatorAddress.value = profile.address;
          if (profile.city.isNotEmpty || profile.state.isNotEmpty) {
            operatorCityState.value =
                "${profile.city}, ${profile.state}".trim();
          }
          operatorRole.value = _storedOrFallback(
            profile.role,
            _storedOrFallback(StorageService.to.getOperatorRole(), 'operator'),
          );
          if (profile.operatorId.isNotEmpty)
            operatorId.value = profile.operatorId;
          if (profile.photo.isNotEmpty) operatorPhoto.value = profile.photo;
          if (profile.aadharFront.isNotEmpty)
            operatorAadharFront.value = profile.aadharFront;
          if (profile.aadharBack.isNotEmpty)
            operatorAadharBack.value = profile.aadharBack;
        }
      }
    } catch (e) {
      print("Error fetching operator profile: $e");
    } finally {
      isProfileLoading.value = false;
    }
  }

  void refreshLocalStats() {
    var box = Hive.box('candidates_box');
    localTotal.value = box.length;
    localPresent.value =
        box.values.where((s) => (s as Map)['attendanceStatus'] == true).length;
    localAbsent.value = localTotal.value - localPresent.value;
  }

  String _cleanBase64(dynamic raw) {
    if (raw == null) return "";
    String str = raw.toString().trim();
    if (str.isEmpty) return "";
    if (str.contains(',')) {
      return str.split(',').last.trim();
    }
    return str;
  }

  Map<String, dynamic> _buildBiometricDataMap(Map<String, dynamic> student) {
    String leftBase64 = _cleanBase64(student['leftThumbBase64']);
    String rightBase64 = _cleanBase64(student['rightThumbBase64']);
    String fallbackTemplate = _cleanBase64(student['biometricTemplate'] ?? "");

    if (student['biometricData'] != null && student['biometricData'] is Map) {
      Map<String, dynamic> existing =
          Map<String, dynamic>.from(student['biometricData'] as Map);

      // Writer outputs 'Left_TemplateBase64' key; 'TemplateBase64' was never present
      String template = _cleanBase64(existing['Left_TemplateBase64'] ?? "");
      if (template.isEmpty)
        template = _cleanBase64(existing['TemplateBase64'] ?? "");
      if (template.isEmpty) template = fallbackTemplate;

      String rightTemplate =
          _cleanBase64(existing['Right_TemplateBase64'] ?? "");

      String wsqImg = leftBase64.isNotEmpty
          ? leftBase64
          : _cleanBase64(existing['WSQImage'] ?? "");
      String bmpImg = leftBase64.isNotEmpty
          ? leftBase64
          : _cleanBase64(existing['BMPBase64'] ?? wsqImg);
      int wsqSize =
          wsqImg.isNotEmpty ? wsqImg.length : (existing['WSQImageSize'] ?? 0);

      String rWsqImg = rightBase64.isNotEmpty
          ? rightBase64
          : _cleanBase64(existing['Right_WSQImage'] ?? "");
      String rBmpImg = rightBase64.isNotEmpty
          ? rightBase64
          : _cleanBase64(existing['Right_BMPBase64'] ?? rWsqImg);
      int rWsqSize = rWsqImg.isNotEmpty
          ? rWsqImg.length
          : (existing['Right_WSQImageSize'] ?? 0);

      return {
        "SerialNumber": existing['SerialNumber'] ?? "H54170101182",
        "ImageHeight": existing['ImageHeight'] ?? 400,
        "ImageWidth": existing['ImageWidth'] ?? 300,
        "ImageDPI": existing['ImageDPI'] ?? 500,
        "Left_ImageQuality":
            existing['Left_ImageQuality'] ?? existing['ImageQuality'] ?? 80,
        "Left_NFIQ": existing['Left_NFIQ'] ?? existing['NFIQ'] ?? 2,
        "Left_TemplateBase64": template,
        "Left_WSQImageSize": wsqSize,
        "Left_WSQImage": wsqImg,
        "Left_BMPBase64": bmpImg,
        "Right_ImageQuality": existing['Right_ImageQuality'] ?? 80,
        "Right_NFIQ": existing['Right_NFIQ'] ?? 2,
        "Right_TemplateBase64": rightTemplate,
        "Right_WSQImageSize": rWsqSize,
        "Right_WSQImage": rWsqImg,
        "Right_BMPBase64": rBmpImg,
      };
    }

    return {
      "SerialNumber": "H54170101182",
      "ImageHeight": 400,
      "ImageWidth": 300,
      "ImageDPI": 500,
      "Left_ImageQuality": 80,
      "Left_NFIQ": 2,
      "Left_TemplateBase64": fallbackTemplate,
      "Left_WSQImageSize": leftBase64.length,
      "Left_WSQImage": leftBase64,
      "Left_BMPBase64": leftBase64,
      "Right_ImageQuality": 80,
      "Right_NFIQ": 2,
      "Right_TemplateBase64": '',
      "Right_WSQImageSize": rightBase64.length,
      "Right_WSQImage": rightBase64,
      "Right_BMPBase64": rightBase64,
    };
  }

  Map<String, dynamic> _buildStudentSyncReport(Map<String, dynamic> student,
      {String? operatorId, String? examId, String? shiftId, String? centerId}) {
    String livePhoto = _cleanBase64(student['livePhotoBase64']);
    String rightThumb = _cleanBase64(student['rightThumbBase64']);
    String leftThumb = _cleanBase64(student['leftThumbBase64']);
    Map<String, dynamic> bData = _buildBiometricDataMap(student);
    // Fixed when captured. Records queued by an older version hold local time.
    String time(String key, String other) => utcTime(
        DateTime.tryParse(student[key]?.toString() ?? '') ??
            DateTime.tryParse(student[other]?.toString() ?? '') ??
            DateTime.now());

    return {
      // Required, 1 to 128 characters. The same on every retry of one
      // submission, so the server can recognise a repeat.
      "clientRecordId": student['captureId']?.toString() ??
          '${student['id'] ?? student['_id']}_${student['attendanceTime'] ?? ''}',

      // Exact API structure requested by USER:
      "studentId": student['id'] ?? student['_id'] ?? "",
      "photo": livePhoto,
      "left_thumbnail": leftThumb,
      "right_thumbnail": rightThumb,
      "biometricData": bData,
      "attendanceTime": time('attendanceTime', 'biometricTime'),
      "biometricTime": time('biometricTime', 'attendanceTime'),
      // The fingerprint scanner's serial number.
      "capturedDevice":
          student['capturedDevice']?.toString() ?? bData['SerialNumber'],
      "operatorId": operatorId ?? student['operatorId']?.toString() ?? "",

      // Legacy/Demographic details to prevent backend validation errors if any
      "applicationId": student['applicationId'] ?? "",
      "rollno": student['rollNo'] ?? student['rollno'] ?? "",
      "name": student['name'] ?? "",
      "fatherName": student['fatherName'] ?? "",
      "motherName": student['motherName'] ?? "",
      "email": student['email'] ?? "",
      "mobile": student['mobile'] ?? "",
      "address": student['address'] ?? "",
      "examId": student['examId'] ?? examId ?? "",
      "examName": student['examName'] ?? student['exam_name'] ?? examName.value,
      "shiftId": student['shiftId'] ?? shiftId ?? "",
      "shiftName": student['shiftName'] ?? "",
      "shiftStart": student['shiftStart'] ?? "",
      "shiftEnd": student['shiftEnd'] ?? "",
      "centerId": student['centerId'] ?? centerId ?? "",
      "centerName": student['centerName'] ?? centerName.value,
      "centerCode": student['centerCode'] ?? centerCode.value,
      "centerState": student['centerState'] ?? "",
      "centerDistrict": student['centerDistrict'] ?? "",
      "leftThumbnail": leftThumb,
      "rightThumbnail": rightThumb,
      "biometricTemplate":
          student['biometricTemplate'] ?? (bData['TemplateBase64'] ?? ""),
    };
  }

  /// The exact body of the bulk attendance request, for upload and phone copy.
  Json uploadBody(Json student) {
    final session = StorageService.to;
    // Login is a registrar account. The server rejects a record whose operator
    // is not that account, and the profile document has a different ID.
    final account = [
      session.getString(StorageService.keyRegistrarId),
      session.getString(StorageService.keyOperatorIdDb),
      session.getLoginOperatorId(),
    ].firstWhereOrNull((id) => id?.trim().isNotEmpty == true);
    return {
      'attendance_data': [
        _buildStudentSyncReport(student,
            operatorId: account,
            examId: session.getString('exam_id'),
            shiftId: session.getString('shift_id'),
            centerId: session.getString('center_id'))
      ]
    };
  }

  Future<void> backgroundSync() => _sync(manual: false);
  Future<void> syncAndUploadData() => _sync(manual: true);

  Future<void> _sync({required bool manual}) async {
    if (_isBackgroundSyncRunning) {
      _runAgain = true;
      return;
    }
    final session = StorageService.to;
    final scope = CaptureScope.operator();
    final token = session.getToken();
    if (!session.isLoggedIn() || !scope.valid || token == null || token.isEmpty)
      return;
    bool active() =>
        !isClosed &&
        session.isLoggedIn() &&
        session.getToken() == token &&
        CaptureScope.operator().key == scope.key;
    _isBackgroundSyncRunning = true;
    isLoading.value = manual;
    int success = 0, failed = 0, already = 0;
    String reason = '';
    try {
      final box = Hive.box('candidates_box');
      final store = await CaptureStore.instance;
      final work = <String>{};
      String idOf(Map row) => (row['id'] ?? row['_id'] ?? '').toString();
      // Legacy Hive-only records stay retryable during an upgrade.
      for (int i = 0; i < box.length; i++) {
        final row = box.getAt(i) as Map;
        if (row['attendanceStatus'] != true ||
            row['syncStatus'] == true ||
            !scope.accepts(row) ||
            idOf(row).isEmpty) continue;
        if (row['captureId'] == null && !hasLocalCapture(row)) {
          // Came from the server's list. Clear a wrong failed mark.
          await box.putAt(i,
              Json.from(row)..addAll({'syncStatus': true, 'syncFailed': false}));
        } else if (isUnsentLegacyRecord(row) ||
            (row['captureBackup'] != null &&
                row['captureScope'] == scope.key)) {
          work.add(idOf(row));
        }
      }
      final queued = await store.queued(scope).toList();
      if (queued.isEmpty && work.isEmpty) {
        if (manual && active())
          Get.snackbar('All synced', 'No pending attendance.');
        return;
      }
      final total = queued.length > work.length ? queued.length : work.length;
      int indexFor(String id) {
        for (int i = 0; i < box.length; i++) {
          final item = box.getAt(i) as Map;
          if (idOf(item) == id && scope.accepts(item)) return i;
        }
        return -1;
      }

      Future<void> send(Json student, CaptureFolder? folder) async {
        if (!active()) return;
        final id = idOf(student);
        if (id.isEmpty ||
            !scope.accepts(student) ||
            (folder != null && student['captureScope'] != scope.key)) {
          failed++;
          return;
        }
        work.remove(id);
        final index = indexFor(id);
        if (folder != null &&
            index >= 0 &&
            (box.getAt(index) as Map)['captureId'] != student['captureId']) {
          final summary = await folder.operatorRow(student);
          if (active() && indexFor(id) == index)
            await box.putAt(index, summary);
        }
        try {
          final count = (success + already + failed).clamp(0, total);
          await NotificationService().showProgressNotification(
              count, total, (count * 100 / total).round());
        } catch (_) {}
        if (!active()) return;
        final body = uploadBody(student);
        // The phone folder is an extra copy. It must never hold up an upload.
        Future<void> copy(CopyState state) async {
          try {
            await PhoneCopy.operator(scope, student, body, state: state)
                .save(askPermission: false);
          } catch (_) {}
        }

        await copy(CopyState.pending);
        if (!active()) return;
        bool accepted = false, onServer = false;
        try {
          final response = await http
              .post(
                Uri.parse('${ApiService.baseUrl}/attendance-reports/bulk'),
                headers: {
                  'Content-Type': 'application/json',
                  'Authorization': 'Bearer $token'
                },
                body: jsonEncode(body),
              )
              .timeout(const Duration(seconds: 35));
          accepted = acceptedSubmission(response.statusCode, response.body);
          onServer = !accepted &&
              attendanceAlreadyRecorded(response.statusCode, response.body);
          if (!accepted && !onServer) {
            reason = submissionFailure(response.statusCode, response.body);
          }
        } on TimeoutException {
          reason = 'Server took too long to reply';
        } catch (_) {
          reason = 'No connection to the server';
        }
        if (onServer) {
          debugPrint('Attendance already on the server. Capture kept here.');
        } else if (!accepted) {
          debugPrint('Attendance not confirmed: $reason');
        }
        final done = accepted || onServer;
        // An old response must never overwrite a later recapture or roster.
        final current = active() ? indexFor(id) : -1;
        if (current >= 0) {
          final row = Json.from(box.getAt(current) as Map);
          if (row['captureId'] == student['captureId'] &&
              row['attendanceTime'] == student['attendanceTime']) {
            row['syncStatus'] = done;
            row['syncFailed'] = !done;
            await box.putAt(current, row);
            await box.flush();
          }
        }
        if (done) {
          // Mark first: acknowledging unlocks this candidate for recapture.
          // The encrypted capture itself stays on the device.
          await copy(accepted ? CopyState.synced : CopyState.alreadyOnServer);
          await folder?.acknowledge();
          accepted ? success++ : already++;
        } else {
          failed++;
        }
      }

      for (final folder in queued) {
        if (!active()) break;
        try {
          final submission = await folder.read('submission');
          if (submission != null) await send(submission, folder);
        } catch (_) {
          failed++;
        }
      }
      for (final id in work.toList()) {
        if (!active()) break;
        final i = indexFor(id);
        if (i < 0) continue;
        final row = Json.from(box.getAt(i) as Map);
        if (row['syncStatus'] == true) continue;
        try {
          final saved = await store.operatorRecord(scope, row);
          await send(saved, null);
        } catch (_) {
          failed++;
        }
      }
      if (!active()) return;
      refreshLocalStats();
      if (manual)
        Get.snackbar('Attendance sync', '$success uploaded · $failed pending${already == 0 ? '' : '\n$already already on the server, new capture kept on this phone only'}${reason.isEmpty ? '' : '\n$reason'}');
      try {
        if (failed == 0 && success > 0) {
          await NotificationService().showSuccessNotification();
        } else {
          await NotificationService().cancelNotification();
        }
      } catch (_) {}
    } catch (_) {
      if (manual && active())
        Get.snackbar('Sync incomplete', 'Check local storage and retry.');
    } finally {
      _isBackgroundSyncRunning = false;
      isLoading.value = false;
      if (_runAgain && active()) {
        _runAgain = false;
        unawaited(backgroundSync());
      }
    }
  }
}
