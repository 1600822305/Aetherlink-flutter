/// 用户自己开的标签的持久化快照。智能体标签属于对话，不在这里保存。
class UserTabSnapshot {
  const UserTabSnapshot({this.tabs = const [], this.selectedId});

  static const UserTabSnapshot empty = UserTabSnapshot();

  final List<SavedUserTab> tabs;

  /// 上次选中的标签；不在 [tabs] 中时为 null。
  final String? selectedId;
}

/// 一个可恢复的用户标签：会话 id 与最后网址。
class SavedUserTab {
  const SavedUserTab({required this.id, required this.url});

  final String id;
  final String url;
}
