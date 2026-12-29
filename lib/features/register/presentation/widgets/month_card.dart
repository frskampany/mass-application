import 'package:flutter/material.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../domain/month_stats.dart';
import 'brass_ribbon.dart';

/// Ruled register-book month card with folio margin, double red rule,
/// and brass ribbon on current month.
class MonthCard extends StatelessWidget {
  final int folioNumber;
  final String month;
  final MonthStats stats;
  final bool isCurrentMonth;
  final VoidCallback onTap;

  const MonthCard({
    super.key,
    required this.folioNumber,
    required this.month,
    required this.stats,
    required this.isCurrentMonth,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            // Folio Margin Double Rule Custom Painter
            Positioned.fill(
              child: CustomPaint(
                painter: _RegisterMarginPainter(
                  marginColor: colors.margin,
                ),
              ),
            ),

            // Folio number in the left margin
            Positioned(
              top: 14,
              left: 0,
              width: 44,
              child: Text(
                '$folioNumber',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontFamily: AppTypography.fontBook,
                  fontWeight: FontWeight.w500,
                  fontSize: 14,
                  color: colors.ink2,
                  fontFeatures: const [
                    FontFeature.liningFigures(),
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),

            // Brass ribbon on top of the margin for current month
            if (isCurrentMonth)
              const Positioned(
                top: 0,
                left: 41,
                child: BrassRibbon(width: 14, height: 26),
              ),

            // Card body (starts after 66px margin)
            Container(
              constraints: const BoxConstraints(minHeight: 68),
              padding: const EdgeInsets.fromLTRB(66, 12, 16, 12),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Row 1: Month Name & Amount
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Text(
                        month,
                        style: TextStyle(
                          fontFamily: AppTypography.fontBook,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: stats.isEmpty ? colors.ink2 : colors.ink,
                        ),
                      ),
                      if (stats.amount > 0)
                        Text(
                          CurrencyFormatter.format(stats.amount),
                          style: TextStyle(
                            fontFamily: AppTypography.fontBook,
                            fontSize: 17,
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
                  const SizedBox(height: 4),

                  // Row 2: Entries Count & Pending Chip
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        stats.isEmpty
                            ? 'No entries'
                            : '${stats.count} ${stats.count == 1 ? "entry" : "entries"}',
                        style: TextStyle(
                          fontFamily: AppTypography.fontUI,
                          fontSize: 13,
                          color: colors.ink2,
                        ),
                      ),
                      if (stats.hasPending)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: colors.pendingBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${stats.pending} pending',
                            style: TextStyle(
                              fontFamily: AppTypography.fontUI,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: colors.pending,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the traditional red double-ruled line of a register book
class _RegisterMarginPainter extends CustomPainter {
  final Color marginColor;

  const _RegisterMarginPainter({required this.marginColor});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = marginColor
      ..strokeWidth = 1.0;

    // First vertical margin line at x=48
    canvas.drawLine(const Offset(48, 0), Offset(48, size.height), paint);
    // Second vertical margin line at x=52
    canvas.drawLine(const Offset(52, 0), Offset(52, size.height), paint);
  }

  @override
  bool shouldRepaint(_RegisterMarginPainter oldDelegate) =>
      oldDelegate.marginColor != marginColor;
}
