// RemoteSshBackend — the **only** file in the app allowed to import
// `package:dartssh2/dartssh2.dart` (设计文档 §2 / §11 isolation rule, mirroring
// the SAF plugin rule). UI / chat / agent code depends on the
// `WorkspaceBackend` abstraction, never on dartssh2 directly, so swapping the
// SSH library keeps its blast radius at this one file. A guard test
// (test/architecture/ssh_import_boundary_test.dart) enforces this.
//
// Lazily opens (and reuses) one SSHClient + SFTP channel per connection and
// verifies the host key TOFU-style. Implements:
//   · SSH-1 reads   — listDir / readFile / readFileBytes / getFileInfo /
//     verifyAccess (+ readFileRange / getLineCount via workspace_text_ops);
//   · SSH-2 writes  — the SFTP write family + text edits (read-modify-write);
//   · SSH-3 exec    — one-shot, non-PTY `exec()` over an exec channel.
// SSH-3b (interactive PTY shell) lands next.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../domain/ssh_connection.dart';
import '../domain/workspace_backend.dart';
import '../domain/workspace_text_ops.dart' as text_ops;

/// Whole-file read cap, matching the SAF backend's 10 MB limit (plugin spec
/// §3.3): [readFile] above this throws so callers fall back to a range read.
const int kSshReadFileMaxBytes = 10 * 1024 * 1024;

/// 跨块 UTF-8 流式解码的实时输出回调：多字节字符（中文 3 字节）被切在
/// 两块之间时不会各自解成 `�`，残余字节留到下一块再拼。
class _LiveTextSink implements Sink<String> {
  _LiveTextSink(this._onText);
  final void Function(String) _onText;
  @override
  void add(String data) {
    if (data.isNotEmpty) _onText(data);
  }

  @override
  void close() {}
}

ByteConversionSink? _liveDecoder(void Function(String chunk)? onOutput) =>
    onOutput == null
    ? null
    : const Utf8Decoder(allowMalformed: true)
          .startChunkedConversion(_LiveTextSink(onOutput));

const Duration _kConnectTimeout = Duration(seconds: 20);

/// How often the external-change poller re-lists watched directories (SSH-4).
const Duration _kPollInterval = Duration(seconds: 5);

/// LRU cap on polled directories — only the most-recently browsed ones are
/// watched, so casual deep browsing can't grow the poll set without bound.
const int _kMaxWatchedDirs = 64;

/// Thrown by connection / read operations with a user-facing message.
class SshBackendException implements Exception {
  const SshBackendException(this.message);
  final String message;
  @override
  String toString() => message;
}

class RemoteSshBackend extends WorkspaceBackend {
  RemoteSshBackend(
    this.connectionId, {
    required this.resolveParams,
    this.onLearnFingerprint,
  });

  /// The `SshConnection.id` this backend talks through. Multiple workspaces on
  /// the same server share one backend / transport (设计文档 §4.1).
  final String connectionId;

  /// Reads the current connection inputs at connect time.
  final Future<SshConnectParams> Function() resolveParams;

  /// Persists a fingerprint learned on first contact (TOFU). Null when the
  /// caller doesn't want to remember (e.g. the pool always has an expected one).
  final Future<void> Function(String fingerprint)? onLearnFingerprint;

  SSHClient? _client;
  SftpClient? _sftp;
  bool _alive = false;
  Future<SftpClient>? _connecting;

  // External-change polling (SSH-4): snapshot of each browsed directory's
  // children (name → signature) plus an LRU order, re-listed on a timer to
  // surface edits made *outside* this app (terminal commands, collaborators).
  final Map<String, Map<String, String>> _watchSnapshots = {};
  final List<String> _watchOrder = [];
  Timer? _pollTimer;
  bool _polling = false;

  // In-app change bus (same contract as LocalSafBackend): every mutation made
  // through this backend is emitted so the tree / editor refresh live.
  // Broadcast so late subscribers don't error.
  final StreamController<WorkspaceChangeEvent> _changes =
      StreamController<WorkspaceChangeEvent>.broadcast();

  void _emit(
    WorkspaceChangeKind kind,
    String path, {
    String? fromPath,
    String? parentPath,
  }) {
    if (!_changes.hasListener) return;
    _changes.add(
      WorkspaceChangeEvent(
        kind: kind,
        path: path,
        fromPath: fromPath,
        parentPath: parentPath,
      ),
    );
  }

  @override
  WorkspaceCapabilities get capabilities => const WorkspaceCapabilities(
        canExec: true,
        canWatch: true,
        isRemote: true,
      );

  @override
  bool get isConnected => _sftp != null && _alive;

  @override
  Stream<WorkspaceChangeEvent> watch() => _changes.stream;

  // ===== connection lifecycle =====

  Future<SftpClient> _sftpClient() async {
    final existing = _sftp;
    if (existing != null && _alive) return existing;
    return _connecting ??= _connect().whenComplete(() => _connecting = null);
  }

  Future<SftpClient> _connect() async {
    final params = await resolveParams();
    final identities = _loadIdentities(params);

    final SSHSocket socket;
    try {
      socket = await SSHSocket.connect(
        params.host,
        params.port,
        timeout: _kConnectTimeout,
      );
    } catch (e) {
      throw SshBackendException('无法连接 ${params.host}:${params.port} · $e');
    }

    final client = SSHClient(
      socket,
      username: params.username,
      identities: identities,
      onPasswordRequest: params.authType == SshAuthType.password
          ? () => params.password
          : null,
      onVerifyHostKey: (type, fingerprint) =>
          _verifyHostKey(params.expectedFingerprint, fingerprint),
    );
    try {
      await client.authenticated;
    } catch (e) {
      client.close();
      throw SshBackendException('认证失败 · $e');
    }

    final sftp = await client.sftp();
    _client = client;
    _sftp = sftp;
    _alive = true;
    unawaited(_markDeadWhenDone(client));
    return sftp;
  }

