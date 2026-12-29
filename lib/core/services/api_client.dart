// lib/core/services/api_client.dart
//
// HTTP client wrapping the `http` package.
// • Attaches Bearer access token to every request.
// • On 401, attempts a single silent token refresh.
// • Clears stored credentials only when authentication is definitively rejected.
// • Throws typed [ApiException] for all error paths.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../config/api_config.dart';

const _cacheFallbackServerStatuses = {500, 502, 503, 504};

// ─────────────────────────────────────────────────────────────────────────────
// Exception
// ─────────────────────────────────────────────────────────────────────────────

class ApiException implements Exception {
  const ApiException({
    required this.code,
    required this.message,
    this.statusCode,
    this.cacheFallbackEligible = false,
    this.originalResponseStatusCode,
  });
  final String code;
  final String message;
  final int?   statusCode;
  final bool cacheFallbackEligible;
  final int? originalResponseStatusCode;

  @override
  String toString() => 'ApiException($code): $message';
}

// ─────────────────────────────────────────────────────────────────────────────
// Token payloads
// ─────────────────────────────────────────────────────────────────────────────

class AuthTokens {
  const AuthTokens({required this.accessToken, required this.refreshToken});
  final String accessToken;
  final String refreshToken;
}

// ─────────────────────────────────────────────────────────────────────────────
// ApiClient
// ─────────────────────────────────────────────────────────────────────────────

class ApiClient {
  ApiClient({String? baseUrl, FlutterSecureStorage? storage})
      : _baseUrl = baseUrl ?? ApiConfig.baseUrl,
        _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final String _baseUrl;
  final FlutterSecureStorage _storage;
  String? _accessToken;
  String? _refreshToken;
  bool _rememberRefreshToken = true;
  int _sessionGeneration = 0;
  Future<void> _credentialMutationTail = Future<void>.value();

  // Prevent concurrent refresh storms: only one refresh at a time.
  Future<void>? _refreshFuture;
  int? _refreshFutureGeneration;

  // Stream for session-state changes (null = logged out).
  final _sessionController = StreamController<bool>.broadcast();
  Stream<bool> get sessionStream => _sessionController.stream;

  // ── Token management ─────────────────────────────────────────────────────

  String? get accessToken => _accessToken;

  Future<void> saveTokens(
    AuthTokens tokens, {
    bool rememberMe = true,
    int? expectedSessionGeneration,
  }) async {
    await _withCredentialMutationLock(() async {
      if (expectedSessionGeneration != null &&
          expectedSessionGeneration != _sessionGeneration) {
        throw const ApiException(
          code: 'SESSION_INVALIDATED',
          message: 'The session was signed out while credentials were refreshing.',
        );
      }
      try {
        if (rememberMe) {
          await _storage.write(
            key: ApiConfig.kRefreshTokenKey,
            value: tokens.refreshToken,
          );
        } else {
          await _storage.delete(key: ApiConfig.kRefreshTokenKey);
        }
      } catch (_) {
        _accessToken = null;
        _refreshToken = null;
        try {
          await _storage.delete(key: ApiConfig.kRefreshTokenKey);
          _sessionController.add(false);
        } catch (_) {
          // Preserve the original persistence error. Do not report deletion success.
        }
        rethrow;
      }
      _accessToken = tokens.accessToken;
      _refreshToken = tokens.refreshToken;
      _rememberRefreshToken = rememberMe;
      _sessionController.add(true);
    });
  }

  Future<void> clearTokens({int? expectedSessionGeneration}) async {
    if (expectedSessionGeneration != null &&
        expectedSessionGeneration != _sessionGeneration) {
      return;
    }
    _sessionGeneration++;
    _accessToken = null;
    _refreshToken = null;
    _rememberRefreshToken = false;
    await _withCredentialMutationLock(() async {
      // Clear again inside the serialized operation so an earlier in-flight
      // persistence operation cannot leave credentials in memory after logout.
      _accessToken = null;
      _refreshToken = null;
      _rememberRefreshToken = false;
      await _storage.delete(key: ApiConfig.kRefreshTokenKey);
      _sessionController.add(false);
    });
  }

  /// Apply the user's persistence preference before an authentication attempt.
  /// Disabling Remember Me removes any previously persisted refresh token.
  Future<void> setRememberMe(bool rememberMe) async {
    if (!rememberMe) _rememberRefreshToken = false;
    await _withCredentialMutationLock(() async {
      if (!rememberMe) {
        await _storage.delete(key: ApiConfig.kRefreshTokenKey);
      }
      _rememberRefreshToken = rememberMe;
    });
  }

  Future<String?> getStoredRefreshToken() =>
      _storage.read(key: ApiConfig.kRefreshTokenKey);

  Future<String?> getCurrentRefreshToken() async =>
      _refreshToken ?? await getStoredRefreshToken();

  bool get hasAccessToken => _accessToken != null;

  // ── Session restoration ──────────────────────────────────────────────────

