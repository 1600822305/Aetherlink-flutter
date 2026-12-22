part of 'file_editor_support.dart';

/// A resolved workspace plus its backend, ready for a read handler to use.
class ResolvedWorkspace {
  const ResolvedWorkspace(this.workspace, this.backend);

  final Workspace workspace;
  final WorkspaceBackend backend;
}

/// All workspaces the user has opened (最近打开 list, newest first).
Future<List<Workspace>> loadWorkspaces(Ref ref) =>
    ref.read(workspaceStoreProvider.future);

/// Resolves the `workspace` argument — accepts a 1-based index (e.g. "1"), a
/// workspace ID, or a workspace name — to a [ResolvedWorkspace]. Throws
/// [FileEditorError] when the list is empty or nothing matches.
Future<ResolvedWorkspace> resolveWorkspace(
  Ref ref,
  Map<String, Object?> args,
) async {
  final workspaces = await loadWorkspaces(ref);
  if (workspaces.isEmpty) {
    throw const FileEditorError('当前没有任何工作区，请先在工作区页面「打开文件夹」后再试。');
  }
  final raw = requireString(args, 'workspace').trim();

  final index = int.tryParse(raw);
  if (index != null && index >= 1 && index <= workspaces.length) {
    return _resolve(ref, workspaces[index - 1]);
  }
  for (final w in workspaces) {
    if (w.id == raw) return _resolve(ref, w);
  }
  for (final w in workspaces) {
    if (w.name == raw) return _resolve(ref, w);
  }
  throw FileEditorError('找不到工作区: "$raw"。可用编号/ID/名称见系统提示的 [工作区上下文]。');
}

ResolvedWorkspace _resolve(Ref ref, Workspace workspace) =>
    ResolvedWorkspace(workspace, ref.read(workspaceBackendProvider(workspace)));

/// Resolves the backend for a workspace by its [id]. Throws when not found.
Future<WorkspaceBackend> resolveWorkspaceById(Ref ref, String id) async {
  final workspaces = await loadWorkspaces(ref);
  for (final w in workspaces) {
    if (w.id == id) return ref.read(workspaceBackendProvider(w));
  }
  throw FileEditorError('找不到工作区: $id');
}

/// 路径是否已是“绝对”定位：POSIX 绝对路径，或带 scheme 的不透明 URI
/// （如 SAF 的 `content://`）。相对路径（`README.md`、`lib/main.dart`）
/// 需要经 [resolvePathArg] 锚定到工作区 root 再交给后端。
bool isAbsoluteOrOpaque(String path) =>
    path.startsWith('/') || path.contains('://');

/// 是否是 `~` / `~/...` 形式的 home 相对路径。
bool isTildePath(String path) => path == '~' || path.startsWith('~/');

/// 把 `~` / `~/...` 按 [home] 展开为绝对 posix 路径。
String expandTildeWithHome(String home, String path) =>
    path == '~' ? home : joinPosixPath(home, path.substring(2));

/// 解析 `~` 路径：取 `workspace` 参数指定（缺省最近打开）工作区后端的
/// home 目录展开。后端无 home 概念（SAF）时报可行动错误。
Future<({WorkspaceBackend backend, String path})> resolveTildePath(
  Ref ref,
  Map<String, Object?> args,
  String path,
) async {
  final resolved = await workspaceForArgs(ref, args);
  final home = await resolved.backend.homePath();
  if (home == null) {
    throw const FileEditorError(
      '当前工作区后端无法解析 ~（home 目录）。'
      '请改用相对路径（按工作区根解析）或绝对路径。',
    );
  }
  return (backend: resolved.backend, path: expandTildeWithHome(home, path));
}

/// `workspace` 参数指定的工作区，缺省取最近打开的一个。
Future<ResolvedWorkspace> workspaceForArgs(
  Ref ref,
  Map<String, Object?> args,
) async {
  if (optionalString(args, 'workspace') != null) {
    return resolveWorkspace(ref, args);
  }
  final workspaces = await loadWorkspaces(ref);
  if (workspaces.isEmpty) {
    throw const FileEditorError('当前没有任何工作区，请先在工作区页面「打开文件夹」后再试。');
  }
  return _resolve(ref, workspaces.first);
}

