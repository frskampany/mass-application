import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../constants/app_constants.dart';
import '../theme/app_colors.dart';
import '../theme/app_typography.dart';
import '../l10n/app_strings.dart';
import 'offline_banner.dart';

/// Responsive shell scaffold adapting between phone (bottom tabs + FAB)
/// and tablet/desktop (left navigation rail).
class ResponsiveScaffold extends StatelessWidget {
  final Widget child;
  final int selectedIndex;
  final String userName;
  final String parishName;
  final String dioceseName;
  final int dueCount;
  final VoidCallback? onBellPressed;
  final Widget? floatingActionButton;
  final VoidCallback? onSignOut;

  const ResponsiveScaffold({
    super.key,
    required this.child,
    required this.selectedIndex,
    required this.userName,
    required this.parishName,
    required this.dioceseName,
    required this.dueCount,
    this.onBellPressed,
    this.floatingActionButton,
    this.onSignOut,
  });

  void _onDestinationSelected(BuildContext context, int index) {
    if (index == selectedIndex) return;
    switch (index) {
      case 0:
        context.go('/dashboard');
        break;
      case 1:
        context.go('/reports');
        break;
      case 2:
        context.go('/settings');
        break;
      case 3:
        context.go('/about');
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width >= AppConstants.desktopBreakpoint;

    final avatarLetter = userName.trim().isNotEmpty
        ? userName.trim().characters.first.toUpperCase()
        : 'M';

    return OfflineBanner(
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 64,
          titleSpacing: 16,
          title: Row(
            children: [
              // Avatar with initial
              CircleAvatar(
                radius: 20,
                backgroundColor: colors.sheet2,
                child: Text(
                  avatarLetter,
                  style: TextStyle(
                    fontFamily: AppTypography.fontUI,
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                    color: colors.wine,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // User Name & Parish
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      userName.isNotEmpty ? userName : AppConstants.appName,
                      style: TextStyle(
                        fontFamily: AppTypography.fontUI,
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                        color: colors.ink,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (parishName.isNotEmpty)
                      Semantics(
                        label: 'Parish: $parishName, Diocese: $dioceseName',
                        child: Text(
                          parishName,
                          style: TextStyle(
                            fontFamily: AppTypography.fontUI,
                            fontWeight: FontWeight.w400,
                            fontSize: 12,
                            color: colors.ink2,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            // Bell icon with badge
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  IconButton(
                    iconSize: 24,
                    tooltip: 'Coming up: today and tomorrow',
                    icon: Icon(Icons.notifications_outlined, color: colors.ink),
                    onPressed: onBellPressed,
                  ),
                  if (dueCount > 0)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: colors.wine,
                          shape: BoxShape.circle,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 18,
                          minHeight: 18,
                        ),
                        child: Text(
                          '$dueCount',
                          style: TextStyle(
                            color: colors.onWine,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            fontFamily: AppTypography.fontUI,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        body: isDesktop
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: selectedIndex,
                    onDestinationSelected: (index) => _onDestinationSelected(context, index),
                    leading: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.church_rounded, color: colors.wine, size: 28),
                          const SizedBox(width: 8),
                          Text(
                            AppConstants.appName,
                            style: TextStyle(
                              fontFamily: AppTypography.fontBook,
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: colors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                    trailing: onSignOut != null
                        ? Expanded(
                            child: Align(
                              alignment: Alignment.bottomCenter,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 24),
                                child: IconButton(
                                  tooltip: 'Sign out',
                                  icon: Icon(Icons.logout_rounded, color: colors.ink2),
                                  onPressed: onSignOut,
                                ),
                              ),
                            ),
                          )
                        : null,
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      NavigationRailDestination(
                        icon: Icon(Icons.menu_book_outlined),
                        selectedIcon: Icon(Icons.menu_book_rounded),
                        label: Text(AppStrings.text(context, 'Register', 'രജിസ്റ്റർ')),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.assessment_outlined),
                        selectedIcon: Icon(Icons.assessment_rounded),
                        label: Text(AppStrings.text(context, 'Reports', 'റിപ്പോർട്ടുകൾ')),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.tune_outlined),
                        selectedIcon: Icon(Icons.tune_rounded),
                        label: Text(AppStrings.text(context, 'Settings', 'ക്രമീകരണങ്ങൾ')),
                      ),
                      NavigationRailDestination(icon: Icon(Icons.info_outline), selectedIcon: Icon(Icons.info), label: Text(AppStrings.text(context, 'About', 'വിവരം'))),
                    ],
                  ),
                  const VerticalDivider(width: 1, thickness: 1),
                  Expanded(child: child),
                ],
              )
            : child,
        bottomNavigationBar: !isDesktop
            ? NavigationBar(
                selectedIndex: selectedIndex,
                onDestinationSelected: (index) => _onDestinationSelected(context, index),
                destinations: [
                  NavigationDestination(
                    icon: Icon(Icons.menu_book_outlined),
                    selectedIcon: Icon(Icons.menu_book_rounded),
                    label: AppStrings.text(context, 'Register', 'രജിസ്റ്റർ'),
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.assessment_outlined),
                    selectedIcon: Icon(Icons.assessment_rounded),
                    label: AppStrings.text(context, 'Reports', 'റിപ്പോർട്ടുകൾ'),
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.tune_outlined),
                    selectedIcon: Icon(Icons.tune_rounded),
                    label: AppStrings.text(context, 'Settings', 'ക്രമീകരണങ്ങൾ'),
                  ),
                  NavigationDestination(icon: Icon(Icons.info_outline), selectedIcon: Icon(Icons.info), label: AppStrings.text(context, 'About', 'വിവരം')),
                ],
              )
            : null,
        floatingActionButton: !isDesktop ? floatingActionButton : null,
      ),
    );
  }
}
