part of '../file_editor_write_handlers.dart';

Future<McpToolResult> applyFilePatch(
  Ref ref,
  Map<String, Object?> args,
  ResolvedWorkspace workspace, {
  required String session,
  bool Function()? isCanceled,
}) async {
  try {
    final patch = FilePatch.parse(args);
    final result = await PatchTransaction(
      workspace.backend,
      workspace.workspace.root,
      ref.read(fileReadStateProvider),
      session,
      isCanceled: isCanceled,
      saveHistory: (path, old) => recordFileHistory(
        ref.read(workspaceFileHistoryProvider.future),
        path,
        old,
        source: '智能体补丁',
      ),
    ).run(patch);
    return McpToolResult(jsonEncode({'success': true, 'data': result}));
  } on FormatException catch (e) {
    throw FileEditorError(e.message);
  }
}

/// 先解析、校验整批并保存前像，再执行。各后端没有共同事务协议，
/// 失败时倒序撤销，遇到外部新版本则停止覆盖该文件并报告其路径。
class PatchTransaction {
  PatchTransaction(
    WorkspaceBackend backend,
    String root,
    this.store,
    this.session, {
    this.saveHistory,
    bool Function()? isCanceled,
  }) : _fs = _PatchWorkspace(backend, root, isCanceled);
  final _PatchWorkspace _fs;
  final FileReadStateStore store;
  final String session;
  final Future<void> Function(String path, String old)? saveHistory;
  WorkspaceBackend get _backend => _fs.backend;
  String _key(String path) => store.keyFor(_backend, path);

  Future<_PatchChange> _prepare(PatchFile file) async {
    final entry = await _fs.lookup(file.path);
    if (file.action == PatchAction.add) {
      if (entry != null) throw FileEditorError('新建目标已存在：${file.path}');
      return _PatchChange(file, null, null, applyPatchHunks(file, ''));
    }
    if (entry == null) throw FileEditorError('找不到源文件：${file.path}');
    if (file.destination != null &&
        await _fs.lookup(file.destination!) != null) {
      throw FileEditorError('移动目标已存在：${file.destination}');
    }
    final record = store.lookup(session, _key(entry.path));
    if (record == null ||
        record.contentHash == null ||
        (file.action == PatchAction.delete &&
            (record.isPartialView || record.totalLines == null))) {
      throw FileEditorError('请先 read_file 读取 ${file.path}，删除前必须完整读取。');
    }
    final before = await _fs.read(entry);
    final hasBom = before.startsWith('\ufeff');
    final original = hasBom ? before.substring(1) : before;
    if (record.contentHash != text_ops.fileHash(original) &&
        (!hasBom || record.contentHash != text_ops.fileHash(before))) {
      throw FileEditorError('${file.path} 已变化，请重读后再提交补丁。');
    }
    if (file.action == PatchAction.delete) {
      return _PatchChange(file, entry, before, null);
    }
    final edited = applyPatchHunks(file, original);
    if (edited == original && file.destination == null) {
      throw FileEditorError('${file.path} 没有实际修改。');
    }
    return _PatchChange(file, entry, before, hasBom ? '\ufeff$edited' : edited);
  }

  Future<Map<String, Object?>> run(FilePatch patch) async {
    final changes = <_PatchChange>[];
    var bytes = 0;
    for (final file in patch.files) {
      _fs.checkCancel();
      final change = await _prepare(file);
      final output = utf8.encode(change.after ?? '');
      if (output.length > kFileHistoryMaxBytes || output.contains(0)) {
        throw FileEditorError('${change.target} 超过单文件 1 MiB 或包含二进制内容。');
      }
      bytes += utf8.encode(change.before ?? '').length + output.length;
      if (bytes > 8 * 1024 * 1024) {
        throw const FileEditorError('补丁前后内容合计超过 8 MiB，请分批提交。');
      }
      changes.add(change);
    }
    _fs.checkCancel();
    if (!patch.dryRun) await _commit(changes);
    final added = changes.fold<int>(0, (n, c) => n + c.added);
    final removed = changes.fold<int>(0, (n, c) => n + c.removed);
    return {
      'message':
          '${patch.dryRun ? '预演通过，未写入' : '已应用补丁'} · ${changes.length} 个文件 +$added −$removed',
      'dryRun': patch.dryRun,
      'linesAdded': added,
      'linesRemoved': removed,
      'files': [for (final change in changes) change.toJson()],
    };
  }