/// 把相对 [subPath] 逐段规整（去 `.`、消 `..`）后拼到 POSIX [root] 下。
/// `..` 超出 root 时保留越界语义（返回 root 之外的祖先路径），
/// 是否放行交给审批层决定，这里不做拒绝。
String joinPosixPath(String root, String subPath) {
  final base = root.endsWith('/') && root.length > 1
      ? root.substring(0, root.length - 1)
      : root;
  final stack = base == '/' ? [''] : base.split('/');
  for (final seg in subPath.split('/')) {
    final s = seg.trim();
    if (s.isEmpty || s == '.') continue;
    if (s == '..') {
      if (stack.length > 1) stack.removeLast();
      continue;
    }
    stack.add(s);
  }
  final joined = stack.join('/');
  return joined.isEmpty ? '/' : joined;
}

/// 在查询文件元数据之前决定写操作锁的作用域，新建文件此时可能还没有句柄。
Future<WorkspaceBackend> mutationBackend(
  Ref ref,
  String toolName,
  Map<String, Object?> args,
) async {
  final raw = switch (toolName) {
    'create_directory' => requireString(args, 'parent_path'),
    'move' =>
      optionalString(args, 'path') ?? requireString(args, 'source_path'),
    'write' =>
      optionalString(args, 'path') ?? requireString(args, 'parent_path'),
    _ => requireString(args, 'path'),
  };
  if (isAbsoluteOrOpaque(raw)) return backendForPath(ref, raw, args: args);
  return (await workspaceForArgs(ref, args)).backend;
}

/// 统一路径解析入口（所有 file-editor 工具共用）：
/// - `~` / `~/...`：按工作区后端的 home 目录展开；
/// - 绝对路径 / 不透明 URI：原样使用，按最长前缀匹配选后端；
/// - 相对路径：锚定到 `workspace` 参数指定的工作区（智能体绑定任务会
///   自动注入；缺省时取最近打开的工作区）的 root —— POSIX root 直接
///   拼接，SAF 的 `content://` root 逐级列目录导航（目标必须已存在）。
/// 越界路径不在这里拒绝，放行与否由审批层决定。
Future<({WorkspaceBackend backend, String path})> resolvePathArg(
  Ref ref,
  Map<String, Object?> args,
  String path,
) async {
  if (isTildePath(path)) return resolveTildePath(ref, args, path);
  if (isAbsoluteOrOpaque(path)) {
    return (backend: await backendForPath(ref, path, args: args), path: path);
  }
  final resolved = await workspaceForArgs(ref, args);
  final root = resolved.workspace.root;
  if (!root.contains('://')) {
    return (backend: resolved.backend, path: joinPosixPath(root, path));
  }
  final target = await navigateSubPath(resolved.backend, root, path);
  return (backend: resolved.backend, path: target);
}

/// Whether opaque [path] sits inside (or is) the workspace rooted at [root].
///
/// Uses a boundary-aware prefix test (`root` itself, or `root/…`) so a sibling
/// like `…/Download` can't be mistaken for a child of `…/Down`. Works for SAF
/// `content://` URIs (a child URI is `<root>/document/…`) and posix roots alike.
bool pathUnderRoot(String path, String root) =>
    path == root || path.startsWith(root.endsWith('/') ? root : '$root/');

/// auto 模式免审判定：file-editor 写调用携带的所有路径参数是否都落在
/// 工作区 [root] 内。未携带任何路径参数时按越界处理（保守兜底）。
bool fileEditorPathsWithinRoot(
  Map<String, Object?> args, {
  required String root,
}) {
  const pathKeys = ['path', 'parent_path', 'source_path', 'destination_path'];
  var sawPath = false;
  for (final key in pathKeys) {
    final value = args[key];
    if (value is! String || value.trim().isEmpty) continue;
    sawPath = true;
    // `~` 路径展开后通常在工作区外，保守按越界处理。
    if (isTildePath(value) || value.split('/').any((s) => s.trim() == '..')) {
      return false;
    }
    if (!isAbsoluteOrOpaque(value)) continue;
    if (!pathUnderRoot(value, root)) return false;
  }
  return sawPath;
}

