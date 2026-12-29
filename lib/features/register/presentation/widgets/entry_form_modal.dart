import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/constants/app_constants.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/date_utils.dart';
import '../../../../core/services/api_client.dart';
import '../../../../core/widgets/app_dialog.dart';
import '../../../../core/widgets/app_toast.dart';
import '../../domain/mass_entry.dart';
import '../../domain/mass_type.dart';
import '../../data/register_repository.dart';
import '../../data/entry_submission_service.dart';
import '../../domain/pending_entry_submission.dart';
import '../register_providers.dart';
import '../../../../features/auth/presentation/auth_providers.dart';
import '../../../../core/l10n/app_strings.dart';

/// Full entry form modal for adding or editing a Mass intention entry.
/// Shows as a bottom sheet on phones and a dialog on tablet/desktop.
class EntryFormModal extends ConsumerStatefulWidget {
  /// The month this entry belongs to (full English name e.g. "January")
  final String month;

  /// If non-null, we're editing an existing entry. If null, we're adding new.
  final MassEntry? existingEntry;
  final bool cholliyathMode;
  final DateTime? initialDate;

  const EntryFormModal({
    super.key,
    required this.month,
    this.existingEntry,
    this.cholliyathMode = false,
    this.initialDate,
  });

  /// Show the entry form as a bottom sheet (phone) or dialog (tablet/desktop).
  static Future<void> show(
    BuildContext context, {
    required String month,
    MassEntry? existingEntry,
    bool cholliyathMode = false,
    DateTime? initialDate,
  }) async {
    final width = MediaQuery.of(context).size.width;
    final isWide = width >= AppConstants.tabletBreakpoint;

    if (isWide) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 48,
            vertical: 48,
          ),
          child: SizedBox(
            width: 560,
            child: EntryFormModal(
              month: month,
              existingEntry: existingEntry,
              cholliyathMode: cholliyathMode,
              initialDate: initialDate,
            ),
          ),
        ),
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => EntryFormModal(
          month: month,
          existingEntry: existingEntry,
          cholliyathMode: cholliyathMode,
          initialDate: initialDate,
        ),
      );
    }
  }

  @override
  ConsumerState<EntryFormModal> createState() => _EntryFormModalState();
}

class _EntryFormModalState extends ConsumerState<EntryFormModal> {
  final _formKey = GlobalKey<FormState>();
  late TextEditingController _dateCtrl;
  late TextEditingController _remarkCtrl;
  late TextEditingController _amountCtrl;
  late TextEditingController _offeredByCtrl;

  String? _selectedMassTypeId;
  bool _massTypeChanged = false;
  String? _saveError;
  bool _isSaving = false;
  bool _isDeleting = false;
  bool _isAddingType = false;
  EntrySubmissionState _submissionState = EntrySubmissionState.draft;
  late final String? _formUserId;
  late final String? _formParishId;

  DateTime? _pickedDate;

  bool get _isEditing => widget.existingEntry != null;

  @override
  void initState() {
    super.initState();

    final entry = widget.existingEntry;
    final openedBy = ref.read(currentUserProvider);
    _formUserId = openedBy?.id;
    _formParishId = openedBy?.parishId;

    // Default date: today if in the current month, otherwise the 1st
    DateTime defaultDate = _defaultDateForMonth();
    if (widget.initialDate != null) defaultDate = widget.initialDate!;
    if (entry != null) {
      defaultDate = AppDateUtils.parseLocalDate(entry.date) ?? defaultDate;
    }
    _pickedDate = defaultDate;

    _dateCtrl = TextEditingController(text: _formatDisplayDate(_pickedDate!));
    _remarkCtrl = TextEditingController(text: entry?.remark ?? '');
    _offeredByCtrl = TextEditingController(text: entry?.offeredBy ?? '');
    _amountCtrl = TextEditingController(
      text: entry != null
          ? (entry.amount == entry.amount.truncate()
                ? entry.amount.toInt().toString()
                : entry.amount.toString())
          : '0',
    );

    _selectedMassTypeId = entry?.massTypeId;
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _remarkCtrl.dispose();
    _offeredByCtrl.dispose();
    _amountCtrl.dispose();
    super.dispose();
  }

  DateTime _defaultDateForMonth() {
    final year = ref.read(selectedYearProvider);
    final bounds = AppDateUtils.monthBounds(year, widget.month);

    if (bounds == null) return DateTime.now();

    final today = DateTime.now();
    final minDate = AppDateUtils.parseLocalDate(bounds.min);
    final maxDate = AppDateUtils.parseLocalDate(bounds.max);

    if (minDate == null || maxDate == null) {
      return DateTime.now();
    }

    if (!today.isBefore(minDate) && !today.isAfter(maxDate)) {
      return today;
    }

    return minDate;
  }

  String _formatDisplayDate(DateTime dt) {
    final day = dt.day.toString().padLeft(2, '0');
    final monthNames = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '$day ${monthNames[dt.month - 1]} ${dt.year}';
  }

