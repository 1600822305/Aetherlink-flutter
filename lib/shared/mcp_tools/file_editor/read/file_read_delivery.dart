import 'package:aetherlink_flutter/shared/mcp_tools/file_editor/file_editor_read_state.dart';

typedef FileReadReceipt = ({String key, FileReadRecord record});

/// 智能体以最终回放内容为准。仅保留本次运行中仍可见的读取，
/// 截断、压缩、取消或被 hook 改写的结果不能作为整文件覆盖的依据。
class FileReadDelivery {
  FileReadDelivery(this.store, this.session);
  final FileReadStateStore store;
  final String session;
  final _pending = <String, List<FileReadReceipt>>{};
  final _results = <String, List<FileReadReceipt>>{};
  final _published = <String, FileReadRecord>{};

  void stage(String detail, List<FileReadReceipt> receipts) {
    if (receipts.isNotEmpty) _pending[detail] = receipts;
  }

  void synchronize(Iterable<String> visible) {
    if (_results.isEmpty && _pending.isEmpty) return;
    final changed = <String>{};
    for (final entry in _published.entries) {
      if (identical(store.lookup(session, entry.key), entry.value)) {
        store.forget(session, entry.key);
      } else {
        changed.add(entry.key);
      }
    }
    if (changed.isNotEmpty) {
      for (final receipts in _results.values) {
        receipts.removeWhere((r) => changed.contains(r.key));
      }
      _results.removeWhere((_, receipts) => receipts.isEmpty);
    }
    _published.clear();
    _results.addAll(_pending);
    _pending.clear();
    final retained = <String, List<FileReadReceipt>>{};
    for (final detail in visible) {
      String? match = _results.containsKey(detail) ? detail : null;
      if (match == null && detail.contains('hook')) {
        for (final candidate in _results.keys) {
          if (detail.startsWith('$candidate\n\n[hook additionalContext]') ||
              detail.startsWith('$candidate\n\n[postToolUse hook 反馈]')) {
            match = candidate;
            break;
          }
        }
      }
      if (match == null || retained.containsKey(match)) continue;
      final receipts = _results[match]!;
      for (final receipt in receipts) {
        final key = receipt.key;
        final record = receipt.record.merge(_published[key]);
        _published[key] = record;
        (retained[match] ??= []).add(receipt);
      }
    }
    _results
      ..clear()
      ..addAll(retained);
    _published.forEach((key, value) => store.record(session, key, value));
  }
}
