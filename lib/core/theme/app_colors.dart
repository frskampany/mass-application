import 'package:flutter/material.dart';

/// Design system color tokens matching the PWA exactly.
/// Whitewash walls (paper), ruled folio register sheets, ink, wine (the sacrament),
/// and brass (the sanctuary lamp).
class AppColors {
  AppColors._();

  // --- Light Palette ---
  static const Color lightPaper = Color(0xFFEEF0EB);
  static const Color lightSheet = Color(0xFFFAFBF8);
  static const Color lightSheet2 = Color(0xFFE5E9E1);
  static const Color lightInk = Color(0xFF17211D);
  static const Color lightInk2 = Color(0xFF55605A);
  static const Color lightRule = Color(0xFFD3D8CF);
  static const Color lightRule2 = Color(0xFF7E887E);
  static const Color lightWine = Color(0xFF6A1B2B);
  static const Color lightOnWine = Color(0xFFFFFFFF);
  static const Color lightMargin = Color(0xFFD9A8AF);
  static const Color lightBrass = Color(0xFFB38B2D);
  static const Color lightCelebrated = Color(0xFF25583E);
  static const Color lightCelebratedBg = Color(0xFFDCEBE0);
  static const Color lightPending = Color(0xFF7A4F00);
  static const Color lightPendingBg = Color(0xFFF6E8C6);
  static const Color lightDanger = Color(0xFFA4231B);
  static const Color lightScrim = Color(0x80101814);

  // --- Dark Palette ---
  static const Color darkPaper = Color(0xFF0E1411);
  static const Color darkSheet = Color(0xFF151D19);
  static const Color darkSheet2 = Color(0xFF1E2823);
  static const Color darkInk = Color(0xFFE8EDE7);
  static const Color darkInk2 = Color(0xFFA3AEA6);
  static const Color darkRule = Color(0xFF28332D);
  static const Color darkRule2 = Color(0xFF667870);
  static const Color darkWine = Color(0xFFE8A3B0);
  static const Color darkOnWine = Color(0xFF2A0C13);
  static const Color darkMargin = Color(0xFF5B3039);
  static const Color darkBrass = Color(0xFFD6B25E);
  static const Color darkCelebrated = Color(0xFF8FD0A5);
  static const Color darkCelebratedBg = Color(0xFF1E3326);
  static const Color darkPending = Color(0xFFE8C26F);
  static const Color darkPendingBg = Color(0xFF3A2F17);
  static const Color darkDanger = Color(0xFFFF9B90);
  static const Color darkScrim = Color(0x9E000000);
}

/// ThemeExtension to conveniently access custom register-book colors
/// in build contexts (e.g. `Theme.of(context).extension<RegisterColors>()`).
class RegisterColors extends ThemeExtension<RegisterColors> {
  final Color paper;
  final Color sheet;
  final Color sheet2;
  final Color ink;
  final Color ink2;
  final Color rule;
  final Color rule2;
  final Color wine;
  final Color onWine;
  final Color margin;
  final Color brass;
  final Color celebrated;
  final Color celebratedBg;
  final Color pending;
  final Color pendingBg;
  final Color danger;
  final Color scrim;

  const RegisterColors({
    required this.paper,
    required this.sheet,
    required this.sheet2,
    required this.ink,
    required this.ink2,
    required this.rule,
    required this.rule2,
    required this.wine,
    required this.onWine,
    required this.margin,
    required this.brass,
    required this.celebrated,
    required this.celebratedBg,
    required this.pending,
    required this.pendingBg,
    required this.danger,
    required this.scrim,
  });

  static const light = RegisterColors(
    paper: AppColors.lightPaper,
    sheet: AppColors.lightSheet,
    sheet2: AppColors.lightSheet2,
    ink: AppColors.lightInk,
    ink2: AppColors.lightInk2,
    rule: AppColors.lightRule,
    rule2: AppColors.lightRule2,
    wine: AppColors.lightWine,
    onWine: AppColors.lightOnWine,
    margin: AppColors.lightMargin,
    brass: AppColors.lightBrass,
    celebrated: AppColors.lightCelebrated,
    celebratedBg: AppColors.lightCelebratedBg,
    pending: AppColors.lightPending,
    pendingBg: AppColors.lightPendingBg,
    danger: AppColors.lightDanger,
    scrim: AppColors.lightScrim,
  );

  static const dark = RegisterColors(
    paper: AppColors.darkPaper,
    sheet: AppColors.darkSheet,
    sheet2: AppColors.darkSheet2,
    ink: AppColors.darkInk,
    ink2: AppColors.darkInk2,
    rule: AppColors.darkRule,
    rule2: AppColors.darkRule2,
    wine: AppColors.darkWine,
    onWine: AppColors.darkOnWine,
    margin: AppColors.darkMargin,
    brass: AppColors.darkBrass,
    celebrated: AppColors.darkCelebrated,
    celebratedBg: AppColors.darkCelebratedBg,
    pending: AppColors.darkPending,
    pendingBg: AppColors.darkPendingBg,
    danger: AppColors.darkDanger,
    scrim: AppColors.darkScrim,
  );

  @override
  RegisterColors copyWith({
    Color? paper,
    Color? sheet,
    Color? sheet2,
    Color? ink,
    Color? ink2,
    Color? rule,
    Color? rule2,
    Color? wine,
    Color? onWine,
    Color? margin,
    Color? brass,
    Color? celebrated,
    Color? celebratedBg,
    Color? pending,
    Color? pendingBg,
    Color? danger,
    Color? scrim,
  }) {
    return RegisterColors(
      paper: paper ?? this.paper,
      sheet: sheet ?? this.sheet,
      sheet2: sheet2 ?? this.sheet2,
      ink: ink ?? this.ink,
      ink2: ink2 ?? this.ink2,
      rule: rule ?? this.rule,
      rule2: rule2 ?? this.rule2,
      wine: wine ?? this.wine,
      onWine: onWine ?? this.onWine,
      margin: margin ?? this.margin,
      brass: brass ?? this.brass,
      celebrated: celebrated ?? this.celebrated,
      celebratedBg: celebratedBg ?? this.celebratedBg,
      pending: pending ?? this.pending,
      pendingBg: pendingBg ?? this.pendingBg,
      danger: danger ?? this.danger,
      scrim: scrim ?? this.scrim,
    );
  }

  @override
  RegisterColors lerp(ThemeExtension<RegisterColors>? other, double t) {
    if (other is! RegisterColors) return this;
    return RegisterColors(
      paper: Color.lerp(paper, other.paper, t)!,
      sheet: Color.lerp(sheet, other.sheet, t)!,
      sheet2: Color.lerp(sheet2, other.sheet2, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      ink2: Color.lerp(ink2, other.ink2, t)!,
      rule: Color.lerp(rule, other.rule, t)!,
      rule2: Color.lerp(rule2, other.rule2, t)!,
      wine: Color.lerp(wine, other.wine, t)!,
      onWine: Color.lerp(onWine, other.onWine, t)!,
      margin: Color.lerp(margin, other.margin, t)!,
      brass: Color.lerp(brass, other.brass, t)!,
      celebrated: Color.lerp(celebrated, other.celebrated, t)!,
      celebratedBg: Color.lerp(celebratedBg, other.celebratedBg, t)!,
      pending: Color.lerp(pending, other.pending, t)!,
      pendingBg: Color.lerp(pendingBg, other.pendingBg, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}
