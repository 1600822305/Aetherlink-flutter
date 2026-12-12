import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/engine/compaction/agent_compaction.dart';
import 'package:aetherlink_flutter/features/agent/data/datasources/local/agent_converters.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';

void main() {
  final at = DateTime.fromMillisecondsSinceEpoch(1700000000000);

  group('CheckpointEvent 编解码', () {
    test('kind 为 checkpoint，payload 含扩展字段往返无损', () {
      final event = CheckpointEvent(
        id: 'ck-1',
        seq: 3,
        at: at,
        commits: const {'/ws/app': 'abc123def456', '/ws/lib': 'fed654cba321'},
        headCommits: const {
          '/ws/app': '111122223333',
          '/ws/lib': '444455556666',
        },
        skippedFiles: const {
          '/ws/app': ['assets/model.bin', 'data/big.zip'],
        },
        conversationOnly: false,
        label: '修复登录问题',
      );
      expect(agentEventKind(event), 'checkpoint');
      final decoded = decodeAgentEvent(
        id: event.id,
        seq: event.seq,
        at: event.at,
        kind: agentEventKind(event),
        payloadJson: encodeAgentEventPayload(event),
      );
      expect(decoded, isA<CheckpointEvent>());
      final checkpoint = decoded as CheckpointEvent;
      expect(checkpoint.commits, {
        '/ws/app': 'abc123def456',
        '/ws/lib': 'fed654cba321',
      });
      expect(checkpoint.headCommits, {
        '/ws/app': '111122223333',
        '/ws/lib': '444455556666',
      });
      expect(checkpoint.skippedFiles, {
        '/ws/app': ['assets/model.bin', 'data/big.zip'],
      });
      expect(checkpoint.conversationOnly, isFalse);
      expect(checkpoint.label, '修复登录问题');
    });

    test('conversationOnly 锚点往返无损且向后兼容缺失扩展字段的旧数据', () {
      final anchor = CheckpointEvent(
        id: 'ck-conv',
        seq: 2,
        at: at,
        commits: const {},
        conversationOnly: true,
        label: '只读提问',
      );
      final decodedAnchor =
          decodeAgentEvent(
                id: anchor.id,
                seq: anchor.seq,
                at: anchor.at,
                kind: 'checkpoint',
                payloadJson: encodeAgentEventPayload(anchor),
              )
              as CheckpointEvent;
      expect(decodedAnchor.commits, isEmpty);
      expect(decodedAnchor.conversationOnly, isTrue);
      expect(decodedAnchor.headCommits, isEmpty);
      expect(decodedAnchor.skippedFiles, isEmpty);

      final legacyDecoded =
          decodeAgentEvent(
                id: 'ck-old',
                seq: 1,
                at: at,
                kind: 'checkpoint',
                payloadJson: jsonEncode({
                  'commits': {'/ws/a': 'sha-1'},
                  'label': '历史版本检查点',
                }),
              )
              as CheckpointEvent;
      expect(legacyDecoded.commits, {'/ws/a': 'sha-1'});
      expect(legacyDecoded.headCommits, isEmpty);
      expect(legacyDecoded.skippedFiles, isEmpty);
      expect(legacyDecoded.conversationOnly, isFalse);
    });

    test('旧单仓库 payload（commit 字符串）解码为空键映射', () {
      final decoded = decodeAgentEvent(
        id: 'ck-legacy',
        seq: 1,
        at: at,
        kind: 'checkpoint',
        payloadJson: jsonEncode({'commit': 'abc123', 'label': '旧数据'}),
      );
      final checkpoint = decoded as CheckpointEvent;
      expect(checkpoint.commits, {'': 'abc123'});
      expect(checkpoint.label, '旧数据');
    });
  });

  group('检查点与上下文', () {
    test('foldCompactedEvents 跳过检查点（不进模型上下文）', () {
      final events = <AgentEvent>[
        CheckpointEvent(id: 'ck-1', seq: 1, at: at, commits: const {'': 'abc'}),
        UserMessageEvent(id: 'um-1', seq: 2, at: at, text: '你好'),
      ];
      final folded = foldCompactedEvents(events);
      expect(folded, hasLength(1));
      expect(folded.single, isA<UserMessageEvent>());
    });

    test('contextCharsOf 对检查点计 0', () {
      final event = CheckpointEvent(
        id: 'ck-1',
        seq: 1,
        at: at,
        commits: const {'': 'abc'},
      );
      expect(contextCharsOf(event), 0);
    });
  });
}
