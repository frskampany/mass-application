// lib/features/auth/presentation/auth_providers.dart
//
// Riverpod providers for authentication.
// No Supabase imports — backed by independent REST API via ApiClient.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/api_client.dart';
import '../data/auth_repository.dart';
import '../domain/auth_exceptions.dart';
import '../domain/user_profile.dart';

// Re-export so callers can import sharedPreferencesProvider from here.
export '../../../core/theme/theme_provider.dart' show sharedPreferencesProvider;

// ── Remember-Me flag (overridden at startup in main.dart) ───────────────────

/// When false, session restoration is skipped on app launch.
final shouldRestoreSessionProvider = Provider<bool>((_) => true);

// ── ApiClient singleton ──────────────────────────────────────────────────────

final apiClientProvider = Provider<ApiClient>((ref) {
  final client = ApiClient();
  ref.onDispose(client.dispose);
  return client;
});

// ── AuthRepository ───────────────────────────────────────────────────────────

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository(apiClient: ref.watch(apiClientProvider));
});

// ── Session state ────────────────────────────────────────────────────────────

/// Notifier that holds the current [UserProfile?].
/// Null = logged out / session not restored.
class AuthNotifier extends StateNotifier<AsyncValue<UserProfile?>> {
  AuthNotifier(this._repo, {bool shouldRestore = true})
      : super(const AsyncValue.loading()) {
    _init(shouldRestore);
  }

  final AuthRepository _repo;

  Future<void> _init(bool shouldRestore) async {
    try {
      final profile = shouldRestore
          ? await _repo.restoreSession()
          : await _clearUnrememberedSession();
      state = AsyncValue.data(profile);
    } catch (e, st) {
      state = AsyncValue.error(
        e is SessionUnavailableException || e is AccountUnavailableException
            ? e
            : const SessionUnavailableException(),
        st,
      );
    }
  }

  Future<UserProfile?> _clearUnrememberedSession() async {
    await _repo.clearLocalSession();
    return null;
  }

  Future<void> signIn({
    required String email,
    required String password,
    required bool rememberMe,
  }) async {
    state = const AsyncValue.loading();
    try {
      final profile = await _repo.signInWithEmailAndPassword(
        email: email,
        password: password,
        rememberMe: rememberMe,
      );
      state = AsyncValue.data(profile);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> register({
    required String name,
    required String email,
    required String password,
    required String invitationToken,
    required bool rememberMe,
  }) async {
    state = const AsyncValue.loading();
    try {
      final profile = await _repo.createUserWithEmailAndPassword(
        name: name,
        email: email,
        password: password,
        invitationToken: invitationToken,
        rememberMe: rememberMe,
      );
      state = AsyncValue.data(profile);
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> signOut() async {
    try {
      await _repo.signOut();
    } finally {
      state = const AsyncValue.data(null);
    }
  }

  Future<void> retrySession() async {
    state = const AsyncValue.loading();
    try {
      final profile = await _repo.retrySession();
      state = AsyncValue.data(profile);
    } catch (e, st) {
      if (e is AuthException && e.isDefinitiveAuthenticationFailure) {
        state = const AsyncValue.data(null);
        return;
      }
      state = AsyncValue.error(
        e is SessionUnavailableException || e is AccountUnavailableException
            ? e
            : const SessionUnavailableException(),
        st,
      );
    }
  }

  /// Reload profile from server (e.g. after editing name).
  Future<void> refreshProfile() async {
    try {
      final profile = await _repo.getUserProfile();
      state = AsyncValue.data(profile);
    } on AuthException catch (error) {
      if (error.isDefinitiveAuthenticationFailure) {
        state = const AsyncValue.data(null);
      }
      // Retain the existing profile on temporary or unrelated API failures.
    } catch (_) {
      // Keep existing state on failure.
    }
  }
}

final authNotifierProvider =
    StateNotifierProvider<AuthNotifier, AsyncValue<UserProfile?>>((ref) {
  final shouldRestore = ref.watch(shouldRestoreSessionProvider);
  return AuthNotifier(ref.watch(authRepositoryProvider), shouldRestore: shouldRestore);
});

// ── Convenience read-only providers ─────────────────────────────────────────

/// Stream of auth state for GoRouter redirect guard.
/// Emits [UserProfile?] on change.
final authStateChangesProvider = StreamProvider<UserProfile?>((ref) {
  final controller = StreamController<UserProfile?>();
  final sub = ref.listen<AsyncValue<UserProfile?>>(
    authNotifierProvider,
    (_, next) {
      if (!next.isLoading) {
        controller.add(next.valueOrNull);
      }
    },
    fireImmediately: true,
  );
  ref.onDispose(() {
    sub.close();
    controller.close();
  });
  return controller.stream;
});

/// Current user profile (synchronous).
final currentUserProvider = Provider<UserProfile?>((ref) {
  return ref.watch(authNotifierProvider).valueOrNull;
});

/// Async profile fetch (re-fetches from server).
final userProfileProvider = FutureProvider<UserProfile?>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return null;
  return ref.watch(authRepositoryProvider).getUserProfile();
});

// ── SharedPreferences (kept for theme + local settings) ──────────────────────
// sharedPreferencesProvider is exported at the top of this file.