  Future<void> _markDeadWhenDone(SSHClient client) async {
    try {
      await client.done;
    } catch (_) {
      // Connection dropped with an error — still mark dead so we reconnect.
    }
    _alive = false;
  }

  FutureOr<bool> _verifyHostKey(String? expected, Uint8List fingerprint) {
    final actual = _fingerprintString(fingerprint);
    if (expected == null || expected.isEmpty) {
      // First contact: trust and remember (TOFU).
      final learn = onLearnFingerprint;
      if (learn != null) unawaited(learn(actual));
      return true;
    }
    return actual == expected;
  }

  static List<SSHKeyPair>? _loadIdentities(SshConnectParams params) {
    if (params.authType != SshAuthType.privateKey) return null;
    final pem = params.privateKeyPem ?? '';
    try {
      return SSHKeyPair.fromPem(pem, params.passphrase);
    } catch (e) {
      throw const SshBackendException('私钥解析失败：密码错误或密钥格式不受支持');
    }
  }

  // dartssh2 hands us the OpenSSH SHA256 fingerprint as UTF-8 bytes of
  // "SHA256:<base64>"; decode straight back to that string for storage/compare.
  static String _fingerprintString(Uint8List fingerprint) {
    try {
      return utf8.decode(fingerprint);
    } catch (_) {
      return fingerprint
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join(':');
    }
  }

  // ===== reads =====

  @override
  Future<String> echo(String value) async {
    // Round-trips through the SFTP channel by confirming it's live.
    await _sftpClient();
    return value;
  }

  String? _homePath;

