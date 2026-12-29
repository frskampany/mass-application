// lib/features/register/data/register_repository.dart
//
// Mass entries repository backed by the independent REST API.
// Preserves full offeredBy and celebratedOn end-to-end with PostgreSQL.
// Preserves user-added years in SharedPreferences merged with backend stats.

import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/config/api_config.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/services/api_client.dart';
import '../domain/mass_entry.dart';
import '../domain/mass_type.dart';

class RegisterRepository {
  RegisterRepository({
    required ApiClient apiClient,
    required SharedPreferences prefs,
  })  : _api = apiClient,
        // ignore: prefer_initializing_formals
        _prefs = prefs;

  final ApiClient _api;
  final SharedPreferences _prefs;

  /// Generates one high-entropy key for a logical entry creation. Callers must
  /// persist and reuse it for retries rather than generating a replacement.
  String newEntryIdempotencyKey() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join();
  }

  // ── Month helpers ────────────────────────────────────────────────────────

  static int monthNameToInt(String name) {
    final idx = AppConstants.months.indexOf(name);
    return idx >= 0 ? idx + 1 : 1;
  }

  static String monthIntToName(dynamic m) {
    final i = m is int ? m : int.tryParse('$m') ?? 1;
    if (i < 1 || i > 12) return AppConstants.months[0];
    return AppConstants.months[i - 1];
  }

  // ── Map backend JSON → MassEntry ─────────────────────────────────────────

  static MassEntry _fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString() ?? '';
    final yearRaw = json['year'] ?? json['register_year'] ?? '';
    final monthRaw = json['month'] ?? json['register_month'] ?? '';
    final monthStr = monthRaw is int
        ? monthIntToName(monthRaw)
        : (AppConstants.months.contains(monthRaw.toString())
            ? monthRaw.toString()
            : monthIntToName(int.tryParse(monthRaw.toString()) ?? 1));

    return MassEntry.fromMap(id, {
      'year': yearRaw.toString(),
      'month': monthStr,
      'date': json['date'] ?? json['mass_date'] ?? '',
      'type': json.containsKey('type') ? json['type'] : json['mass_type'],
      'massTypeId': json.containsKey('massTypeId')
          ? json['massTypeId']
          : json['mass_type_id'],
      'offered_by': json['offeredBy'] ?? json['offered_by'] ?? '',
      'remark': json['remark'] ?? '',
      'amount': json['amount'],
      'celebrated': json['celebrated'] ?? false,
      'celebrated_on': json['celebratedOn'] ?? json['celebrated_on'],
      'createdAt': json['createdAt'] ?? json['created_at'],
    });
  }

  // ── Map MassEntry → backend POST/PUT body ────────────────────────────────

  static Map<String, dynamic> _toApiBody(
    MassEntry e, {
    bool includeMassTypeId = false,
  }) => {
        'year': int.tryParse(e.year) ?? 0,
        'month': monthNameToInt(e.month),
        'date': e.date,
        'offeredBy': e.offeredBy.trim(),
        'remark': e.remark.trim(),
        'amount': e.amount,
        'celebrated': e.celebrated,
        'celebratedOn':
            e.celebratedOn == null ? null : _isoDate(e.celebratedOn!),
        if (includeMassTypeId) 'massTypeId': e.massTypeId,
      };

  // ── Entries CRUD ─────────────────────────────────────────────────────────

  Map<String, dynamic> entryCreatePayload(MassEntry entry) {
    if (!MassType.isValidUuid(entry.massTypeId ?? '')) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'A valid Mass Type must be selected before creating an entry.',
      );
    }
    return _toApiBody(entry, includeMassTypeId: true);
  }

  Future<MassEntry> addEntry(
    MassEntry entry, {
    required String idempotencyKey,
  }) =>
      addEntryPayload(
        entryCreatePayload(entry),
        idempotencyKey: idempotencyKey,
      );

  Future<MassEntry> addEntryPayload(
    Map<String, dynamic> payload, {
    required String idempotencyKey,
  }) async {
    const expectedPayloadKeys = {
      'year',
      'month',
      'date',
      'offeredBy',
      'remark',
      'amount',
      'celebrated',
      'celebratedOn',
      'massTypeId',
    };
    if (!RegExp(r'^[A-Za-z0-9._:-]{1,200}$').hasMatch(idempotencyKey)) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'Invalid entry submission key.',
      );
    }
    if (payload.keys.toSet().length != expectedPayloadKeys.length ||
        !payload.keys.toSet().containsAll(expectedPayloadKeys) ||
        !MassType.isValidUuid(payload['massTypeId']?.toString() ?? '')) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'The entry request is invalid.',
      );
    }
    final res = await _api.post(
      ApiConfig.entries,
      body: Map<String, dynamic>.from(payload),
      idempotencyKey: idempotencyKey,
    );
    return _fromJson(res['entry'] as Map<String, dynamic>);
  }

  Future<MassEntry> updateEntry(
    MassEntry entry, {
    bool massTypeChanged = false,
  }) async {
    if (massTypeChanged && !MassType.isValidUuid(entry.massTypeId ?? '')) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'A valid parish Mass Type must be selected.',
      );
    }
    final res = await _api.put(
      '${ApiConfig.entries}/${entry.id}',
      body: _toApiBody(entry, includeMassTypeId: massTypeChanged),
    );
    return _fromJson(res['entry'] as Map<String, dynamic>);
  }

  Future<void> deleteEntry(String entryId) async {
    await _api.delete('${ApiConfig.entries}/$entryId');
  }

  // ── Queries ──────────────────────────────────────────────────────────────

  Future<List<MassEntry>> _fetchAllPages(Map<String, String> baseParams) async {
    final all = <MassEntry>[];
    var page = 1;
    while (true) {
      final res = await _api.get(
        ApiConfig.entries,
        queryParams: {
          ...baseParams,
          'limit': '100',
          'page': page.toString(),
        },
      );
      final batch = _parseList(res);
      all.addAll(batch);
      final pagination = res['pagination'] as Map<String, dynamic>?;
      final totalPages = (pagination?['totalPages'] as num?)?.toInt() ?? 1;
      if (page >= totalPages || batch.length < 100) break;
      page++;
    }
    return all;
  }

  Future<List<MassEntry>> getEntriesForYear(String year) async {
    return _fetchAllPages({
      'year': year,
      'sortBy': 'date',
      'sortOrder': 'asc',
    });
  }

  Future<List<MassEntry>> getEntriesForMonth(String year, String month) async {
    return _fetchAllPages({
      'year': year,
      'month': monthNameToInt(month).toString(),
      'sortBy': 'date',
      'sortOrder': 'asc',
    });
  }

  Future<List<MassEntry>> getUpcomingEntries() async {
    final today = _isoDate(DateTime.now());
    final tomorrow = _isoDate(DateTime.now().add(const Duration(days: 1)));
    return _fetchAllPages({
      'dateFrom': today,
      'dateTo': tomorrow,
      'sortBy': 'date',
      'sortOrder': 'asc',
    });
  }

  Future<int> getUpcomingDueCount() async {
    final entries = await getUpcomingEntries();
    return entries.where((e) => !e.celebrated).length;
  }

  Future<List<DateTime>> getPendingReminderDates() async {
    final today = _isoDate(DateTime.now());
    final future = _isoDate(DateTime.now().add(const Duration(days: 60)));
    final entries = await _fetchAllPages({
      'dateFrom': today,
      'dateTo': future,
      'sortBy': 'date',
      'sortOrder': 'asc',
    });
    return entries
        .where((e) => !e.celebrated)
        .map((e) => DateTime.tryParse(e.date))
        .whereType<DateTime>()
        .toList();
  }

  // ── Years (backend stats merged with persisted custom years) ─────────────

  static const String _customYearsKey = 'maas_custom_years';

  Future<List<String>> getYears() async {
    final localYears = _prefs.getStringList(_customYearsKey) ?? const [];
    final yearSet = <String>{
      DateTime.now().year.toString(),
      ...localYears.where((y) => RegExp(r'^[0-9]{4}$').hasMatch(y)),
    };

    try {
      final res = await _api.get(ApiConfig.entriesStats);
      final stats = res['stats'] as Map<String, dynamic>? ?? {};
      final byYear =
          (stats['byYear'] ?? stats['yearWiseTotals']) as List<dynamic>? ?? [];
      for (final y in byYear) {
        final s = (y as Map<String, dynamic>)['year']?.toString() ?? '';
        if (s.isNotEmpty) yearSet.add(s);
      }
    } on ApiException {
      // Keep local + current year if offline
    }

    return yearSet.toList()..sort((a, b) => a.compareTo(b));
  }

  Future<void> addYear(String year) async {
    final trimmed = year.trim();
    if (!RegExp(r'^[0-9]{4}$').hasMatch(trimmed)) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'Year must be a 4-digit number.',
      );
    }
    final current = List<String>.from(_prefs.getStringList(_customYearsKey) ?? const []);
    if (!current.contains(trimmed)) {
      current.add(trimmed);
      await _prefs.setStringList(_customYearsKey, current);
    }
  }

  Future<void> deleteYear(String year) async {
    final existing = await getEntriesForYear(year);
    if (existing.isNotEmpty) {
      throw const ApiException(
        code: 'YEAR_NOT_EMPTY',
        message: 'Only an empty year can be deleted.',
      );
    }
    final current = List<String>.from(_prefs.getStringList(_customYearsKey) ?? const []);
    current.remove(year);
    await _prefs.setStringList(_customYearsKey, current);
  }

  // ── Dashboard stats ──────────────────────────────────────────────────────

  Future<Map<String, dynamic>> getStats({String? year, String? month}) async {
    final params = <String, String>{};
    if (year != null) params['year'] = year;
    if (month != null) params['month'] = monthNameToInt(month).toString();
    final res = await _api.get(ApiConfig.entriesStats, queryParams: params);
    return res['stats'] as Map<String, dynamic>? ?? {};
  }

  // ── Parish Mass Type API and offline display cache ─────────────────────────

  static const List<String> kadamattaDefaults = [
    'ഒരു കുർബാന',
    'ഉയിർവരുടെ പാട്ടുകുർബാന',
    'മരിച്ചവരുടെ പാട്ടുകുർബാന',
    'റാസ',
    'ഉഭയ കുർബാന',
  ];

  static const List<String> cholliyathDefaults = [
    ...kadamattaDefaults,
    'തനതു കുർബാന',
    'വികാരി കുർബാന',
    'Bination',
  ];

  static const String _massTypesCachePrefix =
      'mass_register_mass_types_v1_';
  static const Set<int> _massTypesCacheFallbackStatuses = {
    500,
    502,
    503,
    504,
  };

  Future<MassTypeCatalogue> getMassTypes(String parishId) async {
    if (!MassType.isValidUuid(parishId)) {
      throw const ApiException(
        code: 'PARISH_MEMBERSHIP_REQUIRED',
        message: 'A valid parish membership is required to load Mass Types.',
      );
    }

    late final Map<String, dynamic> response;
    try {
      response = await _api.get(ApiConfig.massTypes);
    } on ApiException catch (error) {
      if (!_canUseCachedMassTypes(error)) rethrow;
      final cached = await _readMassTypesCache(parishId);
      if (cached != null) {
        return MassTypeCatalogue(
          parishId: parishId,
          types: cached,
          isCached: true,
        );
      }
      rethrow;
    }

    final types = _parseMassTypesResponse(response);
    // Cache failure must not discard a valid live server response.
    try {
      await _prefs.setString(
        _massTypesCacheKey(parishId),
        jsonEncode({
          'parishId': parishId,
          'massTypes': types.map((type) => type.toJson()).toList(),
        }),
      );
    } catch (_) {
      // Continue with the validated live catalogue; offline cache may be stale.
    }
    return MassTypeCatalogue(
      parishId: parishId,
      types: types,
      isCached: false,
    );
  }

  Future<MassType> createMassType(String name) async {
    final response = await _api.post(
      ApiConfig.massTypes,
      body: {'name': _validatedMassTypeName(name)},
    );
    return _parseMassTypeMutation(response);
  }

  Future<MassType> renameMassType(String id, String name) async {
    _requireMassTypeId(id);
    final response = await _api.put(
      '${ApiConfig.massTypes}/$id',
      body: {'name': _validatedMassTypeName(name)},
    );
    final updated = _parseMassTypeMutation(response);
    if (updated.id != id) {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned a different Mass Type.',
      );
    }
    return updated;
  }

  Future<void> deleteMassType(String id) async {
    _requireMassTypeId(id);
    final response = await _api.delete('${ApiConfig.massTypes}/$id');
    if (response['success'] != true || response['deletedId'] != id) {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid Mass Type deletion response.',
      );
    }
  }

  static bool _canUseCachedMassTypes(ApiException error) =>
      error.cacheFallbackEligible &&
      error.statusCode != 401 &&
      error.statusCode != 403 &&
      error.originalResponseStatusCode != 401 &&
      error.code != 'INVALID_RESPONSE' &&
      (error.code == 'NETWORK_ERROR' ||
          error.code == 'TIMEOUT' ||
          _massTypesCacheFallbackStatuses.contains(error.statusCode));

  String _massTypesCacheKey(String parishId) =>
      '$_massTypesCachePrefix$parishId';

  Future<List<MassType>?> _readMassTypesCache(String parishId) async {
    try {
      final raw = _prefs.getString(_massTypesCacheKey(parishId));
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic> ||
          decoded['parishId'] != parishId ||
          decoded['massTypes'] is! List) {
        return null;
      }
      return (decoded['massTypes'] as List)
          .map(MassType.fromJson)
          .toList(growable: false);
    } catch (_) {
      // Corrupt or unreadable cache is never converted into catalogue data.
      return null;
    }
  }

  static List<MassType> _parseMassTypesResponse(
    Map<String, dynamic> response,
  ) {
    final rawTypes = response['massTypes'];
    if (response['success'] != true || rawTypes is! List) {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid Mass Type catalogue.',
      );
    }
    try {
      return rawTypes.map(MassType.fromJson).toList(growable: false);
    } on FormatException {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid Mass Type catalogue.',
      );
    }
  }

  static MassType _parseMassTypeMutation(Map<String, dynamic> response) {
    if (response['success'] != true || !response.containsKey('massType')) {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid Mass Type response.',
      );
    }
    try {
      return MassType.fromJson(response['massType']);
    } on FormatException {
      throw const ApiException(
        code: 'INVALID_RESPONSE',
        message: 'Server returned an invalid Mass Type response.',
      );
    }
  }

  static String _validatedMassTypeName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed.length > 100) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'Mass Type name must be between 1 and 100 characters.',
      );
    }
    return trimmed;
  }

  static void _requireMassTypeId(String id) {
    if (!MassType.isValidUuid(id)) {
      throw const ApiException(
        code: 'VALIDATION_ERROR',
        message: 'Invalid Mass Type ID.',
      );
    }
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  static List<MassEntry> _parseList(Map<String, dynamic> res) {
    final raw = res['entries'] ?? res['data'];
    List<dynamic> items;
    if (raw is List) {
      items = raw;
    } else if (raw is Map && raw.containsKey('entries')) {
      items = raw['entries'] as List<dynamic>;
    } else {
      items = [];
    }
    return items
        .whereType<Map<String, dynamic>>()
        .map(_fromJson)
        .toList();
  }

  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
