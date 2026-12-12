// 工作区长驻会话池 — 内置终端的会话池抽象（exec 超时后台继续跑 +
// tailOutput 回看）上移到 WorkspaceBackend 层：任何 canExec 的后端（内置
// 终端 / SSH / Termux）都能开长驻 shell 会话，AI 工具（@aether/terminal 的
// terminal_session_*）据此在远端也能跑后台长任务。
//
// 交互式终端页不走这里（那是用户自己的会话，生命周期由页面管理）。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';
import 'package:aetherlink_flutter/features/workspace/domain/workspace_session_protocol.dart';
import 'package:aetherlink_flutter/shared/domain/terminal_output_buffer.dart';
import 'package:aetherlink_flutter/shared/domain/tool_invocation.dart';

part 'workspace_session_execution.dart';
part 'workspace_session_pool.g.dart';

/// 会话空闲多久后自动释放进程（无任务 N 分钟后自动释放）。
const Duration kSessionIdleTimeout = Duration(minutes: 10);

/// 已不再限制会话数量；保留常量仅为兼容旧引用。
@Deprecated('会话数量不再设上限')
const int kMaxPooledSessions = 1 << 20;

/// 无终端视图接入时会话 PTY 的默认尺寸；接入视图后按视图实际尺寸同步。
/// 原 200 列：手机上打开回放历史时整屏断行错位。120 列兼顾 AI 读输出
/// 的可读性（表格 / 进度条不过窄）与回放观感。
const int kDefaultSessionColumns = 120;
const int kDefaultSessionRows = 40;

/// 单个会话保留的输出回看缓冲上限（字符）。
const int kSessionBufferLimit = 200 * 1024;

/// exec 期间输出静默多久后才尝试判定「在等交互输入」：静默 +
/// 尾部像交互提示双条件同时满足才提前返回，避免把慢命令误判。
const Duration kInteractiveSilenceThreshold = Duration(seconds: 10);

/// 中断（Ctrl-C）后等 shell 回到提示符的上限：期间会话保持 busy，
/// 避免下一条命令被仍在收尾的旧进程（如 npm install）当 stdin 吃掉。
const Duration kInterruptSettleTimeout = Duration(seconds: 2);

/// 工作区后端配置指纹：这些字段任一变化，旧会话就跑在错误的地方。
/// 名称不算（改名不应杀会话）。
String workspaceConfigKey({
  required String backendType,
  required String root,
  String? connectionId,
  String? scope,
  bool isolatedHome = false,
}) => '$backendType|${connectionId ?? ''}|$root|${scope ?? ''}|$isolatedHome';

/// 会话创建者：AI 工具建的会话 vs 用户在工作台 / 终端页手动新建的会话。
/// 创建者与当前命令的执行者可能不同。
enum SessionOwner { ai, user }

enum SessionPurpose { foreground, background, hook }

enum SessionRecovery { none, confirming, unknown }

/// Thrown by session operations with a user-facing message.
class WorkspaceSessionException implements Exception {
  const WorkspaceSessionException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 在长驻会话里跑一条命令的结果。输出为 PTY 合并流（stdout+stderr+回显）。
class WorkspaceSessionExecResult {
  const WorkspaceSessionExecResult({
    required this.output,
    required this.exitCode,
    this.timedOut = false,
    this.canceled = false,
    this.waitingInput = false,
    this.background = false,
    this.fullScreen = false,
    this.stderr,
  });

  final String output;

  /// 命令退出码；超时 / 被中断（命令可能仍在收尾）时为 null。
  final int? exitCode;
  final bool timedOut;

  /// 提交前取消，或运行中已请求中断。会话能否复用由 busy 决定。
  final bool canceled;

  /// 命令疑似在等交互输入（自动检测或用户手动标记）：命令未结束、
  /// 仍在前台跑，可用 [PooledWorkspaceSession.writeInput] 写 stdin 回答。
  final bool waitingInput;

  /// 主动后台执行：命令已提交到会话里跑，调用立即返回（不等结果），
  /// 结束后退出码可由 [PooledWorkspaceSession.lastExitCode] 查到。
  final bool background;

  /// 等交互的原因是前台跑着全屏 TUI（仍在备用屏），需按键退出该程序。
  final bool fullScreen;

