import 'dart:convert';
import 'dart:io';

import 'package:exam_shadule_new/controller/device_info_controller.dart';
import 'package:exam_shadule_new/services/admit_card.dart';
import 'package:exam_shadule_new/screens/admit_card_scanner.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:exam_shadule_new/services/capture_store.dart';
import 'package:exam_shadule_new/verifier/controller/candidate_detail_controller.dart';
import 'package:exam_shadule_new/verifier/controller/candidates_controller.dart';
import 'package:exam_shadule_new/verifier/models/pending_verification.dart';
import 'package:exam_shadule_new/verifier/services/api_service.dart';
import 'package:exam_shadule_new/verifier/services/storage_service.dart';
import 'package:exam_shadule_new/verifier/services/sync_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _Sync extends VerifierSyncService {
  bool online = false;
  @override
  Future<bool> isOnline() async => online;
}

class _Api extends VerifierApiService {
  final sent = <Json>[];
  String? confirmedId;
  bool connected = true;
  @override
  Future<http.Response> get(String url,
      {Map<String, String>? queryParams}) async {
    if (!connected) throw const SocketException('offline');
    final row = {
      'id': 'candidate',
      'rollNo': '0042',
      'name': 'Fixture',
      'photo': 'https://example.org/EXAM/0001234567890/photo.jpg',
      'examId': 'exam',
      'centerId': 'center',
      'biometric': {
        'leftTemplateBase64': base64Encode(List.filled(65, 1)),
        'rightTemplateBase64': base64Encode(List.filled(65, 2)),
      },
    };
    return http.Response(
        jsonEncode({
          'data': url == VerifierApiService.urlCandidates ? [row] : row
        }),
        200);
  }

  @override
  Future<http.Response> post(String url, dynamic body) async {
    final item = (body['items'] as List).single as Json;
    sent.add(item);
    return http.Response(
        jsonEncode({
          'status': true,
          'data': {
            'synced': [confirmedId]
          }
        }),
        200);
  }
}

class _Scanner extends DeviceInfoController {
  @override
  Future<bool> scanFingerPrint(
      {String scanType = 'left', bool showToasts = true}) async {
    final bytes = Uint8List.fromList([scanType == 'left' ? 1 : 2]);
    if (scanType == 'left') {
      leftFingerprintImage = bytes;
    } else {
      rightFingerprintImage = bytes;
    }
    fingerprintTemplate = bytes;
    fingerprintIsoTemplate = bytes;
    qualityScore = 91;
    serialNumber = 'fixture';
    return true;
  }

