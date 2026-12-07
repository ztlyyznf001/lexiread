import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';

/// Elastic sliding indicator tab bar for article categories (`全部 / 科技 / 商业 / 文化 / 日常`).
class ElasticCategoryBar extends StatelessWidget {
  const ElasticCategoryBar({
    super.key,
    required this.categories,
    required this.selectedKey,
    required this.palette,
    required this.onSelected,
  });

  final List<CategoryMeta> categories;
  final String selectedKey;
  final LexiPalette palette;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final selectedIndex = categories
        .indexWhere((c) => c.key == selectedKey)
        .clamp(0, categories.length - 1);

    return Container(
      height: 44,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: palette.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = constraints.maxWidth / categories.length;
          return Stack(
            children: [
              // Elastic sliding active pill
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOutBack,
                left: selectedIndex * itemWidth,
                top: 0,
                bottom: 0,
                width: itemWidth,
                child: Container(
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.07),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: categories.map((cat) {
                  final isSelected = cat.key == selectedKey;
                  return Expanded(
                    child: GestureDetector(
                      key: Key('cat_tab_${cat.key}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        if (!isSelected) {
                          HapticFeedback.selectionClick();
                          onSelected(cat.key);
                        }
                      },
                      child: Center(
                        child: AnimatedDefaultTextStyle(
                          duration: const Duration(milliseconds: 220),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected
                                ? palette.inkPrimary
                                : palette.inkSecondary,
                          ),
                          child: Text(cat.label),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          );
        },
      ),
    );
  }
}

class BottomNavItemData {
  const BottomNavItemData({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.keyName,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String keyName;
}

/// Editorial bottom navigation bar with elastic sliding active highlight pill.
class ElasticBottomNavBar extends StatelessWidget {
  const ElasticBottomNavBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.palette,
    required this.onTap,
    this.badgeCount = 0,
  });

  final List<BottomNavItemData> items;
  final int currentIndex;
  final LexiPalette palette;
  final ValueChanged<int> onTap;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: palette.surface.withValues(alpha: 0.96),
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: SizedBox(
            height: 54,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final itemWidth = constraints.maxWidth / items.length;
                return Stack(
                  children: [
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutBack,
                      left: currentIndex * itemWidth + 6,
                      top: 2,
                      bottom: 2,
                      width: itemWidth - 12,
                      child: Container(
                        decoration: BoxDecoration(
                          color: palette.accentSoft,
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                    Row(
                      children: List.generate(items.length, (i) {
                        final item = items[i];
                        final active = i == currentIndex;
                        return Expanded(
                          child: GestureDetector(
                            key: Key('nav_${item.keyName}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              if (!active) {
                                HapticFeedback.selectionClick();
                                onTap(i);
                              }
                            },
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    AnimatedScale(
                                      scale: active ? 1.08 : 1.0,
                                      duration: const Duration(
                                        milliseconds: 220,
                                      ),
                                      curve: Curves.easeOutBack,
                                      child: Icon(
                                        active ? item.activeIcon : item.icon,
                                        size: 22,
                                        color: active
                                            ? palette.accent
                                            : palette.inkMuted,
                                      ),
                                    ),
                                    if (i == 1 && badgeCount > 0)
                                      Positioned(
                                        right: -10,
                                        top: -4,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: palette.accent,
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                          child: Text(
                                            badgeCount > 99
                                                ? '99+'
                                                : '$badgeCount',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  item.label,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: active
                                        ? palette.accent
                                        : palette.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