  /// splitStderr 模式下分流出的 stderr；合流模式为 null。
  final String? stderr;
}

typedef SessionViewChunk = ({
  String data,
  int endCursor,
  String? executionId,
  Object? responder,
});

/// 池内一个长驻 shell 会话。
class PooledWorkspaceSession {
  PooledWorkspaceSession._({
    required this.id,
    required this.name,
    required this.workspaceLabel,
    required this.workspaceId,
    required this.taskId,
    required this.purpose,
    required WorkspaceShellSession shell,
    this.owner = SessionOwner.ai,
    required void Function() onClosed,
    required void Function()? onExecutionChanged,
  }) : _onExecutionChanged = onExecutionChanged,
       _onClosed = onClosed,
       _shell = shell,
       createdAt = DateTime.now(),
       lastUsedAt = DateTime.now() {
    // cast 到 List<int>：Utf8Decoder 的 StreamTransformer 反化是
    // <List<int>, String>，Stream<Uint8List>.transform 在运行时泛型检查下
    // 会直接抛 type error。
    _outputSub = shell.output
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          _append,
          onDone: _onOutputDone,
          onError: (Object error) => _onOutputDone(),
        );
    unawaited(
      shell.done.then<void>(
        (_) => _onShellDone(),
        onError: (Object error) => _onShellDone(),
      ),
    );
  }

  final String id;
  final String name;

  /// 会话所属工作区的展示名（内置终端会话为「内置终端」）。
  final String workspaceLabel;

  /// 会话所属工作区的 ID；未锚定工作区（裸后端默认池）时为 null。
  /// 双作用域设计稿 §3.1：会话按工作区隔离的过滤键。
  final String? workspaceId;

  /// 会话创建者（见 [SessionOwner]）。
  final SessionOwner owner;
  final String? taskId;
  final SessionPurpose purpose;

  bool belongsTo(String? task, String? workspace) =>
      alive &&
      taskId == task &&
      workspaceId == workspace &&
      purpose != SessionPurpose.hook;

  final DateTime createdAt;
  DateTime lastUsedAt;

  /// 当前接入的终端视图数（工作台 tab / 终端页）。>0 时空闲回收跳过它：
  /// 用户开着视图围观时会话不该被 10 分钟回收掉。
  int _viewers = 0;
  bool get hasViewers => _viewers > 0;

  // 最后激活的主视图独占 PTY。弹层退出时恢复下方仍可见的主视图。
  final Map<Object, (int, int)?> _activeViewers = {};
  Object? get _responder => _activeViewers.keys.lastOrNull;
  bool isActiveViewer(Object viewer) => identical(viewer, _responder);

  void addViewer([Object? viewer]) {
    _viewers++;
    lastUsedAt = DateTime.now();
  }

  void removeViewer([Object? viewer]) {
    if (_viewers > 0) _viewers--;
    if (viewer != null) deactivateViewer(viewer);
    lastUsedAt = DateTime.now();
  }

  void activateViewer(Object viewer) {
    final size = _activeViewers.remove(viewer);
    _activeViewers[viewer] = size;
    if (size != null) resize(size.$1, size.$2);
  }

  void deactivateViewer(Object viewer) {
    final wasActive = isActiveViewer(viewer);
    _activeViewers.remove(viewer);
    final size = _activeViewers[_responder];
    if (wasActive && size != null) resize(size.$1, size.$2);
  }

  void resizeFor(Object viewer, int columns, int rows) {
    if (columns <= 0 || rows <= 0 || !_activeViewers.containsKey(viewer)) {
      return;
    }
    _activeViewers[viewer] = (columns, rows);
    if (isActiveViewer(viewer)) resize(columns, rows);
  }

  void writeReply(String data) {
    if (!_alive) return;
    try {
      _shell.write(utf8.encode(data));
    } catch (_) {
      _onOutputDone();
    }
  }

  final WorkspaceShellSession _shell;
  StreamSubscription<String>? _outputSub;
  final StringBuffer _buffer = StringBuffer();
  final SentinelDisplayFilter _displayFilter = SentinelDisplayFilter();

  /// 显示流：已滤掉哨兵行，供终端页联动 / 回看缓冲。
  final _chunks = StreamController<SessionViewChunk>.broadcast();
  Stream<SessionViewChunk> get viewChunks => _chunks.stream;

  final void Function()? _onExecutionChanged;
  ToolInvocation? get invocation => _execution?.invocation;
  String? get executionId => _execution?.id;
  int get executionGeneration => _executionSequence;
  int get executionStartOffset => _execution?.startOffset ?? outputCursor;
  DateTime? get executionStartedAt => _execution?.startedAt;
  bool get canMarkWaiting => _execution?.isWaitingForResult ?? false;

  _SessionExecution? _execution;
  int _executionSequence = 0;
  final recovery = ValueNotifier(SessionRecovery.none);
  bool get isRecoveryUnknown => recovery.value == SessionRecovery.unknown;
  bool _keepAliveExpired = false;
  bool get needsKeepAlive => alive && busy && !_keepAliveExpired;

  final ValueNotifier<bool> aliveListenable = ValueNotifier<bool>(true);
  bool get _alive => aliveListenable.value;
  set _alive(bool value) => aliveListenable.value = value;

