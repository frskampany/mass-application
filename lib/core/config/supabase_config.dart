/// Compile-time Supabase configuration supplied with --dart-define-from-file.
class SupabaseConfig {
  SupabaseConfig._();

  static const url = String.fromEnvironment('SUPABASE_URL');
  static const publishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

  static void validate() {
    final normalizedUrl = url.trim();
    final parsedUrl = Uri.tryParse(normalizedUrl);
    final validUrl = parsedUrl != null &&
        parsedUrl.scheme == 'https' &&
        parsedUrl.host.endsWith('.supabase.co') &&
        parsedUrl.userInfo.isEmpty &&
        parsedUrl.query.isEmpty &&
        parsedUrl.fragment.isEmpty &&
        (parsedUrl.path.isEmpty || parsedUrl.path == '/');

    if (!validUrl) {
      throw StateError(
        'Supabase configuration is missing or invalid: SUPABASE_URL must be '
        'an HTTPS Supabase project URL. Check supabase.env.json.',
      );
    }

    final normalizedKey = publishableKey.trim();
    if (!normalizedKey.startsWith('sb_publishable_')) {
      throw StateError(
        'Supabase configuration is missing or invalid: '
        'SUPABASE_PUBLISHABLE_KEY must be a Supabase publishable key '
        'starting with "sb_publishable_". Do not use a secret or service_role key.',
      );
    }
  }
}
