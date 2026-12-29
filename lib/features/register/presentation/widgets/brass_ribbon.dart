import 'package:flutter/material.dart';
import '../../../../core/theme/app_colors.dart';

/// Clipper for the brass bookmark ribbon polygon:
/// polygon(0 0, 100% 0, 100% 100%, 50% 76%, 0 100%)
class RibbonClipper extends CustomClipper<Path> {
  const RibbonClipper();

  @override
  Path getClip(Size size) {
    final path = Path();
    path.moveTo(0, 0);
    path.lineTo(size.width, 0);
    path.lineTo(size.width, size.height);
    path.lineTo(size.width / 2, size.height * 0.76);
    path.lineTo(0, size.height);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(CustomClipper<Path> oldClipper) => false;
}

/// Brass ribbon bookmark placed on the current month card of the current year.
class BrassRibbon extends StatelessWidget {
  final double width;
  final double height;

  const BrassRibbon({
    super.key,
    this.width = 14,
    this.height = 28,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).extension<RegisterColors>() ?? RegisterColors.light;

    return ClipPath(
      clipper: const RibbonClipper(),
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: colors.brass,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 2,
              offset: const Offset(0, 1),
            ),
          ],
        ),
      ),
    );
  }
}
