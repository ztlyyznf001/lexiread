import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../core/db/models.dart';

/// Editorial share excerpt sheet that copies a formatted quote card & emits `article_share`.
class ShareExcerptSheet extends StatelessWidget {
  const ShareExcerptSheet({
    super.key,
    required this.article,
    required this.palette,
    required this.onShared,
  });

  final Article article;
  final LexiPalette palette;
  final void Function(String channel, int quoteLength) onShared;

  static Future<void> show(
    BuildContext context, {
    required Article article,
    required LexiPalette palette,
    required void Function(String channel, int quoteLength) onShared,
  }) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => ShareExcerptSheet(
        article: article,
        palette: palette,
        onShared: onShared,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final excerpt = article.paragraphs.isNotEmpty
        ? article.paragraphs.first
        : article.summary;
    final shareText =
        '“$excerpt”\n\n—— ${article.title} (${article.author}) · via LexiRead';

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: palette.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '分享阅读摘录',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: palette.inkPrimary,
              ),
            ),
            const SizedBox(height: 14),
            // Magazine quote preview card
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: palette.background,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: palette.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.format_quote_rounded,
                    size: 26,
                    color: palette.accent,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    excerpt,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: palette.inkPrimary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '— ${article.title} · ${article.author}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: shareText));
                      HapticFeedback.mediumImpact();
                      onShared('clipboard_quote', shareText.length);
                      if (context.mounted) {
                        Navigator.of(context).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制英文摘录卡片文案')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('复制摘录'),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.accent,
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: shareText));
                      HapticFeedback.lightImpact();
                      onShared('poster_link', shareText.length);
                      if (context.mounted) {
                        Navigator.of(context).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('摘录海报链接已生成并复制')),
                        );
                      }
                    },
                    icon: const Icon(Icons.ios_share_rounded, size: 18),
                    label: const Text('分享卡片'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: palette.inkPrimary,
                      side: BorderSide(color: palette.border),
                      padding: const EdgeInsets.symmetric(vertical: 13),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(13),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
