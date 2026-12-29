// lib/core/config/api_config.dart
//
// Centralised backend API configuration.
// Override at build time with --dart-define=API_BASE_URL=https://your-host/api

class ApiConfig {
  ApiConfig._();

  /// Base URL used for all backend REST calls.
  /// Default: Android-emulator loopback that maps to host machine's localhost.
  static const String baseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://10.0.2.2:5000/api',
  );

  // ── Timeouts ────────────────────────────────────────────────────────────────
  /// Socket/connection timeout (how long to wait for the server to accept a connection).
  static const Duration connectTimeout = Duration(seconds: 15);

  /// Total request timeout — set to 25 s so the backend has time to return a
  /// meaningful error (worst-case 3 × 8 s = 24 s) before Flutter gives up.
  static const Duration receiveTimeout = Duration(seconds: 25);

  // ── Auth endpoints ───────────────────────────────────────────────────────────
  static const String register  = '/auth/register';
  static const String login     = '/auth/login';
  static const String me        = '/auth/me';
  static const String refresh   = '/auth/refresh';
  static const String logout    = '/auth/logout';

  // ── Entries endpoints ────────────────────────────────────────────────────────
  static const String entries      = '/entries';
  static const String entriesStats = '/entries/stats';
  static const String massTypes    = '/mass-types';

  // ── Health ───────────────────────────────────────────────────────────────────
  static const String health   = '/health';
  static const String healthDb = '/health/db';

  // ── Secure-storage keys ──────────────────────────────────────────────────────
  static const String kRefreshTokenKey = 'maas_refresh_token';
}
