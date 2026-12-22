part of '../file_editor_support.dart';

int compareEntryTime(Map<String, Object?> a, Map<String, Object?> b) {
  final diff = (b['mtime'] as int).compareTo(a['mtime'] as int);
  return diff == 0
      ? (a['path'] as String).compareTo(b['path'] as String)
      : diff;
}

/// Hard cap on entries returned by [listRecursive], so a deep/huge workspace
/// tree can't produce a giant payload that bloats the model context or stalls
/// the UI. When hit, the walk stops early and the caller reports it truncated.
const int kMaxRecursiveEntries = 2000;

/// Directories skipped during recursive listing: dependency/build/cache
/// trees that are huge and almost never what the model wants. The entry
/// itself is still listed (so the model knows it exists) but its contents
/// are not walked; list it explicitly by path to inspect inside.
const Set<String> kListIgnoredDirs = kWorkspaceSkippedDirs;

/// Result of [listRecursive]: the flattened entries plus whether the
/// [kMaxRecursiveEntries] cap cut the walk short.
class RecursiveListing {
  const RecursiveListing(this.entries, {required this.truncated});
  final List<Map<String, Object?>> entries;
  final bool truncated;
}

/// Recursively lists [path] up to [maxDepth] levels deep, flattening into a
/// list of entry JSON maps (directories first within each level). [maxDepth]
/// of 1 means the immediate children only. Stops once [kMaxRecursiveEntries]
/// entries are collected (`truncated == true`).
///
/// [fileNamePattern] 非空时只收集文件名匹配的文件条目（目录仍照常
/// 下探但不进结果）；[sortByMtime] 时最终结果按 mtime 降序。
Future<RecursiveListing> listRecursive(
  WorkspaceBackend backend,
  String path,
  int maxDepth, {
  RegExp? fileNamePattern,
  bool sortByMtime = false,
  Set<String> ignoreDirs = const {},
}) async {
  final native = await backend.listDirRecursive(
    path,
    maxDepth: maxDepth,
    skipDirs: {...kListIgnoredDirs, ...ignoreDirs},
    maxEntries: kMaxRecursiveEntries,
  );
  if (native != null) {
    final out = <Map<String, Object?>>[
      for (final e in native.entries)
        if ((!e.isDirectory || !ignoreDirs.contains(e.name)) &&
            (fileNamePattern == null ||
                (!e.isDirectory && fileNamePattern.hasMatch(e.name))))
          entryJson(e),
    ];
    if (sortByMtime) {
      out.sort(compareEntryTime);
    }
    return RecursiveListing(out, truncated: native.truncated);
  }
  final out = <Map<String, Object?>>[];
  var truncated = false;
  Future<void> walk(String dir, int depth) async {
    if (truncated) return;
    final entries = (await backend.listDir(dir)).toList();
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
      return a.name.compareTo(b.name);
    });
    for (final e in entries) {
      if (e.isDirectory && ignoreDirs.contains(e.name)) continue;
      if (out.length >= kMaxRecursiveEntries) {
        truncated = true;
        return;
      }
      final include = fileNamePattern == null
          ? true
          : !e.isDirectory && fileNamePattern.hasMatch(e.name);
      if (include) out.add(entryJson(e));
      if (e.isDirectory &&
          depth < maxDepth &&
          !kListIgnoredDirs.contains(e.name)) {
        await walk(e.path, depth + 1);
      }
    }
  }

  await walk(path, 1);
  if (sortByMtime) {
    out.sort(compareEntryTime);
  }
  return RecursiveListing(out, truncated: truncated);
}
