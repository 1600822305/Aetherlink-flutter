// The capability-layer view of a workspace. Three implementations are
// planned (see docs/智能体/工作区与智能体模式-设计构想.md §2.3):
//
//   ① LocalSafBackend  — phone-local, Android SAF; canExec=false
//   ② TermuxBackend    — same-device Termux; canExec=true
//   ③ RemoteSshBackend — desktop / remote daemon; canExec=true, isRemote=true
//
// **Isolation rule** (docs/本地SAF工作区插件-方法规格.md §1): only
// `LocalSafBackend` is allowed to import `package:aetherlink_saf/...`.
// UI / chat / agent code depends on this file, never on the plugin directly.
// When we swap or rewrite the SAF plugin, the blast radius stays at one Dart
// file.

/// Dependency / build / cache directories that recursive listings and
/// client-side search walks skip: huge generated trees that are almost never
/// what the caller wants. Shared by the file-editor's recursive listing and
/// the backends' fallback search walks so they behave consistently.
const Set<String> kWorkspaceSkippedDirs = {
  'node_modules',
  '.git',
  '.svn',
  '.hg',
  'dist',
  'build',
  'out',
  'target',
  '.dart_tool',
  '.gradle',
  '.idea',
  '.vscode',
  '__pycache__',
  '.venv',
  'venv',
  '.next',
  '.nuxt',
  'coverage',
  'Pods',
};

/// What a backend can do at runtime. UI / agent gates show or hide terminal
/// widgets, watcher subscriptions etc. based on this declaration.
class WorkspaceCapabilities {
  const WorkspaceCapabilities({
    required this.canExec,
    required this.canWatch,
    required this.isRemote,
    this.canWrite = true,
  });

  /// Whether the backend can run shell commands (Termux / SSH yes, SAF no).
  final bool canExec;

  /// Whether the backend supports the write / edit family (writeFile, create,
  /// delete, rename, move, copy, insertContent, replaceInFile, applyDiff). Real
  /// backends (SAF / SSH) are writable; read-only ones (the mock) set this
  /// false. UI gates the editor's save affordance and the file-tree's file-ops
  /// menu on it instead of probing the concrete backend type.
  final bool canWrite;

  /// Whether the backend can stream file-change events through
  /// [WorkspaceBackend.watch]. SAF has no inotify equivalent, so it can't see
  /// *external* edits (another app touching the same tree) — but it can and
  /// does report every mutation made **through this backend** (the editor's
  /// save, file-ops, the `@aether/file-editor` agent tools), which is the
  /// source the in-app browse / edit views care about. `canWatch = true`
  /// therefore means "emits change events for in-app mutations", not "full
  /// filesystem watch". A future Termux / SSH backend with a real inotify /
  /// fanotify feed can report external changes too under the same contract.
  final bool canWatch;

  /// Whether the backend talks to another device. `true` opens up extra
  /// concerns: pairing, latency, auth tokens, etc.
  final bool isRemote;
}

/// A backend-neutral directory entry. Sourced from the plugin's `FileInfo`
/// but stripped of platform-specific fields (`permissions`, `mimeType`) so
/// the rest of the app never has to know about SAF.
class WorkspaceEntry {
  const WorkspaceEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.mtime,
    this.isHidden = false,
  });

  factory WorkspaceEntry.fromJson(Map<String, dynamic> json) => WorkspaceEntry(
    name: json['name'] as String,
    path: json['path'] as String,
    isDirectory: json['isDirectory'] as bool? ?? false,
    size: (json['size'] as num?)?.toInt() ?? 0,
    mtime: (json['mtime'] as num?)?.toInt() ?? 0,
    isHidden: json['isHidden'] as bool? ?? false,
  );

  final String name;

  /// Opaque identifier used to address this entry. For [LocalSafBackend]
  /// this is a `content://` URI; for SSH / Termux it'll be a posix path.
  /// **Treat as opaque** — never split on `/` or otherwise parse it.
  final String path;

  final bool isDirectory;
  final int size;
  final int mtime;
  final bool isHidden;

  Map<String, dynamic> toJson() => {
    'name': name,
    'path': path,
    'isDirectory': isDirectory,
    'size': size,
    'mtime': mtime,
    'isHidden': isHidden,
  };
}

