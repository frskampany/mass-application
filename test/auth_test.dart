import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/core/services/api_client.dart';
import 'package:mass_register/features/auth/domain/auth_exceptions.dart';
import 'package:mass_register/features/auth/domain/user_profile.dart';

void main() {
  group('UserProfile Model', () {
    test('deserializes from backend JSON correctly', () {
      final profile = UserProfile.fromJson({
        'id': '11111111-1111-4111-8111-111111111111',
        'name': 'Fr. Thomas Mathew',
        'email': 'fr.thomas@parish.org',
        'role': 'user',
        'parishId': '22222222-2222-4222-8222-222222222222',
        'parishName': 'Test Parish',
      });

      expect(profile.uid, '11111111-1111-4111-8111-111111111111');
      expect(profile.name, 'Fr. Thomas Mathew');
      expect(profile.email, 'fr.thomas@parish.org');
      expect(profile.role, 'user');
      expect(profile.isAdmin, isFalse);
    });
  });

  group('AuthException.fromApiException mapper', () {
    test('maps INVALID_CREDENTIALS accurately', () {
      const err = ApiException(
        code: 'INVALID_CREDENTIALS',
        message: 'Invalid credentials',
      );
      expect(
        AuthException.fromApiException(err).message,
        'Incorrect email or password.',
      );
    });

    test('maps EMAIL_ALREADY_EXISTS accurately', () {
      const err = ApiException(
        code: 'EMAIL_ALREADY_EXISTS',
        message: 'Email exists',
      );
      expect(
        AuthException.fromApiException(err).message,
        'An account already exists with this email address.',
      );
    });

    test('maps RATE_LIMIT_EXCEEDED accurately', () {
      const err = ApiException(
        code: 'RATE_LIMIT_EXCEEDED',
        message: 'Rate limit exceeded',
      );
      expect(
        AuthException.fromApiException(err).message,
        'Too many attempts. Please wait a moment and try again.',
      );
    });

    test('maps NETWORK_ERROR accurately', () {
      const err = ApiException(
        code: 'NETWORK_ERROR',
        message: 'Socket error',
      );
      expect(
        AuthException.fromApiException(err).message,
        'Could not reach the server. Check your connection.',
      );
    });
  });
}
