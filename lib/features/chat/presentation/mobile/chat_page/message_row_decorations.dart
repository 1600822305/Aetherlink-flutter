import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_controller.dart';
import 'package:aetherlink_flutter/features/chat/application/chat_nav_providers.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/application/message_selection_controller.dart';

/// Flashes a translucent primary tint over the message a navigation jump
/// landed on (web scrollToMessage's highlight), fading back out when
/// [navHighlightMessageIdProvider] clears after 1.6s. Watches with a select
/// on its own id, so only the affected row rebuilds.
class NavFlashHighlight extends ConsumerWidget {
  const NavFlashHighlight({
    super.key,
    required this.messageId,
    required this.child,
  });

  final String messageId;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(
      navHighlightMessageIdProvider.select((id) => id == messageId),
    );
    return AnimatedContainer(
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOut,
      color: active
          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.10)
          : Colors.transparent,
      child: child,
    );
  }
}

/// Keep nearby Markdown warm without retaining the entire scroll history.
class KeepAliveItem extends ConsumerStatefulWidget {
  const KeepAliveItem({
    super.key,
    required this.child,
    required this.anchor,
    required this.index,
    required this.ids,
  });

  final Widget child;
  final ValueNotifier<int> anchor;
  final int index;
  final List<String> ids;

  @override
  ConsumerState<KeepAliveItem> createState() => _KeepAliveItemState();
}

class _KeepAliveItemState extends ConsumerState<KeepAliveItem>
    with AutomaticKeepAliveClientMixin {
  static const _kRadius = 30;
  bool _focused = false;
  bool _keep = true;
  bool get _near => (widget.index - widget.anchor.value).abs() <= _kRadius;
  late bool _wasNear;

  @override
  void initState() {
    super.initState();
    widget.anchor.addListener(_onAnchor);
  }

  void _onAnchor() {
    if (_wasNear != _near) setState(() => _wasNear = _near);
  }

  @override
  void dispose() {
    widget.anchor.removeListener(_onAnchor);
    super.dispose();
  }

  @override
  bool get wantKeepAlive => _keep;

  @override
  Widget build(BuildContext context) {
    _wasNear = _near;
    final keep =
        _wasNear ||
        _focused ||
        ref.watch(
          chatControllerProvider.select(
            (state) => widget.ids.any((id) {
              final status = state.messageById(id)?.status;
              return status == MessageStatus.streaming ||
                  status == MessageStatus.processing;
            }),
          ),
        );
    if (keep != _keep) {
      _keep = keep;
      updateKeepAlive();
    }
    super.build(context);
    return Focus(
      canRequestFocus: false,
      onFocusChange: (focused) {
        if (mounted) setState(() => _focused = focused);
      },
      child: widget.child,
    );
  }
}

/// A message row with a leading checkbox, shown during multi-select mode.
class SelectableMessageRow extends ConsumerWidget {
  const SelectableMessageRow({
    super.key,
    required this.messageId,
    required this.selected,
    required this.child,
  });

  final String messageId;
  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () =>
          ref.read(messageSelectionProvider.notifier).toggleMessage(messageId),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 8, top: 16),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              child: Icon(
                selected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked,
                key: ValueKey(selected),
                size: 22,
                color: selected
                    ? cs.primary
                    : cs.onSurface.withValues(alpha: 0.35),
              ),
            ),
          ),
          Expanded(child: IgnorePointer(child: child)),
        ],
      ),
    );
  }
}
