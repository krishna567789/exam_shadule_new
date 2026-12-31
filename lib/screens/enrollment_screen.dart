import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'dart:typed_data';
import 'package:google_fonts/google_fonts.dart';
import 'package:hive/hive.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../models/candidate.dart';
import '../services/capture_store.dart';
import '../services/phone_copy.dart';
import '../widgets/save_to_phone_button.dart';
import 'package:uuid/uuid.dart';
import 'package:get/get.dart';
import '../controller/device_info_controller.dart';
import '../controller/dashboard_controller.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';

class BiometricEnrollmentScreen extends StatefulWidget {
  final Candidate candidate;
  const BiometricEnrollmentScreen({super.key, required this.candidate});
  @override
  State<BiometricEnrollmentScreen> createState() =>
      _BiometricEnrollmentScreenState();
}
class _BiometricEnrollmentScreenState extends State<BiometricEnrollmentScreen> {
  final DeviceInfoController _deviceInfoController =
      Get.put(DeviceInfoController());
  bool _livePhotoCaptured = false;
  bool _leftThumbScanned = false;
  bool _rightThumbScanned = false;
  Uint8List? _livePhotoImage;
  Uint8List? _leftThumbImage;
  Uint8List? _rightThumbImage;

  String? _activeScan;
  CaptureFolder? _folder;
  final _scope = CaptureScope.operator();
  final Map<String,Json> _parts = {};
  String? _notice;
  String? _phonePath;
  String? _phoneError;
  bool _loading = true;
  bool _pending = false;
  bool get _busy => _loading || _activeScan != null || _pending || _folder == null;

  @override
  void initState() {
    super.initState();
    _deviceInfoController.clearBiometricData();
    _restore();
  }

  int _index(Box box) {
    if (_scope.key != CaptureScope.operator().key) return -1;
    for (var i = 0; i < box.length; i++) {
      final row = box.getAt(i) as Map;
      if ((row['id'] ?? row['_id']).toString() == widget.candidate.id &&
          _scope.accepts(row)) return i;
    }
    return -1;
  }

  Future<void> _restore() async {
    try {
      final c = widget.candidate;
      final box = Hive.box('candidates_box');
      final index = _index(box);
      if (index < 0) throw StateError('Candidate not in this session');
      final row = await (await CaptureStore.instance).operatorRecord(_scope,box.getAt(index) as Map);
      final folder = await (await CaptureStore.instance).begin(_scope,{
        'id':c.id,'rollNo':c.rollNo,'name':c.name,
      });
      _pending = await folder.pending;
      for (final key in ['photo','left','right']) {
        final part = await folder.read(key);
        if (part != null) _parts[key] = part;
      }
      if (!mounted) return;
      Uint8List? image(String key,String storedKey) {
        final raw = _parts[key]?['image'] ??
            (row['attendanceStatus'] == true ? row[storedKey] : null);
        if (raw == null || raw.toString().isEmpty) return null;
        return base64Decode(raw.toString().split(',').last);
      }
      _livePhotoImage = image('photo','livePhotoBase64');
      _leftThumbImage = image('left','leftThumbBase64');
      _rightThumbImage = image('right','rightThumbBase64');
      _livePhotoCaptured = _livePhotoImage?.isNotEmpty == true;
      _leftThumbScanned = _leftThumbImage?.isNotEmpty == true;
      _rightThumbScanned = _rightThumbImage?.isNotEmpty == true;
      _folder = folder;
      _notice = _pending ? 'Already submitted. Sync this record before recapturing.'
          : _parts.isEmpty ? 'Each capture is saved on this device.'
          : 'Saved draft restored. Continue with the remaining steps.';
      // Bring the phone folder up to date if the app closed in between.
      if (_parts.isNotEmpty) await _autoSaveToPhone();
    } catch (_) {
      _notice = 'Could not open local storage. Check free space and the exam session, then reopen.';
    } finally {
      if (mounted) setState(()=>_loading = false);
    }
  }

  Future<void> _scan(String side) async {
    if (_busy) return;
    setState(()=>_activeScan = side);
    try {
      final ok = await _deviceInfoController.scanFingerPrint(scanType:side,showToasts:false);
      if (!ok) {
        _notice = _deviceInfoController.lastScanError ?? 'Scan cancelled or unsuccessful. Try again.';
        return;
      }
      final part = _deviceInfoController.capturedPart(side);
      _parts[side] = await _folder!.savePart(side,part);
      final image = base64Decode(part['image']);
      if (side == 'left') {
        _leftThumbScanned = true;
        _leftThumbImage = image;
      } else {
        _rightThumbScanned = true;
        _rightThumbImage = image;
      }
      _notice = '${side == "left" ? "Left" : "Right"} thumb saved on this device.';
      await _autoSaveToPhone();
    } catch (_) {
      _notice = 'New scan was not saved. Check storage and scan again.';
    } finally {
      if (mounted) setState(()=>_activeScan = null);
    }
  }

