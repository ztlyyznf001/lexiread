import 'package:flutter/material.dart';

/// Reading surface themes: System Auto, Editorial Paper Light, Warm Eye-Care Sepia, and Deep Ink Dark.
enum ReaderThemeMode {
  system('system', '跟随系统'),
  light('light', '日间纸感'),
  sepia('sepia', '护眼暖黄'),
  dark('dark', '夜间深色');

  const ReaderThemeMode(this.key, this.label);
  final String key;
  final String label;

  static ReaderThemeMode fromKey(String? key) {
    return ReaderThemeMode.values.firstWhere(
      (mode) => mode.key == key,
      orElse: () => ReaderThemeMode.light,
    );
  }
}

/// Reading typography & surface preferences persisted locally.
class ReaderPreferences {
  const ReaderPreferences({
    this.fontSize = 18.0,
    this.lineHeight = 1.72,
    this.themeMode = ReaderThemeMode.light,
  });

  final double fontSize;
  final double lineHeight;
  final ReaderThemeMode themeMode;

  ReaderPreferences copyWith({
    double? fontSize,
    double? lineHeight,
    ReaderThemeMode? themeMode,
  }) {
    return ReaderPreferences(
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      themeMode: themeMode ?? this.themeMode,
    );
  }
}

/// Editorial visual palette tokens for a specific reading theme.
class LexiPalette {
  const LexiPalette({
    required this.brightness,
    required this.background,
    required this.surface,
    required this.surfaceElevated,
    required this.inkPrimary,
    required this.inkSecondary,
    required this.inkMuted,
    required this.border,
    required this.accent,
    required this.accentSoft,
    required this.highlightBg,
    required this.highlightBorder,
    required this.success,
    required this.warning,
    required this.danger,
  });

  final Brightness brightness;
  final Color background;
  final Color surface;
  final Color surfaceElevated;
  final Color inkPrimary;
  final Color inkSecondary;
  final Color inkMuted;
  final Color border;
  final Color accent;
  final Color accentSoft;
  final Color highlightBg;
  final Color highlightBorder;
  final Color success;
  final Color warning;
  final Color danger;

  static const light = LexiPalette(
    brightness: Brightness.light,
    background: Color(0xFFFAF8F3), // Editorial uncoated paper
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFF3EFE6),
    inkPrimary: Color(0xFF18202C),
    inkSecondary: Color(0xFF475467),
    inkMuted: Color(0xFF838F9F),
    border: Color(0xFFE6DFD2),
    accent: Color(0xFFC2410C), // Editorial vermilion terracotta
    accentSoft: Color(0xFFFFEDE5),
    highlightBg: Color(0xFFFEF3C7),
    highlightBorder: Color(0xFFF59E0B),
    success: Color(0xFF0F766E),
    warning: Color(0xFFD97706),
    danger: Color(0xFFDC2626),
  );

  static const sepia = LexiPalette(
    brightness: Brightness.light,
    background: Color(0xFFF4ECD8), // Eye-care warm parchment
    surface: Color(0xFFFBF5E6),
    surfaceElevated: Color(0xFFEADEC4),
    inkPrimary: Color(0xFF2D241B),
    inkSecondary: Color(0xFF5D4D3C),
    inkMuted: Color(0xFF8C7A66),
    border: Color(0xFFDDD0B6),
    accent: Color(0xFFB45309),
    accentSoft: Color(0xFFF3E2C0),
    highlightBg: Color(0xFFFDE68A),
    highlightBorder: Color(0xFFD97706),
    success: Color(0xFF15803D),
    warning: Color(0xFFB45309),
    danger: Color(0xFFB91C1C),
  );

  static const dark = LexiPalette(
    brightness: Brightness.dark,
    background: Color(0xFF10141B), // Deep ink obsidian
    surface: Color(0xFF181E28),
    surfaceElevated: Color(0xFF222A38),
    inkPrimary: Color(0xFFEAF0F6),
    inkSecondary: Color(0xFFA7B4C5),
    inkMuted: Color(0xFF6F7E93),
    border: Color(0xFF293345),
    accent: Color(0xFFF97316),
    accentSoft: Color(0xFF3A2417),
    highlightBg: Color(0xFF423217),
    highlightBorder: Color(0xFFF59E0B),
    success: Color(0xFF2DD4BF),
    warning: Color(0xFFFBBF24),
    danger: Color(0xFFF87171),
  );

  static LexiPalette ofMode(
    ReaderThemeMode mode, {
    Brightness platformBrightness = Brightness.light,
  }) {
    switch (mode) {
      case ReaderThemeMode.system:
        return platformBrightness == Brightness.dark ? dark : light;
      case ReaderThemeMode.light:
        return light;
      case ReaderThemeMode.sepia:
        return sepia;
      case ReaderThemeMode.dark:
        return dark;
    }
  }

  /// Resolves [mode] against the live OS platform brightness via [MediaQuery].
  static LexiPalette of(BuildContext context, ReaderThemeMode mode) {
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    return ofMode(mode, platformBrightness: platformBrightness);
  }
}

