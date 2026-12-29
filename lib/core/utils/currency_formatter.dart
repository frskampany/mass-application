import 'package:intl/intl.dart';

/// Currency formatter matching the web app's `formatMoney` with `en-IN` numbering.
class CurrencyFormatter {
  CurrencyFormatter._();

  static final NumberFormat _inrFormatter = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '',
    decimalDigits: 0,
  );

  static final NumberFormat _inrDecimalFormatter = NumberFormat.currency(
    locale: 'en_IN',
    symbol: '',
    decimalDigits: 2,
  );

  /// Format money for the UI using ₹ (Indian Rupee symbol).
  /// E.g. 1500 -> "₹1,500", 100000 -> "₹1,00,000"
  static String format(num? amount, {String prefix = '₹'}) {
    final value = amount ?? 0;
    final formatted = (value % 1 == 0)
        ? _inrFormatter.format(value).trim()
        : _inrDecimalFormatter.format(value).trim();
    return '$prefix$formatted';
  }

  /// Format money for PDF documents using "Rs. " for font compatibility.
  /// E.g. 1500 -> "Rs. 1,500"
  static String formatPdf(num? amount) {
    return format(amount, prefix: 'Rs. ');
  }
}
