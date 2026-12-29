/// Statistics for a specific month in the register ledger
class MonthStats {
  final String month;
  final int count;
  final int celebrated;
  final int pending;
  final double amount;

  const MonthStats({
    required this.month,
    this.count = 0,
    this.celebrated = 0,
    this.pending = 0,
    this.amount = 0.0,
  });

  bool get isEmpty => count == 0;
  bool get hasPending => pending > 0;

  MonthStats copyWith({
    String? month,
    int? count,
    int? celebrated,
    int? pending,
    double? amount,
  }) {
    return MonthStats(
      month: month ?? this.month,
      count: count ?? this.count,
      celebrated: celebrated ?? this.celebrated,
      pending: pending ?? this.pending,
      amount: amount ?? this.amount,
    );
  }
}
