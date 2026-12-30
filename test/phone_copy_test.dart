import 'dart:convert';
import 'dart:io';

import 'package:exam_shadule_new/controller/device_info_controller.dart';
import 'package:exam_shadule_new/services/capture_store.dart';
import 'package:exam_shadule_new/services/phone_copy.dart';
import 'package:exam_shadule_new/verifier/controller/candidate_detail_controller.dart';
import 'package:exam_shadule_new/verifier/models/candidate.dart';
import 'package:exam_shadule_new/verifier/services/api_service.dart';
import 'package:exam_shadule_new/verifier/services/storage_service.dart';
import 'package:exam_shadule_new/widgets/save_to_phone_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _OfflineApi extends VerifierApiService {
  @override
  Future<http.Response> get(String url, {Map<String, String>? queryParams}) =>
      throw const SocketException('offline');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  const jpg = [0xFF, 0xD8, 0xFF, 1];
  const png = [0x89, 0x50, 0x4E, 0x47, 2];

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('phone-copy-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => dir.path);
  });
  tearDown(() async {
    Get.reset();
    await dir.delete(recursive: true);
  });

  final scope = CaptureScope('operator', 'OP/7', 'exam', 'center', 'am');
  PhoneCopy copy(String photo,
          {String id = 'c1',
          String capture = '',
          CopyState state = CopyState.draft,
          CaptureScope? at}) =>
      PhoneCopy(
          scope: at ?? scope,
          candidateId: id,
          rollNo: '../11/01',
          captureId: capture,
          state: state,
          body: {
            'attendance_data': [
              {'name': 'उम्मीदवार', 'photo': photo}
            ]
          },
          images: {'live_photo': photo, 'left_thumb': 'https://example.org/a'});
  Json read(String folder, String name) =>
      jsonDecode(File(p.join(folder, name)).readAsStringSync());
  List<String> names(String folder) => Directory(folder)
      .listSync()
      .map((e) => p.basename(e.path))
      .toList()
    ..sort();

  test('one folder per login and candidate, updated in the upload format',
      () async {
    final path = await copy(base64Encode(jpg)).save();
    expect(path, p.join(dir.path, 'SecureExam', 'Operator_OP_7', '___11_01'));
    expect(names(path), ['live_photo.jpg', 'status.json', 'upload.json']);
    expect(read(path, 'status.json')['state'], 'draft');

    final photo = base64Encode([...jpg, 9]);
    expect(
        await copy(photo, capture: 'A', state: CopyState.pending).save(), path);
    expect(read(path, 'upload.json'), {
      'attendance_data': [
        {'name': 'उम्मीदवार', 'photo': photo}
      ]
    });
    expect(File(p.join(path, 'live_photo.jpg')).readAsBytesSync(), [...jpg, 9]);
    // The same submission sent with corrected data replaces its JSON.
    await copy(base64Encode(png), capture: 'A', state: CopyState.pending).save();
    await copy(photo, capture: 'A', state: CopyState.pending).save();
    expect(names(path).where((n) => n.startsWith('previous_')), isEmpty);
    await File(p.join(path, 'live_photo.png')).delete();
    await copy(photo, capture: 'A', state: CopyState.synced).save();
    expect(read(path, 'status.json')['state'], 'synced');
    expect(names(path), ['live_photo.jpg', 'status.json', 'upload.json']);

    // A recapture keeps the JSON that was already submitted.
    await copy(base64Encode(jpg)).save();
    final kept = names(path).where((n) => n.startsWith('previous_')).single;
    expect((read(path, kept)['attendance_data'] as List).single['photo'], photo);
    expect(await File(p.join(dir.path, 'SecureExam', '.nomedia')).exists(),
        isTrue);
  });

  test('folders move out of Documents without replacing newer ones', () async {
    final from = Directory(p.join(dir.path, 'Documents', 'SecureExam'));
    final to = Directory(p.join(dir.path, 'SecureExam'));
    void put(Directory at, String path, String text) =>
        File(p.join(at.path, path))
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
    String get(Directory at, String path) =>
        File(p.join(at.path, path)).readAsStringSync();

    await PhoneCopy.mergeFolders(from, to); // Nothing to move yet.
    expect(await to.exists(), isFalse);

    put(from, '.nomedia', '');
    put(from, 'Operator_1/001/upload.json', 'one');
    await PhoneCopy.mergeFolders(from, to);
    expect(get(to, 'Operator_1/001/upload.json'), 'one');
    expect(File(p.join(to.path, '.nomedia')).existsSync(), isTrue);
    expect(await from.exists(), isFalse);

    put(from, 'Operator_1/001/upload.json', 'older');
    put(from, 'Operator_1/002/upload.json', 'two');
    put(from, 'Verifier_1/001/upload.json', 'three');
    await PhoneCopy.mergeFolders(from, to);
    expect(get(to, 'Operator_1/001/upload.json'), 'one');
    expect(get(from, 'Operator_1/001/upload.json'), 'older');
    expect(get(to, 'Operator_1/002/upload.json'), 'two');
    expect(get(to, 'Verifier_1/001/upload.json'), 'three');
  });

  test('same roll number of another candidate or exam is never overwritten',
      () async {
    // Started together on purpose: saves must not mix.
    final paths = await Future.wait([
      copy(base64Encode(jpg)).save(),
      copy(base64Encode(png), id: 'c2').save(),
      copy(base64Encode(jpg), at: CaptureScope('operator', 'OP/7', 'x', 'center'))
          .save(),
      copy(base64Encode(jpg), at: CaptureScope('verifier', 'OP/7', 'exam', 'center'))
          .save(),
    ]);
    expect(paths.toSet(), hasLength(4));
    expect(await copy(base64Encode(png), id: 'c2').save(), paths[1]);
    expect(names(paths[1]), contains('live_photo.png'));
    expect(paths.last, contains('Verifier_OP_7'));
  });

  test('manual mode and remarks survive a restart and can be saved to phone',
      () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'vse_is_logged_in': true,
      'vse_token': 'test',
      'vse_verifier_id': 'staff',
      'vse_exam_id': 'exam',
      'vse_center_id': 'center',
    });
    Get.put(await VerifierStorageService().init());
    Get.put<VerifierApiService>(_OfflineApi());
    Get.put(DeviceInfoController());
    final person = Candidate.fromJson({
      'id': 'candidate',
      'rollNo': '0042',
      'name': 'Fixture',
      'examId': 'exam',
      'centerId': 'center'
    });
    final first = VerifierCandidateDetailController()..setCandidate(person);
    await first.loadDetail(person.id);
    expect(first.ready.value, isTrue);
    await expectLater(
        first.saveToPhone(), throwsA(isA<PhoneCopyException>()));
    first.toggleManualVerification(true);
    first.toggleManualVerification(false);
    first.toggleManualVerification(true);
    first.remarksCtl.text = 'Thumb injured';
    first.onRemarksChanged('Thumb injured');
    // Closed before the typing delay ends.
    first.onClose();

    final folder = (await CaptureStore.instance)
        .folder(CaptureScope.verifier(), person.id);
    // Windows locks a file while it is written, so give the save time first.
    for (var i = 0; i < 10; i++) {
      await Future.delayed(const Duration(milliseconds: 300));
      try {
        if ((await folder.read('manual'))?['remarks'] == 'Thumb injured') break;
      } on FileSystemException {
        continue;
      }
    }
    final next = VerifierCandidateDetailController()..setCandidate(person);
    await next.loadDetail(person.id);
    expect(next.isManualVerification.value, isTrue);
    expect(next.remarksCtl.text, 'Thumb injured');
    expect(next.canSubmitVerification, isTrue);

    final path = await next.saveToPhone();
    expect(p.split(path).reversed.take(2), ['0042', 'Verifier_staff']);
    var item = (read(path, 'upload.json')['items'] as List).single;
    expect(item['candidateId'], person.id);
    expect(item['manualVerification'], isTrue);
    expect(item['remarks'], 'Thumb injured');
    expect(read(path, 'status.json')['state'], 'draft');

    // Once queued, the copy is exactly what was submitted.
    final payload = {
      ...next.buildPayload(),
      'candidateId': person.id,
      'clientSyncId': 'sync-1'
    };
    await folder.submit({'clientSyncId': 'sync-1', 'payload': payload});
    await expectLater(folder.saveManual({}), throwsStateError);
    expect(await next.saveToPhone(), path);
    item = (read(path, 'upload.json')['items'] as List).single;
    expect(item, payload);
    expect(read(path, 'status.json')['state'], 'pending');
    next.onClose();
  });

  testWidgets('a path below the visible area is scrolled into view',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                    height: 300,
                    child: SingleChildScrollView(
                        child: Column(children: [
                      const SizedBox(height: 240),
                      SaveToPhoneButton(onSave: () async => '/storage/x/42'),
                    ])))))));
    await tester.tap(find.text('SAVE TO PHONE STORAGE'));
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.textContaining('/storage/x/42')).dy,
        lessThanOrEqualTo(300));
  });

  testWidgets('button shows the automatic path, then a later error',
      (tester) async {
    Widget app(String? path, String? error) => MaterialApp(
        home: Scaffold(
            body: SaveToPhoneButton(
                path: path,
                error: error,
                onSave: () async => throw const PhoneCopyException('No space'))));
    await tester.pumpWidget(app(null, null));
    await tester.pumpWidget(app('/storage/x/42', null));
    expect(find.textContaining('/storage/x/42'), findsOneWidget);
    await tester.tap(find.text('SAVE TO PHONE STORAGE'));
    await tester.pumpAndSettle();
    expect(find.text('No space'), findsOneWidget);
    await tester.pumpWidget(app(null, 'Not updated'));
    expect(find.text('Not updated'), findsOneWidget);
    expect(find.textContaining('/storage/x/42'), findsNothing);
  });
}