/// Resolves the backend for an opaque [path] by matching it to the workspace
/// whose `root` contains [path] (longest match wins). When no root contains
/// [path], a workspace with the same path style (posix vs 不透明 URI) is
/// chosen — an exec-capable posix backend can address arbitrary posix paths
/// (越不越界交给审批层决定). With no style-compatible workspace at all the
/// call fails with an actionable error instead of blindly picking a backend
/// that can't interpret the path. Shared by the read and write handlers so
/// path→backend routing stays in one place.
Future<WorkspaceBackend> backendForPath(
  Ref ref,
  String path, {
  Map<String, Object?> args = const {},
}) async {
  // 两个 SSH 工作区可以有相同的绝对路径，优先使用话题指定的工作区。
  if (optionalString(args, 'workspace') != null) {
    final bound = await resolveWorkspace(ref, args);
    if (pathUnderRoot(path, bound.workspace.root)) return bound.backend;
  }
  final workspaces = await loadWorkspaces(ref);
  if (workspaces.isEmpty) {
    throw const FileEditorError('当前没有任何工作区，请先在工作区页面「打开文件夹」后再试。');
  }
  Workspace? best;
  for (final w in workspaces) {
    if (pathUnderRoot(path, w.root)) {
      if (best == null || w.root.length > best.root.length) best = w;
    }
  }
  if (best == null) {
    final wantsOpaque = path.contains('://');
    for (final w in workspaces) {
      if (w.root.contains('://') == wantsOpaque) {
        best = w;
        break;
      }
    }
  }
  if (best == null) {
    final roots = workspaces.map((w) => '「${w.name}」${w.root}').join('；');
    throw FileEditorError(
      '路径不在任何工作区内，且当前工作区后端无法访问该路径：$path。'
      '已打开的工作区根：$roots。'
      '工作区内文件请用相对路径；工作区外的路径请改用终端工具'
      '（run_command / terminal_execute）操作。',
    );
  }
  return resolveWorkspaceById(ref, best.id);
}

/// Last path segment of a posix [path] (no trailing-slash handling needed —
/// tool paths never carry one except the bare root, which yields '').
String posixBasename(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

/// Parent directory of a posix [path]; '/' at the top.
String posixDirname(String path) {
  final i = path.lastIndexOf('/');
  if (i < 0) return '';
  return i == 0 ? '/' : path.substring(0, i);
}

/// Finds the immediate child named [name] inside the opaque directory [dir],
/// or null when no such child exists. Used by write handlers to detect
/// name clashes (opaque SAF URIs can't be probed by string).
Future<WorkspaceEntry?> findChildByName(
  WorkspaceBackend backend,
  String dir,
  String name,
) async {
  final entries = await backend.listDir(dir);
  for (final e in entries) {
    if (e.name == name) return e;
  }
  return null;
}

/// Walks [rootPath] down a slash-separated [subPath] by listing each level and
/// matching children by name (since opaque SAF URIs can't be built by hand).
/// Returns the opaque path of the target directory/file. An empty/blank
/// [subPath] returns [rootPath] unchanged.
Future<String> navigateSubPath(
  WorkspaceBackend backend,
  String rootPath,
  String? subPath,
) async {
  final segments = (subPath ?? '')
      .split('/')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty && s != '.')
      .toList();
  var current = rootPath;
  for (final segment in segments) {
    final entries = await backend.listDir(current);
    WorkspaceEntry? match;
    for (final e in entries) {
      if (e.name == segment) {
        match = e;
        break;
      }
    }
    if (match == null) {
      throw FileEditorError('路径不存在: $subPath（在 "$segment" 处找不到）');
    }
    current = match.path;
  }
  return current;
}
