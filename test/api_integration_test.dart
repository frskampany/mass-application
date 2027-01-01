import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/core/services/api_client.dart';
import 'package:mass_register/features/auth/data/auth_repository.dart';
import 'package:mass_register/features/auth/domain/auth_exceptions.dart';
import 'package:mass_register/features/register/data/register_repository.dart';
import 'package:mass_register/features/register/domain/mass_entry.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = {};

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store[key];

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _store.remove(key);
  }
}

const _testUserId = '11111111-1111-4111-8111-111111111111';
const _testParishId = '22222222-2222-4222-8222-222222222222';
const _testMassTypeId = '33333333-3333-4333-8333-333333333333';

void main() {
  group('Flutter API Client & Repositories E2E Integration', () {
    late HttpServer server;
    late String baseUrl;
    late _InMemorySecureStorage storage;
    late SharedPreferences prefs;
    late ApiClient apiClient;
    late AuthRepository authRepo;
    late RegisterRepository registerRepo;

    String currentAccessToken = 'access-1';
    String currentRefreshToken = 'refresh-1';
    bool refreshRevoked = false;
    final entries = <Map<String, dynamic>>[];

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      storage = _InMemorySecureStorage();
      currentAccessToken = 'access-1';
      currentRefreshToken = 'refresh-1';
      refreshRevoked = false;
      entries.clear();

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUrl = 'http://127.0.0.1:${server.port}/api';
      apiClient = ApiClient(baseUrl: baseUrl, storage: storage);
      authRepo = AuthRepository(apiClient: apiClient);
      registerRepo = RegisterRepository(apiClient: apiClient, prefs: prefs);

      server.listen((HttpRequest req) async {
        final path = req.uri.path;
        final bodyStr = await utf8.decoder.bind(req).join();
        final body = bodyStr.isNotEmpty
            ? jsonDecode(bodyStr) as Map<String, dynamic>
            : <String, dynamic>{};

        void sendJson(int status, Map<String, dynamic> data) {
          req.response.statusCode = status;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode(data));
          req.response.close();
        }

        if (path == '/api/auth/register' && req.method == 'POST') {
          sendJson(201, {
            'success': true,
            'user': {
              'id': _testUserId,
              'name': body['name'],
              'email': body['email'],
              'role': 'user',
              'parishId': _testParishId,
              'parishName': 'Test Parish',
            },
            'accessToken': currentAccessToken,
            'refreshToken': currentRefreshToken,
          });
          return;
        }

        if (path == '/api/auth/login' && req.method == 'POST') {
          if (body['password'] == 'wrong') {
            sendJson(401, {
              'success': false,
              'error': {
                'code': 'INVALID_CREDENTIALS',
                'message': 'Invalid email or password',
              },
            });
            return;
          }
          sendJson(200, {
            'success': true,
            'user': {
              'id': _testUserId,
              'name': 'Fr. Joseph',
              'email': body['email'],
              'role': 'user',
              'parishId': _testParishId,
              'parishName': 'Test Parish',
            },
            'accessToken': currentAccessToken,
            'refreshToken': currentRefreshToken,
          });
          return;
        }

        if (path == '/api/auth/refresh' && req.method == 'POST') {
          if (refreshRevoked || body['refreshToken'] != currentRefreshToken) {
            sendJson(401, {
              'success': false,
              'error': {
                'code': 'REFRESH_TOKEN_REVOKED',
                'message': 'Refresh token has been revoked',
              },
            });
            return;
          }
          currentAccessToken = 'access-2';
          currentRefreshToken = 'refresh-2';
          sendJson(200, {
            'success': true,
            'accessToken': currentAccessToken,
            'refreshToken': currentRefreshToken,
          });
          return;
        }

        if (path == '/api/auth/logout' && req.method == 'POST') {
          refreshRevoked = true;
          sendJson(200, {
            'success': true,
            'message': 'Session revoked successfully',
          });
          return;
        }

        // Auth check for protected routes
        final authHeader = req.headers.value('authorization');
        if (authHeader != 'Bearer $currentAccessToken') {
          sendJson(401, {
            'success': false,
            'error': {
              'code': 'UNAUTHORIZED',
              'message': 'Access token expired',
            },
          });
          return;
        }

        if (path == '/api/auth/me' && req.method == 'GET') {
          sendJson(200, {
            'success': true,
            'user': {
              'id': _testUserId,
              'name': 'Fr. Joseph',
              'email': 'fr@parish.org',
              'role': 'user',
              'parishId': _testParishId,
              'parishName': 'Test Parish',
            },
          });
          return;
        }

        if (path == '/api/entries' && req.method == 'POST') {
          final created = {
            'id': 'e-${entries.length + 1}',
            'year': body['year'],
            'month': body['month'],
            'date': body['date'],
            'type': 'ഒരു കുർബാന',
            'massTypeId': body['massTypeId'],
            'remark': body['remark'],
            'amount': body['amount'],
            'celebrated': body['celebrated'],
            'createdAt': '2026-11-25T00:00:00.000Z',
          };
          entries.add(created);
          sendJson(201, {'success': true, 'entry': created});
          return;
        }

        if (path == '/api/entries' && req.method == 'GET') {
          final page = int.tryParse(req.uri.queryParameters['page'] ?? '1') ?? 1;
          final limit = int.tryParse(req.uri.queryParameters['limit'] ?? '20') ?? 20;
          final start = (page - 1) * limit;
          final slice = start >= entries.length
              ? <Map<String, dynamic>>[]
              : entries.skip(start).take(limit).toList();
          sendJson(200, {
            'success': true,
            'entries': slice,
            'pagination': {
              'page': page,
              'limit': limit,
              'total': entries.length,
              'totalPages': (entries.length / limit).ceil().clamp(1, 999),
            },
          });
          return;
        }

        if (path == '/api/entries/stats' && req.method == 'GET') {
          sendJson(200, {
            'success': true,
            'stats': {
              'totalEntries': entries.length,
              'totalAmount': entries.fold<num>(
                  0, (sum, e) => sum + ((e['amount'] as num?) ?? 0)),
              'byYear': [
                {'year': 2026, 'totalEntries': entries.length},
              ],
            },
          });
          return;
        }

        if (path.startsWith('/api/entries/') && req.method == 'PUT') {
          final id = path.split('/').last;
          final idx = entries.indexWhere((e) => e['id'] == id);
          if (idx == -1) {
            sendJson(404, {
              'success': false,
              'error': {'code': 'ENTRY_NOT_FOUND', 'message': 'Not found'},
            });
            return;
          }
          entries[idx] = {...entries[idx], ...body};
          sendJson(200, {'success': true, 'entry': entries[idx]});
          return;
        }

        if (path.startsWith('/api/entries/') && req.method == 'DELETE') {
          final id = path.split('/').last;
          entries.removeWhere((e) => e['id'] == id);
          sendJson(200, {'success': true, 'deletedId': id});
          return;
        }

        sendJson(404, {
          'success': false,
          'error': {'code': 'NOT_FOUND', 'message': 'Not found'},
        });
      });
    });

    tearDown(() async {
      apiClient.dispose();
      await server.close(force: true);
    });

    test('invalid credentials, register, /me, and logout', () async {
      await expectLater(
        authRepo.signInWithEmailAndPassword(
          email: 'fr@parish.org',
          password: 'wrong',
        ),
        throwsA(isA<AuthException>().having(
          (e) => e.message,
          'message',
          'Incorrect email or password.',
        )),
      );

      final reg = await authRepo.createUserWithEmailAndPassword(
        name: 'Fr. Joseph',
        email: 'fr@parish.org',
        password: 'Password123!',
        invitationToken: 'test-invitation-token',
      );
      expect(reg.email, 'fr@parish.org');
      expect(await apiClient.getStoredRefreshToken(), 'refresh-1');

      final me = await authRepo.getUserProfile();
      expect(me.name, 'Fr. Joseph');

      await authRepo.signOut();
      expect(await apiClient.getStoredRefreshToken(), isNull);
      expect(apiClient.hasAccessToken, isFalse);
    });

    test('auto-refreshes expired access token on 401 and clears on revoked refresh', () async {
      await authRepo.signInWithEmailAndPassword(
        email: 'fr@parish.org',
        password: 'Password123!',
      );

      // Simulate server-side access token expiration
      currentAccessToken = 'expired-on-server-until-refresh';

      final me = await authRepo.getUserProfile();
      expect(me.email, 'fr@parish.org');
      expect(apiClient.accessToken, 'access-2');
      expect(await apiClient.getStoredRefreshToken(), 'refresh-2');

      // Now revoke refresh token and expire access token
      refreshRevoked = true;
      currentAccessToken = 'something-else';
      await expectLater(authRepo.getUserProfile(), throwsA(isA<AuthException>()));
      expect(await apiClient.getStoredRefreshToken(), isNull);
    });

    test('session restoration exchanges stored refresh token on app restart', () async {
      await authRepo.signInWithEmailAndPassword(
        email: 'fr@parish.org',
        password: 'Password123!',
      );

      // Simulate app restart with new ApiClient & AuthRepository sharing secure storage
      final restartedClient = ApiClient(baseUrl: baseUrl, storage: storage);
      final restartedAuth = AuthRepository(apiClient: restartedClient);
      final restored = await restartedAuth.restoreSession();
      expect(restored, isNotNull);
      expect(restored!.email, 'fr@parish.org');
      expect(await restartedClient.getStoredRefreshToken(), 'refresh-2');
      restartedClient.dispose();
    });

    test('entries CRUD, pagination (>100), and stats byYear parsing', () async {
      await authRepo.signInWithEmailAndPassword(
        email: 'fr@parish.org',
        password: 'Password123!',
      );

      final created = await registerRepo.addEntry(const MassEntry(
        id: '',
        year: '2026',
        month: 'November',
        date: '2026-11-25',
        type: 'ഒരു കുർബാന',
        massTypeId: _testMassTypeId,
        remark: 'Thanksgiving',
        amount: 250,
        celebrated: false,
      ), idempotencyKey: 'entry-test-key-1');
      expect(created.id, 'e-1');
      expect(created.month, 'November');

      final updated = await registerRepo.updateEntry(
        created.copyWith(celebrated: true, amount: 500),
      );
      expect(updated.celebrated, isTrue);
      expect(updated.amount, 500);

      // Add 105 more entries directly to verify pagination > 100
      for (var i = 2; i <= 106; i++) {
        entries.add({
          'id': 'e-$i',
          'year': 2026,
          'month': 11,
          'date': '2026-11-25',
          'type': 'ഒരു കുർബാന',
          'remark': 'Batch $i',
          'amount': 10,
          'celebrated': false,
        });
      }

      final yearEntries = await registerRepo.getEntriesForYear('2026');
      expect(yearEntries.length, 106);

      final years = await registerRepo.getYears();
      expect(years, ['2026', DateTime.now().year.toString()]..sort());

      final stats = await registerRepo.getStats(year: '2026');
      expect(stats['totalEntries'], 106);

      await registerRepo.deleteEntry('e-1');
      expect(entries.any((e) => e['id'] == 'e-1'), isFalse);
    });

    test('offline / unreachable server throws NETWORK_ERROR', () async {
      await server.close(force: true);
      await expectLater(
        authRepo.signInWithEmailAndPassword(
          email: 'fr@parish.org',
          password: 'Password123!',
        ),
        throwsA(isA<AuthException>().having(
          (e) => e.message,
          'message',
          'Could not reach the server. Check your connection.',
        )),
      );
    });
  });
}
