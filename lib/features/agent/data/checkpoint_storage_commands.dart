import 'package:aetherlink_flutter/features/agent/data/git_batch_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 设置页检查点占用统计的 POSIX `/bin/sh` 命令（单次 exec）。
///
/// 与 [GitBatchCheckpointBackend] 的批量协议一致：魔数定界、跳过首个魔数前的
/// login shell 杂音、顶层不使用 `exit`。每条记录的键是仓库
/// `git rev-parse --show-toplevel` 的真实根目录，同一仓库以不同路径形式出现
/// （软链、子目录、已记录 + 新发现）时解析端按键去重，不会重复计量。

const String _kMagic = r'\001AETHER_CKPT\002';
const String _kSep = r'\003';

/// `_ckm <dir>`：统计 dir 所在仓库的检查点 ref 条数与影子索引字节数。
const String _kMeasureFn =
    '_ckm() { ( '
    'cd "\$1" 2>/dev/null || { printf \'$_kMagic%s${_kSep}0 0\' "\$1"; exit 0; }; '
    '_top=\$(git rev-parse --show-toplevel 2>/dev/null) || '
    '{ printf \'$_kMagic%s${_kSep}0 0\' "\$1"; exit 0; }; '
    'gd=\$(git rev-parse --git-dir 2>/dev/null) || gd=.git; '
    '_refs=\$(git for-each-ref --format=\'%(refname)\' '
    '\'refs/aetherlink/checkpoints/\' 2>/dev/null | wc -l | tr -d \' \'); '
    '_bytes=0; '
    'if [ -d "\$gd/aetherlink" ]; then '
    'for _f in "\$gd/aetherlink"/ckpt-index-*; do '
    '[ -f "\$_f" ] || continue; '
    '_sz=\$(stat -c %s "\$_f" 2>/dev/null || stat -f %z "\$_f" 2>/dev/null || echo 0); '
    'case "\$_sz" in (*[!0-9]*|"") _sz=0 ;; esac; '
    '_bytes=\$((_bytes + _sz)); '
    'done; fi; '
    'printf \'$_kMagic%s$_kSep%s %s\' "\$_top" "\${_refs:-0}" "\${_bytes:-0}"; '
    '); }; ';

/// 只统计已记录的检查点仓库（不做任何目录扫描）。
String buildMeasureKnownCheckpointReposCommand(Iterable<String> repoRoots) {
  final buf = StringBuffer(_kMeasureFn);
  for (final root in repoRoots) {
    if (root.isEmpty) continue;
    buf.write('_ckm ${GitBatchCheckpointBackend.shellQuoteArg(root)}; ');
  }
  return buf.toString();
}

/// 发现 + 统计合并为一条命令：工作区在仓库内时直接统计该仓库，否则有限深度
/// `find` 找 `.git`（剪掉依赖/构建目录）后逐个统计。
String buildDiscoverAndMeasureCheckpointsCommand(
  String workspaceRoot, {
  required int maxDepth,
  required int maxRepos,
}) {
  final q = GitBatchCheckpointBackend.shellQuoteArg(workspaceRoot);
  return '$_kMeasureFn'
      'if _top0=\$(cd $q 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null); then '
      '_ckm "\$_top0"; '
      'else '
      'find $q -mindepth 1 -maxdepth $maxDepth '
      '\\( -name .git -o -name node_modules -o -name build -o -name .dart_tool '
      '-o -name .gradle -o -name target -o -name Pods -o -name .venv '
      '-o -name dist -o -name \'.Trash*\' \\) '
      '-prune -name .git -print 2>/dev/null | head -n $maxRepos | '
      'while IFS= read -r _g; do _ckm "\${_g%/.git}"; done; '
      'fi; ';
}

/// 单个仓库的统计结果。
class CheckpointRepoMeasure {
  const CheckpointRepoMeasure({
    required this.repoRoot,
    required this.refCount,
    required this.indexBytes,
  });

  final String repoRoot;
  final int refCount;
  final int indexBytes;

  bool get hasData => refCount > 0 || indexBytes > 0;
}

/// 解析统计命令输出，按仓库根目录去重（保留首条）。
List<CheckpointRepoMeasure> parseCheckpointMeasureRecords(String raw) {
  final seen = <String>{};
  final out = <CheckpointRepoMeasure>[];
  final records = raw.split(GitBatchCheckpointBackend.kRecordMagic);
  for (var i = 1; i < records.length; i++) {
    final record = records[i];
    final sep = record.indexOf(GitBatchCheckpointBackend.kFieldSep);
    if (sep <= 0) continue;
    final root = record.substring(0, sep).trim();
    if (root.isEmpty || !seen.add(root)) continue;
    final parts = record.substring(sep + 1).trim().split(RegExp(r'\s+'));
    out.add(
      CheckpointRepoMeasure(
        repoRoot: root,
        refCount: parts.isNotEmpty ? int.tryParse(parts[0]) ?? 0 : 0,
        indexBytes: parts.length >= 2 ? int.tryParse(parts[1]) ?? 0 : 0,
      ),
    );
  }
  return out;
}

/// 汇总为工作区级 Git 占用。
CheckpointGitUsage summarizeCheckpointMeasures(
  List<CheckpointRepoMeasure> repos,
) {
  var repoCount = 0;
  var refCount = 0;
  var indexBytes = 0;
  for (final r in repos) {
    if (r.hasData) repoCount++;
    refCount += r.refCount;
    indexBytes += r.indexBytes;
  }
  return CheckpointGitUsage(
    repoCount: repoCount,
    refCount: refCount,
    indexBytes: indexBytes,
  );
}
