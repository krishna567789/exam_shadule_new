import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:exam_shadule_new/services/capture_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final scope = CaptureScope('operator', 'op', 'exam', 'center', 'morning');
  final person = {'id': 'person/a', 'rollNo': '001', 'name': 'Example'};
  late Directory directory;
  late SecretKey key;
  late CaptureStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('exam-vault-test-');
    key = await AesGcm.with256bits().newSecretKey();
    store = CaptureStore(directory, key);
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test(
      'draft starts with identity, restores each thumb and photo across restarts',
      () async {
    final f = await store.begin(scope, person);
    expect((await f.read('candidate'))!['id'], 'person/a');
    expect(await f.read('right'), isNull);
    await f.savePart('left', {'image': 'old-left', 'template': 'a'});
    await f.savePart('photo', {'image': 'live'});
    final reopened = await CaptureStore(directory, key).begin(scope, person);
    expect((await reopened.read('left'))!['template'], 'a');
    expect((await reopened.read('photo'))!['image'], 'live');
    expect(await reopened.read('right'), isNull);
    expect(await store.queued(scope).isEmpty, isTrue);
    await reopened.savePart('right', {'image': 'right', 'template': 'b'});
    await reopened.savePart('left', {'image': 'retaken', 'template': 'c'});
    expect((await reopened.read('left'))!['image'], 'retaken');
    expect((await reopened.read('right'))!['template'], 'b');
    // A failed replacement must preserve the last completed capture.
    await expectLater(reopened.savePart('left', {'image': Object()}),
        throwsA(isA<JsonUnsupportedObjectError>()));
    expect((await reopened.read('left'))!['template'], 'c');
  });

  test('capture time is UTC, survives a restart and ignores later moments',
      () async {
    expect(utcTime(DateTime.parse('2026-12-27T14:30:00.123456+05:30')),
        '2026-12-27T09:00:00.123Z');
    final f = await store.begin(scope, person);
    final photo = await f.savePart('photo', {'image': 'live'});
    await Future.delayed(const Duration(milliseconds: 20));
    final left = await f.savePart('left', {'image': 'left'});
    expect(left['capturedAt'], matches(r'^\d{4}-\d\d-\d\dT[\d:]{8}\.\d{3}Z$'));
    expect(lastCaptureTime([left, photo, null]), left['capturedAt']);
    await Future.delayed(const Duration(milliseconds: 20));
    final reopened = await CaptureStore(directory, key).begin(scope, person);
    expect(
        lastCaptureTime(
            [await reopened.read('photo'), await reopened.read('left')]),
        left['capturedAt']);
    expect(lastCaptureTime([null, {}]), isNull);
  });

  test(
      'submit persists before network, locks recapture, retires only after ack',
      () async {
    final f = await store.begin(scope, person);
    await f.savePart('left', {'image': 'image-to-archive'});
    await f.submit({'clientSyncId': 'keep-this-id'});
    final recovered = await CaptureStore(directory, key).queued(scope).single;
    expect(
        (await recovered.read('submission'))!['clientSyncId'], 'keep-this-id');
    await expectLater(f.savePart('right', {'image': 'oops'}), throwsStateError);
    await expectLater(f.submit({}), throwsStateError);
    await recovered.acknowledge();
    expect(await store.queued(scope).isEmpty, isTrue);
    final next = await store.begin(scope, person);
    expect(await next.read('left'), isNull);
    expect(
        await directory
            .list(recursive: true)
            .any((e) => e.path.endsWith('left.bin')),
        isTrue);
  });

  test('same ID is isolated by account, center, shift, exam and role',
      () async {
    await store.cacheRoster(scope, [person]);
    final f = await store.begin(scope, person);
    await f.savePart('left', {'image': 'private-fingerprint-value'});
    await f.submit({'id': 'test'});
    for (final other in [
      CaptureScope('operator', 'other', 'exam', 'center', 'morning'),
      CaptureScope('operator', 'op', 'other', 'center', 'morning'),
      CaptureScope('operator', 'op', 'exam', 'other', 'morning'),
      CaptureScope('operator', 'op', 'exam', 'center', 'evening'),
      CaptureScope('verifier', 'op', 'exam', 'center', 'morning'),
    ]) {
      expect(await store.roster(other), isEmpty);
      expect(await store.queued(other).isEmpty, isTrue);
      expect(await store.folder(other, person['id']!).read('left'), isNull);
    }
    expect((await store.roster(scope)).single, person);
    await expectLater(
        store.begin(scope, {...person, 'rollNo': 'another'}), throwsStateError);
    await expectLater(
        store.begin(scope, {...person, 'examId': 'wrong'}), throwsStateError);
    expect(await store.folder(scope, 'different').read('left'), isNull);
  });

  test(
      'files are encrypted and tampering is surfaced instead of returning an empty draft',
      () async {
    final f = await store.begin(scope, person);
    await f.savePart('left', {'image': 'private-fingerprint-value'});
    final file = await directory
        .list(recursive: true)
        .firstWhere((f) => f.path.endsWith('left.bin')) as File;
    final bytes = await file.readAsBytes();
    expect(latin1.decode(bytes), isNot(contains('private-fingerprint-value')));
    bytes[15] ^= 1;
    await file.writeAsBytes(bytes);
    await expectLater(
        f.read('left'), throwsA(isA<SecretBoxAuthenticationError>()));
  });
}
