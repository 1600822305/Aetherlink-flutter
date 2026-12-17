import 'package:aetherlink_html_preview/aetherlink_html_preview.dart'
    show isHtmlPreviewable;
import 'package:flutter/foundation.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/shared/utils/line_diff.dart';

import 'bare_html_fence.dart';

/// 对话里出现过的一份 HTML（某条助手消息里的一个 html 代码块）。
@immutable
class HtmlVersion {
  const HtmlVersion({
    required this.html,
    required this.messageId,
    this.createdAt,
    this.modelName,
  });

  final String html;
  final String messageId;
  final DateTime? createdAt;
  final String? modelName;
}

/// 一份 HTML 的版本序列（旧 → 新）以及当前打开的是第几个。
@immutable
class HtmlVersionSet {
  const HtmlVersionSet(this.versions, this.currentIndex);

  /// 只有当前这一份、没有可切换的历史。
  factory HtmlVersionSet.single(String html) =>
      HtmlVersionSet([HtmlVersion(html: html, messageId: '')], 0);

  final List<HtmlVersion> versions;
  final int currentIndex;

  bool get hasHistory => versions.length > 1;
}

final RegExp _fenceOpen = RegExp(r'^ {0,3}(`{3,}|~{3,})\s*([^\s`]*)');

/// 取出 [markdown] 里所有**已闭合**的 html 代码块正文（含被
/// [fenceBareHtmlDocuments] 包起来的裸文档），按出现顺序。
///
/// [detectBareDocuments] 对应侧边栏「识别整页 HTML」：关掉后正文里的裸文档
/// 不会被包成代码块，这里也不能把它算成一个版本。
List<String> extractHtmlArtifacts(
  String markdown, {
  bool detectBareDocuments = true,
}) {
  final source = detectBareDocuments
      ? fenceBareHtmlDocuments(markdown)
      : markdown;
  final lines = source.split('\n');
  final out = <String>[];
  String? fence;
  String? lang;
  final body = <String>[];
  for (final line in lines) {
    if (fence == null) {
      final m = _fenceOpen.firstMatch(line);
      if (m != null) {
        fence = m.group(1);
        lang = m.group(2);
        body.clear();
      }
      continue;
    }
    final t = line.trimLeft();
    final ch = fence[0];
    var n = 0;
    while (n < t.length && t[n] == ch) {
      n++;
    }
    if (n >= fence.length && t.substring(n).trim().isEmpty) {
      final code = body.join('\n');
      if (isHtmlPreviewable(lang ?? '', code)) out.add(code);
      fence = null;
      continue;
    }
    body.add(line);
  }
  return out;
}

/// 按时间顺序收集对话里所有助手消息中的 HTML。
List<HtmlVersion> collectHtmlVersions(
  List<ChatMessageView> messages, {
  bool detectBareDocuments = true,
}) {
  final out = <HtmlVersion>[];
  for (final m in messages) {
    if (m.role != MessageRole.assistant) continue;
    void add(String html) => out.add(
      HtmlVersion(
        html: html,
        messageId: m.id,
        createdAt: m.createdAt,
        modelName: m.modelName,
      ),
    );
    for (final block in m.blocks) {
      switch (block) {
        case MainTextBlock(:final content):
          extractHtmlArtifacts(
            content,
            detectBareDocuments: detectBareDocuments,
          ).forEach(add);
        case CodeBlock(:final content, :final language):
          if (isHtmlPreviewable(language ?? '', content)) add(content);
        default:
          break;
      }
    }
  }
  return out;
}

final RegExp _titleTag = RegExp(
  r'<title[^>]*>([\s\S]*?)</title>',
  caseSensitive: false,
);

String? _titleKey(String html) {
  final t = _titleTag
      .firstMatch(html)
      ?.group(1)
      ?.replaceAll(RegExp(r'\s+'), ' ');
  final key = t?.trim().toLowerCase();
  return key == null || key.isEmpty ? null : key;
}

/// 从 [all] 里挑出与 [current] 属于「同一个页面」的版本。
///
/// 模型迭代同一个页面时通常保留 `<title>`：有标题就按标题归组；没标题
/// 就把对话里所有同样没标题的 HTML 视为一组。连续重复的同一份内容（比如
/// 模型原样复述）只留一份。[current] 在列表里找不到时（显示前被正则规则
/// 改写过等），追加到末尾作为当前版本。
HtmlVersionSet selectRelatedVersions(List<HtmlVersion> all, String current) {
  final key = _titleKey(current);
  final group = <HtmlVersion>[];
  for (final v in all) {
    if (_titleKey(v.html) != key) continue;
    if (group.isNotEmpty && group.last.html.trim() == v.html.trim()) continue;
    group.add(v);
  }
  final target = current.trim();
  final index = group.lastIndexWhere((v) => v.html.trim() == target);
  if (index != -1) return HtmlVersionSet(group, index);
  if (group.isEmpty) return HtmlVersionSet.single(current);
  return HtmlVersionSet([
    ...group,
    HtmlVersion(html: current, messageId: ''),
  ], group.length);
}

/// 生成给 `DiffCodeView` 用的统一 diff 文本，只保留改动附近 [context] 行。
/// 两份相同时返回空串。
String buildHtmlVersionDiff(String oldText, String newText, {int context = 3}) {
  final diff = computeLineDiff(oldText, newText);
  final lines = diff.lines;
  if (diff.added == 0 && diff.removed == 0) return '';
  final keep = List<bool>.filled(lines.length, false);
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].type == DiffLineType.context) continue;
    final from = (i - context).clamp(0, lines.length - 1);
    final to = (i + context).clamp(0, lines.length - 1);
    for (var j = from; j <= to; j++) {
      keep[j] = true;
    }
  }
  final buf = StringBuffer('@@ +${diff.added} −${diff.removed} @@\n');
  var skipped = false;
  for (var i = 0; i < lines.length; i++) {
    if (!keep[i]) {
      skipped = true;
      continue;
    }
    if (skipped) {
      final at = lines[i].newLine ?? lines[i].oldLine;
      buf.writeln(at == null ? '@@ … @@' : '@@ … 第 $at 行 @@');
      skipped = false;
    }
    final l = lines[i];
    final prefix = switch (l.type) {
      DiffLineType.added => '+',
      DiffLineType.removed => '-',
      DiffLineType.context => ' ',
    };
    buf.writeln('$prefix${l.text}');
  }
  return buf.toString().trimRight();
}

/// 相对上一版的增删行数（第一版返回 null）。
({int added, int removed})? htmlVersionDelta(HtmlVersionSet set, int index) {
  if (index <= 0) return null;
  return _lineDelta(set.versions[index - 1].html, set.versions[index].html);
}

/// 每个版本相对上一版的增删行数，下标与 [htmls] 对齐，第一版为 null。
///
/// 只收 / 只回传纯数据，供版本列表经 `compute()` 放到后台 isolate 一次算完：
/// 每行一次完整的 Myers diff（diff_match_patch 单次最多可能跑到 1 秒），
/// 放在 build 里会让大页面、多版本时打开列表明显卡顿。
List<({int added, int removed})?> computeHtmlVersionDeltas(
  List<String> htmls,
) => [
  for (var i = 0; i < htmls.length; i++)
    if (i == 0) null else _lineDelta(htmls[i - 1], htmls[i]),
];

({int added, int removed}) _lineDelta(String oldText, String newText) {
  final d = computeLineDiff(oldText, newText);
  return (added: d.added, removed: d.removed);
}
