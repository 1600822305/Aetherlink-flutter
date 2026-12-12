/// 由引擎在事件落库后附加的调用身份。仅随本次调用传递，不进入模型参数。
typedef ToolInvocation = ({String workspaceId, String taskId, String eventId});
