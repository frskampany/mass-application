import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../features/auth/presentation/auth_providers.dart';
import '../../features/auth/presentation/login_screen.dart';
import '../../features/auth/presentation/register_screen.dart';
import '../../features/auth/presentation/reset_password_screen.dart';
import '../../features/auth/domain/auth_exceptions.dart';
import '../../features/register/presentation/dashboard_screen.dart';
import '../../features/reports/presentation/reports_screen.dart';
import '../../features/settings/presentation/settings_screen.dart';
import '../../features/register/presentation/cholliyath_screen.dart';
import '../../features/register/presentation/calendar_screen.dart';
import '../../features/about/presentation/about_screen.dart';
import '../../features/settings/presentation/settings_management_screen.dart';

final routerKey = GlobalKey<NavigatorState>();

/// GoRouter provider with reactive authentication redirect guard.
final appRouterProvider = Provider<GoRouter>((ref) {
  final authListenable = _AuthStateListenable(ref);
  ref.onDispose(authListenable.dispose);

  return GoRouter(
    navigatorKey: routerKey,
    initialLocation: '/dashboard',
    refreshListenable: authListenable,
    redirect: (context, state) {
      final authState = ref.read(authNotifierProvider);
      // If auth state is still loading initial session, stay put
      if (authState.isLoading) return null;

      final isAuthRoute = state.matchedLocation == '/login' ||
          state.matchedLocation == '/register' ||
          state.matchedLocation == '/reset-password';
      final isPublicAuthForm = state.matchedLocation == '/login' ||
          state.matchedLocation == '/register';
      final isSessionUnavailable =
          state.matchedLocation == '/session-unavailable';

      if (authState.hasError) {
        final accountUnavailable =
            authState.error is AccountUnavailableException;
        final needsSessionRetry =
            authState.error is SessionUnavailableException;
        if (needsSessionRetry || accountUnavailable) {
          return (isSessionUnavailable || isAuthRoute)
              ? null
              : '/session-unavailable';
        }
        // Login and registration errors belong on their forms. Other unexpected
        // auth errors should remain recoverable instead of looking like logout.
        if (isAuthRoute) return null;
        return isSessionUnavailable ? null : '/session-unavailable';
      }

      if (isSessionUnavailable) {
        final unavailableUser = authState.asData?.value;
        return unavailableUser != null ? '/dashboard' : '/login';
      }

      // Unauthenticated users trying to access protected routes -> /login
      final user = authState.asData?.value;
      final isLoggedIn = user != null;
      if (!isLoggedIn) {
        return isAuthRoute ? null : '/login';
      }

      // Logged in users visiting login/register -> /dashboard
      if (isLoggedIn && (isPublicAuthForm || state.matchedLocation == '/')) {
        return '/dashboard';
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/login',
        name: 'login',
        builder: (context, state) => const LoginScreen(),
      ),
      GoRoute(
        path: '/register',
        name: 'register',
        builder: (context, state) => const RegisterScreen(),
      ),
      GoRoute(
        path: '/reset-password',
        name: 'reset-password',
        builder: (context, state) => ResetPasswordScreen(
          token: state.uri.queryParameters['token'] ?? '',
        ),
      ),
      GoRoute(
        path: '/session-unavailable',
        builder: (context, state) => const _SessionUnavailableScreen(),
      ),
      GoRoute(
        path: '/dashboard',
        name: 'dashboard',
        builder: (context, state) => const DashboardScreen(),
      ),
      GoRoute(
        path: '/reports',
        name: 'reports',
        builder: (context, state) => const ReportsScreen(),
      ),
      GoRoute(
        path: '/settings',
        name: 'settings',
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(path: '/cholliyath', builder: (context, state) => const CholliyathScreen()),
      GoRoute(path: '/calendar', builder: (context, state) => const CalendarScreen()),
      GoRoute(path: '/about', builder: (context, state) => const AboutScreen()),
      GoRoute(path: '/settings/manage', builder: (context, state) => const SettingsManagementScreen()),
    ],
  );
});

/// Listenable that notifies GoRouter when the Riverpod auth stream updates.
class _AuthStateListenable extends ChangeNotifier {
  _AuthStateListenable(Ref ref) {
    ref.listen(authNotifierProvider, (_, __) {
      notifyListeners();
    });
  }
}

class _SessionUnavailableScreen extends ConsumerWidget {
  const _SessionUnavailableScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authNotifierProvider);
    final isLoading = authState.isLoading;
    final accountUnavailable =
        authState.error is AccountUnavailableException;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    accountUnavailable
                        ? Icons.person_off_outlined
                        : Icons.cloud_off_outlined,
                    size: 44,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    accountUnavailable
                        ? 'Your account cannot access a parish right now. Contact your parish administrator or platform operator for help.'
                        : 'Your session could not be verified. Check your connection and try again.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 20),
                  if (!accountUnavailable) FilledButton(
                    onPressed: isLoading
                        ? null
                        : () => ref
                            .read(authNotifierProvider.notifier)
                            .retrySession(),
                    child: isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Retry'),
                  ),
                  TextButton(
                    onPressed: isLoading ? null : () => context.go('/login'),
                    child: const Text('Back to sign in'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
