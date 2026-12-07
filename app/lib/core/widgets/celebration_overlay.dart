import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

/// Celebration overlay triggered upon finishing an article:
/// - 54 physics-driven confetti ribbons (velocity, gravity, drag, tumble) via single CustomPainter
/// - PathMetric-drawn elastic checkmark
/// - Streak pulse halo + reading stats summary + optional "Next Article" CTA
class ArticleCelebrationOverlay extends StatefulWidget {
  const ArticleCelebrationOverlay({
    super.key,
    required this.palette,
    required this.articleTitle,
    required this.readSeconds,
    required this.wordsCollected,
    required this.streakDays,
    this.hasNextArticle = false,
    this.onNextArticle,
  });

  final LexiPalette palette;
  final String articleTitle;
  final int readSeconds;
  final int wordsCollected;
  final int streakDays;
  final bool hasNextArticle;
  final VoidCallback? onNextArticle;

  static Future<void> show(
    BuildContext context, {
    required LexiPalette palette,
    required String articleTitle,
    required int readSeconds,
    required int wordsCollected,
    required int streakDays,
    bool hasNextArticle = false,
    VoidCallback? onNextArticle,
  }) {
    HapticFeedback.heavyImpact();
    return showGeneralDialog(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Celebration',
      barrierColor: Colors.black.withValues(alpha: 0.56),
      transitionDuration: const Duration(milliseconds: 340),
      pageBuilder: (ctx, _, _) => ArticleCelebrationOverlay(
        palette: palette,
        articleTitle: articleTitle,
        readSeconds: readSeconds,
        wordsCollected: wordsCollected,
        streakDays: streakDays,
        hasNextArticle: hasNextArticle,
        onNextArticle: onNextArticle,
      ),
      transitionBuilder: (ctx, anim, _, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutBack);
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.86, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  @override
  State<ArticleCelebrationOverlay> createState() =>
      _ArticleCelebrationOverlayState();
}

class _ArticleCelebrationOverlayState extends State<ArticleCelebrationOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final List<_ConfettiParticle> _particles;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..forward();

    final rng = math.Random(42);
    const colors = [
      Color(0xFFF97316),
      Color(0xFF0F766E),
      Color(0xFF2563EB),
      Color(0xFFF59E0B),
      Color(0xFFEC4899),
      Color(0xFF10B981),
    ];
    _particles = List.generate(54, (i) {
      final angle = -math.pi / 2 + (rng.nextDouble() - 0.5) * math.pi * 1.35;
      final speed = 190 + rng.nextDouble() * 340;
      return _ConfettiParticle(
        vx: math.cos(angle) * speed,
        vy: math.sin(angle) * speed - 90,
        size: 5 + rng.nextDouble() * 6,
        spin: (rng.nextDouble() - 0.5) * 10,
        color: colors[i % colors.length],
        isCircle: i % 4 == 0,
      );
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _formatDuration(int sec) {
    if (sec < 60) return '${math.max(1, sec)} 秒';
    final m = sec ~/ 60;
    final s = sec % 60;
    return s == 0 ? '$m 分钟' : '$m 分 $s 秒';
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Full-screen GPU-composited confetti canvas
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _ctrl,
                  builder: (context, _) {
                    return CustomPaint(
                      painter: _ConfettiPainter(
                        t: _ctrl.value,
                        particles: _particles,
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          // Celebration modal card
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 26),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 380),
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: p.border),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.2),
                    blurRadius: 36,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Animated PathMetric checkmark with pulsing halo
                  SizedBox(
                    width: 84,
                    height: 84,
                    child: AnimatedBuilder(
                      animation: _ctrl,
                      builder: (context, _) {
                        final checkT = ((_ctrl.value - 0.06) / 0.28).clamp(
                          0.0,
                          1.0,
                        );
                        final pulseT = ((_ctrl.value - 0.15) / 0.45).clamp(
                          0.0,
                          1.0,
                        );
                        return CustomPaint(
                          painter: _CheckHaloPainter(
                            checkProgress: Curves.easeOutCubic.transform(
                              checkT,
                            ),
                            pulseProgress: pulseT,
                            accent: p.success,
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '完成本篇精读！',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      color: p.inkPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    widget.articleTitle,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.4,
                      color: p.inkSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  // Streak + stats row
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceElevated,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        _statCol('连续打卡', '${widget.streakDays} 天', p.accent, p),
                        _divider(p),
                        _statCol(
                          '本篇用时',
                          _formatDuration(widget.readSeconds),
                          p.inkPrimary,
                          p,
                        ),
                        _divider(p),
                        _statCol(
                          '收藏生词',
                          '${widget.wordsCollected} 词',
                          p.success,
                          p,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          key: const Key('celebration_close_btn'),
                          onPressed: () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            side: BorderSide(color: p.border),
                            foregroundColor: p.inkPrimary,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(13),
                            ),
                          ),
                          child: const Text(
                            '留在本页',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      if (widget.hasNextArticle &&
                          widget.onNextArticle != null) ...[
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            key: const Key('celebration_next_btn'),
                            onPressed: () {
                              Navigator.of(context).pop();
                              widget.onNextArticle!();
                            },
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              backgroundColor: p.accent,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(13),
                              ),
                            ),
                            child: const Text(
                              '读下一篇',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statCol(String label, String value, Color valColor, LexiPalette p) {
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: valColor,
            ),
          ),
          const SizedBox(height: 3),
          Text(label, style: TextStyle(fontSize: 11.5, color: p.inkMuted)),
        ],
      ),
    );
  }

  Widget _divider(LexiPalette p) {
    return Container(width: 1, height: 28, color: p.border);
  }
}

class _ConfettiParticle {
  const _ConfettiParticle({
    required this.vx,
    required this.vy,
    required this.size,
    required this.spin,
    required this.color,
    required this.isCircle,
  });

  final double vx;
  final double vy;
  final double size;
  final double spin;
  final Color color;
  final bool isCircle;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter({required this.t, required this.particles});

  final double t;
  final List<_ConfettiParticle> particles;

  @override
  void paint(Canvas canvas, Size size) {
    if (t <= 0.0 || t >= 1.0) return;
    final origin = Offset(size.width / 2, size.height * 0.42);
    final sec = t * 2.4;
    const gravity = 460.0;
    final alpha = t < 0.72 ? 1.0 : ((1.0 - t) / 0.28).clamp(0.0, 1.0);

    for (final p in particles) {
      // Exponential air drag approximation for natural confetti flutter
      final drag = 1.0 - math.exp(-sec * 1.45);
      final x = origin.dx + p.vx * drag * 0.78;
      final y =
          origin.dy + p.vy * drag * 0.65 + 0.5 * gravity * sec * sec * 0.42;

      final paint = Paint()..color = p.color.withValues(alpha: alpha);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(p.spin * sec);
      if (p.isCircle) {
        canvas.drawCircle(Offset.zero, p.size * 0.45, paint);
      } else {
        final tumble = math.cos(sec * 7 + p.spin).abs().clamp(0.25, 1.0);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: p.size * 1.35,
              height: p.size * 0.65 * tumble,
            ),
            const Radius.circular(2),
          ),
          paint,
        );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter old) => old.t != t;
}

class _CheckHaloPainter extends CustomPainter {
  _CheckHaloPainter({
    required this.checkProgress,
    required this.pulseProgress,
    required this.accent,
  });

  final double checkProgress;
  final double pulseProgress;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = size.width * 0.36;

    // Expanding streak pulse halo
    if (pulseProgress > 0 && pulseProgress < 1) {
      final haloPaint = Paint()
        ..color = accent.withValues(alpha: (1 - pulseProgress) * 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 * (1 - pulseProgress * 0.5);
      canvas.drawCircle(center, baseR + pulseProgress * 18, haloPaint);
    }

    // Filled circular badge
    canvas.drawCircle(
      center,
      baseR,
      Paint()..color = accent.withValues(alpha: 0.14),
    );
    canvas.drawCircle(
      center,
      baseR,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );

    // PathMetric animated checkmark
    if (checkProgress > 0) {
      final path = Path()
        ..moveTo(center.dx - 12, center.dy + 1)
        ..lineTo(center.dx - 3, center.dy + 10)
        ..lineTo(center.dx + 14, center.dy - 9);
      final metrics = path.computeMetrics().first;
      final extracted = metrics.extractPath(0, metrics.length * checkProgress);
      canvas.drawPath(
        extracted,
        Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CheckHaloPainter old) {
    return old.checkProgress != checkProgress ||
        old.pulseProgress != pulseProgress;
  }
}
