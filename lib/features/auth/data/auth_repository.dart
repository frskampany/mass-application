// lib/features/auth/data/auth_repository.dart
//
// Authentication repository backed by the independent Node.js/PostgreSQL backend.
// All Supabase references removed.

import '../../../core/config/api_config.dart';
import '../../../core/services/api_client.dart';
import '../domain/auth_exceptions.dart';
import '../domain/user_profile.dart';

class AuthRepository {
  AuthRepository({required ApiClient apiClient}) : _api = apiClient;

  final ApiClient _api;

  // ── Sign in ──────────────────────────────────────────────────────────────

  /// Returns [UserProfile] on success; throws [AuthException] on failure.
  Future<UserProfile> signInWithEmailAndPassword({
    required String email,
    required String password,
    bool rememberMe = true,
  }) async {
    try {
      await _api.setRememberMe(rememberMe);
      final res = await _api.post(
        ApiConfig.login,
        body: {'email': email.trim().toLowerCase(), 'password': password},
        requiresAuth: false,
      );
      await _api.saveTokens(AuthTokens(
        accessToken:  res['accessToken']  as String,
        refreshToken: res['refreshToken'] as String,
      ), rememberMe: rememberMe);
      return await _getProfileAfterAuthentication();
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.code == 'INVALID_CREDENTIALS') {
        await _api.clearTokens();
      }
      throw AuthException.fromApiException(e);
    }
  }

  // ── Register ─────────────────────────────────────────────────────────────

  Future<UserProfile> createUserWithEmailAndPassword({
    required String name,
    required String email,
    required String password,
    required String invitationToken,
    bool rememberMe = true,
  }) async {
    try {
      await _api.setRememberMe(rememberMe);
      final res = await _api.post(
        ApiConfig.register,
        body: {
          'name': name.trim(),
          'email': email.trim().toLowerCase(),
          'password': password,
          'invitationToken': invitationToken.trim(),
        },
        requiresAuth: false,
      );
      await _api.saveTokens(AuthTokens(
        accessToken:  res['accessToken']  as String,
        refreshToken: res['refreshToken'] as String,
      ), rememberMe: rememberMe);
      return await _getProfileAfterAuthentication();
    } on ApiException catch (e) {
      throw AuthException.fromApiException(e);
    }
  }

  Future<UserProfile> _getProfileAfterAuthentication() async {
    try {
      return await getUserProfile();
    } on AuthException catch (error) {
      if (error is AccountUnavailableException) rethrow;
      if (error.isDefinitiveAuthenticationFailure) rethrow;
      throw const SessionUnavailableException();
    } on FormatException {
      throw const SessionUnavailableException();
    }
  }

  // ── Current user ─────────────────────────────────────────────────────────

  Future<UserProfile> getUserProfile() async {
    try {
      final res = await _api.get(ApiConfig.me);
      return UserProfile.fromJson(res['user'] as Map<String, dynamic>);
    } on ApiException catch (e) {
      throw AuthException.fromApiException(e);
    }
  }

  // ── Session restoration ──────────────────────────────────────────────────

  /// Returns [UserProfile] if a stored refresh token is successfully exchanged.
  /// Returns null if no stored token or if the token is expired/revoked.
  Future<UserProfile?> restoreSession() async {
    late final bool restored;
    try {
      restored = await _api.restoreSession();
    } on ApiException catch (error) {
      final authError = AuthException.fromApiException(error);
      if (authError is AccountUnavailableException) rethrow;
      throw const SessionUnavailableException();
    }
    if (!restored) return null;
    try {
      return await getUserProfile();
    } on AuthException catch (error) {
      if (error is AccountUnavailableException) rethrow;
      if (error.isDefinitiveAuthenticationFailure) return null;
      throw const SessionUnavailableException();
    } on FormatException {
      throw const SessionUnavailableException();
    }
  }

  Future<UserProfile?> retrySession() async {
    if (_api.hasAccessToken) {
      try {
        return await _getProfileAfterAuthentication();
      } on AccountUnavailableException {
        rethrow;
      }
    }
    return restoreSession();
  }

  Future<void> clearLocalSession() => _api.clearTokens();

  // ── Sign out ─────────────────────────────────────────────────────────────

  Future<void> signOut() async {
    try {
      final refreshToken = await _api.getCurrentRefreshToken();
      if (refreshToken != null) {
        await _api.post(
          ApiConfig.logout,
          body: {'refreshToken': refreshToken},
        );
      }
    } catch (_) {
      // Best-effort: always clear tokens locally even if server call fails.
    } finally {
      await _api.clearTokens();
    }
  }

  // ── Password reset ───────────────────────────────────────────────────────

  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _api.post(
        ApiConfig.requestPasswordReset,
        body: {'email': email.trim().toLowerCase()},
        requiresAuth: false,
      );
    } on ApiException catch (error) {
      throw AuthException.fromApiException(error);
    }
  }

  // ── Profile update ───────────────────────────────────────────────────────

  /// Only [name] can be updated via the backend (name field on users table).
  /// Diocese remains local-only. Parish identity comes from the backend profile.
  Future<void> updateProfile({String? name}) async {
    // Backend does not expose a PATCH /auth/me endpoint yet.
    // Name changes would require a backend route. For now this is a no-op
    // so the UI call doesn't crash.
    // TODO: implement PATCH /api/auth/profile once backend supports it.
  }

  /// Consumes a one-time reset token and updates the account password.
  Future<void> updatePassword(String token, String newPassword) async {
    try {
      await _api.post(
        ApiConfig.confirmPasswordReset,
        body: {'token': token, 'password': newPassword},
        requiresAuth: false,
      );
      await _api.clearTokens();
    } on ApiException catch (error) {
      throw AuthException.fromApiException(error);
    }
  }
}
