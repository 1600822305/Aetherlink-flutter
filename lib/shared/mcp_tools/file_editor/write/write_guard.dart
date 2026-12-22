part of '../file_editor_write_handlers.dart';

const _kStaleFile = FileEditorError('文件已变化，本次未写入。请用 read_file 重新读取后再修改。');

Future<String> _readForChange(
  Ref ref,
  WorkspaceBackend backend,
  String session,
  String path, {
  bool requireFullRead = false,
  bool requireVisibleRead = false,
}) async {
  final store = ref.read(fileReadStateProvider);
  final key = store.keyFor(backend, path);
  final record = store.lookup(session, key);
  if (record == null || (requireVisibleRead && record.totalLines == null)) {
    throw const FileEditorError('当前上下文没有有效的读取记录，请先用 read_file 读取目标文件。');
  }
  if (requireFullRead && record.isPartialView) {
    throw const FileEditorError('当前上下文只包含部分文件内容。请改用 edit，或分段读完同一版本后再覆盖。');
  }
  final current = await backend.readFile(path);
  if (record.contentHash != null) {
    if (text_ops.fileHash(current) != record.contentHash) throw _kStaleFile;
  } else {
    final info = await backend.getFileInfo(path);
    if (isStaleForEdit(record, mtime: info.mtime, currentSize: info.size) ||
        record.rangeHash == null ||
        record.guardEndLine == null ||
        text_ops.rangeHash(current, record.startLine!, record.guardEndLine!) !=
            record.rangeHash) {
      throw _kStaleFile;
    }
  }
  return current;
}

Future<void> _commitChange(
  Ref ref,
  WorkspaceBackend backend,
  String session,
  String path,
  String original,
  String updated, {
  required String source,
}) async {
  if (original == updated) return;
  await recordFileHistory(
    ref.read(workspaceFileHistoryProvider.future),
    path,
    original,
    source: source,
  );
  // 历史记录也需要异步 IO，最后一次检查必须放在它之后。
  if (await backend.readFile(path) != original) throw _kStaleFile;
  await backend.writeFile(path, updated);
  await _refreshReadState(ref, backend, session, path, updated);
}

Future<void> _refreshReadState(
  Ref ref,
  WorkspaceBackend backend,
  String session,
  String path,
  String writtenContent,
) async {
  final store = ref.read(fileReadStateProvider);
  final key = store.keyFor(backend, path);
  WorkspaceEntry? info;
  try {
    info = await backend.getFileInfo(path);
  } catch (_) {
    // 即使后端无法 stat，下一次写入也能根据内容摘要检测变化。
  }
  store.refreshAfterWrite(
    session,
    key,
    mtime: info?.mtime ?? 0,
    size: info?.size ?? 0,
    contentHash: text_ops.fileHash(writtenContent),
  );
}
