import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/agent/data/checkpoint_storage_commands.dart';
import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';

String _record(String root, int refs, int bytes) =>
    '${GitBatchCheckpointBackend.kRecordMagic}$root'
    '${GitBatchCheckpointBackend.kFieldSep}$refs $bytes';

void main() {
  group('检查点占用统计命令', () {
    test('解析跳过 login shell 杂音并按仓库根目录去重', () {
      final repos = parseCheckpointMeasureRecords(
        'motd noise\n'
        '${_record('/ws/a', 3, 4096)}'
        '${_record('/ws/a', 3, 4096)}'
        '${_record('/ws/b', 0, 0)}',
      );
      expect(repos.map((r) => r.repoRoot), ['/ws/a', '/ws/b']);
      final usage = summarizeCheckpointMeasures(repos);
      expect(usage.repoCount, 1);
      expect(usage.refCount, 3);
      expect(usage.indexBytes, 4096);
    });

    test('已知仓库命令不含 find，发现命令合并了发现与统计', () {
      final known = buildMeasureKnownCheckpointReposCommand(["/ws/it's"]);
      expect(known, isNot(contains('find ')));
      expect(known, contains(r"'/ws/it'\''s'"));

      final discover = buildDiscoverAndMeasureCheckpointsCommand(
        '/ws',
        maxDepth: 4,
        maxRepos: 32,
      );
      expect(discover, contains('-prune -name .git -print'));
      expect(discover, contains('head -n 32'));
      expect(discover, contains('_ckm'));
      // 顶层不 exit（SSH 后端会在尾部拼接 sentinel）；exit 只出现在子 shell 函数体内。
      final topLevel = discover.substring(discover.indexOf('); }; ') + 6);
      expect(topLevel, isNot(contains('exit')));
    });

    final shPath = _locatePosixSh();
    test(
      '真实仓库：容器工作区发现 + 统计，已知路径重复/子目录不重复计量',
      () async {
        final tempRoot = await Directory.systemTemp.createTemp('ckpt_measure_');
        addTearDown(() async {
          try {
            await tempRoot.delete(recursive: true);
          } catch (_) {}
        });
        Future<ProcessResult> sh(String script, {String? cwd}) => Process.run(
          shPath!,
          ['-c', script],
          workingDirectory: cwd ?? tempRoot.path,
        );
        String posix(String p) => p.replaceAll('\\', '/');

        final repo = Directory('${tempRoot.path}/repo-a')..createSync();
        Directory('${repo.path}/sub').createSync();
        Directory(
          '${tempRoot.path}/node_modules/fake/.git',
        ).createSync(recursive: true);
        final init = await sh(
          'git init -q && git config user.name t && '
          'git config user.email t@e.com && echo x > f && git add f && '
          'git commit -q -m init && '
          'git update-ref refs/aetherlink/checkpoints/t1/1 HEAD && '
          'git update-ref refs/aetherlink/checkpoints/t1/2 HEAD && '
          'mkdir -p .git/aetherlink && printf 0123456789 > .git/aetherlink/ckpt-index-t1',
          cwd: repo.path,
        );
        expect(init.exitCode, 0, reason: '${init.stderr}');

        final discovered = await sh(
          buildDiscoverAndMeasureCheckpointsCommand(
            posix(tempRoot.path),
            maxDepth: 4,
            maxRepos: 32,
          ),
        );
        expect(discovered.exitCode, 0, reason: '${discovered.stderr}');
        final found = parseCheckpointMeasureRecords('${discovered.stdout}');
        expect(found, hasLength(1));
        expect(found.single.refCount, 2);
        expect(found.single.indexBytes, 10);

        final known = await sh(
          buildMeasureKnownCheckpointReposCommand([
            posix(repo.path),
            posix(repo.path),
            posix('${repo.path}/sub'),
            posix('${tempRoot.path}/missing'),
          ]),
        );
        expect(known.exitCode, 0, reason: '${known.stderr}');
        final usage = summarizeCheckpointMeasures(
          parseCheckpointMeasureRecords('${known.stdout}'),
        );
        expect(usage.repoCount, 1);
        expect(usage.refCount, 2);
        expect(usage.indexBytes, 10);
      },
      skip: shPath == null ? '当前环境未找到 POSIX sh' : false,
    );
  });
}

String? _locatePosixSh() {
  if (!Platform.isWindows) {
    return File('/bin/sh').existsSync() ? '/bin/sh' : null;
  }
  for (final candidate in const [
    r'C:\Program Files\Git\bin\sh.exe',
    r'C:\Program Files\Git\usr\bin\sh.exe',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  final where = Process.runSync('where', ['git']);
  if (where.exitCode == 0) {
    for (final line in '${where.stdout}'.split('\n')) {
      final p = line.trim();
      if (p.isEmpty) continue;
      final sh = File('${File(p).parent.parent.path}\\bin\\sh.exe');
      if (sh.existsSync()) return sh.path;
    }
  }
  return null;
}
