import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/app_markdown.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/code_block/code_block_view.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/streaming_text_line_view.dart';

/// Returns the markdown body widget for a *finished* block, memoized by
/// (content, style) in an LRU cache. Finished bodies are pure functions of
/// their input, but list-window changes (history reveal, entry ramp) rebuild
/// every visible row wholesale — and GptMarkdown re-parses its content on
/// every build. Handing `Element.updateChild` the *identical* widget instance
/// makes it skip the whole subtree, so the visible bodies are parsed and laid
/// out once per (content, style) instead of once per list rebuild.
Widget finishedMarkdown(String content, TextStyle? style) {
  final key = (content, style);
  final cached = _finishedMarkdownCache.remove(key);
  if (cached != null) {
    _finishedMarkdownCache[key] = cached; // re-insert as most recently used
    return cached;
  }
  final built = AppMarkdown(content: content, style: style);
  _finishedMarkdownCache[key] = built;
  if (_finishedMarkdownCache.length > _kFinishedMarkdownCacheLimit) {
    _finishedMarkdownCache.remove(_finishedMarkdownCache.keys.first);
  }
  return built;
}

const int _kFinishedMarkdownCacheLimit = 512;
final Map<(String, TextStyle?), Widget> _finishedMarkdownCache = {};

/// Target size (chars) of one markdown chunk — small enough that a single
/// chunk's parse + text layout fits a 120Hz frame's budget.
const int _kMarkdownChunkSize = 3000;

/// Chunk size for the *streaming* split: bounds how much text the active
/// tail re-parses per frame while keeping the widget count modest.
const int _kStreamingChunkSize = 512;

/// Renders a streaming markdown body as a column of paragraph chunks with
/// per-chunk widget reuse. During a stream the text is append-only, so every
/// chunk except the last is stable: its cached [AppMarkdown] instance is
/// returned identically, which makes Flutter skip that subtree's rebuild
/// entirely. Only the growing tail chunk is re-parsed on each delta.
class StreamingMarkdownBody extends StatefulWidget {
  const StreamingMarkdownBody({required this.content, this.style, super.key});

  final String content;
  final TextStyle? style;

  @override
  State<StreamingMarkdownBody> createState() => _StreamingMarkdownBodyState();
}

class _StreamingMarkdownBodyState extends State<StreamingMarkdownBody> {
  final _stable = <Widget>[];
  int _tailStart = 0;

  @override
  void didUpdateWidget(covariant StreamingMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_tailStart == 0) return;
    if (widget.style != oldWidget.style ||
        (!widget.content.startsWith(oldWidget.content) &&
            !widget.content.startsWith(
              oldWidget.content.substring(0, _tailStart),
            ))) {
      _stable.clear();
      _tailStart = 0;
    }
  }

  Widget _markdown(String text) {
    if (text.length > kStreamingLineLimit &&
        !text.contains('\n') &&
        !_markup.hasMatch(text)) {
      return StreamingTextLineView(text: text, style: widget.style);
    }
    // 普通围栏闭合时保留已高亮的行，避免在同一条回复里反复销毁、重建代码块。
    final opening = _codeOpening.firstMatch(text);
    if (opening != null) {
      // 分块已隔离第一个完整围栏。源码字符串中的反引号不能触发闭合或被剥掉。
      final end = text.trimRight();
      final lineStart = end.endsWith('```') ? end.lastIndexOf('\n') + 1 : -1;
      final isClosed =
          lineStart >= opening.end &&
          _codeClosing.hasMatch(end.substring(lineStart));
      return CodeBlockView(
        language: opening[1]!,
        code: text.substring(opening.end, isClosed ? lineStart : text.length),
        isStreaming: true,
        isComplete: isClosed,
      );
    }
    return AppMarkdown(content: text, style: widget.style, isStreaming: true);
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.content;
    while (true) {
      final end = _nextStreamingBoundary(text, _tailStart);
      if (end == null) break;
      _stable.add(
        RepaintBoundary(child: _markdown(text.substring(_tailStart, end))),
      );
      _tailStart = end;
    }
    final tail = text.substring(_tailStart);
    // ShaderMask 会为整个子树分配离屏图层，不能覆盖不断增高的代码块。
    final fade =
        tail.length <= _kStreamingChunkSize * 2 && !_fenceStart.hasMatch(tail);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ..._stable,
        if (tail.isNotEmpty)
          RepaintBoundary(
            child: fade
                ? _StreamTailFade(child: _markdown(tail))
                : _markdown(tail),
          ),
      ],
    );
  }
}

final _fenceStart = RegExp(r'^[ \t]*(`{3,}|~{3,})', multiLine: true);
final _fenceEnd = RegExp(r'^[ \t]*(`{3,}|~{3,})[ \t\r]*\n', multiLine: true);
final _codeOpening = RegExp(r'^```([^`\r\n]*)\r?\n');
final _codeClosing = RegExp(r'^[ \t]*`{3,}$');
final _mathDelimiter = RegExp(r'(?<!\\)(?:\$\$|\\\[|\\\])');
final _markup = RegExp(r'^(?:\s|#{1,6} |[-+] |\d+\. )|[`*_$\[\]<>|~\\]');

