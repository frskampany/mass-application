import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_toast.dart';
import 'auth_providers.dart';
import '../domain/auth_exceptions.dart';

/// Complete Register Screen matching PWA section 4.3.
class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _invitationTokenController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();

  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _obscureInvitationToken = true;
  bool _isLoading = false;

  @override
  void dispose() {
    _nameController.dispose();
    _invitationTokenController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _handleRegister() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final password = _passwordController.text;
    final confirmPassword = _confirmPasswordController.text;

    if (password != confirmPassword) {
      AppToast.show(context, 'Passwords do not match', type: ToastType.warning);
      return;
    }

    setState(() => _isLoading = true);

    try {
      final rememberMe = ref
              .read(sharedPreferencesProvider)
              .getBool(AppConstants.rememberMeKey) ??
          true;

      await ref.read(authNotifierProvider.notifier).register(
        name: _nameController.text,
        email: _emailController.text,
        password: password,
        invitationToken: _invitationTokenController.text.trim(),
        rememberMe: rememberMe,
      );

      final authState = ref.read(authNotifierProvider);
      if (authState.hasError) {
        final e = authState.error!;
        if (mounted) {
          final msg = e is AuthException
              ? e.message
              : 'Could not create your account. Please try again.';
          AppToast.show(context, msg, type: ToastType.error);
        }
        return;
      }

      if (mounted) {
        AppToast.show(
          context,
          'Account created successfully! Email verification is disabled in this demo.',
          type: ToastType.success,
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e is AuthException
            ? e.message
            : 'Could not create your account. Please try again.';
        AppToast.show(context, msg, type: ToastType.error);
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final keyboardVisible = MediaQuery.of(context).viewInsets.bottom > 0;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: 24,
              vertical: keyboardVisible ? 12 : 32,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Card(
                elevation: 0,
                color: colors.sheet,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: colors.rule, width: 1),
                ),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: keyboardVisible ? 16 : 36,
                  ),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Mass Register logo
                        Center(
                          child: Image.asset(
                            'assets/icons/icon-512.png',
                            width: keyboardVisible ? 72 : 112,
                            height: keyboardVisible ? 72 : 112,
                            fit: BoxFit.contain,
                            semanticLabel: 'Mass Register logo',
                          ),
                        ),
                        SizedBox(height: keyboardVisible ? 8 : 16),

                        // Title
                        Text(
                          'Create Register Account',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: AppTypography.fontBook,
                            fontSize: 26,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Use your invitation to join your parish register. Email verification is not required in this demo.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            color: colors.ink2,
                          ),
                        ),
                        const SizedBox(height: 28),

                        // Full Name
                        Text(
                          'Priest / Administrator Name',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _nameController,
                          maxLength: AppConstants.maxNameLength,
                          textInputAction: TextInputAction.next,
                          style: TextStyle(fontSize: 16, color: colors.ink),
                          decoration: InputDecoration(
                            hintText: 'e.g. Fr. Thomas Mathew',
                            counterText: '',
                            prefixIcon: Icon(
                              Icons.person_outline_rounded,
                              color: colors.ink2,
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Name is required.';
                            }
                            if (value.trim().length >
                                AppConstants.maxNameLength) {
                              return 'Name must be 80 characters or less.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        Text(
                          'Invitation token',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _invitationTokenController,
                          obscureText: _obscureInvitationToken,
                          maxLength: 128,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.next,
                          style: TextStyle(fontSize: 16, color: colors.ink),
                          decoration: InputDecoration(
                            hintText: 'Paste the invitation token',
                            counterText: '',
                            prefixIcon: Icon(Icons.key_outlined, color: colors.ink2),
                            suffixIcon: IconButton(
                              tooltip: _obscureInvitationToken
                                  ? 'Show invitation token'
                                  : 'Hide invitation token',
                              icon: Icon(
                                _obscureInvitationToken
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                color: colors.ink2,
                              ),
                              onPressed: () => setState(() {
                                _obscureInvitationToken = !_obscureInvitationToken;
                              }),
                            ),
                          ),
                          validator: (value) {
                            final token = value?.trim() ?? '';
                            if (token.length < 40 || token.length > 128) {
                              return 'Enter a valid invitation token.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        // Email Field
                        Text(
                          'Email address',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          style: TextStyle(fontSize: 16, color: colors.ink),
                          decoration: InputDecoration(
                            hintText: 'priest@parish.org',
                            prefixIcon: Icon(
                              Icons.mail_outline_rounded,
                              color: colors.ink2,
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Enter a valid email address.';
                            }
                            if (!value.contains('@') || !value.contains('.')) {
                              return 'Enter a valid email address.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        // Password Field
                        Text(
                          'Password',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _passwordController,
                          obscureText: _obscurePassword,
                          textInputAction: TextInputAction.next,
                          style: TextStyle(fontSize: 16, color: colors.ink),
                          decoration: InputDecoration(
                            hintText: 'At least 8 characters',
                            prefixIcon: Icon(
                              Icons.lock_outline_rounded,
                              color: colors.ink2,
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscurePassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                color: colors.ink2,
                              ),
                              tooltip: _obscurePassword
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () {
                                setState(
                                  () => _obscurePassword = !_obscurePassword,
                                );
                              },
                            ),
                          ),
                          validator: (value) {
                            if (value == null ||
                                value.length < AppConstants.minPasswordLength) {
                              return 'Password must be at least 8 characters.';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: 16),

                        // Confirm Password Field
                        Text(
                          'Confirm Password',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: colors.ink,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextFormField(
                          controller: _confirmPasswordController,
                          obscureText: _obscureConfirmPassword,
                          textInputAction: TextInputAction.done,
                          style: TextStyle(fontSize: 16, color: colors.ink),
                          decoration: InputDecoration(
                            hintText: 'Re-enter your password',
                            prefixIcon: Icon(
                              Icons.lock_outline_rounded,
                              color: colors.ink2,
                            ),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _obscureConfirmPassword
                                    ? Icons.visibility_outlined
                                    : Icons.visibility_off_outlined,
                                color: colors.ink2,
                              ),
                              tooltip: _obscureConfirmPassword
                                  ? 'Show password'
                                  : 'Hide password',
                              onPressed: () {
                                setState(
                                  () => _obscureConfirmPassword =
                                      !_obscureConfirmPassword,
                                );
                              },
                            ),
                          ),
                          validator: (value) {
                            if (value == null || value.isEmpty) {
                              return 'Please confirm your password.';
                            }
                            if (value != _passwordController.text) {
                              return 'Passwords do not match.';
                            }
                            return null;
                          },
                          onFieldSubmitted: (_) => _handleRegister(),
                        ),
                        const SizedBox(height: 28),

                        // Submit Button
                        ElevatedButton(
                          onPressed: _isLoading ? null : _handleRegister,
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
                                    const Text('Creating Account...'),
                                  ],
                                )
                              : const Text('Create Account'),
                        ),
                        const SizedBox(height: 20),

                        // Divider
                        Divider(color: colors.rule),
                        const SizedBox(height: 16),

                        // Login Link
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              'Already have an account? ',
                              style: TextStyle(
                                fontFamily: AppTypography.fontUI,
                                fontSize: 14,
                                color: colors.ink2,
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(44, 44),
                              ),
                              onPressed: () => context.go('/login'),
                              child: const Text('Sign in here'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
