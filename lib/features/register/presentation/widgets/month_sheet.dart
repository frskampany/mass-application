import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/utils/date_utils.dart';
import '../../../../core/widgets/empty_state.dart';
import '../../../../core/widgets/loading_skeleton.dart';
import '../../domain/mass_entry.dart';
import '../../../../core/l10n/app_strings.dart';
import '../register_providers.dart';

/// Bottom sheet / side panel displaying all mass intentions recorded
/// for a chosen month in the selected year.
class MonthSheet extends ConsumerWidget {
  final String month;
  final String year;
  final void Function(MassEntry entry) onEditEntry;
  final VoidCallback onAddEntry;

  const MonthSheet({
    super.key,
    required this.month,
    required this.year,
    required this.onEditEntry,
    required this.onAddEntry,
  });

  static Future<void> show(
    BuildContext context, {
    required String month,
    required String year,
    required void Function(MassEntry entry) onEditEntry,
    required VoidCallback onAddEntry,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => MonthSheet(
        month: month,
        year: year,
        onEditEntry: onEditEntry,
        onAddEntry: onAddEntry,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final entriesAsync = ref.watch(monthEntriesProvider(month));
    final mediaQuery = MediaQuery.of(context);
    final maxHeight = mediaQuery.size.height * 0.88;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: colors.sheet,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(top: BorderSide(color: colors.rule, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag grab handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: colors.rule2.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),

          // Sheet Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$month $year',
                        style: TextStyle(
                          fontFamily: AppTypography.fontBook,
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          color: colors.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      entriesAsync.when(
                        data: (entries) {
                          if (entries.isEmpty) {
                            return Text(
                              'No entries yet',
                              style: TextStyle(
                                fontFamily: AppTypography.fontUI,
                                fontSize: 13,
                                color: colors.ink2,
                              ),
                            );
                          }
                          final pending = entries
                              .where((e) => !e.celebrated)
                              .length;
                          final total = entries.fold<double>(
                            0.0,
                            (sum, e) => sum + e.amount,
                          );
                          return Text(
                            '${entries.length} ${entries.length == 1 ? "entry" : "entries"}'
                            '${pending > 0 ? " · $pending pending" : ""}'
                            ' · ${CurrencyFormatter.format(total)}',
                            style: TextStyle(
                              fontFamily: AppTypography.fontUI,
                              fontSize: 13,
                              color: colors.ink2,
                            ),
                          );
                        },
                        loading: () => Text(
                          'Loading entries...',
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontSize: 13,
                            color: colors.ink2,
                          ),
                        ),
                        error: (_, __) => const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded, color: colors.ink2),
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Close',
                ),
              ],
            ),
          ),

          Divider(color: colors.rule, height: 16),

          // Entries List
          Expanded(
            child: entriesAsync.when(
              data: (entries) {
                if (entries.isEmpty) {
                  return EmptyStateWidget(
                    message: 'Nothing recorded for $month $year.',
                    icon: Icons.menu_book_outlined,
                  );
                }

                return ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: entries.length,
                  separatorBuilder: (_, __) =>
                      Divider(color: colors.rule, height: 1, indent: 64),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    return _EntryRow(
                      entry: entry,
                      onTap: () {
                        Navigator.of(context).pop();
                        onEditEntry(entry);
                      },
                    );
                  },
                );
              },
              loading: () => const LoadingSkeleton(count: 5, itemHeight: 64),
              error: (err, _) => ErrorStateWidget(
                message: 'Could not load entries.',
                onRetry: () => ref.invalidate(monthEntriesProvider(month)),
              ),
            ),
          ),

          // Sheet Footer with Add Entry Button
          Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              12,
              20,
              16 + mediaQuery.padding.bottom,
            ),
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 50),
              ),
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add entry'),
              onPressed: () {
                Navigator.of(context).pop();
                onAddEntry();
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Single mass entry row in the month register sheet
class _EntryRow extends StatelessWidget {
  final MassEntry entry;
  final VoidCallback onTap;

  const _EntryRow({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors =
        Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final dayNumber = AppDateUtils.getDayNumber(entry.date);
    final weekday = AppDateUtils.getWeekdayShort(entry.date);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Left margin: Day number and weekday
            SizedBox(
              width: 44,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    dayNumber,
                    style: TextStyle(
                      fontFamily: AppTypography.fontBook,
                      fontWeight: FontWeight.w700,
                      fontSize: 18,
                      color: colors.ink,
                      height: 1.1,
                      fontFeatures: const [
                        FontFeature.liningFigures(),
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                  Text(
                    weekday,
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: colors.ink2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),

            // Main: Mass Type and Remark
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    entry.type.isNotEmpty
                        ? AppStrings.massType(context, entry.type)
                        : AppStrings.text(context, 'Mass', 'കുർബാന'),
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontWeight: FontWeight.w600,
                      fontSize: 15,
                      color: colors.ink,
                    ),
                  ),
                  if (entry.offeredBy.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Offered by: ${entry.offeredBy}',
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontSize: 13,
                        color: colors.ink2,
                      ),
                    ),
                  ],
                  if (entry.celebrated && entry.celebratedOn != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Celebrated on: ${AppDateUtils.formatDisplayDate(AppDateUtils.toLocalDateString(entry.celebratedOn!))}',
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontSize: 12,
                        color: colors.celebrated,
                      ),
                    ),
                  ],
                  if (entry.remark.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      entry.remark,
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontSize: 13,
                        color: colors.ink2,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),

            // Side: Amount and Celebrated/Pending chip
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  CurrencyFormatter.format(entry.amount),
                  style: TextStyle(
                    fontFamily: AppTypography.fontBook,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                    fontFeatures: const [
                      FontFeature.liningFigures(),
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: entry.celebrated
                        ? colors.celebratedBg
                        : colors.pendingBg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    entry.celebrated ? 'Celebrated' : 'Pending',
                    style: TextStyle(
                      fontFamily: AppTypography.fontUI,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: entry.celebrated
                          ? colors.celebrated
                          : colors.pending,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
