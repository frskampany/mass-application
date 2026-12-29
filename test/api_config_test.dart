import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/core/config/api_config.dart';

void main() {
  group('ApiConfig release endpoint validation', () {
    test('accepts an HTTPS API endpoint ending in /api', () {
      expect(
        () => ApiConfig.validateBaseUrl(
          'https://api.example.com/api',
          release: true,
        ),
        returnsNormally,
      );
    });

    test('accepts a versioned HTTPS API path ending in /api', () {
      expect(
        () => ApiConfig.validateBaseUrl(
          'https://api.example.com/v2/api/',
          release: true,
        ),
        returnsNormally,
      );
    });

    test('rejects the emulator HTTP default in release mode', () {
      expect(
        () => ApiConfig.validateBaseUrl(
          'http://10.0.2.2:5000/api',
          release: true,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('rejects credentials, query strings, and fragments', () {
      for (final value in [
        'https://user:password@api.example.com/api',
        'https://api.example.com/api?debug=true',
        'https://api.example.com/api#fragment',
        'https://api.example.com/v2',
        'not a URL',
      ]) {
        expect(
          () => ApiConfig.validateBaseUrl(value, release: true),
          throwsA(isA<StateError>()),
          reason: 'Expected release endpoint to reject $value',
        );
      }
    });

    test('does not constrain local development endpoints', () {
      expect(
        () => ApiConfig.validateBaseUrl(
          'http://10.0.2.2:5000/api',
          release: false,
        ),
        returnsNormally,
      );
    });
  });
}
