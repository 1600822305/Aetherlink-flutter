import 'dart:typed_data';

/// 前缀固定，后缀循环覆盖。按 Dart 字符串的 UTF-16 偏移计数。
class TerminalOutputBuffer {
  TerminalOutputBuffer({required this.headLimit, required this.tailLimit})
    : assert(headLimit >= 0 && tailLimit > 0),
      _data = Uint16List(headLimit + tailLimit);

  final int headLimit;
  final int tailLimit;
  final Uint16List _data;
  int _length = 0;
  int _next = 0;
  int _headEnd = 0;
  final _boundary = TerminalEscapeBoundary();

  int get retainedLength => _length > _data.length ? _data.length : _length;
  bool get isTruncated => _length > _data.length;

  void write(String text) {
    for (var i = 0; i < text.length; i++) {
      if (_length == _data.length) {
        // 首次覆盖时才需要处理被截断的前缀。
        for (var j = 0; j < headLimit; j++) {
          _boundary.accept(_data[j]);
          if (_boundary.isPlain) _headEnd = j + 1;
        }
        if (_headEnd > 0 && _isHigh(_data[_headEnd - 1])) _headEnd--;
      }
      if (_length >= _data.length) _boundary.accept(_data[_next]);
      _data[_next++] = text.codeUnitAt(i);
      if (_next == _data.length) _next = headLimit;
      _length++;
    }
  }

  String _tail(int count) {
    final start = _next - count;
    if (start >= headLimit) return String.fromCharCodes(_data, start, _next);
    return String.fromCharCodes(_data, start + tailLimit) +
        String.fromCharCodes(_data, headLimit, _next);
  }

  String tail(int count) {
    final n = count.clamp(0, retainedLength);
    if (!isTruncated) {
      return String.fromCharCodes(_data, _length - n, _length);
    }
    return _tail(n.clamp(0, tailLimit));
  }

  String render() {
    if (!isTruncated) return String.fromCharCodes(_data, 0, _length);
    final head = String.fromCharCodes(_data, 0, _headEnd);
    final tail = _tail(tailLimit);
    String marker(int skipped) => '\n…（中间省略 $skipped 字符）…\n';
    final reserve = marker(_length).length;
    final start = _boundary.copy().safeStart(
      tail,
      reserve.clamp(0, tail.length),
    );
    return head +
        marker(_length - head.length - tail.length + start) +
        tail.substring(start);
  }
}

bool _isHigh(int unit) => unit >= 0xd800 && unit <= 0xdbff;
bool _isLow(int unit) => unit >= 0xdc00 && unit <= 0xdfff;

/// 截断点落在代理对、CSI、OSC 或字符串控制序列中时跳过残片。
int terminalSafeStart(String text, int offset) =>
    TerminalEscapeBoundary().safeStart(text, offset);

enum _Escape { plain, esc, csi, string, stringEsc, intermediate }

class TerminalEscapeBoundary {
  _Escape _state = _Escape.plain;
  bool get isPlain => _state == _Escape.plain;
  TerminalEscapeBoundary copy() => TerminalEscapeBoundary().._state = _state;

  void accept(int c) {
    switch (_state) {
      case _Escape.plain:
        if (c == 0x1b) _state = _Escape.esc;
      case _Escape.esc:
        _state = switch (c) {
          0x5b => _Escape.csi,
          0x5d || 0x50 || 0x5f || 0x5e || 0x58 => _Escape.string,
          >= 0x20 && <= 0x2f => _Escape.intermediate,
          _ => _Escape.plain,
        };
      case _Escape.intermediate:
        if (c >= 0x30) _state = _Escape.plain;
      case _Escape.csi:
        if (c >= 0x40 && c <= 0x7e) _state = _Escape.plain;
      case _Escape.string:
        if (c == 7 || c == 0x9c) _state = _Escape.plain;
        if (c == 0x1b) _state = _Escape.stringEsc;
      case _Escape.stringEsc:
        _state = c == 0x5c ? _Escape.plain : _Escape.string;
    }
  }

  int safeStart(String text, int offset) {
    var i = 0;
    while (i < offset || (!isPlain && i < text.length)) {
      if (isPlain) {
        final escape = text.indexOf('\x1b', i);
        if (escape < 0 || escape >= offset) {
          i = offset;
          break;
        }
        i = escape;
      }
      accept(text.codeUnitAt(i++));
    }
    if (i < text.length && _isLow(text.codeUnitAt(i))) i++;
    return i;
  }
}
