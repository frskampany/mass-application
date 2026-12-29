import 'dart:math';
import 'package:flutter/material.dart';

/// Controller for triggering shake animations programmatically.
class ShakeController extends ChangeNotifier {
  void shake() {
    notifyListeners();
  }
}

/// A widget that shakes its child horizontally when triggered.
class ShakeWidget extends StatefulWidget {
  final Widget child;
  final ShakeController controller;
  final Duration duration;
  final double deltaX;
  final int curveCount;

  const ShakeWidget({
    super.key,
    required this.child,
    required this.controller,
    this.duration = const Duration(milliseconds: 400),
    this.deltaX = 8.0,
    this.curveCount = 3,
  });

  @override
  State<ShakeWidget> createState() => _ShakeWidgetState();
}

class _ShakeWidgetState extends State<ShakeWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animationController;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: widget.duration,
    );

    widget.controller.addListener(_triggerShake);
  }

  void _triggerShake() {
    if (mounted) {
      _animationController.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_triggerShake);
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animationController,
      builder: (context, child) {
        final progress = _animationController.value;
        final offset = sin(progress * pi * widget.curveCount * 2) *
            widget.deltaX *
            (1.0 - progress);

        return Transform.translate(
          offset: Offset(offset, 0),
          child: child,
        );
      },
      child: widget.child,
    );
  }
}
