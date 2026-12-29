import 'package:flutter/material.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../domain/mass_entry.dart';
import '../../../../core/l10n/app_strings.dart';

/// "Coming up" panel showing masses due Today and Tomorrow with a brass accent border.
class UpcomingPanel extends StatelessWidget {
  final List<MassEntry> todayEntries;
  final List<MassEntry> tomorrowEntries;

  const UpcomingPanel({
    super.key,
    required this.todayEntries,
    required this.tomorrowEntries,
  });

  bool get isEmpty => todayEntries.isEmpty && tomorrowEntries.isEmpty;

  @override
  Widget build(BuildContext context) {
    if (isEmpty) return const SizedBox.shrink();

    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: colors.sheet,
        borderRadius: const BorderRadius.horizontal(
          left: Radius.circular(4),
          right: Radius.circular(10),
        ),
        border: Border.all(color: colors.rule, width: 1),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Left brass accent strip
            Container(
              width: 4,
              decoration: BoxDecoration(
                color: colors.brass,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(3),
                  bottomLeft: Radius.circular(3),
                ),
              ),
            ),
            // Panel Content
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Coming up',
                      style: TextStyle(
                        fontFamily: AppTypography.fontBook,
                        fontWeight: FontWeight.w600,
                        fontSize: 18,
                        color: colors.ink,
                      ),
                    ),
                    const SizedBox(height: 8),

                    if (todayEntries.isNotEmpty) ...[
                      _DueSection(
                        label: 'Today',
                        entries: todayEntries,
                      ),
                    ],

                    if (todayEntries.isNotEmpty && tomorrowEntries.isNotEmpty)
                      Divider(color: colors.rule, height: 16),

                    if (tomorrowEntries.isNotEmpty) ...[
                      _DueSection(
                        label: 'Tomorrow',
                        entries: tomorrowEntries,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DueSection extends StatelessWidget {
  final String label;
  final List<MassEntry> entries;

  const _DueSection({
    required this.label,
    required this.entries,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 76,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              label,
              style: TextStyle(
                fontFamily: AppTypography.fontUI,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: colors.ink2,
              ),
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: entries.map((entry) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.type.isNotEmpty ? AppStrings.massType(context, entry.type) : AppStrings.text(context, 'Mass', 'കുർബാന'),
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                        color: colors.ink,
                      ),
                    ),
                    if (entry.remark.isNotEmpty)
                      Text(
                        entry.remark,
                        style: TextStyle(
                          fontFamily: AppTypography.fontUI,
                          fontSize: 13,
                          color: colors.ink2,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }
}
