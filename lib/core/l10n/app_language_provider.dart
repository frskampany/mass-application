import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../theme/theme_provider.dart';

final appLanguageProvider = StateNotifierProvider<AppLanguageNotifier, Locale>(
  (ref) => AppLanguageNotifier(ref.watch(sharedPreferencesProvider)),
);

class AppLanguageNotifier extends StateNotifier<Locale> {
  AppLanguageNotifier(this._preferences)
      : super(Locale(_preferences.getString('app_language') ?? 'en'));

  final SharedPreferences _preferences;

  Future<void> setLanguage(String languageCode) async {
    state = Locale(languageCode);
    await _preferences.setString('app_language', languageCode);
  }
}
