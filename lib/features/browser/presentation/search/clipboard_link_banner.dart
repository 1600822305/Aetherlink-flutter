import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/presentation/theme/browser_palette.dart';

/// 剪贴板里有链接时显示的浅蓝条：「前往」直接打开。剪贴板为空或不像链接时
/// 不占位。只在打开搜索时读一次剪贴板。
class ClipboardLinkBanner extends StatefulWidget {
  const ClipboardLinkBanner({super.key, required this.onOpen});

  final ValueChanged<String> onOpen;

  @override
  State<ClipboardLinkBanner> createState() => _ClipboardLinkBannerState();
}

class _ClipboardLinkBannerState extends State<ClipboardLinkBanner> {
  static final _link = RegExp(
    r'^(https?://)?[\w-]+(\.[\w-]+)+(:\d+)?([/?#]\S*)?$',
  );
  String? _text;

  @override
  void initState() {
    super.initState();
    Clipboard.getData(Clipboard.kTextPlain).then((data) {
      final text = data?.text?.trim() ?? '';
      if (mounted && text.length < 2048 && _link.hasMatch(text)) {
        setState(() => _text = text);
      }
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    final text = _text;
    if (text == null) return const SizedBox.shrink();
    final p = BrowserPalette.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Material(
        color: p.accentSoft,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => widget.onOpen(text),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(LucideIcons.clipboard, size: 16, color: p.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: p.textSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '前往',
                  style: TextStyle(
                    fontSize: 13,
                    color: p.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
