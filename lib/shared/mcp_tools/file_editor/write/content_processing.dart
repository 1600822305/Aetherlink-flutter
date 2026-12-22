part of '../file_editor_support.dart';

// ===== content processing (shared by all write handlers) =====
//
// Models occasionally wrap whole-file content in a Markdown code fence, or send
// HTML-escaped text instead of the literal characters. The helpers below undo
// those two artefacts — but **only** when they're unambiguous, so legitimate
// file content (a Markdown doc, an HTML/XML source containing real `&lt;`) is
// never silently corrupted. The same processing runs for every write tool so a
// given input always produces the same bytes regardless of which tool wrote it.

/// Normalises model-supplied file [content] for any write tool: strips a single
/// fence that wraps the *entire* payload, then un-escapes HTML entities only
/// when the text looks fully-escaped (no raw angle brackets present).
String processIncomingContent(String content) =>
    _unescapeIfFullyEscaped(_stripWrappingCodeFence(content));

final RegExp _fenceOpener = RegExp(r'^```[A-Za-z0-9_+\-.]*\s*$');

/// Removes a Markdown code fence only when it wraps the whole content — i.e.
/// the first line is a bare fence opener (optionally with a language tag) and
/// the last non-blank line is a closing ```` ``` ````. A document that merely
/// *contains* fenced blocks is left untouched (it won't have an opener on line
/// 1 paired with a closer on the final line for the whole file).
String _stripWrappingCodeFence(String content) {
  final lines = content.split('\n');
  if (lines.length < 2) return content;
  if (!_fenceOpener.hasMatch(lines.first)) return content;

  var last = lines.length - 1;
  while (last > 0 && lines[last].trim().isEmpty) {
    last--;
  }
  if (last == 0 || lines[last].trim() != '```') return content;

  final trailingBlanks = lines.sublist(last + 1);
  final body = lines.sublist(1, last);
  return [...body, ...trailingBlanks].join('\n');
}

/// Un-escapes HTML entities only when the text appears to be *fully* escaped
/// (contains entity-encoded angle brackets but no raw `<`/`>`), which is the
/// signature of a model that escaped its whole output. Mixed content keeps its
/// literal `&lt;` / `&amp;` so HTML/XML/Markdown source survives intact.
String _unescapeIfFullyEscaped(String text) {
  if (text.isEmpty) return text;
  final hasRawAngles = text.contains('<') || text.contains('>');
  final hasEntityAngles = text.contains('&lt;') || text.contains('&gt;');
  if (hasRawAngles || !hasEntityAngles) return text;
  return text
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&#91;', '[')
      .replaceAll('&#93;', ']')
      .replaceAll('&lsqb;', '[')
      .replaceAll('&rsqb;', ']')
      .replaceAll('&amp;', '&');
}

/// Counts the lines in [text] the way an editor would: empty string → 0, and a
/// single trailing newline does **not** add a phantom extra line. Used for the
/// `totalLines` / `linesInserted` fields and the truncation guard so reported
/// counts match what the model sent.
int countLines(String text) {
  if (text.isEmpty) return 0;
  final newlines = '\n'.allMatches(text).length;
  return text.endsWith('\n') ? newlines : newlines + 1;
}

// Phrases that almost always mean the model elided real code ("// rest of code
// unchanged"). These are specific enough to block a write on their own.
final List<RegExp> _strongOmissionPatterns = [
  RegExp(r'(//|#|/\*)\s*rest\s+of\s+(the\s+)?code', caseSensitive: false),
  RegExp(
    r'(//|#|/\*)\s*rest\s+of\s+(the\s+)?(file|function|method|class)',
    caseSensitive: false,
  ),
  RegExp(r'(//|#|/\*)\s*previous\s+code', caseSensitive: false),
  RegExp(r'(//|#|/\*)\s*(code\s+)?unchanged', caseSensitive: false),
  RegExp(r'(//|#|/\*)\s*same\s+as\s+before', caseSensitive: false),
  RegExp(r'(//|#|/\*)\s*\.{3}\s*remaining', caseSensitive: false),
  RegExp(r'(//|#|/\*)\s*existing\s+code', caseSensitive: false),
];

// A bare "// ..." / "# ..." ellipsis. Common in real code/docs, so it only
// counts as suspicious when the content is also far shorter than declared.
final List<RegExp> _weakOmissionPatterns = [RegExp(r'(//|#)\s*\.{3}')];

/// Whether [content] contains a strong "rest of code unchanged"-style omission
/// marker — specific enough to reject a whole-file overwrite on its own.
bool detectStrongCodeOmission(String content) =>
    _strongOmissionPatterns.any((p) => p.hasMatch(content));

/// Whether [content] contains any omission marker (strong phrases or a bare
/// `// ...` ellipsis). Use together with a length check to avoid false alarms.
bool detectCodeOmission(String content) =>
    detectStrongCodeOmission(content) ||
    _weakOmissionPatterns.any((p) => p.hasMatch(content));

// ===== structured diff (returned by write/edit on modification) =====

/// Max diff lines included in a tool result before truncation.
const int kDiffSummaryMaxLines = 120;

/// Context lines kept around each changed run in the rendered diff.
const int kDiffSummaryContext = 2;

/// Structured summary of the change [oldText] → [newText]: `linesAdded` /
/// `linesRemoved` counts plus a unified-style `diff` text (±[kDiffSummaryContext]
/// lines of context per hunk, capped at [kDiffSummaryMaxLines] lines).
/// Returns null when the contents are identical.
Map<String, Object?>? diffSummaryJson(String oldText, String newText) {
  if (oldText == newText) return null;
  final diff = computeLineDiff(oldText, newText);
  return {
    'linesAdded': diff.added,
    'linesRemoved': diff.removed,
    'diff': renderCompactDiff(diff),
  };
}

/// Renders [diff] as unified-style text: changed lines prefixed `+`/`-`,
/// [context] lines of surrounding context, hunks separated by `…`, truncated
/// at [maxLines] with a trailing marker.
String renderCompactDiff(
  LineDiff diff, {
  int context = kDiffSummaryContext,
  int maxLines = kDiffSummaryMaxLines,
}) {
  final lines = diff.lines;
  // Mark which indices to keep: changed lines and ±context around them.
  final keep = List<bool>.filled(lines.length, false);
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].type == DiffLineType.context) continue;
    final lo = i - context < 0 ? 0 : i - context;
    final hi = i + context >= lines.length ? lines.length - 1 : i + context;
    for (var j = lo; j <= hi; j++) {
      keep[j] = true;
    }
  }
  final out = <String>[];
  var inGap = false;
  for (var i = 0; i < lines.length; i++) {
    if (!keep[i]) {
      if (!inGap && out.isNotEmpty) {
        out.add('…');
        inGap = true;
      }
      continue;
    }
    inGap = false;
    if (out.length >= maxLines) {
      out.add('…（diff 过长，已截断）');
      break;
    }
    final l = lines[i];
    final prefix = switch (l.type) {
      DiffLineType.added => '+',
      DiffLineType.removed => '-',
      DiffLineType.context => ' ',
    };
    out.add('$prefix${l.text}');
  }
  return out.join('\n');
}
