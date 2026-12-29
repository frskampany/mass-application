import '../../../core/constants/app_constants.dart';
import 'mass_entry.dart';
import 'month_stats.dart';

/// Aggregated yearly ledger statistics matching the PWA dashboard ledger.
class YearSummary {
  final String year;
  final int received;
  final int celebrated;
  final int pending;
  final double totalAmount;
  final Map<String, MonthStats> months;

  const YearSummary({
    required this.year,
    this.received = 0,
    this.celebrated = 0,
    this.pending = 0,
    this.totalAmount = 0.0,
    required this.months,
  });

  /// Factory computing stats from a list of entries for a year
  factory YearSummary.fromEntries(String year, List<MassEntry> entries) {
    int received = 0;
    int celebrated = 0;
    double totalAmount = 0.0;

    // Initialize map with all 12 calendar months
    final Map<String, MonthStats> monthMap = {
      for (final m in AppConstants.months) m: MonthStats(month: m),
    };

    for (final entry in entries) {
      received++;
      if (entry.celebrated) {
        celebrated++;
      }
      totalAmount += entry.amount;

      final current = monthMap[entry.month] ?? MonthStats(month: entry.month);
      monthMap[entry.month] = MonthStats(
        month: entry.month,
        count: current.count + 1,
        celebrated: current.celebrated + (entry.celebrated ? 1 : 0),
        pending: current.pending + (entry.celebrated ? 0 : 1),
        amount: current.amount + entry.amount,
      );
    }

    return YearSummary(
      year: year,
      received: received,
      celebrated: celebrated,
      pending: received - celebrated,
      totalAmount: totalAmount,
      months: monthMap,
    );
  }

  static YearSummary empty(String year) {
    return YearSummary(
      year: year,
      received: 0,
      celebrated: 0,
      pending: 0,
      totalAmount: 0.0,
      months: {
        for (final m in AppConstants.months) m: MonthStats(month: m),
      },
    );
  }
}
