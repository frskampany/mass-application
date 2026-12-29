import 'package:flutter/material.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../domain/year_summary.dart';

/// Summary ledger card showing Received, Celebrated, Pending, and Total Amount
class LedgerCard extends StatelessWidget {
  final YearSummary summary;

  const LedgerCard({super.key, required this.summary});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    // Three equal statistics columns with the total amount below.
    return Container(
      decoration: BoxDecoration(
        color: colors.sheet,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.rule, width: 1),
      ),
      child: Column(
        children: [
          IntrinsicHeight(
            child: Row(
              children: [
                Expanded(
                  child: _LedgerFigure(
                    label: 'Received',
                    value: '${summary.received}',
                  ),
                ),
                VerticalDivider(color: colors.rule, width: 1),
                Expanded(
                  child: _LedgerFigure(
                    label: 'Celebrated',
                    value: '${summary.celebrated}',
                  ),
                ),
                VerticalDivider(color: colors.rule, width: 1),
                Expanded(
                  child: _LedgerFigure(
                    label: 'Pending',
                    value: '${summary.pending}',
                  ),
                ),
              ],
            ),
          ),
          Divider(color: colors.rule, height: 1),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: colors.sheet2,
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(9)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Total amount',
                  style: TextStyle(
                    fontFamily: AppTypography.fontUI,
                    fontSize: 14,
                    color: colors.ink2,
                  ),
                ),
                Text(
                  CurrencyFormatter.format(summary.totalAmount),
                  style: TextStyle(
                    fontFamily: AppTypography.fontBook,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    color: colors.ink,
                    fontFeatures: const [
                      FontFeature.liningFigures(),
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LedgerFigure extends StatelessWidget {
  final String label;
  final String value;

  const _LedgerFigure({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontFamily: AppTypography.fontUI,
              fontSize: 13,
              color: colors.ink2,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontFamily: AppTypography.fontBook,
                fontSize: 28,
                fontWeight: FontWeight.w600,
                color: colors.ink,
                fontFeatures: const [
                  FontFeature.liningFigures(),
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
