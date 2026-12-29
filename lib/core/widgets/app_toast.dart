import 'package:flutter/material.dart';
import '../theme/app_colors.dart';

enum ToastType { info, success, warning, error }

/// Floating toast/snackbar matching the PWA toast system exactly.
class AppToast {
  AppToast._();

  static void show(
    BuildContext context,
    String message, {
    ToastType type = ToastType.info,
    Duration duration = const Duration(seconds: 3),
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    messenger.clearSnackBars();

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    Color bg;
    Color fg;
    Border? border;
    IconData icon;

    switch (type) {
      case ToastType.error:
        bg = isDark ? AppColors.darkDanger : AppColors.lightDanger;
        fg = isDark ? const Color(0xFF2A0C13) : AppColors.lightOnWine;
        icon = Icons.error_outline_rounded;
        break;
      case ToastType.warning:
        bg = isDark ? AppColors.darkPendingBg : AppColors.lightPendingBg;
        fg = isDark ? AppColors.darkPending : AppColors.lightPending;
        border = Border.all(color: fg, width: 1);
        icon = Icons.warning_amber_rounded;
        break;
      case ToastType.success:
        bg = isDark ? AppColors.darkInk : AppColors.lightInk;
        fg = isDark ? AppColors.darkPaper : AppColors.lightPaper;
        icon = Icons.check_circle_outline_rounded;
        break;
      case ToastType.info:
        bg = isDark ? AppColors.darkInk : AppColors.lightInk;
        fg = isDark ? AppColors.darkPaper : AppColors.lightPaper;
        icon = Icons.info_outline_rounded;
        break;
    }

    messenger.showSnackBar(
      SnackBar(
        elevation: 6,
        behavior: SnackBarBehavior.floating,
        backgroundColor: bg,
        duration: duration,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: border?.top ?? BorderSide.none,
        ),
        margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        content: Row(
          children: [
            Icon(icon, color: fg, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: fg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