/// A slice of a file read by line range (backend-neutral mirror of the
/// plugin's `ReadFileRangeResult`). [rangeHash] is the sha256 of just this
/// range's bytes; pass it back to [WorkspaceBackend.applyDiff] as the
/// optimistic-lock token along with [startLine] / [endLine].
class WorkspaceFileRange {
  const WorkspaceFileRange({
    required this.content,
    required this.totalLines,
    required this.startLine,
    required this.endLine,
    required this.rangeHash,
    this.contentHash,
  });

  final String content;
  final int totalLines;
  final int startLine;
  final int endLine;
  final String rangeHash;

  /// 与本次切片来自同一份文本，用于检测时间戳未变化的并发写入。
  final String? contentHash;
}

/// Outcome of [WorkspaceBackend.applyDiff] (backend-neutral mirror of the
/// plugin's `ApplyDiffResult`). [backupPath] is non-null only when the call
/// requested a backup.
class WorkspaceDiffResult {
  const WorkspaceDiffResult({
    required this.success,
    required this.linesChanged,
    required this.linesAdded,
    required this.linesDeleted,
    this.backupPath,
  });

  final bool success;
  final int linesChanged;
  final int linesAdded;
  final int linesDeleted;
  final String? backupPath;
}

/// Result of a one-shot [WorkspaceBackend.exec] command (设计文档 §8.1). The
/// stream is *not* a PTY — stdout / stderr are captured separately and decoded
/// as UTF-8 so the model gets clean, parseable text (no ANSI / prompt noise).
class WorkspaceExecResult {
  const WorkspaceExecResult({
    required this.stdout,
    required this.stderr,
    required this.exitCode,
    this.timedOut = false,
    this.canceled = false,
  });

  final String stdout;
  final String stderr;

  /// The command's exit status. -1 when it could not be determined (e.g. the
  /// command was killed on timeout before reporting one).
  final int exitCode;

  /// True when the command was killed because it exceeded its timeout.
  final bool timedOut;

  /// True when the command was killed because the caller signalled
  /// cancellation (the user tapped 中断). The partial stdout / stderr captured
  /// before the kill are still returned.
  final bool canceled;
}

/// An interactive PTY shell session (设计文档 §8.2), backend-neutral so the
/// terminal UI never imports dartssh2. [output] streams combined stdout+stderr
/// bytes; [write] feeds stdin; [resize] tells the remote a new window size.
abstract class WorkspaceShellSession {
  /// Combined stdout + stderr bytes from the remote shell. Broadcast, so the
  /// terminal view can (re)subscribe freely.
  Stream<List<int>> get output;

  /// Sends [data] to the shell's stdin.
  void write(List<int> data);

  /// Informs the remote of a new terminal window size, in character cells.
  void resize(int columns, int rows);

  /// Completes when the shell exits or the transport drops.
  Future<void> get done;

  /// The shell's exit status once [done] completes, or null when unknown.
  int? get exitCode;

  /// Tears down the channel (sends EOF and stops piping output).
  Future<void> close();
}

/// A long-lived **non-PTY** child process (stdio MCP server 等)：stdin /
/// stdout / stderr 三路分离、无回显无 CR/LF 翻译，适合走 JSON-RPC 这类
/// 按行分帧的协议（PTY 的 [WorkspaceShellSession] 会破坏分帧）。
abstract class WorkspaceProcessSession {
  /// The process's raw stdout bytes.
  Stream<List<int>> get stdout;

  /// The process's raw stderr bytes (launch/runtime logs live here).
  Stream<List<int>> get stderr;

  /// Sends [data] to the process's stdin.
  void write(List<int> data);

  /// Completes when the process exits or the transport drops.
  Future<void> get done;

  /// The exit status once [done] completes, or null when unknown.
  int? get exitCode;

  /// Kills the process and releases the channel.
  Future<void> close();
}

/// Flattened result of [WorkspaceBackend.listDirRecursive]: the entries in
/// depth-first pre-order（每层目录在前、按名称排序）plus whether the
/// `maxEntries` cap cut the walk short.
class WorkspaceRecursiveListing {
  const WorkspaceRecursiveListing(this.entries, {required this.truncated});

  final List<WorkspaceEntry> entries;
  final bool truncated;
}

/// A matched line returned by [WorkspaceBackend.searchFilesWithMatches].
class WorkspaceSearchMatchLine {
  const WorkspaceSearchMatchLine({
    required this.lineNumber,
    required this.line,
  });

  /// 1-based 行号。
  final int lineNumber;
  final String line;
}

