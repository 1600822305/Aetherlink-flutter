import 'package:flutter/material.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/app_markdown.dart';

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
  const StreamingMarkdownBody({
    required this.content,
    this.style,
    this.appendMarker,
    super.key,
  });

  final Object? appendMarker;

  final String content;
  final TextStyle? style;

  @override
  State<StreamingMarkdownBody> createState() => _StreamingMarkdownBodyState();
}

class _StreamingMarkdownBodyState extends State<StreamingMarkdownBody> {
  final List<Widget> _stable = [];
  int _tailStart = 0;
  Widget? _body;

  @override
  void didUpdateWidget(StreamingMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sameStyle = widget.style == oldWidget.style;
    if (sameStyle && widget.content == oldWidget.content) return;
    _body = null;
    final knownAppend =
        widget.appendMarker != null &&
        identical(widget.appendMarker, oldWidget.appendMarker) &&
        widget.content.length >= oldWidget.content.length;
    if (!sameStyle ||
        (!knownAppend && !widget.content.startsWith(oldWidget.content))) {
      _stable.clear();
      _tailStart = 0;
    }
  }

  @override
  Widget build(BuildContext context) => _body ??= _buildBody();

  Widget _buildBody() {
    if (widget.content.length <= _kStreamingChunkSize * 2) {
      return _StreamTailFade(
        child: AppMarkdown(
          content: widget.content,
          style: widget.style,
          isStreaming: true,
        ),
      );
    }
    final start = _tailStart;
    final chunks = _splitChunks(
      widget.content.substring(start),
      _kStreamingChunkSize,
      onStableCut: (offset, text) {
        _stable.add(AppMarkdown(content: text, style: widget.style));
        _tailStart = start + offset;
      },
    );
    final tail = _StreamTailFade(
      child: AppMarkdown(
        content: chunks.last,
        style: widget.style,
        isStreaming: true,
      ),
    );
    if (_stable.isEmpty && chunks.length == 1) return tail;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ..._stable,
        for (var i = 0; i < chunks.length - 1; i++)
          AppMarkdown(content: chunks[i], style: widget.style),
        tail,
      ],
    );
  }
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
  return _splitChunks(src, chunkSize ?? _kMarkdownChunkSize);
}

final _numberedItem = RegExp(r'^\d+[.)] ');
final _fence = RegExp(r'^\s*(```|~~~)');

List<String> _splitChunks(
  String src,
  int minChunk, {
  void Function(int offset, String text)? onStableCut,
}) {
  if (src.length <= minChunk * 2 && onStableCut == null) return [src];
  final lines = src.split('\n');
  final chunks = <String>[];
  final current = StringBuffer();
  var currentLen = 0;
  var inFence = false;
  var offset = 0;

  bool isContinuation(String line) {
    final t = line.trimLeft();
    if (t.isEmpty) return false;
    if (line.startsWith(' ') || line.startsWith('\t')) return true;
    return t.startsWith('- ') ||
        t.startsWith('* ') ||
        t.startsWith('+ ') ||
        t.startsWith('>') ||
        t.startsWith('|') ||
        _numberedItem.hasMatch(t);
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    offset += line.length + 1;
    final fenceMark = _fence.hasMatch(line);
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
        final text = current.toString();
        // An unfinished next line can still become a list marker ("1" -> "1. ").
        if (onStableCut != null && j < lines.length - 1) {
          onStableCut(offset, text);
        } else {
          chunks.add(text);
        }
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
