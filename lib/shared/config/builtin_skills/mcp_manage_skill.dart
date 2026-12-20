import 'package:aetherlink_flutter/shared/domain/skill.dart';

/// 内置 skill：MCP 服务器管理（manage_mcp）的完整用法。
/// 工具本体只带最小 schema，config 格式与安装流程放这里按需加载
/// （渐进披露，对齐 read_skill 模式）。
const Skill kMcpManageSkill = Skill(
  id: 'builtin-mcp-manage',
  name: 'MCP 服务器管理',
  description:
      'manage_mcp 工具的完整用法：添加 stdio/HTTP/SSE MCP 服务器的 '
      'config 格式、终端安装依赖流程、启停与排错',
  emoji: '🧩',
  tags: ['MCP', '工具', '配置'],
  source: SkillSource.builtin,
  version: '1.4.0',
  author: 'AetherLink',
  enabled: true,
  content: '''
## 能力概览

`manage_mcp` 管理全局 MCP 服务器配置（与设置页同一份，所有对话/任务共用，
持久保存）。五个 action：

- `list`：列出已配置的**外部**服务器（id、名称、类型、启用状态）；
  内置工具（@aether/…）不在本工具管辖范围，不会出现在列表里，
  也无法 remove/toggle。
- `add`：添加服务器（name + config），默认添加后立即启用。
- `remove`：删除服务器（按 name 或 id）。
- `toggle`：启用/停用（name/id + enabled）。
- `workspaces`：列出 stdio 可用的运行环境（有终端的工作区：
  proot / Termux / SSH），并标出缺省自动选中的那个（default: true）。

list / workspaces 免审批；add/remove/toggle 会弹审批卡请用户确认。

## stdio 运行环境（自动选择，无需手动配）

stdio 进程跑在某个工作区的终端里。add 时不传 `workspace` 参数则
自动选：优先默认主终端同后端的工作区，其次最近打开的可执行
工作区；返回里会告知选了哪个（runEnvironment）。需要指定时先用
`workspaces` 查可用列表，再用 `workspace`（id 或名称）指定。
没有可执行工作区时 add 会报错，请用户先到工作区页打开一个。

桌面端（Windows / macOS / Linux）例外：不传 `workspace` 时直接在本机
运行，不需要工作区；依赖（node / uvx 等）装在本机即可。

## config 格式（Claude Desktop mcpServers 条目同款）

stdio（本地子进程；移动端在终端环境里运行，桌面端在本机运行）：

```json
{
  "action": "add",
  "name": "filesystem",
  "config": {
    "command": "npx",
    "args": ["-y", "@modelcontextprotocol/server-filesystem", "/root"],
    "env": {"KEY": "value"}
  }
}
```

Streamable HTTP / SSE（远程服务）：

```json
{
  "action": "add",
  "name": "my-remote",
  "config": {
    "type": "streamableHttp",
    "url": "https://example.com/mcp",
    "headers": {"Authorization": "Bearer xxx"}
  }
}
```

type 可省略：有 `command` 推断为 stdio，有 `url` 推断为 sse。
显式可填：`stdio` / `sse` / `streamableHttp`。

## 标准安装流程（stdio）

1. 先确认运行环境有依赖：stdio 进程跑在运行环境工作区的终端里，
   `npx`/`uvx` 类命令需要对应运行时。先用终端验证：
   `node --version` / `python3 --version`；缺就先装
   （如 `apk add nodejs npm` / `pkg install nodejs`，视容器发行版而定）。
2. 能直接 `npx -y <包名>` 拉起的服务器不必预装；网络差或反复用的
   建议先 `npm install -g <包名>` 再把 command 写成安装后的命令。
3. `manage_mcp add` 写入配置（默认立即启用并拉起进程）。
4. 验证：启用后该服务器的工具会在下一轮任务/对话装配时并入工具列表；
   本轮内不会立即出现，提醒用户重新发起任务即可使用。
5. 启动失败不会回滚开关：请用户到「设置 → MCP 服务器」查看日志排错，
   或用终端手动跑一遍 command 看报错。

## 注意

- 添加前先 `list` 查重；同名会被拒绝（想改配置：先 remove 再 add）。
- 密钥类配置（headers/env 里的 token）来自用户提供，不要臆造；
  需要时先向用户询问。
- stdio 的 command 是任意命令，添加即意味着未来会执行它——
  只添加用户明确要求或明确同意的服务器。''',
);