  /// busy 变化可监听（终端页的 AI 会话状态条据此实时刷新）。
  final ValueNotifier<bool> busyListenable = ValueNotifier<bool>(false);

  bool get alive => _alive;
  bool get busy => busyListenable.value;
  set _busy(bool value) {
    if (busyListenable.value == value) return;
    busyListenable.value = value;
    WorkspaceSessionPoolManager.busyChanges.value++;
    _onExecutionChanged?.call();
  }

  /// 最近一条已结束命令的退出码（含超时/后台提交后才结束的）；
  /// 从未跑完过命令时为 null。配合 busy 可查后台命令是否结束。
  int? lastExitCode;

  /// 命令原文仅用于展示。
  String? get currentCommand => _execution?.command;

  /// 回看缓冲开头在全量输出流中的偏移（截断丢弃的部分），
  /// 用于增量游标：cursor = _streamBase + 缓冲长度，单调递增。
  int _streamBase = 0;
  final _historyCut = TerminalEscapeBoundary();

  /// 当前输出流游标；下次用 [outputSince] 传回可只取新增输出。
  int get outputCursor => _streamBase + _buffer.length;

  // 用户直接在 Shell 提示符输入后，无法仅凭回车或静默区分 REPL 和空闲 Shell。
  final userInput = ValueNotifier(false);
  bool get hasUserInput => userInput.value;
  bool _pendingLine = false;
  bool get isUserTyping => _pendingLine;
  int _inputRevision = 0;
  String get confirmationId =>
      '${executionId ?? 'idle'}:$_executionSequence:$_inputRevision';

  bool confirmPrompt(String expected) {
    if (!alive ||
        busy ||
        expected != confirmationId ||
        !hasUserInput ||
        isUserTyping) {
      return false;
    }
    _inputRevision++;
    userInput.value = false;
    lastUsedAt = DateTime.now();
    _onExecutionChanged?.call();
    return true;
  }

  void checkToolAccess(ToolInvocation? caller) {
    if (!_alive ||
        taskId != caller?.taskId ||
        (caller != null &&
            (caller.workspaceId != workspaceId ||
                caller.taskId.isEmpty ||
                caller.eventId.isEmpty))) {
      throw const WorkspaceSessionException('终端不属于当前会话或已关闭');
    }
    if (hasUserInput) {
      throw const WorkspaceSessionException(
        '用户正在使用此终端，未发送任何输入。请等待用户确认已回到 Shell 提示符，或另选会话。',
      );
    }
  }

  int _columns = kDefaultSessionColumns;
  int _rows = kDefaultSessionRows;

  bool markWaitingInput() => _execution?.markWaitingInput() ?? false;

  /// 实时输出流（PTY 合并流，含 ANSI 序列，已滤掉哨兵行），供终端页联动渲染。
  Stream<String> get chunks => viewChunks.map((chunk) => chunk.data);

  static const _truncation = '\x1b[0m…（缓冲已截断，更早输出已丢弃）\r\n';

  /// 当前回看缓冲的全量快照（含 ANSI 序列），供终端页接入时回放历史。
  String snapshot() =>
      _streamBase == 0 ? _buffer.toString() : '$_truncation$_buffer';

  /// 回看缓冲的尾部 [tail] 个字符。
  String tailOutput([int tail = 4000]) {
    final text = _buffer.toString();
    if (tail <= 0) return '';
    if (tail >= text.length) return snapshot();
    return text.substring(terminalSafeStart(text, text.length - tail));
  }

  /// 自游标 [since]（上次返回的 [outputCursor]）以来的新增输出。
  /// [since] 早于缓冲开头（头部已被截断丢弃）时从缓冲开头返。
  ({String output, int cursor}) outputSince(int since) {
    final text = _buffer.toString();
    final cursor = _streamBase + text.length;
    if (since < _streamBase && _streamBase > 0) {
      return (output: snapshot(), cursor: cursor);
    }
    final start = (since - _streamBase).clamp(0, text.length);
    return (output: text.substring(start), cursor: cursor);
  }

  /// 向会话发 Ctrl-C（SIGINT）中断当前前台命令，会话本身保活。
  /// 命令响应 SIGINT 退出后 shell 回到提示符，哨兵（若仍在同一命令
  /// 列表里）会随之打印，busy 自然释放。
  void interrupt() {
    if (!_alive) {
      throw const WorkspaceSessionException('会话已结束');
    }
    lastUsedAt = DateTime.now();
    if (_execution?.isInterrupting == true) return;
    try {
      _shell.write(const [0x03]);
      _execution?.interrupt();
    } catch (_) {
      _onOutputDone();
      throw const WorkspaceSessionException('无法发送中断，终端连接已失效');
    }
  }

