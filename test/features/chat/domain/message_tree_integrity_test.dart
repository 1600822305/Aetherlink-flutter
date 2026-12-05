import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/domain/entities/message.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_role.dart';
import 'package:aetherlink_flutter/features/chat/domain/entities/message_status.dart';
import 'package:aetherlink_flutter/features/chat/domain/message_tree_integrity.dart';
import 'package:aetherlink_flutter/shared/domain/topic.dart';

final _time = DateTime.utc(2024);
final _topic = Topic(
  id: 't',
  assistantId: 'a',
  name: 't',
  createdAt: _time,
  updatedAt: _time,
);
Message _msg(
  String id,
  int second, {
  String? parent,
  String? ask,
  int group = 0,
  bool? selected,
  MessageRole role = MessageRole.user,
}) => Message(
  id: id,
  topicId: 't',
  assistantId: 'a',
  role: role,
  status: MessageStatus.success,
  createdAt: _time.add(Duration(seconds: second)),
  parentId: parent,
  askId: ask,
  siblingsGroupId: group,
  foldSelected: selected,
);
final _root = _msg('r', 0, role: MessageRole.root);
MessageTreeIntegrityResult _analyze(List<Message> messages, {String? active}) =>
    analyzeTopicMessageTree(
      topic: _topic.copyWith(activeNodeId: active),
      messages: messages,
      createRootId: () => 'r',
    );

void main() {
  for (final hasRoot in [false, true]) {
    test('扁平历史建树（已有根=$hasRoot），保留多模型选择并幂等', () {
      final result = _analyze([
        if (hasRoot) _root,
        _msg('u', 1),
        _msg('a', 2, ask: 'u', role: MessageRole.assistant, selected: true),
        _msg('b', 3, ask: 'u', role: MessageRole.assistant),
      ]);
      expect(result.status, MessageTreeIntegrityStatus.repaired);
      expect(result.topic!.activeNodeId, 'a');
      expect(result.messages.map((m) => m.parentId), ['r', 'u', 'u']);
      expect(result.messages[1].siblingsGroupId, greaterThan(0));
      expect(
        result.messages[2].siblingsGroupId,
        result.messages[1].siblingsGroupId,
      );
      final again = _analyze([result.root!, ...result.messages], active: 'a');
      expect(again.status, MessageTreeIntegrityStatus.valid);
      expect(again.messages, result.messages);
    });
  }

  test('拼接旧历史只移动新树入口，保留真实分叉、分组和活动节点', () {
    final newer = [
      _msg('u2', 5, parent: 'r'),
      _msg('a2', 6, parent: 'u2', ask: 'u2', group: 8),
      _msg('b2', 7, parent: 'u2', ask: 'u2', group: 8, selected: true),
      _msg('fork', 8, parent: 'r'),
    ];
    final result = _analyze([
      _root,
      _msg('u', 1),
      _msg('a', 2, ask: 'u', selected: true, role: MessageRole.assistant),
      _msg('b', 3, ask: 'u', role: MessageRole.assistant),
      ...newer,
    ], active: 'u2');
    expect(result.status, MessageTreeIntegrityStatus.repaired);
    expect(result.topic!.activeNodeId, 'u2');
    final byId = {for (final m in result.messages) m.id: m};
    expect(byId['u2']!.parentId, 'a');
    expect(byId['fork']!.parentId, 'a');
    expect(byId['a2'], newer[1]);
    expect(byId['b2'], newer[2]);
    expect(byId['a']!.siblingsGroupId, greaterThan(8));
    expect(
      _analyze([result.root!, ...result.messages], active: 'u2').status,
      MessageTreeIntegrityStatus.valid,
    );
  });

  test('完整树保留中间活动节点，缺失指针沿选中子节点下潜', () {
    final messages = [
      _root,
      _msg('u', 1, parent: 'r'),
      _msg('a', 2, parent: 'u', selected: true),
      _msg('b', 3, parent: 'u'),
      _msg('c', 4, parent: 'a'),
    ];
    final valid = _analyze(messages, active: 'u');
    expect(valid.status, MessageTreeIntegrityStatus.valid);
    expect(valid.topic!.activeNodeId, 'u');
    expect(valid.messages, messages.skip(1));
    for (final active in [null, 'missing', 'r']) {
      final repaired = _analyze(messages, active: active);
      expect(repaired.topic!.activeNodeId, 'c');
      expect(repaired.messages, messages.skip(1));
    }
  });

  test('空话题清理指针且不创建根', () {
    final result = _analyze([], active: 'missing');
    expect(result.topic!.activeNodeId, isNull);
    expect(result.root, isNull);
    expect(_analyze([_root], active: 'r').topic!.activeNodeId, isNull);
  });

  final malformed = <String, List<Message>>{
    '缺父': [_root, _msg('u', 1, parent: 'missing')],
    '环': [_root, _msg('u', 1, parent: 'a'), _msg('a', 2, parent: 'u')],
    '多根': [_root, _root.copyWith(id: 'r2'), _msg('u', 1)],
    '根有父节点': [_root.copyWith(parentId: 'u'), _msg('u', 1)],
    '跨话题': [_root, _msg('u', 1, parent: 'r').copyWith(topicId: 'other')],
    '重复ID': [_root, _msg('u', 1), _msg('u', 2)],
    '无根非扁平': [_msg('u', 1, parent: 'r')],
    '同时间边界': [_root, _msg('u', 1), _msg('a', 1, parent: 'r')],
    '时间交错': [_root, _msg('u', 3), _msg('a', 2, parent: 'r')],
    '新树依赖旧消息': [_root, _msg('u', 1), _msg('a', 2, parent: 'u')],
    '跨集合askId': [_root, _msg('u', 1), _msg('a', 2, parent: 'r', ask: 'u')],
    '同askId分组切开': [
      _root,
      _msg('u', 1, ask: 'gone'),
      _msg('a', 2, parent: 'r', ask: 'gone'),
    ],
    '同分组切开': [
      _root,
      _msg('u', 1, group: 2),
      _msg('a', 2, parent: 'r', group: 2),
    ],
  };
  for (final entry in malformed.entries) {
    test('${entry.key}不生成部分修复', () {
      final result = _analyze(entry.value, active: 'a');
      expect(result.status, MessageTreeIntegrityStatus.unresolved);
      expect(result.reason, isNotEmpty);
      expect(
        result.messages,
        entry.value.where((m) => m.role != MessageRole.root),
      );
      expect(result.topic!.activeNodeId, 'a');
    });
  }

  test('长链和深环分析无需递归或逐节点祖先遍历', () {
    final chain = [
      for (var i = 0; i < 30000; i++)
        _msg('$i', i, parent: i == 0 ? 'r' : '${i - 1}'),
    ];
    final watch = Stopwatch()..start();
    expect(
      _analyze([_root, ...chain], active: '29999').status,
      MessageTreeIntegrityStatus.valid,
    );
    expect(
      _analyze([
        _root,
        chain.first.copyWith(parentId: '29999'),
        ...chain.skip(1),
      ]).status,
      MessageTreeIntegrityStatus.unresolved,
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
