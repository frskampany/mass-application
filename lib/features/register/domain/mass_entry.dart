import '../../../core/constants/app_constants.dart';
import 'mass_type.dart';

/// Mass intention row from the parish-scoped `mass_entries` table.
class MassEntry {
  final String id;
  final String year;
  final String month;
  final String date;
  /// Compatibility display value for existing UI consumers.
  final String type;
  /// Exact nullable historical snapshot returned by the backend.
  final String? typeSnapshot;
  final String? massTypeId;
  final String offeredBy;
  final String remark;
  final double amount;
  final bool celebrated;
  final DateTime? celebratedOn;
  final DateTime? createdAt;

  const MassEntry({
    required this.id,
    required this.year,
    required this.month,
    required this.date,
    required String? type,
    this.massTypeId,
    this.offeredBy = '',
    this.remark = '',
    this.amount = 0.0,
    this.celebrated = false,
    this.celebratedOn,
    this.createdAt,
  }) : typeSnapshot = type,
       type = type ?? '';

  MassEntry copyWith({
    String? id,
    String? year,
    String? month,
    String? date,
    String? type,
    bool clearType = false,
    String? massTypeId,
    bool clearMassTypeId = false,
    String? offeredBy,
    String? remark,
    double? amount,
    bool? celebrated,
    DateTime? celebratedOn,
    bool clearCelebratedOn = false,
    DateTime? createdAt,
  }) => MassEntry(
    id: id ?? this.id,
    year: year ?? this.year,
    month: month ?? this.month,
    date: date ?? this.date,
    type: clearType ? null : type ?? typeSnapshot,
    massTypeId: clearMassTypeId ? null : massTypeId ?? this.massTypeId,
    offeredBy: offeredBy ?? this.offeredBy,
    remark: remark ?? this.remark,
    amount: amount ?? this.amount,
    celebrated: celebrated ?? this.celebrated,
    celebratedOn: clearCelebratedOn ? null : celebratedOn ?? this.celebratedOn,
    createdAt: createdAt ?? this.createdAt,
  );

  Map<String, dynamic> toCreateMap() => {
    'register_year': year,
    'register_month': month,
    'mass_date': date,
    'mass_type': typeSnapshot,
    'mass_type_id': massTypeId,
    'offered_by': offeredBy.trim(),
    'remark': remark.trim(),
    'amount': amount,
    'celebrated': celebrated,
    'celebrated_on': celebratedOn == null
        ? null
        : '${celebratedOn!.year.toString().padLeft(4, '0')}-${celebratedOn!.month.toString().padLeft(2, '0')}-${celebratedOn!.day.toString().padLeft(2, '0')}',
  };

  Map<String, dynamic> toUpdateMap() => toCreateMap();

  factory MassEntry.fromMap(String id, Map<String, dynamic> map) {
    final rawCreatedAt = map['created_at'] ?? map['createdAt'];
    final rawCelebratedOn = map['celebrated_on'] ?? map['celebratedOn'];
    final rawAmount = map['amount'];
    final rawType = map.containsKey('type') ? map['type'] : map['mass_type'];
    final rawMassTypeId = map.containsKey('massTypeId')
        ? map['massTypeId']
        : map['mass_type_id'];
    if (rawType != null && rawType is! String) {
      throw const FormatException('Entry has an invalid historical Mass Type snapshot.');
    }
    if (rawMassTypeId != null &&
        (rawMassTypeId is! String || !MassType.isValidUuid(rawMassTypeId))) {
      throw const FormatException('Entry has an invalid Mass Type ID.');
    }
    return MassEntry(
      id: id,
      year: (map['register_year'] ?? map['year'] ?? '').toString().trim(),
      month: (map['register_month'] ?? map['month'] ?? '').toString().trim(),
      date: (map['mass_date'] ?? map['date'] ?? '').toString().trim(),
      type: rawType as String?,
      massTypeId: rawMassTypeId as String?,
      offeredBy: (map['offered_by'] ?? map['offeredBy'] ?? '').toString().trim(),
      remark: (map['remark'] ?? '').toString().trim(),
      amount: rawAmount is num
          ? rawAmount.toDouble()
          : double.tryParse('$rawAmount') ?? 0,
      celebrated: map['celebrated'] == true,
      celebratedOn: rawCelebratedOn == null
          ? null
          : DateTime.tryParse(rawCelebratedOn.toString()),
      createdAt: rawCreatedAt is DateTime
          ? rawCreatedAt
          : rawCreatedAt is String
          ? DateTime.tryParse(rawCreatedAt)
          : null,
    );
  }

  String? validate({
    bool requireMassType = true,
    bool validateTypeSnapshot = true,
  }) {
    if (!RegExp(r'^[0-9]{4}$').hasMatch(year)) {
      return 'Year must be a 4-digit number (e.g. 2026).';
    }
    if (!AppConstants.months.contains(month)) {
      return 'Month must be a valid English month name.';
    }
    if (!RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$').hasMatch(date)) {
      return 'Date must be formatted as YYYY-MM-DD.';
    }
    if (massTypeId != null && !MassType.isValidUuid(massTypeId!)) {
      return 'The selected Mass Type is invalid.';
    }
    if (requireMassType && massTypeId == null) {
      return 'Please choose a Mass Type.';
    }
    if (validateTypeSnapshot &&
        (typeSnapshot?.trim().length ?? 0) > 100) {
      return 'Mass Type must be 100 characters or less.';
    }
    if (remark.trim().length > AppConstants.maxRemarkLength) {
      return 'Remark must be 500 characters or less.';
    }
    if (amount < 0 || amount > AppConstants.maxAmount) {
      return 'Amount must be between 0 and 10,000,000.';
    }
    return null;
  }
}