  /// 显示过滤扣住尾巴（疑似哨兵前缀 / 回显屏蔽期）时的限时放行定时器。
  Timer? _displayFlushTimer;

  void _append(String chunk) {
    _emitVisible(_displayFilter.feed(chunk));
    _scheduleDisplayFlush();
    _execution?.add(chunk);
  }

  void _scheduleDisplayFlush() {
    if (!_displayFilter.hasPending || _displayFlushTimer != null) return;
    _displayFlushTimer = Timer(kDisplayHoldFlush, () {
      _displayFlushTimer = null;
      if (!_alive) return;
      _emitVisible(_displayFilter.flush());
      _scheduleDisplayFlush();
    });
  }

  void _emitVisible(String visible) {
    if (visible.isEmpty) return;
    // 上次截断可能落入尚未收到终止符的 OSC，后续残片只推进游标。
    final skip = _historyCut.isPlain ? 0 : _historyCut.safeStart(visible, 0);
    _streamBase += skip;
    _buffer.write(visible.substring(skip));
    if (_buffer.length > kSessionBufferLimit) {
      final text = _buffer.toString();
      // 提示只在读取过期游标时补入，不占用真实输出的偏移。
      final cut = _historyCut.safeStart(
        text,
        text.length - kSessionBufferLimit ~/ 2,
      );
      _streamBase += cut;
      _buffer
        ..clear()
        ..write(text.substring(cut));
    }
    if (!_chunks.isClosed) {
      _chunks.add((
        data: visible,
        endCursor: outputCursor,
        executionId: executionId,
        responder: _responder,
      ));
    }
  }

