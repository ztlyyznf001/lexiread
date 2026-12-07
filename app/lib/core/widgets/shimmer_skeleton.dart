import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// Pure GPU ShaderMask Shimmer effect — zero extra package dependency,
/// theme-aware across Light / Sepia / Dark modes.
class LexiShimmer extends StatefulWidget {
  const LexiShimmer({
    super.key,
    required this.child,
    required this.palette,
  });

  final Widget child;
  final LexiPalette palette;

  @override
  State<LexiShimmer> createState() => _LexiShimmerState();
}

class _LexiShimmerState extends State<LexiShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1350),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.palette.surfaceElevated;
    final highlight = widget.palette.brightness == Brightness.dark
        ? const Color(0xFF334155)
        : Colors.white.withValues(alpha: 0.9);

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final slide = (_ctrl.value * 2.4) - 1.2;
        return ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) {
            return LinearGradient(
              begin: Alignment(slide - 0.5, -0.2),
              end: Alignment(slide + 0.5, 0.2),
              colors: [base, highlight, base],
              stops: const [0.15, 0.5, 0.85],
            ).createShader(bounds);
          },
          child: child,
        );
      },
      child: widget.child,
    );
  }
}

/// Editorial article card skeleton shown during initial load / filter refresh.
class ArticleListSkeleton extends StatelessWidget {
  const ArticleListSkeleton({
    super.key,
    required this.palette,
    this.itemCount = 4,
  });

  final LexiPalette palette;
  final int itemCount;

  @override
  Widget build(BuildContext context) {
    return LexiShimmer(
      palette: palette,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
        physics: const NeverScrollableScrollPhysics(),
        itemCount: itemCount,
        separatorBuilder: (_, _) => const SizedBox(height: 16),
        itemBuilder: (context, index) {
          return Container(
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: palette.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 164,
                  width: double.infinity,
                  color: palette.surfaceElevated,
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _bone(64, 22, radius: 8),
                          const SizedBox(width: 8),
                          _bone(54, 22, radius: 8),
                          const Spacer(),
                          _bone(26, 26, radius: 13),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _bone(double.infinity, 20, radius: 6),
                      const SizedBox(height: 8),
                      _bone(220, 18, radius: 6),
                      const SizedBox(height: 12),
                      _bone(double.infinity, 13, radius: 6),
                      const SizedBox(height: 6),
                      _bone(260, 13, radius: 6),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _bone(double width, double height, {double radius = 8}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}
