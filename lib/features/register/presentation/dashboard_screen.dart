import 'dart:async';
import 'package:go_router/go_router.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_toast.dart';
import '../../../core/notifications/local_mass_reminder_service.dart';
import '../../../core/widgets/responsive_scaffold.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/mass_entry.dart';
import 'register_providers.dart';
import 'widgets/ledger_card.dart';
import 'widgets/month_card.dart';
import 'widgets/month_sheet.dart';
import 'widgets/upcoming_panel.dart';
import 'widgets/entry_form_modal.dart';
import '../../../core/l10n/app_strings.dart';

/// Complete Dashboard ("Register" Tab) Screen matching PWA section 4.4.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _upcomingKey = GlobalKey();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToUpcoming(int dueCount) {
    if (dueCount == 0) {
      AppToast.show(context, 'Nothing due today or tomorrow.');
      return;
    }

    final targetContext = _upcomingKey.currentContext;
    if (targetContext != null) {
      Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    }
  }

  Future<void> _handleAddYear() async {
    final year = await AppDialogs.promptText(
      context,
      title: 'Add a year',
      hint: 'e.g. 2027',
      subtitle: 'Enter a four-digit year.',
      keyboardType: TextInputType.number,
      maxLength: 4,
      validator: (val) {
        if (val == null || !RegExp(r'^\d{4}$').hasMatch(val.trim())) {
          return 'Enter a valid four-digit year.';
        }
        return null;
      },
    );

    if (year == null || year.isEmpty) return;

    try {
      final repo = ref.read(registerRepositoryProvider);
      await repo.addYear(year);
      ref.invalidate(yearsProvider);
      ref.read(selectedYearProvider.notifier).state = year;
      if (mounted) {
        AppToast.show(context, 'Year $year added.', type: ToastType.success);
      }
    } catch (e) {
      if (mounted) {
        AppToast.show(
          context,
          e is ArgumentError ? e.message.toString() : 'Could not add year.',
          type: ToastType.warning,
        );
      }
    }
  }

  void _openEntryForm({String? month, MassEntry? entry}) {
    final targetMonth = month ?? AppConstants.months[DateTime.now().month - 1];
    EntryFormModal.show(context, month: targetMonth, existingEntry: entry);
  }

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final user = ref.watch(currentUserProvider);
    final userProfileAsync = ref.watch(userProfileProvider);
    // Load/seed this parish's default Mass types as soon as its register opens,
    // so a new account sees them immediately in the Kadamatta form.
    final massTypesAsync = ref.watch(massTypesProvider);
    final yearsAsync = ref.watch(yearsProvider);
    final availableYears = yearsAsync.asData?.value;
    final yearEntriesAsync = ref.watch(yearEntriesProvider);
    final selectedYear = ref.watch(selectedYearProvider);
    ref.listen(yearsProvider, (_, next) {
      final years = next.asData?.value;
      if (years != null &&
          years.isNotEmpty &&
          !years.contains(ref.read(selectedYearProvider))) {
        ref.read(selectedYearProvider.notifier).state = years.last;
      }
    });
    final summary = ref.watch(yearSummaryProvider);
    final dueCountAsync = ref.watch(dueTodayTomorrowCountProvider);
    final upcomingEntriesAsync = ref.watch(upcomingEntriesFutureProvider);
    ref.listen(reminderDatesProvider, (_, next) {
      final dates = next.asData?.value;
      if (dates != null) {
        unawaited(LocalMassReminderService.instance.syncPendingDates(dates));
      }
    });

    final dueCount = dueCountAsync.asData?.value ?? 0;
    final profile = userProfileAsync.asData?.value;
    final userName =
        profile?.name ??
        user?.email.split('@').first ??
        'Priest';
    final parishName = profile?.parish ?? '';
    final dioceseName = profile?.diocese ?? '';

    final now = DateTime.now();
    final isCurrentYear = selectedYear == now.year.toString();
    final currentMonthName = AppConstants.months[now.month - 1];

    return ResponsiveScaffold(
      selectedIndex: 0,
      userName: userName,
      parishName: parishName,
      dioceseName: dioceseName,
      dueCount: dueCount,
      onBellPressed: () => _scrollToUpcoming(dueCount),
      onSignOut: () async {
        final confirmed = await AppDialogs.confirm(
          context,
          title: 'Sign out',
          message: 'Are you sure you want to sign out of Mass Register?',
          confirmLabel: 'Sign out',
          isDanger: false,
        );
        if (confirmed) {
          await ref.read(authNotifierProvider.notifier).signOut();
        }
      },
      floatingActionButton: FloatingActionButton(
        tooltip: 'New entry',
        onPressed: () => _openEntryForm(),
        child: const Icon(Icons.add_rounded, size: 28),
      ),
      child: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(yearEntriesProvider);
          ref.invalidate(upcomingEntriesFutureProvider);
          ref.invalidate(dueTodayTomorrowCountProvider);
          ref.invalidate(reminderDatesProvider);
        },
        child: SingleChildScrollView(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1080),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Page heading
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            AppStrings.text(context, 'Register', 'രജിസ്റ്റർ'),
                            style: TextStyle(
                              fontFamily: AppTypography.fontBook,
                              fontSize: 32,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            AppStrings.text(
                              context,
                              'Mass intentions received and celebrated',
                              'ലഭിച്ചതും അർപ്പിച്ചതുമായ കുർബാന നിയോഗങ്ങൾ',
                            ),
                            style: TextStyle(
                              fontFamily: AppTypography.fontUI,
                              fontSize: 14,
                              color: colors.ink2,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.start,
                        children: [
                          // Year Selector Dropdown
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: colors.sheet,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: colors.rule2, width: 1),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value:
                                    availableYears != null &&
                                        availableYears.contains(selectedYear)
                                    ? selectedYear
                                    : availableYears != null &&
                                          availableYears.isNotEmpty
                                    ? availableYears.last
                                    : selectedYear,
                                icon: Icon(
                                  Icons.arrow_drop_down,
                                  color: colors.ink2,
                                ),
                                style: TextStyle(
                                  fontFamily: AppTypography.fontBook,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                                items: yearsAsync.when(
                                  data: (years) => years.map((y) {
                                    return DropdownMenuItem<String>(
                                      value: y,
                                      child: Text(y),
                                    );
                                  }).toList(),
                                  loading: () => [
                                    DropdownMenuItem(
                                      value: selectedYear,
                                      child: Text(selectedYear),
                                    ),
                                  ],
                                  error: (_, __) => [
                                    DropdownMenuItem(
                                      value: selectedYear,
                                      child: Text(selectedYear),
                                    ),
                                  ],
                                ),
                                onChanged: (newYear) {
                                  if (newYear != null) {
                                    ref
                                            .read(selectedYearProvider.notifier)
                                            .state =
                                        newYear;
                                  }
                                },
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),

                          // Add Year Button
                          TextButton.icon(
                            icon: const Icon(Icons.add_rounded, size: 18),
                            label: Text(
                              AppStrings.text(
                                context,
                                'Add year',
                                'വർഷം ചേർക്കുക',
                              ),
                            ),
                            onPressed: _handleAddYear,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // Year summary appears before the primary actions.
                  LedgerCard(summary: summary),
                  if (massTypesAsync.hasError)
                    TextButton.icon(
                      onPressed: () => refreshCurrentMassTypesProviders(ref),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load Mass types. Tap to retry.',
                      ),
                    ),
                  if (yearEntriesAsync.isLoading)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: LinearProgressIndicator(),
                    ),
                  if (yearEntriesAsync.hasError)
                    TextButton.icon(
                      onPressed: () => ref.invalidate(yearEntriesProvider),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load register data. Tap to retry.',
                      ),
                    ),
                  if (yearsAsync.hasError)
                    TextButton.icon(
                      onPressed: () => ref.invalidate(yearsProvider),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load register years. Tap to retry.',
                      ),
                    ),
                  if (dueCountAsync.hasError)
                    TextButton.icon(
                      onPressed: () =>
                          ref.invalidate(dueTodayTomorrowCountProvider),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load reminders. Tap to retry.',
                      ),
                    ),
                  const SizedBox(height: 24),

                  // Main entry actions
                  Row(
                    children: [
                      Expanded(
                        child: _MainActionCard(
                          title: AppStrings.text(
                            context,
                            'Mass Registration',
                            'കടമേറ്റത്',
                          ),
                          subtitle: AppStrings.text(
                            context,
                            'Register Mass',
                            'കുർബാന രജിസ്റ്റർ',
                          ),
                          icon: Icons.edit_note_rounded,
                          onTap: () => _openEntryForm(),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _MainActionCard(
                          title: AppStrings.text(
                            context,
                            'Mass Celebration',
                            'ചൊല്ലിയത്',
                          ),
                          subtitle: AppStrings.text(
                            context,
                            'Celebrated Mass',
                            'അർപ്പിച്ച കുർബാന',
                          ),
                          icon: Icons.fact_check_outlined,
                          onTap: () => context.go('/cholliyath'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Upcoming Mass intentions, directly above the month list.
                  upcomingEntriesAsync.when(
                    data: (data) => UpcomingPanel(
                      key: _upcomingKey,
                      todayEntries: data.today,
                      tomorrowEntries: data.tomorrow,
                    ),
                    loading: () => const SizedBox.shrink(),
                    error: (_, __) => TextButton.icon(
                      onPressed: () =>
                          ref.invalidate(upcomingEntriesFutureProvider),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text(
                        'Could not load upcoming entries. Tap to retry.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  // 12 Months Register Book
                  Text(
                    AppStrings.text(context, 'Months', 'മാസങ്ങൾ'),
                    style: TextStyle(
                      fontFamily: AppTypography.fontBook,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 12),

                  Container(
                    decoration: BoxDecoration(
                      color: colors.sheet,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.rule, width: 1),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: List.generate(12, (index) {
                        final month = AppConstants.months[index];
                        final stats = summary.months[month]!;
                        final isCurrent =
                            isCurrentYear && month == currentMonthName;
                        return Column(
                          children: [
                            MonthCard(
                              folioNumber: index + 1,
                              month: AppStrings.month(context, month),
                              stats: stats,
                              isCurrentMonth: isCurrent,
                              onTap: () => MonthSheet.show(
                                context,
                                month: month,
                                year: selectedYear,
                                onEditEntry: (e) =>
                                    _openEntryForm(month: month, entry: e),
                                onAddEntry: () => _openEntryForm(month: month),
                              ),
                            ),
                            if (index < 11)
                              Divider(color: colors.rule, height: 1),
                          ],
                        );
                      }),
                    ),
                  ),
                  const SizedBox(
                    height: 80,
                  ), // Padding for floating action button
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MainActionCard extends StatelessWidget {
  const _MainActionCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    return Card(
      color: colors.sheet2,
      margin: EdgeInsets.zero,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
          child: Row(
            children: [
              Icon(icon, color: colors.wine, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.wine,
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(color: colors.ink2, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