  @override
  Future<String?> homePath() async {
    if (_homePath != null) return _homePath;
    try {
      final sftp = await _sftpClient();
      // SFTP sessions start in the user's home; canonicalise '.' to get it.
      return _homePath = await sftp.absolute('.');
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> verifyAccess(String path) async {
    try {
      final sftp = await _sftpClient();
      await sftp.stat(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<WorkspaceEntry>> listDir(String path) async {
    final out = await _listEntries(path);
    // Track this dir so the poller can surface external changes (SSH-4). Only
    // dirs the UI actually browses pass through here (searchFiles walks SFTP
    // directly), so the watch set stays scoped to what the user sees.
    _recordSnapshot(path, out);
    _ensurePolling();
    return out;
  }

  Future<List<WorkspaceEntry>> _listEntries(String path) async {
    final sftp = await _sftpClient();
    final names = await sftp.listdir(path);
    final out = <WorkspaceEntry>[];
    for (final n in names) {
      if (n.filename == '.' || n.filename == '..') continue;
      final childPath = _join(path, n.filename);
      var attr = n.attr;
      // listdir reports a symlink by its own (lstat) type, so a link pointing at
      // a directory looks like a plain file — it can't be expanded and opening
      // it reads a dir (SftpStatusError code 4). Follow it with stat() to
      // classify by the *target* (termux-setup-storage makes ~/storage/* such
      // links). Dangling/inaccessible links keep their lstat attrs.
      if (attr.isSymbolicLink) {
        try {
          attr = await sftp.stat(childPath);
        } catch (_) {}
      }
      out.add(_toEntry(childPath, n.filename, attr));
    }
    return out;
  }

  @override
  Future<String> readFile(String path) async {
    final sftp = await _sftpClient();
    final attrs = await sftp.stat(path);
    final size = attrs.size ?? 0;
    if (size > kSshReadFileMaxBytes) {
      throw SshBackendException(
        '文件过大（$size 字节），超过 $kSshReadFileMaxBytes 上限，请按行范围读取',
      );
    }
    return _readWhole(sftp, path);
  }

  @override
  Future<WorkspaceFileRange> readFileRange(
    String path,
    int startLine,
    int endLine,
  ) async {
    final sftp = await _sftpClient();
    return text_ops.readFileRange(
      await _readWhole(sftp, path),
      startLine,
      endLine,
    );
  }

  @override
  Future<int> getLineCount(String path) async {
    final sftp = await _sftpClient();
    return text_ops.countLines(await _readWhole(sftp, path));
  }

  @override
  Future<WorkspaceEntry> getFileInfo(String path) async {
    final sftp = await _sftpClient();
    final attrs = await sftp.stat(path);
    return _toEntry(path, _basename(path), attrs);
  }

  @override
  Future<List<int>> readFileBytes(
    String path, {
    int offset = 0,
    int? length,
  }) async {
    final sftp = await _sftpClient();
    final file = await sftp.open(path);
    try {
      return await file.readBytes(offset: offset, length: length);
    } finally {
      await file.close();
    }
  }

  Future<String> _readWhole(SftpClient sftp, String path) async {
    final file = await sftp.open(path);
    try {
      final bytes = await file.readBytes();
      return utf8.decode(bytes, allowMalformed: true);
    } finally {
      await file.close();
    }
  }

  WorkspaceEntry _toEntry(String path, String name, SftpFileAttrs a) =>
      WorkspaceEntry(
        name: name,
        path: path,
        isDirectory: a.isDirectory,
        size: a.size ?? 0,
        // SFTP mtime is seconds since epoch; WorkspaceEntry.mtime is ms (SAF).
        mtime: (a.modifyTime ?? 0) * 1000,
        isHidden: name.startsWith('.'),
      );

  /// Joins a posix [parent] dir with a child [name]. The backend owns SSH path
  /// construction (consumers still treat the result as opaque).
  static String _join(String parent, String name) {
    if (parent.isEmpty) return name;
    if (parent == '/') return '/$name';
    return parent.endsWith('/') ? '$parent$name' : '$parent/$name';
  }

  static String _basename(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    final i = p.lastIndexOf('/');
    return i < 0 ? p : p.substring(i + 1);
  }

  static String _dirname(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    final i = p.lastIndexOf('/');
    if (i < 0) return '.';
    if (i == 0) return '/';
    return p.substring(0, i);
  }

  // ===== mutations =====

  @override
  Future<void> writeFile(String path, String content, {bool append = false}) async {
    final sftp = await _sftpClient();
    final mode = append
        ? SftpFileOpenMode.write | SftpFileOpenMode.create | SftpFileOpenMode.append
        : SftpFileOpenMode.write |
            SftpFileOpenMode.create |
            SftpFileOpenMode.truncate;
    final file = await sftp.open(path, mode: mode);
    try {
      await file.writeBytes(Uint8List.fromList(utf8.encode(content)));
    } finally {
      await file.close();
    }
    _emit(WorkspaceChangeKind.modified, path);
  }

  @override
  Future<String> createFile(
    String parentPath,
    String name, {
    String? content,
  }) async {
    final sftp = await _sftpClient();
    final path = _join(parentPath, name);
    final file = await sftp.open(
      path,
      mode: SftpFileOpenMode.write |
          SftpFileOpenMode.create |
          SftpFileOpenMode.exclusive,
    );
    try {
      if (content != null && content.isNotEmpty) {
        await file.writeBytes(Uint8List.fromList(utf8.encode(content)));
      }
    } finally {
      await file.close();
    }
    _emit(WorkspaceChangeKind.created, path, parentPath: parentPath);
    return path;
  }

  @override
  Future<String> createFileBytes(
    String parentPath,
    String name,
    List<int> bytes,
  ) async {
    final sftp = await _sftpClient();
    final path = _join(parentPath, name);
    final file = await sftp.open(
      path,
      mode: SftpFileOpenMode.write |
          SftpFileOpenMode.create |
          SftpFileOpenMode.exclusive,
    );
    try {
      await file.writeBytes(Uint8List.fromList(bytes));
    } finally {
      await file.close();
    }
    _emit(WorkspaceChangeKind.created, path, parentPath: parentPath);
    return path;
  }

  @override
  Future<String> createDirectory(
    String parentPath,
    String name, {
    bool recursive = false,
  }) async {
    final sftp = await _sftpClient();
    final path = _join(parentPath, name);
    if (!recursive) {
      await sftp.mkdir(path);
    } else {
      // Create each missing ancestor in turn; ignore "already exists" failures.
      final segments = path.split('/');
      var current = path.startsWith('/') ? '' : '.';
      for (final seg in segments) {
        if (seg.isEmpty) continue;
        current = current.isEmpty ? '/$seg' : _join(current, seg);
        try {
          await sftp.mkdir(current);
        } catch (_) {
          // Most likely already exists — keep going.
        }
      }
    }
    _emit(WorkspaceChangeKind.created, path, parentPath: parentPath);
    return path;
  }

  /// 受保护路径：Android 共享存储挂载点与 Termux 的 ~/storage 目录
  /// （termux-setup-storage 生成，内含指向真实手机存储的符号链接）。
  /// 对它们做删除/重命名/移动会直接作用到手机真实文件；挂载点
  /// 内部的文件不受限（与 proot 后端的 sdcard 保护同语义）。
  static const Set<String> _protectedMounts = {
    '/storage',
    '/storage/emulated',
    '/storage/emulated/0',
    '/sdcard',
    '/data/data/com.termux/files/home/storage',
  };

  static String _stripTrailingSlash(String path) =>
      path.length > 1 && path.endsWith('/')
          ? path.substring(0, path.length - 1)
          : path;

  @override
  bool isProtectedPath(String path) =>
      _protectedMounts.contains(_stripTrailingSlash(path));

  void _guardProtected(String path) {
    if (isProtectedPath(path)) {
      throw SshBackendException(
        '受保护路径：$path 是手机存储挂载点，不允许删除/重命名/移动',
      );
    }
  }

  // Whether [path] itself is a symlink (dartssh2 has no lstat; readlink
  // succeeds only on links).
  Future<bool> _isSymlink(SftpClient sftp, String path) async {
    try {
      await sftp.readlink(path);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> delete(
    String path, {
    bool isDirectory = false,
    bool recursive = false,
  }) async {
    _guardProtected(path);
    final sftp = await _sftpClient();
    // 符号链接只删链接本身，绝不跟进目标递归删除（Termux 的
    // ~/storage/* 指向真实手机存储，跟进会摧毁用户文件）。
    if (await _isSymlink(sftp, path)) {
      await sftp.remove(path);
    } else if (!isDirectory) {
      await sftp.remove(path);
    } else if (!recursive) {
      await sftp.rmdir(path);
    } else {
      await _deleteTree(path);
    }
    _emit(WorkspaceChangeKind.deleted, path);
  }

  // Recursive dir deletion runs server-side as one `rm -rf` — one round trip
  // instead of one SFTP remove per file.
  Future<void> _deleteTree(String dir) async {
    final r = await exec(
      'rm -rf -- ${_shellQuote(dir)}',
      timeout: const Duration(minutes: 5),
    );
    if (r.timedOut) {
      throw const SshBackendException('删除超时（rm -rf 超过 5 分钟）');
    }
    if (r.exitCode != 0) {
      final err = r.stderr.trim();
      throw SshBackendException(
        '删除失败（rm -rf 退出码 ${r.exitCode}）${err.isEmpty ? '' : ' · $err'}',
      );
    }
  }

  @override
  Future<String> rename(String path, String newName) async {
    _guardProtected(path);
    final sftp = await _sftpClient();
    final newPath = _join(_dirname(path), newName);
    await _renameOrCopyDelete(sftp, path, newPath);
    _emit(WorkspaceChangeKind.moved, newPath, fromPath: path);
    return newPath;
  }

  @override
  Future<String> move(String sourcePath, String destinationParent) async {
    _guardProtected(sourcePath);
    final sftp = await _sftpClient();
    final newPath = _join(destinationParent, _basename(sourcePath));
    await _renameOrCopyDelete(sftp, sourcePath, newPath);
    _emit(
      WorkspaceChangeKind.moved,
      newPath,
      fromPath: sourcePath,
      parentPath: destinationParent,
    );
    return newPath;
  }

  // SFTP rename 不能跨文件系统（如 Termux 下共享存储与应用私有目录之间，
  // 服务端返回 Failure code 4），降级为复制+删除完成移动。符号链接不降级
  // （复制会跟进目标，可能把真实手机存储整棵复制/删除），直接抛原错误。
  Future<void> _renameOrCopyDelete(
    SftpClient sftp,
    String from,
    String to,
  ) async {
    try {
      await sftp.rename(from, to);
      return;
    } on SftpStatusError {
      if (await _isSymlink(sftp, from)) rethrow;
      final attrs = await sftp.stat(from);
      if (attrs.isDirectory) {
        await _copyTree(sftp, from, to, false);
        await _deleteTree(from);
      } else {
        await _copyFile(sftp, from, to, false);
        await sftp.remove(from);
      }
    }
  }

  @override
  Future<String> copy(
    String sourcePath,
    String destinationParent, {
    String? newName,
    bool overwrite = false,
  }) async {
    final sftp = await _sftpClient();
    final destPath = _join(destinationParent, newName ?? _basename(sourcePath));
    final srcAttrs = await sftp.stat(sourcePath);
    if (srcAttrs.isDirectory) {
      await _copyTree(sftp, sourcePath, destPath, overwrite);
    } else {
      await _copyFile(sftp, sourcePath, destPath, overwrite);
    }
    _emit(WorkspaceChangeKind.created, destPath, parentPath: destinationParent);
    return destPath;
  }

  Future<void> _copyFile(
    SftpClient sftp,
    String src,
    String dest,
    bool overwrite,
  ) async {
    final input = await sftp.open(src);
    Uint8List bytes;
    try {
      bytes = await input.readBytes();
    } finally {
      await input.close();
    }
    final mode = SftpFileOpenMode.write |
        SftpFileOpenMode.create |
        (overwrite ? SftpFileOpenMode.truncate : SftpFileOpenMode.exclusive);
    final output = await sftp.open(dest, mode: mode);
    try {
      await output.writeBytes(bytes);
    } finally {
      await output.close();
    }
  }

  Future<void> _copyTree(
    SftpClient sftp,
    String src,
    String dest,
    bool overwrite,
  ) async {
    try {
      await sftp.mkdir(dest);
    } catch (_) {
      if (!overwrite) rethrow;
    }
    for (final n in await sftp.listdir(src)) {
      if (n.filename == '.' || n.filename == '..') continue;
      final childSrc = _join(src, n.filename);
      final childDest = _join(dest, n.filename);
      if (n.attr.isDirectory) {
        await _copyTree(sftp, childSrc, childDest, overwrite);
      } else {
        await _copyFile(sftp, childSrc, childDest, overwrite);
      }
    }
  }

  // ===== text edits (read-modify-write via the shared text ops) =====

  @override
  Future<void> insertContent(String path, int line, String content) async {
    final sftp = await _sftpClient();
    final updated = text_ops.insertContent(
      await _readWhole(sftp, path),
      line,
      content,
    );
    await _overwrite(sftp, path, updated);
    _emit(WorkspaceChangeKind.modified, path);
  }

  @override
  Future<int> replaceInFile(
    String path,
    String search,
    String replace, {
    bool isRegex = false,
    bool replaceAll = true,
    bool caseSensitive = true,
  }) async {
    final sftp = await _sftpClient();
    final result = text_ops.replaceInFile(
      await _readWhole(sftp, path),
      search,
      replace,
      isRegex: isRegex,
      replaceAll: replaceAll,
      caseSensitive: caseSensitive,
    );
    if (result.replacements > 0) {
      await _overwrite(sftp, path, result.newContent);
      _emit(WorkspaceChangeKind.modified, path);
    }
    return result.replacements;
  }

  @override
  Future<WorkspaceDiffResult> applyDiff(
    String path,
    String diff, {
    WorkspaceDiffFormat format = WorkspaceDiffFormat.searchReplace,
    bool createBackup = false,
    String? expectedRangeHash,
    int? rangeStartLine,
    int? rangeEndLine,
  }) async {
    final sftp = await _sftpClient();
    final original = await _readWhole(sftp, path);
    final outcome = text_ops.applyDiff(
      original,
      diff,
      format: format,
      expectedRangeHash: expectedRangeHash,
      rangeStartLine: rangeStartLine,
      rangeEndLine: rangeEndLine,
    );
    if (!outcome.success || outcome.newContent == null) {
      return const WorkspaceDiffResult(
        success: false,
        linesChanged: 0,
        linesAdded: 0,
        linesDeleted: 0,
      );
    }
    String? backupPath;
    if (createBackup) {
      backupPath = '$path.bak';
      await _overwrite(sftp, backupPath, original);
    }
    await _overwrite(sftp, path, outcome.newContent!);
    _emit(WorkspaceChangeKind.modified, path);
    return WorkspaceDiffResult(
      success: true,
      linesChanged: outcome.linesChanged,
      linesAdded: outcome.linesAdded,
      linesDeleted: outcome.linesDeleted,
      backupPath: backupPath,
    );
  }

  Future<void> _overwrite(SftpClient sftp, String path, String content) async {
    final file = await sftp.open(
      path,
      mode: SftpFileOpenMode.write |
          SftpFileOpenMode.create |
          SftpFileOpenMode.truncate,
    );
    try {
      await file.writeBytes(Uint8List.fromList(utf8.encode(content)));
    } finally {
      await file.close();
    }
  }

  // ===== search =====

  // Fast path first: run `find` / `grep` on the remote host over an exec
  // channel, so the traversal happens server-side in one round trip instead
  // of one SFTP listdir per directory (and one whole-file read per candidate
  // for content search). Falls back to the client-side SFTP walk when the
  // fast path can't run (regex file-name matching, remote tools missing,
  // exec failing).
  @override
  Future<List<WorkspaceEntry>> searchFiles(
    String directory,
    String query, {
    WorkspaceSearchType searchType = WorkspaceSearchType.name,
    List<String> fileTypes = const [],
    int maxResults = 200,
    bool recursive = true,
    bool useRegex = false,
  }) async {
    if (recursive && query.isNotEmpty) {
      final fast = await _searchViaExec(
        directory,
        query,
        searchType: searchType,
        fileTypes: fileTypes,
        maxResults: maxResults,
        useRegex: useRegex,
      );
      if (fast != null) return fast;
    }
    final sftp = await _sftpClient();
    final results = <WorkspaceEntry>[];
    final nameMatcher = useRegex
        ? RegExp(query, caseSensitive: false)
        : RegExp(RegExp.escape(query), caseSensitive: false);
    bool nameHit(String name) => useRegex || query.isEmpty
        ? nameMatcher.hasMatch(name)
        : name.toLowerCase().contains(query.toLowerCase());

    Future<void> walk(String dir) async {
      if (results.length >= maxResults) return;
      List<SftpName> entries;
      try {
        entries = await sftp.listdir(dir);
      } catch (_) {
        return; // unreadable dir — skip
      }
      for (final n in entries) {
        if (results.length >= maxResults) return;
        if (n.filename == '.' || n.filename == '..') continue;
        final path = _join(dir, n.filename);
        final isDir = n.attr.isDirectory;
        // [fileTypes] (extension filter) only constrains files, never dirs (we
        // still recurse into them).
        final typeOk = fileTypes.isEmpty ||
            isDir ||
            fileTypes.any(
              (t) => n.filename.toLowerCase().endsWith(t.toLowerCase()),
            );

        var matched = false;
        if (searchType == WorkspaceSearchType.name ||
            searchType == WorkspaceSearchType.both) {
          matched = typeOk && nameHit(n.filename);
        }
        if (!matched &&
            !isDir &&
            typeOk &&
            (searchType == WorkspaceSearchType.content ||
                searchType == WorkspaceSearchType.both)) {
          matched = await _contentMatch(sftp, path, nameMatcher);
        }
        if (matched) results.add(_toEntry(path, n.filename, n.attr));
        if (isDir && recursive && !kWorkspaceSkippedDirs.contains(n.filename)) {
          await walk(path);
        }
      }
    }

    await walk(directory);
    return results;
  }

  Future<bool> _contentMatch(
    SftpClient sftp,
    String path,
    RegExp matcher,
  ) async {
    try {
      final attrs = await sftp.stat(path);
      if ((attrs.size ?? 0) > kSshReadFileMaxBytes) return false;
      final content = await _readWhole(sftp, path);
      return matcher.hasMatch(content);
    } catch (_) {
      return false;
    }
  }

  /// Server-side search: file names via `find -iname`, content via
  /// `rg -il` when the remote has ripgrep (parallel walk, honours .gitignore,
  /// skips binaries/hidden files) falling back to `grep -rIli` (`-I` skips
  /// binaries; `-i` matches the walk's case-insensitive semantics).
  /// Returns null when this path can't be used,
  /// so the caller falls back to the SFTP walk:
  /// · regex name matching (`find -iname` is glob-only);
  /// · name search with an extension filter (the walk handles it);
  /// · the remote command timing out, missing, or failing without output.
  /// Partial output with a non-zero exit (unreadable subdirs) is kept.
  Future<List<WorkspaceEntry>?> _searchViaExec(
    String directory,
    String query, {
    required WorkspaceSearchType searchType,
    required List<String> fileTypes,
    required int maxResults,
    required bool useRegex,
  }) async {
    final wantsName = searchType == WorkspaceSearchType.name ||
        searchType == WorkspaceSearchType.both;
    final wantsContent = searchType == WorkspaceSearchType.content ||
        searchType == WorkspaceSearchType.both;
    if (wantsName && (useRegex || fileTypes.isNotEmpty)) return null;
    const timeout = Duration(seconds: 30);
    try {
      final paths = <String>[];
      if (wantsName) {
        final pattern = '*${_globEscape(query)}*';
        final r = await exec(
          'find ${_shellQuote(directory)} -iname ${_shellQuote(pattern)}',
          timeout: timeout,
        );
        if (r.timedOut || (r.exitCode != 0 && r.stdout.trim().isEmpty)) {
          return null;
        }
        paths.addAll(const LineSplitter().convert(r.stdout));
      }
      if (wantsContent) {
        // 优先用远端 ripgrep（并行遍历 + 自动跳过二进制/.gitignore，大仓库
        // 快一个量级），不可用时退回 grep。
        final String cmd;
        if (await _hasRemoteRg()) {
          final globs = [
            for (final t in fileTypes) '--glob ${_shellQuote('*$t')}',
          ].join(' ');
          final mode = useRegex ? '' : '-F ';
          cmd = 'rg -il --no-messages $mode$globs-e ${_shellQuote(query)} '
              '-- ${_shellQuote(directory)}';
        } else {
          final includes = [
            for (final t in fileTypes) '--include=${_shellQuote('*$t')}',
          ].join(' ');
          final mode = useRegex ? '-E' : '-F';
          final excludes = kWorkspaceSkippedDirs
              .map((d) => '--exclude-dir=${_shellQuote(d)}')
              .join(' ');
          cmd = 'grep -rIli $mode $includes $excludes '
              '-e ${_shellQuote(query)} -- ${_shellQuote(directory)}';
        }
        final r = await exec(cmd, timeout: timeout);
        // rg/grep: 0 = hits, 1 = no hits, >1 = error (kept if partial output).
        if (r.timedOut || (r.exitCode > 1 && r.stdout.trim().isEmpty)) {
          return null;
        }
        paths.addAll(const LineSplitter().convert(r.stdout));
      }
      final sftp = await _sftpClient();
      final seen = <String>{};
      final out = <WorkspaceEntry>[];
      for (final raw in paths) {
        if (out.length >= maxResults) break;
        final path = raw.trim();
        if (path.isEmpty || path == directory || !seen.add(path)) continue;
        try {
          final attrs = await sftp.stat(path);
          out.add(_toEntry(path, _basename(path), attrs));
        } catch (_) {
          // Vanished between the remote listing and the stat — skip.
        }
      }
      return out;
    } catch (_) {
      return null;
    }
  }

  // Escapes glob metacharacters so [s] matches literally inside a `-iname`
  // pattern.
  static String _globEscape(String s) =>
      s.replaceAllMapped(RegExp(r'[\\*?\[\]]'), (m) => '\\${m[0]}');

  /// 远端是否有 ripgrep。每个连接只探测一次（结果缓存）；探测失败
  /// 视为不可用，退回 grep。
  Future<bool> _hasRemoteRg() {
    return _hasRgFuture ??= () async {
      try {
        final r = await exec(
          'command -v rg',
          timeout: const Duration(seconds: 10),
        );
        return !r.timedOut && r.exitCode == 0 && r.stdout.trim().isNotEmpty;
      } catch (_) {
        return false;
      }
    }();
  }

  Future<bool>? _hasRgFuture;

  // ===== command execution (SSH-3) =====

  @override
  Future<WorkspaceExecResult> exec(
    String command,
    {String? workingDirectory,
    Duration? timeout,
    Future<void>? cancelSignal,
    void Function(String chunk)? onOutput}) async {
    final client = await _sshClient();
    // Run under the requested cwd via `cd` (dartssh2 has no per-exec cwd); the
    // path is single-quoted so spaces / specials don't break out. The command
    // itself is the caller's responsibility (it's HITL-gated upstream).
    final full = (workingDirectory != null && workingDirectory.isNotEmpty)
        ? 'cd ${_shellQuote(workingDirectory)} && $command'
        : command;
    // Some SSH servers never send the exit-status channel request, leaving
    // dartssh2's `session.exitCode` null and every command looking like it
    // failed with -1. For non-streaming calls, append a sentinel that carries
    // the real `$?` on stdout; it is stripped below before returning. Streamed
    // ([onOutput]) calls keep the raw command so live output stays clean.
    final useSentinel = onOutput == null;
    final toRun = useSentinel
        ? '$full\nprintf "\\n$_exitMarker%d" "\$?"'
        : full;

    final SSHSession session;
    try {
      session = await client.execute(toRun);
    } catch (e) {
      throw SshBackendException('命令执行失败 · $e');
    }

    final out = BytesBuilder(copy: false);
    final err = BytesBuilder(copy: false);
    // stdout / stderr 各一个流式解码器（字节流互不相干，不能共用残余）。
    final outLive = _liveDecoder(onOutput);
    final errLive = _liveDecoder(onOutput);
    void collect(BytesBuilder sink, ByteConversionSink? live, List<int> chunk) {
      sink.add(chunk);
      live?.add(chunk);
    }

    // forEach（而非 listen+cancel）：session.done 在通道关闭时就完成，
    // 此刻流里可能还有已缓冲未派发的最后一块输出（短命令的全部 stdout
    // 就在这一块里）——cancel 会把它丢掉，必须等流自然结束再取字节。
    final outDone = session.stdout.forEach((c) => collect(out, outLive, c));
    final errDone = session.stderr.forEach((c) => collect(err, errLive, c));

    var timedOut = false;
    var canceled = false;
    var finished = false;
    // Kill the session the moment the caller signals cancellation (中断). The
    // SIGKILL ends the session, so the `await session.done` below unblocks and
    // we read whatever stdout/stderr was captured before the kill. Guarded by
    // [finished] so a signal that races a normal completion is a no-op.
    if (cancelSignal != null) {
      unawaited(cancelSignal.then((_) {
        if (finished) return;
        canceled = true;
        try {
          session.kill(SSHSignal.KILL);
        } catch (_) {}
      }));
    }
    try {
      if (timeout != null) {
        await session.done.timeout(timeout, onTimeout: () {
          timedOut = true;
          session.kill(SSHSignal.KILL);
        });
      } else {
        await session.done;
      }
    } finally {
      finished = true;
      // 被杀 / 异常关闭时流可能不结束，限时收尾避免永久挂起。
      await Future.wait([outDone, errDone])
          .timeout(const Duration(seconds: 2), onTimeout: () => const []);
      outLive?.close();
      errLive?.close();
    }

    var stdout = utf8.decode(out.takeBytes(), allowMalformed: true);
    var exitCode = session.exitCode ?? -1;
    if (useSentinel) {
      final match =
          RegExp('(?:^|\n)$_exitMarker(\\d+)\$').firstMatch(stdout);
      if (match != null) {
        exitCode = int.parse(match.group(1)!);
        stdout = stdout.substring(0, match.start);
      }
    }

    return WorkspaceExecResult(
      stdout: stdout,
      stderr: utf8.decode(err.takeBytes(), allowMalformed: true),
      exitCode: exitCode,
      timedOut: timedOut,
      canceled: canceled,
    );
  }

  /// Marker line carrying the remote command's `$?` — see [exec].
  static const _exitMarker = '__AETHERLINK_EXIT__';

  @override
  Future<WorkspaceProcessSession> startProcess(
    String command, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final client = await _sshClient();
    final env = environment ?? const <String, String>{};
    final envPrefix = env.isEmpty
        ? ''
        : 'env ${env.entries.map((e) => '${e.key}=${_shellQuote(e.value)}').join(' ')} ';
    final full = (workingDirectory != null && workingDirectory.isNotEmpty)
        ? 'cd ${_shellQuote(workingDirectory)} && $envPrefix$command'
        : '$envPrefix$command';
    final SSHSession session;
    try {
      // No PTY: stdin/stdout/stderr stay separate and unmangled (JSON-RPC
      // framing over stdio needs raw byte streams).
      session = await client.execute(full);
    } catch (e) {
      throw SshBackendException('启动进程失败 · $e');
    }
    return _SshProcessSession(session);
  }

  @override
  Future<WorkspaceShellSession> startShell({
    int columns = 80,
    int rows = 24,
    String? workingDirectory,
  }) async {
    final client = await _sshClient();
    final pty = SSHPtyConfig(width: columns, height: rows);
    SSHSession session;
    var envAccepted = true;
    try {
      // 远端默认 POSIX 编码时 ls 中文显示成 ?、git 转义成 \346…；
      // 像 OpenSSH 客户端 SendEnv 一样请求 UTF-8 字符集（只动 LC_CTYPE）。
      session = await client.shell(
        pty: pty,
        environment: const {'LC_CTYPE': 'C.UTF-8'},
      );
    } on SSHChannelRequestError {
      // dartssh2 的 env 请求要求回复：sshd 没配 AcceptEnv（Termux 的 sshd
      // 默认就没有）会拒绝，整条通道失败。去掉 env 重开，改在 shell 里 export。
      envAccepted = false;
      try {
        session = await client.shell(pty: pty);
      } catch (e) {
        throw SshBackendException('打开终端失败 · $e');
      }
    } catch (e) {
      throw SshBackendException('打开终端失败 · $e');
    }
    final setup = <String>[
      if (!envAccepted) 'export LC_CTYPE=C.UTF-8',
      if (workingDirectory != null && workingDirectory.isNotEmpty)
        'cd ${_shellQuote(workingDirectory)}',
    ];
    if (setup.isNotEmpty) {
      // 合成一行，在交出提示符前执行（cd 到工作区根目录）。
      session.write(Uint8List.fromList(utf8.encode('${setup.join(' && ')}\n')));
    }
    return _SshShellSession(session);
  }

  /// Ensures the transport is up (reusing the same lazy connect as SFTP) and
  /// returns the live [SSHClient] for opening exec / shell channels.
  Future<SSHClient> _sshClient() async {
    await _sftpClient();
    final client = _client;
    if (client == null) throw const SshBackendException('SSH 未连接');
    return client;
  }

  // POSIX single-quote escaping: wrap in '…' and replace embedded ' with '\''.
  static String _shellQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";

  // ===== external-change polling (SSH-4) =====

  // Per-child signature so the poller can tell created / deleted / modified
  // apart. Files carry size+mtime (so an in-place edit shows up); dirs carry
  // only their kind (a dir's own mtime is noisy and its child changes surface
  // when that child dir is itself watched).
  static String _signatureOf(WorkspaceEntry e) =>
      e.isDirectory ? 'd' : 'f:${e.size}:${e.mtime}';

  /// A name → signature snapshot of a directory's children (testable).
  static Map<String, String> snapshotOf(List<WorkspaceEntry> entries) => {
        for (final e in entries) e.name: _signatureOf(e),
      };

  /// Pure diff between a [previous] snapshot and the current [entries] of [dir],
  /// producing the change events the poller emits (exposed for unit tests):
  /// new children → created, gone children → deleted, files whose size/mtime
  /// moved → modified (directory mtime churn is intentionally ignored).
  static List<WorkspaceChangeEvent> diffDirectory(
    String dir,
    Map<String, String> previous,
    List<WorkspaceEntry> entries,
  ) {
    final events = <WorkspaceChangeEvent>[];
    final current = {for (final e in entries) e.name: e};
    for (final e in entries) {
      final old = previous[e.name];
      if (old == null) {
        events.add(WorkspaceChangeEvent(
          kind: WorkspaceChangeKind.created,
          path: e.path,
          parentPath: dir,
        ));
      } else if (old != _signatureOf(e) && !e.isDirectory) {
        events.add(WorkspaceChangeEvent(
          kind: WorkspaceChangeKind.modified,
          path: e.path,
          parentPath: dir,
        ));
      }
    }
    for (final name in previous.keys) {
      if (!current.containsKey(name)) {
        events.add(WorkspaceChangeEvent(
          kind: WorkspaceChangeKind.deleted,
          path: _join(dir, name),
          parentPath: dir,
        ));
      }
    }
    return events;
  }

  void _recordSnapshot(String dir, List<WorkspaceEntry> entries) {
    _watchSnapshots[dir] = snapshotOf(entries);
    _watchOrder
      ..remove(dir)
      ..add(dir);
    while (_watchOrder.length > _kMaxWatchedDirs) {
      _watchSnapshots.remove(_watchOrder.removeAt(0));
    }
  }

  // Starts the poll timer when someone is listening for changes; cheap no-op
  // once running.
  void _ensurePolling() {
    if (_pollTimer != null) return;
    if (_changes.isClosed || !_changes.hasListener) return;
    _pollTimer = Timer.periodic(_kPollInterval, (_) => _poll());
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _poll() async {
    // Pause when nobody's watching or the transport is down — never force a
    // reconnect from the poller (a dead host would get hammered otherwise).
    if (_polling) return;
    if (_changes.isClosed || !_changes.hasListener) {
      _stopPolling();
      return;
    }
    if (!_alive || _sftp == null || _watchSnapshots.isEmpty) return;
    _polling = true;
    try {
      for (final dir in List<String>.of(_watchSnapshots.keys)) {
        final previous = _watchSnapshots[dir];
        if (previous == null) continue;
        List<WorkspaceEntry> entries;
        try {
          entries = await _listEntries(dir);
        } catch (_) {
          // Dir vanished / unreadable: emit a delete for it and stop tracking.
          _watchSnapshots.remove(dir);
          _watchOrder.remove(dir);
          _emit(WorkspaceChangeKind.deleted, dir);
          continue;
        }
        for (final ev in diffDirectory(dir, previous, entries)) {
          _emit(ev.kind, ev.path, fromPath: ev.fromPath, parentPath: ev.parentPath);
        }
        _watchSnapshots[dir] = snapshotOf(entries);
      }
    } finally {
      _polling = false;
    }
  }

  /// Tears down the transport and the change bus (provider teardown). Safe to
  /// call when never connected.
  Future<void> dispose() async {
    _stopPolling();
    _watchSnapshots.clear();
    _watchOrder.clear();
    _sftp?.close();
    _sftp = null;
    _client?.close();
    _client = null;
    _alive = false;
    await _changes.close();
  }

  /// One-shot connection test for the connection form: dials the host, runs
  /// auth, optionally stats [rootToStat], and reports the observed host-key
  /// fingerprint (for TOFU). Never throws — failures come back as
  /// [SshProbeResult.ok] = false with a message.
  static Future<SshProbeResult> probe(
    SshConnectParams params, {
    String? rootToStat,
  }) async {
    String? captured;
    SSHClient? client;
    SftpClient? sftp;
    try {
      final identities = _loadIdentities(params);
      final socket = await SSHSocket.connect(
        params.host,
        params.port,
        timeout: _kConnectTimeout,
      );
      client = SSHClient(
        socket,
        username: params.username,
        identities: identities,
        onPasswordRequest: params.authType == SshAuthType.password
            ? () => params.password
            : null,
        onVerifyHostKey: (type, fingerprint) {
          captured = _fingerprintString(fingerprint);
          final expected = params.expectedFingerprint;
          if (expected == null || expected.isEmpty) return true;
          return captured == expected;
        },
      );
      await client.authenticated;
      sftp = await client.sftp();
      if (rootToStat != null && rootToStat.isNotEmpty) {
        await sftp.stat(rootToStat);
      }
      return SshProbeResult(ok: true, fingerprint: captured);
    } on SshBackendException catch (e) {
      return SshProbeResult(ok: false, fingerprint: captured, error: e.message);
    } catch (e) {
      return SshProbeResult(
        ok: false,
        fingerprint: captured,
        error: e.toString(),
      );
    } finally {
      sftp?.close();
      client?.close();
    }
  }
}

/// [WorkspaceProcessSession] 适配：包一层无 PTY 的 SSH exec 通道。
class _SshProcessSession implements WorkspaceProcessSession {
  _SshProcessSession(this._session);

  final SSHSession _session;

  @override
  Stream<List<int>> get stdout => _session.stdout;

  @override
  Stream<List<int>> get stderr => _session.stderr;

  @override
  void write(List<int> data) => _session.write(Uint8List.fromList(data));

  @override
  Future<void> get done => _session.done;

  @override
  int? get exitCode => _session.exitCode;

  @override
  Future<void> close() async {
    try {
      _session.kill(SSHSignal.KILL);
    } catch (_) {}
    _session.close();
  }
}

/// Backend-neutral wrapper over a dartssh2 [SSHSession] opened as a PTY shell
/// (设计文档 §8.2). Merges stdout + stderr into one broadcast byte stream and
/// maps write / resize / close onto the session. Keeps dartssh2 out of the UI.
class _SshShellSession implements WorkspaceShellSession {
  _SshShellSession(this._session) {
    _outSub = _session.stdout.listen(_out.add, onError: (_) {});
    _errSub = _session.stderr.listen(_out.add, onError: (_) {});
    // Close the output stream once the remote shell exits.
    _session.done.whenComplete(() {
      if (!_out.isClosed) _out.close();
    });
  }

  final SSHSession _session;
  final StreamController<List<int>> _out =
      StreamController<List<int>>.broadcast();
  StreamSubscription<Uint8List>? _outSub;
  StreamSubscription<Uint8List>? _errSub;

  @override
  Stream<List<int>> get output => _out.stream;

  @override
  void write(List<int> data) => _session.write(Uint8List.fromList(data));

  @override
  void resize(int columns, int rows) =>
      _session.resizeTerminal(columns, rows);

  @override
  Future<void> get done => _session.done;

  @override
  int? get exitCode => _session.exitCode;

  @override
  Future<void> close() async {
    await _outSub?.cancel();
    await _errSub?.cancel();
    _session.close();
    if (!_out.isClosed) await _out.close();
  }
}