  Future<void> _commit(List<_PatchChange> changes) async {
    final undo = <_Undo>[];
    final written = <String, String>{};
    final touched = <String>{};
    for (final c in changes) {
      if (c.entry != null) {
        _fs.checkCancel();
        await saveHistory?.call(c.entry!.path, c.before!);
        touched.add(c.entry!.path);
      }
    }
    try {
      for (final c in changes) {
        _fs.checkCancel();
        final path = c.file.path;
        final old = c.before;
        final updated = c.after;
        if (old == null) {
          final parent = await _fs.parentOf(path, undo: undo);
          _fs.checkCancel();
          final created = await _fs.create(path, updated!, parent!, undo: undo);
          touched.add(created);
        } else {
          var entry = await _fs.verify(path, old);
          _fs.checkCancel();
          if (updated == null) {
            final parent = await _fs.parentOf(path);
            undo.add(
              _Undo(path, () async {
                final current = await _fs.lookup(path);
                if (current == null) {
                  await _fs.create(path, old, parent!);
                }
                await _fs.verify(path, old);
              }),
            );
            _fs.checkCancel();
            await _backend.delete(entry.path);
            if (await _fs.lookup(path) != null) {
              throw FileEditorError('删除未生效：$path');
            }
            continue;
          }
          if (c.file.destination != null) {
            final parent = await _fs.parentOf(c.target, undo: undo);
            final sourceParent = await _fs.parentOf(path);
            entry = await _fs.verify(path, old);
            _fs.checkCancel();
            undo.add(
              _Undo(c.target, () async {
                final dest = await _fs.lookup(c.target);
                final src = await _fs.lookup(path);
                if (dest != null) {
                  await _fs.verify(c.target, old);
                  if (src == null) {
                    await moveWorkspaceEntry(
                      _backend,
                      dest,
                      sourceParent!,
                      newName: posixBasename(path),
                    );
                  } else {
                    // 移动抛错时目标可能由其他进程抢先创建。
                    throw FileEditorError('源和目标同时存在，保留两者：$path、${c.target}');
                  }
                }
                await _fs.verify(path, old);
              }),
            );
            await moveWorkspaceEntry(
              _backend,
              entry,
              parent!,
              newName: posixBasename(c.target),
            );
            entry = await _fs.verify(c.target, old);
            if (await _fs.lookup(path) != null) {
              throw FileEditorError('移动后源文件仍存在：$path');
            }
            touched.add(entry.path);
          }
          if (old != updated) {
            _fs.checkCancel();
            final handle = entry.path;
            undo.add(
              _Undo(c.target, () async {
                final current = await _fs.lookup(c.target);
                if (current == null) {
                  throw FileEditorError('文件已不存在：${c.target}');
                }
                final actual = await _fs.read(current);
                if (actual == old) return;
                if (actual != updated) {
                  throw FileEditorError('内容与补丁不一致，保留现场：${c.target}');
                }
                await _backend.writeFile(current.path, old);
                await _fs.verify(c.target, old);
              }),
            );
            await _backend.writeFile(handle, updated);
          }
        }
        final verified = await _fs.verify(c.target, updated);
        written[verified.path] = updated;
      }
      _fs.checkCancel();
    } catch (error) {
      final failures = <String>[];
      for (final step in undo.reversed) {
        try {
          await step.restore();
        } catch (e) {
          final reason = e is FileEditorError ? e.message : e.toString();
          failures.add('${step.path} ($reason)');
        }
      }
      final message = error is FileEditorError
          ? error.message
          : error.toString();
      final recovery = failures.isEmpty
          ? (undo.isEmpty ? '没有已执行的文件修改。' : '已撤销本次已执行的修改。')
          : '未能恢复：${failures.join('、')}。请检查文件历史或检查点。';
      throw FileEditorError('补丁失败：$message。$recovery');
    } finally {
      for (final path in touched) {
        store.invalidate(_key(path));
      }
    }
    for (final entry in written.entries) {
      store.refreshAfterWrite(
        session,
        _key(entry.key),
        mtime: 0,
        size: utf8.encode(entry.value).length,
        contentHash: text_ops.fileHash(entry.value),
      );
    }
  }
}
