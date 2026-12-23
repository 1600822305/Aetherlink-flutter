import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';

import '../streaming_text_line_view.dart';
import 'code_diff_view.dart';
import 'code_highlight_utils.dart';

/// The body of a code block: either wrapping (per-line) or horizontal scroll.
class CodeBlockBody extends StatelessWidget {
  const CodeBlockBody({
    required this.code,
    required this.highlightLanguage,
    required this.highlightTheme,
    required this.showLineNumbers,
    required this.wrappable,
    required this.codeStyle,
    required this.lineNumberStyle,
    required this.gutterBorderColor,
    required this.isStreaming,
    this.canDeferRows = false,
    this.searchQuery,
    this.currentMatchIndex,
    this.gutterStartLine = 1,
    super.key,
  });

  final String code;
  final String? highlightLanguage;
  final Map<String, TextStyle> highlightTheme;
  final bool showLineNumbers;
  final bool wrappable;
  final TextStyle codeStyle;
  final TextStyle lineNumberStyle;
  final Color gutterBorderColor;
  final bool isStreaming;
  final bool canDeferRows;
  final String? searchQuery;
  final int? currentMatchIndex;

  /// First line number shown in the gutter (used when the code is an excerpt,
  /// e.g. a read_file with an offset).
  final int gutterStartLine;

  @override
  Widget build(BuildContext context) {
    final dc = displayCode(code);
    final lines = dc.isEmpty ? <String>[''] : dc.split('\n');

    if (isDiffContent(highlightLanguage, dc)) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: DiffCodeView(
          lines: lines,
          showLineNumbers: showLineNumbers,
          codeStyle: codeStyle,
          lineNumberStyle: lineNumberStyle,
          gutterBorderColor: gutterBorderColor,
        ),
      );
    }

    if (wrappable) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: PerLineCodeView(
          lines: lines,
          highlightLanguage: highlightLanguage,
          highlightTheme: highlightTheme,
          showLineNumbers: showLineNumbers,
          codeStyle: codeStyle,
          lineNumberStyle: lineNumberStyle,
          gutterBorderColor: gutterBorderColor,
          isStreaming: isStreaming,
          canDeferRows: canDeferRows,
          searchQuery: searchQuery,
          currentMatchIndex: currentMatchIndex,
          gutterStartLine: gutterStartLine,
        ),
      );
    }

    // The gutter stays pinned outside the horizontal scroll view so line
    // numbers remain flush left while the code pans.
    final codeView = ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SelectableHighlightView(
          dc.isEmpty ? ' ' : dc,
          language: highlightLanguage,
          theme: highlightTheme,
          style: codeStyle,
          maxLines: lines.length,
          isStreaming: isStreaming,
          searchQuery: searchQuery,
          currentMatchIndex: currentMatchIndex,
        ),
      ),
    );

    if (!showLineNumbers) {
      return Padding(padding: const EdgeInsets.all(12), child: codeView);
    }

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LineNumberGutter(
            lineCount: lines.length,
            startAt: gutterStartLine,
            style: lineNumberStyle,
            borderColor: gutterBorderColor,
          ),
          const SizedBox(width: 12),
          Expanded(child: codeView),
        ],
      ),
    );
  }
}

/// Renders code as a single selectable block (horizontal scroll mode).
class SingleBlockCodeView extends StatelessWidget {
  const SingleBlockCodeView({
    required this.code,
    required this.lineCount,
    required this.highlightLanguage,
    required this.highlightTheme,
    required this.showLineNumbers,
    required this.codeStyle,
    required this.lineNumberStyle,
    required this.gutterBorderColor,
    this.isStreaming = false,
    this.gutterStartLine = 1,
    super.key,
  });

  final String code;
  final int lineCount;
  final String? highlightLanguage;
  final Map<String, TextStyle> highlightTheme;
  final bool showLineNumbers;
  final TextStyle codeStyle;
  final TextStyle lineNumberStyle;
  final Color gutterBorderColor;
  final bool isStreaming;
  final int gutterStartLine;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showLineNumbers) ...[
          LineNumberGutter(
            lineCount: lineCount,
            startAt: gutterStartLine,
            style: lineNumberStyle,
            borderColor: gutterBorderColor,
          ),
          const SizedBox(width: 12),
        ],
        SelectableHighlightView(
          code,
          language: highlightLanguage,
          theme: highlightTheme,
          style: codeStyle,
          maxLines: lineCount,
          isStreaming: isStreaming,
        ),
      ],
    );
  }
}

