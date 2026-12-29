import 'package:flutter/widgets.dart';

class AppStrings {
  AppStrings._();

  static String text(BuildContext context, String english, String malayalam) =>
      Localizations.localeOf(context).languageCode == 'ml' ? malayalam : english;

  static String month(BuildContext context, String month) {
    const malayalamMonths = {
      'January': 'ജനുവരി', 'February': 'ഫെബ്രുവരി', 'March': 'മാർച്ച്',
      'April': 'ഏപ്രിൽ', 'May': 'മേയ്', 'June': 'ജൂൺ', 'July': 'ജൂലൈ',
      'August': 'ഓഗസ്റ്റ്', 'September': 'സെപ്റ്റംബർ', 'October': 'ഒക്ടോബർ',
      'November': 'നവംബർ', 'December': 'ഡിസംബർ',
    };
    return Localizations.localeOf(context).languageCode == 'ml'
        ? malayalamMonths[month] ?? month
        : month;
  }

  static String massType(BuildContext context, String name) {
    if (Localizations.localeOf(context).languageCode != 'en') return name;
    const englishNames = {
      'ഒരു കുർബാന': 'One Mass',
      'ഉയിർവരുടെ പാട്ടുകുർബാന': 'Song Mass for the Living',
      'മരിച്ചവരുടെ പാട്ടുകുർബാന': 'Song Mass for the Departed',
      'റാസ': 'Solemn Mass',
      'ഉഭയ കുർബാന': 'Mass for the Living and the Departed',
      'തനതു കുർബാന': 'Individual Mass',
      'വികാരി കുർബാന': 'Vicar’s Mass',
      'Bination': 'Bination',
    };
    return englishNames[name] ?? name;
  }
}
