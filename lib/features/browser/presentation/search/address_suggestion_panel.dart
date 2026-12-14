import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/features/browser/application/browser_address_controller.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';

/// 地址栏获得焦点时覆盖在网页上的联想面板：直达/搜索、粘贴并前往、
/// 书签与历史联想。
class AddressSuggestionPanel extends StatelessWidget {
  const AddressSuggestionPanel({
    super.key,
    required this.controller,
    required this.input,
    required this.onOpen,
    required this.onDismiss,
    required this.isWatching,
    required this.currentUrl,
  });

  final BrowserAddressController controller;
  final TextEditingController input;
  final ValueChanged<String> onOpen;
  final VoidCallback onDismiss;
  final bool isWatching;
  final String? currentUrl;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return TextFieldTapRegion(
      child: Material(
        color: cs.surface,
        child: ValueListenableBuilder(
          valueListenable: input,
          builder: (context, value, _) {
            final query = value.text.trim();
            final items = controller.suggestions(
              query == currentUrl ? '' : query,
            );
            return ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              children: [
                if (isWatching)
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      '将在新标签中打开，不打断智能体',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (query.isNotEmpty)
                  ListTile(
                    tileColor: cs.secondaryContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    leading: const Icon(LucideIcons.arrowUpRight),
                    title: Text(
                      query,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => onOpen(query),
                  ),
                ListTile(
                  leading: const Icon(LucideIcons.clipboardPaste, size: 19),
                  title: const Text('粘贴并前往'),
                  onTap: () async {
                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                    if (!context.mounted) return;
                    final text = data?.text?.trim() ?? '';
                    if (text.isEmpty) {
                      AppToast.info(context, '剪贴板中没有文字');
                      return;
                    }
                    onOpen(text);
                  },
                  trailing: IconButton(
                    icon: const Icon(LucideIcons.x),
                    tooltip: '取消编辑',
                    onPressed: onDismiss,
                  ),
                ),
                for (final item in items)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      item.isBookmark ? LucideIcons.star : LucideIcons.history,
                      size: 18,
                      color: cs.primary,
                    ),
                    title: Text(
                      item.title.isEmpty ? item.url : item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: item.title.isEmpty
                        ? null
                        : Text(
                            item.url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                    trailing: IconButton(
                      icon: const Icon(LucideIcons.arrowUpLeft, size: 18),
                      tooltip: '填入地址栏',
                      onPressed: () => input.value = TextEditingValue(
                        text: item.url,
                        selection: TextSelection.collapsed(
                          offset: item.url.length,
                        ),
                      ),
                    ),
                    onTap: () => onOpen(item.url),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