/// Renders code line-by-line so line numbers stay aligned even when lines wrap.
class PerLineCodeView extends StatefulWidget {
  const PerLineCodeView({
    required this.lines,
    required this.highlightLanguage,
    required this.highlightTheme,
    required this.showLineNumbers,
    required this.codeStyle,
    required this.lineNumberStyle,
    required this.gutterBorderColor,
    this.isStreaming = false,
    this.wrappable = true,
    this.canDeferRows = false,
    this.searchQuery,
    this.currentMatchIndex,
    this.gutterStartLine = 1,
    super.key,
  });

  final List<String> lines;
  final String? highlightLanguage;
  final Map<String, TextStyle> highlightTheme;
  final bool showLineNumbers;
  final TextStyle codeStyle;
  final TextStyle lineNumberStyle;
  final Color gutterBorderColor;
  final bool isStreaming;
  final bool wrappable;
  final bool canDeferRows;
  final String? searchQuery;
  final int? currentMatchIndex;
  final int gutterStartLine;

  @override
  State<PerLineCodeView> createState() => _PerLineCodeViewState();
}

class _PerLineCodeViewState extends State<PerLineCodeView> {
  static const _kGroupSize = 24;
  final _groups = <Widget>[];
  final _rows = <Widget>[];
  List<List<TextSpan>>? _finishedSpans;
  late LineHighlightCursor _cursor;
  int get _committed => _groups.length * _kGroupSize + _rows.length;

  @override
  void initState() {
    super.initState();
    _reset();
  }

  void _reset() {
    _finishedSpans = null;
    _cursor = LineHighlightCursor(
      widget.highlightLanguage,
      widget.highlightTheme,
    );
    _groups.clear();
    _rows.clear();
  }

  double _gutterWidth(PerLineCodeView view) =>
      view.showLineNumbers && view.wrappable
      ? gutterWidthFor(
          view.gutterStartLine + view.lines.length - 1,
          view.lineNumberStyle,
        )
      : 0;

