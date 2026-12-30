import 'dart:convert';
import 'dart:io';
import 'package:exam_shadule_new/controller/dashboard_controller.dart';
import 'package:exam_shadule_new/services/capture_store.dart';
import 'package:exam_shadule_new/services/storage_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'operator can recover the Hive view from a queued folder and retry without losing either template',
      () async {
    final dir = await Directory.systemTemp.createTemp('operator-sync-');
    Hive.init(dir.path);
    addTearDown(() async {
      Get.reset();
      await Hive.close();
      await dir.delete(recursive: true);
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'is_logged_in': true,
      'token': 'test',
      'login_operator_id': 'staff',
      'operator_id_db': 'profile-document',
      'registrar_id': 'account',
      'exam_id': 'exam',
      'center_id': 'center',
      'shift_id': 'am',
    });
    Get.put(await StorageService().init());
    final box = await Hive.openBox('candidates_box');
    final store = await CaptureStore.instance;
    final scope = CaptureScope.operator();
    final candidate = {'id': 'candidate', 'rollNo': '001'};
    await box.add(candidate);
    final folder = await store.begin(scope, candidate);
    final row = {
      ...candidate,
      'captureId': 'first',
      'captureScope': scope.key,
      'attendanceStatus': true,
      'syncStatus': false,
      'attendanceTime': '2026-01-01T09:00:00.000Z',
      'capturedDevice': 'SCANNER-1',
      'biometricTime': '2026-01-01T12:34:56',
      'biometricData': {
        'Left_TemplateBase64': 'leftTemplate',
        'Right_TemplateBase64': 'rightTemplate'
      },
      'livePhotoBase64': 'photo',
      'leftThumbBase64': 'left',
      'rightThumbBase64': 'right',
    };
    await folder.submit(row);
    final sync = DashboardController();
    final reports = <Json>[];
    Json phone(String name) => jsonDecode(
        File('${dir.path}/SecureExam/Operator_staff/001/$name')
            .readAsStringSync());
    Future<void> run(String body) => http.runWithClient(
        () => sync.backgroundSync(),
        () => MockClient((request) async {
              reports.add(
                  (jsonDecode(request.body)['attendance_data'] as List).single);
              return http.Response(body, 200);
            }));
    await run('{"success":false}');
    expect(reports, hasLength(1));
    expect(await folder.pending, isTrue);
    expect((phone('upload.json')['attendance_data'] as List).single,
        reports.single);
    expect(phone('status.json')['state'], 'pending');
    expect(reports.single['operatorId'], 'account');
    expect(reports.single['clientRecordId'], 'first');
    // Synced long after the capture: the capture time is what is sent. A local
    // time from an older version is converted, not relabelled.
    expect(reports.single['attendanceTime'], '2026-01-01T09:00:00.000Z');
    expect(reports.single['biometricTime'],
        utcTime(DateTime.parse('2026-01-01T12:34:56')));
    expect(reports.single['capturedDevice'], 'SCANNER-1');
    final view = box.getAt(0) as Map;
    expect(view['syncFailed'], isTrue);
    expect(view['biometricData'], isNull);
    expect(view['leftThumbBase64'], isNull);
    expect(view['captureBackup'], isA<Uint8List>());
    await run('{"success":true}');
    expect(reports.last, reports.first);
    expect(
        reports.last['biometricData']['Left_TemplateBase64'], 'leftTemplate');
    expect(
        reports.last['biometricData']['Right_TemplateBase64'], 'rightTemplate');
    expect(await folder.pending, isFalse);
    expect(phone('status.json')['state'], 'synced');
    final reopened = await store.operatorRecord(scope, box.getAt(0));
    expect(reopened['syncStatus'], isTrue);
    expect(reopened['livePhotoBase64'], 'photo');
    await run('{"success":true}');
    expect(reports, hasLength(2));

    // Present in the downloaded list: nothing to upload, no failed mark.
    await box.add({
      'id': 'other',
      'rollNo': '002',
      'attendanceStatus': true,
      'attendanceTime': '2026-01-01T07:00:00Z',
      'syncFailed': true
    });
    await run('{"success":true}');
    expect(reports, hasLength(2));
    expect((box.getAt(1) as Map)['syncStatus'], isTrue);
    expect((box.getAt(1) as Map)['syncFailed'], isFalse);
    expect(Directory('${dir.path}/SecureExam/Operator_staff/002').existsSync(),
        isFalse);

    // Captured again although the server already has this candidate.
    final again = await store.begin(scope, candidate);
    await again.submit({...row, 'captureId': 'second'});
    const refused = '{"status":false,"summary":{"total":1,"synced":0,'
        '"already_synced":0,"failed":1},"results":[{"errorReason":'
        '"Attendance has already been completed for this candidate."}]}';
    await run(refused);
    expect(reports, hasLength(3));
    expect(await again.pending, isFalse);
    expect((box.getAt(0) as Map)['syncStatus'], isTrue);
    expect((box.getAt(0) as Map)['syncFailed'], isFalse);
    expect(phone('status.json')['state'], 'alreadyOnServer');
    expect((await store.operatorRecord(scope, box.getAt(0)))['livePhotoBase64'],
        'photo');
    await run(refused);
    expect(reports, hasLength(3));
  });
}
