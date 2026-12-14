import 'package:path/path.dart' as p;

import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_backend.dart';
import 'package:aetherlink_flutter/features/agent/domain/agent_checkpoint_models.dart';

/// 单次 shell 执行结果（与 WorkspaceExecResult 同构，解耦 workspace feature）。
class CheckpointExecResult {
  const CheckpointExecResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    this.timedOut = false,
    this.canceled = false,
  });

  final String stdout;
  final String stderr;
  final int exitCode;
  final bool timedOut;
  final bool canceled;
}

/// 单个工作区的可执行目标（由 app/di 从 WorkspaceBackend 适配注入）。
abstract class CheckpointWorkspaceTarget {
  String get workspaceId;
  String get workspaceRoot;
  bool get canExec;

  Future<CheckpointExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
  });

  Future<CheckpointRepoDiscovery> discoverRepos({Future<void>? cancelSignal});
}

/// 按 workspaceId 解析工作区目标的回调；不可用时返回 null 或原因。
typedef CheckpointTargetResolver =
    Future<({CheckpointWorkspaceTarget? target, String? unavailableReason})>
    Function(String? workspaceId);

/// 单次 `exec` 批量 POSIX `/bin/sh` 协议实现的 Git 检查点后端。
///
/// 关键约束：
/// - 顶层脚本严禁使用 `exit`（兼容 SSH 后端尾部拼接的 sentinel）。
/// - 多字节魔数定界（`\x01AETHER_CKPT\x02`）+ 跳过首个魔数之前内容，
///   免疫 PRoot `/bin/sh -lc` login shell 输出的杂音。
/// - 预览使用临时 `GIT_OBJECT_DIRECTORY` + `alternates`，对原仓库
///   `.git/objects/` 零写入。
/// - 快照/预览/回滚共用大文件跳过规则，回滚删除新增文件时排除已跳过大文件，
///   且不使用 macOS BSD 不支持的 `xargs -r`。
class GitBatchCheckpointBackend implements AgentCheckpointBackend {
  GitBatchCheckpointBackend({
    required CheckpointTargetResolver resolveTarget,
    Duration repoCacheTtl = const Duration(minutes: 10),
    DateTime Function()? now,
    void Function(String workspaceId, List<String> repoRoots)?
    onReposCheckpointed,
  }) : _resolveTarget = resolveTarget,
       _repoCacheTtl = repoCacheTtl,
       _now = now ?? DateTime.now,
       _onReposCheckpointed = onReposCheckpointed;

  final CheckpointTargetResolver _resolveTarget;
  final Duration _repoCacheTtl;
  final DateTime Function() _now;

  /// 快照成功后回报本次写入检查点的仓库（设置页统计据此免扫描）。
  final void Function(String workspaceId, List<String> repoRoots)?
  _onReposCheckpointed;

  /// 实例级仓库发现缓存：cacheKey → (discovery, cachedAt)。
  final Map<String, (CheckpointRepoDiscovery, DateTime)> _repoCache = {};

  /// 协议定界符。
  static const String kRecordMagic = '\x01AETHER_CKPT\x02';
  static const String kFieldSep = '\x03';
  static const String _kMagicShell = r'\001AETHER_CKPT\002';
  static const String _kFieldSepShell = r'\003';
  static const String _kAuthorArgs =
      '-c user.name=AetherLink -c user.email=checkpoint@aetherlink.local';

  @override
  void invalidateCache([String? workspaceId]) {
    if (workspaceId == null) {
      _repoCache.clear();
      return;
    }
    _repoCache.removeWhere((key, _) => key.startsWith('$workspaceId|'));
  }

  /// POSIX 单引号转义。
  static String shellQuoteArg(String s) => "'${s.replaceAll("'", "'\\''")}'";

  static String safeTaskKey(String taskId) =>
      taskId.replaceAll(RegExp(r'[^\w-]'), '_');

  static String repoNameOf(String repoRoot) => repoRoot.contains('/')
      ? repoRoot.substring(repoRoot.lastIndexOf('/') + 1)
      : repoRoot;

  static String _normPosix(String raw) {
    final normalized = p.posix.normalize(raw.trim().replaceAll('\\', '/'));
    if (normalized.length > 1 && normalized.endsWith('/')) {
      return normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  /// 将工具目标路径按「逻辑根 + 物理根双向归一化 + 最长前缀匹配」映射到已发现的仓库根。
  /// 任一路径无法匹配已知仓库时返回 null（调用方兜底全量仓库，绝不漏拍）。
  static List<String>? matchTargetRepos({
    required List<String> repoRoots,
    required String workspaceRoot,
    String? physicalRoot,
    required List<String> targetPaths,
  }) {
    if (repoRoots.isEmpty || targetPaths.isEmpty) return null;
    final normWs = _normPosix(workspaceRoot);
    final normPhys = physicalRoot != null && physicalRoot.trim().isNotEmpty
        ? _normPosix(physicalRoot)
        : null;
    final rootsByNorm = <String, String>{
      for (final root in repoRoots) _normPosix(root): root,
    };
    final sortedNormRoots = rootsByNorm.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));

    String? bestMatchFor(String candidate) {
      for (final normRoot in sortedNormRoots) {
        if (candidate == normRoot || candidate.startsWith('$normRoot/')) {
          return rootsByNorm[normRoot];
        }
      }
      return null;
    }

    final matched = <String>[];
    final seen = <String>{};
    for (final raw in targetPaths) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty ||
          trimmed == '~' ||
          trimmed.startsWith('~/') ||
          trimmed.contains('://')) {
        return null;
      }
      final replaced = trimmed.replaceAll('\\', '/');
      final isAbs =
          p.posix.isAbsolute(replaced) ||
          RegExp(r'^[A-Za-z]:/').hasMatch(replaced);
      final candidates = <String>{};
      if (isAbs) {
        final normPath = _normPosix(replaced);
        candidates.add(normPath);
        if (normPhys != null && normPhys != normWs) {
          if (normPath == normWs) {
            candidates.add(normPhys);
          } else if (normPath.startsWith('$normWs/')) {
            candidates.add('$normPhys${normPath.substring(normWs.length)}');
          } else if (normPath == normPhys) {
            candidates.add(normWs);
          } else if (normPath.startsWith('$normPhys/')) {
            candidates.add('$normWs${normPath.substring(normPhys.length)}');
          }
        }
      } else {
        if (normPhys != null) {
          candidates.add(_normPosix(p.posix.join(normPhys, replaced)));
        }
        candidates.add(_normPosix(p.posix.join(normWs, replaced)));
      }

