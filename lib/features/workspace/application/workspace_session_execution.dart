part of 'workspace_session_pool.dart';

/// 工具只能返回一次。返回之后，执行仍由会话持有，直到收到哨兵或断连。
class _SessionExecution {
  _SessionExecution(
    this.session,
    this.command,
    this.onOutput,
    int sequence,
    this.invocation,
  ) : id = '${session.id}:$sequence',
      startOffset = session.outputCursor,
      nonce =
          '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}x$sequence';

  final PooledWorkspaceSession session;
  final String command;
  final ToolInvocation? invocation;
  final String id;
  final int startOffset;
  final DateTime startedAt = DateTime.now();
  final String nonce;
  void Function(String chunk)? onOutput;
  final _reply = Completer<WorkspaceSessionExecResult>();
  SessionOutputParser? _parser;
  late final _done = sessionDonePattern(nonce);
  String _tail = '';
  bool _altScreen = false;
  bool _canDetectFullScreen = false;
  Timer? _timeout;
  Timer? _silence;
  Timer? _promptFlush;
  Timer? _screenCheck;
  Timer? _recovery;
  RegExp? _probe;
  bool get isInterrupting => _probe != null;
  bool get isWaitingForResult => !_reply.isCompleted;

  void start(Duration timeout, bool background, bool splitStderr) {
    if (background) {
      _respond(
        const WorkspaceSessionExecResult(
          output: '',
          exitCode: null,
          background: true,
        ),
      );
      return;
    }
    _parser = SessionOutputParser(
      nonce,
      command: command,
      splitStderr: splitStderr,
    );
    _timeout = Timer(timeout, () => _returnPartial(timedOut: true));
    _screenCheck = Timer(kInteractiveSilenceThreshold, () {
      _canDetectFullScreen = true;
      if (_altScreen) markWaitingInput();
    });
  }

  void _respond(WorkspaceSessionExecResult result) {
    _stopWaiting();
    _reply.complete(result);
    if (session.busy && (result.waitingInput || result.timedOut)) {
      session._onExecutionChanged?.call();
    }
  }

  void _stopWaiting() {
    _timeout?.cancel();
    _promptFlush?.cancel();
    _silence?.cancel();
    _screenCheck?.cancel();
    _parser = null;
    onOutput = null;
  }

  void _returnPartial({
    bool timedOut = false,
    bool waitingInput = false,
    bool canceled = false,
  }) {
    if (_reply.isCompleted) return;
    _parser!.flushPrompt(onOutput);
    _respond(
      WorkspaceSessionExecResult(
        output: _parser!.output,
        stderr: _parser!.stderr,
        exitCode: null,
        timedOut: timedOut,
        waitingInput: waitingInput,
        fullScreen: waitingInput && _altScreen,
        canceled: canceled,
      ),
    );
  }

  bool markWaitingInput() {
    if (_reply.isCompleted) return false;
    _returnPartial(waitingInput: true);
    return true;
  }

  void _checkPrompt() {
    if (_reply.isCompleted) return;
    if (looksLikeInteractivePrompt(_parser!.promptTail)) {
      markWaitingInput();
    }
  }

  void add(String chunk) {
    final window = _tail + chunk;
    _tail = window.length <= 96 ? window : window.substring(window.length - 96);
    final parser = _parser;
    if (parser != null) {
      final code = parser.feed(chunk, onOutput: onOutput);
      _promptFlush?.cancel();
      if (parser.hasPendingEcho) {
        _promptFlush = Timer(
          kDisplayHoldFlush,
          () => parser.flushPrompt(onOutput),
        );
      }
      if (code != null) {
        if (!_reply.isCompleted) {
          _respond(
            WorkspaceSessionExecResult(
              output: parser.output,
              exitCode: code,
              stderr: parser.stderr,
            ),
          );
        }
        session._finishExecution(this, exitCode: code);
        return;
      }
    } else {
      // 提前返回后释放两路正文，只等待当前命令的退出码。
      final match = _done.firstMatch(window);
      if (match != null) {
        session._finishExecution(this, exitCode: int.parse(match[1]!));
        return;
      }
    }
    if (_probe?.hasMatch(window) == true) {
      session._finishExecution(this);
      return;
    }
    if (_reply.isCompleted) return;
    _altScreen = lastAlternateScreenToggle(window) ?? _altScreen;
    if (_altScreen && _canDetectFullScreen) {
      markWaitingInput();
      return;
    }
    _silence?.cancel();
    _silence = Timer(kInteractiveSilenceThreshold, _checkPrompt);
  }

  void interrupt() {
    if (isInterrupting) return;
    _returnPartial(canceled: true);
    final probeNonce = 'p$nonce';
    _probe = RegExp('__AETHER_DONE_${probeNonce}_\\d+__');
    session.recovery.value = SessionRecovery.confirming;
    session._onExecutionChanged?.call();
    _recovery = Timer(kInterruptSettleTimeout, () {
      _recovery = Timer(
        kSessionIdleTimeout,
        () => session._expireUnknown(this),
      );
      session.recovery.value = SessionRecovery.unknown;
      session._onExecutionChanged?.call();
    });
    session._displayFilter.beginEcho(':', show: false);
    session._shell.write(utf8.encode(buildSentinelInput(':', probeNonce)));
  }

  void dispose() {
    _recovery?.cancel();
    _stopWaiting();
    if (!_reply.isCompleted) {
      _reply.completeError(const WorkspaceSessionException('会话已关闭，命令结果不可得'));
    }
  }
}
