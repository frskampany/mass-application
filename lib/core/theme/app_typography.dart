import 'package:flutter/material.dart';

/// Typography configuration matching the Mass Register PWA.
/// Headings and figures: Newsreader (with tabular and lining numbers).
/// Interface: Atkinson Hyperlegible Next.
/// Fallbacks: Noto Serif Malayalam / Noto Sans Malayalam.
class AppTypography {
  AppTypography._();

  static const String fontBook = 'Newsreader';
  static const String fontUI = 'Atkinson Hyperlegible Next';

  static const List<String> fontBookFallback = [
    'Newsreader',
    'Noto Serif Malayalam',
    'Georgia',
    'serif',
  ];

  static const List<String> fontUIFallback = [
    'Atkinson Hyperlegible Next',
    'Noto Sans Malayalam',
    'system-ui',
    'sans-serif',
  ];

  static TextTheme createTextTheme(Color ink, Color ink2) {
    return TextTheme(
      // Large headings (e.g. h1 "Register", ledger numbers)
      displayLarge: TextStyle(
        fontFamily: fontBook,
        fontFamilyFallback: fontBookFallback,
        fontWeight: FontWeight.w600,
        fontSize: 32,
        height: 1.1,
        color: ink,
        fontFeatures: const [
          FontFeature.tabularFigures(),
          FontFeature.liningFigures(),
        ],
      ),
      displayMedium: TextStyle(
        fontFamily: fontBook,
        fontFamilyFallback: fontBookFallback,
        fontWeight: FontWeight.w600,
        fontSize: 26,
        height: 1.15,
        color: ink,
        fontFeatures: const [
          FontFeature.tabularFigures(),
          FontFeature.liningFigures(),
        ],
      ),
      displaySmall: TextStyle(
        fontFamily: fontBook,
        fontFamilyFallback: fontBookFallback,
        fontWeight: FontWeight.w600,
        fontSize: 22,
        height: 1.2,
        color: ink,
        fontFeatures: const [
          FontFeature.tabularFigures(),
          FontFeature.liningFigures(),
        ],
      ),

      // Book Titles / Sheet Titles / Month card titles
      titleLarge: TextStyle(
        fontFamily: fontBook,
        fontFamilyFallback: fontBookFallback,
        fontWeight: FontWeight.w600,
        fontSize: 20,
        height: 1.2,
        color: ink,
      ),
      titleMedium: TextStyle(
        fontFamily: fontBook,
        fontFamilyFallback: fontBookFallback,
        fontWeight: FontWeight.w600,
        fontSize: 17,
        height: 1.25,
        color: ink,
      ),
      titleSmall: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w600,
        fontSize: 15,
        height: 1.3,
        color: ink,
      ),

      // UI Body text
      bodyLarge: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w400,
        fontSize: 16,
        height: 1.5,
        color: ink,
      ),
      bodyMedium: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w400,
        fontSize: 15,
        height: 1.5,
        color: ink,
      ),
      bodySmall: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w400,
        fontSize: 13,
        height: 1.4,
        color: ink2,
      ),

      // Button / Label Text
      labelLarge: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w600,
        fontSize: 15,
        letterSpacing: 0.1,
        color: ink,
      ),
      labelMedium: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w600,
        fontSize: 13,
        color: ink2,
      ),
      labelSmall: TextStyle(
        fontFamily: fontUI,
        fontFamilyFallback: fontUIFallback,
        fontWeight: FontWeight.w600,
        fontSize: 11,
        color: ink2,
      ),
    );
  }
}