/// A search hit from [WorkspaceBackend.searchFilesWithMatches]: the entry plus
/// (for content searches) its matched lines. [matchCount] is the total number
/// of matching lines in the file — it can exceed `matches.length` when the
/// per-file cap truncated the list. Null when the backend didn't scan the
/// file's content (name-only search, unreadable / oversized file).
class WorkspaceSearchHit {
  const WorkspaceSearchHit({
    required this.entry,
    this.matchCount,
    this.matches = const [],
  });

  final WorkspaceEntry entry;
  final int? matchCount;
  final List<WorkspaceSearchMatchLine> matches;
}

/// Diff payload format for [WorkspaceBackend.applyDiff].
enum WorkspaceDiffFormat { searchReplace, unified }

/// What [WorkspaceBackend.searchFiles] matches against.
enum WorkspaceSearchType { name, content, both }

/// Kind of change reported by [WorkspaceBackend.watch].
///
/// [moved] covers both rename-in-place and move-to-another-dir: [WorkspaceChangeEvent.fromPath]
/// holds the entry's previous path and [WorkspaceChangeEvent.path] its new one.
enum WorkspaceChangeKind { created, modified, deleted, moved }

/// A single file-change notification emitted on [WorkspaceBackend.watch].
///
/// Paths are the backend's opaque entry identifiers (a `content://` URI on
/// SAF), so consumers must treat them as opaque and never parse them. Because
/// SAF can't derive a parent from a child URI, [parentPath] is populated only
/// when the backend knew the destination directory for the op (create / move /
/// copy); for the rest it is null and consumers recover the parent from their
/// own loaded tree.
class WorkspaceChangeEvent {
  const WorkspaceChangeEvent({
    required this.kind,
    required this.path,
    this.fromPath,
    this.parentPath,
  });

  final WorkspaceChangeKind kind;

  /// The affected entry. For [WorkspaceChangeKind.moved] this is the *new*
  /// path; for [WorkspaceChangeKind.deleted] the path that no longer exists.
  final String path;

  /// The previous path, set only for [WorkspaceChangeKind.moved] (rename/move).
  final String? fromPath;

  /// The destination directory of the op when the backend knew it (create /
  /// move / copy); null otherwise.
  final String? parentPath;
}

/// Backend interface — every workspace capability the rest of the app talks
/// to goes through this.
///
/// Methods that aren't supported on the current backend (`exec` on SAF,
/// `watch` everywhere for now, …) throw [UnsupportedError]; upstream code
/// should gate on [capabilities] before calling them. Write/edit/search
/// methods carry a default `UnsupportedError` implementation so read-only
/// backends (e.g. the mock) need not override them.
abstract class WorkspaceBackend {
  WorkspaceCapabilities get capabilities;

  /// 传输层当前是否已连通。无连接概念的后端（SAF / PRoot / mock）恒为 true；
  /// SSH 后端尚未建连或连接已断开时为 false。调用方可据此跳过非必要的后台
  /// 统计，避免触发一次可能要等很久才超时的连接。
  bool get isConnected => true;

  /// Round-trips [value] through the backend's transport. Used to verify
  /// the underlying channel / connection is wired before doing real work.
  Future<String> echo(String value);

  /// Whether the persisted authorization for [path] is still valid. Backends
  /// with no permission model (mock / posix) return `true`. The SAF backend
  /// returns `false` when its `content://` grant was revoked or expired — the
  /// opaque path string is unchanged but no longer accessible — so management
  /// UI can surface a 「重新授权」 affordance without doing a full directory read.
  Future<bool> verifyAccess(String path) async => true;

  /// A broadcast stream of file-change events for this backend. Only valid when
  /// [WorkspaceCapabilities.canWatch] is true; backends that can't watch throw
  /// [UnsupportedError]. The stream is workspace-wide (SAF can't scope by
  /// subtree because paths are opaque), so consumers filter the events they
  /// care about by path themselves.
  Stream<WorkspaceChangeEvent> watch() =>
      throw UnsupportedError('watch is not supported by this backend');

  /// Whether [path] is a protected entry that must not be deleted, renamed
  /// or moved — e.g. a mount point mapping to real phone storage (`/sdcard`
  /// in the PRoot backend), where a recursive delete would destroy the user's
  /// files. Contents *inside* a protected directory are not affected. UI
  /// hides the destructive actions and backends throw when one is attempted.
  bool isProtectedPath(String path) => false;

