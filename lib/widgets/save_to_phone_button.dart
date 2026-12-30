import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/phone_copy.dart';

/// Shows the candidate's folder on this phone, and saves to it on request.
class SaveToPhoneButton extends StatefulWidget {
  /// Null disables the button.
  final Future<String> Function()? onSave;
  final Color? textColor;

  /// Result of the latest automatic save, if there was one.
  final String? path;
  final String? error;
  const SaveToPhoneButton(
      {super.key, required this.onSave, this.textColor, this.path, this.error});

  @override
  State<SaveToPhoneButton> createState() => _SaveToPhoneButtonState();
}

class _SaveToPhoneButtonState extends State<SaveToPhoneButton> {
  bool _saving = false;
  late String? _path = widget.path;
  late String? _error = widget.error;

  @override
  void didUpdateWidget(SaveToPhoneButton old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path || old.error != widget.error) {
      _path = widget.path;
      _error = widget.error;
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final path = await widget.onSave!();
      _path = path;
    } on PhoneCopyException catch (e) {
      _error = e.message;
    } catch (_) {
      _error = 'Could not save the copy. Try again.';
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        // The result sits below the button and may be off screen.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            Scrollable.ensureVisible(context,
                alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
                duration: const Duration(milliseconds: 250));
          }
        });
      }
    }
  }

  Future<void> _copyPath() async {
    await Clipboard.setData(ClipboardData(text: _path!));
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('Path copied')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final color =
        widget.textColor ?? Theme.of(context).textTheme.bodyMedium?.color;
    final small = TextStyle(fontSize: 12, color: color);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        OutlinedButton.icon(
          onPressed: _saving || widget.onSave == null ? null : _save,
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.save_alt, size: 18),
          label: Text(_saving ? 'SAVING…' : 'SAVE TO PHONE STORAGE'),
        ),
        const SizedBox(height: 4),
        if (_error != null)
          Text(_error!,
              textAlign: TextAlign.center,
              style: small.copyWith(color: Colors.redAccent))
        else if (_path == null)
          Text('Not encrypted. Does not submit the record.',
              textAlign: TextAlign.center, style: small),
        if (_path != null)
          Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.green, size: 18),
              const SizedBox(width: 8),
              Expanded(
                  child: SelectableText('Saved to:\n$_path', style: small)),
              IconButton(
                tooltip: 'Copy path',
                icon: Icon(Icons.copy, size: 18, color: color),
                onPressed: _copyPath,
              ),
            ],
          ),
      ],
    );
  }
}