  Future<void> _pickDate() async {
    final year = ref.read(selectedYearProvider);
    final bounds = AppDateUtils.monthBounds(year, widget.month);
    if (bounds == null) return;

    final minDate = AppDateUtils.parseLocalDate(bounds.min)!;
    final maxDate = AppDateUtils.parseLocalDate(bounds.max)!;

    final picked = await showDatePicker(
      context: context,
      initialDate: _pickedDate!.isBefore(minDate)
          ? minDate
          : _pickedDate!.isAfter(maxDate)
          ? maxDate
          : _pickedDate!,
      firstDate: minDate,
      lastDate: maxDate,
      helpText: 'Select date in ${widget.month}',
    );

    if (picked != null) {
      setState(() {
        _pickedDate = picked;
        _dateCtrl.text = _formatDisplayDate(picked);
      });
    }
  }

  /// Handles the "+ Add new type" option in the mass type dropdown.
  Future<void> _handleAddNewType() async {
    if (_isAddingType) return;
    final user = ref.read(currentUserProvider);
    final catalogue = ref.read(massTypesProvider).asData?.value;
    if (user?.isAdmin != true || user?.parishId == null) {
      AppToast.show(
        context,
        'Only parish administrators can add Mass Types.',
        type: ToastType.warning,
      );
      return;
    }
    final accountId = user!.id;
    final parishId = user.parishId!;
    final container = ProviderScope.containerOf(context, listen: false);
    bool sessionMatches() {
      final current = ref.read(currentUserProvider);
      return current?.id == accountId &&
          current?.parishId == parishId &&
          current?.isAdmin == true;
    }

    void reportSessionChanged() {
      if (!mounted) return;
      AppToast.show(
        context,
        'Your account or parish changed. Sign in to the intended parish administrator account and retry.',
        type: ToastType.warning,
      );
    }

    if (catalogue == null || catalogue.isCached) {
      AppToast.show(
        context,
        'Connect to the server to manage Mass Types.',
        type: ToastType.warning,
      );
      return;
    }
    setState(() => _isAddingType = true);
    try {
      final newName = await AppDialogs.promptText(
        context,
        title: 'Add mass type',
        hint: 'e.g. Wedding Mass',
        subtitle: 'Enter a new mass type name.',
        maxLength: 100,
        validator: (val) {
          if (val == null || val.trim().isEmpty) {
            return 'Please enter a name.';
          }
          if (val.trim().length > 100) {
            return 'Name must be 100 characters or less.';
          }
          return null;
        },
      );
      if (!mounted || newName == null || newName.trim().isEmpty) return;
      if (!sessionMatches()) {
        reportSessionChanged();
        return;
      }

      final currentCatalogue = ref.read(massTypesProvider).asData?.value;
      if (currentCatalogue == null || currentCatalogue.isCached) {
        AppToast.show(
          context,
          'Reconnect and refresh the parish Mass Types before retrying.',
          type: ToastType.warning,
        );
        return;
      }

      final repo = ref.read(registerRepositoryProvider);
      // Recheck immediately before the request; the API client captures the
      // active session when this call begins.
      if (!sessionMatches()) {
        reportSessionChanged();
        return;
      }
      final added = await repo.createMassType(newName.trim());
      invalidateMassTypesInContainer(container, parishId);
      if (!mounted) return;

      // Treat refresh as a separate operation: the insert may have succeeded
      // even if the follow-up read fails, and must not be retried automatically.
      try {
        final refreshedTypes = await ref.read(massTypesProvider.future);
        if (!mounted) return;
        if (!refreshedTypes.types.any((type) => type.id == added.id)) {
          AppToast.show(
            context,
            'Mass type saved, but the refreshed list did not include it. Tap retry to reload.',
            type: ToastType.warning,
          );
          return;
        }
        setState(() {
          _selectedMassTypeId = added.id;
          _massTypeChanged = added.id != widget.existingEntry?.massTypeId;
        });
      } catch (_) {
        if (mounted) {
          AppToast.show(
            context,
            'Mass type saved, but the list could not refresh. Tap retry to reload.',
            type: ToastType.warning,
          );
        }
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          _massTypeErrorMessage(e),
          type: ToastType.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _isAddingType = false);
    }
  }

  bool _isFormSessionCurrent() {
    final active = ref.read(currentUserProvider);
    return active != null &&
        active.id == _formUserId &&
        active.parishId == _formParishId &&
        _formParishId != null;
  }

  bool _isOperationIdentityCurrent(String userId, String parishId) {
    final active = ref.read(currentUserProvider);
    return mounted &&
        userId == _formUserId &&
        parishId == _formParishId &&
        active?.id == userId &&
        active?.parishId == parishId;
  }

