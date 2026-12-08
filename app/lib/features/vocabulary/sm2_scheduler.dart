import 'dart:math' as math;

/// Four-grade user recall self-assessment used in SM-2 spaced repetition.
enum Sm2Rating {
  again(0, 'again', '忘记', '重来'),
  hard(3, 'hard', '模糊', '较难'),
  good(4, 'good', '认识', '正常'),
  easy(5, 'easy', '熟练', '轻松');

  const Sm2Rating(this.quality, this.wireName, this.label, this.shortHint);
  final int quality;
  final String wireName;
  final String label;
  final String shortHint;
}

/// Output of a single SM-2 review computation.
class Sm2ScheduleResult {
  const Sm2ScheduleResult({
    required this.easeFactor,
    required this.intervalDays,
    required this.reviewCount,
    required this.nextReviewAt,
    required this.intervalLabel,
  });

  final double easeFactor;
  final int intervalDays;
  final int reviewCount;
  final int nextReviewAt;
  final String intervalLabel;
}

/// Deterministic SM-2 spaced repetition engine tuned for vocabulary flashcards.
///
/// Guarantees:
/// - `easeFactor` stays bounded within `[1.3, 3.0]`
/// - `again` resets review streak and schedules a 10-minute short-term re-test
/// - `hard` / `good` / `easy` expand intervals progressively (`1d -> 6d -> interval * EF`)
class Sm2Scheduler {
  static const double defaultEaseFactor = 2.5;
  static const double minEaseFactor = 1.3;
  static const double maxEaseFactor = 3.0;

  static Sm2ScheduleResult schedule({
    required double easeFactor,
    required int intervalDays,
    required int reviewCount,
    required Sm2Rating rating,
    DateTime? now,
  }) {
    final currentTime = now ?? DateTime.now();
    final safeEase = easeFactor.clamp(minEaseFactor, maxEaseFactor);

    switch (rating) {
      case Sm2Rating.again:
        final nextEase = math.max(minEaseFactor, safeEase - 0.20);
        final nextAt = currentTime
            .add(const Duration(minutes: 10))
            .millisecondsSinceEpoch;
        return Sm2ScheduleResult(
          easeFactor: _round2(nextEase),
          intervalDays: 0,
          reviewCount: 0,
          nextReviewAt: nextAt,
          intervalLabel: '10 分钟',
        );

      case Sm2Rating.hard:
        final nextEase = math.max(minEaseFactor, safeEase - 0.15);
        final nextCount = math.max(1, reviewCount + 1);
        final nextDays = intervalDays <= 0
            ? 1
            : math.max(1, (intervalDays * 1.2).round());
        return Sm2ScheduleResult(
          easeFactor: _round2(nextEase),
          intervalDays: nextDays,
          reviewCount: nextCount,
          nextReviewAt: currentTime
              .add(Duration(days: nextDays))
              .millisecondsSinceEpoch,
          intervalLabel: formatIntervalDays(nextDays),
        );

      case Sm2Rating.good:
        final nextCount = reviewCount + 1;
        final int nextDays;
        if (nextCount == 1) {
          nextDays = 1;
        } else if (nextCount == 2) {
          nextDays = 6;
        } else {
          nextDays = math.max(
            intervalDays + 1,
            (math.max(1, intervalDays) * safeEase).round(),
          );
        }
        return Sm2ScheduleResult(
          easeFactor: _round2(safeEase),
          intervalDays: nextDays,
          reviewCount: nextCount,
          nextReviewAt: currentTime
              .add(Duration(days: nextDays))
              .millisecondsSinceEpoch,
          intervalLabel: formatIntervalDays(nextDays),
        );

      case Sm2Rating.easy:
        final nextEase = math.min(maxEaseFactor, safeEase + 0.15);
        final nextCount = reviewCount + 1;
        final int nextDays;
        if (nextCount == 1) {
          nextDays = 4;
        } else if (nextCount == 2) {
          nextDays = 10;
        } else {
          nextDays = math.max(
            intervalDays + 2,
            (math.max(1, intervalDays) * nextEase * 1.3).round(),
          );
        }
        return Sm2ScheduleResult(
          easeFactor: _round2(nextEase),
          intervalDays: nextDays,
          reviewCount: nextCount,
          nextReviewAt: currentTime
              .add(Duration(days: nextDays))
              .millisecondsSinceEpoch,
          intervalLabel: formatIntervalDays(nextDays),
        );
    }
  }

  static String formatIntervalDays(int days) {
    if (days <= 0) return '10 分钟';
    if (days < 30) return '$days 天';
    final months = (days / 30.0).toStringAsFixed(1);
    return '$months 个月';
  }

  static double _round2(double v) => (v * 100).round() / 100.0;
}
