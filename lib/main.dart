import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'core/config/api_config.dart';
import 'core/constants/app_constants.dart';
import 'core/notifications/local_mass_reminder_service.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_provider.dart';
import 'core/l10n/app_language_provider.dart';
import 'features/auth/presentation/auth_providers.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Never allow a release artifact to silently use the emulator-only HTTP URL.
  ApiConfig.validateForBuild();

  // Date formatting for locale support
  await initializeDateFormatting();

  // Time zones for due-date notification scheduling
  tz.initializeTimeZones();

  // SharedPreferences for theme, language & local settings
  final prefs = await SharedPreferences.getInstance();
  await LocalMassReminderService.instance.initialize(prefs);

  // Remember-Me check:
  // Session restoration is handled by AuthNotifier._init() via ApiClient.
  // If remember-me is off, we do NOT attempt to restore the session.
  final rememberMe = prefs.getBool(AppConstants.rememberMeKey) ?? true;

  runApp(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        // If remember-me is off, signal AuthNotifier to skip session restore.
        // The notifier reads this via the shouldRestoreSessionProvider.
        shouldRestoreSessionProvider.overrideWithValue(rememberMe),
      ],
      child: const MassRegisterApp(),
    ),
  );
}

class MassRegisterApp extends ConsumerWidget {
  const MassRegisterApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final themeMode = ref.watch(themeModeProvider);
    final locale = ref.watch(appLanguageProvider);

    return MaterialApp.router(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('ml')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      routerConfig: router,
    );
  }
}
