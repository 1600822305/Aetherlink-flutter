import 'package:aetherlink_flutter/shared/domain/mcp_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/mcp_manage_tool.dart';
import 'package:aetherlink_flutter/shared/mcp_tools/settings/skill_manage_tool.dart';

/// The static tool lists exposed by the built-in (in-memory) MCP servers — the
/// port of each `*Server.ts`'s `ListToolsRequest` handler under
/// `src/shared/services/mcp/servers/`. Keyed by the server's `name`
/// (e.g. `@aether/calculator`), matching `builtin_mcp_servers.dart`.
///
/// This is metadata only (what each server offers). Execution lives in
/// `builtin_tools.dart` — and only the pure-computation servers
/// (`@aether/calculator`, `@aether/time`) can run locally; `@aether/calendar`
/// and `@aether/alarm` need native device plugins, so their tools are listed
/// here but not executed until that integration lands.
const Map<String, List<McpToolDefinition>> kBuiltinMcpTools = {
  '@aether/time': [
    McpToolDefinition(
      name: 'get_current_time',
      description: '获取当前时间和日期，支持多种格式输出',
      inputSchema: {
        'type': 'object',
        'properties': {
          'format': {
            'type': 'string',
            'description':
                '时间格式：locale(本地化), iso(ISO 8601), timestamp(Unix 时间戳)',
            'enum': ['locale', 'iso', 'timestamp'],
            'default': 'locale',
          },
          'timezone': {
            'type': 'string',
            'description': '时区，例如：Asia/Shanghai, America/New_York（可选）',
          },
        },
      },
    ),
  ],
  '@aether/calculator': [
    McpToolDefinition(
      name: 'calculate',
      description: '执行数学计算，支持基本运算和科学计算函数',
      inputSchema: {
        'type': 'object',
        'properties': {
          'expression': {
            'type': 'string',
            'description':
                '数学表达式，例如: "2 + 3 * 4", "sin(30)", "sqrt(16)", "pow(2, 10)"',
          },
        },
        'required': ['expression'],
      },
    ),
    McpToolDefinition(
      name: 'convert_base',
      description: '进制转换，支持二进制、八进制、十进制、十六进制之间的转换',
      inputSchema: {
        'type': 'object',
        'properties': {
          'value': {'type': 'string', 'description': '要转换的数值'},
          'fromBase': {
            'type': 'number',
            'description': '源进制 (2, 8, 10, 16)',
            'enum': [2, 8, 10, 16],
          },
          'toBase': {
            'type': 'number',
            'description': '目标进制 (2, 8, 10, 16)',
            'enum': [2, 8, 10, 16],
          },
        },
        'required': ['value', 'fromBase', 'toBase'],
      },
    ),
    McpToolDefinition(
      name: 'convert_unit',
      description: '单位转换，支持长度、重量、温度等常用单位转换',
      inputSchema: {
        'type': 'object',
        'properties': {
          'value': {'type': 'number', 'description': '要转换的数值'},
          'category': {
            'type': 'string',
            'description':
                '单位类别：length(长度), weight(重量), temperature(温度), area(面积), volume(体积)',
            'enum': ['length', 'weight', 'temperature', 'area', 'volume'],
          },
          'fromUnit': {
            'type': 'string',
            'description': '源单位，如: m, km, kg, g, celsius, fahrenheit 等',
          },
          'toUnit': {'type': 'string', 'description': '目标单位'},
        },
        'required': ['value', 'category', 'fromUnit', 'toUnit'],
      },
    ),
    McpToolDefinition(
      name: 'statistics',
      description: '统计计算，包括平均值、中位数、标准差、方差等',
      inputSchema: {
        'type': 'object',
        'properties': {
          'numbers': {
            'type': 'array',
            'items': {'type': 'number'},
            'description': '数字数组，例如: [1, 2, 3, 4, 5]',
          },
        },
        'required': ['numbers'],
      },
    ),
  ],
  '@aether/calendar': [
    McpToolDefinition(
      name: 'get_calendars',
      description: '获取设备上的所有日历列表',
      inputSchema: {'type': 'object', 'properties': {}},
    ),
    McpToolDefinition(
      name: 'get_calendar_events',
      description: '获取指定时间范围内的日历事件',
      inputSchema: {
        'type': 'object',
        'properties': {
          'startDate': {
            'type': 'string',
            'description': '开始日期，ISO 8601格式，例如：2025-11-08T00:00:00.000Z',
          },
          'endDate': {
            'type': 'string',
            'description': '结束日期，ISO 8601格式，例如：2025-11-15T23:59:59.999Z',
          },
          'calendarId': {
            'type': 'string',
            'description': '日历ID，如果不提供则查询所有日历（可选）',
          },
        },
        'required': ['startDate', 'endDate'],
      },
    ),
    McpToolDefinition(
      name: 'create_calendar_event',
      description: '创建新的日历事件',
      inputSchema: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string', 'description': '事件标题'},
          'startDate': {'type': 'string', 'description': '开始时间，ISO 8601格式'},
          'endDate': {'type': 'string', 'description': '结束时间，ISO 8601格式'},
          'location': {'type': 'string', 'description': '事件地点（可选）'},
          'notes': {'type': 'string', 'description': '事件备注（可选）'},
          'calendarId': {
            'type': 'string',
            'description': '目标日历ID，如果不提供则使用默认日历（可选）',
          },
        },
        'required': ['title', 'startDate', 'endDate'],
      },
    ),
    McpToolDefinition(
      name: 'update_calendar_event',
      description: '更新已存在的日历事件',
      inputSchema: {
        'type': 'object',
        'properties': {
          'eventId': {'type': 'string', 'description': '要更新的事件ID'},
          'title': {'type': 'string', 'description': '新的事件标题（可选）'},
          'startDate': {
            'type': 'string',
            'description': '新的开始时间，ISO 8601格式（可选）',
          },
          'endDate': {'type': 'string', 'description': '新的结束时间，ISO 8601格式（可选）'},
          'location': {'type': 'string', 'description': '新的事件地点（可选）'},
          'notes': {'type': 'string', 'description': '新的事件备注（可选）'},
        },
        'required': ['eventId'],
      },
    ),
    McpToolDefinition(
      name: 'delete_calendar_event',
      description: '删除日历事件',
      inputSchema: {
        'type': 'object',
        'properties': {
          'eventId': {'type': 'string', 'description': '要删除的事件ID'},
          'startDate': {'type': 'string', 'description': '事件开始时间，ISO 8601格式'},
          'endDate': {'type': 'string', 'description': '事件结束时间，ISO 8601格式'},
        },
        'required': ['eventId', 'startDate', 'endDate'],
      },
    ),
  ],
  '@aether/alarm': [
    McpToolDefinition(
      name: 'set_alarm',
      description: '调用系统原生闹钟应用直接设置闹钟，自动完成无需用户手动操作',
      inputSchema: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string', 'description': '闹钟标题'},
          'time': {
            'type': 'string',
            'description': '闹钟时间，ISO 8601格式，例如：2025-11-08T07:00:00.000Z',
          },
          'repeat': {
            'type': 'string',
            'description':
                '重复模式：none(不重复), daily(每天), weekday(工作日), weekend(周末)',
            'enum': ['none', 'daily', 'weekday', 'weekend'],
            'default': 'none',
          },
          'skipUi': {
            'type': 'boolean',
            'description': '是否跳过系统UI直接设置，默认true自动设置',
            'default': true,
          },
        },
        'required': ['title', 'time'],
      },
    ),
    McpToolDefinition(
      name: 'show_alarms',
      description: '打开系统闹钟应用，查看和管理所有闹钟',
      inputSchema: {'type': 'object', 'properties': {}},
    ),
    McpToolDefinition(
      name: 'set_timer',
      description: '设置倒计时',
      inputSchema: {
        'type': 'object',
        'properties': {
          'seconds': {'type': 'number', 'description': '倒计时秒数'},
          'message': {
            'type': 'string',
            'description': '倒计时描述',
            'default': '倒计时',
          },
          'skipUi': {
            'type': 'boolean',
            'description': '是否跳过系统UI直接设置',
            'default': false,
          },
        },
        'required': ['seconds'],
      },
    ),
  ],
  '@aether/searxng': [
    McpToolDefinition(
      name: 'searxng_search',
      description:
          '聚合多引擎互联网搜索。通过 categories 参数选择搜索类别：general(通用), news(新闻), '
          'science(学术), it(技术), videos, images, repos, packages, social media, '
          'translate, weather, map, music, books, movies, q&a, dictionaries, '
          'currency, files。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '搜索关键词'},
          'engines': {
            'type': 'string',
            'description': '指定引擎（逗号分隔），如 google,bing,duckduckgo。留空使用类别默认引擎',
          },
          'language': {
            'type': 'string',
            'description': '语言代码，如 zh-CN, en, ja',
            'default': 'zh-CN',
          },
          'categories': {
            'type': 'string',
            'description': '搜索类别（逗号分隔）',
            'default': 'general',
          },
          'maxResults': {
            'type': 'number',
            'description': '最大结果数',
            'default': 10,
          },
          'timeRange': {
            'type': 'string',
            'enum': ['day', 'week', 'month', 'year', ''],
            'description': '时间范围过滤',
          },
          'pageno': {'type': 'number', 'description': '页码', 'default': 1},
          'safesearch': {
            'type': 'number',
            'enum': [0, 1, 2],
            'description': '安全搜索：0=关闭, 1=中等, 2=严格',
            'default': 0,
          },
        },
        'required': ['query'],
      },
    ),
    McpToolDefinition(
      name: 'searxng_read_url',
      description: '抓取网页内容并提取正文，支持 HTML/JSON/纯文本',
      inputSchema: {
        'type': 'object',
        'properties': {
          'url': {'type': 'string', 'format': 'uri', 'description': '目标 URL'},
          'maxLength': {
            'type': 'number',
            'description': '最大返回字符数',
            'default': 5000,
          },
        },
        'required': ['url'],
      },
    ),
  ],
  '@aether/fetch': [
    McpToolDefinition(
      name: 'fetch',
      description:
          '获取 URL 内容并转换为 Markdown 格式（便于 LLM 阅读）。'
          '支持分块读取：通过 start_index 指定起始位置，实现大页面分段获取。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'url': {
            'type': 'string',
            'format': 'uri',
            'description': '要获取的 URL 地址',
          },
          'max_length': {
            'type': 'integer',
            'description': '返回内容的最大字符数（默认 5000）',
            'default': 5000,
          },
          'start_index': {
            'type': 'integer',
            'description': '从第几个字符开始提取（默认 0），用于分块读取大页面',
            'default': 0,
          },
          'raw': {
            'type': 'boolean',
            'description': '是否返回原始内容，不做 Markdown 转换（默认 false）',
            'default': false,
          },
          'headers': {
            'type': 'object',
            'description': '可选的自定义 HTTP 请求头',
            'additionalProperties': {'type': 'string'},
          },
        },
        'required': ['url'],
      },
    ),
  ],
  '@aether/browser': [
    McpToolDefinition(
      name: 'browser_open',
      description:
          '用内置浏览器打开 URL 并等待 JavaScript 渲染完成，返回标题、最终 URL '
          '和首屏正文预览。适用于 fetch 抓不到的 JS 渲染页面（SPA、动态加载）；'
          '静态页面优先用更轻量的 fetch。会话在多次调用间保留（cookies/登录态'
          '不丢失）。连续失败 2-3 次请停下换思路或询问用户，不要反复重试同一 URL。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'url': {
            'type': 'string',
            'format': 'uri',
            'description': '要打开的 URL（仅支持 http/https，内网地址会被拒绝）',
          },
          'timeout_seconds': {
            'type': 'integer',
            'description': '导航超时秒数（默认 30，范围 5-120）',
            'default': 30,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['url'],
      },
    ),
    McpToolDefinition(
      name: 'browser_read',
      description:
          '提取内置浏览器当前页面的正文文本（Readability 提取，取不到回退全文）。'
          '需先用 browser_open 打开页面。支持分块读取：通过 start_index '
          '指定起始位置，实现大页面分段获取。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'selector': {'type': 'string', 'description': '可选 CSS 选择器，只提取该元素的文本'},
          'max_length': {
            'type': 'integer',
            'description': '返回内容的最大字符数（默认 5000）',
            'default': 5000,
          },
          'start_index': {
            'type': 'integer',
            'description': '从第几个字符开始提取（默认 0），用于分块读取大页面',
            'default': 0,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_snapshot_dom',
      description:
          '获取内置浏览器当前页面的语义快照：标题结构 + 可见交互元素列表'
          '（链接/按钮/输入框等），每个元素带 @N 编号、角色、名称和状态。'
          '需先用 browser_open 打开页面。用于了解页面结构、可交互内容，'
          '比截图省 token；@N 编号在页面导航或重新快照后失效。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_click',
      description:
          '点击内置浏览器当前页面的元素。target 支持三种定位：@N（来自 '
          'browser_snapshot_dom 的编号）、role:角色:名称（如 role:button:登录）、'
          'CSS 选择器。自动等待元素可见可用（最多 5 秒），点击后返回是否触发'
          '导航及当前页面状态；导航后旧 @N 编号失效，需重新快照。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'target': {
            'type': 'string',
            'description': '元素定位：@N / role:角色:名称 / CSS 选择器',
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['target'],
      },
    ),
    McpToolDefinition(
      name: 'browser_input',
      description:
          '向内置浏览器当前页面的输入框/文本域填入文本（覆盖原值，触发 '
          'input/change 事件，兼容 React 等框架）。target 定位方式同 '
          'browser_click。submit=true 时填完后按回车提交（无导航时回退'
          '表单提交）。返回是否触发导航及当前页面状态。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'target': {
            'type': 'string',
            'description': '元素定位：@N / role:角色:名称 / CSS 选择器',
          },
          'text': {'type': 'string', 'description': '要填入的文本（覆盖原值）'},
          'submit': {
            'type': 'boolean',
            'description': '填完后是否按回车提交（默认 false）',
            'default': false,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['target', 'text'],
      },
    ),
    McpToolDefinition(
      name: 'browser_select',
      description:
          '在内置浏览器当前页面的下拉框（select）中选择选项：优先按 option 的 '
          'value 精确匹配，其次按可见文本精确/包含匹配。target 定位方式同 '
          'browser_click。返回是否触发导航及当前页面状态。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'target': {
            'type': 'string',
            'description': '元素定位：@N / role:角色:名称 / CSS 选择器（须是 select）',
          },
          'value': {
            'type': 'string',
            'description': '要选择的选项（option 的 value 或可见文本）',
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['target', 'value'],
      },
    ),
    McpToolDefinition(
      name: 'browser_wait',
      description:
          '等待内置浏览器页面满足条件后再继续（先等待再动作，避免盲目重试）：'
          'selector（元素出现且可见，支持 @N/role:/CSS）、url_contains'
          '（URL 包含子串）、js_predicate（JS 表达式为真）至少提供一个，'
          '多个条件需同时成立。超时返回未成立提示而非报错。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'selector': {
            'type': 'string',
            'description': '等待该元素出现且可见（@N / role:角色:名称 / CSS）',
          },
          'url_contains': {'type': 'string', 'description': '等待当前 URL 包含该子串'},
          'js_predicate': {'type': 'string', 'description': '等待该 JS 表达式求值为真'},
          'timeout_seconds': {
            'type': 'integer',
            'description': '等待超时秒数（默认 10，范围 1-60）',
            'default': 10,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_run',
      description:
          '在内置浏览器当前页面执行一段异步 JavaScript 批量脚本，一次调用完成'
          '多步"读→判→点→等→验"，比逐个调用单步工具更快更省 token。脚本内'
          '注入 aether 助手：await aether.click(target) / '
          'aether.fill(target, text) / aether.press(key) / '
          'aether.selectOption(target, value) / '
          'await aether.waitFor({selector?, urlContains?, predicate?, '
          'timeoutMs?})（超时返回 false）/ aether.query(target)（返回 '
          '{tag,name,value?,checked?,...} 元数据）/ aether.queryElement(target)'
          '（返回 DOM 节点）/ aether.read(target)（控件返回 value）/ '
          'aether.snapshot()（重建 @N 并返回语义快照文本）/ '
          'await aether.sleep(ms)。target 支持 @N / role:角色:名称 / CSS；'
          '@N 失效时先 aether.snapshot() 重建。'
          '脚本 return 的值（可为对象，自动 JSON 序列化）作为结果返回。'
          '注意：动作触发页面导航会中断脚本执行，跨页任务应拆成多次调用；'
          '先把可预测的观察/动作/验证编码进一段脚本再调用。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'script': {
            'type': 'string',
            'description': '要执行的异步 JS 脚本体（可用 await 和 return）',
          },
          'timeout_seconds': {
            'type': 'integer',
            'description': '脚本超时秒数（默认 60，范围 5-120）',
            'default': 60,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['script'],
      },
    ),
    McpToolDefinition(
      name: 'browser_press',
      description:
          '在内置浏览器中按键（Enter/Escape/Tab/ArrowDown/Backspace 或单字符）。'
          'target 可选（@N / role:角色:名称 / CSS），缺省作用于当前焦点元素。'
          '常用于：输入后按 Enter 搜索、Escape 关闭弹窗、下拉框用方向键选择。'
          '合成键盘事件，个别站点可能不响应，此时改用 browser_click。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'key': {'type': 'string', 'description': '按键名，如 Enter / Escape / Tab / ArrowDown / a'},
          'target': {'type': 'string', 'description': '可选目标元素：@N / role:角色:名称 / CSS'},
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
        'required': ['key'],
      },
    ),
    McpToolDefinition(
      name: 'browser_scroll',
      description:
          '滚动内置浏览器页面（或 target 所在的可滚动容器），用于加载懒加载/'
          '无限滚动内容、让视口外元素出现。滚动后需要定位元素时重新 '
          'browser_snapshot_dom。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'direction': {
            'type': 'string',
            'enum': ['up', 'down', 'left', 'right'],
            'default': 'down',
          },
          'amount': {'type': 'integer', 'description': '滚动像素（默认 600，范围 50-5000）', 'default': 600},
          'target': {'type': 'string', 'description': '可选：在该元素所在的滚动容器内滚动（@N / CSS）'},
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_hand_off',
      description:
          '把内置浏览器会话交给用户主导（登录、验证码、滑块等 agent 无法'
          '完成的环节）。用户打开内置浏览器旁观时无需调用。主动交出或'
          '用户点「接管」后，该会话在用户点「交回给智能体」'
          '之前只能观察（read/snapshot），导航/交互会被拒绝。用户交回后用 '
          'browser_take_over 确认并重新快照。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'note': {'type': 'string', 'description': '留给用户的说明（要做什么，如"请完成登录"）'},
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_take_over',
      description:
          '确认浏览器会话的控制权已回到智能体。控制权只能由用户在共驾页'
          '交回；用户未交回时本工具返回错误，请继续等待。确认后页面可能'
          '已被用户操作过，旧 @N 编号不可信，应先 browser_snapshot_dom。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'browser_snapshot',
      description:
          '截取内置浏览器当前页面的截图（JPEG），以图片消息注入上下文供多模态'
          '模型查看。需先用 browser_open 打开页面。截图消耗较多 token，'
          '优先用 browser_read 读文本，仅在需要视觉理解（布局/图表/验证页面'
          '状态）时使用。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'full_page': {
            'type': 'boolean',
            'description': '是否截取整页（默认 false 只截视口；整页高度有上限）',
            'default': false,
          },
          'max_width': {
            'type': 'integer',
            'description': '截图最大宽度像素（默认 1024，范围 320-2048）',
            'default': 1024,
          },
          'session': {
            'type': 'string',
            'description':
                '可选会话标识（仅在本对话内有效）：不同 id 使用独立浏览器窗口（登录态/cookie 全局共享），缺省为 main',
          },
        },
      },
    ),
  ],
  '@aether/metaso-search': [
    McpToolDefinition(
      name: 'metaso_search',
      description:
          '秘塔AI搜索（metaso.cn 官方API）。'
          '搜索范围通过 scope 指定：webpage(网页)/document(文库)/scholar(学术)/image(图片)/video(视频)/podcast(播客)',
      inputSchema: {
        'type': 'object',
        'properties': {
          'q': {'type': 'string', 'description': '搜索关键词'},
          'scope': {
            'type': 'string',
            'enum': [
              'webpage',
              'document',
              'scholar',
              'image',
              'video',
              'podcast',
            ],
            'description': '搜索范围（默认 webpage）',
            'default': 'webpage',
          },
          'size': {
            'type': 'integer',
            'description': '返回结果数量（1-50，默认 10）',
            'default': 10,
          },
          'page': {'type': 'integer', 'description': '页码（默认 1）', 'default': 1},
          'includeSummary': {
            'type': 'boolean',
            'description': '是否返回 AI 摘要（默认 false）',
            'default': false,
          },
          'includeRawContent': {
            'type': 'boolean',
            'description': '是否抓取所有来源网页原文（响应较慢，默认 false）',
            'default': false,
          },
          'conciseSnippet': {
            'type': 'boolean',
            'description': '是否返回精简的原文匹配信息（默认 false）',
            'default': false,
          },
        },
        'required': ['q'],
      },
    ),
    McpToolDefinition(
      name: 'metaso_reader',
      description: '根据 URL 抓取网页全文，以 Markdown 格式返回',
      inputSchema: {
        'type': 'object',
        'properties': {
          'url': {'type': 'string', 'format': 'uri', 'description': '目标网页 URL'},
          'format': {
            'type': 'string',
            'enum': ['markdown', 'text'],
            'description': '返回格式（默认 markdown）',
            'default': 'markdown',
          },
        },
        'required': ['url'],
      },
    ),
    McpToolDefinition(
      name: 'metaso_chat',
      description: '秘塔AI问答。根据查询问题，基于实时搜索返回带引用的解答',
      inputSchema: {
        'type': 'object',
        'properties': {
          'q': {'type': 'string', 'description': '查询问题'},
          'scope': {
            'type': 'string',
            'enum': ['webpage', 'document', 'scholar', 'video', 'podcast'],
            'description': '知识范围（默认 webpage）',
            'default': 'webpage',
          },
          'model': {
            'type': 'string',
            'enum': ['fast', 'fast_thinking', 'ds-r1'],
            'description': '模型：fast(极速)/fast_thinking(深度思考)/ds-r1(DeepSeek-R1)',
            'default': 'fast',
          },
          'conciseSnippet': {
            'type': 'boolean',
            'description': '是否返回精简的原文匹配信息（默认 false）',
            'default': false,
          },
        },
        'required': ['q'],
      },
    ),
  ],
  '@aether/grok-search': [
    McpToolDefinition(
      name: 'web_search',
      description:
          '使用 xAI Grok 进行实时联网搜索。利用 Grok API 的原生 search_parameters '
          '在 Web 和 X (Twitter) 上搜索最新信息并返回带引用的回答。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '搜索查询内容'},
          'mode': {
            'type': 'string',
            'enum': ['on', 'auto'],
            'description': '搜索模式：on(始终搜索)/auto(模型自动判断)，默认 on',
            'default': 'on',
          },
          'max_search_results': {
            'type': 'integer',
            'description': '最大搜索结果数（默认不限制）',
          },
          'from_date': {
            'type': 'string',
            'description': '搜索起始日期（ISO-8601 YYYY-MM-DD 格式，如 2025-01-01）',
          },
          'to_date': {
            'type': 'string',
            'description': '搜索截止日期（ISO-8601 YYYY-MM-DD 格式）',
          },
          'sources': {
            'type': 'array',
            'items': {
              'type': 'string',
              'enum': ['web', 'x', 'news'],
            },
            'description': '搜索数据源列表，默认 web+x',
          },
        },
        'required': ['query'],
      },
    ),
  ],
  '@aether/settings': [
    // ── Provider-level tools ──
    McpToolDefinition(
      name: 'list_providers',
      description: '列出所有模型供应商及其启用状态、模型数量、是否配置 API Key',
      inputSchema: {'type': 'object', 'properties': {}},
    ),
    McpToolDefinition(
      name: 'get_provider',
      description: '获取指定供应商的详细信息，包括配置、所有模型列表',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '供应商 ID'},
        },
        'required': ['id'],
      },
    ),
    McpToolDefinition(
      name: 'toggle_provider',
      description: '启用或禁用指定供应商',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '供应商 ID'},
          'enabled': {'type': 'boolean', 'description': '是否启用'},
        },
        'required': ['id', 'enabled'],
      },
    ),
    McpToolDefinition(
      name: 'update_provider_config',
      description: '更新供应商配置（API 密钥、基础 URL、名称）',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '供应商 ID'},
          'apiKey': {'type': 'string', 'description': '新的 API 密钥（可选）'},
          'baseUrl': {'type': 'string', 'description': '新的基础 URL（可选）'},
          'name': {'type': 'string', 'description': '新的供应商名称（可选）'},
        },
        'required': ['id'],
      },
    ),
    McpToolDefinition(
      name: 'create_provider',
      description: '创建一个新的模型供应商。这是一个需要用户确认的操作，请先向用户确认后再调用',
      inputSchema: {
        'type': 'object',
        'properties': {
          'name': {'type': 'string', 'description': '供应商名称'},
          'type': {
            'type': 'string',
            'description':
                '供应商类型：openai, anthropic, gemini, deepseek, azure-openai 等',
            'default': 'openai',
          },
          'apiKey': {'type': 'string', 'description': 'API 密钥（可选）'},
          'baseUrl': {'type': 'string', 'description': '基础 URL（可选）'},
        },
        'required': ['name'],
      },
    ),
    McpToolDefinition(
      name: 'delete_provider',
      description: '删除指定的模型供应商及其所有模型。这是一个危险操作，请先向用户确认后再调用',
      inputSchema: {
        'type': 'object',
        'properties': {
          'id': {'type': 'string', 'description': '要删除的供应商 ID'},
        },
        'required': ['id'],
      },
    ),
    // ── Model-level tools ──
    McpToolDefinition(
      name: 'list_models',
      description: '列出指定供应商下的所有模型',
      inputSchema: {
        'type': 'object',
        'properties': {
          'providerId': {'type': 'string', 'description': '供应商 ID'},
        },
        'required': ['providerId'],
      },
    ),
    McpToolDefinition(
      name: 'get_current_model',
      description: '获取当前正在使用的默认聊天模型及其所属供应商',
      inputSchema: {'type': 'object', 'properties': {}},
    ),
    McpToolDefinition(
      name: 'set_default_model',
      description: '设置全局默认聊天模型',
      inputSchema: {
        'type': 'object',
        'properties': {
          'providerId': {'type': 'string', 'description': '供应商 ID'},
          'modelId': {'type': 'string', 'description': '模型 ID'},
        },
        'required': ['providerId', 'modelId'],
      },
    ),
    McpToolDefinition(
      name: 'toggle_model',
      description: '启用或禁用供应商中的指定模型',
      inputSchema: {
        'type': 'object',
        'properties': {
          'providerId': {'type': 'string', 'description': '供应商 ID'},
          'modelId': {'type': 'string', 'description': '模型 ID'},
          'enabled': {'type': 'boolean', 'description': '是否启用'},
        },
        'required': ['providerId', 'modelId', 'enabled'],
      },
    ),
    McpToolDefinition(
      name: 'add_model',
      description: '向供应商添加一个新模型。这是一个需要用户确认的操作，请先向用户确认后再调用',
      inputSchema: {
        'type': 'object',
        'properties': {
          'providerId': {'type': 'string', 'description': '供应商 ID'},
          'modelId': {
            'type': 'string',
            'description': '模型 ID（如 gpt-4o, claude-sonnet-4-20250514）',
          },
          'modelName': {
            'type': 'string',
            'description': '模型显示名称（可选，默认使用 modelId）',
          },
        },
        'required': ['providerId', 'modelId'],
      },
    ),
    McpToolDefinition(
      name: 'delete_model',
      description: '从供应商中删除指定模型。这是一个危险操作，请先向用户确认后再调用',
      inputSchema: {
        'type': 'object',
        'properties': {
          'providerId': {'type': 'string', 'description': '供应商 ID'},
          'modelId': {'type': 'string', 'description': '要删除的模型 ID'},
        },
        'required': ['providerId', 'modelId'],
      },
    ),
    kMcpManageToolDefinition,
    kSkillManageToolDefinition,
  ],
  '@aether/file-editor': [
    McpToolDefinition(
      name: 'list_files',
      description:
          '列出目录内容。两种寻址方式二选一：传 workspace（可配 sub_path）从工作区入口列出；'
          '或传 path。output_mode=tree 返回目录树，默认递归。按 nextOffset 续查。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'workspace': {
            'type': 'string',
            'description': '工作区编号（如 "1"）或工作区 ID 或工作区名称（与 path 二选一）',
          },
          'sub_path': {
            'type': 'string',
            'description':
                '配合 workspace 使用的子目录相对路径（可选，默认根目录）。例如 "src/components"',
          },
          'path': {
            'type': 'string',
            'description': '目录路径（与 workspace 二选一）：相对路径按工作区根目录解析，也可传绝对路径/不透明句柄',
          },
          'recursive': {
            'type': 'boolean',
            'description': '是否递归，list 默认 false，tree 默认 true',
          },
          'max_depth': {
            'type': 'number',
            'description': '递归时的最大深度（可选，默认 3）。仅当 recursive=true 时有效',
          },
          'pattern': {
            'type': 'string',
            'description':
                '文件名 glob 过滤（可选，支持 * 和 ?），如 "*.dart"。'
                '设置后只返回名称匹配的文件（目录不进结果，递归时仍会下探）',
          },
          'output_mode': {
            'type': 'string',
            'enum': ['list', 'tree'],
            'description': '默认 list 返回文件条目，tree 返回精简目录树',
          },
          'ignore_dirs': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '额外忽略的目录名（精确名称，任意层级）',
          },
          'offset': {
            'type': 'integer',
            'minimum': 0,
            'description': '接上次 nextOffset 继续',
          },
          'max_results': {
            'type': 'integer',
            'minimum': 1,
            'maximum': 1000,
            'description': '每页条目数，默认 200',
          },
          'sort': {
            'type': 'string',
            'enum': ['name', 'mtime'],
            'description':
                '排序方式（可选，默认 name：目录在前按名称）。mtime 为最近修改在前，'
                '适合找「最近在改的文件」',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'read_file',
      description:
          '读取单文件 path，或用 files 数组并发读取 1–20 个文件（结果按输入顺序）。'
          '每项可传 start_line/end_line（从 1 开始，含端点）。单页最多 500 行、'
          '2 万字符，批量共享 6 万字符。按实际返回的行号续读，超长行截断会标记。'
          '行号前缀不属于原文，需要原文传 line_numbers=false。遇到 unchanged 可强制刷新。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '单个文件路径（与 files 二选一）；相对路径按工作区根目录解析',
          },
          'force_refresh': {
            'type': 'boolean',
            'description': '强制返回当前内容，跳过读取去重',
          },
          'files': {
            'type': 'array',
            'minItems': 1,
            'maxItems': 20,
            'items': {
              'type': 'object',
              'required': ['path'],
              'properties': {
                'path': {
                  'type': 'string',
                  'description': '文件路径（相对路径按工作区根目录解析）',
                },
                'start_line': {
                  'type': 'integer',
                  'minimum': 1,
                  'description': '起始行号 (1-based)',
                },
                'end_line': {
                  'type': 'integer',
                  'minimum': 1,
                  'description': '结束行号 (1-based, 包含)',
                },
              },
            },
            'description': '批量读取的文件列表（与 path 二选一）',
          },
          'start_line': {
            'type': 'integer',
            'minimum': 1,
            'description': '起始行号 (1-based)，可选。省略则从第 1 行开始',
          },
          'end_line': {
            'type': 'integer',
            'minimum': 1,
            'description': '结束行号 (1-based, 包含)，可选。省略则按页读取',
          },
          'line_numbers': {
            'type': 'boolean',
            'description': '是否在每行前加「N | 」行号前缀，默认 true',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'search_files',
      description:
          '在目录中搜索文件。支持按文件名或内容搜索，可选正则、glob 路径过滤、大小写开关。'
          '候选分批扫描，批内最近修改在前；incomplete 表示有未扫描或不可读项，请缩小搜索范围。'
          '内容搜索（content/both）默认返回每个命中文件的 matches：命中行的行号与内容'
          '（每文件默认最多 5 条，可用 max_matches_per_file 调大，命中被截断时带'
          ' matchesTruncated=true；可带上下文行），可直接定位而无需再读整个文件；'
          'output_mode 可切换为仅文件列表或按文件计数。'
          '达到文件数、命中行或输出预算时按 nextOffset 翻页。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'directory': {
            'type': 'string',
            'description': '搜索的目录路径（相对路径按工作区根目录解析）',
          },
          'query': {
            'type': 'string',
            'description': '搜索关键词，或正则表达式（当 use_regex=true）',
          },
          'search_type': {
            'type': 'string',
            'enum': ['name', 'content', 'both'],
            'description': '搜索类型：name(文件名), content(文件内容), both(两者)',
          },
          'file_types': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '文件类型过滤，如 ["ts", "js", "md"]',
          },
          'glob': {
            'type': 'string',
            'description':
                'glob 路径过滤，如 "*.dart" 或 "src/**/*.ts"'
                '（* 不跨目录、** 跨目录、? 单字符；含 / 时按相对路径匹配，否则按文件名）',
          },
          'use_regex': {
            'type': 'boolean',
            'description': 'query 是否按正则解释，默认 false',
          },
          'case_sensitive': {
            'type': 'boolean',
            'description': '文件名与内容匹配是否区分大小写，默认 false',
          },
          'context_lines': {
            'type': 'number',
            'description': '每条命中行附带前后 N 行上下文（0-10，默认 0）',
          },
          'output_mode': {
            'type': 'string',
            'enum': ['content', 'files_with_matches', 'count'],
            'description':
                '输出模式：content(命中行，默认), files_with_matches(仅文件列表), count(每文件命中行数)',
          },
          'max_results': {
            'type': 'number',
            'description': '最多返回多少个文件（1-1000，默认 200）',
          },
          'max_matches_per_file': {
            'type': 'number',
            'description':
                '每文件最多返回多少条命中行（1-100，默认 5）。'
                '命中密集时调大以免漏结果',
          },
          'offset': {
            'type': 'number',
            'description':
                '跳过前 N 个命中文件（翻页用，默认 0）。'
                '搭配上次返回的 nextOffset 使用',
          },
        },
        'required': ['directory', 'query'],
      },
    ),
    McpToolDefinition(
      name: 'write',
      description:
          '写文件（create-or-overwrite）：传 path，文件存在则覆盖全部内容，'
          '不存在则自动创建（缺失的父目录也会自动创建）。会触发用户确认。'
          '覆盖前须用 read_file 在当前上下文中完整读过同一版本（分段可合并，截断或缺行则改用 edit），'
          '覆盖成功后返回本次修改的 diff。'
          '务必传入完整内容，不要用 "// rest unchanged" 之类的省略标记（会被拒绝）。'
          '覆盖写入时建议传 line_count 以校验内容是否被截断；已有文件的增量修改请优先用 edit。'
          '若整段内容被代码围栏(```)包裹会自动去除；整体 HTML 转义的内容会自动还原。'
          '文件若在本会话读取后被外部修改会拒绝覆盖，需先 read_file 重读。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description':
                '目标文件路径（存在则覆盖，不存在则自动创建，含缺失父目录）。'
                '相对路径以工作区根目录为起点（勿再重复根目录名）；'
                '支持 ~/ 前缀（按后端用户 home 展开，适用于工作区外如 ~/.bashrc）和绝对路径',
          },
          'parent_path': {
            'type': 'string',
            'description':
                '新建文件（旧用法，与 path 二选一）：父目录路径。'
                '相对路径以工作区根为起点、支持 ~/ 前缀，缺失目录自动创建；'
                '也可传 list_files 返回的句柄（此时父目录必须已存在）',
          },
          'name': {'type': 'string', 'description': '新建文件（旧用法）：文件名（含扩展名）'},
          'content': {'type': 'string', 'description': '要写入的完整文件内容'},
          'line_count': {
            'type': 'number',
            'description': '内容的预期行数（可选），用于检测内容是否被意外截断',
          },
          'overwrite': {
            'type': 'boolean',
            'description':
                '同名文件已存在是否覆盖。path 默认 true，parent_path + name 默认 false',
          },
        },
        'required': ['content'],
      },
    ),
    McpToolDefinition(
      name: 'create_directory',
      description: '在指定父目录下新建目录。会触发用户确认。同名目录已存在时直接返回其路径（不报错）。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'parent_path': {
            'type': 'string',
            'description': '父目录路径（相对路径按工作区根目录解析，也可传 list_files 返回的句柄）',
          },
          'name': {'type': 'string', 'description': '新目录名'},
        },
        'required': ['parent_path', 'name'],
      },
    ),
    McpToolDefinition(
      name: 'move',
      description:
          '移动/重命名文件或目录：只传 new_name 为原地改名；传 destination_path 移动到目标父目录下，'
          '可同时改名。原地改名建议传工作区相对路径，跨后端移动不支持。会触发用户确认。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '要移动/重命名的文件或目录路径（相对路径按工作区根目录解析）',
          },
          'destination_path': {
            'type': 'string',
            'description': '目标父目录路径（相对路径按工作区根目录解析）。省略则仅原地改名（需传 new_name）',
          },
          'new_name': {
            'type': 'string',
            'description': '新名称（不含路径）。与 destination_path 至少传一个',
          },
          'overwrite': {
            'type': 'boolean',
            'description': '目标已存在同名时是否覆盖，默认 false',
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'delete_file',
      description:
          '删除文件或目录。会触发用户确认。删除非空目录需显式传 recursive=true（默认 false，防止误删整棵目录树）。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '要删除的文件/目录路径（相对路径按工作区根目录解析）',
          },
          'recursive': {
            'type': 'boolean',
            'description': '删除目录时是否递归删除其内容，默认 false。删除非空目录必须为 true',
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'edit',
      description:
          '在文件中精确查找并替换文本（增量修改首选），支持字面量或正则。会触发用户确认。'
          '编辑前必须先用 read_file 读过目标文件（行范围读也可），未读过会被拒绝。'
          'search 需与文件内容完全一致（含缩进/空白，不含 read_file 的行号前缀；'
          '仅弯引号/行尾空白差异会自动按文件实际文本恢复匹配），'
          'replace 必须与 search 不同。'
          '默认只替换一处：search 命中多处时报错不修改（防改错位置），需在 search 中加上下文使其唯一，'
          '或传 replace_all=true 全部替换；命中 0 处也报错。'
          '支持 edits 数组对同一文件做多处替换（每个元素可单独指定 replace_all），'
          '整体原子生效：任一 edit 失败则文件不会被修改。'
          '文件若在本会话读取后被外部修改会拒绝编辑，需先 read_file 重读。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {'type': 'string', 'description': '目标文件路径（相对路径按工作区根目录解析）'},
          'search': {
            'type': 'string',
            'description': '要查找的文本或正则表达式（与 edits 二选一）',
          },
          'replace': {'type': 'string', 'description': '替换后的文本（与 edits 二选一）'},
          'edits': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'search': {'type': 'string', 'description': '要查找的文本或正则'},
                'replace': {
                  'type': 'string',
                  'description': '替换后的文本（需与 search 不同）',
                },
                'replace_all': {
                  'type': 'boolean',
                  'description': '本条 edit 是否替换所有匹配（省略时沿用顶层 replace_all）',
                },
              },
              'required': ['search', 'replace'],
            },
            'description': '多处替换列表（与 search/replace 二选一），按顺序应用，全成或全不改',
          },
          'is_regex': {
            'type': 'boolean',
            'description': 'search 是否按正则解释，默认 false',
          },
          'replace_all': {
            'type': 'boolean',
            'description':
                '是否替换所有匹配，默认 false（命中多处会报错）；edits 元素可用自己的 replace_all 覆盖',
          },
          'case_sensitive': {
            'type': 'boolean',
            'description': '是否区分大小写，默认 true',
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'preview_html',
      description:
          '在离屏沙箱浏览器里渲染一个 HTML 页面并截图，同时返回控制台报错（行号即源码行号）。'
          '用于写完或改完 HTML 后做视觉自检：截图在智能体模式下以图片随结果返回，'
          '可直接看出布局错位、文字溢出、空白、配色等问题。'
          'path（工作区 HTML 文件）与 html（内联源码）二选一。'
          '页面在断网沙箱中运行：fetch/XHR 被禁止，只能加载内联资源与常见 CDN'
          '（jsdelivr/unpkg/cdnjs/tailwind），相对路径的 CSS/JS/图片不会加载。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': 'HTML 文件路径（与 html 二选一）；相对路径按工作区根目录解析',
          },
          'html': {'type': 'string', 'description': '内联 HTML 源码（与 path 二选一）'},
          'width': {
            'type': 'integer',
            'description':
                '视口宽度（CSS 像素，320–1920），默认 390（手机）；'
                '桌面布局用 1280',
          },
          'full_page': {
            'type': 'boolean',
            'description': '是否截整页（高度封顶 6 倍宽），默认 true；false 只截首屏',
          },
        },
      },
    ),
  ],
  '@aether/knowledge': [
    McpToolDefinition(
      name: 'kb_list',
      description: '列出所有知识库；传入 base_id 时改为列出该库下的条目（文档）。只读操作，无需确认。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'base_id': {
            'type': 'string',
            'description': '知识库 ID（可选）。省略时列出所有知识库；提供时列出该库的条目。',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'kb_search',
      description:
          '在知识库中检索与 query 最相关的内容片段（按库的检索模式走语义/关键词/混合，自动关键词兜底）。'
          '省略 base_id 时跨所有知识库检索并按相似度融合。返回片段含 documentId，可交给 kb_read 取全文。只读。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'query': {'type': 'string', 'description': '检索关键词或问题。'},
          'base_id': {
            'type': 'string',
            'description': '限定检索的知识库 ID（可选）。省略时检索所有知识库。',
          },
          'top_k': {'type': 'number', 'description': '返回的最大片段数（可选，默认 5）。'},
        },
        'required': ['query'],
      },
    ),
    McpToolDefinition(
      name: 'kb_read',
      description:
          '按 base_id + document_id（来自 kb_search 结果的 documentId）读取某个条目的完整正文。只读。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'base_id': {'type': 'string', 'description': '知识库 ID。'},
          'document_id': {
            'type': 'string',
            'description': '条目（文档）ID，即 kb_search 结果里的 documentId。',
          },
        },
        'required': ['base_id', 'document_id'],
      },
    ),
    McpToolDefinition(
      name: 'kb_manage',
      description:
          '管理知识库（写操作，需用户确认）。action=create 建库（可选 embedding_model_key/search_mode）；'
          'action=add_note 向库中加入一条文本笔记；action=add_url 抓取网页转 Markdown 后加入；'
          'action=add_workspace 遍历一个工作区目录，把其中的文本文件逐个加入；'
          'action=delete 删除整个知识库；action=refresh 从已存正文重建整库索引（切块+向量）；'
          'action=retry_embeddings 只补嵌嵌入失败/中断留下的待补切块（比 refresh 轻）。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'description': '操作类型。',
            'enum': [
              'create',
              'add_note',
              'add_url',
              'add_workspace',
              'delete',
              'refresh',
              'retry_embeddings',
            ],
          },
          'name': {'type': 'string', 'description': 'create 时的知识库名称。'},
          'embedding_model_key': {
            'type': 'string',
            'description': 'create 时可选的嵌入模型键（providerId:modelId）。提供后可启用语义检索。',
          },
          'search_mode': {
            'type': 'string',
            'description': 'create 时的检索模式（需配合 embedding_model_key）。',
            'enum': ['keyword', 'vector', 'hybrid'],
          },
          'base_id': {
            'type': 'string',
            'description':
                'add_note / add_url / add_workspace / delete / refresh / '
                'retry_embeddings 的目标知识库 ID。',
          },
          'title': {
            'type': 'string',
            'description': 'add_note 的笔记标题（可选）；add_url 的条目标题（可选，留空用网页标题）。',
          },
          'text': {'type': 'string', 'description': 'add_note 的笔记正文。'},
          'url': {'type': 'string', 'description': 'add_url 要抓取的网页地址。'},
          'workspace_id': {
            'type': 'string',
            'description': 'add_workspace 要摄取的工作区 ID（「最近打开」列表里的工作区）。',
          },
        },
        'required': ['action'],
      },
    ),
  ],
  '@aether/terminal': [
    McpToolDefinition(
      name: 'terminal_execute',
      description:
          '在长驻终端会话里执行一条 shell 命令，返回输出和退出码。默认在与用户共用的'
          '同一个终端里执行（cd、环境变量、venv 等状态跨命令保留）。'
          '智能体模式下每个话题独立管理终端，同一话题里用户手建的终端也可用。'
          '该终端里上一条命令还没结束（超时 / 等输入 / 全屏程序）时，本条命令不会执行也'
          '不会另开终端，而是返回错误：先用 terminal_session 的 output 等待、write 回答'
          '或 interrupt 中断，再重新执行。'
          '长任务可传 background=true，提交后立即返回 sessionId。未指定 session 时新建'
          '独立后台会话，指定时仍占用该会话直至命令结束。'
          '确实需要另一个独立 shell 时传 session 参数（会话名字），不存在会自动新建。'
          '默认目标是内置终端（应用内 Alpine Linux 沙箱）；传 workspace 参数可在'
          ' SSH / Termux 工作区的远端 shell 里执行。'
          '超时不杀命令——命令继续在会话里跑，可用 terminal_session action=output 回看。'
          '后台任务用 action=output 轮询进度（传上次返回的 cursor 作 since 只取新增输出）。'
          '不要用本工具启动 vim / top 等全屏交互程序；优先用非交互参数'
          '（-y / --yes / --no-edit / git -c core.pager=cat 等），避免命令停下来等输入。'
          '结果 waitingInput=true 表示命令疑似在等交互输入（未结束）：看 stdout 尾部'
          '的提示，用 terminal_session action=write 写 stdin 回答（回车确认在末尾带 \\n）；'
          '命令跑飞或不再需要时用 action=interrupt 中断、action=close 关掉会话。'
          '不要执行裸 exit（会结束长驻会话）。执行前会请用户确认。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'command': {'type': 'string', 'description': '要执行的 shell 命令'},
          'session': {
            'type': 'string',
            'description': '目标会话名字或 ID。新名字自动建会话，失效 ID 报错。省略时前台复用默认会话，后台新建独立会话。',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认内置终端沙箱）',
          },
          'cwd': {
            'type': 'string',
            'description': '工作目录（可选；不传时延续会话当前目录，传了则先 cd 过去再执行）',
          },
          'timeout_ms': {
            'type': 'number',
            'description':
                '超时毫秒数（可选，默认 120000，上限 600000；超时不杀命令，'
                '命令继续在会话里跑，可用 terminal_session 回看进度）',
          },
          'background': {
            'type': 'boolean',
            'description':
                '后台执行（可选，默认 false）：命令提交后立即返回不等结果，'
                '适合明确的长任务；用 terminal_session action=output 查进度，'
                'busy=false 且 lastExitCode 非空即已结束（会话在结束前保持占用）',
          },
          'split_stderr': {
            'type': 'boolean',
            'description':
                '分流 stderr（可选，默认 false：终端是 PTY 合流，stderr 混在 '
                'stdout 里）：传 true 时结果的 stderr 字段为真实分流的错误输出；'
                '仅适合非交互命令（交互程序的提示常写 stderr，分流后看不到）',
          },
        },
        'required': ['command'],
      },
    ),
    McpToolDefinition(
      name: 'terminal_session',
      description:
          '管理长驻终端会话（新建会话不在这里：给 terminal_execute 传 session 名字即可自动创建），'
          '用 action 参数区分操作：'
          'list 列出当前可用的终端（sessionId、名称、工作区、是否正忙）。'
          'userInput=true 表示用户正在使用，等用户确认回到提示符再操作；'
          'output 回看会话输出（超时/后台命令查进度；结果带 cursor，下次传 '
          'since=cursor 只取新增输出；busy=false 且 lastExitCode 非空即命令已结束）；'
          'write 往运行中进程写 stdin（交互式输入，如回答 [y/n]、REPL；也可用 keys '
          '发方向键/回车驱动选择器；执行前会请用户确认）；'
          'interrupt 发 Ctrl-C 中断会话里卡住/跑飞的前台命令（会话保活）；'
          'close 关闭不再需要的会话。'
          '空闲会话也会自动回收，用户可在终端页手动关闭。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'action': {
            'type': 'string',
            'enum': ['list', 'output', 'write', 'interrupt', 'close'],
            'description': '操作类型',
          },
          'session_id': {
            'type': 'string',
            'description': '目标会话 ID 或名称（list 以外的 action 必传）',
          },
          'workspace': {
            'type': 'string',
            'description':
                '目标工作区（序号 / ID / 名称，可选；list 传了只列该工作区的会话，'
                '其余 action 传了则限定在该工作区内查找会话）',
          },
          'tail_chars': {
            'type': 'number',
            'description': '返回末尾多少个字符（output 可选，默认 4000）',
          },
          'since': {
            'type': 'number',
            'description':
                '增量游标（output 可选）：传上次 output 返回的 cursor，'
                '只返回自那之后的新增输出（轮询长任务不重复读旧内容）；传了 '
                'since 时忽略 tail_chars',
          },
          'input': {
            'type': 'string',
            'description': '要写入 stdin 的文本（write 与 keys 至少传一个）',
          },
          'keys': {
            'type': 'array',
            'items': {'type': 'string'},
            'description':
                '要发送的特殊按键序列（write 可选，驱动箭头选择器/TUI；支持 '
                'up / down / left / right / enter / tab / space / esc / '
                'backspace / ctrl-c / ctrl-d / ctrl-x / ctrl-z；与 input 同传时先写 input '
                '再发按键，且不自动追加回车）',
          },
          'press_enter': {
            'type': 'boolean',
            'description': '是否在 input 末尾追加回车（write 可选，默认 true；传了 keys 时不追加）',
          },
        },
        'required': ['action'],
      },
    ),
  ],
  '@aether/pptx': [
    McpToolDefinition(
      name: 'pptx_read',
      description:
          '读取工作区里已有的 .pptx/.potx 文件（只读，不写任何文件）：逐页提取'
          '文本/表格/图表数据/演讲者备注，并做包结构自检。format=markdown（默认，'
          '适合总结/问答）或 format=deck（输出 deck.json 骨架，适合把已有 PPT '
          '转成源继续迭代；图片不内嵌、布局为估算值，需要人工调整）。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '要读取的文件路径（工作区相对路径，.pptx 或 .potx）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
          'format': {
            'type': 'string',
            'enum': ['markdown', 'deck'],
            'description': '输出格式：markdown（默认）或 deck（deck.json 骨架）',
            'default': 'markdown',
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_outline',
      description:
          '列出已有 .pptx/.potx 每一页的 shape 清单（只读，不写任何文件）：'
          '给出每个 shape 的 index / kind（sp 文本·pic 图片·graphicFrame '
          '表格图表）/ name / placeholder（title·body·ctrTitle…）/ 当前文本，'
          '外加版式名、图片数、备注。**用 pptx_modify 编辑之前必须先调它**，'
          'set_text 的 {slide, shape} 下标就来自这里。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '要查看的文件路径（工作区相对路径，.pptx 或 .potx）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_modify',
      description:
          '直接编辑已有的 .pptx / .potx 模板（M6），在 OOXML 层原地改包，'
          '**母版/主题/版式/字体全部原样保留**——这是它和 pptx_render 的根本'
          '区别（后者从 deck.json 全新生成，用我们自己的母版）。适用于：'
          '按公司模板填内容、改别人给的 PPT、批量替换文案、加删复制重排页。\n'
          '先用 pptx_outline 拿到 slide/shape 下标，再按 ops 顺序编辑。'
          'ops 依次施加，**增删移动会改变后续下标**，所以下标以「该 op 执行时」'
          '的状态为准（建议从后往前删）。编辑后自动做包结构自检，不通过则不写文件。\n'
          '支持的 op：\n'
          '· set_text {slide, shape, text} 整体替换某个 shape 的文字（\\n 分段，'
          '保留原字体/字号/颜色）\n'
          '· replace_text {find, replace, slide?} 查找替换；省略 slide 则全 deck。'
          '注意只在单个文本 run 内匹配，跨格式拆分的句子匹配不到，整体改写请用 set_text\n'
          '· set_notes {slide, text} 设置演讲者备注（没有备注页会自动新建）\n'
          '· replace_image {slide, image, src} 换图，src 为 http(s) URL 或工作区'
          '路径（PNG/JPEG，≤10MB）；image 为该页第几张图，默认 0\n'
          '· duplicate_slide {slide, at?} 复制页（含备注独立副本），at 省略则插在原页之后\n'
          '· delete_slide {slide} 删页（至少保留一页）\n'
          '· move_slide {from, to} 重排',
      inputSchema: {
        'type': 'object',
        'properties': {
          'path': {
            'type': 'string',
            'description': '要编辑的文件路径（工作区相对路径，.pptx 或 .potx）',
          },
          'ops': {
            'type': 'array',
            'description': '编辑操作数组，按顺序施加',
            'items': {
              'type': 'object',
              'properties': {
                'op': {
                  'type': 'string',
                  'enum': [
                    'set_text',
                    'replace_text',
                    'set_notes',
                    'replace_image',
                    'duplicate_slide',
                    'delete_slide',
                    'move_slide',
                  ],
                  'description': '操作类型',
                },
                'slide': {'type': 'integer', 'description': '幻灯片下标（0 基）'},
                'shape': {
                  'type': 'integer',
                  'description': 'shape 下标（0 基，来自 pptx_outline）',
                },
                'text': {'type': 'string', 'description': '要写入的文字'},
                'find': {'type': 'string', 'description': '查找的文本'},
                'replace': {'type': 'string', 'description': '替换成的文本'},
                'src': {
                  'type': 'string',
                  'description': '图片来源：http(s) URL 或工作区路径',
                },
                'image': {
                  'type': 'integer',
                  'description': '该页第几张图片（0 基，默认 0）',
                },
                'at': {'type': 'integer', 'description': '复制页插入位置（0 基）'},
                'from': {'type': 'integer', 'description': '移动源位置（0 基）'},
                'to': {'type': 'integer', 'description': '移动目标位置（0 基）'},
              },
              'required': ['op'],
            },
          },
          'output': {
            'type': 'string',
            'description':
                '另存路径（.pptx，可选）。省略则原地覆盖 path；'
                'path 是 .potx 模板时必须传，因为模板不能原地改写',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
          'force': {
            'type': 'boolean',
            'description': '包结构自检不通过时仍然写出（默认 false）',
          },
        },
        'required': ['path', 'ops'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_schema',
      description:
          '返回 deck.json 格式的 JSON Schema（只读，不写任何文件）——格式的'
          '单一权威来源，与解析器同步，含别名容错说明（fontSize≡size、'
          'chartType≡chart、text 元素顶层 "text" 简写等）。'
          'pptx_check 报字段/结构错误而不确定正确写法时调它自查。',
      inputSchema: {'type': 'object', 'properties': <String, Object?>{}},
    ),
    McpToolDefinition(
      name: 'pptx_styles',
      description:
          '列出 PPT 视觉风格库（只读，不写任何文件）：内置 12 套 + 工作区'
          '自定义（.aetherlink/deck_styles/<id>.json，同名覆盖内置），返回'
          '每个风格的 id/名称/板块/背景色/强调色/来源。在 deck.json 顶层传 '
          '"style": "<id>" 即可套用：背景/文字色/卡片色/图表配色/字体全部'
          '自动推导，元素可不写颜色；也可传内联风格 JSON 对象自定义。'
          '选风格前先调本工具看目录。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'pptx_check',
      description:
          '校验 deck.json 幻灯片源：运行布局 QA（溢出/密度/字号），'
          '不写任何文件。默认跳过包结构自检（导出时仍自动做），'
          '传 deep=true 可提前完整构建一次 pptx 包自检。'
          '返回结构化报告（errors 必须修正、warnings 酌情优化）。'
          '建议先 check、按报告改源、再 pptx_render 导出。deck.json 格式详见'
          '内置技能「PPT 设计师」。source 与 deck 二选一，已落盘的 deck '
          '优先用 source 引用，不要重发完整 JSON。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'source': {
            'type': 'string',
            'description': '工作区里的 deck 源文件路径（.deck.json 结尾），推荐用它避免重发 deck',
          },
          'deep': {
            'type': 'boolean',
            'description': '是否额外构建 pptx 包做结构自检（较慢，默认 false；导出时恒做）',
            'default': false,
          },
          'deck': {
            'type': 'object',
            'description':
                'deck.json 源对象（也接受 JSON 字符串），不传 source 时用。'
                '顶层：layout(16x9/4x3)、'
                'style(内置或工作区风格 id，或内联风格对象，见 pptx_styles)、title、'
                'slides[]；每页：background(6位hex)、notes(演讲者备注)、'
                'layout(Bento 布局声明：cover/toc/section/end/focus/split/'
                'asymmetric/columns/hierarchy/hero/grid + cards[]，坐标自动计算)、'
                'elements[]（type: text/shape/image/table/chart/infographic，'
                '坐标单位英寸；image 用 data(base64) 或 src(图片 URL/工作区路径，'
                '导出时自动内联)；chart 支持 bar/line/pie/doughnut/area/scatter/'
                'stackedBar/horizontalBar/radar；infographic 支持 progress/kpi/'
                'waffle/timeline/funnel/gauge）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'pptx_draft',
      description:
          '把结构化大纲确定性展开为完整 deck.json 初稿并落盘（.deck.json）：'
          '页型映射、布局选择、卡片分配、叙事节奏（密度交替/章节序号递进/'
          '目录自动生成）全部引擎内置，不用逐字手写 deck。大纲每页只写 '
          'kind(cover/toc/section/content/end)+标题+要点（1-6 条，字符串或 '
          '{title,desc}/{value,label}/{items}/{tags}/{steps} 对象），格式调 '
          'pptx_schema 看 outlineSchema。返回逐页轻量摘要与 QA 报告'
          '（完整 deck 已落盘，需要全量回传时传 echo=true）；'
          '后续修改一律 pptx_edit 增量改，确认后 pptx_render 导出。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'outline': {
            'type': 'object',
            'description':
                '结构化大纲对象（也接受 JSON 字符串）：顶层 title/style/'
                'layout/slides[]，schema 见 pptx_schema 的 outlineSchema',
          },
          'path': {
            'type': 'string',
            'description': '初稿落盘路径（工作区相对路径，必须以 .deck.json 结尾，缺失目录自动创建）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
          'overwrite': {
            'type': 'boolean',
            'description': '目标文件已存在时是否覆盖（默认 false）',
            'default': false,
          },
          'echo': {
            'type': 'boolean',
            'description': '是否在结果里回传完整 deck（默认 false，只回逐页摘要；deck 已落盘）',
            'default': false,
          },
        },
        'required': ['outline', 'path'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_snapshot',
      description:
          '视觉自检：把 deck 的某一页离屏渲染成 PNG 截图（与编辑器预览同一'
          '几何模型），截图以图片消息随结果注入上下文——直接看图检查文字'
          '溢出/遮挡、对比度、留白与对齐，发现问题用 pptx_edit 修。'
          '截图存应用内部目录，不写工作区、免确认。deck 与 source 二选一。'
          '多页自检用 pages（数组或 "all"，单次≤12 页）一次拼成带页码角标的'
          '网格拼图，比逐页单独截图省得多；可疑页再用 page 单页高清复查。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'source': {
            'type': 'string',
            'description': '工作区里的 deck 源文件路径（.deck.json 结尾），推荐用它避免重发 deck',
          },
          'deck': {
            'type': 'object',
            'description': 'deck.json 源对象（也接受 JSON 字符串），不传 source 时用',
          },
          'page': {
            'type': 'integer',
            'description': '要截图的页码（从 1 起，默认 1）；与 pages 二选一',
            'default': 1,
          },
          'pages': {
            'description':
                '多页拼图：页码整数数组（如 [1,2,3]）或 "all"（全部页），'
                '单次最多 12 页；传了就忽略 page',
          },
          'width': {
            'type': 'integer',
            'description':
                '截图宽度像素（480-2560，默认 1280，高度按画布比例）；'
                '多页拼图时是整张拼图的宽度',
            'default': 1280,
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
        },
      },
    ),
    McpToolDefinition(
      name: 'pptx_render',
      description:
          '把 deck.json 源渲染成原生可编辑的 .pptx 文件写入工作区（文本框/形状/'
          '图片/表格/图表都是原生 PowerPoint 对象，不是截图；每页可选 notes '
          '写入演讲者备注）。导出前自动运行 QA 与包结构自检：'
          '有 error 时默认拒绝导出并返回报告（可传 force=true 强制）。'
          '纯 Dart 端上生成、后台 isolate 执行，不依赖任何外部运行时。'
          'source 与 deck 二选一，已落盘的 deck 优先用 source 引用。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'source': {
            'type': 'string',
            'description': '工作区里的 deck 源文件路径（.deck.json 结尾），推荐用它避免重发 deck',
          },
          'deck': {
            'type': 'object',
            'description':
                'deck.json 源对象（也接受 JSON 字符串），不传 source 时用，格式同 pptx_check',
          },
          'path': {
            'type': 'string',
            'description': '输出文件路径（工作区相对路径，必须以 .pptx 结尾，缺失目录自动创建）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
          'preview': {
            'type': 'boolean',
            'description': '是否同时导出同名 .preview.html 预览文件（默认 false）',
            'default': false,
          },
          'force': {
            'type': 'boolean',
            'description': 'QA 有 error 时仍强制导出（默认 false）',
            'default': false,
          },
        },
        'required': ['path'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_edit',
      description:
          '增量编辑：以工作区里的 .deck.json 为源应用编辑操作（只改一页/'
          '一个元素，不用重发完整 deck），QA 通过后写回源文件；传 export '
          '可同时重导出 .pptx（允许覆盖旧导出）。引用已有页/元素的 '
          'index/slide/from 既接受从 0 起的位置下标，也接受字符串 id'
          '（匹配条目的 "id" 字段，pptx_draft 会自动给每页编 s1、s2 …）；'
          '多条 ops 涉及增删页时优先用 id 寻址，避免下标连环错位。'
          '传 dry_run=true 只预演 ops 并返回 QA，不写回不导出。'
          '适合 pptx_render + 同名 .deck.json 落盘后的后续迭代。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'source': {
            'type': 'string',
            'description': 'deck 源文件路径（工作区内，必须以 .deck.json 结尾且已存在）',
          },
          'ops': {
            'type': 'array',
            'description':
                '按顺序应用的操作数组。每项：{op: set_meta(title/style/layout) | '
                'set_slide(index, slide) | insert_slide(index?, slide) | '
                'remove_slide(index) | move_slide(from, to) | '
                'set_element(slide, index, element) | '
                'append_element(slide, element) | '
                'remove_element(slide, index)}；引用已有条目的 index/slide/'
                'from 可传从 0 起的整数或字符串 id（推荐），插入位置'
                '（insert_slide.index、move_slide.to）仅整数',
            'items': {'type': 'object'},
          },
          'export': {
            'type': 'string',
            'description': '可选：同时重导出的 .pptx 路径（已存在则覆盖）',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
          'force': {
            'type': 'boolean',
            'description': 'QA 有 error 时仍强制写回/导出（默认 false）',
            'default': false,
          },
          'dry_run': {
            'type': 'boolean',
            'description': '只预演 ops 并返回 QA 报告，不写回源文件、不导出（默认 false）',
            'default': false,
          },
        },
        'required': ['source', 'ops'],
      },
    ),
    McpToolDefinition(
      name: 'pptx_illustrate',
      description:
          'AI 配图：用已配置的图像生成模型把 prompt 生成为图片并保存到工作区，'
          '之后在 deck.json 的 image 元素里用 "src": "<路径>" 引用。'
          '没有配置任何图像生成模型时返回错误（此时降级为色块/形状装饰）。'
          '配图 prompt 建议贴合所选风格（见 pptx_styles）。',
      inputSchema: {
        'type': 'object',
        'properties': {
          'prompt': {
            'type': 'string',
            'description': '配图描述（建议含风格关键词、构图、配色，避免要求文字入图）',
          },
          'path': {
            'type': 'string',
            'description': '保存路径（工作区相对路径，以 .png/.jpg/.jpeg 结尾，已存在则覆盖）',
          },
          'model': {
            'type': 'string',
            'description': '可选：指定图像生成模型（id 或名称）；默认用第一个可用的图像模型',
          },
          'workspace': {
            'type': 'string',
            'description': '目标工作区（序号 / ID / 名称，可选；默认第一个工作区）',
          },
        },
        'required': ['prompt', 'path'],
      },
    ),
  ],
};

/// Whether [serverName] is a built-in server whose tools can be executed
/// locally (pure computation or simple HTTP — no native plugin needed).
const Set<String> kLocallyRunnableBuiltins = {
  '@aether/calculator',
  '@aether/time',
  '@aether/searxng',
  '@aether/fetch',
  '@aether/browser',
  '@aether/metaso-search',
  '@aether/grok-search',
};

/// Servers that run in-process but need Riverpod [Ref] (settings assistant,
/// file editor — both reach app state/providers).
const Set<String> kRefDependentBuiltins = {
  '@aether/settings',
  '@aether/file-editor',
  '@aether/knowledge',
  '@aether/terminal',
  '@aether/pptx',
};

/// The tools a built-in MCP server exposes, or an empty list for servers
/// without a static catalog (e.g. external servers, discovered at connect time).
List<McpToolDefinition> builtinToolsFor(String serverName) =>
    kBuiltinMcpTools[serverName] ?? const [];
