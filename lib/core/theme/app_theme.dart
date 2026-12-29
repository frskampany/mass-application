import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_typography.dart';

/// Complete Material 3 Theme configurations for Mass Register
class AppTheme {
  AppTheme._();

  static ThemeData get lightTheme {
    final textTheme = AppTypography.createTextTheme(
      AppColors.lightInk,
      AppColors.lightInk2,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      colorScheme: const ColorScheme(
        brightness: Brightness.light,
        primary: AppColors.lightWine,
        onPrimary: AppColors.lightOnWine,
        secondary: AppColors.lightBrass,
        onSecondary: AppColors.lightOnWine,
        surface: AppColors.lightSheet,
        onSurface: AppColors.lightInk,
        surfaceContainerHighest: AppColors.lightSheet2,
        onSurfaceVariant: AppColors.lightInk2,
        outline: AppColors.lightRule2,
        outlineVariant: AppColors.lightRule,
        error: AppColors.lightDanger,
        onError: AppColors.lightOnWine,
        scrim: AppColors.lightScrim,
      ),
      scaffoldBackgroundColor: AppColors.lightPaper,
      canvasColor: AppColors.lightSheet,
      dividerColor: AppColors.lightRule,
      textTheme: textTheme,
      extensions: const [RegisterColors.light],

      // App Bar
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.lightPaper,
        foregroundColor: AppColors.lightInk,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleMedium?.copyWith(
          fontFamily: AppTypography.fontUI,
          fontWeight: FontWeight.w600,
          color: AppColors.lightInk,
        ),
      ),

      // Cards
      cardTheme: CardThemeData(
        color: AppColors.lightSheet,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.lightRule, width: 1),
        ),
        margin: EdgeInsets.zero,
      ),

      // Input Decoration
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.lightSheet,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.lightRule2, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.lightRule2, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.lightWine, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.lightDanger, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.lightDanger, width: 2),
        ),
        hintStyle: TextStyle(
          color: AppColors.lightInk2.withValues(alpha: 0.85),
          fontSize: 16,
          fontFamily: AppTypography.fontUI,
        ),
        labelStyle: const TextStyle(
          color: AppColors.lightInk,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          fontFamily: AppTypography.fontUI,
        ),
      ),

      // Buttons
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.lightWine,
          foregroundColor: AppColors.lightOnWine,
          elevation: 0,
          minimumSize: const Size(88, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.lightInk,
          backgroundColor: Colors.transparent,
          side: const BorderSide(color: AppColors.lightRule2, width: 1),
          minimumSize: const Size(88, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.lightWine,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),

      // Floating Action Button
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.lightWine,
        foregroundColor: AppColors.lightOnWine,
        elevation: 6,
        shape: const CircleBorder(),
        sizeConstraints: const BoxConstraints.tightFor(width: 56, height: 56),
      ),

      // Switches
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          return AppColors.lightSheet;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.lightCelebrated;
          }
          return AppColors.lightRule2;
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),

      // Dialog
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.lightSheet,
        elevation: 10,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.lightRule, width: 1),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          color: AppColors.lightInk,
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: AppColors.lightInk2,
        ),
      ),

      // Bottom Navigation Bar
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.lightPaper,
        indicatorColor: AppColors.lightSheet2,
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            color: isSelected ? AppColors.lightWine : AppColors.lightInk2,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: isSelected ? AppColors.lightWine : AppColors.lightInk2,
            size: 24,
          );
        }),
      ),

      // Navigation Rail (Tablet/Desktop)
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.lightPaper,
        indicatorColor: AppColors.lightSheet2,
        selectedLabelTextStyle: const TextStyle(
          fontFamily: AppTypography.fontUI,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: AppColors.lightWine,
        ),
        unselectedLabelTextStyle: const TextStyle(
          fontFamily: AppTypography.fontUI,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: AppColors.lightInk2,
        ),
        selectedIconTheme: const IconThemeData(
          color: AppColors.lightWine,
          size: 24,
        ),
        unselectedIconTheme: const IconThemeData(
          color: AppColors.lightInk2,
          size: 24,
        ),
      ),
    );
  }

  static ThemeData get darkTheme {
    final textTheme = AppTypography.createTextTheme(
      AppColors.darkInk,
      AppColors.darkInk2,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: const ColorScheme(
        brightness: Brightness.dark,
        primary: AppColors.darkWine,
        onPrimary: AppColors.darkOnWine,
        secondary: AppColors.darkBrass,
        onSecondary: AppColors.darkOnWine,
        surface: AppColors.darkSheet,
        onSurface: AppColors.darkInk,
        surfaceContainerHighest: AppColors.darkSheet2,
        onSurfaceVariant: AppColors.darkInk2,
        outline: AppColors.darkRule2,
        outlineVariant: AppColors.darkRule,
        error: AppColors.darkDanger,
        onError: AppColors.darkOnWine,
        scrim: AppColors.darkScrim,
      ),
      scaffoldBackgroundColor: AppColors.darkPaper,
      canvasColor: AppColors.darkSheet,
      dividerColor: AppColors.darkRule,
      textTheme: textTheme,
      extensions: const [RegisterColors.dark],

      // App Bar
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.darkPaper,
        foregroundColor: AppColors.darkInk,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleMedium?.copyWith(
          fontFamily: AppTypography.fontUI,
          fontWeight: FontWeight.w600,
          color: AppColors.darkInk,
        ),
      ),

      // Cards
      cardTheme: CardThemeData(
        color: AppColors.darkSheet,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.darkRule, width: 1),
        ),
        margin: EdgeInsets.zero,
      ),

      // Input Decoration
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.darkSheet,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.darkRule2, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.darkRule2, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.darkWine, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.darkDanger, width: 1.5),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: const BorderSide(color: AppColors.darkDanger, width: 2),
        ),
        hintStyle: TextStyle(
          color: AppColors.darkInk2.withValues(alpha: 0.85),
          fontSize: 16,
          fontFamily: AppTypography.fontUI,
        ),
        labelStyle: const TextStyle(
          color: AppColors.darkInk,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          fontFamily: AppTypography.fontUI,
        ),
      ),

      // Buttons
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.darkWine,
          foregroundColor: AppColors.darkOnWine,
          elevation: 0,
          minimumSize: const Size(88, 48),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.darkInk,
          backgroundColor: Colors.transparent,
          side: const BorderSide(color: AppColors.darkRule2, width: 1),
          minimumSize: const Size(88, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AppColors.darkWine,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          textStyle: const TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),

      // Floating Action Button
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.darkWine,
        foregroundColor: AppColors.darkOnWine,
        elevation: 6,
        shape: const CircleBorder(),
        sizeConstraints: const BoxConstraints.tightFor(width: 56, height: 56),
      ),

      // Switches
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected)
              ? AppColors.darkSheet
              : AppColors.darkInk2;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return AppColors.darkCelebrated;
          }
          return AppColors.darkRule2;
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),

      // Dialog
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.darkSheet,
        elevation: 10,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.darkRule, width: 1),
        ),
        titleTextStyle: textTheme.titleLarge?.copyWith(
          color: AppColors.darkInk,
        ),
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: AppColors.darkInk2,
        ),
      ),

      // Bottom Navigation Bar
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.darkPaper,
        indicatorColor: AppColors.darkSheet2,
        elevation: 0,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontFamily: AppTypography.fontUI,
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
            color: isSelected ? AppColors.darkWine : AppColors.darkInk2,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return IconThemeData(
            color: isSelected ? AppColors.darkWine : AppColors.darkInk2,
            size: 24,
          );
        }),
      ),

      // Navigation Rail (Tablet/Desktop)
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: AppColors.darkPaper,
        indicatorColor: AppColors.darkSheet2,
        selectedLabelTextStyle: const TextStyle(
          fontFamily: AppTypography.fontUI,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: AppColors.darkWine,
        ),
        unselectedLabelTextStyle: const TextStyle(
          fontFamily: AppTypography.fontUI,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          color: AppColors.darkInk2,
        ),
        selectedIconTheme: const IconThemeData(
          color: AppColors.darkWine,
          size: 24,
        ),
        unselectedIconTheme: const IconThemeData(
          color: AppColors.darkInk2,
          size: 24,
        ),
      ),
    );
  }
}