  /// Called at app startup. If a refresh token is stored, silently exchanges
  /// it for a new access token and returns `true`. Returns `false` otherwise.
  Future<bool> restoreSession() async {
    final sessionGeneration = _sessionGeneration;
    final stored = await getStoredRefreshToken();
    if (stored == null) return false;
    _rememberRefreshToken = true;
    try {
      await _performRefresh(
        stored,
        expectedSessionGeneration: sessionGeneration,
      );
      return true;
    } on ApiException catch (error) {
      if (_isDefinitiveAuthenticationFailure(error)) {
        await clearTokens(expectedSessionGeneration: sessionGeneration);
        return false;
      }
      rethrow;
    }
  }

  bool _isDefinitiveAuthenticationFailure(ApiException error) =>
      error.statusCode == 401 ||
      const {
        'INVALID_TOKEN',
        'INVALID_REFRESH_TOKEN',
        'REFRESH_TOKEN_EXPIRED',
        'REFRESH_TOKEN_REVOKED',
        'NO_REFRESH_TOKEN',
      }.contains(error.code);

  // ── Core request method ──────────────────────────────────────────────────

  Future<Map<String, dynamic>> request({
    required String method,
    required String path,
    Map<String, dynamic>? body,
    Map<String, String>? queryParams,
    String? idempotencyKey,
    bool requiresAuth = true,
    bool isRetry = false,
  }) async {
    if (idempotencyKey != null &&
        (method.toUpperCase() != 'POST' ||
            path != ApiConfig.entries ||
            !RegExp(r'^[A-Za-z0-9._:-]{1,200}$').hasMatch(idempotencyKey))) {
      throw ArgumentError('Idempotency-Key is supported only for entry creation.');
    }
    final requestSessionGeneration = _sessionGeneration;
    final uri = _buildUri(path, queryParams);
    final headers = _buildHeaders(
      requiresAuth: requiresAuth,
      idempotencyKey: idempotencyKey,
    );

    http.Response response;
    try {
      response = await _send(method, uri, headers, body)
          .timeout(ApiConfig.receiveTimeout);
    } on SocketException {
      throw const ApiException(
        code: 'NETWORK_ERROR',
        message: 'Could not reach the server. Check your connection.',
        cacheFallbackEligible: true,
      );
    } on TimeoutException {
      throw const ApiException(
        code: 'TIMEOUT',
        message: 'Request timed out. Please try again.',
        cacheFallbackEligible: true,
      );
    }

    // Silent token refresh on 401
    if (response.statusCode == 401 && requiresAuth && !isRetry) {
      try {
        await _refreshForSession(requestSessionGeneration);
      } on ApiException catch (error) {
        if (_isDefinitiveAuthenticationFailure(error)) {
          await clearTokens(
            expectedSessionGeneration: requestSessionGeneration,
          );
        }
        // Retain the original 401 as metadata while preserving a transient
        // refresh error's classification for session handling. It must never
        // become eligible for a resource cache fallback.
        throw ApiException(
          code: error.code,
          message: error.message,
          statusCode: error.statusCode,
          cacheFallbackEligible: false,
          originalResponseStatusCode: response.statusCode,
        );
      } catch (_) {
        throw ApiException(
          code: 'AUTH_REFRESH_FAILED',
          message: 'Could not verify the current authorization.',
          cacheFallbackEligible: false,
          originalResponseStatusCode: response.statusCode,
        );
      }
      return request(
        method: method,
        path: path,
        body: body,
        queryParams: queryParams,
        idempotencyKey: idempotencyKey,
        requiresAuth: requiresAuth,
        isRetry: true,
      );
    }

    return _parseResponse(response);
  }

  // Convenience wrappers
  Future<Map<String, dynamic>> get(String path,
          {Map<String, String>? queryParams, bool requiresAuth = true}) =>
      request(method: 'GET', path: path, queryParams: queryParams, requiresAuth: requiresAuth);

  Future<Map<String, dynamic>> post(
    String path, {
    Map<String, dynamic>? body,
    bool requiresAuth = true,
    String? idempotencyKey,
  }) =>
      request(
        method: 'POST',
        path: path,
        body: body,
        idempotencyKey: idempotencyKey,
        requiresAuth: requiresAuth,
      );

  Future<Map<String, dynamic>> put(String path,
          {Map<String, dynamic>? body}) =>
      request(method: 'PUT', path: path, body: body);

  Future<Map<String, dynamic>> delete(String path) =>
      request(method: 'DELETE', path: path);

  // ── Internals ────────────────────────────────────────────────────────────

  Uri _buildUri(String path, Map<String, String>? queryParams) {
    final base = Uri.parse(_baseUrl);
    final fullPath = base.path.endsWith('/')
        ? '${base.path}${path.startsWith('/') ? path.substring(1) : path}'
        : '${base.path}$path';
    return base.replace(path: fullPath, queryParameters: queryParams);
  }

  Map<String, String> _buildHeaders({
    required bool requiresAuth,
    String? idempotencyKey,
  }) {
    final h = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (requiresAuth && _accessToken != null) {
      h['Authorization'] = 'Bearer $_accessToken';
    }
    if (idempotencyKey != null) {
      h['Idempotency-Key'] = idempotencyKey;
    }
    return h;
  }

