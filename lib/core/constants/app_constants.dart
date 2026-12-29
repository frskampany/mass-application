/// Core constants for Mass Register application
class AppConstants {
  AppConstants._();

  static const String appName = 'Mass Register';
  static const String projectId = 'mass-register-b9715';

  // Retained legacy Firebase collection names for migration references.
  static const String usersCollection = 'users';
  static const String entriesCollection = 'entries';
  static const String massTypesCollection = 'massTypes';
  static const String settingsCollection = 'settings';
  static const String appSettingsDoc = 'app';

  // SharedPreferences Keys
  static const String themeModeKey = 'mass_register_theme_mode';
  static const String rememberMeKey = 'mass_register_remember_me';
  static const String defaultYearKey = 'mass_register_selected_year';

  // Months in the calendar order enforced by the PostgreSQL schema
  static const List<String> months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  // Validation Limits
  static const int maxNameLength = 80;
  static const int maxDioceseLength = 120;
  static const int maxParishLength = 120;
  static const int maxMassTypeLength = 80;
  static const int maxRemarkLength = 500;
  static const double maxAmount = 10000000;
  static const int minPasswordLength = 8;

  // Responsive Breakpoints
  static const double tabletBreakpoint = 720.0;
  static const double desktopBreakpoint = 960.0;
  static const double minTouchTargetSize = 44.0;
}
