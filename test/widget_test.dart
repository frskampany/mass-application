import 'package:flutter_test/flutter_test.dart';
import 'package:mass_register/core/utils/currency_formatter.dart';
import 'package:mass_register/core/utils/date_utils.dart';

void main() {
  group('CurrencyFormatter', () {
    test('formats Indian rupees with en_IN numbering for UI', () {
      expect(CurrencyFormatter.format(0), '₹0');
      expect(CurrencyFormatter.format(1500), '₹1,500');
      expect(CurrencyFormatter.format(100000), '₹1,00,000');
      expect(CurrencyFormatter.format(10000000), '₹1,00,00,000');
    });

    test('formats Rs. fallback for PDF compatibility', () {
      expect(CurrencyFormatter.formatPdf(1500), 'Rs. 1,500');
      expect(CurrencyFormatter.formatPdf(100000), 'Rs. 1,00,000');
    });
  });

  group('AppDateUtils', () {
    test('converts and parses local-date strings correctly without UTC skew', () {
      final dt = DateTime(2026, 10, 31);
      final str = AppDateUtils.toLocalDateString(dt);
      expect(str, '2026-10-31');

      final parsed = AppDateUtils.parseLocalDate('2026-10-31');
      expect(parsed?.year, 2026);
      expect(parsed?.month, 10);
      expect(parsed?.day, 31);
    });

    test('calculates correct month bounds', () {
      final bounds = AppDateUtils.monthBounds('2026', 'February');
      expect(bounds?.min, '2026-02-01');
      expect(bounds?.max, '2026-02-28');

      final boundsLeap = AppDateUtils.monthBounds('2028', 'February');
      expect(boundsLeap?.min, '2028-02-01');
      expect(boundsLeap?.max, '2028-02-29');
    });

    test('formats for PDF table', () {
      expect(AppDateUtils.formatForPdf('2026-10-31'), '31-10-2026');
    });
  });
}