  @override
  Future<Json> matchFingerprint(
          Uint8List liveTemplate, Uint8List enrolledTemplate,
          {Uint8List? liveIsoTemplate}) async =>
      {
        'matched': liveTemplate.first == enrolledTemplate.first &&
            liveIsoTemplate?.first == liveTemplate.first,
        'score': 93,
      };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Only linear barcodes can select a candidate. Preserve leading zeros.',
      () {
    const qr = Barcode(format: BarcodeFormat.qrCode, rawValue: '0042');
    const matrix = Barcode(format: BarcodeFormat.dataMatrix, rawValue: '0042');
    const blank = Barcode(format: BarcodeFormat.code128, rawValue: ' ');
    const code = Barcode(format: BarcodeFormat.code128, rawValue: '0042');
    const other = Barcode(format: BarcodeFormat.code39, rawValue: '0008');
    expect(
        readAdmitBarcode(const BarcodeCapture(barcodes: [qr, matrix, blank])),
        isNull);
    final card =
        readAdmitBarcode(const BarcodeCapture(barcodes: [qr, code, code]));
    expect(card!.matches({'id': 'a', 'rollNo': '0042'}), isTrue);
    expect(card.matches({'id': 'a', 'rollNo': '42'}), isFalse);
    expect(
        () => readAdmitBarcode(const BarcodeCapture(barcodes: [code, other])),
        throwsFormatException);
    for (final format in [
      BarcodeFormat.code39,
      BarcodeFormat.code93,
      BarcodeFormat.codabar,
      BarcodeFormat.itf14,
      BarcodeFormat.ean8,
      BarcodeFormat.ean13,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE
    ]) {
      expect(admitCardBarcodeFormats, contains(format));
    }
  });
  test(
      'Barcode to interrupted verification, offline submit, session change and retry',
      () async {
    final dir = await Directory.systemTemp.createTemp('exam-flow-');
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
      'vse_is_logged_in': true,
      'vse_token': 'test',
      'vse_verifier_id': 'staff',
      'vse_exam_id': 'exam',
      'vse_center_id': 'center',
    });
    final prefs = Get.put(await VerifierStorageService().init());
    final api = _Api();
    Get.put<VerifierApiService>(api);
    Get.put<DeviceInfoController>(_Scanner());
    final sync = _Sync();
    await sync.init(await Hive.openBox('legacy'));
    final list = VerifierCandidatesController();
    final card = readAdmitBarcode(const BarcodeCapture(barcodes: [
      Barcode(format: BarcodeFormat.code128, rawValue: '0042'),
    ]));
    final c = await list.resolveCard(card!);
    expect(c?.id, 'candidate');
    final first = VerifierCandidateDetailController()..setCandidate(c!);
    await first.loadDetail(c.id);
    expect(first.ready.value, isTrue);
    await first.scanFinger(side: 'left');
    expect(first.isLeftCaptured, isTrue);
    expect(first.canSubmitVerification, isFalse);
    Json phone(String name) => jsonDecode(
        File('${dir.path}/SecureExam/Verifier_staff/0042/$name')
            .readAsStringSync());
    // Saved on its own after the first finger, without any button.
    expect((phone('upload.json')['items'] as List).single['leftThumb'], 'AQ==');
    expect(phone('status.json')['state'], 'draft');
    first.onClose();

    api.connected = false;
    final again = await VerifierCandidatesController()
        .resolveCard(AdmitCard.parse('0001234567890'));
    expect(again?.id, c.id);
    final next = VerifierCandidateDetailController()..setCandidate(again!);
    await next.loadDetail(c.id);
    expect(next.isLeftCaptured, isTrue);
    expect(next.biometricMatch.value, isTrue);
    await next.scanFinger(side: 'right');
    expect(next.canSubmitVerification, isTrue);
    final payload = next.buildPayload();
    expect(payload['leftThumb'], 'AQ==');
    expect(payload['rightThumb'], 'Ag==');
    final record = PendingVerification(
        clientSyncId: payload['clientSyncId'],
        candidateId: c.id,
        rollNo: c.rollNo,
        candidateName: c.name,
        verificationStatus: 'verified',
        payload: {...payload, 'candidateId': c.id},
        createdAt: DateTime.now().toIso8601String());
    final folder =
        (await CaptureStore.instance).folder(CaptureScope.verifier(), c.id);
    await folder.submit(record.toJson());
    expect(await sync.sendQueued(record), isFalse);
    expect(sync.pendingCount, 1);
    expect(api.sent, isEmpty);
    sync.online = true;
    await prefs.saveVerifierId('another');
    await sync.syncAll();
    expect(api.sent, isEmpty);
    await prefs.saveVerifierId('staff');
    final partial = await sync.syncAll();
    expect(partial.failed, 1);
    expect(await folder.pending, isTrue);
    api.confirmedId = record.clientSyncId;
    final result = await sync.syncAll();
    expect(result.success, 1);
    expect(sync.pendingCount, 0);
    expect(await folder.pending, isFalse);
    expect(api.sent.length, 2);
    expect((phone('upload.json')['items'] as List).single, api.sent.last);
    expect(phone('status.json')['state'], 'synced');
    expect(api.sent.first, api.sent.last);
    expect(api.sent.last['clientSyncId'], record.clientSyncId);
    next.onClose();
  });
}
