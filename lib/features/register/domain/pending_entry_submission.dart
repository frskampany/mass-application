import 'dart:convert';

import 'mass_type.dart';

enum EntrySubmissionState {
  draft,
  submitting,
  outcomeUnknown,
  confirmedSuccess,
  confirmedRejection,
  pendingRecoveryAvailable,
  pendingExpired,
  explicitlyAbandoned,
  conflict,
}

/// A durable, account-scoped snapshot used only to replay one entry request.
/// It is never automatically submitted when loaded.
class PendingEntrySubmission {
  const PendingEntrySubmission({
    required this.idempotencyKey,
    required this.payloadJson,
    required this.userId,
    required this.parishId,
    required this.createdAt,
    required this.state,
  });

  static const int schemaVersion = 1;
  static const Duration maxAge = Duration(days: 7);

  final String idempotencyKey;
  final String payloadJson;
  final String userId;
  final String parishId;
  final DateTime createdAt;
  final EntrySubmissionState state;

  Map<String, dynamic> get payload =>
      Map<String, dynamic>.from(jsonDecode(payloadJson) as Map);

  PendingEntrySubmission copyWith({EntrySubmissionState? state}) =>
      PendingEntrySubmission(
        idempotencyKey: idempotencyKey,
        payloadJson: payloadJson,
        userId: userId,
        parishId: parishId,
        createdAt: createdAt,
        state: state ?? this.state,
      );

  Map<String, Object?> toJson() => {
        'version': schemaVersion,
        'idempotencyKey': idempotencyKey,
        'payload': payloadJson,
        'userId': userId,
        'parishId': parishId,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'state': state.name,
      };

  factory PendingEntrySubmission.fromJson(
    Map<String, dynamic> json, {
    required String expectedUserId,
    required String expectedParishId,
  }) {
    if (json['version'] != schemaVersion ||
        json['idempotencyKey'] is! String ||
        json['payload'] is! String ||
        json['userId'] is! String ||
        json['parishId'] is! String ||
        json['createdAt'] is! String ||
        json['state'] is! String) {
      throw const FormatException('Invalid pending entry record.');
    }

    final key = json['idempotencyKey'] as String;
    final userId = json['userId'] as String;
    final parishId = json['parishId'] as String;
    final createdAt = pendingEntryRecordCreatedAt(json);
    final stateName = json['state'] as String;
    final payloadJson = json['payload'] as String;
    EntrySubmissionState? state;
    for (final candidate in EntrySubmissionState.values) {
      if (candidate.name == stateName) state = candidate;
    }

    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key) ||
        !_isUuid(userId) ||
        !_isUuid(parishId) ||
        userId.toLowerCase() != expectedUserId.toLowerCase() ||
        parishId.toLowerCase() != expectedParishId.toLowerCase() ||
        createdAt == null ||
        createdAt.isAfter(DateTime.now().toUtc().add(const Duration(minutes: 5))) ||
        state == null ||
        !const {
          EntrySubmissionState.submitting,
          EntrySubmissionState.outcomeUnknown,
          EntrySubmissionState.conflict,
          EntrySubmissionState.confirmedSuccess,
          EntrySubmissionState.confirmedRejection,
        }.contains(state)) {
      throw const FormatException('Invalid pending entry record.');
    }

    final decodedPayload = jsonDecode(payloadJson);
    if (decodedPayload is! Map<String, dynamic>) {
      throw const FormatException('Invalid pending entry payload.');
    }
    _validatePayload(decodedPayload);

    return PendingEntrySubmission(
      idempotencyKey: key,
      payloadJson: payloadJson,
      userId: userId,
      parishId: parishId,
      createdAt: createdAt,
      state: state,
    );
  }

  static bool _isUuid(String value) => isUuid(value);

  static void _validatePayload(Map<String, dynamic> payload) {
    const expectedKeys = {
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
    final amount = payload['amount'];
    final celebratedOn = payload['celebratedOn'];
    if (payload.keys.toSet().difference(expectedKeys).isNotEmpty ||
        payload.keys.toSet().length != expectedKeys.length ||
        !expectedKeys.containsAll(payload.keys) ||
        payload['year'] is! int ||
        (payload['year'] as int) < 1000 ||
        (payload['year'] as int) > 9999 ||
        payload['month'] is! int ||
        (payload['month'] as int) < 1 ||
        (payload['month'] as int) > 12 ||
        payload['date'] is! String ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(payload['date'] as String) ||
        payload['offeredBy'] is! String ||
        (payload['offeredBy'] as String).length > 255 ||
        payload['remark'] is! String ||
        (payload['remark'] as String).length > 1000 ||
        amount is! num ||
        !amount.isFinite ||
        amount < 0 ||
        amount > 10000000 ||
        payload['celebrated'] is! bool ||
        (celebratedOn != null &&
            (celebratedOn is! String ||
                !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(celebratedOn))) ||
        payload['massTypeId'] is! String ||
        !MassType.isValidUuid(payload['massTypeId'] as String)) {
      throw const FormatException('Invalid pending entry payload.');
    }
  }
}

