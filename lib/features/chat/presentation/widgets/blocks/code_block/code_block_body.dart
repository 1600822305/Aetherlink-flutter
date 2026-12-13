import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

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
  final String? searchQuery;
  final int? currentMatchIndex;
  final int gutterStartLine;

  @override
  State<PerLineCodeView> createState() => _PerLineCodeViewState();
}

class _PerLineCodeViewState extends State<PerLineCodeView> {
  late List<List<TextSpan>> _lineSpans;
  Timer? _debounce;

  /// Cached joined code string for cheap equality checks. Lists are recreated
  /// on each parent rebuild but the joined content usually matches.
  late String _cachedCode;

  @override
  void initState() {
    super.initState();
    _cachedCode = widget.lines.join('\n');
    _lineSpans = _highlightAllLines();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PerLineCodeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final themeChanged = !identical(
      oldWidget.highlightTheme,
      widget.highlightTheme,
    );
    final langChanged = oldWidget.highlightLanguage != widget.highlightLanguage;
    final newCode = widget.lines.join('\n');
    final codeChanged = newCode != _cachedCode;

    if (themeChanged ||
        langChanged ||
        (oldWidget.isStreaming && !widget.isStreaming)) {
      _debounce?.cancel();
      _cachedCode = newCode;
      _lineSpans = _highlightAllLines();
    } else if (codeChanged) {
      _cachedCode = newCode;
      if (widget.isStreaming) {
        _lineSpans = [
          for (final line in widget.lines) [TextSpan(text: line)],
        ];
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 50), () {
          if (!mounted) return;
          setState(() {
            _lineSpans = _highlightAllLines();
          });
        });
      } else {
        _debounce?.cancel();
        _lineSpans = _highlightAllLines();
      }
    }
  }

  List<List<TextSpan>> _highlightAllLines() {
    final fullCode = widget.lines.join('\n');
    final spans = parseToSpans(
      fullCode,
      widget.highlightLanguage,
      widget.highlightTheme,
    );
    return splitSpansByLine(spans, widget.lines.length);
  }

  @override
  Widget build(BuildContext context) {
    final lastLine = widget.gutterStartLine + widget.lines.length - 1;
    final gutterWidth = widget.showLineNumbers
        ? gutterWidthFor(lastLine, widget.lineNumberStyle)
        : 0.0;

    // Keep the visible text current even while highlighting is debounced.
    final effectiveSpans = _lineSpans;

    // Precompute per-line global match offsets once (avoids O(N²) in build).
    final hasSearch =
        widget.searchQuery != null && widget.searchQuery!.isNotEmpty;
    final matchOffsets = hasSearch
        ? _precomputeMatchOffsets(widget.lines, widget.searchQuery!)
        : const <int>[];

    return SelectionArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: List.generate(widget.lines.length, (i) {
          final lineSpans = effectiveSpans.length > i
              ? effectiveSpans[i]
              : <TextSpan>[];
          final decorated = hasSearch
              ? applySearchHighlight(
                  lineSpans,
                  widget.searchQuery!,
                  widget.codeStyle,
                  widget.currentMatchIndex,
                  matchOffsets.length > i ? matchOffsets[i] : 0,
                )
              : lineSpans;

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
              Expanded(
                child: Text.rich(
                  TextSpan(style: widget.codeStyle, children: decorated),
                ),
              ),
            ],
          );
        }),
      ),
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

/// Highlight view with streaming debounce support.
class SelectableHighlightView extends StatefulWidget {
  const SelectableHighlightView(
    this.source, {
    required this.language,
    required this.theme,
    required this.style,
    this.maxLines,
    this.isStreaming = false,
    super.key,
  });

  final String source;
  final String? language;
  final Map<String, TextStyle> theme;
  final TextStyle style;
  final int? maxLines;
  final bool isStreaming;

  @override
  State<SelectableHighlightView> createState() =>
      _SelectableHighlightViewState();
}

class _SelectableHighlightViewState extends State<SelectableHighlightView> {
  late List<TextSpan> _spans;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _spans = parseToSpans(widget.source, widget.language, widget.theme);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SelectableHighlightView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final themeChanged = !identical(oldWidget.theme, widget.theme);
    final langChanged = oldWidget.language != widget.language;
    final codeChanged = oldWidget.source != widget.source;

    if (themeChanged ||
        langChanged ||
        (oldWidget.isStreaming && !widget.isStreaming)) {
      _debounce?.cancel();
      _spans = parseToSpans(widget.source, widget.language, widget.theme);
    } else if (codeChanged) {
      if (widget.isStreaming) {
        _spans = const [];
        _debounce?.cancel();
        _debounce = Timer(const Duration(milliseconds: 50), () {
          if (!mounted) return;
          setState(() {
            _spans = parseToSpans(widget.source, widget.language, widget.theme);
          });
        });
      } else {
        _debounce?.cancel();
        _spans = parseToSpans(widget.source, widget.language, widget.theme);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return SelectableText.rich(
      TextSpan(
        style: widget.style,
        children: _spans.isEmpty
            ? <TextSpan>[TextSpan(text: widget.source)]
            : _spans,
      ),
      maxLines: widget.maxLines,
      // Locks every line to the same height so rows stay vertically aligned
      // with the line-number gutter even when CJK/fallback glyphs appear.
      strutStyle: StrutStyle.fromTextStyle(
        widget.style,
        forceStrutHeight: true,
      ),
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
    return Container(
      width: width,
      padding: const EdgeInsets.only(right: 10),
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: borderColor)),
      ),
      child: Text(
        _gutterTextCache.putIfAbsent(
          '$startAt:$lineCount',
          () => List.generate(lineCount, (i) => '${startAt + i}').join('\n'),
        ),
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
