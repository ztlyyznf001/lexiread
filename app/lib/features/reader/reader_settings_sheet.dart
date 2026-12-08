import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';

/// Reader typography & theme customization bottom sheet:
/// Font size (15–24sp), Line height (1.45–2.0), and Light / Sepia / Dark themes.
class ReaderSettingsSheet extends ConsumerWidget {
  const ReaderSettingsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const ReaderSettingsSheet(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(readerPreferencesProvider);
    final notifier = ref.read(readerPreferencesProvider.notifier);
    final p = LexiPalette.of(context, prefs.themeMode);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: p.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              '阅读排版与主题',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: p.inkPrimary,
              ),
            ),
            const SizedBox(height: 18),

            // Font size control
            Row(
              children: [
                Text(
                  '字号',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: p.inkSecondary,
                  ),
                ),
                const Spacer(),
                Text(
                  '${prefs.fontSize.round()} pt',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ],
            ),
            Slider(
              key: const Key('reader_fontsize_slider'),
              value: prefs.fontSize,
              min: 15,
              max: 24,
              divisions: 9,
              activeColor: p.accent,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                notifier.setFontSize(v);
              },
            ),

            // Line height control
            Row(
              children: [
                Text(
                  '行距',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: p.inkSecondary,
                  ),
                ),
                const Spacer(),
                Text(
                  '${prefs.lineHeight.toStringAsFixed(2)}×',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: p.accent,
                  ),
                ),
              ],
            ),
            Slider(
              key: const Key('reader_lineheight_slider'),
              value: prefs.lineHeight,
              min: 1.45,
              max: 2.0,
              divisions: 11,
              activeColor: p.accent,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                notifier.setLineHeight(v);
              },
            ),
            const SizedBox(height: 12),

            // Theme mode cards (System / Light / Sepia / Dark)
            Text(
              '阅读主题',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: p.inkSecondary,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: ReaderThemeMode.values.map((mode) {
                final isSystem = mode == ReaderThemeMode.system;
                final sample = isSystem
                    ? LexiPalette.of(context, ReaderThemeMode.system)
                    : LexiPalette.ofMode(mode);
                final selected = prefs.themeMode == mode;
                return Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: mode == ReaderThemeMode.dark ? 0 : 8,
                    ),
                    child: GestureDetector(
                      key: Key('theme_option_${mode.key}'),
                      onTap: () {
                        HapticFeedback.mediumImpact();
                        notifier.setThemeMode(mode);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 4,
                        ),
                        decoration: BoxDecoration(
                          color: sample.background,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected ? p.accent : sample.border,
                            width: selected ? 2.2 : 1.0,
                          ),
                        ),
                        child: Column(
                          children: [
                            if (isSystem)
                              Icon(
                                Icons.brightness_auto_rounded,
                                size: 22,
                                color: sample.inkPrimary,
                              )
                            else
                              Text(
                                'Aa',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: sample.inkPrimary,
                                ),
                              ),
                            const SizedBox(height: 4),
                            Text(
                              mode.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: sample.inkSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }
}
