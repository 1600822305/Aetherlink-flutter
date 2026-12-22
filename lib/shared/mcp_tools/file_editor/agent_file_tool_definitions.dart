import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';

const kAgentFileToolDefinitions = [
  McpToolDefinition(
    name: 'read_file_outline',
    description:
        '只读提取 Dart、JS/TS（含 JSX/TSX）、Python、Java、Kotlin 常见类与函数的起止行号。'
        '轻量扫描可能遗漏复杂声明，按返回行号用 read_file 核对源码；结构摘要不授予写权限。',
    inputSchema: {
      'type': 'object',
      'properties': {
        'path': {'type': 'string', 'description': '源文件路径，建议工作区相对路径'},
        'query': {'type': 'string', 'description': '按符号名筛选（忽略大小写）'},
        'offset': {
          'type': 'integer',
          'minimum': 0,
          'description': '继续上页的 offset',
        },
        'max_results': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 200,
          'default': 100,
        },
      },
      'required': ['path'],
    },
  ),
  McpToolDefinition(
    name: 'apply_patch',
    description:
        '在绑定工作区内统一修改多个 UTF-8 文本文件。仅接受相对路径，已有文件先用 read_file 读取，删除要读全。'
        '每批最多 20 项，每文件最多 1 MiB。每个路径只出现一次，禁止覆盖移动目标。修改块按原文件顺序排列。'
        '使用 *** Begin Patch 和 *** End Patch 包围。新建 *** Add File: path（逐行 +内容），'
        '删除 *** Delete File: path。修改 *** Update File: path 后可紧跟 *** Move to: new_path，'
        '再写一个或多个 @@ 块，每行以空格（原样上下文）、-（删除）或 +（新增）开头。'
        '上下文需唯一，支持 @@ -旧起点,行数 +新起点,行数 @@ 和 *** End of File。'
        '整批预检，失败时尝试逆序恢复。不要给补丁加代码围栏。',
    inputSchema: {
      'type': 'object',
      'additionalProperties': false,
      'properties': {
        'patch': {
          'type': 'string',
          'description':
              '示例：*** Begin Patch\n*** Update File: lib/a.dart\n@@\n-const n = 1;\n+const n = 2;\n*** End Patch',
        },
        'dry_run': {
          'type': 'boolean',
          'default': false,
          'description': '只检查匹配和冲突、返回变更统计，不写文件',
        },
      },
      'required': ['patch'],
    },
  ),
];
