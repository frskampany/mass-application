// lib/features/auth/domain/auth_exceptions.dart
//
// Maps backend error codes → user-friendly messages.
// No Supabase imports.

import '../../../core/services/api_client.dart';

class AuthException implements Exception {
  const AuthException(this.message, {this.code, this.statusCode});
  final String message;
  final String? code;
  final int? statusCode;

  @override
  String toString() => message;

  bool get isDefinitiveAuthenticationFailure =>
      statusCode == 401 ||
      const {
        'INVALID_TOKEN',
        'INVALID_REFRESH_TOKEN',
        'REFRESH_TOKEN_EXPIRED',
        'REFRESH_TOKEN_REVOKED',
        'NO_REFRESH_TOKEN',
      }.contains(code);

  /// Convert an [ApiException] from the backend into a human-readable [AuthException].
  factory AuthException.fromApiException(ApiException e) {
    switch (e.code) {
      case 'INVALID_CREDENTIALS':
        return AuthException('Incorrect email or password.',
            code: e.code, statusCode: e.statusCode);
      case 'EMAIL_ALREADY_EXISTS':
        return const AuthException(
            'An account already exists with this email address.',
            code: 'EMAIL_ALREADY_EXISTS');
      case 'INVITATION_INVALID':
        return const AuthException(
          'This invitation is invalid or expired. Ask your parish administrator for a new invitation.',
          code: 'INVITATION_INVALID',
        );
      case 'ACCOUNT_UNAVAILABLE':
        return const AccountUnavailableException();
      case 'VALIDATION_ERROR':
        return AuthException(e.message, code: e.code, statusCode: e.statusCode);
      case 'RATE_LIMIT_EXCEEDED':
        return const AuthException(
            'Too many attempts. Please wait a moment and try again.',
            code: 'RATE_LIMIT_EXCEEDED');
      case 'UNAUTHORIZED':
        return AuthException('Your session has expired. Please sign in again.',
            code: e.code, statusCode: e.statusCode);
      case 'NETWORK_ERROR':
        return const AuthException('Could not reach the server. Check your connection.',
            code: 'NETWORK_ERROR');
      case 'TIMEOUT':
        return const AuthException('Request timed out. Please try again.',
            code: 'TIMEOUT');
      case 'USER_NOT_FOUND':
        return AuthException('No account found with this email address.',
            code: e.code, statusCode: e.statusCode);
      default:
        return AuthException(
          'Could not complete the request. Please try again.',
          code: e.code,
          statusCode: e.statusCode,
        );
    }
  }
}

class SessionUnavailableException extends AuthException {
  const SessionUnavailableException()
      : super('We could not verify your session. Check your connection and retry.');
}

class AccountUnavailableException extends AuthException {
  const AccountUnavailableException()
      : super(
          'Your account’s parish membership is unavailable. Contact your parish administrator or platform operator to restore access.',
          code: 'ACCOUNT_UNAVAILABLE',
          statusCode: 403,
        );
}
