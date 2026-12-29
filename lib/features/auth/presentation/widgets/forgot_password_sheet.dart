import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../domain/auth_exceptions.dart';
import '../auth_providers.dart';
import 'shake_widget.dart';

/// Forgot password modal bottom sheet matching the PWA specification.
class ForgotPasswordSheet extends ConsumerStatefulWidget {
  const ForgotPasswordSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const ForgotPasswordSheet(),
    );
  }

  @override
  ConsumerState<ForgotPasswordSheet> createState() => _ForgotPasswordSheetState();
}

class _ForgotPasswordSheetState extends ConsumerState<ForgotPasswordSheet> {
  final TextEditingController _emailController = TextEditingController();
  final ShakeController _shakeController = ShakeController();
  final RegExp _emailRegex = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

  bool _isLoading = false;
  bool _isSuccess = false;
  String? _inlineError;
  String _sentEmail = '';

  @override
  void dispose() {
    _emailController.dispose();
    _shakeController.dispose();
    super.dispose();
  }

  void _clearInlineError() {
    if (_inlineError != null) {
      setState(() => _inlineError = null);
    }
  }

  Future<void> _handleSendResetLink() async {
    _clearInlineError();
    final email = _emailController.text.trim();

    // Empty validation
    if (email.isEmpty) {
      setState(() => _inlineError = 'Please enter your email address.');
      _shakeController.shake();
      return;
    }

    // Regex validation
    if (!_emailRegex.hasMatch(email)) {
      setState(() => _inlineError = 'Please enter a valid email address.');
      _shakeController.shake();
      return;
    }

    setState(() => _isLoading = true);

    try {
      final repo = ref.read(authRepositoryProvider);
      await repo.sendPasswordResetEmail(email);

      if (mounted) {
        setState(() {
          _isSuccess = true;
          _sentEmail = email;
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isLoading = false);
        final errorMsg = e is AuthException ? e.message : 'An error occurred. Please try again.';
        AppToast.show(context, errorMsg, type: ToastType.error);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      decoration: BoxDecoration(
        color: colors.sheet,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: colors.rule, width: 1)),
      ),
      padding: EdgeInsets.fromLTRB(24, 16, 24, 24 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Drag handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 16),
              decoration: BoxDecoration(
                color: colors.rule2.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // Header
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Reset Password',
                style: TextStyle(
                  fontFamily: AppTypography.fontBook,
                  fontWeight: FontWeight.w600,
                  fontSize: 22,
                  color: colors.ink,
                ),
              ),
              IconButton(
                icon: Icon(Icons.close_rounded, color: colors.ink2),
                onPressed: () => Navigator.of(context).pop(),
                tooltip: 'Close',
              ),
            ],
          ),
          const SizedBox(height: 8),

          if (!_isSuccess) ...[
            Text(
              'Enter the email address associated with your account and we will send you a password reset link.',
              style: TextStyle(
                fontFamily: AppTypography.fontUI,
                fontSize: 14,
                color: colors.ink2,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 20),

            // Email input with shake on error
            ShakeWidget(
              controller: _shakeController,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Email address',
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: _inlineError != null ? colors.danger : colors.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _emailController,
                    keyboardType: TextInputType.emailAddress,
                    autofocus: true,
                    style: TextStyle(
                      fontSize: 16,
                      color: colors.ink,
                      fontFamily: AppTypography.fontUI,
                    ),
                    decoration: InputDecoration(
                      hintText: 'father@parish.org',
                      prefixIcon: Icon(Icons.mail_outline_rounded, color: colors.ink2),
                      enabledBorder: _inlineError != null
                          ? OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide(color: colors.danger, width: 1.5),
                            )
                          : null,
                    ),
                    onChanged: (_) => _clearInlineError(),
                    onSubmitted: (_) => _handleSendResetLink(),
                  ),
                  if (_inlineError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _inlineError!,
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: colors.danger,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Action buttons
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _isLoading ? null : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _isLoading ? null : _handleSendResetLink,
                    child: _isLoading
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: colors.onWine,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Text('Sending...'),
                            ],
                          )
                        : const Text('Send Reset Link'),
                  ),
                ),
              ],
            ),
          ] else ...[
            // Success Panel
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: colors.sheet2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.rule, width: 1),
              ),
              child: Column(
                children: [
                  Icon(Icons.check_circle_rounded, color: colors.celebrated, size: 48),
                  const SizedBox(height: 12),
                  Text(
                    'Reset link sent!',
                    style: TextStyle(
                      fontFamily: AppTypography.fontBook,
                      fontWeight: FontWeight.w600,
                      fontSize: 18,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'We sent instructions to $_sentEmail. Check your inbox and spam folders.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 14,
                      color: colors.ink2,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ],
        ],
      ),
    );
  }
}
