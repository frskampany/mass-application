// lib/features/register/presentation/register_providers.dart
//
// Riverpod providers for the register feature.
// No Supabase / no parish scoping — user-scoped via JWT.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/services/api_client.dart';
import '../../../core/notifications/local_mass_reminder_service.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/register_repository.dart';
import '../data/entry_submission_service.dart';
import '../domain/mass_entry.dart';
import '../domain/mass_type.dart';
import '../domain/year_summary.dart';

// ── Repository ───────────────────────────────────────────────────────────────

final registerRepositoryProvider = Provider<RegisterRepository>((ref) {
  return RegisterRepository(
    apiClient: ref.watch(apiClientProvider),
    prefs: ref.watch(sharedPreferencesProvider),
  );
});

final entrySubmissionServiceProvider = Provider<EntrySubmissionService>((ref) {
  return EntrySubmissionService(
    repository: ref.watch(registerRepositoryProvider),
    storage: const FlutterSecureStorage(
      aOptions: AndroidOptions(encryptedSharedPreferences: true),
    ),
  );
});

/// Reads only the authenticated user's secure pending record. Loading never
/// submits or retries the stored request.
final pendingEntrySubmissionProvider = FutureProvider<PendingEntryStatus>((ref) async {
  final user = ref.watch(currentUserProvider);
  final parishId = user?.parishId;
  if (user == null || parishId == null) return PendingEntryStatus.none;
  return ref.watch(entrySubmissionServiceProvider).loadPending(
        userId: user.id,
        parishId: parishId,
      );
});

// ── Year selection ───────────────────────────────────────────────────────────

final selectedYearProvider = StateProvider<String>(
  (ref) => DateTime.now().year.toString(),
);

// ── Years (derived from stats endpoint) ──────────────────────────────────────

final yearsProvider = FutureProvider<List<String>>((ref) async {
  // Require the user to be logged in before fetching.
  final user = ref.watch(currentUserProvider);
  if (user == null) return [DateTime.now().year.toString()];
  return ref.watch(registerRepositoryProvider).getYears();
});

// ── Year entries ─────────────────────────────────────────────────────────────

final yearEntriesProvider = FutureProvider<List<MassEntry>>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return [];
  final year = ref.watch(selectedYearProvider);
  return ref.watch(registerRepositoryProvider).getEntriesForYear(year);
});

// ── Year summary (computed from entries) ─────────────────────────────────────

final yearSummaryProvider = Provider<YearSummary>((ref) {
  final year    = ref.watch(selectedYearProvider);
  final entries = ref.watch(yearEntriesProvider);
  return entries.when(
    data:    (value) => YearSummary.fromEntries(year, value),
    loading: ()      => YearSummary.empty(year),
    error:   (_, __) => YearSummary.empty(year),
  );
});

// ── Month entries ────────────────────────────────────────────────────────────

final monthEntriesProvider =
    FutureProvider.family<List<MassEntry>, String>((ref, month) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return [];
  final year = ref.watch(selectedYearProvider);
  return ref.watch(registerRepositoryProvider).getEntriesForMonth(year, month);
});

// ── Parish Mass Type catalogue ────────────────────────────────────────────────

final parishMassTypesProvider =
    FutureProvider.family<MassTypeCatalogue, String>((ref, parishId) async {
  final user = ref.watch(currentUserProvider);
  if (user == null || user.parishId != parishId) {
    throw const ApiException(
      code: 'PARISH_MEMBERSHIP_REQUIRED',
      message: 'A current parish membership is required to load Mass Types.',
    );
  }
  return ref.watch(registerRepositoryProvider).getMassTypes(parishId);
});

/// Current user's parish catalogue. UI consumers must not pick a parish ID.
final massTypesProvider = FutureProvider<MassTypeCatalogue>((ref) async {
  final user = ref.watch(currentUserProvider);
  final parishId = user?.parishId;
  if (user == null || parishId == null) {
    throw const ApiException(
      code: 'PARISH_MEMBERSHIP_REQUIRED',
      message: 'A parish membership is required to load Mass Types.',
    );
  }
  return ref.watch(parishMassTypesProvider(parishId).future);
});

void invalidateMassTypesProviders(WidgetRef ref, String parishId) {
  ref.invalidate(parishMassTypesProvider(parishId));
  if (ref.read(currentUserProvider)?.parishId == parishId) {
    ref.invalidate(massTypesProvider);
  }
}

/// Invalidates the confirmed mutation's parish catalogue even if its initiating
/// widget has been disposed. The unkeyed current-user provider is refreshed
/// only when the active session still belongs to that same parish.
void invalidateMassTypesInContainer(
  ProviderContainer container,
  String parishId,
) {
  container.invalidate(parishMassTypesProvider(parishId));
  if (container.read(currentUserProvider)?.parishId == parishId) {
    container.invalidate(massTypesProvider);
  }
}

void refreshCurrentMassTypesProviders(WidgetRef ref) {
  final parishId = ref.read(currentUserProvider)?.parishId;
  if (parishId != null) ref.invalidate(parishMassTypesProvider(parishId));
  ref.invalidate(massTypesProvider);
}

// ── Due today/tomorrow count ──────────────────────────────────────────────────

final dueTodayTomorrowCountProvider = FutureProvider<int>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return 0;
  return ref.watch(registerRepositoryProvider).getUpcomingDueCount();
});

// ── Reminder dates ────────────────────────────────────────────────────────────

final reminderDatesProvider = FutureProvider<List<String>>((ref) async {
  if (!LocalMassReminderService.instance.enabled) return [];
  final user = ref.watch(currentUserProvider);
  if (user == null) return [];
  final dates = await ref.watch(registerRepositoryProvider).getPendingReminderDates();
  return dates.map((d) => d.toIso8601String().split('T').first).toList();
});

// ── Upcoming entries (today + tomorrow) ──────────────────────────────────────

final upcomingEntriesFutureProvider = FutureProvider<
    ({List<MassEntry> today, List<MassEntry> tomorrow})>((ref) async {
  final user = ref.watch(currentUserProvider);
  if (user == null) return (today: <MassEntry>[], tomorrow: <MassEntry>[]);

  final allUpcoming =
      await ref.watch(registerRepositoryProvider).getUpcomingEntries();

  final todayStr = _isoDate(DateTime.now());
  final tomorrowStr = _isoDate(DateTime.now().add(const Duration(days: 1)));

  return (
    today:    allUpcoming.where((e) => e.date == todayStr).toList(),
    tomorrow: allUpcoming.where((e) => e.date == tomorrowStr).toList(),
  );
});

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';
