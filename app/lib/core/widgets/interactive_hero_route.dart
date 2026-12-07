import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Custom shared-element [PageRoute] supporting:
/// 1. Smooth `Hero` cover + headline flights (with corner-radius & typography continuity).
/// 2. Interactive right-swipe back gesture tracking thumb position 1:1 with live scale,
///    dynamic rounded corners, momentum glide handoff, and underlying page parallax reveal.
/// 3. Physics-driven `SpringSimulation` cancel bounce when released below commit threshold.
class InteractiveHeroPageRoute<T> extends PageRoute<T> {
  InteractiveHeroPageRoute({required this.builder, super.settings});

  /// Shared depth [0.0..1.0] driving real-time parallax scale/offset on the underlying page
  /// ([RouteParallaxUnderlay]). `0.0` = underlying page fully active, `1.0` = reader fully open.
  static final ValueNotifier<double> underlayDepth = ValueNotifier<double>(0.0);
  static final List<InteractiveHeroPageRoute<dynamic>> _activeRoutes = [];
  static bool _recomputeScheduled = false;

  final WidgetBuilder builder;

  final ValueNotifier<double> _dragProgress = ValueNotifier<double>(0.0);
  bool _listenersAttached = false;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 400);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 340);

  double get _currentCoverage {
    final animVal = animation?.value ?? 0.0;
    return (animVal * (1.0 - _dragProgress.value)).clamp(0.0, 1.0);
  }

  static void _recomputeUnderlayDepth() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (!_recomputeScheduled) {
        _recomputeScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _recomputeScheduled = false;
          _recomputeUnderlayDepth();
        });
      }
      return;
    }

    double maxDepth = 0.0;
    for (final route in _activeRoutes) {
      final d = route._currentCoverage;
      if (d > maxDepth) maxDepth = d;
    }
    if ((underlayDepth.value - maxDepth).abs() >= 0.001 ||
        maxDepth == 0.0 ||
        maxDepth == 1.0) {
      underlayDepth.value = maxDepth;
    }
  }

  void _ensureListenersAttached() {
    if (_listenersAttached) return;
    _listenersAttached = true;
    if (!_activeRoutes.contains(this)) {
      _activeRoutes.add(this);
    }
    animation?.addListener(_recomputeUnderlayDepth);
    _dragProgress.addListener(_recomputeUnderlayDepth);
  }

  @override
  void install() {
    super.install();
    _ensureListenersAttached();
  }

  @override
  void dispose() {
    animation?.removeListener(_recomputeUnderlayDepth);
    _dragProgress.removeListener(_recomputeUnderlayDepth);
    _activeRoutes.remove(this);
    _recomputeUnderlayDepth();
    _dragProgress.dispose();
    super.dispose();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _InteractiveSwipeBackWrapper(
      dragProgress: _dragProgress,
      reverseDuration: reverseTransitionDuration,
      onDismiss: () {
        if (navigator != null && isCurrent) {
          navigator!.pop();
        }
      },
      child: builder(context),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final merged = Listenable.merge([curved, _dragProgress]);

    return AnimatedBuilder(
      animation: merged,
      builder: (context, fadeChild) {
        final drag = _dragProgress.value;
        final effectiveOpacity = (curved.value * (1.0 - drag)).clamp(0.0, 1.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            // Translucent dimming backdrop that animates on push/pop & lightens 1:1 on swipe
            IgnorePointer(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.34 * effectiveOpacity),
              ),
            ),
            fadeChild!,
          ],
        );
      },
      child: FadeTransition(
        opacity: Tween<double>(begin: 0.0, end: 1.0).animate(
          CurvedAnimation(
            parent: animation,
            curve: const Interval(0.0, 0.55, curve: Curves.easeOut),
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Wraps an underlying page (e.g., [HomeShell]) so it subtly scales (`0.96 -> 1.0`)
/// and shifts (`-14px -> 0`) 1:1 with any covering [InteractiveHeroPageRoute] push,
/// pop, or interactive right-swipe back gesture. Zero-overhead pass-through when idle.
class RouteParallaxUnderlay extends StatelessWidget {
  const RouteParallaxUnderlay({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: InteractiveHeroPageRoute.underlayDepth,
      builder: (context, depth, cachedChild) {
        if (depth <= 0.001) {
          return cachedChild!;
        }
        final scale = 1.0 - (depth * 0.04);
        final dx = -14.0 * depth;
        return Transform.translate(
          offset: Offset(dx, 0),
          child: Transform.scale(
            scale: scale,
            alignment: Alignment.center,
            child: cachedChild,
          ),
        );
      },
      child: child,
    );
  }
}

class _InteractiveSwipeBackWrapper extends StatefulWidget {
  const _InteractiveSwipeBackWrapper({
    required this.dragProgress,
    required this.reverseDuration,
    required this.onDismiss,
    required this.child,
  });

  final ValueNotifier<double> dragProgress;
  final Duration reverseDuration;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  State<_InteractiveSwipeBackWrapper> createState() =>
      _InteractiveSwipeBackWrapperState();
}

class _InteractiveSwipeBackWrapperState
    extends State<_InteractiveSwipeBackWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _springCtrl;
  bool _isDragging = false;
  bool _didCrossCommitThreshold = false;
  bool _dismissing = false;

  static const double _commitFraction = 0.30;
  static const double _commitVelocityPxPerSec = 700.0;

  @override
  void initState() {
    super.initState();
    _springCtrl = AnimationController.unbounded(vsync: this, value: 0.0)
      ..addListener(() {
        widget.dragProgress.value = _springCtrl.value.clamp(0.0, 1.0);
      });
  }

  @override
  void dispose() {
    _springCtrl.dispose();
    super.dispose();
  }

  void _onDragStart(DragStartDetails details) {
    if (_dismissing) return;
    _springCtrl.stop();
    _isDragging = true;
    _didCrossCommitThreshold = false;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || _dismissing) return;
    final width = MediaQuery.sizeOf(context).width;
    if (width <= 0) return;
    final next = (_springCtrl.value + details.primaryDelta! / width).clamp(
      0.0,
      1.0,
    );
    _springCtrl.value = next;

    // Tactile tick when crossing the dismiss threshold
    if (!_didCrossCommitThreshold && next >= _commitFraction) {
      _didCrossCommitThreshold = true;
      HapticFeedback.selectionClick();
    } else if (_didCrossCommitThreshold && next < _commitFraction) {
      _didCrossCommitThreshold = false;
    }
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_isDragging || _dismissing) return;
    _isDragging = false;
    final width = MediaQuery.sizeOf(context).width;
    final vx = details.velocity.pixelsPerSecond.dx;
    final current = _springCtrl.value;

    final shouldDismiss =
        current >= _commitFraction ||
        (vx >= _commitVelocityPxPerSec && current > 0.06);

    if (shouldDismiss) {
      _dismissing = true;
      HapticFeedback.lightImpact();
      // Trigger pop first so Hero captures the exact thumb-released screen rect,
      // then glide the remaining page surface smoothly off-screen along swipe momentum.
      widget.onDismiss();
      _springCtrl.animateTo(
        1.0,
        duration: widget.reverseDuration,
        curve: Curves.easeOutCubic,
      );
    } else {
      // Mid-gesture cancel: smooth physical spring bounce back to origin (0.0)
      const spring = SpringDescription(
        mass: 1.0,
        stiffness: 420.0,
        damping: 32.0,
      );
      final normalizedVelocity = width > 0 ? vx / width : 0.0;
      final simulation = SpringSimulation(
        spring,
        current,
        0.0,
        normalizedVelocity,
      );
      _springCtrl.animateWith(simulation);
    }
  }

  void _onDragCancel() {
    if (!_isDragging || _dismissing) return;
    _isDragging = false;
    const spring = SpringDescription(
      mass: 1.0,
      stiffness: 420.0,
      damping: 32.0,
    );
    _springCtrl.animateWith(
      SpringSimulation(spring, _springCtrl.value, 0.0, 0.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      child: AnimatedBuilder(
        animation: _springCtrl,
        builder: (context, child) {
          final progress = _springCtrl.value.clamp(0.0, 1.0);
          final width = MediaQuery.sizeOf(context).width;
          final dx = progress * width * 0.92;
          final scale = 1.0 - (progress * 0.065);
          final radius = progress * 28.0;

          if (progress == 0.0) {
            return child!;
          }

          return Transform.translate(
            offset: Offset(dx, 0),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.centerRight,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: 0.24 * (1 - progress * 0.5),
                      ),
                      blurRadius: 28,
                      offset: const Offset(-6, 0),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: child,
                ),
              ),
            ),
          );
        },
        child: RepaintBoundary(child: widget.child),
      ),
    );
  }
}

/// Shared Hero shuttle helper for headlines: prevents yellow underline flash and
/// cleanly interpolates headline typography between card and reader header.
Widget articleTitleHeroShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection flightDirection,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final toHero = toHeroContext.widget as Hero;
  return Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle.merge(
      style: const TextStyle(decoration: TextDecoration.none),
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: toHero.child,
      ),
    ),
  );
}
