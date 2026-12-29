import 'package:intl/intl.dart';
import '../constants/app_constants.dart';

/// Date utility functions enforcing local-date strings (never UTC)
/// as stored by the parish register data model.
class AppDateUtils {
  AppDateUtils._();

  /// Converts a [DateTime] into a local "YYYY-MM-DD" string.
  static String toLocalDateString(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  /// Current local date as "YYYY-MM-DD"
  static String todayLocalString() {
    return toLocalDateString(DateTime.now());
  }

  /// Tomorrow's local date as "YYYY-MM-DD"
  static String tomorrowLocalString() {
    final now = DateTime.now();
    final tomorrow = now.add(const Duration(days: 1));
    return toLocalDateString(tomorrow);
  }

  /// Parses a "YYYY-MM-DD" string into local [DateTime] (without UTC conversion).
  static DateTime? parseLocalDate(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return null;
    final parts = dateStr.split('-');
    if (parts.length != 3) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    final d = int.tryParse(parts[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  /// Calculates min and max date strings for a given year and month.
  static ({String min, String max})? monthBounds(String yearStr, String monthName) {
    final year = int.tryParse(yearStr);
    final monthIndex = AppConstants.months.indexOf(monthName);
    if (year == null || monthIndex < 0) return null;

    final monthNumber = monthIndex + 1;
    final lastDay = DateTime(year, monthNumber + 1, 0).day;
    final padM = monthNumber.toString().padLeft(2, '0');
    final padD = lastDay.toString().padLeft(2, '0');

    return (
      min: '$year-$padM-01',
      max: '$year-$padM-$padD',
    );
  }

  /// Returns the day number (e.g. "24") from "YYYY-MM-DD"
  static String getDayNumber(String? dateStr) {
    final dt = parseLocalDate(dateStr);
    return dt != null ? dt.day.toString() : '–';
  }

  /// Returns the short weekday (e.g. "Sat") from "YYYY-MM-DD"
  static String getWeekdayShort(String? dateStr) {
    final dt = parseLocalDate(dateStr);
    return dt != null ? DateFormat('E', 'en_IN').format(dt) : '';
  }

  /// Formats date for row display (e.g. "24 October 2026")
  static String formatDisplayDate(String? dateStr) {
    final dt = parseLocalDate(dateStr);
    return dt != null ? DateFormat('d MMMM yyyy', 'en_IN').format(dt) : (dateStr ?? '');
  }

  /// Formats date for PDF table (dd-mm-yyyy)
  static String formatForPdf(String? dateStr) {
    if (dateStr == null || dateStr.isEmpty) return '-';
    final parts = dateStr.split('-');
    if (parts.length == 3) {
      return '${parts[2]}-${parts[1]}-${parts[0]}';
    }
    return dateStr;
  }

  /// Formats "dd/MM/yyyy" for PDF timestamp
  static String formatPdfGeneratedDate([DateTime? date]) {
    final dt = date ?? DateTime.now();
    return DateFormat('dd/MM/yyyy', 'en_IN').format(dt);
  }
}
