import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/services/api_client.dart';
import '../domain/mass_entry.dart';
import '../domain/pending_entry_submission.dart';
import 'register_repository.dart';

enum PendingEntryStatusKind {
  none,
  available,
  expired,
  conflict,
  confirmedSuccess,
  confirmedRejection,
  corrupt,
  expiryCleanupFailed,
  scopeCleanupFailed,
}

class PendingEntryStatus {
  const PendingEntryStatus(
    this.kind, {
    this.submission,
    this.expiredNotice,
  });

  final PendingEntryStatusKind kind;
  final PendingEntrySubmission? submission;
  final ExpiredEntryNotice? expiredNotice;

  static const none = PendingEntryStatus(PendingEntryStatusKind.none);
  static const corrupt = PendingEntryStatus(PendingEntryStatusKind.corrupt);
}

enum EntrySubmissionOutcome {
  success,
  confirmedRejection,
  outcomeUnknown,
  conflict,
  blocked,
  expired,
  storageUnavailable,
  keyGenerationUnavailable,
  sessionChanged,
  noPendingSubmission,
}

class ExpiredEntryAcknowledgementRequired implements Exception {}

class EntrySubmissionResult {
  const EntrySubmissionResult(
    this.outcome, {
    this.entry,
    this.recoveryRecordRetained = false,
    this.retryAfterAuthentication = false,
  });

  final EntrySubmissionOutcome outcome;
  final MassEntry? entry;
  final bool recoveryRecordRetained;
  final bool retryAfterAuthentication;
}

/// Serializes durable pending writes and sends so two forms cannot replace or
/// submit competing requests for the same account/parish at once.
class EntrySubmissionService {
  EntrySubmissionService({
    required RegisterRepository repository,
    FlutterSecureStorage? storage,
  })  : _repository = repository,
        _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  static const _storagePrefix = 'mass_register_pending_entry_v1_';
  static final _keyPattern = RegExp(r'^[A-Za-z0-9._:-]{1,200}$');