  /// 文件补丁不能沿链接越出绑定目录。不支持链接的后端沿用默认值。
  Future<bool> isSymbolicLink(String path) async => false;

  /// The backend user's home directory (posix path), used to expand `~` in
  /// tool-supplied paths. Null when the backend has no home concept (SAF) or
  /// it can't be determined.
  Future<String?> homePath() async => null;

  /// Lists the entries in [path]. Throws if [path] is a file or doesn't
  /// exist.
  Future<List<WorkspaceEntry>> listDir(String path);

  /// Recursive listing done entirely on the backend side in a single call —
  /// a fast path for backends where per-level [listDir] round-trips are
  /// expensive (SAF's method channel). Directories named in [skipDirs] are
  /// listed but not descended into. Returns null when the backend has no
  /// native implementation; callers then fall back to a per-level walk.
  Future<WorkspaceRecursiveListing?> listDirRecursive(
    String path, {
    required int maxDepth,
    Set<String> skipDirs = const {},
    int maxEntries = 2000,
  }) async => null;

  /// Reads [path] as UTF-8 text. Throws when the file is too large for a
  /// whole-file read (see plugin spec §3.3, 10 MB on Android); callers
  /// must fall back to a range read in that case.
  Future<String> readFile(String path);

  /// Reads lines `[startLine, endLine]` (1-based, inclusive) of [path].
  /// Use this when [readFile] would exceed the whole-file size cap.
  Future<WorkspaceFileRange> readFileRange(
    String path,
    int startLine,
    int endLine,
  ) => throw UnsupportedError('readFileRange is not supported by this backend');

  /// Number of lines in [path].
  Future<int> getLineCount(String path) =>
      throw UnsupportedError('getLineCount is not supported by this backend');

  /// Metadata (name / size / mtime / kind) for the entry at [path], without
  /// having to list its parent. Throws when [path] doesn't exist.
  Future<WorkspaceEntry> getFileInfo(String path) =>
      throw UnsupportedError('getFileInfo is not supported by this backend');

  /// Reads up to [length] raw bytes of [path] starting at [offset] (defaults
  /// to the whole file). Unlike [readFile] this does no text decoding, so it's
  /// safe to use on binary content — e.g. sniffing a file's header to decide
  /// whether it's text before handing it to a text editor.
  Future<List<int>> readFileBytes(String path, {int offset = 0, int? length}) =>
      throw UnsupportedError('readFileBytes is not supported by this backend');

  // ===== mutations =====

  /// Overwrites (or, when [append], appends to) [path] with [content].
  Future<void> writeFile(String path, String content, {bool append = false}) =>
      throw UnsupportedError('writeFile is not supported by this backend');

  /// Creates a file named [name] under [parentPath], returning its opaque
  /// path. When [content] is null an empty file is created.
  Future<String> createFile(
    String parentPath,
    String name, {
    String? content,
  }) => throw UnsupportedError('createFile is not supported by this backend');

  /// Creates a file named [name] under [parentPath] with raw [bytes] (no text
  /// encoding — safe for binary content like imports and zip archives),
  /// returning its opaque path.
  Future<String> createFileBytes(
    String parentPath,
    String name,
    List<int> bytes,
  ) => throw UnsupportedError(
    'createFileBytes is not supported by this backend',
  );

  /// Creates a directory named [name] under [parentPath], returning its
  /// opaque path.
  Future<String> createDirectory(
    String parentPath,
    String name, {
    bool recursive = false,
  }) => throw UnsupportedError(
    'createDirectory is not supported by this backend',
  );

  /// Deletes the file or directory at [path]. For non-empty directories
  /// pass [recursive].
  Future<void> delete(
    String path, {
    bool isDirectory = false,
    bool recursive = false,
  }) => throw UnsupportedError('delete is not supported by this backend');

  /// Renames the entry at [path] to [newName], returning its new opaque
  /// path.
  Future<String> rename(String path, String newName) =>
      throw UnsupportedError('rename is not supported by this backend');

  /// Moves the entry at [sourcePath] into [destinationParent], returning its
  /// new opaque path.
  Future<String> move(String sourcePath, String destinationParent) =>
      throw UnsupportedError('move is not supported by this backend');

  /// Copies the entry at [sourcePath] into [destinationParent], returning the
  /// copy's opaque path.
  Future<String> copy(
    String sourcePath,
    String destinationParent, {
    String? newName,
    bool overwrite = false,
  }) => throw UnsupportedError('copy is not supported by this backend');

