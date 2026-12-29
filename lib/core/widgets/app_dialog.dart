import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

/// Reusable application dialogs matching the PWA dialog system.
class AppDialogs {
  AppDialogs._();

  /// Confirmation dialog (e.g. "Delete this entry? This cannot be undone.")
  static Future<bool> confirm(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = 'Delete',
    String cancelLabel = 'Cancel',
    bool isDanger = true,
  }) async {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) {
        return AlertDialog(
          title: Text(title),
          content: Text(message),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          actions: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(ctx).pop(false),
                    child: Text(cancelLabel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isDanger
                          ? (isDark
                                ? AppColors.darkDanger
                                : AppColors.lightDanger)
                          : (isDark ? AppColors.darkWine : AppColors.lightWine),
                      foregroundColor: isDanger
                          ? (isDark
                                ? const Color(0xFF2A0C13)
                                : AppColors.lightOnWine)
                          : (isDark
                                ? AppColors.darkOnWine
                                : AppColors.lightOnWine),
                    ),
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: Text(confirmLabel),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
    return result ?? false;
  }

  /// Single text input dialog (e.g. "Add a year", "New mass type")
  static Future<String?> promptText(
    BuildContext context, {
    required String title,
    required String hint,
    String? subtitle,
    String? initialValue,
    String confirmLabel = 'Save',
    String cancelLabel = 'Cancel',
    TextInputType keyboardType = TextInputType.text,
    int? maxLength,
    String? Function(String?)? validator,
  }) {
    return showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _PromptTextDialog(
        title: title,
        hint: hint,
        subtitle: subtitle,
        initialValue: initialValue,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        keyboardType: keyboardType,
        maxLength: maxLength,
        validator: validator,
      ),
    );
  }
}

class _PromptTextDialog extends StatefulWidget {
  final String title;
  final String hint;
  final String? subtitle;
  final String? initialValue;
  final String confirmLabel;
  final String cancelLabel;
  final TextInputType keyboardType;
  final int? maxLength;
  final String? Function(String?)? validator;

  const _PromptTextDialog({
    required this.title,
    required this.hint,
    required this.subtitle,
    required this.initialValue,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.keyboardType,
    required this.maxLength,
    required this.validator,
  });

  @override
  State<_PromptTextDialog> createState() => _PromptTextDialogState();
}

class _PromptTextDialogState extends State<_PromptTextDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _controller;
  bool _isClosing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_isClosing || !(_formKey.currentState?.validate() ?? true)) return;
    _isClosing = true;
    Navigator.of(context).pop(_controller.text.trim());
  }

  void _cancel() {
    if (_isClosing) return;
    _isClosing = true;
    Navigator.of(context).pop(null);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.subtitle != null) ...[
              Text(
                widget.subtitle!,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
            ],
            TextFormField(
              controller: _controller,
              keyboardType: widget.keyboardType,
              maxLength: widget.maxLength,
              autofocus: true,
              decoration: InputDecoration(
                hintText: widget.hint,
                counterText: '',
              ),
              validator: widget.validator,
              onFieldSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      actions: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _isClosing ? null : _cancel,
                child: Text(widget.cancelLabel),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _isClosing ? null : _submit,
                child: Text(widget.confirmLabel),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
