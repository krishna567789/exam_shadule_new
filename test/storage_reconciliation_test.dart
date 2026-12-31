import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:exam_shadule_new/services/capture_store.dart';
import 'package:exam_shadule_new/services/phone_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;
  late CaptureStore store;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('storage-reconcile-');
    final key = await AesGcm.with256bits().newSecretKey();
    store = CaptureStore(Directory(p.join(tempDir.path, 'store')), key);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<Directory> writeCopy({
    required Directory root,
    required String roleFolder,
    required String rollFolder,
    required Map<String, dynamic> status,
    required Map<String, dynamic> upload,
  }) async {
    final folder = Directory(p.join(root.path, roleFolder, rollFolder));
    await folder.create(recursive: true);
    await File(p.join(folder.path, 'status.json'))
        .writeAsString(jsonEncode(status));
    await File(p.join(folder.path, 'upload.json'))
        .writeAsString(jsonEncode(upload));
    return folder;
  }

  test('scanMatchingCopies isolates by role, user, exam, center and shift',
      () async {
    final root = Directory(p.join(tempDir.path, 'SecureExam'));
    final scope = CaptureScope('operator', 'OP1', 'EX1', 'CEN1', 'S1');

    // Valid matching record
    await writeCopy(
      root: root,
      roleFolder: 'Operator_OP1',
      rollFolder: '1001',
      status: {
        'candidateId': 'c1',
        'rollNo': '1001',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
        'captureId': 'cap-1',
        'state': 'pending',
        'updatedAt': '2026-12-31T10:00:00.000Z',
      },
      upload: {
        'attendance_data': [
          {'studentId': 'c1', 'rollno': '1001', 'name': 'Valid Student'}
        ],
      },
    );

    // Wrong shift
    await writeCopy(
      root: root,
      roleFolder: 'Operator_OP1',
      rollFolder: '1002',
      status: {
        'candidateId': 'c2',
        'rollNo': '1002',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S2',
        'captureId': 'cap-2',
        'state': 'pending',
      },
      upload: {
        'attendance_data': [
          {'studentId': 'c2', 'rollno': '1002'}
        ],
      },
    );

    // Wrong operator account
    await writeCopy(
      root: root,
      roleFolder: 'Operator_OP2',
      rollFolder: '1003',
      status: {
        'candidateId': 'c3',
        'rollNo': '1003',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
        'captureId': 'cap-3',
        'state': 'pending',
      },
      upload: {
        'attendance_data': [
          {'studentId': 'c3', 'rollno': '1003'}
        ],
      },
    );

    // Draft should be ignored
    await writeCopy(
      root: root,
      roleFolder: 'Operator_OP1',
      rollFolder: '1004',
      status: {
        'candidateId': 'c4',
        'rollNo': '1004',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
        'captureId': 'cap-4',
        'state': 'draft',
      },
      upload: {
        'attendance_data': [
          {'studentId': 'c4', 'rollno': '1004'}
        ],
      },
    );

    // Mismatched studentId inside upload.json
    await writeCopy(
      root: root,
      roleFolder: 'Operator_OP1',
      rollFolder: '1005',
      status: {
        'candidateId': 'c5',
        'rollNo': '1005',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
        'captureId': 'cap-5',
        'state': 'pending',
      },
      upload: {
        'attendance_data': [
          {'studentId': 'OTHER', 'rollno': '1005'}
        ],
      },
    );

    final matches =
        await PhoneCopy.scanMatchingCopies(scope, rootsOverride: [root]);
    expect(matches.length, 1);
    expect(matches.single.candidateId, 'c1');
    expect(matches.single.captureId, 'cap-1');

    // markState updates only status.json and keeps upload.json untouched.
    await matches.single.markState(CopyState.synced);
    final updatedStatus = jsonDecode(
      await File(p.join(matches.single.folder.path, 'status.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    final uploadAfter = jsonDecode(
      await File(p.join(matches.single.folder.path, 'upload.json'))
          .readAsString(),
    ) as Map<String, dynamic>;
    expect(updatedStatus['state'], 'synced');
    expect((uploadAfter['attendance_data'] as List).single['name'],
        'Valid Student');
  });

  test('scanMatchingCopies deduplicates roots and prefers synced over pending',
      () async {
    final rootA = Directory(p.join(tempDir.path, 'Documents', 'SecureExam'));
    final rootB = Directory(p.join(tempDir.path, 'Top', 'SecureExam'));
    final scope = CaptureScope('verifier', 'VER1', 'EX1', 'CEN1');

    await writeCopy(
      root: rootA,
      roleFolder: 'Verifier_VER1',
      rollFolder: 'R101',
      status: {
        'candidateId': 'v1',
        'rollNo': 'R101',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': '',
        'captureId': 'ANDROID-123',
        'state': 'pending',
        'updatedAt': '2026-12-31T10:00:00.000Z',
      },
      upload: {
        'items': [
          {'candidateId': 'v1', 'clientSyncId': 'ANDROID-123'}
        ],
      },
    );

    await writeCopy(
      root: rootB,
      roleFolder: 'Verifier_VER1',
      rollFolder: 'R101',
      status: {
        'candidateId': 'v1',
        'rollNo': 'R101',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': '',
        'captureId': 'ANDROID-123',
        'state': 'synced',
        'updatedAt': '2026-12-31T09:00:00.000Z',
      },
      upload: {
        'items': [
          {'candidateId': 'v1', 'clientSyncId': 'ANDROID-123'}
        ],
      },
    );

    final matches =
        await PhoneCopy.scanMatchingCopies(scope, rootsOverride: [rootA, rootB]);
    expect(matches.length, 1);
    expect(matches.single.state, CopyState.synced);
  });

  test('CaptureStore importQueued, hasQueued and submittedCaptureIds work',
      () async {
    final opScope = CaptureScope('operator', 'OP1', 'EX1', 'CEN1', 'S1');
    expect(await store.hasQueued(opScope), isFalse);

    final folder = await store.importQueued(
      opScope,
      {
        'id': 'c10',
        'rollNo': '1010',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
      },
      {
        'id': 'c10',
        'captureId': 'cap-op-10',
        'captureScope': opScope.key,
        'attendanceStatus': true,
      },
    );
    expect(await store.hasQueued(opScope), isTrue);

    // Calling importQueued again while pending must NOT overwrite the queued record.
    await store.importQueued(
      opScope,
      {
        'id': 'c10',
        'rollNo': '1010',
        'examId': 'EX1',
        'centerId': 'CEN1',
        'shiftId': 'S1',
      },
      {
        'id': 'c10',
        'captureId': 'cap-DIFFERENT',
        'captureScope': opScope.key,
        'attendanceStatus': true,
      },
    );
    expect((await folder.read('submission'))?['captureId'], 'cap-op-10');

    await folder.acknowledge();
    expect(await store.hasQueued(opScope), isFalse);
    expect(await store.submittedCaptureIds(opScope), contains('cap-op-10'));

    // Verifier header-based submittedIds
    final verScope = CaptureScope('verifier', 'VER1', 'EX1', 'CEN1');
    final verFolder = await store.importQueued(
      verScope,
      {
        'id': 'vc1',
        'rollNo': 'V101',
        'examId': 'EX1',
        'centerId': 'CEN1',
      },
      {
        'clientSyncId': 'ANDROID-v1',
        'candidateId': 'vc1',
        'rollNo': 'V101',
        'candidateName': 'Test Verifier Cand',
        'verificationStatus': 'verified',
        'payload': {'candidateId': 'vc1', 'clientSyncId': 'ANDROID-v1'},
        'createdAt': '2026-12-31T10:00:00.000Z',
      },
    );
    await verFolder.acknowledge();
    expect(await store.submittedCaptureIds(verScope), contains('ANDROID-v1'));
  });
}
