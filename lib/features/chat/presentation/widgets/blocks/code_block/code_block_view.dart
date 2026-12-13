import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:aetherlink_flutter/app/di/font_settings_access.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/message_expansion.dart';
import 'package:aetherlink_flutter/features/chat/application/sidebar/sidebar_settings_controller.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/sidebar_settings.dart';
import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';
import 'package:aetherlink_flutter/shared/widgets/app_toast.dart';
import 'code_block_body.dart';
import 'code_block_fullscreen.dart';
import 'code_block_search.dart';
import 'code_highlight_utils.dart';
import 'mermaid_view.dart';

/// Only the settings fields that CodeBlockView actually uses, packed into a
/// single record so `.select()` can do a cheap equality check instead of
/// rebuilding on every unrelated setting change.
typedef _CodeSettings = ({
  bool showLineNumbers,
  bool collapsible,
  bool wrappable,
  bool defaultCollapsed,
  String highlightTheme,
  int fontSize,
  bool fixedHeight,
  int maxHeight,
  bool mermaidEnabled,
  bool copyable,
});

_CodeSettings _selectCodeSettings(SidebarSettings s) => (
  showLineNumbers: s.codeShowLineNumbers,
  collapsible: s.codeCollapsible,
  wrappable: s.codeWrappable,
  defaultCollapsed: s.codeDefaultCollapsed,
  highlightTheme: s.codeHighlightTheme,
  fontSize: s.codeFontSize,
  fixedHeight: s.codeFixedHeight,
  maxHeight: s.codeMaxHeight,
  mermaidEnabled: s.mermaidEnabled,
  copyable: s.copyableCodeBlocks,
);

/// A fenced code block with syntax highlighting (190+ languages, 110+ themes),
/// line numbers, collapsible/default-collapsed state, wrap-vs-horizontal-scroll,
/// font size control, fullscreen, diff rendering, search, and streaming
/// debounce.
///
/// Uses the `highlighting` package (highlight.js 11.8.0 Dart port) for parsing
/// and `flutter_highlighting` themes for styling.
class CodeBlockView extends ConsumerStatefulWidget {
  const CodeBlockView({
    required this.language,
    required this.code,
    this.isStreaming = false,
    this.gutterStartLine = 1,
    super.key,
  });

  final String language;
  final String code;
  final bool isStreaming;

  /// First line number shown in the gutter (used when the code is an excerpt,
  /// e.g. a read_file with an offset).
  final int gutterStartLine;

  @override
  ConsumerState<CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends ConsumerState<CodeBlockView>
    with RememberExpansion<CodeBlockView> {
  @override
  Object get expansionId => (
    widget.language,
    widget.gutterStartLine,
    widget.code.length,
    widget.code.hashCode,
  );

  bool _copied = false;
  bool _showSearch = false;
  String _searchQuery = '';
  int _currentMatchIndex = 0;

  // Cached derived values to avoid recomputing every frame.
  String? _cachedNormalizedLanguage;
  String? _cachedHighlightLanguage;

  @override
  void initState() {
    super.initState();
    _updateLanguageCache();
  }

  @override
  void didUpdateWidget(covariant CodeBlockView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.language != widget.language) {
      _updateLanguageCache();
    }
    if (oldWidget.language != widget.language ||
        oldWidget.code != widget.code) {
      _copied = false;
    }
  }

  void _updateLanguageCache() {
    _cachedNormalizedLanguage = displayLanguage(widget.language);
    _cachedHighlightLanguage = normalizeHighlightLanguage(widget.language);
  }