  Future<http.Response> _send(
    String method,
    Uri uri,
    Map<String, String> headers,
    Map<String, dynamic>? body,
  ) {
    final encodedBody = body != null ? jsonEncode(body) : null;
    switch (method.toUpperCase()) {
      case 'GET':
        return http.get(uri, headers: headers);
      case 'POST':
        return http.post(uri, headers: headers, body: encodedBody);
      case 'PUT':
        return http.put(uri, headers: headers, body: encodedBody);
      case 'DELETE':
        return http.delete(uri, headers: headers);
      default:
        throw ApiException(code: 'BAD_METHOD', message: 'Unknown method $method');
    }
  }

  Map<String, dynamic> _parseResponse(http.Response response) {
    Map<String, dynamic>? json;
    try {
      json = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned unexpected data.',
        statusCode: response.statusCode,
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return json;
    }

    final errObj = json['error'];
    if (json['success'] != false ||
        errObj is! Map<String, dynamic> ||
        errObj['code'] is! String ||
        errObj['message'] is! String) {
      throw ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid error response.',
        statusCode: response.statusCode,
      );
    }

    var code = errObj['code'] as String;
    var message = errObj['message'] as String;
    final details = errObj['details'];
    if (details is List && details.isNotEmpty) {
      final first = details.first;
      if (first is Map && first['message'] is String) {
        message = first['message'] as String;
      }
    }

    throw ApiException(
      code: code,
      message: message,
      statusCode: response.statusCode,
      cacheFallbackEligible:
          _cacheFallbackServerStatuses.contains(response.statusCode),
    );
  }

  Future<void> _doRefresh({required int expectedSessionGeneration}) async {
    if (expectedSessionGeneration != _sessionGeneration) {
      throw const ApiException(
        code: 'SESSION_INVALIDATED',
        message: 'The session was signed out while credentials were refreshing.',
      );
    }
    final stored = await getCurrentRefreshToken();
    if (stored == null) {
      throw const ApiException(code: 'NO_REFRESH_TOKEN', message: 'No refresh token stored.');
    }
    await _performRefresh(
      stored,
      expectedSessionGeneration: expectedSessionGeneration,
    );
  }

  Future<void> _refreshForSession(int sessionGeneration) async {
    while (true) {
      if (sessionGeneration != _sessionGeneration) {
        throw const ApiException(
          code: 'SESSION_INVALIDATED',
          message: 'The session was signed out while credentials were refreshing.',
        );
      }

      final pending = _refreshFuture;
      if (pending != null) {
        final pendingGeneration = _refreshFutureGeneration;
        try {
          await pending;
        } catch (_) {
          if (pendingGeneration == sessionGeneration) rethrow;
        }
        if (identical(_refreshFuture, pending)) {
          _refreshFuture = null;
          _refreshFutureGeneration = null;
        }
        if (pendingGeneration == sessionGeneration) return;
        continue;
      }

      final refresh = _doRefresh(
        expectedSessionGeneration: sessionGeneration,
      );
      _refreshFuture = refresh;
      _refreshFutureGeneration = sessionGeneration;
      try {
        await refresh;
        return;
      } finally {
        if (identical(_refreshFuture, refresh)) {
          _refreshFuture = null;
          _refreshFutureGeneration = null;
        }
      }
    }
  }

  Future<void> _performRefresh(
    String refreshToken, {
    required int expectedSessionGeneration,
  }) async {
    final uri = _buildUri(ApiConfig.refresh, null);
    final headers = {'Content-Type': 'application/json', 'Accept': 'application/json'};
    final body = jsonEncode({'refreshToken': refreshToken});

    http.Response response;
    try {
      response = await http.post(uri, headers: headers, body: body)
          .timeout(ApiConfig.receiveTimeout);
    } on Exception {
      throw const ApiException(code: 'NETWORK_ERROR', message: 'Could not reach the server.');
    }

    final parsed = _parseResponse(response);
    final payload = (parsed['data'] is Map<String, dynamic>)
        ? parsed['data'] as Map<String, dynamic>
        : parsed;
    final newAccess  = payload['accessToken']  as String?;
    final newRefresh = payload['refreshToken'] as String?;

    if (newAccess == null || newRefresh == null) {
      throw const ApiException(code: 'REFRESH_FAILED', message: 'Invalid refresh response.');
    }

    await saveTokens(
      AuthTokens(accessToken: newAccess, refreshToken: newRefresh),
      rememberMe: _rememberRefreshToken,
      expectedSessionGeneration: expectedSessionGeneration,
    );
  }

  Future<T> _withCredentialMutationLock<T>(
    Future<T> Function() operation,
  ) async {
    final previous = _credentialMutationTail;
    final release = Completer<void>();
    _credentialMutationTail = release.future;
    await previous;
    try {
      return await operation();
    } finally {
      release.complete();
    }
  }

  void dispose() {
    _sessionController.close();
  }
}