  /// 在本会话里跑 [command]，等哨兵回来或超时。超时不杀会话——命令继续在
  /// 后台跑，之后可用 [tailOutput] 回看。[onOutput] 提供时每到一块输出即
  /// 回调（实时输出）；[cancelSignal] 完成时向会话发 Ctrl-C 中断当前命令
  /// （会话保活），结果 `canceled = true`。
  ///
  /// [background] 为 true 时命令提交后立即返回（background = true，
  /// 不等结果），会话保持 busy 直到哨兵回来；结果通过 [outputSince] /
  /// [tailOutput] 回看，退出码落在 [lastExitCode]。
  ///
  /// [splitStderr] 为 true 时（仅适合非交互命令）stderr 分流到结果的
  /// stderr 字段，见 [buildSentinelInput]。
  Future<WorkspaceSessionExecResult> exec(
    String command, {
    Duration timeout = const Duration(seconds: 120),
    Future<void>? cancelSignal,
    void Function(String chunk)? onOutput,
    bool background = false,
    bool splitStderr = false,
    ToolInvocation? invocation,
    bool Function()? isCanceled,
  }) async {
    _SessionExecution? submitted;
    var cancelRequested = false;
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {
          cancelRequested = true;
          final execution = submitted;
          if (execution != null &&
              identical(_execution, execution) &&
              execution.isWaitingForResult &&
              _alive) {
            try {
              interrupt();
            } on WorkspaceSessionException {
              // 通道失效会统一收尾，并通知仍在等待结果的调用方。
            }
          }
        }),
      );
      // 兼容只有 Future 的调用方，先消费在连接期间已完成的取消信号。
      await Future<void>.value();
    }
    if (cancelRequested || isCanceled?.call() == true) {
      return const WorkspaceSessionExecResult(
        output: '',
        exitCode: null,
        canceled: true,
      );
    }
    if (!_alive) {
      throw const WorkspaceSessionException('会话已结束，请新建会话');
    }
    checkToolAccess(invocation);
    if (isRecoveryUnknown) {
      throw const WorkspaceSessionException(
        '中断后未能确认终端已恢复，本条命令没有执行。请查看输出或关闭并重建会话。',
      );
    }
    if (busy) {
      throw WorkspaceSessionException(
        '上一条命令还在该会话前台运行（${currentCommand ?? '未知命令'}），'
        '本条命令没有执行。下一步：terminal_session action=output 看进度并继续等；'
        '它在等输入就 action=write 回答；不需要了就 action=interrupt 中断，'
        '之后再重新执行本条命令。长任务请用 background=true。',
      );
    }
    _emitVisible(_displayFilter.flush());
    final execution = _SessionExecution(
      this,
      command,
      onOutput,
      ++_executionSequence,
      invocation,
    );
    _execution = submitted = execution;
    lastUsedAt = DateTime.now();
    lastExitCode = null;
    try {
      _displayFilter.beginEcho(command, splitStderr: splitStderr);
      _shell.write(
        utf8.encode(
          buildSentinelInput(
            command,
            execution.nonce,
            splitStderr: splitStderr,
          ),
        ),
      );
      execution.start(timeout, background, splitStderr);
      _busy = true;
    } catch (error, stack) {
      execution._reply.completeError(error, stack);
      _onOutputDone();
    }
    return execution._reply.future;
  }

  void _finishExecution(_SessionExecution execution, {int? exitCode}) {
    if (!identical(_execution, execution)) return;
    _execution = null;
    execution.dispose();
    lastExitCode = exitCode;
    lastUsedAt = DateTime.now();
    _keepAliveExpired = false;
    recovery.value = SessionRecovery.none;
    _busy = false;
  }

  void _expireUnknown(_SessionExecution execution) {
    if (!identical(_execution, execution)) return;
    _keepAliveExpired = true;
    WorkspaceSessionPoolManager.busyChanges.value++;
    if (!hasViewers && !hasUserInput) _closeInBackground();
  }

  /// 往会话的运行中进程写 stdin（交互式程序输入，设计稿 §3.4）。
  /// 不自动追加换行，需要回车确认时由调用方在 [data] 末尾带 `\n`。
  /// 含 Ctrl-C 时按中断处理，收尾正在等哨兵的 exec（见 [interrupt]）。
  void writeInput(String data) {
    if (!_alive) {
      throw const WorkspaceSessionException('会话已结束，请新建会话');
    }
    lastUsedAt = DateTime.now();
    _shell.write(utf8.encode(data));
    if (data.contains('\x03')) _execution?.interrupt();
  }

  /// 同一终端允许人机交互。运行中回答直接交给该执行，空闲时保护用户的输入。
  void writeUserInput(String data) {
    if (data.isEmpty) return;
    writeInput(data);
    _inputRevision++;
    if (busy) return;
    final end = data.lastIndexOf(RegExp('[\r\n\x03\x15]'));
    _pendingLine = end < data.length - 1;
    if (!hasUserInput) {
      userInput.value = true;
      _onExecutionChanged?.call();
    }
  }

  /// 同步 PTY 窗口尺寸（终端视图布局变化时调用）；尺寸未变或会话已结束时忽略。
  void resize(int columns, int rows) {
    if (!_alive || columns <= 0 || rows <= 0) return;
    if (columns == _columns && rows == _rows) return;
    _columns = columns;
    _rows = rows;
    _shell.resize(columns, rows);
  }

  Future<void> closeAndWait() async {
    await close();
    await _shell.done;
  }

  Future<void>? _closing;
  final void Function() _onClosed;

  bool _shellExited = false;

  void _onShellDone() {
    _shellExited = true;
    if (_closing != null) return;
    // shell.done 可能早于异步输出流的最后几块。先让已排队的哨兵通过解码器。
    _alive = false;
    Timer.run(_onOutputDone);
  }

  void _onOutputDone() {
    if (_closing != null) return;
    // 输出通道失效时底层进程可能仍存活。正常退出由 shell.done 确认。
    _closeInBackground();
  }

  void _closeInBackground() {
    unawaited(
      close().catchError((Object error) {
        debugPrint('终端关闭失败：$error');
      }),
    );
  }

  Future<void> close() {
    final existing = _closing;
    if (existing != null) return existing;
    final closed = Completer<void>();
    _closing = closed.future;
    _alive = false;
    _displayFlushTimer?.cancel();
    _onClosed();
    final execution = _execution;
    if (execution != null) _finishExecution(execution);
    closed.complete(_disposeResources());
    return closed.future;
  }

  Future<void> _disposeResources() async {
    try {
      await _outputSub?.cancel();
    } finally {
      _outputSub = null;
      unawaited(_chunks.close());
      if (!_shellExited) await _shell.close();
    }
  }
}

/// 后台任务会话名前缀：background=true 且未指定 session 的命令各自跑在
/// 这样的独立会话里（Claude Code run_in_background 模型），不占用共用终端。
const String kBackgroundSessionPrefix = 'bg-';

/// 同一任务的并发调用共享连接，只有全部调用都已取消才放弃新 Shell。
class _PendingSession {
  final List<bool Function()?> waiters = [];
  late final Future<PooledWorkspaceSession> future;
  bool get abandoned => waiters.every((check) => check?.call() == true);
}

/// 同一工作区内按智能体会话分池。未绑定任务的普通聊天另用一池。
class WorkspaceSessionPool {
  WorkspaceSessionPool(
    this._backend, {
    required String Function() nextId,
    this.workspaceLabel = '',
    this.workspaceId,
    this.taskId,
    this.configKey,
    void Function()? onChanged,
    void Function()? onExecutionChanged,
  }) : _nextId = nextId,
       _onExecutionChanged = onExecutionChanged,
       _onChanged = onChanged;

