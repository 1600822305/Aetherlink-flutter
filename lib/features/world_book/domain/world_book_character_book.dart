/// 角色卡 V2 / V3 世界书的条目 → ST 原生条目，对照 ST `convertCharacterBook`。
///
/// 出现在角色卡的 `character_book` 和 V3 独立世界书文件（`lorebook_v3`）里。
/// 和 kelivo / RikkaHub 旧格式一样是数组，靠关键词字段区分：这里叫 `keys`，
/// 旧格式叫 `keywords`。
bool isCharacterBookEntries(List<dynamic> entries) => entries.any(
  (e) => e is Map<dynamic, dynamic> && e['keys'] is List<dynamic>,
);

/// 转成 ST `entries` 对象（键为数组下标）。类型不对的字段由
/// `WorldBookEntry.fromJson` 回退默认值。
///
/// `use_regex` 不处理：ST 导出角色卡时它恒为 true，而关键词仍可能是普通词，
/// 是不是正则只看关键词自己有没有写成 `/pattern/flags`。
Map<String, dynamic> characterBookEntriesToSt(List<dynamic> entries) => {
  for (final (i, e) in entries.indexed)
    if (e is Map<dynamic, dynamic>) '$i': _toStEntry(e, i),
};

Map<String, dynamic> _toStEntry(Map<dynamic, dynamic> e, int index) {
  final raw = e['extensions'];
  final ext = raw is Map<dynamic, dynamic> ? raw : const <dynamic, dynamic>{};
  final comment = e['comment'];
  return <String, dynamic>{
    'uid': e['id'] ?? index,
    'key': e['keys'],
    'keysecondary': e['secondary_keys'],
    'comment': comment is String && comment.trim().isNotEmpty
        ? comment
        : e['name'],
    'content': e['content'],
    'constant': e['constant'],
    'selective': e['selective'] == true,
    'order': e['insertion_order'],
    'position': ext['position'] ?? (e['position'] == 'before_char' ? 0 : 1),
    'disable': e['enabled'] == false,
    'displayIndex': ext['display_index'] ?? index,
    'caseSensitive': ext['case_sensitive'] ?? e['case_sensitive'],
    for (final MapEntry(:key, :value) in _extensionKeys.entries)
      key: ext[value],
    if (ext.isNotEmpty) 'extensions': ext,
  };
}

/// ST 条目键 → 角色卡 `extensions` 里的键。
const Map<String, String> _extensionKeys = {
  'excludeRecursion': 'exclude_recursion',
  'preventRecursion': 'prevent_recursion',
  'delayUntilRecursion': 'delay_until_recursion',
  'probability': 'probability',
  'useProbability': 'useProbability',
  'depth': 'depth',
  'selectiveLogic': 'selectiveLogic',
  'outletName': 'outlet_name',
  'group': 'group',
  'groupOverride': 'group_override',
  'groupWeight': 'group_weight',
  'scanDepth': 'scan_depth',
  'matchWholeWords': 'match_whole_words',
  'useGroupScoring': 'use_group_scoring',
  'automationId': 'automation_id',
  'role': 'role',
  'vectorized': 'vectorized',
  'sticky': 'sticky',
  'cooldown': 'cooldown',
  'delay': 'delay',
  'matchPersonaDescription': 'match_persona_description',
  'matchCharacterDescription': 'match_character_description',
  'matchCharacterPersonality': 'match_character_personality',
  'matchCharacterDepthPrompt': 'match_character_depth_prompt',
  'matchScenario': 'match_scenario',
  'matchCreatorNotes': 'match_creator_notes',
  'triggers': 'triggers',
  'ignoreBudget': 'ignore_budget',
};