/// 只扫描尚未定稿的尾段。换行已经到达才固定边界，避免后续字符
/// 把最后一行变成表格、代码围栏或公式的一部分。
int? _nextStreamingBoundary(String text, int start) {
  if (text.length - start <= _kStreamingChunkSize &&
      _fenceStart.allMatches(text, start).isEmpty) {
    return null;
  }
  var inMath = false;
  for (var pos = start; pos < text.length;) {
    final newline = text.indexOf('\n', pos);
    final end = newline < 0 ? text.length : newline;
    final fence = _fenceStart.matchAsPrefix(text, pos);
    if (!inMath && fence != null) {
      if (pos > start) return pos;
      if (newline < 0) return null;
      final marker = fence[1]!;
      if (!text.contains(marker, end + 1)) return null;
      for (final close in _fenceEnd.allMatches(text, end + 1)) {
        if (close[1]!.startsWith(marker)) {
          return close.end < text.length ? close.end : null;
        }
      }
      return null;
    }

    if (!inMath &&
        pos > start &&
        end - pos > kStreamingLineLimit &&
        !_markup.hasMatch(text.substring(pos, end))) {
      return pos;
    }

    if (newline < 0 || newline + 1 >= text.length) return null;
    final line = text.substring(pos, end);
    for (final match in _mathDelimiter.allMatches(line)) {
      inMath = switch (match[0]) {
        r'\[' => true,
        r'\]' => false,
        _ => !inMath,
      };
    }
    pos = newline + 1;
    if (!inMath &&
        pos - start >= _kStreamingChunkSize &&
        !line.trimLeft().startsWith('|') &&
        !line.trimLeft().startsWith('>')) {
      return pos;
    }
  }
  return null;
}

/// Fades the bottom edge of the active streaming tail so freshly arrived
/// text “淡入” instead of popping in at full opacity — the Flutter take on
/// 千问 TypingTextView's per-character alpha gradient cursor trail. The fade
/// zone covers roughly the last line; as the text grows, earlier lines scroll
/// out of the zone and turn fully opaque. Only the tail chunk pays the
/// saveLayer, and only while streaming (finished messages render through
/// [AppMarkdown] directly).
class _StreamTailFade extends StatelessWidget {
  const _StreamTailFade({required this.child});

  final Widget child;

  /// Height (logical px) of the faded zone at the bottom of the tail chunk.
  static const double _fadeZone = 24;

  /// Alpha at the very end of the gradient — matches 千问's faintest
  /// cursor-trail step (0x4C ≈ 30%).
  static const Color _tailColor = Color(0x4CFFFFFF);

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final h = bounds.height;
        final start = h <= _fadeZone ? 0.0 : 1 - _fadeZone / h;
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.white, Colors.white, _tailColor],
          stops: [0, start, 1],
        ).createShader(bounds);
      },
      child: child,
    );
  }
}

/// Splits [src] into rendering chunks of roughly [chunkSize] chars
/// (default [_kMarkdownChunkSize]).
///
/// Cuts only at blank-line paragraph boundaries that are *outside* fenced
/// code blocks, and never right before a continuation-looking line (list
/// item, indent, blockquote, table row) so lists / tables / quotes stay in
/// one chunk. Returns `[src]` unchanged when it's short enough.
List<String> splitMarkdownChunks(String src, {int? chunkSize}) {
  final minChunk = chunkSize ?? _kMarkdownChunkSize;
  if (src.length <= minChunk * 2) return [src];
  final lines = src.split('\n');
  final chunks = <String>[];
  final current = StringBuffer();
  var currentLen = 0;
  var inFence = false;

  bool isContinuation(String line) {
    final t = line.trimLeft();
    if (t.isEmpty) return false;
    if (line.startsWith(' ') || line.startsWith('\t')) return true;
    return t.startsWith('- ') ||
        t.startsWith('* ') ||
        t.startsWith('+ ') ||
        t.startsWith('>') ||
        t.startsWith('|') ||
        RegExp(r'^\d+[.)] ').hasMatch(t);
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fenceMark = RegExp(r'^\s*(```|~~~)').hasMatch(line);
    if (fenceMark) inFence = !inFence;

    if (!inFence &&
        !fenceMark &&
        line.trim().isEmpty &&
        currentLen >= minChunk) {
      // Cut here unless the next non-empty line continues this construct.
      var j = i + 1;
      while (j < lines.length && lines[j].trim().isEmpty) {
        j++;
      }
      if (j >= lines.length || !isContinuation(lines[j])) {
        chunks.add(current.toString());
        current.clear();
        currentLen = 0;
        continue; // drop the separating blank line
      }
    }
    if (currentLen > 0) {
      current.write('\n');
      currentLen++;
    }
    current.write(line);
    currentLen += line.length;
  }
  if (currentLen > 0) chunks.add(current.toString());
  return chunks.isEmpty ? [src] : chunks;
}