  Future<Uint8List?> _compressBytes(Uint8List bytes) async {
    try {
      var result = await FlutterImageCompress.compressWithList(
        bytes,
        minHeight: 480,
        minWidth: 640,
        quality: 60,
      );
      return result;
    } catch (e) {
      return bytes;
    }
  }

  Future<void> _captureLivePhoto() async {
    if (_busy) return;
    setState(()=>_activeScan = 'photo');
    try {
      if (!await Permission.camera.request().isGranted) {
        _notice = 'Allow camera access to take a live photo.';
        return;
      }
      final ImagePicker picker = ImagePicker();
      final XFile? photo = await picker.pickImage(
        source: ImageSource.camera,
        preferredCameraDevice: CameraDevice.front,
        imageQuality: 50,
      );
      if (photo != null) {
        final Uint8List bytes = await photo.readAsBytes();
        final compressed = await _compressBytes(bytes) ?? bytes;
        if (compressed.isEmpty) throw StateError('No image');
        final part = {'image':base64Encode(compressed)};
        _parts['photo'] = await _folder!.savePart('photo',part);
        _livePhotoImage = compressed;
        _livePhotoCaptured = true;
        _notice = 'Live photo saved on this device.';
        await _autoSaveToPhone();
      }
    } catch (_) {
      _notice = 'Photo not saved. Check the camera and storage, then try again.';
    } finally {
      if (mounted) setState(()=>_activeScan = null);
    }
  }

  bool get _isAllComplete => !_busy &&
      _livePhotoCaptured && _leftThumbScanned && _rightThumbScanned;

  @override
  void dispose() {
    if (_activeScan == 'left' || _activeScan == 'right') _deviceInfoController.cancelScan();
    super.dispose();
  }

  /// The roster row plus everything captured so far, as it will be submitted.
  /// The times are those of the captures, not of the submission or the sync.
  Json _withCaptures(Json student) {
    final captured = lastCaptureTime(_parts.values) ??
        student['attendanceTime']?.toString() ?? utcTime(DateTime.now());
    final fingers = lastCaptureTime([_parts['left'],_parts['right']]) ??
        student['biometricTime']?.toString() ?? captured;
    final device = [_parts['right'],_parts['left']]
        .map((part) => part?['serialNumber']?.toString().trim() ?? '')
        .firstWhere((id) => id.isNotEmpty, orElse: () => '');
    final bio = <String,dynamic>{
      if (student['biometricData'] is Map) ...Map<String,dynamic>.from(student['biometricData']),
      for (final key in ['left','right'])
        if (_parts.containsKey(key)) ...Map<String,dynamic>.from(_parts[key]!['data']),
    };
    return {
      ...student,
      'attendanceTime':captured,'biometricTime':fingers,
      if (device.isNotEmpty) 'capturedDevice':device,
      if (_livePhotoImage != null) 'livePhotoBase64':'data:image/jpeg;base64,${base64Encode(_livePhotoImage!)}',
      if (_leftThumbImage != null) 'leftThumbBase64':'data:image/png;base64,${base64Encode(_leftThumbImage!)}',
      if (_rightThumbImage != null) 'rightThumbBase64':'data:image/png;base64,${base64Encode(_rightThumbImage!)}',
      if (bio.isNotEmpty) 'biometricData':bio,
      'biometricTemplate':bio['Left_TemplateBase64'] ?? bio['Right_TemplateBase64'] ?? student['biometricTemplate'],
    };
  }

  /// One folder per candidate, in the upload format. See [PhoneCopy].
  Future<String> _saveToPhone() async {
    if (_livePhotoImage == null && _leftThumbImage == null && _rightThumbImage == null) {
      throw const PhoneCopyException('Nothing to save yet. Capture a photo or finger first.');
    }
    final index = _index(Hive.box('candidates_box'));
    if (index < 0 || !Get.isRegistered<DashboardController>()) {
      throw const PhoneCopyException('Session changed. Open the candidate again.');
    }
    final submitted = await _folder!.read('submission');
    final student = submitted ?? _withCaptures(
        await (await CaptureStore.instance).operatorRecord(_scope,Hive.box('candidates_box').getAt(index) as Map));
    return PhoneCopy.operator(_scope, student,
        Get.find<DashboardController>().uploadBody(student),
        state: submitted == null ? CopyState.draft : CopyState.pending).save();
  }