  /// Inserts [content] before 1-based [line] in [path].
  Future<void> insertContent(String path, int line, String content) =>
      throw UnsupportedError('insertContent is not supported by this backend');

  /// Replaces occurrences of [search] with [replace] in [path], returning the
  /// number of replacements made.
  Future<int> replaceInFile(
    String path,
    String search,
    String replace, {
    bool isRegex = false,
    bool replaceAll = true,
    bool caseSensitive = true,
  }) =>
      throw UnsupportedError('replaceInFile is not supported by this backend');

  /// Applies [diff] to [path]. For optimistic locking pass the [rangeHash]
  /// from a prior [readFileRange] as [expectedRangeHash] together with the
  /// same [rangeStartLine] / [rangeEndLine]; the write is rejected if that
  /// range changed since it was read. Omit the range to lock against the
  /// whole file.
  Future<WorkspaceDiffResult> applyDiff(
    String path,
    String diff, {
    WorkspaceDiffFormat format = WorkspaceDiffFormat.searchReplace,
    bool createBackup = false,
    String? expectedRangeHash,
    int? rangeStartLine,
    int? rangeEndLine,
  }) => throw UnsupportedError('applyDiff is not supported by this backend');

  // ===== command execution =====

  /// Runs [command] once (non-interactive, **not** a PTY) and collects its
  /// output. Only valid when [WorkspaceCapabilities.canExec] is true; backends
  /// that can't exec throw [UnsupportedError]. [workingDirectory] defaults to
  /// the workspace root; [timeout] kills the command if it overruns (the result
  /// then has `timedOut = true`). [cancelSignal], when supplied, kills the
  /// command as soon as it completes (the result then has `canceled = true`) —
  /// this is how the run_command UI's 中断 button aborts a long-running command.
  /// [onOutput], when supplied, receives decoded stdout/stderr chunks as they
  /// arrive so the UI can render live output while the command runs.
  /// Intended for the AI `run_command` tool — see 设计文档 §8.1.
  Future<WorkspaceExecResult> exec(
    String command, {
    String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
    void Function(String chunk)? onOutput,
  }) => throw UnsupportedError('exec is not supported by this backend');

  /// Opens an interactive PTY shell (设计文档 §8.2) for a human terminal UI.
  /// Only valid when [WorkspaceCapabilities.canExec] is true. [columns] / [rows]
  /// seed the initial window size; [workingDirectory] (when given) `cd`s there
  /// first. Backends that can't exec throw [UnsupportedError].
  Future<WorkspaceShellSession> startShell({
    int columns = 80,
    int rows = 24,
    String? workingDirectory,
  }) => throw UnsupportedError('startShell is not supported by this backend');

  /// Starts [command] as a long-lived **non-PTY** process and returns its
  /// stdio channels (see [WorkspaceProcessSession]). Only valid when
  /// [WorkspaceCapabilities.canExec] is true; backends that can't exec throw
  /// [UnsupportedError]. Intended for protocol subprocesses（stdio MCP
  /// server）——one-shot commands should keep using [exec].
  Future<WorkspaceProcessSession> startProcess(
    String command, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => throw UnsupportedError('startProcess is not supported by this backend');

  /// Searches under [directory] for entries matching [query]. When [useRegex]
  /// is true, [query] is treated as a (case-insensitive) regular expression.
  Future<List<WorkspaceEntry>> searchFiles(
    String directory,
    String query, {
    WorkspaceSearchType searchType = WorkspaceSearchType.name,
    List<String> fileTypes = const [],
    int maxResults = 200,
    bool recursive = true,
    bool useRegex = false,
  }) => throw UnsupportedError('searchFiles is not supported by this backend');

  /// [searchFiles] variant that also returns each hit's matched lines
  /// (content searches), so callers don't need to re-read every hit to
  /// extract them. At most [maxMatchesPerFile] lines per file are returned;
  /// `matchCount` carries the file's total. Returns null when the backend
  /// can't provide match lines; callers then fall back to [searchFiles]
  /// plus their own read.
  Future<List<WorkspaceSearchHit>?> searchFilesWithMatches(
    String directory,
    String query, {
    WorkspaceSearchType searchType = WorkspaceSearchType.name,
    List<String> fileTypes = const [],
    int maxResults = 200,
    bool useRegex = false,
    int maxMatchesPerFile = 5,
  }) async => null;
}
