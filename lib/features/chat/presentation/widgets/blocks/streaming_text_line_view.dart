import 'package:flutter/material.dart';

const int kStreamingLineLimit = 1536;

/// 超长单行没有可复用的换行符。以实际软换行位置固定已排版的前缀，
/// 避免每次追加都重新排版整段，也不向原文插入换行。
class StreamingTextLineView extends StatefulWidget {
  const StreamingTextLineView({
    required this.text,
    required this.style,
    this.wrap = true,
    super.key,
  });

  final String text;
  final TextStyle? style;
  final bool wrap;

  @override
  State<StreamingTextLineView> createState() => _StreamingTextLineViewState();
}

class _StreamingTextLineViewState extends State<StreamingTextLineView> {
  static const _kTarget = 1024;
  final _prefix = <Widget>[];
  int _start = 0;
  double? _width;

  void _reset() {
    _prefix.clear();
    _start = 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reset();
  }

  @override
  void didUpdateWidget(StreamingTextLineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.style != widget.style ||
        oldWidget.wrap != widget.wrap ||
        !widget.text.startsWith(oldWidget.text)) {
      _reset();
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.merge(widget.style);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);

    Widget segment(String text) => RepaintBoundary(
      child: Text(
        text,
        style: style,
        softWrap: widget.wrap,
        strutStyle: widget.wrap
            ? null
            : StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (_width != constraints.maxWidth) {
          _width = constraints.maxWidth;
          _reset();
        }

        final text = widget.text;
        while (text.length - _start > kStreamingLineLimit) {
          final sample = text.substring(_start, _start + kStreamingLineLimit);
          int count;
          if (widget.wrap) {
            final painter = TextPainter(
              text: TextSpan(text: sample, style: style),
              textScaler: scaler,
              textDirection: direction,
              locale: locale,
            )..layout(maxWidth: constraints.maxWidth);
            count = painter
                .getLineBoundary(const TextPosition(offset: _kTarget))
                .start;
            painter.dispose();
          } else {
            count = sample.characters.take(_kTarget).string.length;
          }
          if (count == 0 || count >= sample.length) break;
          _prefix.add(segment(text.substring(_start, _start + count)));
          _start += count;
        }

        final children = [..._prefix, segment(text.substring(_start))];
        return widget.wrap
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: children,
              )
            : Row(mainAxisSize: MainAxisSize.min, children: children);
      },
    );
  }
}
