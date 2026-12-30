import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import '../services/admit_card.dart';

// Restrict the native decoder and the callback to printed linear barcodes.
// Some platforms report interleaved 2 of 5 as ITF-14.
final admitCardBarcodeFormats = List<BarcodeFormat>.unmodifiable([
  BarcodeFormat.code128,
  BarcodeFormat.code39,
  BarcodeFormat.code93,
  BarcodeFormat.codabar,
  BarcodeFormat.itf14,
  BarcodeFormat.ean8,
  BarcodeFormat.ean13,
  BarcodeFormat.upcA,
  BarcodeFormat.upcE,
  if (defaultTargetPlatform == TargetPlatform.iOS) BarcodeFormat.itf2of5,
  if (defaultTargetPlatform == TargetPlatform.iOS)
    BarcodeFormat.itf2of5WithChecksum,
]);

AdmitCard? readAdmitBarcode(BarcodeCapture capture) {
  final codes = capture.barcodes
      .where((item) => admitCardBarcodeFormats.contains(item.format))
      .map((item) => item.rawValue?.trim())
      .whereType<String>()
      .where((value) => value.isNotEmpty)
      .toSet();
  if (codes.isEmpty) return null;
  if (codes.length > 1) {
    throw const FormatException('Show only one barcode at a time.');
  }
  return AdmitCard.parse(codes.single);
}

typedef CardLookup<T> = FutureOr<T?> Function(AdmitCard card);

Future<T?> scanAdmitCard<T>(BuildContext context, CardLookup<T> lookup) {
  FocusScope.of(context).unfocus();
  return Navigator.of(context).push<T>(
    MaterialPageRoute(builder: (_) => _Scanner<T>(lookup: lookup)),
  );
}

class _Scanner<T> extends StatefulWidget {
  const _Scanner({required this.lookup});
  final CardLookup<T> lookup;

  @override
  State<_Scanner<T>> createState() => _ScannerState<T>();
}

class _ScannerState<T> extends State<_Scanner<T>> {
  final _camera = MobileScannerController(
    formats: admitCardBarcodeFormats,
    cameraResolution: const Size(1920, 1080),
  );
  bool _busy = false;
  String? _error;

  Future<void> _detect(BarcodeCapture capture) async {
    if (!mounted ||
        _busy ||
        _error != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    try {
      final card = readAdmitBarcode(capture);
      if (card == null) return;
      setState(() => _busy = true);
      final result = await widget.lookup(card);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (result != null) {
        Navigator.of(context).pop(result);
        return;
      }
      _error =
          'No exact match in this session. Check the card or refresh the candidate list.';
    } on FormatException catch (e) {
      _error = e.message.startsWith('Multiple matches') ||
              e.message.startsWith('Show only')
          ? e.message
          : 'Invalid admit card barcode. Try again or search by roll number.';
    } catch (_) {
      _error =
          'Candidate unavailable. Connect once to refresh the list, then retry.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  void dispose() {
    unawaited(_camera.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xff091523),
        appBar: AppBar(
          title: const Text('Scan barcode'),
          foregroundColor: Colors.white,
          backgroundColor: Colors.transparent,
          actions: [
            ValueListenableBuilder(
              valueListenable: _camera,
              builder: (_, state, __) => IconButton(
                tooltip: 'Toggle flashlight',
                onPressed: state.isRunning &&
                        state.torchState != TorchState.unavailable
                    ? _camera.toggleTorch
                    : null,
                icon: Icon(state.torchState == TorchState.on
                    ? Icons.flash_on
                    : Icons.flash_off),
              ),
            ),
          ],
        ),
        body: SafeArea(
            child: Column(children: [
          Expanded(child: LayoutBuilder(builder: (context, constraints) {
            final box = constraints.biggest;
            final width = (box.width * .90).clamp(0.0, 640.0);
            final frame = Rect.fromCenter(
                center: box.center(Offset.zero),
                width: width,
                height: (width * .38).clamp(0.0, box.height * .80));
            return MobileScanner(
              controller: _camera,
              scanWindow: frame,
              tapToFocus: true,
              onDetect: _detect,
              overlayBuilder: (_, __) => IgnorePointer(
                  child: Stack(children: [
                Positioned.fill(
                  child: DecoratedBox(
                      decoration: BoxDecoration(
                    border: Border.symmetric(
                      horizontal:
                          BorderSide(color: Colors.black45, width: frame.top),
                      vertical:
                          BorderSide(color: Colors.black45, width: frame.left),
                    ),
                  )),
                ),
                Positioned.fromRect(
                    rect: frame,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(
                            color: const Color(0xff55e4c4), width: 3),
                        borderRadius: BorderRadius.circular(12),
                      ),
                    )),
                Positioned(
                  top: frame.center.dy,
                  left: frame.left + 10,
                  right: box.width - frame.right + 10,
                  child: const ColoredBox(
                      color: Color(0xbb55e4c4), child: SizedBox(height: 2)),
                ),
              ])),
              errorBuilder: (_, __) => Center(
                  child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.no_photography_outlined,
                      color: Colors.white70, size: 42),
                  const SizedBox(height: 12),
                  const Text(
                      'Camera unavailable. Allow camera access, then reopen the scanner.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white)),
                  TextButton(
                      onPressed: openAppSettings,
                      child: const Text('Open settings')),
                ]),
              )),
            );
          })),
          Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 8),
              child: Column(children: [
                if (_busy) const LinearProgressIndicator(),
                Text(
                    _busy
                        ? 'Looking up candidate…'
                        : _error ??
                            'Align the full admit card barcode with the line.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 16,
                        color: _error == null ? Colors.white : Colors.amber)),
                if (_error != null)
                  FilledButton.icon(
                      onPressed: () => setState(() => _error = null),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Scan again')),
                TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Back',
                        style: TextStyle(color: Colors.white70))),
              ])),
        ])),
      );
}
