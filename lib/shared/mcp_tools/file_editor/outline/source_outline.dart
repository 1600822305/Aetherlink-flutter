import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/outline/source_mask.dart';

class SourceSymbol {
  SourceSymbol(this.kind, this.name, this.start, this.depth) : end = start;
  final String kind;
  final String name;
  final int start;
  final int depth;
  int end;

  bool get isContainer =>
      kind != 'function' && kind != 'method' && kind != 'getter';
  String get label => '${'  ' * depth.clamp(0, 12)}$kind $name  L$start–$end';
}

const kOutlineLanguages = <String, String>{
  'dart': 'Dart',
  'js': 'JavaScript',
  'jsx': 'JavaScript',
  'mjs': 'JavaScript',
  'cjs': 'JavaScript',
  'ts': 'TypeScript',
  'tsx': 'TypeScript',
  'mts': 'TypeScript',
  'cts': 'TypeScript',
  'py': 'Python',
  'pyi': 'Python',
  'java': 'Java',
  'kt': 'Kotlin',
  'kts': 'Kotlin',
};

List<SourceSymbol> sourceOutline(String source, String language) {
  final python = language == 'Python';
  final js = language == 'JavaScript' || language == 'TypeScript';
  final text = maskSource(source, python: python, javascript: js);
  if (python) return _python(text, source);
  return _braces(text, js: js, kotlin: language == 'Kotlin');
}

final _pythonDef = RegExp(r'^(?:async\s+)?(class|def)\s+([^\s(:\[]+)');
List<SourceSymbol> _python(String text, String raw) {
  final lines = text.split('\n');
  final original = raw.split('\n');
  final pending = <({int indent, SourceSymbol node})>[];
  final result = <SourceSymbol>[];
  var last = 0;
  var brackets = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].replaceAll('\t', '        ');
    final trimmed = line.trimLeft();
    if (trimmed.trim().isEmpty) {
      if (original[i].trim().isNotEmpty &&
          !original[i].trimLeft().startsWith('#')) {
        last = i + 1;
      }
      continue;
    }
    if (brackets == 0) {
      final indent = line.length - trimmed.length;
      while (pending.isNotEmpty && pending.last.indent >= indent) {
        pending.removeLast().node.end = last;
      }
      final match = _pythonDef.firstMatch(trimmed);
      if (match != null) {
        final kind = match[1] == 'class'
            ? 'class'
            : pending.isNotEmpty && pending.last.node.kind == 'class'
            ? 'method'
            : 'function';
        final node = SourceSymbol(kind, match[2]!, i + 1, pending.length);
        result.add(node);
        pending.add((indent: indent, node: node));
      }
    }
    last = i + 1;
    for (final c in trimmed.codeUnits) {
      if (c == 40 || c == 91 || c == 123) brackets++;
      if ((c == 41 || c == 93 || c == 125) && brackets > 0) brackets--;
    }
  }
  for (final entry in pending) {
    entry.node.end = last;
  }
  return result;
}

final _type = RegExp(
  r'\b(class|mixin|extension(?: type)?|enum|interface|object|record|namespace)\s+([\w$]+)',
);
final _function = RegExp(
  r'\b(?:function|fun)\b\s*\*?\s*(?:<[^>]+>\s*)?(?:[\w$]+\.)?([\w$]+)',
);
final _getter = RegExp(r'\bget\s+([\w$]+)');
final _named = RegExp(r'([\w$]+(?:\.[\w$]+)?)\s*(?:<[^(){};]*>)?\s*$');
final _assignment = RegExp(
  r'([\w$]+)\s*(?::[^=]+)?=\s*(?:async\s+)?(?:function\b|\(|[\w$]+\s*=>)',
);
final _annotation = RegExp(r'^@[\w$.]+(?:\([^()]*\))?\s*');
final _whitespace = RegExp(r'\s+');
final _control = RegExp(
  r'^(?:if|switch|catch|for|while|return|throw|import|assert|super|this|new)\b',
);