      String? found;
      for (final c in candidates) {
        found = bestMatchFor(c);
        if (found != null) break;
      }
      if (found == null) return null;
      if (seen.add(found)) matched.add(found);
    }
    return matched.isEmpty ? null : matched;
  }

  /// 构造新增未跟踪文件的预览命令（单次 exec，兼容 BusyBox / Linux / macOS BSD）：
  /// 检测前 8KB 是否含 NUL 字节识别二进制文件，文本文件最多读取前 64KB。
  static String buildAddedFilePreviewCommand(String relPath) {
    final qPath = shellQuoteArg(relPath);
    return '_f=$qPath; '
        'if [ ! -e "\$_f" ]; then printf \'MISSING\'; '
        'elif [ ! -f "\$_f" ]; then printf \'NONFILE\'; '
        'else '
        '_raw=\$(< "\$_f" head -c 8192 2>/dev/null | wc -c | tr -d \' \'); '
        '_clean=\$(< "\$_f" head -c 8192 2>/dev/null | LC_ALL=C tr -d \'\\0\' | wc -c | tr -d \' \'); '
        'if [ "\$_raw" != "\$_clean" ]; then printf \'BINARY\'; '
        'else '
        '_sz=\$(stat -c %s "\$_f" 2>/dev/null || stat -f %z "\$_f" 2>/dev/null || echo 0); '
        'printf \'TEXT:%s\\n\' "\$_sz"; '
        '< "\$_f" head -c 65536 2>/dev/null; '
        'fi; fi';
  }

  /// 将 [buildAddedFilePreviewCommand] 的 stdout 格式化为 unified `+` 文本预览。
  static String formatAddedFilePreview({
    required String path,
    required String stdout,
    int maxLines = 200,
    int maxBytes = 65536,
  }) {
    if (stdout == 'BINARY') {
      return '（二进制文件，不支持逐行 diff 预览）';
    }
    if (stdout == 'MISSING') {
      return '（文件已不存在）';
    }
    if (stdout == 'NONFILE') {
      return '（非普通文件，无法预览内容）';
    }
    if (!stdout.startsWith('TEXT:')) {
      return '';
    }
    final nl = stdout.indexOf('\n');
    final sizeStr = nl < 0 ? stdout.substring(5) : stdout.substring(5, nl);
    final totalBytes = int.tryParse(sizeStr.trim()) ?? 0;
    final body = nl < 0 ? '' : stdout.substring(nl + 1);
    if (body.isEmpty) {
      return '--- /dev/null\n+++ b/$path\n@@ -0,0 +0,0 @@\n（空文件）';
    }
    final normalized = body.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty && normalized.endsWith('\n')) {
      lines.removeLast();
    }
    final truncatedByLines = lines.length > maxLines;
    final truncatedByBytes = totalBytes > maxBytes;
    final shown = truncatedByLines ? lines.sublist(0, maxLines) : lines;
    final buf = StringBuffer()
      ..writeln('--- /dev/null')
      ..writeln('+++ b/$path')
      ..writeln('@@ -0,0 +1,${shown.length} @@');
    for (final line in shown) {
      buf.writeln('+$line');
    }
    if (truncatedByLines || truncatedByBytes) {
      buf.write('…（文件较大，仅展示前 $maxLines 行 / ${maxBytes ~/ 1024}KB）');
    }
    return buf.toString().trimRight();
  }

  /// 把相对路径转为 gitignore 字面量行（以 `/` 锚定仓库根并转义通配符）。
  static String _escapeGitIgnorePath(String relPath) {
    final escaped = relPath
        .replaceAll('\\', '\\\\')
        .replaceAll('*', '\\*')
        .replaceAll('?', '\\?')
        .replaceAll('[', '\\[')
        .replaceAll(']', '\\]');
    return escaped.startsWith('/') ? escaped : '/$escaped';
  }

  /// 构造清理 10 分钟前遗留临时目录的片段（应对 `SIGKILL` 未跑 `trap`）。
  static String _cleanupStaleTmpSnippet() =>
      'find /tmp -maxdepth 1 -name \'aetherlink-ckpt-tmp-*\' -mmin +10 '
      '-exec rm -rf {} + 2>/dev/null; ';

  /// 构造筛出超过 [maxFileBytes] 的未跟踪文件并生成临时 excludesFile 的脚本片段。
  /// 执行后设置 `_addExclArgs`（空或 `-c core.excludesFile="..."`）并把跳过路径写入 `$_skipOut`。
  static String _buildLargeFileFilterSnippet({
    required int maxFileBytes,
    List<String> extraSkipped = const [],
  }) {
    final buf = StringBuffer()
      ..write(
        '_skipFile="\$_tmpRoot/skip.txt"; _exclFile="\$_tmpRoot/excl.txt"; ',
      )
      ..write(': > "\$_skipFile"; : > "\$_exclFile"; _hasSkip=0; ');
    for (final path in extraSkipped) {
      if (path.isEmpty) continue;
      buf
        ..write('_hasSkip=1; ')
        ..write(
          'printf \'%s\\n\' ${shellQuoteArg(_escapeGitIgnorePath(path))} >> "\$_exclFile"; ',
        );
    }
    buf
      ..write(
        'git -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null '
        '| while IFS= read -r _uf; do '
        '[ -n "\$_uf" ] || continue; '
        '[ -f "\$_uf" ] && [ ! -L "\$_uf" ] || continue; '
        '_sz=\$(stat -c %s "\$_uf" 2>/dev/null || stat -f %z "\$_uf" 2>/dev/null || echo 0); '
        'case "\$_sz" in (*[!0-9]*|"") _sz=0 ;; esac; '
        'if [ "\$_sz" -gt $maxFileBytes ]; then '
        'printf \'%s\\n\' "\$_uf" >> "\$_skipFile"; '
        'fi; '
        'done; ',
      )
      ..write(
        'if [ -s "\$_skipFile" ]; then _hasSkip=1; '
        'while IFS= read -r _sf; do '
        '[ -n "\$_sf" ] || continue; '
        '_es=\$(printf \'%s\' "\$_sf" | sed \'s/[\\\\*?[]/\\\\&/g; s/]/\\\\]/g\'); '
        'printf \'/%s\\n\' "\$_es" >> "\$_exclFile"; '
        'done < "\$_skipFile"; fi; ',
      )
      ..write(
        'if [ "\$_hasSkip" -eq 1 ]; then '
        '_gExcl=\$(git config --path --get core.excludesFile 2>/dev/null || true); '
        'if [ -n "\$_gExcl" ] && [ -f "\$_gExcl" ]; then '
        'cat "\$_gExcl" "\$_exclFile" > "\$_exclFile.m" && mv "\$_exclFile.m" "\$_exclFile"; '
        'fi; fi; ',
      );
    return buf.toString();
  }

  /// 构造单仓库快照子块（可在批量快照与回滚前安全快照复用）。
  static String _buildSingleRepoSnapshotBlock({
    required String repoRoot,
    required String safeTask,
    required String refTimestamp,
    String? previousCommit,
    int maxRefs = kMaxCheckpointRefsPerTask,
    int maxFileBytes = kMaxCheckpointFileBytes,
    bool emitRecordHeader = true,
  }) {
    final qRepo = shellQuoteArg(repoRoot);
    final refName = shellQuoteArg(
      'refs/aetherlink/checkpoints/$safeTask/$refTimestamp',
    );
    final prefix = shellQuoteArg('refs/aetherlink/checkpoints/$safeTask/');
    final prev = previousCommit == null || previousCommit.isEmpty
        ? "''"
        : shellQuoteArg(previousCommit);

    final buf = StringBuffer();
    if (emitRecordHeader) {
      buf.write("printf '$_kMagicShell%s$_kFieldSepShell' $qRepo; ");
    }
    buf
      ..write('( ')
      ..write(
        '_tmpRoot=\$(mktemp -d /tmp/aetherlink-ckpt-tmp-$safeTask-XXXXXX 2>/dev/null || mktemp -d); ',
      )
      ..write('trap \'rm -rf "\$_tmpRoot" 2>/dev/null\' EXIT; ')
      ..write('cd $qRepo 2>/dev/null || { printf \'ERR:无法进入仓库目录\'; exit 0; }; ')
      ..write(
        'gd=\$(git rev-parse --git-dir 2>&1) || { printf \'ERR:%s\' "\$gd"; exit 0; }; ',
      )
      ..write(
        'mkdir -p "\$gd/aetherlink" || { printf \'ERR:无法创建索引目录\'; exit 0; }; ',
      )
      ..write('idx="\$gd/aetherlink/ckpt-index-$safeTask"; ')
      ..write('rm -f "\$idx.lock" 2>/dev/null; ')
      ..write(_buildLargeFileFilterSnippet(maxFileBytes: maxFileBytes))
      ..write('export GIT_INDEX_FILE="\$idx"; ')
      ..write(
        'if [ ! -f "\$idx" ]; then '
        '{ [ -f "\$gd/index" ] && cp "\$gd/index" "\$idx"; } '
        '|| git read-tree HEAD 2>/dev/null || git read-tree --empty; fi; ',
      )
      ..write(
        'if [ "\$_hasSkip" -eq 1 ]; then '
        '_addErr=\$(git -c core.excludesFile="\$_exclFile" -c core.untrackedCache=true add -A . 2>&1); '
        'else '
        '_addErr=\$(git -c core.untrackedCache=true add -A . 2>&1); '
        'fi; _rc=\$?; ',
      )
      ..write(
        'if [ "\$_rc" -ne 0 ]; then '
        'rm -f "\$idx" "\$idx.lock" 2>/dev/null; '
        'printf \'ERR:%s\' "\$_addErr"; exit 0; fi; ',
      )
      ..write(
        'tree=\$(git write-tree 2>&1); _rc=\$?; '
        'if [ "\$_rc" -ne 0 ]; then '
        'rm -f "\$idx" "\$idx.lock" 2>/dev/null; '
        'printf \'ERR:%s\' "\$tree"; exit 0; fi; ',
      )
      ..write(
        'headSha=\$(git rev-parse -q --verify HEAD 2>/dev/null || true); ',
      )
      ..write('prev=$prev; ')
      ..write(
        'if [ -n "\$prev" ] && [ "\$(git rev-parse -q --verify "\$prev^{tree}" 2>/dev/null)" = "\$tree" ]; then '
        'printf \'SAME:%s\\n\' "\$prev"; '
        'else '
        'if [ -n "\$headSha" ]; then '
        'commit=\$(git $_kAuthorArgs commit-tree "\$tree" -p "\$headSha" -m aetherlink-checkpoint 2>&1); '
        'else '
        'commit=\$(git $_kAuthorArgs commit-tree "\$tree" -m aetherlink-checkpoint 2>&1); '
        'fi; _rc=\$?; '
        'if [ "\$_rc" -ne 0 ]; then '
        'rm -f "\$idx" "\$idx.lock" 2>/dev/null; '
        'printf \'ERR:%s\' "\$commit"; exit 0; fi; '
        'git update-ref $refName "\$commit" 2>/dev/null || { printf \'ERR:update-ref 失败\'; exit 0; }; '
        'printf \'OK:%s\\n\' "\$commit"; '
        '{ git for-each-ref --format="%(refname)" --sort=-refname $prefix '
        '| tail -n +${maxRefs + 1} '
        '| while IFS= read -r _r; do [ -n "\$_r" ] && git update-ref -d "\$_r"; done; } >/dev/null 2>&1; '
        'fi; ',
      )
      ..write('[ -n "\$headSha" ] && printf \'HEAD:%s\\n\' "\$headSha"; ')
      ..write(
        'if [ -s "\$_skipFile" ]; then '
        'while IFS= read -r _sp; do [ -n "\$_sp" ] && printf \'SKIPPED:%s\\n\' "\$_sp"; done < "\$_skipFile"; '
        'fi; ',
      )
      ..write('unset GIT_INDEX_FILE; ')
      ..write('); ');
    return buf.toString();
  }

  /// 构造批量快照命令（单次 exec 覆盖全部目标仓库，顶层无 exit）。
  static String buildBatchSnapshotCommand({
    required String taskId,
    required List<String> repoRoots,
    Map<String, String> previous = const {},
    String? refTimestamp,
    int maxRefs = kMaxCheckpointRefsPerTask,
    int maxFileBytes = kMaxCheckpointFileBytes,
  }) {
    final safeTask = safeTaskKey(taskId);
    final ts = refTimestamp ?? '${DateTime.now().millisecondsSinceEpoch}';
    final buf = StringBuffer()..write(_cleanupStaleTmpSnippet());
    for (final repoRoot in repoRoots) {
      buf.write(
        _buildSingleRepoSnapshotBlock(
          repoRoot: repoRoot,
          safeTask: safeTask,
          refTimestamp: ts,
          previousCommit: previous[repoRoot],
          maxRefs: maxRefs,
          maxFileBytes: maxFileBytes,
        ),
      );
    }
    return buf.toString();
  }

  /// 解析 [buildBatchSnapshotCommand] 输出。
  static List<CheckpointSnapshotRepoOutcome> parseBatchSnapshotOutput(
    String raw,
  ) {
    final outcomes = <CheckpointSnapshotRepoOutcome>[];
    final records = raw.split(kRecordMagic);
    // 跳过首个魔数前的所有内容（login shell profile 杂音）。
    for (var i = 1; i < records.length; i++) {
      final rec = records[i];
      final sep = rec.indexOf(kFieldSep);
      if (sep <= 0) continue;
      final repoRoot = rec.substring(0, sep);
      final body = rec.substring(sep + 1);
      String? commit;
      var reused = false;
      String? headCommit;
      final skipped = <String>[];
      String? error;
      for (final rawLine in body.split('\n')) {
        final line = rawLine.trimRight();
        if (line.isEmpty) continue;
        if (line.startsWith('OK:')) {
          commit = line.substring(3).trim();
          reused = false;
        } else if (line.startsWith('SAME:')) {
          commit = line.substring(5).trim();
          reused = true;
        } else if (line.startsWith('HEAD:')) {
          final h = line.substring(5).trim();
          if (h.isNotEmpty) headCommit = h;
        } else if (line.startsWith('SKIPPED:')) {
          final p = line.substring(8);
          if (p.isNotEmpty) skipped.add(p);
        } else if (line.startsWith('ERR:')) {
          error = line.substring(4).trim();
        }
      }
      outcomes.add(
        CheckpointSnapshotRepoOutcome(
          repoRoot: repoRoot,
          commit: commit,
          reused: reused,
          headCommit: headCommit,
          skippedFiles: skipped,
          error: error,
        ),
      );
    }
    return outcomes;
  }

  /// 构造批量预览命令：使用临时 `GIT_OBJECT_DIRECTORY` + `alternates` 对原仓库
  /// `.git/objects/` 零写入，分别获取 `--name-status -z` 与 `--numstat -z`。
  static String buildBatchPreviewCommand({
    required List<(String repoRoot, String commit)> repos,
    Map<String, List<String>> skippedFiles = const {},
    int maxFileBytes = kMaxCheckpointFileBytes,
  }) {
    final buf = StringBuffer()..write(_cleanupStaleTmpSnippet());
    for (final (repoRoot, commit) in repos) {
      final qRepo = shellQuoteArg(repoRoot);
      final qCommit = shellQuoteArg(commit);
      final extraSkipped = skippedFiles[repoRoot] ?? const <String>[];
      buf
        ..write("printf '$_kMagicShell%s$_kFieldSepShell' $qRepo; ")
        ..write('( ')
        ..write(
          '_tmpRoot=\$(mktemp -d /tmp/aetherlink-ckpt-tmp-prev-XXXXXX 2>/dev/null || mktemp -d); ',
        )
        ..write('trap \'rm -rf "\$_tmpRoot" 2>/dev/null\' EXIT; ')
        ..write(
          'cd $qRepo 2>/dev/null || { printf \'ERR:无法进入仓库目录\'; exit 0; }; ',
        )
        ..write(
          'if ! git cat-file -e ${shellQuoteArg('$commit^{commit}')} 2>/dev/null; then '
          'printf \'MISSING\'; exit 0; fi; ',
        )
        ..write(
          'gd=\$(git rev-parse --git-dir 2>&1) || { printf \'ERR:%s\' "\$gd"; exit 0; }; ',
        )
        ..write(
          'cgd=\$(git rev-parse --git-common-dir 2>/dev/null || printf \'%s\' "\$gd"); '
          '[ -d "\$cgd/objects" ] || cgd="\$gd"; ',
        )
        ..write(
          'absCgd=\$(cd "\$cgd" 2>/dev/null && { pwd -W 2>/dev/null || pwd -P; }); ',
        )
        ..write('tmpObj="\$_tmpRoot/objects"; mkdir -p "\$tmpObj/info"; ')
        ..write(
          'printf \'%s/objects\\n\' "\$absCgd" > "\$tmpObj/info/alternates"; ',
        )
        ..write('tmpIdx="\$_tmpRoot/index"; ')
        ..write(
          'if [ -f "\$gd/index" ]; then cp "\$gd/index" "\$tmpIdx"; '
          'else GIT_INDEX_FILE="\$tmpIdx" git read-tree HEAD 2>/dev/null || '
          'GIT_INDEX_FILE="\$tmpIdx" git read-tree --empty; fi; ',
        )
        ..write(
          _buildLargeFileFilterSnippet(
            maxFileBytes: maxFileBytes,
            extraSkipped: extraSkipped,
          ),
        )
        ..write('export GIT_OBJECT_DIRECTORY="\$tmpObj"; ')
        ..write('export GIT_INDEX_FILE="\$tmpIdx"; ')
        ..write(
          'if [ "\$_hasSkip" -eq 1 ]; then '
          '_addErr=\$(git -c core.excludesFile="\$_exclFile" -c core.untrackedCache=true add -A . 2>&1); '
          'else '
          '_addErr=\$(git -c core.untrackedCache=true add -A . 2>&1); '
          'fi; _rc=\$?; ',
        )
        ..write(
          'if [ "\$_rc" -ne 0 ]; then printf \'ERR:%s\' "\$_addErr"; exit 0; fi; ',
        )
        ..write(
          'previewTree=\$(git write-tree 2>&1); _rc=\$?; '
          'if [ "\$_rc" -ne 0 ]; then printf \'ERR:%s\' "\$previewTree"; exit 0; fi; ',
        )
        ..write(
          'headSha=\$(git rev-parse -q --verify HEAD 2>/dev/null || true); ',
        )
        ..write(
          '_nsFile="\$_tmpRoot/ns.bin"; _numFile="\$_tmpRoot/num.bin"; _diffErr="\$_tmpRoot/derr.txt"; ',
        )
        ..write(
          'if ! git -c core.quotepath=off diff --name-status --no-renames -z '
          '$qCommit "\$previewTree" > "\$_nsFile" 2> "\$_diffErr"; then '
          'printf \'ERR:%s\' "\$(cat "\$_diffErr")"; exit 0; fi; ',
        )
        ..write(
          'git -c core.quotepath=off diff --numstat --no-renames -z '
          '$qCommit "\$previewTree" > "\$_numFile" 2>/dev/null || : > "\$_numFile"; ',
        )
        ..write("printf 'OK:%s$_kFieldSepShell' \"\$headSha\"; ")
        ..write('cat "\$_nsFile"; ')
        ..write("printf '$_kFieldSepShell'; ")
        ..write('cat "\$_numFile"; ')
        ..write('unset GIT_OBJECT_DIRECTORY GIT_INDEX_FILE; ')
        ..write('); ');
    }
    return buf.toString();
  }

  /// 解析 [buildBatchPreviewCommand] 输出。
  static List<CheckpointPreviewRepoOutcome> parseBatchPreviewOutput(
    String raw, {
    int maxFilesPerRepo = kMaxPreviewFilesPerRepo,
  }) {
    final outcomes = <CheckpointPreviewRepoOutcome>[];
    final records = raw.split(kRecordMagic);
    for (var i = 1; i < records.length; i++) {
      final parts = records[i].split(kFieldSep);
      if (parts.length < 2) continue;
      final repoRoot = parts[0];
      final statusField = parts[1];
      if (statusField == 'MISSING') {
        outcomes.add(
          CheckpointPreviewRepoOutcome(repoRoot: repoRoot, missing: true),
        );
        continue;
      }
      if (statusField.startsWith('ERR:')) {
        outcomes.add(
          CheckpointPreviewRepoOutcome(
            repoRoot: repoRoot,
            error: statusField.substring(4).trim(),
          ),
        );
        continue;
      }
      if (!statusField.startsWith('OK:')) {
        outcomes.add(
          CheckpointPreviewRepoOutcome(
            repoRoot: repoRoot,
            error: '未知预览响应：${statusField.trim()}',
          ),
        );
        continue;
      }
      final headCommit = statusField.substring(3).trim();
      final nameStatusRaw = parts.length >= 3 ? parts[2] : '';
      final numstatRaw = parts.length >= 4 ? parts[3] : '';
      final parsed = parseNameStatusZ(nameStatusRaw);
      final stats = parseNumstatZ(numstatRaw);
      final repoName = repoNameOf(repoRoot);
      final merged = <RollbackFileChange>[
        for (final f in parsed)
          (() {
            final s = stats[f.path];
            final withRepo = f.withRepo(repoRoot, repoName);
            return s == null
                ? withRepo
                : withRepo.withStats(insertions: s.$1, deletions: s.$2);
          })(),
      ]..sort((a, b) => a.path.compareTo(b.path));

      int? truncatedTotal;
      final files = merged.length > maxFilesPerRepo
          ? (() {
              truncatedTotal = merged.length;
              return merged.sublist(0, maxFilesPerRepo);
            })()
          : merged;

      outcomes.add(
        CheckpointPreviewRepoOutcome(
          repoRoot: repoRoot,
          headCommit: headCommit.isEmpty ? null : headCommit,
          files: files,
          truncatedTotal: truncatedTotal,
        ),
      );
    }
    return outcomes;
  }

  /// 构造回滚第 1 阶段命令：先校验全部目标提交均存在，全通过后再批量拍安全快照。
  static String buildRollbackPreflightAndSafetyCommand({
    required String taskId,
    required List<(String repoRoot, String targetCommit)> repos,
    Map<String, String> latestCommits = const {},
    String? refTimestamp,
    int maxRefs = kMaxCheckpointRefsPerTask,
    int maxFileBytes = kMaxCheckpointFileBytes,
  }) {
    final safeTask = safeTaskKey(taskId);
    final ts = refTimestamp ?? '${DateTime.now().millisecondsSinceEpoch}';
    final buf = StringBuffer()
      ..write(_cleanupStaleTmpSnippet())
      ..write('_abort=0; ');
    // 第 1 趟：预检所有目标 commit 是否仍存在，任一缺失直接中止，不写任何快照。
    for (final (repoRoot, targetCommit) in repos) {
      final qRepo = shellQuoteArg(repoRoot);
      final qSpec = shellQuoteArg('$targetCommit^{commit}');
      buf.write(
        'if ! (cd $qRepo 2>/dev/null && git cat-file -e $qSpec 2>/dev/null); then '
        "printf '$_kMagicShell%s${_kFieldSepShell}MISSING\\n' $qRepo; "
        '_abort=1; fi; ',
      );
    }
    // 第 2 趟：全部存在时才拍安全快照。
    buf.write('if [ "\$_abort" -eq 0 ]; then ');
    for (final (repoRoot, _) in repos) {
      buf.write(
        _buildSingleRepoSnapshotBlock(
          repoRoot: repoRoot,
          safeTask: safeTask,
          refTimestamp: ts,
          previousCommit: latestCommits[repoRoot],
          maxRefs: maxRefs,
          maxFileBytes: maxFileBytes,
        ),
      );
    }
    buf.write('fi; ');
    return buf.toString();
  }

  /// 解析第 1 阶段预检 + 安全快照输出：区分缺失提交列表与快照结果列表。
  static ({
    List<String> missingRepos,
    List<CheckpointSnapshotRepoOutcome> snapshots,
  })
  parseRollbackPreflightOutput(String raw) {
    final missing = <String>[];
    final snapshots = <CheckpointSnapshotRepoOutcome>[];
    final records = raw.split(kRecordMagic);
    for (var i = 1; i < records.length; i++) {
      final rec = records[i];
      final sep = rec.indexOf(kFieldSep);
      if (sep <= 0) continue;
      final repoRoot = rec.substring(0, sep);
      final body = rec.substring(sep + 1).trim();
      if (body == 'MISSING') {
        missing.add(repoRoot);
        continue;
      }
      final parsed = parseBatchSnapshotOutput('$kRecordMagic$rec');
      snapshots.addAll(parsed);
    }
    return (missingRepos: missing, snapshots: snapshots);
  }

  /// 构造回滚第 2 阶段命令：仅对有差异仓库删新增文件（排除跳过大文件，不使用 `xargs -r`）、
  /// 向上清理变空目录、再 `git restore --worktree`。顶层无 `exit`。
  /// [selectedFilesByRepo] 非空时仅还原选中的相对路径列表。
  static String buildBatchRestoreCommand({
    required List<(String repoRoot, String targetCommit, String safetyCommit)>
    repos,
    Map<String, List<String>> skippedFiles = const {},
    Map<String, List<String>>? selectedFilesByRepo,
  }) {
    final buf = StringBuffer()..write(_cleanupStaleTmpSnippet());
    for (final (repoRoot, targetCommit, safetyCommit) in repos) {
      final qRepo = shellQuoteArg(repoRoot);
      final qTarget = shellQuoteArg(targetCommit);
      final qSafety = shellQuoteArg(safetyCommit);
      if (targetCommit == safetyCommit) {
        buf.write("printf '$_kMagicShell%s${_kFieldSepShell}SKIP' $qRepo; ");
        continue;
      }
      final skipped = (skippedFiles[repoRoot] ?? const <String>[]).toSet();
      final selected = selectedFilesByRepo?[repoRoot];
      final bool isSelective = selected != null;

      final String pathSpec;
      if (isSelective) {
        final effective = [
          for (final path in selected)
            if (path.isNotEmpty && !skipped.contains(path))
              shellQuoteArg(':(literal)$path'),
        ];
        if (effective.isEmpty) {
          buf.write("printf '$_kMagicShell%s${_kFieldSepShell}SKIP' $qRepo; ");
          continue;
        }
        pathSpec = ' -- ${effective.join(' ')}';
      } else {
        final excludeSpecs = [
          for (final path in skipped)
            if (path.isNotEmpty) shellQuoteArg(':(literal,exclude)$path'),
        ];
        pathSpec = excludeSpecs.isEmpty
            ? ''
            : ' -- . ${excludeSpecs.join(' ')}';
      }

      buf
        ..write("printf '$_kMagicShell%s$_kFieldSepShell' $qRepo; ")
        ..write('( ')
        ..write(
          '_tmpRoot=\$(mktemp -d /tmp/aetherlink-ckpt-tmp-rst-XXXXXX 2>/dev/null || mktemp -d); ',
        )
        ..write('trap \'rm -rf "\$_tmpRoot" 2>/dev/null\' EXIT; ')
        ..write(
          'cd $qRepo 2>/dev/null || { printf \'ERR:无法进入仓库目录\'; exit 0; }; ',
        )
        ..write(
          '_addList="\$_tmpRoot/added.z"; _addLines="\$_tmpRoot/added.nl"; ',
        )
        ..write(
          'git -c core.quotepath=off diff --name-only -z --diff-filter=A '
          '$qTarget $qSafety$pathSpec > "\$_addList" 2>/dev/null; ',
        )
        ..write(
          'git -c core.quotepath=off diff --name-only --diff-filter=A '
          '$qTarget $qSafety$pathSpec > "\$_addLines" 2>/dev/null; ',
        )
        ..write(
          'if [ -s "\$_addList" ]; then '
          '_rmErr=\$(xargs -0 rm -f -- < "\$_addList" 2>&1); _rc=\$?; '
          'if [ "\$_rc" -ne 0 ]; then printf \'ERR:%s\' "\$_rmErr"; exit 0; fi; '
          'fi; ',
        )
        ..write(
          'if [ -s "\$_addLines" ]; then '
          'while IFS= read -r _p; do '
          '[ -n "\$_p" ] || continue; '
          '_d=\$(dirname -- "\$_p"); '
          'while [ -n "\$_d" ] && [ "\$_d" != "." ] && [ "\$_d" != "/" ]; do '
          'rmdir -- "\$_d" 2>/dev/null || break; '
          '_d=\$(dirname -- "\$_d"); '
          'done; '
          'done < "\$_addLines"; '
          'fi; ',
        );

      if (isSelective) {
        // 选择性回滚仅对目标提交中存在的文件（M/D/T/C）跑 git restore，
        // 避免对已删除的新增文件（A）触发 pathspec did not match 报错。
        buf
          ..write('_rstList="\$_tmpRoot/restore.z"; ')
          ..write(
            'git -c core.quotepath=off diff --name-only -z --diff-filter=MDTC '
            '$qTarget $qSafety$pathSpec > "\$_rstList" 2>/dev/null; ',
          )
          ..write(
            'if [ -s "\$_rstList" ]; then '
            '_rstErr=\$(xargs -0 git --literal-pathspecs restore --source=$qTarget --worktree -- < "\$_rstList" 2>&1); _rc=\$?; '
            'if [ "\$_rc" -ne 0 ]; then '
            'case "\$_rstErr" in '
            '*not\\ a\\ git\\ command*) printf \'ERR:远端 Git 版本过低（需要 Git 2.23+ 支持 git restore）：%s\' "\$_rstErr" ;; '
            '*) printf \'ERR:%s\' "\$_rstErr" ;; '
            'esac; exit 0; fi; fi; ',
          );
      } else {
        buf.write(
          '_rstErr=\$(git restore --source=$qTarget --worktree -- :/ 2>&1); _rc=\$?; '
          'if [ "\$_rc" -ne 0 ]; then '
          'case "\$_rstErr" in '
          '*not\\ a\\ git\\ command*) printf \'ERR:远端 Git 版本过低（需要 Git 2.23+ 支持 git restore）：%s\' "\$_rstErr" ;; '
          '*) printf \'ERR:%s\' "\$_rstErr" ;; '
          'esac; exit 0; fi; ',
        );
      }

      buf
        ..write("printf 'OK$_kFieldSepShell'; ")
        ..write(
          'git -c core.quotepath=off diff --name-status --no-renames -z '
          '$qTarget $qSafety$pathSpec 2>/dev/null; ',
        )
        ..write('); ');
    }
    return buf.toString();
  }

  /// 解析 [buildBatchRestoreCommand] 输出。
  static List<CheckpointRestoreRepoOutcome> parseBatchRestoreOutput(
    String raw,
  ) {
    final outcomes = <CheckpointRestoreRepoOutcome>[];
    final records = raw.split(kRecordMagic);
    for (var i = 1; i < records.length; i++) {
      final parts = records[i].split(kFieldSep);
      if (parts.length < 2) continue;
      final repoRoot = parts[0];
      final status = parts[1];
      if (status == 'SKIP') {
        outcomes.add(
          CheckpointRestoreRepoOutcome(repoRoot: repoRoot, skipped: true),
        );
        continue;
      }
      if (status.startsWith('ERR:')) {
        outcomes.add(
          CheckpointRestoreRepoOutcome(
            repoRoot: repoRoot,
            error: status.substring(4).trim(),
          ),
        );
        continue;
      }
      if (status == 'OK') {
        final diffRaw = parts.length >= 3 ? parts[2] : '';
        final repoName = repoNameOf(repoRoot);
        final files = [
          for (final f in parseNameStatusZ(diffRaw))
            f.withRepo(repoRoot, repoName),
        ];
        outcomes.add(
          CheckpointRestoreRepoOutcome(repoRoot: repoRoot, files: files),
        );
        continue;
      }
      outcomes.add(
        CheckpointRestoreRepoOutcome(
          repoRoot: repoRoot,
          error: '未知还原响应：${status.trim()}',
        ),
      );
    }
    return outcomes;
  }

  /// 构造截断后按「存活 commit 白名单」清理僵尸 ref 的批量命令（单次 exec）。
  static String buildPruneUnreferencedRefsCommand({
    required String taskId,
    required Map<String, Set<String>> keepCommitsByRepo,
  }) {
    final safeTask = safeTaskKey(taskId);
    final prefix = shellQuoteArg('refs/aetherlink/checkpoints/$safeTask/');
    final buf = StringBuffer();
    for (final MapEntry(key: repoRoot, value: keepSet)
        in keepCommitsByRepo.entries) {
      if (repoRoot.isEmpty) continue;
      final qRepo = shellQuoteArg(repoRoot);
      final keepPattern = keepSet.isEmpty
          ? ''
          : '|${keepSet.where((c) => c.isNotEmpty).join('|')}|';
      final qKeep = shellQuoteArg(keepPattern);
      buf.write(
        '( cd $qRepo 2>/dev/null || exit 0; '
        '_keep=$qKeep; '
        'git for-each-ref --format=\'%(objectname) %(refname)\' $prefix 2>/dev/null '
        '| while IFS=\' \' read -r _oid _ref; do '
        '[ -n "\$_ref" ] || continue; '
        'case "\$_keep" in '
        '*"|\$_oid|"*) ;; '
        '*) git update-ref -d "\$_ref" 2>/dev/null ;; '
        'esac; '
        'done; ); ',
      );
    }
    return buf.toString();
  }

  /// 构造多任务批量清理命令（删任务 / 删档案联动，单次 exec 清理全部仓库与任务）。
  static String buildBatchCleanupTasksCommand({
    required List<String> repoRoots,
    required List<String> taskIds,
  }) {
    final safeTasks = [
      for (final id in taskIds)
        if (id.isNotEmpty) safeTaskKey(id),
    ];
    if (repoRoots.isEmpty || safeTasks.isEmpty) return '';
    final buf = StringBuffer();
    for (final repoRoot in repoRoots) {
      if (repoRoot.isEmpty) continue;
      final qRepo = shellQuoteArg(repoRoot);
      buf.write('( cd $qRepo 2>/dev/null || exit 0; ');
      buf.write('gd=\$(git rev-parse --git-dir 2>/dev/null) || exit 0; ');
      for (final safeTask in safeTasks) {
        final prefix = shellQuoteArg('refs/aetherlink/checkpoints/$safeTask/');
        buf.write(
          'git for-each-ref --format="%(refname)" $prefix 2>/dev/null '
          '| while IFS= read -r _r; do [ -n "\$_r" ] && git update-ref -d "\$_r" 2>/dev/null; done; '
          'rm -f "\$gd/aetherlink/ckpt-index-$safeTask" '
          '"\$gd/aetherlink/ckpt-index-$safeTask.lock" 2>/dev/null; ',
        );
      }
      buf.write('); ');
    }
    return buf.toString();
  }

  /// 构造批量统计工作区全部仓库检查点 ref 条数与影子索引字节数的命令（单次 exec，顶层无 exit）。
  static String buildMeasureAllCheckpointsCommand(List<String> repoRoots) {
    if (repoRoots.isEmpty) return '';
    final buf = StringBuffer();
    for (final repoRoot in repoRoots) {
      if (repoRoot.isEmpty) continue;
      final qRepo = shellQuoteArg(repoRoot);
      buf
        ..write("printf '$_kMagicShell%s$_kFieldSepShell' $qRepo; ")
        ..write('( ')
        ..write('cd $qRepo 2>/dev/null || { printf \'0 0\'; exit 0; }; ')
        ..write(
          'gd=\$(git rev-parse --git-dir 2>/dev/null) || { printf \'0 0\'; exit 0; }; ',
        )
        ..write(
          '_refs=\$(git for-each-ref --format=\'%(refname)\' \'refs/aetherlink/checkpoints/\' 2>/dev/null | wc -l | tr -d \' \'); ',
        )
        ..write('_bytes=0; ')
        ..write(
          'if [ -d "\$gd/aetherlink" ]; then '
          'for _f in "\$gd/aetherlink"/ckpt-index-*; do '
          '[ -f "\$_f" ] || continue; '
          '_sz=\$(stat -c %s "\$_f" 2>/dev/null || stat -f %z "\$_f" 2>/dev/null || echo 0); '
          'case "\$_sz" in (*[!0-9]*|"") _sz=0 ;; esac; '
          '_bytes=\$((_bytes + _sz)); '
          'done; fi; ',
        )
        ..write('printf \'%s %s\' "\${_refs:-0}" "\${_bytes:-0}"; ')
        ..write('); ');
    }
    return buf.toString();
  }

  /// 解析 [buildMeasureAllCheckpointsCommand] 输出。
  static ({int repoCount, int refCount, int indexBytes})
  parseMeasureAllCheckpointsOutput(String raw) {
    var repoCount = 0;
    var refCount = 0;
    var indexBytes = 0;
    final records = raw.split(kRecordMagic);
    for (var i = 1; i < records.length; i++) {
      final sep = records[i].indexOf(kFieldSep);
      if (sep <= 0) continue;
      final body = records[i].substring(sep + 1).trim();
      final parts = body.split(RegExp(r'\s+'));
      final refs = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 0) : 0;
      final bytes = parts.length >= 2 ? (int.tryParse(parts[1]) ?? 0) : 0;
      if (refs > 0 || bytes > 0) repoCount++;
      refCount += refs;
      indexBytes += bytes;
    }
    return (repoCount: repoCount, refCount: refCount, indexBytes: indexBytes);
  }

  /// 构造一键清理全部仓库 `refs/aetherlink/checkpoints/` 与影子索引的批量命令（单次 exec）。
  static String buildClearAllCheckpointsCommand(List<String> repoRoots) {
    if (repoRoots.isEmpty) return '';
    final buf = StringBuffer();
    for (final repoRoot in repoRoots) {
      if (repoRoot.isEmpty) continue;
      final qRepo = shellQuoteArg(repoRoot);
      buf.write(
        '( cd $qRepo 2>/dev/null || exit 0; '
        'gd=\$(git rev-parse --git-dir 2>/dev/null) || exit 0; '
        'git for-each-ref --format="%(refname)" \'refs/aetherlink/checkpoints/\' 2>/dev/null '
        '| while IFS= read -r _r; do [ -n "\$_r" ] && git update-ref -d "\$_r" 2>/dev/null; done; '
        'rm -f "\$gd/aetherlink"/ckpt-index-* 2>/dev/null; ); ',
      );
    }
    return buf.toString();
  }

  /// 解析 `git diff --name-status --no-renames -z` 输出（状态\0路径\0…）。
  static List<RollbackFileChange> parseNameStatusZ(String raw) {
    final parts = raw.split('\x00');
    final files = <RollbackFileChange>[];
    for (var i = 0; i + 1 < parts.length; i += 2) {
      final status = parts[i].trim();
      final path = parts[i + 1];
      if (status.isEmpty || path.isEmpty) continue;
      files.add(
        RollbackFileChange(
          path: path,
          kind: switch (status[0]) {
            'A' => RollbackFileKind.added,
            'D' => RollbackFileKind.deleted,
            _ => RollbackFileKind.modified,
          },
        ),
      );
    }
    return files;
  }

  /// 解析 `git diff --numstat --no-renames -z` 输出（`add\tdel\tpath\0`）。
  static Map<String, (int?, int?)> parseNumstatZ(String raw) {
    final stats = <String, (int?, int?)>{};
    for (final token in raw.split('\x00')) {
      if (token.isEmpty) continue;
      final parts = token.split('\t');
      if (parts.length < 3) continue;
      final path = parts.sublist(2).join('\t');
      if (path.isEmpty) continue;
      stats[path] = (int.tryParse(parts[0]), int.tryParse(parts[1]));
    }
    return stats;
  }

  // ---------------------------------------------------------------------------
  // AgentCheckpointBackend 实现
  // ---------------------------------------------------------------------------

  Future<({CheckpointWorkspaceTarget? target, String? unavailableReason})>
  _requireTarget(String? workspaceId) async {
    final resolved = await _resolveTarget(workspaceId);
    if (resolved.unavailableReason != null || resolved.target == null) {
      return (
        target: null,
        unavailableReason: resolved.unavailableReason ?? '绑定的工作区不可用（未绑定或已被移除）',
      );
    }
    final target = resolved.target!;
    if (!target.canExec) {
      return (
        target: null,
        unavailableReason: '当前工作区为纯 SAF 后端，无法执行 git；检查点仅在 SSH / PRoot 工作区可用',
      );
    }
    return (target: target, unavailableReason: null);
  }

  Future<CheckpointRepoDiscovery> _discoverRepos(
    CheckpointWorkspaceTarget target, {
    bool useCache = true,
    Future<void>? cancelSignal,
  }) async {
    final key = '${target.workspaceId}|${target.workspaceRoot}';
    final cached = useCache ? _repoCache[key] : null;
    if (cached != null && _now().difference(cached.$2) < _repoCacheTtl) {
      return cached.$1;
    }
    final discovery = await target.discoverRepos(cancelSignal: cancelSignal);
    if (discovery.roots.isNotEmpty) {
      _repoCache[key] = (discovery, _now());
    }
    return discovery;
  }

  /// 解析检查点 commits 对应的仓库列表：已知非空 repoRoot 直接使用（0 次 find），
  /// 仅当遇到旧单仓库数据（空键 `''`）时才回退一次仓库发现。
  Future<List<(String, String)>> _resolveCommitRepos(
    CheckpointWorkspaceTarget target,
    Map<String, String> commits, {
    Future<void>? cancelSignal,
  }) async {
    final resolved = <(String, String)>[];
    String? legacyFallback;
    for (final MapEntry(key: root, value: commit) in commits.entries) {
      if (commit.isEmpty) continue;
      if (root.isNotEmpty) {
        resolved.add((root, commit));
        continue;
      }
      legacyFallback ??= (await _discoverRepos(
        target,
        useCache: true,
        cancelSignal: cancelSignal,
      )).roots.firstOrNull;
      if (legacyFallback == null) {
        throw StateError('工作区里没有发现 git 仓库，无法回滚旧检查点');
      }
      resolved.add((legacyFallback, commit));
    }
    if (resolved.isEmpty) {
      throw StateError('检查点没有可用的 commit 记录，无法回滚');
    }
    return resolved;
  }

  @override
  Future<AgentCheckpointResult> createCheckpoint({
    required String taskId,
    required String? workspaceId,
    Map<String, String> previous = const {},
    List<String>? targetPaths,
    Set<String> alreadySnapshottedRepos = const {},
    String? existingLedgerId,
    String? toolName,
    String? toolArgsJson,
    Future<void>? cancelSignal,
  }) async {
    final req = await _requireTarget(workspaceId);
    if (req.target == null) {
      return AgentCheckpointResult.unavailable(req.unavailableReason!);
    }
    final target = req.target!;
    final discovery = await _discoverRepos(
      target,
      useCache: true,
      cancelSignal: cancelSignal,
    );
    if (discovery.roots.isEmpty) {
      return const AgentCheckpointResult.unavailable(
        '工作区里没有发现 git 仓库，初始化 git 后可用检查点',
      );
    }

    final scopedRoots = (targetPaths != null && targetPaths.isNotEmpty)
        ? matchTargetRepos(
                repoRoots: discovery.roots,
                workspaceRoot: target.workspaceRoot,
                physicalRoot: discovery.physicalRoot,
                targetPaths: targetPaths,
              ) ??
              discovery.roots
        : discovery.roots;

    final pendingRoots = [
      for (final r in scopedRoots)
        if (!alreadySnapshottedRepos.contains(r)) r,
    ];
    if (pendingRoots.isEmpty) {
      return AgentCheckpointResult.ok(
        const {},
        reposTruncated: discovery.truncated,
      );
    }

    final cmd = buildBatchSnapshotCommand(
      taskId: taskId,
      repoRoots: pendingRoots,
      previous: previous,
    );
    final execRes = await target.exec(
      cmd,
      workingDirectory: target.workspaceRoot,
      timeout: const Duration(minutes: 2),
      cancelSignal: cancelSignal,
    );
    if (execRes.canceled) {
      return const AgentCheckpointResult.unavailable('检查点快照已取消');
    }
    if (execRes.timedOut) {
      return const AgentCheckpointResult.unavailable('git 快照超时（仓库过大或存储过慢）');
    }

    final outcomes = parseBatchSnapshotOutput(execRes.stdout);
    final commits = <String, String>{};
    final headCommits = <String, String>{};
    final skippedFiles = <String, List<String>>{};
    String? firstError;
    for (final o in outcomes) {
      if (o.commit != null && o.commit!.isNotEmpty) {
        commits[o.repoRoot] = o.commit!;
        if (o.headCommit != null && o.headCommit!.isNotEmpty) {
          headCommits[o.repoRoot] = o.headCommit!;
        }
        if (o.skippedFiles.isNotEmpty) {
          skippedFiles[o.repoRoot] = o.skippedFiles;
        }
      } else if (o.error != null && o.error!.isNotEmpty) {
        firstError ??= o.error;
      }
    }

    if (commits.isEmpty) {
      // 仓库可能被删除/移动：作废缓存，下次重新发现。
      invalidateCache(target.workspaceId);
      final stderr = execRes.stderr.trim();
      final detail = firstError ?? (stderr.isNotEmpty ? stderr : '未知错误');
      return AgentCheckpointResult.unavailable('git 快照失败：$detail');
    }

    try {
      _onReposCheckpointed?.call(target.workspaceId, commits.keys.toList());
    } catch (_) {}

    return AgentCheckpointResult.ok(
      commits,
      headCommits: headCommits,
      skippedFiles: skippedFiles,
      reposTruncated: discovery.truncated,
    );
  }

  @override
  Future<CheckpointPreviewResult> previewRollback({
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, List<String>> skippedFiles = const {},
    Future<void>? cancelSignal,
  }) async {
    final req = await _requireTarget(workspaceId);
    if (req.target == null) {
      throw StateError(req.unavailableReason!);
    }
    final target = req.target!;
    final resolved = await _resolveCommitRepos(
      target,
      commits,
      cancelSignal: cancelSignal,
    );
    final multi = resolved.length > 1;
    final cmd = buildBatchPreviewCommand(
      repos: resolved,
      skippedFiles: skippedFiles,
    );
    final execRes = await target.exec(
      cmd,
      workingDirectory: target.workspaceRoot,
      timeout: const Duration(minutes: 2),
      cancelSignal: cancelSignal,
    );
    if (execRes.canceled) {
      throw StateError('回滚预览已取消');
    }
    if (execRes.timedOut) {
      throw StateError('回滚预览超时（仓库改动过大）');
    }

    final outcomes = parseBatchPreviewOutput(execRes.stdout);
    if (outcomes.isEmpty) {
      final err = execRes.stderr.trim();
      throw StateError(err.isEmpty ? '对比检查点失败（无响应）' : '对比检查点失败：$err');
    }

    final files = <RollbackFileChange>[];
    final headCommits = <String, String>{};
    final truncatedRepos = <String, int>{};

    for (final o in outcomes) {
      if (o.missing) {
        throw StateError(
          '检查点提交已不存在（可能被清理），无法回滚'
          '${multi ? '：${repoNameOf(o.repoRoot)}' : ''}',
        );
      }
      if (o.error != null) {
        throw StateError(
          '对比检查点失败${multi ? '（${repoNameOf(o.repoRoot)}）' : ''}：${o.error}',
        );
      }
      if (o.headCommit != null) {
        headCommits[o.repoRoot] = o.headCommit!;
      }
      if (o.truncatedTotal != null) {
        truncatedRepos[o.repoRoot] = o.truncatedTotal!;
      }
      files.addAll(o.files);
    }

    files.sort(
      (a, b) => a.repoName != b.repoName
          ? a.repoName.compareTo(b.repoName)
          : a.path.compareTo(b.path),
    );
    return CheckpointPreviewResult(
      files: files,
      headCommits: headCommits,
      truncatedRepos: truncatedRepos,
    );
  }

  @override
  Future<String> loadFileDiff({
    required String? workspaceId,
    required Map<String, String> commits,
    required RollbackFileChange file,
    Future<void>? cancelSignal,
  }) async {
    final req = await _requireTarget(workspaceId);
    if (req.target == null) {
      throw StateError(req.unavailableReason!);
    }
    final target = req.target!;

    // 已知 repoRoot 时直接查 commits，0 次 find。
    String? repoRoot = file.repoRoot.isNotEmpty ? file.repoRoot : null;
    String? commit = repoRoot != null ? commits[repoRoot] : null;
    if (repoRoot == null || commit == null || commit.isEmpty) {
      final resolved = await _resolveCommitRepos(
        target,
        commits,
        cancelSignal: cancelSignal,
      );
      final match = resolved.firstWhere(
        (r) => file.repoRoot.isEmpty || r.$1 == file.repoRoot,
        orElse: () => resolved.first,
      );
      repoRoot = match.$1;
      commit = match.$2;
    }

    final diff = await target.exec(
      'git -c core.quotepath=off diff --no-color --no-renames '
      '${shellQuoteArg(commit)} -- ${shellQuoteArg(file.path)}',
      workingDirectory: repoRoot,
      timeout: const Duration(seconds: 30),
      cancelSignal: cancelSignal,
    );
    if (diff.canceled) {
      throw StateError('加载 diff 已取消');
    }
    if (diff.exitCode != 0) {
      throw StateError('取 diff 失败：${diff.stderr.trim()}');
    }
    if (diff.stdout.trim().isNotEmpty || file.kind != RollbackFileKind.added) {
      return diff.stdout;
    }

    // 检查点之后新增的未跟踪文件：git diff 为空，直接读取前 64KB / 200 行渲染 `+` 预览。
    final added = await target.exec(
      buildAddedFilePreviewCommand(file.path),
      workingDirectory: repoRoot,
      timeout: const Duration(seconds: 15),
      cancelSignal: cancelSignal,
    );
    if (added.canceled) {
      throw StateError('加载 diff 已取消');
    }
    if (added.exitCode != 0) {
      return '';
    }
    return formatAddedFilePreview(path: file.path, stdout: added.stdout);
  }

  @override
  Future<AgentRollbackResult> rollback({
    required String taskId,
    required String? workspaceId,
    required Map<String, String> commits,
    Map<String, String> latestCommits = const {},
    Map<String, List<String>> skippedFiles = const {},
    Map<String, List<String>>? selectedFilesByRepo,
    Future<void>? cancelSignal,
  }) async {
    final req = await _requireTarget(workspaceId);
    if (req.target == null) {
      throw StateError(req.unavailableReason!);
    }
    final target = req.target!;
    final allResolved = await _resolveCommitRepos(
      target,
      commits,
      cancelSignal: cancelSignal,
    );
    final resolved = selectedFilesByRepo == null
        ? allResolved
        : [
            for (final entry in allResolved)
              if ((selectedFilesByRepo[entry.$1] ?? const <String>[])
                  .isNotEmpty)
                entry,
          ];
    if (resolved.isEmpty) {
      return const AgentRollbackResult(safetyCommits: {}, files: []);
    }
    final multi = resolved.length > 1;

    // 第 1 次 exec：预检全部目标提交 + 批量拍安全快照。
    final preflightCmd = buildRollbackPreflightAndSafetyCommand(
      taskId: taskId,
      repos: resolved,
      latestCommits: latestCommits,
    );
    final preflightRes = await target.exec(
      preflightCmd,
      workingDirectory: target.workspaceRoot,
      timeout: const Duration(minutes: 2),
      cancelSignal: cancelSignal,
    );
    if (preflightRes.canceled) {
      throw StateError('回滚已取消');
    }
    if (preflightRes.timedOut) {
      throw StateError('回滚前安全快照超时，已中止');
    }

    final preflight = parseRollbackPreflightOutput(preflightRes.stdout);
    if (preflight.missingRepos.isNotEmpty) {
      final firstMissing = preflight.missingRepos.first;
      throw StateError(
        '检查点提交已不存在（可能被清理），无法回滚'
        '${multi ? '：${repoNameOf(firstMissing)}' : ''}',
      );
    }

    final safetyCommits = <String, String>{};
    final headCommits = <String, String>{};
    for (final s in preflight.snapshots) {
      if (s.error != null || s.commit == null || s.commit!.isEmpty) {
        throw StateError(
          '回滚前安全快照失败${multi ? '（${repoNameOf(s.repoRoot)}）' : ''}，已中止：'
          '${s.error ?? '未知错误'}',
        );
      }
      safetyCommits[s.repoRoot] = s.commit!;
      if (s.headCommit != null) headCommits[s.repoRoot] = s.headCommit!;
    }
    for (final (repoRoot, _) in resolved) {
      if (!safetyCommits.containsKey(repoRoot)) {
        throw StateError(
          '回滚前安全快照缺失${multi ? '（${repoNameOf(repoRoot)}）' : ''}，已中止',
        );
      }
    }

    // 筛出真正有差异的仓库；全部一致时跳过第 2 次 exec。
    final restoreTargets = <(String, String, String)>[
      for (final (repoRoot, targetCommit) in resolved)
        if (safetyCommits[repoRoot] != targetCommit)
          (repoRoot, targetCommit, safetyCommits[repoRoot]!),
    ];
    if (restoreTargets.isEmpty) {
      return AgentRollbackResult(
        safetyCommits: safetyCommits,
        files: const [],
        headCommits: headCommits,
      );
    }

    // 第 2 次 exec：批量还原有差异的仓库。
    final restoreCmd = buildBatchRestoreCommand(
      repos: restoreTargets,
      skippedFiles: skippedFiles,
      selectedFilesByRepo: selectedFilesByRepo,
    );
    final restoreRes = await target.exec(
      restoreCmd,
      workingDirectory: target.workspaceRoot,
      timeout: const Duration(minutes: 3),
      cancelSignal: cancelSignal,
    );
    if (restoreRes.canceled || restoreRes.timedOut) {
      throw CheckpointRollbackPartialFailure(
        message: restoreRes.canceled
            ? '回滚过程被中断，当前状态已保存为安全快照'
            : '回滚过程超时，当前状态已保存为安全快照',
        safetyCommits: safetyCommits,
      );
    }

    final restoreOutcomes = parseBatchRestoreOutput(restoreRes.stdout);
    final files = <RollbackFileChange>[];
    final errors = <String>[];
    final returnedRepos = <String>{};
    for (final o in restoreOutcomes) {
      returnedRepos.add(o.repoRoot);
      if (o.error != null) {
        errors.add('${multi ? '（${repoNameOf(o.repoRoot)}）' : ''}${o.error}');
      } else {
        files.addAll(o.files);
      }
    }
    for (final (repoRoot, _, _) in restoreTargets) {
      if (!returnedRepos.contains(repoRoot)) {
        errors.add('${multi ? '（${repoNameOf(repoRoot)}）' : ''}未返回还原结果');
      }
    }

    if (errors.isNotEmpty) {
      throw CheckpointRollbackPartialFailure(
        message: '还原失败：${errors.join('；')}',
        safetyCommits: safetyCommits,
      );
    }

    return AgentRollbackResult(
      safetyCommits: safetyCommits,
      files: files,
      headCommits: headCommits,
    );
  }

  @override
  Future<void> pruneUnreferencedRefs({
    required String taskId,
    required String? workspaceId,
    required Map<String, Set<String>> keepCommitsByRepo,
    Future<void>? cancelSignal,
  }) async {
    if (keepCommitsByRepo.isEmpty) return;
    try {
      final req = await _requireTarget(workspaceId);
      final target = req.target;
      if (target == null) return;
      final cmd = buildPruneUnreferencedRefsCommand(
        taskId: taskId,
        keepCommitsByRepo: keepCommitsByRepo,
      );
      if (cmd.isEmpty) return;
      await target.exec(
        cmd,
        workingDirectory: target.workspaceRoot,
        timeout: const Duration(minutes: 1),
        cancelSignal: cancelSignal,
      );
    } catch (_) {
      // 僵尸 ref 清理尽力而为，不阻断回滚主流程。
    }
  }

  @override
  Future<void> cleanupTasks({
    required String? workspaceId,
    required List<String> taskIds,
    Iterable<String> knownRepoRoots = const [],
    Future<void>? cancelSignal,
  }) async {
    if (taskIds.isEmpty) return;
    try {
      final req = await _requireTarget(workspaceId);
      final target = req.target;
      if (target == null) return;
      final roots = <String>{
        for (final r in knownRepoRoots)
          if (r.isNotEmpty) r,
      };
      if (roots.isEmpty) {
        final discovery = await _discoverRepos(
          target,
          useCache: true,
          cancelSignal: cancelSignal,
        );
        roots.addAll(discovery.roots);
      }
      if (roots.isEmpty) return;
      final cmd = buildBatchCleanupTasksCommand(
        repoRoots: roots.toList(),
        taskIds: taskIds,
      );
      if (cmd.isEmpty) return;
      await target.exec(
        cmd,
        workingDirectory: target.workspaceRoot,
        timeout: const Duration(minutes: 1),
        cancelSignal: cancelSignal,
      );
    } catch (_) {
      // 删任务清理尽力而为，不阻断删除流程。
    }
  }
}