  final WorkspaceBackend _backend;
  final String Function() _nextId;

  /// 会话集合变化（新建 / 关闭 / 回收）时通知，供终端页联动刷新。
  final void Function()? _onChanged;
  final void Function()? _onExecutionChanged;

  /// 池所属工作区的展示名，赋给新建的会话（工作区改名后由管理器更新）。
  String workspaceLabel;

  /// 建池时工作区的后端配置指纹（类型 / 连接 / 根目录 / 作用域 / 独立 HOME）。
  /// 管理器发现指纹变了就关掉旧池重建，避免改了 SSH 主机或根目录后
  /// 命令仍跑在旧地方。
  final String? configKey;

  /// 池所属工作区的 ID（双作用域设计稿 §3.1）；裸后端默认池为 null。
  final String? workspaceId;

  final String? taskId;

  /// 池对应的后端（管理器按后端类型批量关会话用，如清理内置终端）。
  WorkspaceBackend get backend => _backend;

  final Map<String, PooledWorkspaceSession> _sessions = {};
  Timer? _reaper;
  int _generation = 0;
  bool _retired = false;
  final Map<String?, _PendingSession> _creating = {};

  List<PooledWorkspaceSession> list() {
    return _sessions.values.toList();
  }

  PooledWorkspaceSession? find(String id) {
    return _sessions[id];
  }

  void _checkCanceled(bool Function()? isCanceled) {
    if (isCanceled?.call() == true) {
      throw const WorkspaceSessionException('提交前已取消，命令未执行');
    }
  }

  /// [greeting] 非空时在环境注入后写入（内置终端的 PS1 + 横幅，与用户
  /// 终端 tab 一致，终端页联动围观时观感相同）。
  Future<PooledWorkspaceSession> create({
    String? name,
    String? workingDirectory,
    Map<String, String> environment = const {},
    String? greeting,
    SessionOwner owner = SessionOwner.ai,
    SessionPurpose purpose = SessionPurpose.foreground,
    bool Function()? isCanceled,
  }) async {
    _checkCanceled(isCanceled);
    if (_retired) throw const WorkspaceSessionException('终端池已失效');
    final generation = _generation;
    final shell = await _backend.startShell(
      columns: kDefaultSessionColumns,
      rows: kDefaultSessionRows,
      workingDirectory: workingDirectory,
    );
    try {
      _checkCanceled(isCanceled);
      if (generation != _generation) {
        throw const WorkspaceSessionException('连接期间会话池已关闭，命令未执行');
      }
      if (environment.isNotEmpty) {
        shell.write(utf8.encode(buildSessionEnvSetup(environment)));
      }
      if (greeting != null && greeting.isNotEmpty) {
        shell.write(utf8.encode(greeting));
      }
    } catch (_) {
      await shell.close();
      rethrow;
    }
    final id = _nextId();
    final session = PooledWorkspaceSession._(
      id: id,
      name: (name == null || name.trim().isEmpty) ? id : name.trim(),
      workspaceLabel: workspaceLabel,
      workspaceId: workspaceId,
      taskId: taskId,
      purpose: purpose,
      shell: shell,
      onClosed: () => _remove(id),
      onExecutionChanged: _onExecutionChanged,
      owner: owner,
    );
    _sessions[id] = session;
    _ensureReaper();
    _onChanged?.call();
    return session;
  }

  /// 前台终端按建立顺序复用，无论由人还是 AI 新建。指定名称时仅匹配该名称。
  Future<PooledWorkspaceSession> acquireDefault({
    String? name,
    String? workingDirectory,
    Map<String, String> environment = const {},
    String? greeting,
    bool Function()? isCanceled,
  }) async {
    _checkCanceled(isCanceled);
    for (final session in _sessions.values) {
      if (session.alive &&
          session.purpose == SessionPurpose.foreground &&
          (name == null || session.name == name)) {
        return session;
      }
    }
    var pending = _creating[name];
    if (pending == null) {
      final created = _PendingSession();
      _creating[name] = pending = created;
      created.waiters.add(isCanceled);
      created.future =
          create(
            name: name,
            workingDirectory: workingDirectory,
            environment: environment,
            greeting: greeting,
            isCanceled: () => created.abandoned,
          ).whenComplete(() {
            if (identical(_creating[name], created)) _creating.remove(name);
          });
    } else {
      pending.waiters.add(isCanceled);
    }
    final session = await pending.future;
    _checkCanceled(isCanceled);
    return session;
  }

  void _remove(String id) {
    if (_sessions.remove(id) == null) return;
    if (_sessions.isEmpty) _stopReaper();
    _onChanged?.call();
  }

  Future<bool> close(String id) async {
    final session = _sessions[id];
    if (session == null) return false;
    await session.close();
    return true;
  }