({String kind, String name})? _declaration(
  String header,
  bool member, {
  required bool expression,
}) {
  var s = header.replaceAll(_whitespace, ' ').trim();
  while (s.startsWith('@')) {
    final stripped = s.replaceFirst(_annotation, '');
    if (stripped == s) break;
    s = stripped;
  }
  if (s.isEmpty || _control.hasMatch(s)) return null;
  final type = _type.firstMatch(s);
  if (type != null && !s.substring(0, type.start).contains('=')) {
    return (kind: type[1]!, name: type[2]!);
  }
  final kind = member ? 'method' : 'function';
  if (s.contains('=>') || s.contains('function')) {
    final assigned = _assignment.firstMatch(s);
    if (assigned != null) return (kind: kind, name: assigned[1]!);
  }
  final fun = _function.firstMatch(s);
  if (fun != null) return (kind: kind, name: fun[1]!);
  final getter = _getter.firstMatch(s);
  if (getter != null) return (kind: 'getter', name: getter[1]!);
  final paren = s.indexOf('(');
  if (paren < 1) return null;
  final prefix = s.substring(0, paren).trim();
  if (prefix.contains('=') || prefix.contains(':')) return null;
  final name = _named.firstMatch(prefix)?[1];
  if (name == null || name == 'Function' || _control.hasMatch(name)) {
    return null;
  }
  if (expression && !member && !s.contains('=>')) return null;
  return (kind: kind, name: name);
}

List<SourceSymbol> _braces(
  String text, {
  required bool js,
  required bool kotlin,
}) {
  final result = <SourceSymbol>[];
  final stack = <SourceSymbol?>[];
  final header = StringBuffer();
  var start = 0;
  var line = 1;
  var parens = 0;
  var brackets = 0;
  var ignored = 0;
  void reset() {
    header.clear();
    start = 0;
  }

  SourceSymbol? emit({required bool expression}) {
    final decl = _declaration(
      header.toString(),
      stack.isNotEmpty,
      expression: expression,
    );
    if (decl == null) return null;
    final item = SourceSymbol(decl.kind, decl.name, start, stack.length)
      ..end = line;
    result.add(item);
    return item;
  }

  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (ignored > 0) {
      if (c == '{') ignored++;
      if (c == '}' && --ignored == 0) {
        final item = stack.removeLast();
        if (item != null) item.end = line;
        reset();
      }
      if (c == '\n') line++;
      continue;
    }
    if (c == '(') parens++;
    if (c == ')' && parens > 0) parens--;
    if (c == '[') brackets++;
    if (c == ']' && brackets > 0) brackets--;
    if (parens == 0 && brackets == 0) {
      if (c == '{') {
        final item = emit(expression: false);
        stack.add(item);
        if (item == null || !item.isContainer) ignored = 1;
        reset();
        continue;
      }
      if (c == '}') {
        if (stack.isNotEmpty) {
          final item = stack.removeLast();
          if (item != null) item.end = line;
        }
        reset();
        continue;
      }
      if (c == ';') {
        emit(expression: true);
        reset();
        continue;
      }
      if (c == '\n' && (js || kotlin) && header.isNotEmpty) {
        final s = header.toString().trim();
        if (s.startsWith('@') && !s.contains(' ')) {
          reset();
        } else if (s.startsWith('import ') ||
            s.startsWith('package ') ||
            (s.contains('=') && !s.endsWith('=') && !s.endsWith('=>')) ||
            (kotlin && (s.startsWith('val ') || s.startsWith('var ')))) {
          emit(expression: true);
          reset();
        }
      }
    }
    if (start == 0 && c.trim().isNotEmpty) start = line;
    if (start != 0 && header.length < 4096) header.write(c);
    if (c == '\n') line++;
  }
  if (header.isNotEmpty) emit(expression: true);
  for (final item in stack) {
    if (item != null) item.end = line;
  }
  return result;
}