/// Category color tokens for crisp visual scanning.
class CategoryMeta {
  const CategoryMeta({
    required this.key,
    required this.label,
    required this.enLabel,
    required this.color,
  });

  final String key;
  final String label;
  final String enLabel;
  final Color color;

  static const all = CategoryMeta(
    key: 'all',
    label: '全部',
    enLabel: 'All',
    color: Color(0xFF18202C),
  );

  static const items = <CategoryMeta>[
    all,
    CategoryMeta(
      key: 'tech',
      label: '科技',
      enLabel: 'Tech',
      color: Color(0xFF1D4ED8),
    ),
    CategoryMeta(
      key: 'business',
      label: '商业',
      enLabel: 'Business',
      color: Color(0xFF047857),
    ),
    CategoryMeta(
      key: 'culture',
      label: '文化',
      enLabel: 'Culture',
      color: Color(0xFFB45309),
    ),
    CategoryMeta(
      key: 'daily',
      label: '日常',
      enLabel: 'Daily',
      color: Color(0xFF0F766E),
    ),
  ];

  static CategoryMeta byKey(String key) {
    return items.firstWhere((e) => e.key == key, orElse: () => all);
  }
}

class DifficultyMeta {
  const DifficultyMeta({
    required this.code,
    required this.label,
    required this.color,
  });

  final String code;
  final String label;
  final Color color;

  static const items = <DifficultyMeta>[
    DifficultyMeta(code: 'all', label: '全部难度', color: Color(0xFF475467)),
    DifficultyMeta(code: 'A2', label: 'A2 入门', color: Color(0xFF0D9488)),
    DifficultyMeta(code: 'B1', label: 'B1 进阶', color: Color(0xFF2563EB)),
    DifficultyMeta(code: 'B2', label: 'B2 熟练', color: Color(0xFFD97706)),
    DifficultyMeta(code: 'C1', label: 'C1 高阶', color: Color(0xFFBE123C)),
  ];

  static DifficultyMeta byCode(String code) {
    return items.firstWhere(
      (e) => e.code.toUpperCase() == code.toUpperCase(),
      orElse: () => items[2],
    );
  }
}

ThemeData buildAppTheme(
  ReaderThemeMode mode, {
  Brightness platformBrightness = Brightness.light,
}) {
  final p = LexiPalette.ofMode(mode, platformBrightness: platformBrightness);
  final base = ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    scaffoldBackgroundColor: p.background,
    colorScheme: ColorScheme(
      brightness: p.brightness,
      primary: p.accent,
      onPrimary: Colors.white,
      secondary: p.success,
      onSecondary: Colors.white,
      error: p.danger,
      onError: Colors.white,
      surface: p.surface,
      onSurface: p.inkPrimary,
      outline: p.border,
      surfaceContainerHighest: p.surfaceElevated,
    ),
    dividerColor: p.border,
    cardColor: p.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: p.background,
      foregroundColor: p.inkPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: p.inkPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.accent, width: 1.6),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.inkPrimary,
      contentTextStyle: TextStyle(color: p.background, fontSize: 13),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
  return base;
}