  Future<void> closeAll({bool retire = false, bool waitForExit = false}) async {
    if (retire) _retired = true;
    _generation++;
    _creating.clear();
    final sessions = _sessions.values.toList();
    _sessions.clear();
    _stopReaper();
    await Future.wait(
      sessions.map((s) => waitForExit ? s.closeAndWait() : s.close()),
    );
  }

  void _ensureReaper() {
    _reaper ??= Timer.periodic(const Duration(minutes: 1), (_) {
      final now = DateTime.now();
      final expired = _sessions.values
          .where(
            (s) =>
                (!s.busy || s._keepAliveExpired) &&
                !s.hasViewers &&
                !s.hasUserInput &&
                now.difference(s.lastUsedAt) > kSessionIdleTimeout,
          )
          .map((s) => s.id)
          .toList();
      for (final id in expired) {
        _sessions[id]?._closeInBackground();
      }
    });
  }

  void _stopReaper() {
    _reaper?.cancel();
    _reaper = null;
  }
}

/// 同一工作区共享后端连接，每个任务单独持有终端池。
class WorkspaceSessionPoolManager extends ChangeNotifier {
  /// 任一会话 busy 变化时 +1（终端后台保持运行据此判断 AI 命令是否在跑）。
  static final ValueNotifier<int> busyChanges = ValueNotifier(0);

  // 会话集合变化与执行变化分开，避免每次命令切换都刷新工作区管理页面。
  final ValueNotifier<int> executionChanges = ValueNotifier(0);

  final Map<(Object, String?), WorkspaceSessionPool> _pools = {};
  final Map<String, String?> _bindings = {};
  final Set<String> _deleted = {};
  final Map<String, int> _versions = {};
  final Map<String, Future<void>> _closingTasks = {};

  bool acceptsTask(String taskId, String workspaceId) =>
      taskId.isNotEmpty &&
      workspaceId.isNotEmpty &&
      !_deleted.contains(taskId) &&
      (!_bindings.containsKey(taskId) || _bindings[taskId] == workspaceId);

  /// 在首个 await 前捕获，改绑后即使再次切回原工作区也不能接受迟到的提交。
  bool Function() taskGuard(String taskId, String workspaceId) {
    final version = _versions[taskId];
    return () =>
        version == _versions[taskId] && acceptsTask(taskId, workspaceId);
  }

  List<PooledWorkspaceSession> taskSessions(String taskId, String workspaceId) {
    if (!acceptsTask(taskId, workspaceId)) return const [];
    final pool = _pools[(workspaceId, taskId)];
    return [
      for (final s in pool?.list() ?? const <PooledWorkspaceSession>[])
        if (s.belongsTo(taskId, workspaceId)) s,
    ];
  }

  Future<void> releaseTask(
    String taskId,
    String workspaceId, {
    required bool deleting,
    Map<String, String> confirmedExecutions = const {},
  }) async {
    if (!deleting) {
      if (_deleted.contains(taskId) ||
          (_bindings.containsKey(taskId) && _bindings[taskId] != workspaceId)) {
        throw const WorkspaceSessionException('会话已删除或工作区发生变化');
      }
      for (final session in taskSessions(taskId, workspaceId)) {
        if ((session.busy || session.hasUserInput) &&
            confirmedExecutions[session.id] != session.confirmationId) {
          throw const WorkspaceSessionException('终端状态已变化，请重新确认改绑');
        }
      }
    } else {
      _deleted.add(taskId);
    }
    _bindings[taskId] = null;
    _versions[taskId] = (_versions[taskId] ?? 0) + 1;
    final keys = _pools.keys.where((key) => key.$2 == taskId).toList();
    final closing = [
      if (_closingTasks[taskId] case final previous?) previous,
      for (final key in keys)
        _pools.remove(key)!.closeAll(retire: true, waitForExit: true),
    ];
    notifyListeners();
    if (closing.isEmpty) return;
    final done = Future.wait(closing).then<void>((_) {});
    _closingTasks[taskId] = done;
    try {
      await done.timeout(const Duration(seconds: 5));
      if (identical(_closingTasks[taskId], done)) _closingTasks.remove(taskId);
    } catch (e) {
      if (deleting) {
        _closingTasks.remove(taskId);
        debugPrint('删除会话时无法确认终端已退出：$e');
        return;
      }
      throw const WorkspaceSessionException('无法确认原终端已退出，已保留原工作区绑定');
    }
  }

  void resumeTask(String taskId, String workspaceId) {
    if (_deleted.contains(taskId)) return;
    _bindings[taskId] = workspaceId;
    notifyListeners();
  }

  int _nextId = 1;

