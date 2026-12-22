import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/application/agent_tool_detail.dart';
import 'package:aetherlink_flutter/features/agent/application/timeline_blocks.dart';
import 'package:aetherlink_flutter/features/agent/application/workbench_files.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_event.dart';
import 'package:aetherlink_flutter/features/agent/domain/permission_request.dart';
import 'package:aetherlink_flutter/features/agent/domain/permission_rule.dart';
import 'package:aetherlink_flutter/shared/domain/file_patch.dart';

void main() {
  const patch =
      '*** Begin Patch\n*** Update File: a\n*** Move to: lib/b\n*** Delete File: c\n*** Add File: d\n+line\n*** End Patch';
  String args(bool dryRun) => jsonEncode({'patch': patch, 'dry_run': dryRun});
  ToolCallEvent event(bool dryRun) => ToolCallEvent(
    id: 'patch-$dryRun',
    seq: 1,
    at: DateTime(2026),
    toolName: 'apply_patch',
    argSummary: '',
    state: AgentToolCallState.success,
    argsDetail: args(dryRun),
    resultDetail: jsonEncode({
      'success': true,
      'data': {'dryRun': dryRun, 'linesAdded': 1, 'linesRemoved': 9},
    }),
  );

  test('检查点覆盖全部源和目标，单工具禁令不能通过补丁绕过', () {
    final scope = resolveToolCheckpointScope('apply_patch', args(false));
    expect(scope.targetPaths, ['a', 'lib/b', 'c', 'd']);
    for (final (operation, path) in [
      ('move', 'lib/*'),
      ('delete_file', 'c'),
      ('write', 'd'),
    ]) {
      expect(
        patchHasDeniedOperation(FilePatch.fromArguments(args(false))!, [
          [
            PermissionRule(
              permission: operation,
              pattern: path,
              action: PermissionAction.deny,
            ),
          ],
        ]),
        isTrue,
      );
    }
  });

  test('结构读取和预演不建检查点，预演不影响工作台或行数', () {
    for (final tool in ['read_file_outline', 'apply_patch']) {
      expect(
        resolveToolCheckpointScope(tool, args(true)).kind,
        ToolCheckpointScopeKind.none,
      );
    }
    expect(segmentSummary(SegmentBlock([event(true)])), '预演补丁');
    expect(deriveAgentFiles([event(true)]), isEmpty);
    expect(toolLineStats(event(true)), (added: 0, removed: 0));
    expect(toolLineStats(event(false)), (added: 1, removed: 9));
    expect(
      deriveAgentFiles([event(false)]).map((e) => e.path),
      unorderedEquals(['lib/b', 'd']),
    );
  });
}