  /// The encrypted capture is already safe. A failure here is only reported.
  Future<void> _autoSaveToPhone() async {
    try {
      _phonePath = await _saveToPhone();
      _phoneError = null;
    } on PhoneCopyException catch (e) {
      _phonePath = null;
      _phoneError = e.message;
    } catch (_) {
      _phonePath = null;
      _phoneError = 'Phone folder not updated. Tap to try again.';
    }
  }

  Future<void> _handleSave() async {
    if (!_isAllComplete) return;
    setState(()=>_activeScan='submit');
    try {
      final box = Hive.box('candidates_box');
      final index = _index(box);
      if (index < 0) throw StateError('Candidate no longer in session');
      final student = _withCaptures(
          await (await CaptureStore.instance).operatorRecord(_scope,box.getAt(index) as Map));
      student.addAll({
        'attendanceStatus':true,'biometricStatus':true,
        'syncStatus':false,'syncFailed':false,
        'captureId':const Uuid().v4(), 'captureScope':_scope.key,
      });

      // The folder is authoritative. Hive is a view for the existing roster.
      await _folder!.submit(student);
      _pending = true;
      await _autoSaveToPhone();
      try {
        final summary = await _folder!.operatorRow(student);
        final current = _index(box);
        if (current >= 0) {
          await box.putAt(current,summary);
          await box.flush();
        }
      } catch (_) {
        // Sync rebuilds the roster row from the encrypted submission.
      }
      if (!Get.isRegistered<DashboardController>()) {
        Get.put(DashboardController());
      }
      final dc = Get.find<DashboardController>();
      dc.refreshLocalStats();
      dc.backgroundSync(ignoreBackoff: true);
      if (!mounted) return;
      Navigator.pop(context);
      Get.snackbar(
        'Saved on device',
        'Attendance saved & auto-syncing in background.',
        backgroundColor: Colors.green,
      );
    } catch (_) {
      _notice = _pending ? 'Saved on device. Retry sync from the dashboard.'
          : 'Submission not saved. Check free space and retry. Saved captures are retained.';
    } finally {
      if (mounted) setState(()=>_activeScan=null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Color textMuted = Theme.of(context).brightness == Brightness.light ? const Color(0xFF64748B) : Colors.white70;

    return PopScope(
      canPop: _activeScan == null,
      child: Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back, color: Theme.of(context).primaryColor),
          onPressed: _activeScan == null ? () => Navigator.pop(context) : null,
        ),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('BIOMETRIC ENROLLMENT', style: GoogleFonts.outfit(fontSize: 16, fontWeight: FontWeight.bold)),
            Text('${widget.candidate.name} (${widget.candidate.rollNo})', style: GoogleFonts.outfit(fontSize: 11, color: textMuted)),
          ],
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      _buildHudCard(
                        child: Row(
                          children: [
                            GestureDetector(
                              onTap: _showFullPhoto,
                              child: Container(
                                width: 56, height: 56,
                                decoration: BoxDecoration(
                                  color: Theme.of(context).primaryColor.withOpacity(0.1),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Theme.of(context).primaryColor.withOpacity(0.3),
                                    width: 1,
                                  ),
                                ),
                                child: ClipRRect(borderRadius: BorderRadius.circular(8), child: _buildReferencePhoto()),
                              ),
                            ),
                            const SizedBox(width: 16),
                            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(widget.candidate.name, style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 15)),
                              Text('Roll No: ${widget.candidate.rollNo} • Reference Photo', style: GoogleFonts.outfit(fontSize: 11, color: textMuted)),
                            ])),
                            IconButton(onPressed: _showFullPhoto, icon: Icon(Icons.fullscreen, color: Theme.of(context).primaryColor)),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (_loading || _activeScan == 'submit' || _activeScan == 'photo')
                        const LinearProgressIndicator()
                      else if (_notice != null)
                        Text(_notice!,textAlign: TextAlign.center,style: const TextStyle(fontSize:13)),
                      const SizedBox(height: 12),
                      _buildCaptureCard(
                        title: 'Live Photo',
                        subtitle: _livePhotoCaptured ? 'Captured' : 'Required',
                        icon: Icons.camera_alt,
                        isCompleted: _livePhotoCaptured,
                        buttonText: 'Capture',
                        imageBytes: _livePhotoImage,
                        onPressed: _busy ? null : _captureLivePhoto,
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(child: _buildGridCaptureCard(
                            title: 'Left Thumb',
                            subtitle: _activeScan == 'left' ? 'Scanning...' : (_leftThumbScanned ? 'Done' : 'Required'),
                            icon: Icons.fingerprint,
                            isCompleted: _leftThumbScanned,
                            isScanning: _activeScan == 'left',
                            buttonText: 'Scan',
                            imageBytes: _leftThumbImage,
                            onCancel: _deviceInfoController.cancelScan,
                            onPressed: _busy ? null : () => _scan('left'),
                          )),
                          const SizedBox(width: 12),
                          Expanded(child: _buildGridCaptureCard(
                            title: 'Right Thumb',
                            subtitle: _activeScan == 'right' ? 'Scanning...' : (_rightThumbScanned ? 'Done' : 'Required'),
                            icon: Icons.fingerprint,
                            isCompleted: _rightThumbScanned,
                            isScanning: _activeScan == 'right',
                            buttonText: 'Scan',
                            imageBytes: _rightThumbImage,
                            onCancel: _deviceInfoController.cancelScan,
                            onPressed: _busy ? null : () => _scan('right'),
                          )),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SaveToPhoneButton(
                        path: _phonePath,
                        error: _phoneError,
                        onSave: _folder == null || _activeScan != null ? null : _saveToPhone,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity, height: 52,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  gradient: _isAllComplete ? const LinearGradient(colors: [Color(0xFF1976D2), Color(0xFF2196F3)]) : null,
                  color: _isAllComplete ? null : Colors.grey.withOpacity(0.2),
                ),
                child: ElevatedButton(
                  onPressed: _isAllComplete ? _handleSave : null,
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.transparent, shadowColor: Colors.transparent),
                  child: Text('SAVE & MARK REGISTERED', style: GoogleFonts.outfit(fontWeight: FontWeight.bold, color: _isAllComplete ? Colors.white : Colors.white24)),
                ),
              ),
            ],
          ),
        ),
      ),
    ));
  }

  Widget _buildHudCard({required Widget child}) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Theme.of(context).cardTheme.color,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Theme.of(context).dividerColor.withOpacity(0.1)),
      ),
      padding: const EdgeInsets.all(16),
      child: child,
    );
  }

  Widget _buildReferencePhoto() {
    // 1. Check local file paths
    final List<String?> possibleLocalPaths = [
      widget.candidate.localPhotoPath,
      widget.candidate.localThumbPath,
      widget.candidate.photo,
      widget.candidate.thumbnail,
    ];

    for (var path in possibleLocalPaths) {
      if (path != null && path.isNotEmpty && !path.startsWith('http') && !path.startsWith('data:image')) {
        try {
          final file = File(path);
          if (file.existsSync()) {
            return Image.file(file, fit: BoxFit.cover);
          }
        } catch (_) {}
      }
    }

    // 2. Check network URLs or base64 strings
    final List<String?> possibleUrls = [
      widget.candidate.photo,
      widget.candidate.thumbnail,
    ];

    for (var url in possibleUrls) {
      if (url != null && url.isNotEmpty) {
        if (url.startsWith('http://') || url.startsWith('https://')) {
          return Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _buildInitials(),
            loadingBuilder: (context, child, loadingProgress) {
              if (loadingProgress == null) return child;
              return Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    value: loadingProgress.expectedTotalBytes != null
                        ? loadingProgress.cumulativeBytesLoaded /
                            loadingProgress.expectedTotalBytes!
                        : null,
                  ),
                ),
              );
            },
          );
        } else if (url.startsWith('data:image')) {
          try {
            String base64Str = url.split(',').last;
            return Image.memory(base64Decode(base64Str), fit: BoxFit.cover);
          } catch (_) {}
        }
      }
    }

    return _buildInitials();
  }

  Widget _buildInitials() {
    String initials = widget.candidate.name.trim().isNotEmpty
        ? (widget.candidate.name.trim().length >= 2
            ? widget.candidate.name.trim().substring(0, 2).toUpperCase()
            : widget.candidate.name.trim().substring(0, 1).toUpperCase())
        : 'CN';
    return Center(
      child: Text(
        initials,
        style: GoogleFonts.outfit(
          color: const Color(0xFF1976D2),
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  void _showFullPhoto() {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).primaryColor, width: 2),
              ),
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Candidate Reference Photo',
                    style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Theme.of(context).textTheme.titleMedium?.color,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 400),
                      child: _buildReferencePhoto(),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white, size: 32),
              onPressed: () => Navigator.pop(context),
            )
          ],
        ),
      ),
    );
  }

  void _showLivePhotoPreview() {
    if (_livePhotoImage == null) return;
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.green, width: 2),
              ),
              padding: const EdgeInsets.all(8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Live Photo Preview',
                    style: GoogleFonts.outfit(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Theme.of(context).textTheme.titleMedium?.color,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 400),
                      child: Image.memory(_livePhotoImage!, fit: BoxFit.contain),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            IconButton(
              icon: const Icon(Icons.close, color: Colors.white, size: 32),
              onPressed: () => Navigator.pop(context),
            )
          ],
        ),
      ),
    );
  }

  Widget _buildCaptureCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required bool isCompleted,
    required String buttonText,
    required VoidCallback? onPressed,
    bool isScanning = false,
    VoidCallback? onCancel,
    Uint8List? imageBytes,
  }) {
    final Color accent = isCompleted ? Colors.green : Colors.red;
    return _buildHudCard(
      child: Row(
        children: [
          GestureDetector(
            onTap: imageBytes != null ? _showLivePhotoPreview : null,
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: accent.withOpacity(0.1),
                shape: BoxShape.circle,
                border: imageBytes != null ? Border.all(color: Colors.green, width: 2) : null,
                image: imageBytes != null
                    ? DecorationImage(
                        image: MemoryImage(imageBytes),
                        fit: BoxFit.cover,
                      )
                    : null,
              ),
              child: imageBytes == null
                  ? Icon(isCompleted ? Icons.check : icon, color: accent, size: 20)
                  : null,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: GestureDetector(
              onTap: imageBytes != null ? _showLivePhotoPreview : null,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 14)),
                  Wrap(
                    children: [
                      Text(
                        subtitle,
                        style: GoogleFonts.outfit(
                          fontSize: 11,
                          color: isCompleted ? Colors.green : Theme.of(context).textTheme.bodySmall?.color,
                        ),
                      ),
                      if (imageBytes != null) ...[
                        const SizedBox(width: 8),
                        Text(
                          '(Tap to preview)',
                          style: GoogleFonts.outfit(
                            fontSize: 10,
                            color: const Color(0xFF2196F3),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          ElevatedButton(
            onPressed: isScanning ? onCancel : onPressed,
            style: ElevatedButton.styleFrom(
              backgroundColor: isCompleted ? Colors.orange.withOpacity(0.1) : null,
              foregroundColor: isCompleted ? Colors.orange : null,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              minimumSize: const Size(60, 32),
            ),
            child: isScanning
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.red))
                : Text(isCompleted ? 'RE-CAPTURE' : buttonText, style: GoogleFonts.outfit(fontSize: 9.5, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildGridCaptureCard({required String title, required String subtitle, required IconData icon, required bool isCompleted, required String buttonText, required VoidCallback? onPressed, bool isScanning = false, VoidCallback? onCancel, Uint8List? imageBytes}) {
    final Color accent = isCompleted ? Colors.green : Colors.red;
    return _buildHudCard(child: Column(children: [
      Text(title, style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 14)),
      const SizedBox(height: 12),
      Container(
        width: 80, 
        height: 100, 
        decoration: BoxDecoration(
          color: accent.withOpacity(0.1), 
          borderRadius: BorderRadius.circular(8), 
          image: imageBytes != null 
              ? DecorationImage(image: MemoryImage(imageBytes), fit: BoxFit.contain) 
              : null
        ), 
        child: imageBytes == null 
            ? Icon(isCompleted ? Icons.check : icon, color: accent, size: 32) 
            : null
      ),
      const SizedBox(height: 12),
      Text(subtitle, style: GoogleFonts.outfit(fontSize: 10, color: isCompleted ? Colors.green : Theme.of(context).textTheme.bodySmall?.color)),
      const SizedBox(height: 12),
      SizedBox(width: double.infinity, child: ElevatedButton(
        onPressed: isScanning ? onCancel : onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: isCompleted ? Colors.orange.withOpacity(0.1) : null,
          foregroundColor: isCompleted ? Colors.orange : null,
          padding: const EdgeInsets.symmetric(vertical: 4),
          minimumSize: const Size(0, 32),
        ),
        child: isScanning 
          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.red)) 
          : Text(isCompleted ? 'RE-CAPTURE' : buttonText, style: GoogleFonts.outfit(fontSize: 9, fontWeight: FontWeight.bold))
      )),
    ]));
  }
}