  /// 本次进程启动的标识，拼进会话 ID（`s1-k3f`）：App 重启后序号从 1
  /// 重新数，不带它时历史上下文里的旧 `s2` 会静默命中新建的 `s2`
  /// （cwd / 环境都已不同）。
  final String _bootTag = (DateTime.now().microsecondsSinceEpoch % 46656)
      .toRadixString(36)
      .padLeft(3, '0');

  /// [backend] 上工作区 [workspaceId] 的会话池；首次访问时创建，
  /// [workspaceLabel] 赋给其新会话。[workspaceId] 为 null 时（未锚定
  /// 工作区的裸后端）退化为按后端实例一个池。
  ///
  /// [configKey]（见 [workspaceConfigKey]）与已有池不一致，或后端实例已换
  /// （SSH 连接改绑），则关掉旧池的全部会话并重建——配置变更后不再
  /// 把命令发到旧主机 / 旧目录。
  WorkspaceSessionPool poolFor(
    WorkspaceBackend backend, {
    String workspaceLabel = '',
    String? workspaceId,
    String? configKey,
    String? taskId,
  }) {
    if (taskId != null) {
      if (workspaceId == null || !acceptsTask(taskId, workspaceId)) {
        throw const WorkspaceSessionException('当前任务未绑定该工作区或已失效');
      }
      _bindings[taskId] = workspaceId;
    }
    final key = (workspaceId ?? backend, taskId);
    final stale = _pools.entries
        .where(
          (entry) =>
              entry.key.$1 == key.$1 &&
              (!identical(entry.value.backend, backend) ||
                  (configKey != null &&
                      entry.value.configKey != null &&
                      entry.value.configKey != configKey)),
        )
        .map((e) => e.key)
        .toList();
    for (final oldKey in stale) {
      final old = _pools.remove(oldKey)!;
      unawaited(old.closeAll(retire: true).whenComplete(notifyListeners));
    }
    final existing = _pools[key];
    if (existing != null) {
      if (workspaceLabel.isNotEmpty) existing.workspaceLabel = workspaceLabel;
      return existing;
    }
    final pool = WorkspaceSessionPool(
      backend,
      nextId: () => 's${_nextId++}-$_bootTag',
      workspaceLabel: workspaceLabel,
      workspaceId: workspaceId,
      taskId: taskId,
      configKey: configKey,
      onChanged: notifyListeners,
      onExecutionChanged: () => executionChanges.value++,
    );
    _pools[key] = pool;
    return pool;
  }

  /// 关掉工作区 [workspaceId] 的会话池（移除工作区时调用）：进程不再
  /// 残留到空闲回收，后台命令随之终止。
  Future<void> closeWorkspace(String workspaceId) async {
    final keys = _pools.keys.where((key) => key.$1 == workspaceId).toList();
    if (keys.isEmpty) return;
    await Future.wait([
      for (final key in keys) _pools.remove(key)!.closeAll(retire: true),
    ]);
    notifyListeners();
  }

  /// 所有池里的所有会话。
  List<PooledWorkspaceSession> allSessions() => [
    for (final pool in _pools.values) ...pool.list(),
  ];

  /// 跨池按 ID 查会话。
  PooledWorkspaceSession? find(String id) {
    for (final pool in _pools.values) {
      final session = pool.find(id);
      if (session != null) return session;
    }
    return null;
  }

  /// 关掉 [test] 命中后端的所有池里的全部会话（如卸载内置终端环境前
  /// 关掉所有 PRoot 会话）。
  Future<void> closeBackends(bool Function(WorkspaceBackend) test) async {
    for (final pool in _pools.values) {
      if (test(pool.backend)) await pool.closeAll();
    }
    notifyListeners();
  }

  /// 在活动执行上查找绑定。执行结束时绑定随执行对象一起释放。
  PooledWorkspaceSession? executionFor(ToolInvocation invocation) {
    if (invocation.workspaceId.isEmpty ||
        invocation.taskId.isEmpty ||
        invocation.eventId.isEmpty) {
      return null;
    }
    final pool = _pools[(invocation.workspaceId, invocation.taskId)];
    if (pool == null) return null;
    PooledWorkspaceSession? match;
    for (final session in pool._sessions.values) {
      if (!session.alive || !session.busy || session.invocation != invocation) {
        continue;
      }
      if (match != null) return null;
      match = session;
    }
    return match;
  }

  /// 跨池按 ID 关会话；找不到返回 false。
  Future<bool> close(String id) async {
    for (final pool in _pools.values) {
      if (pool.find(id) != null) return pool.close(id);
    }
    return false;
  }
}

@Riverpod(keepAlive: true)
WorkspaceSessionPoolManager workspaceSessionPoolManager(Ref ref) =>
    WorkspaceSessionPoolManager();
