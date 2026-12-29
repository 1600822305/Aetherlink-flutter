/// App-level composition seam exposing the settings-owned MCP management use
/// cases to the `manage_mcp` tool.
///
/// `lib/shared/mcp_tools` 是跨 feature 的内置工具目录，按项目约定不直接
/// import 某个 feature 的 `application`；管理用例（定位目标、校验、一次提交、
/// 结构化错误）由 settings 拥有，这里在组合根把它重新导出给工具层。
library;

export 'package:aetherlink_flutter/features/settings/application/mcp_management_service.dart'
    show McpManagementService;
export 'package:aetherlink_flutter/features/settings/application/mcp_servers_controller.dart'
    show
        McpConfigConflictException,
        McpNameConflictException,
        McpReconcileException;