  Widget _submissionNotice(String message, RegisterColors colors) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.pendingBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.pending),
        ),
        child: Text(message, style: TextStyle(color: colors.pending)),
      );

  Widget _pendingSubmissionPanel(
    PendingEntryStatus status,
    RegisterColors colors,
  ) {
    final message = switch (status.kind) {
      PendingEntryStatusKind.available =>
        'A previous submission needs confirmation. Retry the original request to safely check its result, or explicitly abandon it before creating another entry.',
      PendingEntryStatusKind.expired =>
        'This pending submission expired after seven days. Its original outcome is still unknown; the saved request and key were removed. Review the register before acknowledging and creating another entry.',
      PendingEntryStatusKind.expiryCleanupFailed =>
        'The expired request could not yet be securely redacted. No new entry can be sent. Retry the cleanup when secure storage is available.',
      PendingEntryStatusKind.scopeCleanupFailed =>
        'The saved request scope could not be verified, so it was not removed. No new entry can be sent until secure storage can be safely checked.',
      PendingEntryStatusKind.conflict =>
        'This submission could not be safely replayed because its request data differs from the original submission. Do not retry it with a new key.',
      PendingEntryStatusKind.confirmedSuccess =>
        'The entry was saved, but secure recovery data could not be cleared. Retry the original request to confirm and clear it.',
      PendingEntryStatusKind.confirmedRejection =>
        'The server rejected the entry, but secure recovery data could not be cleared. Clear this rejected record before continuing.',
      PendingEntryStatusKind.corrupt =>
        'Pending recovery data is unreadable. It will not be submitted. Explicitly discard the damaged record before creating another entry.',
      PendingEntryStatusKind.none => '',
    };
    final canRetry = status.kind == PendingEntryStatusKind.available ||
        status.kind == PendingEntryStatusKind.confirmedSuccess;
    final canClearRejected =
        status.kind == PendingEntryStatusKind.confirmedRejection;
    final canAcknowledgeExpired =
        status.kind == PendingEntryStatusKind.expired;
    final canRetryExpiryCleanup =
        status.kind == PendingEntryStatusKind.expiryCleanupFailed;
    final canRetryScopeCleanup =
        status.kind == PendingEntryStatusKind.scopeCleanupFailed;
    final canAbandon = status.kind == PendingEntryStatusKind.available ||
        status.kind == PendingEntryStatusKind.conflict ||
        status.kind == PendingEntryStatusKind.corrupt;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.pendingBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.pending),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(message, style: TextStyle(color: colors.pending)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (canRetry)
                TextButton.icon(
                  onPressed: _isSaving ? null : _retryPendingSubmission,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(status.kind == PendingEntryStatusKind.confirmedSuccess
                      ? 'Confirm saved entry'
                      : 'Retry original request'),
                ),
              if (canClearRejected)
                TextButton.icon(
                  onPressed: _isSaving ? null : _clearRejectedPending,
                  icon: const Icon(Icons.clear_rounded),
                  label: const Text('Clear rejected request'),
                ),
              if (canAcknowledgeExpired)
                TextButton.icon(
                  onPressed: _isSaving ? null : _acknowledgeExpiredNotice,
                  icon: const Icon(Icons.check_circle_outline),
                  label: const Text('Acknowledge and continue'),
                ),
              if (canRetryExpiryCleanup)
                TextButton.icon(
                  onPressed: _isSaving ? null : _retryExpiredCleanup,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry secure cleanup'),
                ),
              if (canRetryScopeCleanup)
                TextButton.icon(
                  onPressed: _isSaving ? null : _retryExpiredCleanup,
                  icon: const Icon(Icons.refresh_rounded),
                  label: const Text('Retry safety check'),
                ),
              if (canAbandon)
                TextButton.icon(
                  onPressed: _isSaving ? null : _abandonPendingSubmission,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Abandon pending request'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _handleSave() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_isFormSessionCurrent()) {
      setState(() => _saveError =
          'The signed-in account changed. Close this form and reopen it before saving.');
      return;
    }
    final catalogueState = ref.read(massTypesProvider);
    final catalogue = catalogueState.asData?.value;
    if (catalogueState.isLoading ||
        catalogueState.hasError ||
        catalogue == null ||
        catalogue.isCached) {
      setState(() {
        _saveError =
            'Connect to the server and refresh the Mass Type list before saving.';
      });
      return;
    }
    MassType? selectedMassType;
    for (final type in catalogue.types) {
      if (type.id == _selectedMassTypeId) {
        selectedMassType = type;
        break;
      }
    }
    final originalMassTypeId = widget.existingEntry?.massTypeId;
    final massTypeChanged = _isEditing ? _massTypeChanged : true;
    if (!_isEditing && selectedMassType == null) {
      setState(() => _saveError = 'Please choose a Mass Type.');
      return;
    }
    if (massTypeChanged && selectedMassType == null) {
      setState(() {
        _saveError =
            'This Mass Type is no longer available. Select a current parish Mass Type.';
      });
      return;
    }
    if (_isEditing &&
        !massTypeChanged &&
        _selectedMassTypeId != originalMassTypeId) {
      setState(() => _saveError = 'The Mass Type selection changed. Please review it.');
      return;
    }

    final user = ref.read(currentUserProvider);
    if (user == null || user.id != _formUserId || user.parishId != _formParishId) {
      setState(() => _saveError = 'Please reopen the form under the same account.');
      return;
    }
    final operationUserId = user.id;
    final operationParishId = user.parishId!;

    final year = ref.read(selectedYearProvider);
    final dateStr = AppDateUtils.toLocalDateString(_pickedDate!);
    final rawAmount = widget.cholliyathMode
        ? 0.0
        : double.tryParse(_amountCtrl.text.trim()) ?? 0.0;
    final entry = MassEntry(
      id: widget.existingEntry?.id ?? '',
      year: year,
      month: widget.month,
      date: dateStr,
      type: _isEditing && !massTypeChanged
          ? widget.existingEntry!.typeSnapshot
          : selectedMassType?.name,
      massTypeId: _isEditing && !massTypeChanged
          ? widget.existingEntry!.massTypeId
          : selectedMassType?.id,
      offeredBy: _offeredByCtrl.text.trim(),
      remark: _remarkCtrl.text.trim(),
      amount: rawAmount,
      celebrated: widget.existingEntry?.celebrated ?? widget.cholliyathMode,
      celebratedOn:
          widget.existingEntry?.celebratedOn ??
          (widget.cholliyathMode ? _pickedDate : null),
      createdAt: widget.existingEntry?.createdAt,
    );

    final validationError = entry.validate(
      requireMassType: !_isEditing || massTypeChanged,
      validateTypeSnapshot: !_isEditing || massTypeChanged,
    );
    if (validationError != null) {
      AppToast.show(context, validationError, type: ToastType.warning);
      return;
    }

    setState(() {
      _isSaving = true;
      _saveError = null;
      _submissionState = EntrySubmissionState.submitting;
    });
    try {
      if (_isEditing) {
        await ref.read(registerRepositoryProvider).updateEntry(
              entry,
              massTypeChanged: massTypeChanged,
            );
        if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
          return;
        }
        _completeEntrySave(operationUserId, operationParishId);
        return;
      }

      final result = await ref.read(entrySubmissionServiceProvider).submitNewEntry(
            entry: entry,
            userId: operationUserId,
            parishId: operationParishId,
            isCurrentSession: _isFormSessionCurrent,
          );
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }
      await _applySubmissionResult(
        result,
        userId: operationUserId,
        parishId: operationParishId,
      );
    } catch (_) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() {
          _submissionState = EntrySubmissionState.outcomeUnknown;
          _saveError =
              'We couldn\'t confirm whether this entry was saved. Check the pending submission before creating another entry.';
        });
        ref.invalidate(pendingEntrySubmissionProvider);
      }
    } finally {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _retryPendingSubmission() async {
    if (!_isFormSessionCurrent()) {
      setState(() => _saveError =
          'The signed-in account changed. Close this form and reopen it.');
      return;
    }
    final user = ref.read(currentUserProvider);
    final parishId = user?.parishId;
    if (user == null || parishId == null) return;
    final operationUserId = user.id;
    final operationParishId = parishId;
    setState(() {
      _isSaving = true;
      _submissionState = EntrySubmissionState.submitting;
      _saveError = null;
    });
    try {
      final result = await ref.read(entrySubmissionServiceProvider).retryPending(
            userId: operationUserId,
            parishId: operationParishId,
            isCurrentSession: _isFormSessionCurrent,
          );
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }
      await _applySubmissionResult(
        result,
        userId: operationUserId,
        parishId: operationParishId,
      );
    } catch (_) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() {
          _submissionState = EntrySubmissionState.outcomeUnknown;
          _saveError =
              'We couldn\'t confirm the original request. Its saved key and payload are retained for a later manual retry.';
        });
      }
    } finally {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _isSaving = false);
      }
    }
  }

  Future<void> _applySubmissionResult(
    EntrySubmissionResult result, {
    required String userId,
    required String parishId,
  }) async {
    if (!_isOperationIdentityCurrent(userId, parishId)) return;
    ref.invalidate(pendingEntrySubmissionProvider);
    switch (result.outcome) {
      case EntrySubmissionOutcome.success:
        if (result.recoveryRecordRetained) {
          setState(() {
            _submissionState = EntrySubmissionState.confirmedSuccess;
            _saveError =
                'The entry was saved, but secure recovery data could not be cleared. Retry confirmation before creating another entry.';
          });
          _invalidateEntryLists();
          return;
        }
        _completeEntrySave(userId, parishId);
        return;
      case EntrySubmissionOutcome.confirmedRejection:
        if (result.retryAfterAuthentication) {
          setState(() {
            _submissionState = EntrySubmissionState.pendingRecoveryAvailable;
            _saveError =
                'The server rejected this attempt before creating an entry. The original request is retained for a manual same-account retry.';
          });
        } else if (result.recoveryRecordRetained) {
          setState(() {
            _submissionState = EntrySubmissionState.confirmedRejection;
            _saveError =
                'The entry was not saved, but its secure recovery record could not be cleared. Clear that record before creating another entry.';
          });
        } else {
          setState(() {
            _submissionState = EntrySubmissionState.confirmedRejection;
            _saveError = 'The entry was not saved. Please review the error and try again.';
          });
        }
        return;
      case EntrySubmissionOutcome.outcomeUnknown:
        setState(() {
          _submissionState = EntrySubmissionState.pendingRecoveryAvailable;
          _saveError =
              'We couldn\'t confirm whether this entry was saved. Please check the pending submission before creating another entry.';
        });
        return;
      case EntrySubmissionOutcome.conflict:
        setState(() {
          _submissionState = EntrySubmissionState.conflict;
          _saveError =
              'This submission could not be safely replayed because its request data differs from the original submission.';
        });
        return;
      case EntrySubmissionOutcome.expired:
        setState(() {
          _submissionState = EntrySubmissionState.pendingExpired;
          _saveError =
              'This pending submission has expired. Review the register before creating another entry.';
        });
        return;
      case EntrySubmissionOutcome.storageUnavailable:
        setState(() {
          _submissionState = result.recoveryRecordRetained
              ? EntrySubmissionState.pendingRecoveryAvailable
              : EntrySubmissionState.draft;
          _saveError = result.recoveryRecordRetained
              ? 'Secure storage could not update the recovery record. The request remains blocked until its state can be safely checked.'
              : 'Secure storage could not save recovery information. The entry was not sent.';
        });
        return;
      case EntrySubmissionOutcome.keyGenerationUnavailable:
        setState(() {
          _submissionState = EntrySubmissionState.draft;
          _saveError =
              'A secure submission key could not be generated. The entry was not sent.';
        });
        return;
      case EntrySubmissionOutcome.sessionChanged:
        setState(() {
          _submissionState = EntrySubmissionState.pendingRecoveryAvailable;
          _saveError =
              'The signed-in account changed before the request was sent. Reopen this form under the original account to recover it.';
        });
        return;
      case EntrySubmissionOutcome.blocked:
        setState(() {
          _submissionState = EntrySubmissionState.pendingRecoveryAvailable;
          _saveError =
              'A previous submission needs resolution before another entry can be created.';
        });
        return;
      case EntrySubmissionOutcome.noPendingSubmission:
        setState(() {
          _submissionState = EntrySubmissionState.draft;
          _saveError = 'No pending submission is available to retry.';
        });
        return;
    }
  }

  void _invalidateEntryLists() {
    ref.invalidate(yearEntriesProvider);
    ref.invalidate(monthEntriesProvider(widget.month));
    ref.invalidate(upcomingEntriesFutureProvider);
    ref.invalidate(dueTodayTomorrowCountProvider);
    ref.invalidate(reminderDatesProvider);
  }

  void _completeEntrySave(String userId, String parishId) {
    if (!_isOperationIdentityCurrent(userId, parishId)) return;
    _invalidateEntryLists();
    if (mounted) {
      Navigator.of(context).pop();
      AppToast.show(
        context,
        _isEditing ? 'Entry updated.' : 'Entry saved.',
        type: ToastType.success,
      );
    }
  }

  Future<void> _clearRejectedPending() async {
    if (!_isFormSessionCurrent()) return;
    final user = ref.read(currentUserProvider);
    final parishId = user?.parishId;
    if (user == null || parishId == null) return;
    final operationUserId = user.id;
    final operationParishId = parishId;
    try {
      await ref.read(entrySubmissionServiceProvider).abandonPending(
            userId: operationUserId,
            parishId: operationParishId,
          );
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }
      ref.invalidate(pendingEntrySubmissionProvider);
      setState(() {
        _submissionState = EntrySubmissionState.draft;
        _saveError = null;
      });
    } on ExpiredEntryAcknowledgementRequired {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        ref.invalidate(pendingEntrySubmissionProvider);
        setState(() => _saveError =
            'This request has expired. Review the register and acknowledge its unknown outcome before continuing.');
      }
    } catch (_) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _saveError =
            'Secure recovery data could not be cleared. No new entry will be sent.');
      }
    }
  }

  Future<void> _abandonPendingSubmission() async {
    if (!_isFormSessionCurrent()) return;
    final startedBy = ref.read(currentUserProvider);
    final operationUserId = startedBy?.id;
    final operationParishId = startedBy?.parishId;
    if (operationUserId == null || operationParishId == null) return;
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Abandon pending submission?'),
            content: const Text(
              'The server may already have created this entry. Abandoning removes only the saved retry information and does not undo a server-side entry. Review the register before continuing.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Keep pending'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Abandon'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed ||
        !_isOperationIdentityCurrent(operationUserId, operationParishId)) {
      return;
    }
    try {
      await ref.read(entrySubmissionServiceProvider).abandonPending(
            userId: operationUserId,
            parishId: operationParishId,
          );
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }
      ref.invalidate(pendingEntrySubmissionProvider);
      setState(() {
        _submissionState = EntrySubmissionState.explicitlyAbandoned;
        _saveError = null;
      });
    } on ExpiredEntryAcknowledgementRequired {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        // Refresh status in case the service safely converted a record that
        // crossed its expiry boundary while the confirmation dialog was open.
        ref.invalidate(pendingEntrySubmissionProvider);
        setState(() => _saveError =
            'This request has expired. Review the register and acknowledge its unknown outcome before continuing.');
      }
    } catch (_) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _saveError =
            'The pending record could not be removed. No new entry will be sent until it is resolved.');
      }
    }
  }

  Future<void> _acknowledgeExpiredNotice() async {
    if (!_isFormSessionCurrent()) return;
    final startedBy = ref.read(currentUserProvider);
    final operationUserId = startedBy?.id;
    final operationParishId = startedBy?.parishId;
    if (operationUserId == null || operationParishId == null) return;

    final confirmed = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Acknowledge expired submission?'),
            content: const Text(
              'The original outcome remains unknown. The saved request and key were removed after seven days, but the server may already have created the entry. Review the register before continuing.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Review first'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('Acknowledge and continue'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed ||
        !_isOperationIdentityCurrent(operationUserId, operationParishId)) {
      return;
    }

    try {
      await ref.read(entrySubmissionServiceProvider).acknowledgeExpiredNotice(
            userId: operationUserId,
            parishId: operationParishId,
          );
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }
      ref.invalidate(pendingEntrySubmissionProvider);
      setState(() {
        _submissionState = EntrySubmissionState.explicitlyAbandoned;
        _saveError = null;
      });
    } catch (_) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _saveError =
            'The expired notice could not be cleared. No new entry will be sent until acknowledgement is saved.');
      }
    }
  }

  void _retryExpiredCleanup() {
    if (!_isFormSessionCurrent()) return;
    ref.invalidate(pendingEntrySubmissionProvider);
  }

  Future<void> _handleDelete() async {
    final user = ref.read(currentUserProvider);
    final parishId = user?.parishId;
    if (user == null || parishId == null || widget.existingEntry == null) {
      return;
    }
    final operationUserId = user.id;
    final operationParishId = parishId;

    final confirmed = await AppDialogs.confirm(
      context,
      title: 'Delete this entry?',
      message: 'This cannot be undone.',
      confirmLabel: 'Delete',
      isDanger: true,
    );
    if (!confirmed ||
        !_isOperationIdentityCurrent(operationUserId, operationParishId)) {
      return;
    }

    setState(() => _isDeleting = true);
    try {
      final repo = ref.read(registerRepositoryProvider);
      await repo.deleteEntry(widget.existingEntry!.id);
      if (!_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        return;
      }

      // Refresh
      ref.invalidate(yearEntriesProvider);
      ref.invalidate(monthEntriesProvider(widget.month));
      ref.invalidate(upcomingEntriesFutureProvider);
      ref.invalidate(dueTodayTomorrowCountProvider);
      ref.invalidate(reminderDatesProvider);

      if (mounted) {
        Navigator.of(context).pop();
        AppToast.show(context, 'Entry deleted.', type: ToastType.success);
      }
    } catch (e) {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        AppToast.show(
          context,
          e is StateError
              ? e.message
              : 'Could not delete entry. Please try again.',
          type: ToastType.warning,
        );
      }
    } finally {
      if (_isOperationIdentityCurrent(operationUserId, operationParishId)) {
        setState(() => _isDeleting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final massTypesAsync = ref.watch(massTypesProvider);
    final currentUser = ref.watch(currentUserProvider);
    final pendingSubmissionAsync = ref.watch(pendingEntrySubmissionProvider);
    final pendingSubmissionStatus = pendingSubmissionAsync.asData?.value;
    final hasUnresolvedLocalSubmission = !_isEditing &&
        const {
          EntrySubmissionState.outcomeUnknown,
          EntrySubmissionState.pendingRecoveryAvailable,
          EntrySubmissionState.pendingExpired,
          EntrySubmissionState.conflict,
          EntrySubmissionState.confirmedSuccess,
        }.contains(_submissionState);
    final hasPendingSubmission = !_isEditing &&
        (hasUnresolvedLocalSubmission ||
            (pendingSubmissionStatus != null &&
                pendingSubmissionStatus.kind != PendingEntryStatusKind.none));
    final catalogue = massTypesAsync.asData?.value;
    final pendingAllowsCreate = _isEditing ||
        (pendingSubmissionAsync.hasValue &&
            pendingSubmissionStatus?.kind == PendingEntryStatusKind.none);
    final canSubmitEntry = catalogue != null &&
        !catalogue.isCached &&
        pendingAllowsCreate &&
        !hasUnresolvedLocalSubmission &&
        _isFormSessionCurrent();
    final isWide =
        MediaQuery.of(context).size.width >= AppConstants.tabletBreakpoint;

    final content = Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Header ──────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 24, 16, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _isEditing
                        ? AppStrings.text(
                            context,
                            'Edit entry',
                            'എൻട്രി തിരുത്തുക',
                          )
                        : AppStrings.text(context, 'New entry', 'പുതിയ എൻട്രി'),
                    style: TextStyle(
                      fontFamily: AppTypography.fontBook,
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  icon: Icon(Icons.close_rounded, color: colors.ink2),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 2, 24, 20),
            child: Text(
              '${AppStrings.month(context, widget.month)}  ·  ${ref.watch(selectedYearProvider)}',
              style: TextStyle(
                fontFamily: AppTypography.fontUI,
                fontSize: 13,
                color: colors.ink2,
              ),
            ),
          ),

          Divider(color: colors.rule, height: 1),

          // ── Fields ─────────────────────────────────────────────
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!_isFormSessionCurrent())
                    _submissionNotice(
                      'The signed-in account changed. Close this form and reopen it before continuing.',
                      colors,
                    ),
                  if (!_isEditing && pendingSubmissionAsync.isLoading)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (!_isEditing && pendingSubmissionAsync.hasError)
                    _submissionNotice(
                      'Secure pending-submission storage could not be read. No new entry will be sent until it can be checked.',
                      colors,
                    ),
                  if (hasPendingSubmission)
                    _pendingSubmissionPanel(pendingSubmissionStatus!, colors),
                  AbsorbPointer(
                    absorbing: hasPendingSubmission,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                  if (_saveError != null) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: colors.pendingBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.pending),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.error_outline, color: colors.pending),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _saveError!,
                              style: TextStyle(color: colors.pending),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Dismiss error',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => _saveError = null),
                            icon: Icon(Icons.close, color: colors.pending),
                          ),
                        ],
                      ),
                    ),
                  ],
                  // Date
                  _FieldLabel(
                    label: AppStrings.text(context, 'Date *', 'തീയതി *'),
                    colors: colors,
                  ),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _dateCtrl,
                    readOnly: true,
                    onTap: _pickDate,
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 16,
                      color: colors.ink,
                    ),
                    decoration: InputDecoration(
                      suffixIcon: Icon(
                        Icons.calendar_today_outlined,
                        color: colors.ink2,
                        size: 20,
                      ),
                      hintText: 'Tap to pick date',
                    ),
                    validator: (val) {
                      if (_pickedDate == null) return 'Please select a date.';
                      return null;
                    },
                  ),
                  const SizedBox(height: 20),

                  // Mass Type
                  _FieldLabel(
                    label: AppStrings.text(
                      context,
                      widget.existingEntry != null &&
                              widget.existingEntry!.massTypeId == null
                          ? 'Mass type (optional)'
                          : 'Mass type *',
                      widget.existingEntry != null &&
                              widget.existingEntry!.massTypeId == null
                          ? 'കുർബാന തരം (നിർബന്ധമില്ല)'
                          : 'കുർബാന തരം *',
                    ),
                    colors: colors,
                  ),
                  const SizedBox(height: 6),
                  massTypesAsync.when(
                    data: (catalogue) => _buildTypeRadios(
                      catalogue,
                      colors,
                      canManage: currentUser?.isAdmin == true &&
                          currentUser?.parishId != null,
                    ),
                    loading: () => const Padding(
                      padding: EdgeInsets.symmetric(vertical: 14),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    error: (_, __) => TextButton.icon(
                      onPressed: () => refreshCurrentMassTypesProviders(ref),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load Mass types. Tap to retry.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  _FieldLabel(
                    label: AppStrings.text(
                      context,
                      'Mass Offered By',
                      'കുർബാന അർപ്പിക്കുന്നത്',
                    ),
                    colors: colors,
                  ),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _offeredByCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      hintText: 'Person’s name',
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Remark
                  _FieldLabel(
                    label: AppStrings.text(context, 'Remark', 'വിവരം'),
                    colors: colors,
                  ),
                  const SizedBox(height: 6),
                  TextFormField(
                    controller: _remarkCtrl,
                    maxLength: AppConstants.maxRemarkLength,
                    maxLines: 3,
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 16,
                      color: colors.ink,
                    ),
                    decoration: InputDecoration(
                      hintText: AppStrings.text(
                        context,
                        'Optional note or intention',
                        'കുറിപ്പ് (ഐച്ഛികം)',
                      ),
                      counterText: '',
                    ),
                    validator: (val) {
                      if ((val?.trim().length ?? 0) >
                          AppConstants.maxRemarkLength) {
                        return 'Must be 500 characters or less.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 20),

                  // Amount
                  if (!widget.cholliyathMode) ...[
                    _FieldLabel(
                      label: AppStrings.text(
                        context,
                        'Amount received (₹)',
                        'ലഭിച്ച തുക (₹)',
                      ),
                      colors: colors,
                    ),
                    const SizedBox(height: 6),
                    TextFormField(
                      controller: _amountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp(r'^\d*\.?\d{0,2}'),
                        ),
                      ],
                      style: TextStyle(
                        fontFamily: AppTypography.fontBook,
                        fontSize: 18,
                        color: colors.ink,
                      ),
                      decoration: const InputDecoration(
                        prefixText: '₹  ',
                        hintText: '0',
                      ),
                      validator: (val) {
                        final parsed =
                            double.tryParse(val?.trim() ?? '0') ?? -1;
                        if (parsed < 0) return 'Enter a valid amount.';
                        if (parsed > AppConstants.maxAmount) {
                          return 'Amount must be ≤ ₹1,00,00,000.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 20),
                  ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          Divider(color: colors.rule, height: 1),

          // ── Actions ─────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
            child: Row(
              children: [
                // Delete (edit mode only)
                if (_isEditing) ...[
                  Tooltip(
                    message: 'Delete entry',
                    child: OutlinedButton.icon(
                      icon: _isDeleting
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: colors.danger,
                              ),
                            )
                          : Icon(
                              Icons.delete_outline_rounded,
                              color: colors.danger,
                            ),
                      label: Text(
                        'Delete',
                        style: TextStyle(color: colors.danger),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                          color: colors.danger.withValues(alpha: 0.4),
                        ),
                        minimumSize: const Size(0, 48),
                      ),
                      onPressed: _isDeleting || _isSaving
                          ? null
                          : _handleDelete,
                    ),
                  ),
                  const Spacer(),
                ] else
                  const Spacer(),

                // Cancel
                TextButton(
                  onPressed: _isSaving || _isDeleting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 12),

                // Save / Update
                ElevatedButton(
                  onPressed: _isSaving || _isDeleting || !canSubmitEntry
                      ? null
                      : _handleSave,
                  child: _isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(_isEditing ? 'Update entry' : 'Save entry'),
                ),
              ],
            ),
          ),

          // SafeArea bottom padding (phones)
          if (!isWide)
            SizedBox(height: MediaQuery.of(context).viewInsets.bottom),
        ],
      ),
    );

    // Phone: bottom sheet rounded card
    if (!isWide) {
      return Container(
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.92,
          minChildSize: 0.5,
          maxChildSize: 0.97,
          builder: (_, scrollController) => content,
        ),
      );
    }

    // Tablet / desktop: plain content inside Dialog
    return content;
  }

  Widget _buildTypeRadios(
    MassTypeCatalogue catalogue,
    RegisterColors colors, {
    required bool canManage,
  }) {
    final types = catalogue.types;
    final noFundTypes = RegisterRepository.cholliyathDefaults
        .skip(RegisterRepository.kadamattaDefaults.length)
        .toSet();
    final defaults = widget.cholliyathMode
        ? RegisterRepository.cholliyathDefaults
              .skip(RegisterRepository.kadamattaDefaults.length)
              .toList()
        : RegisterRepository.kadamattaDefaults;
    final visibleTypes = types
        .where(
          (type) =>
              defaults.contains(type.name) ||
              (!widget.cholliyathMode && !noFundTypes.contains(type.name)),
        )
        .toList();
    final defaultOrder = {
      for (var index = 0; index < defaults.length; index++)
        defaults[index]: index,
    };
    final options = visibleTypes
      ..sort((a, b) {
        final aOrder = defaultOrder[a.name];
        final bOrder = defaultOrder[b.name];
        if (aOrder != null && bOrder != null) return aOrder.compareTo(bOrder);
        if (aOrder != null) return -1;
        if (bOrder != null) return 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return Column(
      children: [
        if (widget.existingEntry != null &&
            widget.existingEntry!.massTypeId == null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Historical Mass Type: ${widget.existingEntry!.typeSnapshot ?? 'Not recorded'}. Choose a current type only if you intend to link this entry.',
              textAlign: TextAlign.center,
            ),
          ),
        if (catalogue.isCached)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'Offline catalogue · read only. Reconnect to select a Mass Type for an entry.',
              textAlign: TextAlign.center,
            ),
          ),
        Material(
          color: Colors.transparent,
          child: RadioGroup<String>(
            groupValue: _selectedMassTypeId,
            onChanged: (value) {
              if (catalogue.isCached) return;
              setState(() {
                _selectedMassTypeId = value;
                _massTypeChanged =
                    value != widget.existingEntry?.massTypeId;
                String? selectedName;
                for (final type in catalogue.types) {
                  if (type.id == value) {
                    selectedName = type.name;
                    break;
                  }
                }
                if (widget.cholliyathMode &&
                    _isCholliyathNoFundType(selectedName)) {
                  _amountCtrl.text = '0';
                }
              });
            },
            child: Column(
              children: options
                  .map(
                    (type) => RadioListTile<String>(
                      contentPadding: EdgeInsets.zero,
                      dense: false,
                      enabled: !catalogue.isCached,
                      title: Text(
                        AppStrings.massType(context, type.name),
                        style: TextStyle(color: colors.ink),
                      ),
                      value: type.id,
                    ),
                  )
                  .toList(),
            ),
          ),
        ),
        if (!widget.cholliyathMode && canManage && !catalogue.isCached)
          TextButton.icon(
            onPressed: _isAddingType ? null : _handleAddNewType,
            icon: const Icon(Icons.add),
            label: const Text('Add Mass Type'),
          ),
      ],
    );
  }

  String _massTypeErrorMessage(Object error) {
    if (error is ApiException) {
      switch (error.code) {
        case 'MASS_TYPE_DUPLICATE':
          return 'A Mass Type with that name already exists in this parish.';
        case 'FORBIDDEN':
        case 'UNAUTHORIZED':
          return 'Only parish administrators can manage Mass Types.';
        case 'NETWORK_ERROR':
        case 'TIMEOUT':
          return 'The outcome could not be confirmed. Refresh Mass Types before retrying.';
        default:
          if (error.statusCode != null && error.statusCode! >= 500) {
            return 'The outcome could not be confirmed. Refresh Mass Types before retrying.';
          }
      }
    }
    return 'Could not add Mass Type. Please try again.';
  }

  bool _isCholliyathNoFundType(String? type) => RegisterRepository
      .cholliyathDefaults
      .skip(RegisterRepository.kadamattaDefaults.length)
      .contains(type);
}

/// Small uppercase field label matching the register-book style.
class _FieldLabel extends StatelessWidget {
  final String label;
  final RegisterColors colors;

  const _FieldLabel({required this.label, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontFamily: AppTypography.fontUI,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: colors.ink2,
      ),
    );
  }
}
