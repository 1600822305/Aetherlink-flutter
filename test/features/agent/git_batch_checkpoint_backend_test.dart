import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';
import 'package:aetherlink_flutter/features/workspace/application/workspace_git_status.dart';

class _RecordingTarget implements CheckpointWorkspaceTarget {
  _RecordingTarget({
    required this.workspaceId,
    required this.workspaceRoot,
    required this.repos,
    required this.onExec,
  });

  @override
  final String workspaceId;
  @override
  final String workspaceRoot;
  @override
  bool get canExec => true;
  final List<String> repos;
  final Future<CheckpointExecResult> Function(
    String command,
    String? workingDirectory,
  )
  onExec;

  int discoverCount = 0;
  final List<String> commands = [];

  @override
  Future<CheckpointRepoDiscovery> discoverRepos({
    Future<void>? cancelSignal,
  }) async {
    discoverCount++;
    return CheckpointRepoDiscovery(roots: repos, physicalRoot: workspaceRoot);
  }

  @override
  Future<CheckpointExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
  }) {
    commands.add(command);
    return onExec(command, workingDirectory);
  }
}

void main() {
  group('discoverGitRepos 命令构造与解析', () {
    test('命令包含 -mindepth 1、真实 -prune 与物理路径输出', () {
      final cmd = buildDiscoverGitReposCommand('/ws/build', maxRepos: 12);
      expect(cmd, contains('-mindepth 1'));
      expect(cmd, contains('-prune -name .git -print'));
      expect(cmd, contains('head -n 13'));
      expect(cmd, contains('pwd -P'));
      expect(cmd, isNot(contains('! -path')));
    });

    test('TOP 命中时直接返回单仓库且不截断', () {
      final res = parseDiscoverGitReposOutput(
        'REAL:/real/ws/sub\nTOP:/real/ws\n/real/ws/a/.git\n',
        maxRepos: 12,
      );
      expect(res.roots, ['/real/ws']);
      expect(res.truncated, isFalse);
      expect(res.physicalRoot, '/real/ws/sub');
    });

    test('超过上限时显式标记 truncated 并截取到 maxRepos', () {
      final lines = [
        'REAL:/ws',
        for (var i = 1; i <= 5; i++) '/ws/repo-$i/.git',
      ].join('\n');
      final res = parseDiscoverGitReposOutput(lines, maxRepos: 3);
      expect(res.truncated, isTrue);
      expect(res.roots, ['/ws/repo-1', '/ws/repo-2', '/ws/repo-3']);
    });
  });

  group('GitBatchCheckpointBackend 命令安全约束', () {
    test('批量预览零写入原对象库且拆分 --name-status 与 --numstat', () {
      final cmd = GitBatchCheckpointBackend.buildBatchPreviewCommand(
        repos: const [('/ws/a', '1111111'), ('/ws/b', '2222222')],
        skippedFiles: const {
          '/ws/a': ['assets/big.bin'],
        },
      );
      expect(cmd, contains('GIT_OBJECT_DIRECTORY='));
      expect(cmd, contains('/info/alternates'));
      expect(cmd, contains('--name-status --no-renames -z'));
      expect(cmd, contains('--numstat --no-renames -z'));
      expect(cmd, isNot(contains('--name-status --numstat')));
      expect(cmd, contains('/assets/big.bin'));
    });

    test('批量回滚不含 macOS 不兼容的 xargs -r、排除跳过大文件并清理空目录', () {
      final cmd = GitBatchCheckpointBackend.buildBatchRestoreCommand(
        repos: const [('/ws/a', '1111111', '9999999')],
        skippedFiles: const {
          '/ws/a': ['models/weights.bin'],
        },
      );
      expect(cmd, isNot(contains('xargs -0 -r')));
      expect(cmd, contains('xargs -0 rm -f --'));
      expect(cmd, contains(':(literal,exclude)models/weights.bin'));
      expect(cmd, contains('rmdir --'));
    });

    test('截断白名单清理按 objectname 比对且多任务清理合入单次脚本', () {
      final pruneCmd =
          GitBatchCheckpointBackend.buildPruneUnreferencedRefsCommand(
            taskId: 'task-1',
            keepCommitsByRepo: const {
              '/ws/a': {'aaa111', 'bbb222'},
            },
          );
      expect(pruneCmd, contains('%(objectname) %(refname)'));
      expect(pruneCmd, contains('|aaa111|bbb222|'));

      final cleanupCmd =
          GitBatchCheckpointBackend.buildBatchCleanupTasksCommand(
            repoRoots: const ['/ws/a', '/ws/b'],
            taskIds: const ['t-1', 't-2', 't-3'],
          );
      expect(cleanupCmd, contains('ckpt-index-t-1'));
      expect(cleanupCmd, contains('ckpt-index-t-2'));
      expect(cleanupCmd, contains('ckpt-index-t-3'));
      expect(cleanupCmd, contains('/ws/a'));
      expect(cleanupCmd, contains('/ws/b'));
    });
  });

  group('GitBatchCheckpointBackend 魔数协议解析', () {
    const m = GitBatchCheckpointBackend.kRecordMagic;
    const s = GitBatchCheckpointBackend.kFieldSep;

    test('批量快照解析忽略 login shell 杂音并提取 OK/SAME/HEAD/SKIPPED/ERR', () {
      final raw =
          'Welcome to Alpine Linux!\n'
          '$m/ws/a${s}OK:aaaa1111\nHEAD:hhhh1111\nSKIPPED:big.apk\n'
          '$m/ws/b${s}SAME:bbbb2222\nHEAD:hhhh2222\n'
          '$m/ws/c${s}ERR:fatal: bad repo\n';
      final outcomes = GitBatchCheckpointBackend.parseBatchSnapshotOutput(raw);
      expect(outcomes, hasLength(3));
      expect(outcomes[0].repoRoot, '/ws/a');
      expect(outcomes[0].commit, 'aaaa1111');
      expect(outcomes[0].reused, isFalse);
      expect(outcomes[0].headCommit, 'hhhh1111');
      expect(outcomes[0].skippedFiles, ['big.apk']);

      expect(outcomes[1].repoRoot, '/ws/b');
      expect(outcomes[1].commit, 'bbbb2222');
      expect(outcomes[1].reused, isTrue);

      expect(outcomes[2].repoRoot, '/ws/c');
      expect(outcomes[2].commit, isNull);
      expect(outcomes[2].error, contains('bad repo'));
    });

    test('批量预览解析合并 --name-status -z 与 --numstat -z 且支持截断与 MISSING', () {
      const nameStatus = 'A\x00new.dart\x00M\x00lib/a.dart\x00D\x00old.bin\x00';
      const numstat =
          '12\t0\tnew.dart\x003\t1\tlib/a.dart\x00-\t-\told.bin\x00';
      final raw =
          'MOTD noise\n'
          '$m/ws/app${s}OK:head123$s$nameStatus$s$numstat'
          '$m/ws/gone${s}MISSING';
      final outcomes = GitBatchCheckpointBackend.parseBatchPreviewOutput(
        raw,
        maxFilesPerRepo: 2,
      );
      expect(outcomes, hasLength(2));
      final app = outcomes[0];
      expect(app.headCommit, 'head123');
      expect(app.truncatedTotal, 3);
      expect(app.files, hasLength(2));
      // 排序后 lib/a.dart 在前、new.dart 次之。
      expect(app.files[0].path, 'lib/a.dart');
      expect(app.files[0].kind, RollbackFileKind.modified);
      expect(app.files[0].insertions, 3);
      expect(app.files[0].deletions, 1);
      expect(app.files[1].path, 'new.dart');
      expect(app.files[1].kind, RollbackFileKind.added);
      expect(app.files[1].insertions, 12);

      expect(outcomes[1].missing, isTrue);
    });

    test('批量还原解析支持 SKIP / OK / ERR', () {
      final raw =
          '$m/ws/a${s}SKIP'
          '$m/ws/b${s}OK${s}A\x00x.txt\x00M\x00y.txt\x00'
          '$m/ws/c${s}ERR:permission denied';
      final outcomes = GitBatchCheckpointBackend.parseBatchRestoreOutput(raw);
      expect(outcomes, hasLength(3));
      expect(outcomes[0].skipped, isTrue);
      expect(outcomes[1].files.map((f) => f.path), ['x.txt', 'y.txt']);
      expect(outcomes[2].error, 'permission denied');
    });
  });

  group('GitBatchCheckpointBackend 12 仓库 exec 次数与异常处理验证', () {
    const m = GitBatchCheckpointBackend.kRecordMagic;
    const s = GitBatchCheckpointBackend.kFieldSep;

    final twelveRepos = [for (var i = 1; i <= 12; i++) '/ws/repo-$i'];

    test('12 仓库创建=1次exec、预览=1次exec且0次find、单文件diff=1次exec且0次find', () async {
      final target = _RecordingTarget(
        workspaceId: 'ws-1',
        workspaceRoot: '/ws',
        repos: twelveRepos,
        onExec: (cmd, cwd) async {
          if (cmd.contains('GIT_OBJECT_DIRECTORY=')) {
            final out = [
              for (final r in twelveRepos)
                '$m$r${s}OK:head-$r${s}M\x00a.dart\x00${s}2\t1\ta.dart\x00',
            ].join();
            return CheckpointExecResult(stdout: out, stderr: '', exitCode: 0);
          }
          if (cmd.contains('diff --no-color')) {
            return const CheckpointExecResult(
              stdout: '+hello\n',
              stderr: '',
              exitCode: 0,
            );
          }
          final out = [
            for (var i = 0; i < twelveRepos.length; i++)
              '$m${twelveRepos[i]}${s}OK:commit-${i + 1}\nHEAD:head-${i + 1}\n',
          ].join();
          return CheckpointExecResult(stdout: out, stderr: '', exitCode: 0);
        },
      );
      final backend = GitBatchCheckpointBackend(
        resolveTarget: (_) async => (target: target, unavailableReason: null),
      );

      final ckpt = await backend.createCheckpoint(
        taskId: 'task-1',
        workspaceId: 'ws-1',
      );
      expect(ckpt.commits, hasLength(12));
      expect(target.discoverCount, 1);
      expect(target.commands, hasLength(1));

      final preview = await backend.previewRollback(
        workspaceId: 'ws-1',
        commits: ckpt.commits!,
      );
      expect(preview.files, hasLength(12));
      expect(target.discoverCount, 1); // 预览不重跑 find
      expect(target.commands, hasLength(2));

      final diff = await backend.loadFileDiff(
        workspaceId: 'ws-1',
        commits: ckpt.commits!,
        file: preview.files.first,
      );
      expect(diff, '+hello\n');
      expect(target.discoverCount, 1); // 单文件 diff 不重跑 find
      expect(target.commands, hasLength(3));
    });

    test('12 仓库回滚=2次exec，部分失败时抛出带 safetyCommits 的部分失败异常', () async {
      var callIndex = 0;
      final target = _RecordingTarget(
        workspaceId: 'ws-1',
        workspaceRoot: '/ws',
        repos: twelveRepos,
        onExec: (cmd, cwd) async {
          callIndex++;
          if (callIndex == 1) {
            final out = [
              for (var i = 0; i < twelveRepos.length; i++)
                '$m${twelveRepos[i]}${s}OK:safety-${i + 1}\n',
            ].join();
            return CheckpointExecResult(stdout: out, stderr: '', exitCode: 0);
          }
          final out = [
            '$m${twelveRepos[0]}${s}OK${s}M\x00a.dart\x00',
            '$m${twelveRepos[1]}${s}ERR:disk full',
            for (var i = 2; i < twelveRepos.length; i++)
              '$m${twelveRepos[i]}${s}OK$s',
          ].join();
          return CheckpointExecResult(stdout: out, stderr: '', exitCode: 0);
        },
      );
      final backend = GitBatchCheckpointBackend(
        resolveTarget: (_) async => (target: target, unavailableReason: null),
      );
      final targetCommits = {
        for (var i = 0; i < twelveRepos.length; i++)
          twelveRepos[i]: 'old-${i + 1}',
      };

      await expectLater(
        () => backend.rollback(
          taskId: 'task-1',
          workspaceId: 'ws-1',
          commits: targetCommits,
        ),
        throwsA(
          isA<CheckpointRollbackPartialFailure>().having(
            (e) => e.safetyCommits.length,
            'safetyCommits.length',
            12,
          ),
        ),
      );
      expect(target.discoverCount, 0);
      expect(target.commands, hasLength(2));
    });

    test('20 个任务批量清理合并为 1 次 exec', () async {
      final target = _RecordingTarget(
        workspaceId: 'ws-1',
        workspaceRoot: '/ws',
        repos: twelveRepos,
        onExec: (_, _) async =>
            const CheckpointExecResult(stdout: '', stderr: '', exitCode: 0),
      );
      final backend = GitBatchCheckpointBackend(
        resolveTarget: (_) async => (target: target, unavailableReason: null),
      );

      await backend.cleanupTasks(
        workspaceId: 'ws-1',
        taskIds: [for (var i = 1; i <= 20; i++) 'task-$i'],
        knownRepoRoots: twelveRepos,
      );
      expect(target.discoverCount, 0);
      expect(target.commands, hasLength(1));
    });

    test('matchTargetRepos 支持相对路径、嵌套子仓最长前缀匹配、symlink 物理根归一化与越界兜底', () {
      const repos = [
        '/real/ws/repo-a',
        '/real/ws/repo-a/sub-repo',
        '/real/ws/repo-b',
      ];

      // 相对路径命中嵌套子仓（最长前缀）
      expect(
        GitBatchCheckpointBackend.matchTargetRepos(
          repoRoots: repos,
          workspaceRoot: '/link/ws',
          physicalRoot: '/real/ws',
          targetPaths: const ['repo-a/sub-repo/lib/x.dart'],
        ),
        ['/real/ws/repo-a/sub-repo'],
      );

      // 逻辑绝对路径经 symlink 归一化命中物理仓库根
      expect(
        GitBatchCheckpointBackend.matchTargetRepos(
          repoRoots: repos,
          workspaceRoot: '/link/ws',
          physicalRoot: '/real/ws',
          targetPaths: const ['/link/ws/repo-b/main.dart'],
        ),
        ['/real/ws/repo-b'],
      );

      // 任一路径落在已知仓库之外时返回 null（兜底全量仓库）
      expect(
        GitBatchCheckpointBackend.matchTargetRepos(
          repoRoots: repos,
          workspaceRoot: '/link/ws',
          physicalRoot: '/real/ws',
          targetPaths: const ['repo-a/a.dart', '/etc/hosts'],
        ),
        isNull,
      );
    });

    test('单仓按需快照仅对匹配仓库发 1 次 exec；已拍仓命中时 0 次 exec', () async {
      final target = _RecordingTarget(
        workspaceId: 'ws-1',
        workspaceRoot: '/ws',
        repos: const ['/ws/repo-a', '/ws/repo-b', '/ws/repo-c'],
        onExec: (cmd, _) async => const CheckpointExecResult(
          stdout:
              '${GitBatchCheckpointBackend.kRecordMagic}/ws/repo-b'
              '${GitBatchCheckpointBackend.kFieldSep}OK:sha-b1\nHEAD:head-b1\n',
          stderr: '',
          exitCode: 0,
        ),
      );
      final backend = GitBatchCheckpointBackend(
        resolveTarget: (_) async => (target: target, unavailableReason: null),
      );

      final res1 = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-1',
        targetPaths: const ['repo-b/src/app.dart'],
      );
      expect(res1.commits, {'/ws/repo-b': 'sha-b1'});
      expect(target.commands, hasLength(1));
      expect(target.commands.single, contains('/ws/repo-b'));
      expect(target.commands.single, isNot(contains('/ws/repo-a')));
      expect(target.commands.single, isNot(contains('/ws/repo-c')));

      // repo-b 已在本轮快照集合内：直接 0 次 exec 返回空 commits
      final res2 = await backend.createCheckpoint(
        taskId: 't1',
        workspaceId: 'ws-1',
        targetPaths: const ['repo-b/src/other.dart'],
        alreadySnapshottedRepos: const {'/ws/repo-b'},
      );
      expect(res2.commits, isEmpty);
      expect(target.commands, hasLength(1));
    });

    test('formatAddedFilePreview 正确格式化文本、超限截断与二进制提示', () {
      expect(
        GitBatchCheckpointBackend.formatAddedFilePreview(
          path: 'bin/a.png',
          stdout: 'BINARY',
        ),
        contains('二进制文件'),
      );
      final textPreview = GitBatchCheckpointBackend.formatAddedFilePreview(
        path: 'lib/new.dart',
        stdout: 'TEXT:12\nline1\nline2\n',
      );
      expect(textPreview, contains('--- /dev/null'));
      expect(textPreview, contains('+++ b/lib/new.dart'));
      expect(textPreview, contains('+line1\n+line2'));

      final bigBody = List.generate(210, (i) => 'row-$i').join('\n');
      final truncatedPreview = GitBatchCheckpointBackend.formatAddedFilePreview(
        path: 'lib/big.txt',
        stdout: 'TEXT:99999\n$bigBody',
      );
      expect(truncatedPreview, contains('仅展示前 200 行'));
    });

    test('批量统计与一键清理命令构造/解析正确且顶层无 exit', () {
      final measureCmd =
          GitBatchCheckpointBackend.buildMeasureAllCheckpointsCommand(const [
            '/ws/repo-a',
            '/ws/repo-b',
          ]);
      expect(measureCmd, contains('refs/aetherlink/checkpoints/'));
      expect(measureCmd.trimRight(), endsWith(');'));
      expect(measureCmd, isNot(matches(RegExp(r'\)\s*;\s*exit\b'))));

      final parsed = GitBatchCheckpointBackend.parseMeasureAllCheckpointsOutput(
        'motd noise\n'
        '${GitBatchCheckpointBackend.kRecordMagic}/ws/repo-a'
        '${GitBatchCheckpointBackend.kFieldSep}3 4096'
        '${GitBatchCheckpointBackend.kRecordMagic}/ws/repo-b'
        '${GitBatchCheckpointBackend.kFieldSep}0 0',
      );
      expect(parsed.repoCount, 1);
      expect(parsed.refCount, 3);
      expect(parsed.indexBytes, 4096);

      final clearCmd =
          GitBatchCheckpointBackend.buildClearAllCheckpointsCommand(const [
            '/ws/repo-a',
          ]);
      expect(clearCmd, contains('git update-ref -d'));
      expect(clearCmd, contains('ckpt-index-*'));
    });
  });

  group('真实 Git 仓库 POSIX 脚本端到端验证', () {
    final shPath = _locatePosixSh();
    test(
      '快照/零污染预览/未跟踪不变文件/大文件保护/回滚清目录/白名单清ref 全链路通过',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp(
          'aetherlink_ckpt_e2e_',
        );
        addTearDown(() async {
          try {
            await tempRoot.delete(recursive: true);
          } catch (_) {}
        });

        Future<ProcessResult> runSh(String script, {String? cwd}) =>
            Process.run(shPath!, [
              '-c',
              script,
            ], workingDirectory: cwd ?? tempRoot.path);

        String toPosix(String p) => p.replaceAll('\\', '/');

        // 构造双仓库容器工作区 + 一个应被 -prune 跳过的 node_modules/.git。
        final repoA = Directory('${tempRoot.path}/repo-a')..createSync();
        final repoB = Directory('${tempRoot.path}/repo-b')..createSync();
        Directory(
          '${tempRoot.path}/node_modules/fake/.git',
        ).createSync(recursive: true);

        for (final dir in [repoA, repoB]) {
          final init = await runSh(
            'git init -q && '
            'git config core.autocrlf false && '
            'git config user.name test && '
            'git config user.email test@example.com && '
            'printf "line1\\nline2\\n" > tracked.txt && '
            'git add tracked.txt && '
            'git commit -q -m init',
            cwd: dir.path,
          );
          expect(init.exitCode, 0, reason: '${init.stderr}');
        }

        // 在 repo-a 放一个未跟踪小文件 + 一个超阈值（>1024B）大文件。
        File('${repoA.path}/untracked.txt').writeAsStringSync('keep me\n');
        File(
          '${repoA.path}/big.bin',
        ).writeAsBytesSync(List<int>.filled(2048, 65));

        final wsPosix = toPosix(tempRoot.path);
        final repoAPosix = toPosix(repoA.path);
        final repoBPosix = toPosix(repoB.path);

        // 1) 验证 discoverGitRepos 命令：命中 repo-a/repo-b 且跳过 node_modules。
        final discRes = await runSh(
          buildDiscoverGitReposCommand(wsPosix),
          cwd: tempRoot.path,
        );
        expect(discRes.exitCode, 0, reason: '${discRes.stderr}');
        final discovered = parseDiscoverGitReposOutput('${discRes.stdout}');
        expect(discovered.truncated, isFalse);
        expect(discovered.roots, hasLength(2));
        expect(
          discovered.roots.every((r) => !r.contains('node_modules')),
          isTrue,
        );

        // 2) 批量快照（阈值设 1024 字节，big.bin 应被跳过）。
        final snapCmd = GitBatchCheckpointBackend.buildBatchSnapshotCommand(
          taskId: 'task-e2e',
          repoRoots: [repoAPosix, repoBPosix],
          refTimestamp: '1000',
          maxFileBytes: 1024,
        );
        final snapRes = await runSh(snapCmd);
        expect(snapRes.exitCode, 0, reason: '${snapRes.stderr}');
        final snapOutcomes = GitBatchCheckpointBackend.parseBatchSnapshotOutput(
          '${snapRes.stdout}',
        );
        expect(snapOutcomes, hasLength(2));
        final snapA = snapOutcomes.firstWhere((o) => o.repoRoot == repoAPosix);
        final snapB = snapOutcomes.firstWhere((o) => o.repoRoot == repoBPosix);
        expect(snapA.commit, isNotNull);
        expect(snapA.reused, isFalse);
        expect(snapA.headCommit, isNotNull);
        expect(snapA.skippedFiles, ['big.bin']);
        expect(snapB.commit, isNotNull);

        // 3) 再次无改动快照：应返回 SAME 复用。
        final snapAgainRes = await runSh(
          GitBatchCheckpointBackend.buildBatchSnapshotCommand(
            taskId: 'task-e2e',
            repoRoots: [repoAPosix, repoBPosix],
            previous: {repoAPosix: snapA.commit!, repoBPosix: snapB.commit!},
            refTimestamp: '1001',
            maxFileBytes: 1024,
          ),
        );
        final snapAgain = GitBatchCheckpointBackend.parseBatchSnapshotOutput(
          '${snapAgainRes.stdout}',
        );
        expect(snapAgain.every((o) => o.reused), isTrue);

        int countObjects(Directory repo) {
          final objDir = Directory('${repo.path}/.git/objects');
          return objDir.listSync(recursive: true).whereType<File>().length;
        }

        // 4) 零改动预览：未跟踪不变文件不误报 M，大文件不误报 A，.git/objects 零新增。
        final objCountBeforePreview = countObjects(repoA);
        final cleanPrevRes = await runSh(
          GitBatchCheckpointBackend.buildBatchPreviewCommand(
            repos: [(repoAPosix, snapA.commit!), (repoBPosix, snapB.commit!)],
            skippedFiles: {repoAPosix: snapA.skippedFiles},
            maxFileBytes: 1024,
          ),
        );
        expect(cleanPrevRes.exitCode, 0, reason: '${cleanPrevRes.stderr}');
        final cleanPrev = GitBatchCheckpointBackend.parseBatchPreviewOutput(
          '${cleanPrevRes.stdout}',
        );
        expect(cleanPrev, hasLength(2));
        expect(cleanPrev[0].files, isEmpty);
        expect(cleanPrev[1].files, isEmpty);
        expect(countObjects(repoA), objCountBeforePreview);

        // 5) 修改 tracked.txt + 新建嵌套目录文件，再次预览并确认 .git/objects 仍零新增。
        File(
          '${repoA.path}/tracked.txt',
        ).writeAsStringSync('line1\nline2\nline3\n');
        Directory('${repoA.path}/new_dir/sub').createSync(recursive: true);
        File(
          '${repoA.path}/new_dir/sub/added.txt',
        ).writeAsStringSync('hello\nworld\n');

        final dirtyPrevRes = await runSh(
          GitBatchCheckpointBackend.buildBatchPreviewCommand(
            repos: [(repoAPosix, snapA.commit!), (repoBPosix, snapB.commit!)],
            skippedFiles: {repoAPosix: snapA.skippedFiles},
            maxFileBytes: 1024,
          ),
        );
        final dirtyPrev = GitBatchCheckpointBackend.parseBatchPreviewOutput(
          '${dirtyPrevRes.stdout}',
        );
        final dirtyA = dirtyPrev.firstWhere((o) => o.repoRoot == repoAPosix);
        expect(
          dirtyA.files.map((f) => (f.path, f.kind, f.insertions, f.deletions)),
          [
            ('new_dir/sub/added.txt', RollbackFileKind.added, 2, 0),
            ('tracked.txt', RollbackFileKind.modified, 1, 0),
          ],
        );
        // 即使新增了文件，只读预览也对原 .git/objects/ 零写入！
        expect(countObjects(repoA), objCountBeforePreview);

        // 6) 两阶段回滚前先验证新增未跟踪文本/二进制文件预览命令！
        File(
          '${repoA.path}/added_bin.dat',
        ).writeAsBytesSync([0, 1, 2, 0, 255, 65]);
        final textPrevExec = await runSh(
          GitBatchCheckpointBackend.buildAddedFilePreviewCommand(
            'new_dir/sub/added.txt',
          ),
          cwd: repoA.path,
        );
        expect(textPrevExec.exitCode, 0, reason: '${textPrevExec.stderr}');
        final formattedText = GitBatchCheckpointBackend.formatAddedFilePreview(
          path: 'new_dir/sub/added.txt',
          stdout: '${textPrevExec.stdout}',
        );
        expect(formattedText, contains('+++ b/new_dir/sub/added.txt'));
        expect(formattedText, contains('+hello\n+world'));

        final binPrevExec = await runSh(
          GitBatchCheckpointBackend.buildAddedFilePreviewCommand(
            'added_bin.dat',
          ),
          cwd: repoA.path,
        );
        expect(
          GitBatchCheckpointBackend.formatAddedFilePreview(
            path: 'added_bin.dat',
            stdout: '${binPrevExec.stdout}',
          ),
          contains('二进制文件'),
        );
        File('${repoA.path}/added_bin.dat').deleteSync();

        // 6.5) 验证选择性单文件回滚：仅勾选 new_dir/sub/added.txt，tracked.txt 保持修改态！
        final selPreRes = await runSh(
          GitBatchCheckpointBackend.buildRollbackPreflightAndSafetyCommand(
            taskId: 'task-e2e',
            repos: [(repoAPosix, snapA.commit!)],
            latestCommits: {repoAPosix: snapA.commit!},
            refTimestamp: '10015',
            maxFileBytes: 1024,
          ),
        );
        final selSafetyA =
            GitBatchCheckpointBackend.parseRollbackPreflightOutput(
              '${selPreRes.stdout}',
            ).snapshots.single.commit!;
        final selRestoreRes = await runSh(
          GitBatchCheckpointBackend.buildBatchRestoreCommand(
            repos: [(repoAPosix, snapA.commit!, selSafetyA)],
            skippedFiles: {repoAPosix: snapA.skippedFiles},
            selectedFilesByRepo: {
              repoAPosix: const ['new_dir/sub/added.txt'],
            },
          ),
        );
        final selRestored = GitBatchCheckpointBackend.parseBatchRestoreOutput(
          '${selRestoreRes.stdout}',
        ).single;
        expect(selRestored.error, isNull);
        expect(selRestored.files.map((f) => f.path), ['new_dir/sub/added.txt']);
        expect(
          File('${repoA.path}/new_dir/sub/added.txt').existsSync(),
          isFalse,
        );
        expect(Directory('${repoA.path}/new_dir').existsSync(), isFalse);
        // 未勾选的 tracked.txt 仍保留修改后的内容！
        expect(
          File('${repoA.path}/tracked.txt').readAsStringSync(),
          'line1\nline2\nline3\n',
        );

        // 重新建回 added.txt，继续验证全量两阶段回滚。
        Directory('${repoA.path}/new_dir/sub').createSync(recursive: true);
        File(
          '${repoA.path}/new_dir/sub/added.txt',
        ).writeAsStringSync('hello\nworld\n');

        // 7) 全量两阶段回滚：第 1 阶段预检+安全快照，第 2 阶段还原。
        final preflightRes = await runSh(
          GitBatchCheckpointBackend.buildRollbackPreflightAndSafetyCommand(
            taskId: 'task-e2e',
            repos: [(repoAPosix, snapA.commit!), (repoBPosix, snapB.commit!)],
            latestCommits: {
              repoAPosix: snapA.commit!,
              repoBPosix: snapB.commit!,
            },
            refTimestamp: '1002',
            maxFileBytes: 1024,
          ),
        );
        final preflight =
            GitBatchCheckpointBackend.parseRollbackPreflightOutput(
              '${preflightRes.stdout}',
            );
        expect(preflight.missingRepos, isEmpty);
        final safetyA = preflight.snapshots
            .firstWhere((s) => s.repoRoot == repoAPosix)
            .commit!;
        final safetyB = preflight.snapshots
            .firstWhere((s) => s.repoRoot == repoBPosix)
            .commit!;
        expect(safetyB, snapB.commit); // repo-b 无变化直接复用

        final restoreRes = await runSh(
          GitBatchCheckpointBackend.buildBatchRestoreCommand(
            repos: [
              (repoAPosix, snapA.commit!, safetyA),
              (repoBPosix, snapB.commit!, safetyB),
            ],
            skippedFiles: {repoAPosix: snapA.skippedFiles},
          ),
        );
        final restored = GitBatchCheckpointBackend.parseBatchRestoreOutput(
          '${restoreRes.stdout}',
        );
        expect(
          restored.firstWhere((r) => r.repoRoot == repoBPosix).skipped,
          isTrue,
        );
        final restoredA = restored.firstWhere((r) => r.repoRoot == repoAPosix);
        expect(restoredA.error, isNull);
        expect(restoredA.files.map((f) => f.path).toSet(), {
          'new_dir/sub/added.txt',
          'tracked.txt',
        });

        // 校验磁盘真实状态：修改恢复、新增文件与空目录清理、大文件与未跟踪原文件完好！
        expect(
          File('${repoA.path}/tracked.txt').readAsStringSync(),
          'line1\nline2\n',
        );
        expect(
          File('${repoA.path}/new_dir/sub/added.txt').existsSync(),
          isFalse,
        );
        expect(Directory('${repoA.path}/new_dir').existsSync(), isFalse);
        expect(File('${repoA.path}/untracked.txt').existsSync(), isTrue);
        expect(File('${repoA.path}/big.bin').existsSync(), isTrue);
        expect(File('${repoA.path}/big.bin').lengthSync(), 2048);

        // 7) 截断白名单清理：只保留 snapA.commit，安全快照 ref 应被清除。
        await runSh(
          GitBatchCheckpointBackend.buildPruneUnreferencedRefsCommand(
            taskId: 'task-e2e',
            keepCommitsByRepo: {
              repoAPosix: {snapA.commit!},
            },
          ),
        );
        final refsAfterPrune = await runSh(
          'git for-each-ref --format="%(objectname)" refs/aetherlink/checkpoints/task-e2e/',
          cwd: repoA.path,
        );
        expect(
          '${refsAfterPrune.stdout}'
              .trim()
              .split('\n')
              .where((l) => l.isNotEmpty),
          [snapA.commit!],
        );

        // 8) 批量删任务清理：清空所有 ref 与影子索引。
        await runSh(
          GitBatchCheckpointBackend.buildBatchCleanupTasksCommand(
            repoRoots: [repoAPosix, repoBPosix],
            taskIds: const ['task-e2e'],
          ),
        );
        final refsAfterClean = await runSh(
          'git for-each-ref refs/aetherlink/checkpoints/task-e2e/',
          cwd: repoA.path,
        );
        expect('${refsAfterClean.stdout}'.trim(), isEmpty);
        expect(
          File(
            '${repoA.path}/.git/aetherlink/ckpt-index-task-e2e',
          ).existsSync(),
          isFalse,
        );
      },
      skip: shPath == null ? '当前环境未找到 POSIX sh' : false,
      // 真实起几十次 sh/git 进程：Windows 上单跑约 25 秒，贴着默认 30 秒
      // 上限，和同文件其它用例一起跑就偶发超时。
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}

String? _locatePosixSh() {
  if (!Platform.isWindows) {
    return File('/bin/sh').existsSync() ? '/bin/sh' : null;
  }
  final where = Process.runSync('where', ['git']);
  if (where.exitCode == 0) {
    for (final line in '${where.stdout}'.split('\n')) {
      final p = line.trim();
      if (p.isEmpty) continue;
      final gitFile = File(p);
      final binSh = File('${gitFile.parent.parent.path}\\bin\\sh.exe');
      if (binSh.existsSync()) return binSh.path;
      final usrSh = File('${gitFile.parent.parent.path}\\usr\\bin\\sh.exe');
      if (usrSh.existsSync()) return usrSh.path;
    }
  }
  for (final candidate in const [
    r'C:\Program Files\Git\bin\sh.exe',
    r'C:\Program Files\Git\usr\bin\sh.exe',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}