  Future<void> _copy() async {
    await AppToast.copy(context, widget.code);
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  void _openFullScreen(_CodeSettings cs, bool isDark) {
    final highlightTheme = resolveTheme(cs.highlightTheme, isDark);
    final fontSize = cs.fontSize.toDouble();
    final theme = Theme.of(context);
    final labelColor = isDark ? Colors.white70 : Colors.black54;
    final codeFont = ref.read(codeFontFamilyProvider);
    final codeStyle = TextStyle(
      fontFamily: codeFont ?? 'monospace',
      fontFamilyFallback: const ['monospace'],
      fontSize: fontSize,
      height: 1.5,
      color: theme.colorScheme.onSurface,
    );
    final lineNumberStyle = codeStyle.copyWith(
      color: labelColor.withValues(alpha: isDark ? 0.62 : 0.72),
      fontWeight: FontWeight.w500,
    );
    final border = isDark ? Colors.white12 : Colors.black12;

    Navigator.of(context).push(
      PageRouteBuilder<void>(
        pageBuilder: (_, __, ___) => CodeBlockFullScreen(
          code: widget.code,
          language: widget.language,
          highlightLanguage: _cachedHighlightLanguage,
          highlightTheme: highlightTheme,
          codeStyle: codeStyle,
          lineNumberStyle: lineNumberStyle,
          gutterBorderColor: border,
          showLineNumbers: cs.showLineNumbers,
          wrappable: cs.wrappable,
          gutterStartLine: widget.gutterStartLine,
        ),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      ),
    );
  }

  void _onSearchChanged(String query, int matchCount, int currentIndex) {
    setState(() {
      _searchQuery = query;
      _currentMatchIndex = currentIndex;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = ref.watch(
      sidebarSettingsControllerProvider.select(_selectCodeSettings),
    );

    // Mermaid: dispatch to dedicated renderer when enabled.
    if (!widget.isStreaming &&
        cs.mermaidEnabled &&
        widget.language.toLowerCase() == 'mermaid') {
      return MermaidBlockView(code: widget.code);
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? const Color(0xF21E1E1E) : const Color(0xF2FAFAFA);
    final headerBg = isDark ? const Color(0xF2282828) : const Color(0xF2F0F0F0);
    final border = isDark ? Colors.white12 : Colors.black12;
    final labelColor = isDark ? Colors.white70 : Colors.black54;
    final expanded = _effectiveExpanded(cs);
    final highlightTheme = resolveTheme(cs.highlightTheme, isDark);
    final fontSize = cs.fontSize.toDouble();
    final codeFont = ref.watch(codeFontFamilyProvider);
    final codeStyle = TextStyle(
      fontFamily: codeFont ?? 'monospace',
      fontFamilyFallback: const ['monospace'],
      fontSize: fontSize,
      height: 1.5,
      color: theme.colorScheme.onSurface,
    );
    final lineNumberStyle = codeStyle.copyWith(
      color: labelColor.withValues(alpha: isDark ? 0.62 : 0.72),
      fontWeight: FontWeight.w500,
    );

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: headerBg,
              border: Border(bottom: BorderSide(color: border)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: cs.collapsible
                      ? _CodeBlockHeaderToggle(
                          expanded: expanded,
                          onTap: () => _toggleExpanded(cs),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: _LanguageLabel(
                                  language: _cachedNormalizedLanguage!,
                                  color: labelColor,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                expanded
                                    ? LucideIcons.chevronDown
                                    : LucideIcons.chevronRight,
                                size: 14,
                                color: labelColor,
                              ),
                            ],
                          ),
                        )
                      : _LanguageLabel(
                          language: _cachedNormalizedLanguage!,
                          color: labelColor,
                        ),
                ),
                // Search button
                IconButton(
                  tooltip: '搜索代码',
                  onPressed: () => setState(() {
                    _showSearch = !_showSearch;
                    if (!_showSearch) _searchQuery = '';
                  }),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(
                    LucideIcons.search,
                    size: 14,
                    color: _showSearch ? theme.colorScheme.primary : labelColor,
                  ),
                ),
                // Fullscreen button
                IconButton(
                  tooltip: '全屏查看',
                  onPressed: () => _openFullScreen(cs, isDark),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(
                    LucideIcons.maximize2,
                    size: 14,
                    color: labelColor,
                  ),
                ),
                // Copy button
                if (cs.copyable)
                  IconButton(
                    tooltip: _copied ? '已复制' : '复制代码',
                    onPressed: _copy,
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 28,
                      height: 28,
                    ),
                    icon: Icon(
                      _copied ? LucideIcons.check : LucideIcons.copy,
                      size: 14,
                      color: _copied ? Colors.green : labelColor,
                    ),
                  ),
              ],
            ),
          ),
          // Search bar
          if (_showSearch)
            CodeBlockSearchBar(
              code: widget.code,
              onChanged: _onSearchChanged,
              onClose: () => setState(() {
                _showSearch = false;
                _searchQuery = '';
              }),
              labelColor: labelColor,
            ),
          // Body
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: expanded
                ? _buildBody(
                    cs,
                    _cachedHighlightLanguage,
                    highlightTheme,
                    codeStyle,
                    lineNumberStyle,
                    border,
                  )
                : const SizedBox(
                    key: ValueKey('code-block-body-collapsed'),
                    width: double.infinity,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    _CodeSettings cs,
    String? highlightLanguage,
    Map<String, TextStyle> highlightTheme,
    TextStyle codeStyle,
    TextStyle lineNumberStyle,
    Color border,
  ) {
    // Avoid re-highlighting an entire open fence on every delta. Keep the
    // original source for copy, search and the final highlighted rendering.
    const kLiveHighlightLimit = 2048;
    final plain =
        widget.isStreaming && widget.code.length >= kLiveHighlightLimit;
    final body = CodeBlockBody(
      key: const ValueKey('code-block-body-expanded'),
      code: widget.code,
      highlightLanguage: plain ? null : highlightLanguage,
      highlightTheme: highlightTheme,
      showLineNumbers: cs.showLineNumbers,
      wrappable: cs.wrappable,
      codeStyle: codeStyle,
      lineNumberStyle: lineNumberStyle,
      gutterBorderColor: border,
      isStreaming: widget.isStreaming && !plain,
      searchQuery: _showSearch ? _searchQuery : null,
      currentMatchIndex: _showSearch ? _currentMatchIndex : null,
      gutterStartLine: widget.gutterStartLine,
    );

    final Widget content = cs.fixedHeight
        ? ConstrainedBox(
            constraints: BoxConstraints(maxHeight: cs.maxHeight.toDouble()),
            child: SingleChildScrollView(child: body),
          )
        : body;

    if (widget.isStreaming) return content;

    // Highlight + Text.rich layout of a long code body can blow a frame's
    // budget on its own; the header stays, the body materializes deferred.
    final fontSize = codeStyle.fontSize ?? 14;
    final lineCount = '\n'.allMatches(widget.code).length + 1;
    var estimated = lineCount * fontSize * 1.5 + 16;
    if (cs.fixedHeight && estimated > cs.maxHeight) {
      estimated = cs.maxHeight.toDouble();
    }
    return DeferredContent(
      key: const ValueKey('code-block-body-deferred'),
      cost: widget.code.length,
      estimatedHeight: estimated,
      builder: (_) => content,
    );
  }

  bool _effectiveExpanded(_CodeSettings cs) {
    if (!cs.collapsible) return true;
    return expansionOverride ?? !cs.defaultCollapsed;
  }

  void _toggleExpanded(_CodeSettings cs) {
    if (!cs.collapsible) return;
    rememberExpansion(!_effectiveExpanded(cs));
  }
}

class _LanguageLabel extends StatelessWidget {
  const _LanguageLabel({required this.language, required this.color});

  final String language;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      '<${language.toUpperCase()}>',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontWeight: FontWeight.w600,
        fontSize: 12,
        letterSpacing: 0.5,
        color: color,
      ),
    );
  }
}

class _CodeBlockHeaderToggle extends StatelessWidget {
  const _CodeBlockHeaderToggle({
    required this.expanded,
    required this.onTap,
    required this.child,
  });

  final bool expanded;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final label = expanded ? '折叠代码块' : '展开代码块';
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Align(alignment: Alignment.centerLeft, child: child),
          ),
        ),
      ),
    );
  }
}
