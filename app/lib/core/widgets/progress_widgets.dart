import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Smoothly animated circular reading progress ring painted directly via Canvas.
class AnimatedProgressRing extends StatelessWidget {
  const AnimatedProgressRing({
    super.key,
    required this.progress,
    required this.isCompleted,
    required this.activeColor,
    required this.trackColor,
    required this.completedColor,
    this.size = 30,
  });

  final double progress;
  final bool isCompleted;
  final Color activeColor;
  final Color trackColor;
  final Color completedColor;
  final double size;

  @override
  Widget build(BuildContext context) {
    final target = isCompleted ? 1.0 : progress.clamp(0.0, 1.0);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: target),
      duration: const Duration(milliseconds: 360),
      curve: Curves.easeOutCubic,
      builder: (context, animatedValue, _) {
        return SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _ProgressRingPainter(
              progress: animatedValue,
              color: isCompleted ? completedColor : activeColor,
              trackColor: trackColor,
            ),
            child: Center(
              child: isCompleted
                  ? Icon(
                      Icons.check_rounded,
                      size: size * 0.56,
                      color: completedColor,
                    )
                  : Text(
                      '${(animatedValue * 100).round()}',
                      style: TextStyle(
                        fontSize: size * 0.30,
                        fontWeight: FontWeight.w700,
                        color: animatedValue > 0 ? activeColor : trackColor,
                      ),
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _ProgressRingPainter extends CustomPainter {
  _ProgressRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * 0.11;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width - stroke) / 2;

    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;

    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0) {
      final arcPaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round;

      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        math.pi * 2 * progress,
        false,
        arcPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ProgressRingPainter old) {
    return old.progress != progress || old.color != color;
  }
}

/// Micro-interaction #4: Bookmark / Collect button with elastic scale deformation
/// (`1.0 -> 0.72 -> 1.32 -> 0.94 -> 1.0`) + radial burst particle ring.
class BounceBookmarkButton extends StatefulWidget {
  const BounceBookmarkButton({
    super.key,
    required this.isCollected,
    required this.activeColor,
    required this.inactiveColor,
    required this.onToggle,
    this.label,
  });

  final bool isCollected;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onToggle;
  final String? label;

  @override
  State<BounceBookmarkButton> createState() => _BounceBookmarkButtonState();
}

class _BounceBookmarkButtonState extends State<BounceBookmarkButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    _scaleAnim = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(
          begin: 1.0,
          end: 0.72,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 22,
      ),
      TweenSequenceItem(
        tween: Tween(
          begin: 0.72,
          end: 1.32,
        ).chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 38,
      ),
      TweenSequenceItem(
        tween: Tween(
          begin: 1.32,
          end: 0.94,
        ).chain(CurveTween(curve: Curves.easeInOut)),
        weight: 22,
      ),
      TweenSequenceItem(
        tween: Tween(
          begin: 0.94,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 18,
      ),
    ]).animate(_ctrl);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _handleTap() {
    HapticFeedback.mediumImpact();
    _ctrl.forward(from: 0.0);
    widget.onToggle();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.isCollected
        ? widget.activeColor
        : widget.inactiveColor;

    final iconWidget = AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        return CustomPaint(
          painter: _BurstRingPainter(
            progress: _ctrl.value,
            color: widget.activeColor,
            active: _ctrl.isAnimating && widget.isCollected,
          ),
          child: Transform.scale(
            scale: _ctrl.isAnimating ? _scaleAnim.value : 1.0,
            child: child,
          ),
        );
      },
      child: Icon(
        widget.isCollected
            ? Icons.bookmark_rounded
            : Icons.bookmark_add_outlined,
        color: widget.label != null && widget.isCollected
            ? Colors.white
            : color,
        size: 20,
      ),
    );

    if (widget.label == null) {
      return InkWell(
        onTap: _handleTap,
        borderRadius: BorderRadius.circular(24),
        child: Padding(padding: const EdgeInsets.all(8), child: iconWidget),
      );
    }

    return GestureDetector(
      onTap: _handleTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          color: widget.isCollected
              ? widget.activeColor
              : widget.activeColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: widget.activeColor.withValues(
              alpha: widget.isCollected ? 1 : 0.35,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            iconWidget,
            const SizedBox(width: 8),
            Text(
              widget.label!,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: widget.isCollected ? Colors.white : widget.activeColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BurstRingPainter extends CustomPainter {
  _BurstRingPainter({
    required this.progress,
    required this.color,
    required this.active,
  });

  final double progress;
  final Color color;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    if (!active || progress <= 0.0 || progress >= 1.0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final alpha = (1.0 - progress).clamp(0.0, 1.0);
    final maxR = size.width * 1.15;

    final ringPaint = Paint()
      ..color = color.withValues(alpha: alpha * 0.45)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 * (1.0 - progress);
    canvas.drawCircle(center, maxR * progress, ringPaint);

    final dotPaint = Paint()..color = color.withValues(alpha: alpha * 0.9);
    const count = 8;
    for (int i = 0; i < count; i++) {
      final angle = (math.pi * 2 / count) * i;
      final r = maxR * 0.4 + maxR * 0.85 * Curves.easeOut.transform(progress);
      final pos = Offset(
        center.dx + math.cos(angle) * r,
        center.dy + math.sin(angle) * r,
      );
      canvas.drawCircle(pos, 2.4 * (1.0 - progress * 0.7), dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BurstRingPainter old) {
    return old.progress != progress || old.active != active;
  }
}
