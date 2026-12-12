part of 'workspace_session_pool.dart';

/// 工具只能返回一次。返回之后，执行仍由会话持有，直到收到哨兵或断连。
class _SessionExecution {
  _SessionExecution(this.session, this.command, this.onOutput, int sequence)
    : nonce =
          '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}x$sequence';

  final PooledWorkspaceSession session;
  final String command;
  final String nonce;
  void Function(String chunk)? onOutput;
  final _reply = Completer<WorkspaceSessionExecResult>();
  final _collected = StringBuffer();
  String _tail = '';
  bool _altScreen = false;
  bool _canDetectFullScreen = false;
  Timer? _timeout;
  Timer? _silence;
  Timer? _screenCheck;
  Timer? _recovery;
  RegExp? _probe;
  bool get isInterrupting => _probe != null;
  bool get isWaitingForResult => !_reply.isCompleted;

  void start(Duration timeout, bool background) {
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
    _timeout = Timer(timeout, () => _returnPartial(timedOut: true));
    _screenCheck = Timer(kInteractiveSilenceThreshold, () {
      _canDetectFullScreen = true;
      if (_altScreen) markWaitingInput();
    });
  }

  void _respond(WorkspaceSessionExecResult result) {
    _stopWaiting();
    _reply.complete(result);
  }

  void _stopWaiting() {
    _timeout?.cancel();
    _silence?.cancel();
    _screenCheck?.cancel();
    _collected.clear();
    onOutput = null;
  }

  void _returnPartial({
    bool timedOut = false,
    bool waitingInput = false,
    bool canceled = false,
  }) {
    if (_reply.isCompleted) return;
    _respond(
      WorkspaceSessionExecResult(
        output: stripSessionEcho(_collected.toString(), command, nonce),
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
    final text = _collected.toString();
    final tail = text.length <= 800 ? text : text.substring(text.length - 800);
    if (looksLikeInteractivePrompt(stripSessionEcho(tail, command, nonce))) {
      markWaitingInput();
    }
  }

  void add(String chunk) {
    final window = _tail + chunk;
    _tail = window.length <= 96 ? window : window.substring(window.length - 96);
    if (!_reply.isCompleted) {
      _collected.write(chunk);
      onOutput?.call(chunk);
    }
    // 提前返回后只需识别退出码，不能继续为已完成的调用累积全文。
    if (window.contains('__AETHER_DONE_$nonce')) {
      final match = matchSentinel(
        _reply.isCompleted ? window : _collected.toString(),
        nonce,
        command: command,
      );
      if (match != null) {
        if (!_reply.isCompleted) {
          _respond(
            WorkspaceSessionExecResult(
              output: match.output,
              exitCode: match.exitCode,
              stderr: match.stderr,
            ),
          );
        }
        session._finishExecution(this, exitCode: match.exitCode);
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
    _recovery = Timer(kInterruptSettleTimeout, () {
      _recovery = Timer(
        kSessionIdleTimeout,
        () => session._expireUnknown(this),
      );
      session.recovery.value = SessionRecovery.unknown;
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
