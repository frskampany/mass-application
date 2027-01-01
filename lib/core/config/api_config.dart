// lib/core/config/api_config.dart
//
// Centralised backend API configuration.
// Override at build time with --dart-define=API_BASE_URL=https://your-host/api

import 'package:flutter/foundation.dart';

class ApiConfig {
  ApiConfig._();

  /// Base URL used for all backend REST calls.
  /// The default is for the Android emulator only; release builds reject it.
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:5000/api',
  );

  /// Validate the configured endpoint before starting a production build.
  /// This prevents accidentally shipping the emulator's cleartext HTTP URL.
  static void validateForBuild() {
    if (kReleaseMode) {
      validateBaseUrl(baseUrl, release: true);
    }
  }

  @visibleForTesting
  static void validateBaseUrl(String value, {required bool release}) {
    if (!release) return;
    final uri = Uri.tryParse(value);
    final normalizedPath = uri?.path.replaceFirst(RegExp(r'/+$'), '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        normalizedPath == null ||
        !normalizedPath.endsWith('/api')) {
      throw StateError(
        'A valid HTTPS API_BASE_URL ending in /api is required for release builds.',
      );
    }
  }

  // ── Timeouts ────────────────────────────────────────────────────────────────
  static const Duration connectTimeout = Duration(seconds: 15);
  static const Duration receiveTimeout = Duration(seconds: 25);

  // ── Auth endpoints ───────────────────────────────────────────────────────────
  static const String register = '/auth/register';
  static const String login = '/auth/login';
  static const String me = '/auth/me';
  static const String refresh = '/auth/refresh';
  static const String logout = '/auth/logout';
  static const String requestPasswordReset = '/auth/password-reset/request';
  static const String confirmPasswordReset = '/auth/password-reset/confirm';

  // ── Entries endpoints ────────────────────────────────────────────────────────
  static const String entries = '/entries';
  static const String entriesStats = '/entries/stats';
  static const String massTypes = '/mass-types';

  // ── Health ───────────────────────────────────────────────────────────────────
  static const String health = '/health';
  static const String healthDb = '/health/db';

  // ── Secure-storage keys ──────────────────────────────────────────────────────
  static const String kRefreshTokenKey = 'maas_refresh_token';
}
