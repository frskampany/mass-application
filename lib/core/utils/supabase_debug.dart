import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Development-only Supabase diagnostics. Never logs credentials or auth data.
void logSupabaseDiagnostic(
  String operation, {
  Map<String, Object?> context = const {},
  Object? error,
  StackTrace? stackTrace,
}) {
  if (!kDebugMode) return;

  final safeContext = context.entries.map((entry) => '${entry.key}=${entry.value}').join(' ');
  if (error == null) {
    debugPrint('[Supabase][$operation] $safeContext'.trim());
    return;
  }

  final safeError = switch (error) {
    AuthException e =>
      '${e.runtimeType}(status=${e.statusCode ?? "n/a"}, code=${e.code ?? "n/a"}, message=${_redact(e.message)})',
    PostgrestException e =>
      'PostgrestException(code=${e.code ?? "n/a"}, message=${_redact(e.message)})',
    _ => '${error.runtimeType}: ${_redact(error.toString())}',
  };

  debugPrint('[Supabase][$operation] FAILED $safeContext error=$safeError'.trim());
  if (stackTrace != null) debugPrintStack(stackTrace: stackTrace);
}

String _redact(String value) {
  return value
      .replaceAll(
        RegExp(r'(password|authorization|api[_-]?key)\s*[:=]\s*[^\s,;]+', caseSensitive: false),
        '<redacted>',
      )
      .replaceAll(RegExp(r'sb_(publishable|secret)_[A-Za-z0-9_-]+'), '<supabase-key>')
      .replaceAll(RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'), '<jwt>')
      .replaceAll(RegExp(r'[\w.+-]+@[\w.-]+\.[A-Za-z]{2,}'), '<email>');
}