  @override
  void didUpdateWidget(covariant PerLineCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isStreaming != widget.isStreaming ||
        oldWidget.highlightLanguage != widget.highlightLanguage ||
        !identical(oldWidget.highlightTheme, widget.highlightTheme)) {
      _reset();
      return;
    }
    if (!widget.isStreaming) {
      if (!listEquals(widget.lines, oldWidget.lines)) {
        _finishedSpans = null;
      }
      return;
    }
    if (oldWidget.wrappable != widget.wrappable ||
        oldWidget.canDeferRows != widget.canDeferRows ||
        oldWidget.codeStyle != widget.codeStyle ||
        oldWidget.lineNumberStyle != widget.lineNumberStyle ||
        oldWidget.gutterBorderColor != widget.gutterBorderColor ||
        oldWidget.gutterStartLine != widget.gutterStartLine ||
        _gutterWidth(oldWidget) != _gutterWidth(widget) ||
        oldWidget.searchQuery != widget.searchQuery ||
        oldWidget.currentMatchIndex != widget.currentMatchIndex ||
        widget.lines.length <= _committed) {
      _reset();
      return;
    }
    // 正则替换、重试都可能改写前文，即使行数还在增加。
    for (var i = 0; i < _committed; i++) {
      if (oldWidget.lines[i] != widget.lines[i]) {
        _reset();
        break;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    final gutterWidth = _gutterWidth(widget);
    final query = widget.searchQuery ?? '';
    final offsets = query.isEmpty
        ? const <int>[]
        : _precomputeMatchOffsets(lines, query);

    Widget row(int i, List<TextSpan>? spans) {
      Widget content;
      if (spans == null) {
        content = StreamingTextLineView(
          text: lines[i],
          style: widget.codeStyle,
          wrap: widget.wrappable,
        );
      } else {
        final decorated = query.isEmpty
            ? spans
            : applySearchHighlight(
                spans,
                query,
                widget.codeStyle,
                widget.currentMatchIndex,
                offsets[i],
              );
        content = Text.rich(
          TextSpan(style: widget.codeStyle, children: decorated),
          strutStyle: widget.wrappable
              ? null
              : StrutStyle.fromTextStyle(
                  widget.codeStyle,
                  forceStrutHeight: true,
                ),
          softWrap: widget.wrappable,
        );
      }
      if (!widget.wrappable) return content;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.showLineNumbers) ...[
            Container(
              width: gutterWidth,
              padding: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                border: Border(
                  right: BorderSide(color: widget.gutterBorderColor),
                ),
              ),
              child: Text(
                '${widget.gutterStartLine + i}',
                textAlign: TextAlign.right,
                style: widget.lineNumberStyle,
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(child: content),
        ],
      );
    }

    if (!widget.isStreaming) {
      final spans = _finishedSpans ??= splitSpansByLine(
        parseToSpans(
          lines.join('\n'),
          widget.highlightLanguage,
          widget.highlightTheme,
        ),
        lines.length,
      );
      return SelectionArea(
        child: _column([
          for (var i = 0; i < lines.length; i += _kGroupSize)
            _group([
              for (var j = i; j < math.min(lines.length, i + _kGroupSize); j++)
                row(j, spans[j]),
            ], defer: i + _kGroupSize * 2 < lines.length),
        ]),
      );
    }

    // 合并不可变行，限制尾行更新时 Column 要遍历和重绘的子树数量。
    final firstNewLine = _committed;
    for (var i = firstNewLine; i < lines.length - 1; i++) {
      _rows.add(row(i, _cursor.highlightLine(lines[i])));
      if (_rows.length == _kGroupSize) {
        _groups.add(
          _group(
            List.of(_rows),
            defer:
                i + 1 - _kGroupSize >= firstNewLine &&
                i + _kGroupSize < lines.length - 1,
          ),
        );
        _rows.clear();
      }
    }
    return SelectionArea(
      child: _column([
        ..._groups,
        RepaintBoundary(
          child: _column([
            ..._rows,
            row(
              lines.length - 1,
              lines.last.length > kStreamingLineLimit && query.isEmpty
                  ? null
                  : _cursor.highlightLine(lines.last, commit: false),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _column(List<Widget> children) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: children);

  // 整批到达时先显示末尾一屏。正常逐行追加的分组已在屏上，不能换回占位符。
  Widget _group(List<Widget> rows, {required bool defer}) {
    final group = RepaintBoundary(child: _column(rows));
    if (!defer || !widget.canDeferRows) return group;
    return DeferredContent(
      cost: rows.length * 250,
      estimatedHeight: rows.length * (widget.codeStyle.fontSize ?? 13) * 1.5,
      builder: (_) => group,
    );
  }

  /// Precompute cumulative match counts per line so each line knows its global
  /// offset in O(N) total instead of O(N²).
  static List<int> _precomputeMatchOffsets(List<String> lines, String query) {
    final lowerQuery = query.toLowerCase();
    final offsets = List<int>.filled(lines.length, 0);
    var cumulative = 0;
    for (var i = 0; i < lines.length; i++) {
      offsets[i] = cumulative;
      final line = lines[i].toLowerCase();
      var start = 0;
      while (true) {
        final idx = line.indexOf(lowerQuery, start);
        if (idx == -1) break;
        cumulative++;
        start = idx + 1;
      }
    }
    return offsets;
  }
}

class SelectableHighlightView extends StatelessWidget {
  const SelectableHighlightView(
    this.source, {
    required this.language,
    required this.theme,
    required this.style,
    this.maxLines,
    this.isStreaming = false,
    this.searchQuery,
    this.currentMatchIndex,
    super.key,
  });

  final String source;
  final String? language;
  final Map<String, TextStyle> theme;
  final TextStyle style;
  final int? maxLines;
  final bool isStreaming;

  final String? searchQuery;
  final int? currentMatchIndex;

  @override
  Widget build(BuildContext context) {
    if (isStreaming) {
      return PerLineCodeView(
        lines: source.split('\n'),
        highlightLanguage: language,
        highlightTheme: theme,
        showLineNumbers: false,
        codeStyle: style,
        lineNumberStyle: style,
        gutterBorderColor: Colors.transparent,
        isStreaming: true,
        wrappable: false,
        searchQuery: searchQuery,
        currentMatchIndex: currentMatchIndex,
      );
    }

    final spans = parseToSpans(source, language, theme);
    return SelectableText.rich(
      TextSpan(
        style: style,
        children: spans.isEmpty ? [TextSpan(text: source)] : spans,
      ),
      maxLines: maxLines,
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
    );
  }
}

/// Line number gutter. Caches the joined text to avoid rebuilding it every
/// frame.
class LineNumberGutter extends StatelessWidget {
  const LineNumberGutter({
    required this.lineCount,
    required this.style,
    required this.borderColor,
    this.startAt = 1,
    super.key,
  });

  final int lineCount;
  final TextStyle style;
  final Color borderColor;
  final int startAt;

  @override
  Widget build(BuildContext context) {
    final lastLine = startAt + lineCount - 1;
    final width = gutterWidthFor(lastLine, style);
    final numbers = _gutterTextCache.putIfAbsent(
      '$startAt:$lineCount',
      () => List.generate(lineCount, (i) => '${startAt + i}').join('\n'),
    );
    if (_gutterTextCache.length > 32) {
      _gutterTextCache.remove(_gutterTextCache.keys.first);
    }
    return Container(
      width: width,
      padding: const EdgeInsets.only(right: 10),
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: borderColor)),
      ),
      child: Text(
        numbers,
        textAlign: TextAlign.right,
        style: style,
        strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      ),
    );
  }
}

/// Gutter width sized to the widest line number at the gutter font size, so
/// numbers never soft-wrap inside the gutter when the code font is enlarged.
double gutterWidthFor(int lastLine, TextStyle style) {
  final digitWidth = (style.fontSize ?? 13) * 0.62;
  return math.max(34.0, 18.0 + lastLine.toString().length * digitWidth);
}

/// LRU-ish cache for gutter text strings, keyed by `startAt:lineCount`.
/// Keeps at most 32 entries to bound memory.
final Map<String, String> _gutterTextCache = {};

/// Apply search highlight to spans, coloring matches yellow / current orange.
List<TextSpan> applySearchHighlight(
  List<TextSpan> spans,
  String query,
  TextStyle baseStyle,
  int? currentMatchIndex,
  int globalOffset,
) {
  if (query.isEmpty) return spans;

  final plainText = spans.map((s) => s.text ?? '').join();
  final lowerText = plainText.toLowerCase();
  final lowerQuery = query.toLowerCase();

  final matches = <int>[];
  var searchStart = 0;
  while (true) {
    final idx = lowerText.indexOf(lowerQuery, searchStart);
    if (idx == -1) break;
    matches.add(idx);
    searchStart = idx + 1;
  }
  if (matches.isEmpty) return spans;

  final result = <TextSpan>[];
  var charOffset = 0;
  var matchListIdx = 0;

  for (final span in spans) {
    final text = span.text ?? '';
    if (text.isEmpty) {
      result.add(span);
      continue;
    }

    var pos = 0;
    while (pos < text.length) {
      if (matchListIdx < matches.length) {
        final matchStart = matches[matchListIdx];
        final matchEnd = matchStart + query.length;
        final spanStart = charOffset + pos;
        final spanEnd = charOffset + text.length;

        if (matchStart >= spanEnd) {
          result.add(TextSpan(text: text.substring(pos), style: span.style));
          pos = text.length;
        } else if (matchEnd <= spanStart) {
          matchListIdx++;
        } else {
          if (matchStart > spanStart) {
            result.add(
              TextSpan(
                text: text.substring(pos, matchStart - charOffset),
                style: span.style,
              ),
            );
            pos = matchStart - charOffset;
          }
          final hlStart = pos;
          final hlEnd = math.min(text.length, matchEnd - charOffset);
          final isCurrentMatch =
              currentMatchIndex == (globalOffset + matchListIdx);
          result.add(
            TextSpan(
              text: text.substring(hlStart, hlEnd),
              style: (span.style ?? baseStyle).copyWith(
                backgroundColor: isCurrentMatch
                    ? const Color(0xFFFF9800)
                    : const Color(0xFFFFEB3B),
                color: Colors.black,
              ),
            ),
          );
          pos = hlEnd;
          if (charOffset + pos >= matchEnd) {
            matchListIdx++;
          }
        }
      } else {
        result.add(TextSpan(text: text.substring(pos), style: span.style));
        pos = text.length;
      }
    }
    charOffset += text.length;
  }
  return result;
}
