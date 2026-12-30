import 'dart:convert';
import 'package:exam_shadule_new/services/admit_card.dart';
import 'package:exam_shadule_new/services/sync_ack.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('attendance reply is judged by its counts', () {
    String reply(int synced, int already, int failed) =>
        '{"status":${failed == 0},"message":"Attendance synchronization processed.",'
        '"summary":{"total":1,"synced":$synced,"already_synced":$already,'
        '"failed":$failed},"data":[]}';
    expect(acceptedSubmission(200, reply(1, 0, 0)), isTrue);
    expect(acceptedSubmission(200, reply(0, 1, 0)), isTrue);
    expect(acceptedSubmission(200, reply(0, 0, 1)), isFalse);
    expect(acceptedSubmission(200, reply(0, 0, 0)), isFalse);
    expect(acceptedSubmission(500, reply(1, 0, 0)), isFalse);
  });

  test('only a single already completed record stops the retries', () {
    String reply(List<String> reasons) => jsonEncode({
          'status': false,
          'summary': {'failed': reasons.length},
          'results': [
            for (final r in reasons) {'errorReason': r}
          ]
        });
    const done = 'Attendance has already been completed for this candidate.';
    expect(attendanceAlreadyRecorded(200, reply([done])), isTrue);
    expect(attendanceAlreadyRecorded(200, reply([done, done])), isFalse);
    expect(attendanceAlreadyRecorded(500, reply([done])), isFalse);
    expect(attendanceAlreadyRecorded(200, '<html>'), isFalse);
    expect(
        attendanceAlreadyRecorded(
            200, reply(['A valid face photo is required.'])),
        isFalse);
  });

  test('failure reason shows status and message but no candidate data', () {
    final reason = submissionFailure(
        200,
        '{"success":true,"message":"Done","data":{"inserted":0,'
        '"rows":[{"name":"Private Person","mobile":9876543210}]}}');
    expect(reason, contains('HTTP 200'));
    expect(reason, contains('message: Done'));
    expect(reason, contains('inserted: 0'));
    expect(reason, isNot(contains('Private')));
    expect(reason, isNot(contains('9876543210')));
    expect(
        submissionFailure(
            200,
            '{"status":false,"message":"Processed","summary":{"failed":1},'
            '"results":[{"clientRecordId":null,"status":"failed",'
            '"errorReason":"Shift not active"}]}'),
        'Server rejected it: Shift not active');
    expect(submissionFailure(502, '<html>'), 'HTTP 502, not a JSON response');
  });
  const row = {
    '_id': 'C12',
    'rollno': '00023',
    'applicationId': 'APP-7',
    'studentId': 'S02',
    'centerId': 'CT',
    'examId': 'EX',
  };
  test('plain, JSON, URL and printed identifiers resolve to the same candidate',
      () {
    for (final raw in [
      'C12',
      ' 00023 ',
      'APP-7',
      'S02',
      '{"candidateId":"C12","rollNo":"00023"}',
      '{"data":{"student_id":"S02"}}',
      'Roll No: 00023 | Name: Test',
      'https://example.org/check?applicationId=APP-7',
      'https://example.org/candidates/C12',
      'candidate_id=C12&examId=EX',
    ]) {
      expect(AdmitCard.parse(raw).matches(row), isTrue, reason: raw);
    }
  });
  test('exact identifiers only, reject unknown, conflicting or ambiguous cards',
      () {
    for (final raw in [
      '23',
      'C1',
      'candidateId=C12&rollNo=23',
      '{"id":"C12","centerId":"ZZ"}'
    ]) {
      expect(AdmitCard.parse(raw).matches(row), isFalse);
    }
    for (final raw in [
      '',
      'https://example.org/bad',
      '{}',
      '{"name":"Alice"}',
      '{"candidateId":"C12","_id":"C13"}',
      'id=../outside',
      '{"id":false}',
      'https://example.org/?id=C12&id=C13',
      'x' * 4100
    ]) {
      expect(() => AdmitCard.parse(raw), throwsFormatException, reason: raw);
    }
    expect(
        () => AdmitCard.parse('C12').find([
              row,
              {'id': 'other', 'rollNo': 'C12'}
            ], (r) => r),
        throwsFormatException);
    expect(
        AdmitCard.parse('id=C12').find([
          row,
          {'id': 'other', 'rollNo': 'C12'}
        ], (r) => r),
        row);
  });
  test('registration barcode works offline with an older downloaded roster',
      () {
    const row = {
      'id': 'candidate-1',
      'rollNo': '00712345',
      'applicationId': 'DEMO42',
      'photo': 'https://example.org/EXAM/0001234567890/photo.JPG?token=123',
      'thumbnail': 'https://example.org/EXAM/0001234567890/thumbnail.jpeg'
    };
    final card = AdmitCard.parse('0001234567890');
    expect(card.matches(row), isTrue);
    for (final filename in ['signature.jpeg', 'photo.jfif']) {
      expect(
          card.matches({
            'id': 'test',
            'photo': 'https://example.org/EXAM/0001234567890/$filename'
          }),
          isTrue);
    }
    expect(
        AdmitCard.parse('Registration No: 0001234567890').matches(row), isTrue);
    expect(AdmitCard.parse('000123456789').matches(row), isFalse);
    expect(AdmitCard.parse('userId=DEMO42').matches(row), isTrue);
    expect(card.matches({...row, 'registrationNo': 'DIFFERENT'}), isFalse);
    expect(
        card.matches({
          ...row,
          'thumbnail': 'https://example.org/EXAM/0001234567899/thumb.jpg'
        }),
        isFalse);
    expect(
        card.matches({
          'id': 'candidate-1',
          'photo': 'https://example.org/photo.jpg?reg=0001234567890'
        }),
        isFalse);
    expect(
        card.matches(
            {'id': 'candidate-1', 'registrationNumber': '0001234567890'}),
        isTrue);
    expect(card.matches({'id': 'candidate-1', 'barCode': '0001234567890'}),
        isTrue);
    expect(
        () => card.find([
              row,
              {...row, 'id': 'candidate-2'}
            ], (r) => r),
        throwsFormatException);
  });
  test('server must positively acknowledge the correct submission', () {
    expect(acceptedSubmission(200, '{"status":true}'), isTrue);
    expect(acceptedSubmission(201, '{"success":true}'), isTrue);
    expect(acceptedSubmission(500, '{"success":true}'), isFalse);
    for (final body in [
      '',
      '{}',
      '<html>Login</html>',
      '{"success":false}',
      '{"status":true,"data":{"failed":1}}',
      '{"success":true,"errors":["bad item"]}'
    ]) {
      expect(acceptedSubmission(200, body), isFalse);
    }
    for (final body in [
      '{"status":true}',
      '{"data":{"synced":["other"]}}',
      '{"data":{"synced":[]}}'
    ]) {
      expect(acceptedSubmission(200, body, bulkId: 'abc'), isFalse);
    }
    expect(
        acceptedSubmission(200, '{"data":{"synced":[{"clientSyncId":"abc"}]}}',
            bulkId: 'abc'),
        isTrue);
    expect(
        acceptedSubmission(200, '{"data":{"duplicates":["abc"]}}',
            bulkId: 'abc'),
        isTrue);
  });
}