  final RegisterRepository _repository;
  final FlutterSecureStorage _storage;
  Future<void> _operationTail = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final completer = Completer<T>();
    _operationTail = _operationTail.then((_) async {
      try {
        completer.complete(await operation());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<PendingEntryStatus> loadPending({
    required String userId,
    required String parishId,
  }) =>
      _serialized(() => _loadPending(userId: userId, parishId: parishId));

  Future<PendingEntryStatus> _loadPending({
    required String userId,
    required String parishId,
  }) async {
    _validateScope(userId, parishId);
    final raw = await _storage.read(key: _storageKey(userId, parishId));
    if (raw == null) return PendingEntryStatus.none;

    dynamic decodedValue;
    try {
      decodedValue = jsonDecode(raw);
    } on FormatException {
      // Without a parseable ownership envelope, deletion could affect data
      // whose account cannot be established. Keep it blocked for safe review.
      return const PendingEntryStatus(
        PendingEntryStatusKind.scopeCleanupFailed,
      );
    }
    if (decodedValue is! Map<String, dynamic> ||
        !pendingEntryRecordMatchesScope(
          decodedValue,
          expectedUserId: userId,
          expectedParishId: parishId,
        )) {
      return const PendingEntryStatus(
        PendingEntryStatusKind.scopeCleanupFailed,
      );
    }
    final decoded = decodedValue;
    final createdAt = pendingEntryRecordCreatedAt(decoded);

    if (decoded['state'] == ExpiredEntryNotice.state) {
      try {
        final notice = ExpiredEntryNotice.fromJson(
          decoded,
          expectedUserId: userId,
          expectedParishId: parishId,
        );
        return PendingEntryStatus(
          PendingEntryStatusKind.expired,
          expiredNotice: notice,
        );
      } on FormatException {
        // A stale or malformed tombstone may still contain the original key
        // and payload. Continue below and redact it from its validated scope.
      } on TypeError {
        // Treat malformed fields the same way without exposing their values.
      }
    }

    // Validate the scope before checking age or payload. At the seven-day
    // boundary, even an otherwise malformed record is replaced by a minimal
    // notice when its owner and creation time are trustworthy.
    if (createdAt != null &&
        !DateTime.now().toUtc().isBefore(
          createdAt.add(PendingEntrySubmission.maxAge),
        )) {
      return _replaceWithExpiredNotice(
        userId: userId,
        parishId: parishId,
        createdAt: createdAt,
      );
    }

    try {
      final record = PendingEntrySubmission.fromJson(
        decoded,
        expectedUserId: userId,
        expectedParishId: parishId,
      );
      switch (record.state) {
        case EntrySubmissionState.conflict:
          return PendingEntryStatus(
            PendingEntryStatusKind.conflict,
            submission: record,
          );
        case EntrySubmissionState.confirmedSuccess:
          return PendingEntryStatus(
            PendingEntryStatusKind.confirmedSuccess,
            submission: record,
          );
        case EntrySubmissionState.confirmedRejection:
          return PendingEntryStatus(
            PendingEntryStatusKind.confirmedRejection,
            submission: record,
          );
        case EntrySubmissionState.submitting:
        case EntrySubmissionState.outcomeUnknown:
          // A process may have stopped before receiving the HTTP response.
          // Loading only exposes the record; it never sends it automatically.
          return PendingEntryStatus(
            PendingEntryStatusKind.available,
            submission: record,
          );
        case EntrySubmissionState.draft:
        case EntrySubmissionState.pendingRecoveryAvailable:
        case EntrySubmissionState.pendingExpired:
        case EntrySubmissionState.explicitlyAbandoned:
          return PendingEntryStatus.corrupt;
      }
    } on FormatException {
      return PendingEntryStatus.corrupt;
    } on TypeError {
      return PendingEntryStatus.corrupt;
    }
  }

  Future<EntrySubmissionResult> submitNewEntry({
    required MassEntry entry,
    required String userId,
    required String parishId,
    required bool Function() isCurrentSession,
  }) =>
      _serialized(() async {
        _validateScope(userId, parishId);
        late final PendingEntryStatus current;
        try {
          current = await _loadPending(userId: userId, parishId: parishId);
        } catch (_) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.storageUnavailable,
          );
        }
        if (current.kind != PendingEntryStatusKind.none) {
          return EntrySubmissionResult(
            current.kind == PendingEntryStatusKind.expired
                ? EntrySubmissionOutcome.expired
                : current.kind == PendingEntryStatusKind.expiryCleanupFailed
                    ? EntrySubmissionOutcome.storageUnavailable
                    : EntrySubmissionOutcome.blocked,
            recoveryRecordRetained: true,
          );
        }

        late final Map<String, dynamic> payload;
        try {
          payload = _repository.entryCreatePayload(entry);
        } catch (_) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.confirmedRejection,
          );
        }
        final payloadJson = jsonEncode(payload);
        late final String idempotencyKey;
        try {
          idempotencyKey = _repository.newEntryIdempotencyKey();
          if (!_keyPattern.hasMatch(idempotencyKey)) {
            throw const FormatException('Could not generate a valid submission key.');
          }
        } catch (_) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.keyGenerationUnavailable,
          );
        }
        final record = PendingEntrySubmission(
          idempotencyKey: idempotencyKey,
          payloadJson: payloadJson,
          userId: userId,
          parishId: parishId,
          createdAt: DateTime.now().toUtc(),
          state: EntrySubmissionState.submitting,
        );

        // Persist before any network request. If secure storage fails, nothing
        // is sent and the caller can truthfully report that no submission began.
        try {
          await _write(record);
        } catch (_) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.storageUnavailable,
          );
        }

        if (!isCurrentSession()) {
          await _tryWrite(record.copyWith(
            state: EntrySubmissionState.outcomeUnknown,
          ));
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.sessionChanged,
            recoveryRecordRetained: true,
          );
        }
        return _transmit(record, isCurrentSession: isCurrentSession);
      });

  Future<EntrySubmissionResult> retryPending({
    required String userId,
    required String parishId,
    required bool Function() isCurrentSession,
  }) =>
      _serialized(() async {
        late final PendingEntryStatus status;
        try {
          status = await _loadPending(userId: userId, parishId: parishId);
        } catch (_) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.storageUnavailable,
            recoveryRecordRetained: true,
          );
        }
        if (status.kind == PendingEntryStatusKind.none) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.noPendingSubmission,
          );
        }
        if (status.kind == PendingEntryStatusKind.expired) {
          return const EntrySubmissionResult(EntrySubmissionOutcome.expired,
              recoveryRecordRetained: true);
        }
        if (status.kind == PendingEntryStatusKind.conflict ||
            status.kind == PendingEntryStatusKind.corrupt ||
            status.kind == PendingEntryStatusKind.confirmedRejection) {
          return const EntrySubmissionResult(EntrySubmissionOutcome.blocked,
              recoveryRecordRetained: true);
        }
        final record = status.submission;
        if (record == null) {
          return const EntrySubmissionResult(EntrySubmissionOutcome.blocked,
              recoveryRecordRetained: true);
        }
        if (!isCurrentSession()) {
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.sessionChanged,
            recoveryRecordRetained: true,
          );
        }
        return _transmit(record, isCurrentSession: isCurrentSession);
      });

  Future<EntrySubmissionResult> _transmit(
    PendingEntrySubmission record, {
    required bool Function() isCurrentSession,
  }) async {
    final sending = record.copyWith(
      state: EntrySubmissionState.submitting,
    );
    try {
      await _write(sending);
    } catch (_) {
      return const EntrySubmissionResult(
        EntrySubmissionOutcome.storageUnavailable,
        recoveryRecordRetained: true,
      );
    }

    // Recheck after secure storage I/O so an account switch cannot send the
    // saved operation using a different active bearer token.
    if (!isCurrentSession()) {
      await _tryWrite(sending.copyWith(
        state: EntrySubmissionState.outcomeUnknown,
      ));
      return const EntrySubmissionResult(
        EntrySubmissionOutcome.sessionChanged,
        recoveryRecordRetained: true,
      );
    }

    try {
      final entry = await _repository.addEntryPayload(
        sending.payload,
        idempotencyKey: sending.idempotencyKey,
      );
      final confirmed = sending.copyWith(
        state: EntrySubmissionState.confirmedSuccess,
      );
      await _tryWrite(confirmed);
      final cleared = await _tryDelete(sending.userId, sending.parishId);
      return EntrySubmissionResult(
        EntrySubmissionOutcome.success,
        entry: entry,
        recoveryRecordRetained: !cleared,
      );
    } on Object catch (error) {
      final code = error is ApiException ? error.code : null;
      final statusCode = error is ApiException ? error.statusCode : null;
      final originalStatus =
          error is ApiException ? error.originalResponseStatusCode : null;

      if (code == 'IDEMPOTENCY_KEY_REUSED') {
        await _tryWrite(sending.copyWith(
          state: EntrySubmissionState.conflict,
        ));
        return const EntrySubmissionResult(
          EntrySubmissionOutcome.conflict,
          recoveryRecordRetained: true,
        );
      }

      // An invalid or malformed response cannot establish whether the server
      // committed the entry, regardless of the accompanying HTTP status.
      if (code == 'INVALID_RESPONSE') {
        await _tryWrite(sending.copyWith(
          state: EntrySubmissionState.outcomeUnknown,
        ));
        return const EntrySubmissionResult(
          EntrySubmissionOutcome.outcomeUnknown,
          recoveryRecordRetained: true,
        );
      }

      // A server or intermediary timeout does not prove that the entry was
      // not committed. Keep the exact request available for same-key replay.
      if (statusCode == 408) {
        await _tryWrite(sending.copyWith(
          state: EntrySubmissionState.outcomeUnknown,
        ));
        return const EntrySubmissionResult(
          EntrySubmissionOutcome.outcomeUnknown,
          recoveryRecordRetained: true,
        );
      }

      if (statusCode != null && statusCode >= 400 && statusCode < 500) {
        // Authentication/rate-limit failures are confirmed rejections, but
        // the exact request remains useful for a same-account manual retry.
        final retryableAfterSession =
            statusCode == 401 || statusCode == 403 || statusCode == 429 ||
            originalStatus == 401;
        if (retryableAfterSession) {
          await _tryWrite(sending.copyWith(
            state: EntrySubmissionState.outcomeUnknown,
          ));
          return const EntrySubmissionResult(
            EntrySubmissionOutcome.confirmedRejection,
            recoveryRecordRetained: true,
            retryAfterAuthentication: true,
          );
        }

        final rejected = sending.copyWith(
          state: EntrySubmissionState.confirmedRejection,
        );
        await _tryWrite(rejected);
        final cleared = await _tryDelete(sending.userId, sending.parishId);
        return EntrySubmissionResult(
          EntrySubmissionOutcome.confirmedRejection,
          recoveryRecordRetained: !cleared,
        );
      }

      await _tryWrite(sending.copyWith(
        state: EntrySubmissionState.outcomeUnknown,
      ));
      return const EntrySubmissionResult(
        EntrySubmissionOutcome.outcomeUnknown,
        recoveryRecordRetained: true,
      );
    }
  }

  Future<void> abandonPending({
    required String userId,
    required String parishId,
  }) =>
      _serialized(() async {
        _validateScope(userId, parishId);
        final key = _storageKey(userId, parishId);
        final raw = await _storage.read(key: key);
        if (raw == null) return;
        dynamic decodedValue;
        try {
          decodedValue = jsonDecode(raw);
        } on FormatException {
          throw StateError(
            'Pending record scope cannot be verified; cleanup is blocked.',
          );
        }
        if (decodedValue is! Map<String, dynamic> ||
            !pendingEntryRecordMatchesScope(
              decodedValue,
              expectedUserId: userId,
              expectedParishId: parishId,
            )) {
          throw StateError(
            'Pending record scope cannot be verified; cleanup is blocked.',
          );
        }
        final decoded = decodedValue;
        final createdAt = pendingEntryRecordCreatedAt(decoded);
        if (decoded['state'] == ExpiredEntryNotice.state) {
          try {
            ExpiredEntryNotice.fromJson(
              decoded,
              expectedUserId: userId,
              expectedParishId: parishId,
            );
            throw ExpiredEntryAcknowledgementRequired();
          } on FormatException {
            // If it is a malformed expired tombstone, redact it below when its
            // validated scope and timestamp establish the seven-day boundary.
          } on TypeError {
            // Same fail-closed handling for malformed field types.
          }
        }
        if (createdAt != null &&
            !DateTime.now().toUtc().isBefore(
              createdAt.add(PendingEntrySubmission.maxAge),
            )) {
          final status = await _replaceWithExpiredNotice(
            userId: userId,
            parishId: parishId,
            createdAt: createdAt,
          );
          if (status.kind != PendingEntryStatusKind.expired) {
            throw StateError(
              'Expired pending data could not be securely redacted.',
            );
          }
          throw ExpiredEntryAcknowledgementRequired();
        }
        await _storage.delete(key: key);
      });

  Future<PendingEntryStatus> _replaceWithExpiredNotice({
    required String userId,
    required String parishId,
    required DateTime createdAt,
  }) async {
    final notice = ExpiredEntryNotice(
      userId: userId,
      parishId: parishId,
      createdAt: createdAt,
      expiresAt: createdAt.add(PendingEntrySubmission.maxAge),
    );
    try {
      await _storage.write(
        key: _storageKey(userId, parishId),
        value: jsonEncode(notice.toJson()),
      );
    } catch (_) {
      return const PendingEntryStatus(
        PendingEntryStatusKind.expiryCleanupFailed,
      );
    }
    return PendingEntryStatus(
      PendingEntryStatusKind.expired,
      expiredNotice: notice,
    );
  }

  Future<void> acknowledgeExpiredNotice({
    required String userId,
    required String parishId,
  }) =>
      _serialized(() async {
        _validateScope(userId, parishId);
        final key = _storageKey(userId, parishId);
        final raw = await _storage.read(key: key);
        if (raw == null) return;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic> ||
            decoded['state'] != ExpiredEntryNotice.state) {
          throw const FormatException('No expired entry notice is available.');
        }
        ExpiredEntryNotice.fromJson(
          decoded,
          expectedUserId: userId,
          expectedParishId: parishId,
        );
        // Delete only after the caller's explicit acknowledgement. Failure is
        // propagated so the notice continues to block a new submission.
        await _storage.delete(key: key);
      });

  Future<void> _write(PendingEntrySubmission record) async {
    await _storage.write(
      key: _storageKey(record.userId, record.parishId),
      value: jsonEncode(record.toJson()),
    );
  }

  Future<void> _tryWrite(PendingEntrySubmission record) async {
    try {
      await _write(record);
    } catch (_) {
      // The previously persisted record remains a safe replay point.
    }
  }

  Future<bool> _tryDelete(String userId, String parishId) async {
    try {
      await _storage.delete(key: _storageKey(userId, parishId));
      return true;
    } catch (_) {
      return false;
    }
  }

  String _storageKey(String userId, String parishId) =>
      '$_storagePrefix${userId.toLowerCase()}_${parishId.toLowerCase()}';

  void _validateScope(String userId, String parishId) {
    if (!RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(userId) ||
        !RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(parishId)) {
      throw const FormatException('A valid authenticated parish is required.');
    }
  }

}
