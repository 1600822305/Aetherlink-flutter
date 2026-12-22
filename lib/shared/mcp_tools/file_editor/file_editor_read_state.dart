import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_io_queue.dart';

/// What a session knows about a file from its last `read_file`.
class FileReadRecord {
  const FileReadRecord({
    required this.mtime,
    required this.size,
    this.startLine,
    this.endLine,
    this.withLineNumbers = true,
    this.dedupEligible = true,
    this.contentHash,
    this.totalLines,
    this.coverage = const [],
    this.rangeHash,
    this.guardEndLine,
  });

  final int mtime;
  final int size;

  /// 实际交付的行范围。整文件写入后仅保存新版本，供后续 edit 校验。
  final int? startLine;
  final int? endLine;
  final bool withLineNumbers;

  final String? contentHash;
  final int? totalLines;
  final List<({int start, int end})> coverage;
  final String? rangeHash;
  final int? guardEndLine;

  bool get isPartialView {
    if (totalLines == null) return startLine != null || endLine != null;
    if (contentHash == null) return true;
    if (totalLines == 0) return false;
    return coverage.length != 1 ||
        coverage.single.start != 1 ||
        coverage.single.end != totalLines;
  }

  // 只有完整内容摘要相同，才可以把不同批次、不同顺序的行范围合并。
  FileReadRecord merge(FileReadRecord? previous) {
    if (previous == null ||
        contentHash == null ||
        contentHash != previous.contentHash ||
        totalLines == null ||
        totalLines != previous.totalLines ||
        previous.coverage.isEmpty) {
      return this;
    }
    final sorted = [...previous.coverage, ...coverage]
      ..sort((a, b) => a.start.compareTo(b.start));
    final merged = <({int start, int end})>[];
    for (final part in sorted) {
      if (merged.isEmpty || merged.last.end + 1 < part.start) {
        merged.add(part);
      } else if (part.end > merged.last.end) {
        merged.last = (start: merged.last.start, end: part.end);
      }
    }
    return FileReadRecord(
      mtime: mtime,
      size: size,
      startLine: startLine,
      endLine: endLine,
      withLineNumbers: withLineNumbers,
      contentHash: contentHash,
      totalLines: totalLines,
      coverage: merged,
      dedupEligible: dedupEligible,
      rangeHash: rangeHash,
    );
  }

  /// False after this session itself wrote the file: the mtime is fresh (so
  /// the staleness guard stays quiet) but the previously-returned content is
  /// no longer what's on disk, so a re-read must return the real content.
  final bool dedupEligible;
}

/// Whether a `read_file` call may be answered with a「文件未变化」stub instead
/// of the full content: the exact same request was already served to this
/// session and the file hasn't changed since.
bool isDuplicateRead(
  FileReadRecord? record, {
  required int mtime,
  required int size,
  int? startLine,
  int? endLine,
  bool withLineNumbers = true,
}) =>
    record != null &&
    record.dedupEligible &&
    mtime != 0 &&
    record.mtime == mtime &&
    record.size == size &&
    record.startLine == startLine &&
    record.endLine == endLine &&
    record.withLineNumbers == withLineNumbers;

/// Whether a mutation must be refused because the file changed after this
/// session last read it (an external edit — user, formatter, another agent).
/// Files never read this session are not blocked here — the read-first
/// guard in the write handlers covers that case with a clearer error.
bool isStaleForEdit(
  FileReadRecord? record, {
  required int mtime,
  String? currentContentHash,
  int? currentSize,
}) {
  if (record == null) return false;
  if (record.contentHash != null && currentContentHash != null) {
    return record.contentHash != currentContentHash;
  }
  return (currentSize != null && currentSize != record.size) ||
      (record.mtime != 0 && mtime != 0 && record.mtime != mtime);
}

/// In-memory, app-lifetime store of [FileReadRecord]s, LRU-capped per session
/// and across sessions so long-running apps can't grow it unboundedly.
class FileReadStateStore {
  final reads = FileIoQueue(4);
  // 同一后端的改名、删除目录与子文件编辑可能重叠，按后端串行，
  // 避免远端阻塞其他主机或本地文件。
  final _mutations = Expando<FileIoQueue>();
  FileIoQueue mutationsFor(Object backend) =>
      _mutations[backend] ??= FileIoQueue(1);

  // 不同 SSH 主机可能使用同一个绝对路径，不能共用读取凭证。
  final _backendIds = Expando<int>();
  int _nextBackendId = 0;
  String keyFor(Object backend, String path) =>
      '${_backendIds[backend] ??= _nextBackendId++}:$path';

  void forget(String session, String key) => _sessions[session]?.remove(key);

  void invalidate(String key) {
    for (final files in _sessions.values) {
      files.removeWhere((path, _) => path == key || path.startsWith('$key/'));
    }
  }

  static const int kMaxPathsPerSession = 500;
  static const int kMaxSessions = 64;

  // Insertion order doubles as LRU order (re-insert on touch).
  final Map<String, Map<String, FileReadRecord>> _sessions = {};

  FileReadRecord? lookup(String session, String path) =>
      _sessions[session]?[path];

  void record(String session, String path, FileReadRecord record) {
    final files = _sessions.remove(session) ?? <String, FileReadRecord>{};
    _sessions[session] = files;
    if (_sessions.length > kMaxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
    files.remove(path);
    files[path] = record;
    if (files.length > kMaxPathsPerSession) {
      files.remove(files.keys.first);
    }
  }

  /// Updates a file's metadata after this session itself wrote it: keeps the
  /// staleness guard in sync with the new mtime while disqualifying the old
  /// content from read-dedup. Records even when the session never read the
  /// file — a file this session created/wrote counts as "known", so the
  /// read-first guard won't force a redundant re-read before the next edit.
  /// [contentHash]（刚写入内容的 sha256）供陈旧检测的内容比对兜底。
  void refreshAfterWrite(
    String session,
    String path, {
    required int mtime,
    required int size,
    String? contentHash,
  }) {
    final existing = lookup(session, path);
    invalidate(path);
    record(
      session,
      path,
      FileReadRecord(
        mtime: mtime,
        size: size,
        startLine: existing?.isPartialView == true
            ? existing!.startLine ?? 1
            : null,
        endLine: existing?.isPartialView == true ? existing!.endLine : null,
        withLineNumbers: existing?.withLineNumbers ?? true,
        dedupEligible: false,
        contentHash: contentHash ?? existing?.contentHash,
      ),
    );
  }
}

/// App-lifetime singleton store (state must survive provider rebuilds within
/// a chat turn, so this is intentionally not auto-disposed).
final fileReadStateProvider = Provider<FileReadStateStore>(
  (_) => FileReadStateStore(),
);
