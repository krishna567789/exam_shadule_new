# Candidate capture and admit cards

## Operator

1. Sign in and download the assigned session while online.
2. Open Candidates and tap **Scan barcode**. Check the name, photo and roll number.
3. Capture the live photo and both thumbs in any order. Wait for each saved message. Opening the same candidate resumes an unfinished draft.
4. Tap **Save & Mark Registered**. The app commits the submission before trying the attendance API. Use Dashboard to retry pending attendance.

## Verifier

1. Open Candidate Queue online once to cache the assigned list. If a record uses a separate biometric JSON URL, open the candidate online to cache its matching templates before working offline.
2. Tap **Scan barcode** on the dashboard or the barcode icon in Candidates. Check the identity before scanning either finger.
3. Capture both thumbs and review the match and status. An unfinished draft restores the captured images and re-runs matching for the most recent scan. Existing manual verification remains available.
4. Tap **Submit verification**. The app saves the request with its clientSyncId before posting it. Check **Offline Sync Queue** for outstanding submissions.

## Attendance upload rules

`/attendance-reports/bulk` answers HTTP 200 even when it rejects a record, so the app reads `summary` and keeps the record queued unless it was synced or already synced. The reason in `results[].errorReason` is shown after a manual sync and written to the debug log. The server requires:

- `operatorId`: the login account (`registrarId` in my-profile), not the profile document's own ID.
- `attendanceTime`: when the last photo or finger was captured, in UTC (`2026-12-27T09:00:00.000Z`). It is stored with the capture, so submitting or syncing later does not change it. It follows the phone's clock: keep automatic date and time on.
- `capturedDevice`: the fingerprint scanner's serial number.
- `clientRecordId`: 1 to 128 characters. The app sends the submission's ID, unchanged on every retry.

## Barcode examples

Use a printed linear barcode. Align the entire barcode with the horizontal guide. The Android scanner accepts Code 128, Code 39, Code 93, Codabar, ITF, EAN-8, EAN-13, UPC-A and UPC-E. It ignores QR codes.

- Plain registration number, candidate ID, student ID, roll number or application ID, e.g. `000042`.
- `{"candidateId":"C12","rollNo":"000042"}`
- `studentId=S02` or `Roll No: 000042`
- `https://example.org/check?candidateId=C12` or `https://example.org/candidates/C12`

Registration fields take priority. If absent, the scanner checks the exact 13-digit parent directory of the assigned reference photo or thumbnail URL. Conflicting directories are ignored. This lookup works on downloaded records without fetching the photos. Identifiers must match exactly, including leading zeros. Conflicting identifiers and ambiguous matches are rejected. The scanner reads identifiers only. It never visits a URL printed on a card or imports the card's personal data. Encrypted or proprietary barcode formats require a compatible issuer specification.

## Candidate folders on the phone

Each login gets one folder, and each candidate gets one folder inside it:

```
/storage/emulated/0/SecureExam/Operator_<login id>/<roll number>/
/storage/emulated/0/SecureExam/Verifier_<login id>/<roll number>/
```

File managers show SecureExam at the top of Internal storage. Android 11 and newer allow this only after **All files access** is switched on for the app. The app asks once per start. Until then, the same folders are kept in Internal storage > Documents > SecureExam and are moved when access is given. Google Play restricts this permission, so publishing there needs an approved declaration or its removal. The folder appears with the first capture and is updated automatically after every photo, finger, manual change, submission and server confirmation, online or offline. The screen shows the full path. **Save to phone storage** repeats the save, for example after freeing space.

- `upload.json`: the same JSON body that is sent to the server. Operator: `{"attendance_data": [ … ]}` for `/attendance-reports/bulk`. Verifier: `{"items": [ … ]}` for `/mobile/sync`. While capturing, missing parts are empty.
- `live_photo`, `left_thumb`, `right_thumb`: the images in that body as normal image files.
- `status.json`: `draft` (still capturing), `pending` (submitted, not confirmed) , `synced` (confirmed by the server) or `alreadyOnServer` (the server had already completed this candidate and refused the new capture, which stays on the phone only).
- `previous_<date_time>.json`: kept when a submitted candidate is captured again.

If a folder belongs to another exam or candidate with the same roll number, or to an earlier installation, the app continues in `<roll number>_2`.

These files are **not encrypted** and remain after the app is uninstalled. Anyone who can open the phone's files can read them. Delete them when they are no longer needed. The app never uploads from them: the encrypted store below stays the source for retries, and a phone folder problem never blocks a capture or an upload. Android 10 and older ask for storage permission on the first save.

## Storage and recovery

The app creates a private folder under `biometric_v1/<assignment hash>/<candidate hash>/active/` in the application support directory. The assignment separates operator and verifier accounts, exams, centers and the operator shift. Saved files use AES-GCM with a random device-local key held through secure storage. Files are flushed to temporary files and renamed in the same directory. Retakes replace the corresponding draft part. Only a committed submission enters the queue.

After confirmation, the folder becomes `submitted-<uuid>/`. The app retains these archives on the device. They are not exported to the gallery. On Android the full path is `/data/user/0/com.example.exam_shadule_new/files/biometric_v1/`, which file managers cannot open. Plan for disk space and apply your organization's biometric retention requirements. An operator Hive row also holds an encrypted copy of a new submission. Pre-existing records keep their legacy format.

Retries run with the app active on reconnect, on session startup and periodically. Reopen the app with the same account and assignment after a restart. A submitted record must finish syncing before recapture. An interrupted request can be retried, so the server should deduplicate by clientSyncId for verification and by the assigned attendance record for enrollment.

Avoid uninstalling, clearing app data, resetting the device or losing access to its secure key while records are pending. Keep the device powered and check free space. A write interrupted before completion cannot be guaranteed. Device-local copies cannot protect against loss of the entire device.

## Test before field use

Use authorized test records and a test backend. Try airplane mode after downloading the roster. Capture one thumb, close the app after the saved message, reopen and rescan the barcode. Complete and submit once offline. Check that reconnecting clears only confirmed items and that the server received the correct candidate and both images. Repeat with a wrong-center barcode, denied camera permission, a cancelled scan and a failed API response.
