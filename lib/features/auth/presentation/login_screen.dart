import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_toast.dart';
import 'auth_providers.dart';
import '../domain/auth_exceptions.dart';
import 'widgets/forgot_password_sheet.dart';

/// Complete Login Screen matching PWA section 4.1.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _obscurePassword = true;
  bool _rememberMe = true;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _rememberMe = ref
            .read(sharedPreferencesProvider)
            .getBool(AppConstants.rememberMeKey) ??
        true;
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleLogin() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _isLoading = true);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(AppConstants.rememberMeKey, _rememberMe);

      await ref.read(authNotifierProvider.notifier).signIn(
        email: _emailController.text,
        password: _passwordController.text,
        rememberMe: _rememberMe,
      );

      final authState = ref.read(authNotifierProvider);
      if (authState.hasError) {
        final e = authState.error!;
        if (mounted) {
          final msg = e is AuthException
              ? e.message
              : 'Could not sign in. Please try again.';
          AppToast.show(context, msg, type: ToastType.error);
        }
        return;
      }

      if (mounted) {
        AppToast.show(context, 'Login successful!', type: ToastType.success);
        // The reactive GoRouter redirect will automatically route to /dashboard
      }
    } catch (e) {
      if (mounted) {
        final msg = e is AuthException
            ? e.message
            : 'Could not sign in. Please try again.';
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
              constraints: const BoxConstraints(maxWidth: 440),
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
                        SizedBox(height: keyboardVisible ? 8 : 18),
                        Text(
                          'Parish Mass Intention Register',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 14,
                            color: colors.ink2,
                          ),
                        ),
                        SizedBox(height: keyboardVisible ? 16 : 28),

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
                          style: TextStyle(
                            fontSize: 16,
                            color: colors.ink,
                            fontFamily: AppTypography.fontUI,
                          ),
                          decoration: InputDecoration(
                            hintText: 'priest@diocese.org',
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
                        const SizedBox(height: 18),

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
                          textInputAction: TextInputAction.done,
                          style: TextStyle(
                            fontSize: 16,
                            color: colors.ink,
                            fontFamily: AppTypography.fontUI,
                          ),
                          decoration: InputDecoration(
                            hintText: 'Enter your password',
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
                            if (value == null || value.isEmpty) {
                              return 'Password is required.';
                            }
                            return null;
                          },
                          onFieldSubmitted: (_) => _handleLogin(),
                        ),
                        const SizedBox(height: 12),

                        // Remember Me & Forgot Password Row
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // Remember Me Checkbox
                            InkWell(
                              borderRadius: BorderRadius.circular(4),
                              onTap: () {
                                setState(() => _rememberMe = !_rememberMe);
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: Checkbox(
                                        value: _rememberMe,
                                        activeColor: colors.wine,
                                        checkColor: colors.onWine,
                                        onChanged: (val) {
                                          setState(
                                            () => _rememberMe = val ?? true,
                                          );
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Remember me',
                                      style: TextStyle(
                                        fontFamily: AppTypography.fontUI,
                                        fontSize: 14,
                                        color: colors.ink,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),

                            // Forgot Password Link
                            TextButton(
                              onPressed: () =>
                                  ForgotPasswordSheet.show(context),
                              child: const Text('Forgot password?'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),

                        // Login Button
                        ElevatedButton(
                          onPressed: _isLoading ? null : _handleLogin,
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
                                    const Text('Signing in...'),
                                  ],
                                )
                              : const Text('Sign In'),
                        ),
                        const SizedBox(height: 20),

                        // Divider
                        Divider(color: colors.rule),
                        const SizedBox(height: 16),

                        // Register Link
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              "Don't have an account? ",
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
                              onPressed: () => context.go('/register'),
                              child: const Text('Register here'),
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