/// Minimal tombstone retained after the seven-day recovery window. It carries
/// no request body or idempotency key and requires user acknowledgement.
class ExpiredEntryNotice {
  const ExpiredEntryNotice({
    required this.userId,
    required this.parishId,
    required this.createdAt,
    required this.expiresAt,
  });

  static const int schemaVersion = 2;
  static const String state = 'expired';

  final String userId;
  final String parishId;
  final DateTime createdAt;
  final DateTime expiresAt;

  Map<String, Object?> toJson() => {
        'version': schemaVersion,
        'state': state,
        'userId': userId,
        'parishId': parishId,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'expiresAt': expiresAt.toUtc().toIso8601String(),
      };

  factory ExpiredEntryNotice.fromJson(
    Map<String, dynamic> json, {
    required String expectedUserId,
    required String expectedParishId,
  }) {
    const expectedKeys = {
      'version',
      'state',
      'userId',
      'parishId',
      'createdAt',
      'expiresAt',
    };
    final userId = json['userId'];
    final parishId = json['parishId'];
    final createdAtRaw = json['createdAt'];
    final expiresAtRaw = json['expiresAt'];
    final createdAt = _parseCanonicalUtcTimestamp(createdAtRaw);
    final expiresAt = _parseCanonicalUtcTimestamp(expiresAtRaw);

    if (json.keys.toSet().length != expectedKeys.length ||
        !json.keys.toSet().containsAll(expectedKeys) ||
        json['version'] != schemaVersion ||
        json['state'] != state ||
        userId is! String ||
        parishId is! String ||
        !isUuid(userId) ||
        !isUuid(parishId) ||
        userId.toLowerCase() != expectedUserId.toLowerCase() ||
        parishId.toLowerCase() != expectedParishId.toLowerCase() ||
        createdAt == null ||
        expiresAt == null ||
        expiresAt != createdAt.add(PendingEntrySubmission.maxAge) ||
        DateTime.now().toUtc().isBefore(expiresAt)) {
      throw const FormatException('Invalid expired entry notice.');
    }

    return ExpiredEntryNotice(
      userId: userId,
      parishId: parishId,
      createdAt: createdAt,
      expiresAt: expiresAt,
    );
  }
}

bool isUuid(String value) => RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(value);

/// Checks only the ownership envelope; it never parses or exposes the request
/// payload or idempotency key.
bool pendingEntryRecordMatchesScope(
  Map<String, dynamic> json, {
  required String expectedUserId,
  required String expectedParishId,
}) {
  final userId = json['userId'];
  final parishId = json['parishId'];
  return userId is String &&
      parishId is String &&
      isUuid(userId) &&
      isUuid(parishId) &&
      userId.toLowerCase() == expectedUserId.toLowerCase() &&
      parishId.toLowerCase() == expectedParishId.toLowerCase();
}

DateTime? pendingEntryRecordCreatedAt(Map<String, dynamic> json) {
  return _parseCanonicalUtcTimestamp(json['createdAt']);
}

DateTime? _parseCanonicalUtcTimestamp(Object? value) {
  if (value is! String) return null;
  final parsed = DateTime.tryParse(value);
  if (parsed == null ||
      !parsed.isUtc ||
      parsed.toIso8601String() != value) {
    return null;
  }
  return parsed;
}
