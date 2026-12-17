import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/application/chat_state.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_block_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/presentation/widgets/blocks/html_preview/html_versions.dart';

ChatMessageView _msg(
  String id,
  MessageRole role,
  String text, {
  List<MessageBlock>? extra,
}) {
  final at = DateTime(2026, 1, 1, 12, int.parse(id.substring(1)));
  return ChatMessageView(
    id: id,
    role: role,
    status: MessageStatus.values.first,
    createdAt: at,
    blocks: [
      MessageBlock.mainText(
        id: '$id-b',
        messageId: id,
        status: MessageBlockStatus.values.first,
        createdAt: at,
        content: text,
      ),
      ...?extra,
    ],
  );
}

String _page(String title, String body) =>
    '<html><head><title>$title</title></head><body>$body</body></html>';

String _fenced(String html) => '改好了：\n\n```html\n$html\n```\n\n说明';

void main() {
  group('extractHtmlArtifacts', () {
    test('取已闭合的 html 代码块与裸文档，跳过其它语言和未闭合块', () {
      const md =
          '```js\nconsole.log(1)\n```\n\n'
          '```html\n<div>a</div>\n```\n\n'
          '<!DOCTYPE html>\n<html><body>b</body></html>\n\n'
          '```html\n<p>未闭合';
      expect(extractHtmlArtifacts(md), [
        '<div>a</div>',
        '<!DOCTYPE html>\n<html><body>b</body></html>',
      ]);
    });

    test('标记为 html 但没有标签的块不算', () {
      expect(extractHtmlArtifacts('```html\njust text\n```'), isEmpty);
    });
  });

  group('collectHtmlVersions / selectRelatedVersions', () {
    final v1 = _page('计算器', '<p>1</p>');
    final v2 = _page('计算器', '<p>2</p>');
    final other = _page('贪吃蛇', '<canvas></canvas>');
    final v3 = _page('  计算器 ', '<p>3</p>');

    final messages = [
      _msg('m1', MessageRole.user, _fenced(_page('计算器', 'user'))),
      _msg('m2', MessageRole.assistant, _fenced(v1)),
      _msg('m3', MessageRole.assistant, _fenced(other)),
      _msg('m4', MessageRole.assistant, _fenced(v2)),
      _msg('m5', MessageRole.assistant, _fenced(v2)),
      _msg(
        'm6',
        MessageRole.assistant,
        '没有代码',
        extra: [
          MessageBlock.code(
            id: 'm6-c',
            messageId: 'm6',
            status: MessageBlockStatus.values.first,
            createdAt: DateTime(2026),
            content: v3,
            language: 'html',
          ),
        ],
      ),
    ];

    test('只收助手消息，含 CODE 块', () {
      final all = collectHtmlVersions(messages);
      expect(all.map((v) => v.messageId), ['m2', 'm3', 'm4', 'm5', 'm6']);
    });

    test('按标题归组、去掉连续重复，定位当前版本', () {
      final set = selectRelatedVersions(collectHtmlVersions(messages), v2);
      expect(set.versions.map((v) => v.html), [v1, v2, v3]);
      expect(set.currentIndex, 1);
      expect(set.hasHistory, isTrue);
    });

    test('当前版本找不到时追加到末尾', () {
      final edited = _page('计算器', '<p>regex 改写过</p>');
      final set = selectRelatedVersions(collectHtmlVersions(messages), edited);
      expect(set.versions.length, 4);
      expect(set.currentIndex, 3);
      expect(set.versions.last.html, edited);
    });

    test('没有同组版本时只有当前一份', () {
      final set = selectRelatedVersions(const [], '<div>x</div>');
      expect(set.versions.single.html, '<div>x</div>');
      expect(set.hasHistory, isFalse);
    });

    test('无标题的 HTML 互相归为一组', () {
      final all = collectHtmlVersions([
        _msg('m1', MessageRole.assistant, _fenced('<div>a</div>')),
        _msg('m2', MessageRole.assistant, _fenced(other)),
        _msg('m3', MessageRole.assistant, _fenced('<div>b</div>')),
      ]);
      final set = selectRelatedVersions(all, '<div>b</div>');
      expect(set.versions.map((v) => v.html), ['<div>a</div>', '<div>b</div>']);
      expect(set.currentIndex, 1);
    });
  });

  group('buildHtmlVersionDiff', () {
    test('相同内容返回空串', () {
      expect(buildHtmlVersionDiff('a\nb', 'a\nb'), '');
    });

    test('只保留改动附近的上下文，并标出跳过的位置', () {
      final old = List.generate(30, (i) => 'line $i').join('\n');
      final changed = old.replaceFirst('line 20', 'LINE 20');
      final diff = buildHtmlVersionDiff(old, changed, context: 2);
      final lines = diff.split('\n');
      expect(lines.first, '@@ +1 −1 @@');
      expect(lines, contains('-line 20'));
      expect(lines, contains('+LINE 20'));
      expect(lines, contains(' line 18'));
      expect(lines, isNot(contains(' line 10')));
      expect(lines.where((l) => l.startsWith('@@ …')).length, 1);
    });
  });

  test('htmlVersionDelta 第一版为 null，之后给出增删行数', () {
    const set = HtmlVersionSet([
      HtmlVersion(html: 'a\nb', messageId: '1'),
      HtmlVersion(html: 'a\nc\nd', messageId: '2'),
    ], 1);
    expect(htmlVersionDelta(set, 0), isNull);
    final d = htmlVersionDelta(set, 1)!;
    expect((d.added, d.removed), (2, 1));
  });

  test('computeHtmlVersionDeltas 与逐个计算一致，下标对齐', () {
    final deltas = computeHtmlVersionDeltas(['a\nb', 'a\nc\nd', 'a\nc\nd']);
    expect(deltas.length, 3);
    expect(deltas[0], isNull);
    expect((deltas[1]!.added, deltas[1]!.removed), (2, 1));
    expect((deltas[2]!.added, deltas[2]!.removed), (0, 0));
    expect(computeHtmlVersionDeltas(const []), isEmpty);
  });
}
