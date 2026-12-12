import 'dart:async';
import 'dart:convert';

import 'package:aetherlink_flutter/features/workspace/domain/workspace_backend.dart';

class FakeTerminalShell implements WorkspaceShellSession {
  final StreamController<List<int>> _out = StreamController.broadcast();
  final Completer<void> _done = Completer<void>();
  int closeCount = 0;
  bool hasWriteError = false;
  final StringBuffer written = StringBuffer();
  final List<(int, int)> resizes = [];

  @override
  Stream<List<int>> get output => _out.stream;

  @override
  void write(List<int> data) {
    if (hasWriteError) throw StateError('终端已断开');
    written.write(utf8.decode(data));
  }

  @override
  void resize(int columns, int rows) => resizes.add((columns, rows));

  @override
  Future<void> get done => _done.future;

  @override
  int? get exitCode => null;

  @override
  Future<void> close() async {
    closeCount++;
    if (!_done.isCompleted) _done.complete();
    await _out.close();
  }

  void disconnect() => _done.completeError(StateError('连接断开'));
  void failOutput() => _out.addError(StateError('输出中断'));
  Future<void> endOutput() => _out.close();

  void emit(String text) => _out.add(utf8.encode(text));
}

class FakeTerminalBackend extends WorkspaceBackend {
  Completer<void>? connectGate;
  final List<FakeTerminalShell> shells = [];

  @override
  WorkspaceCapabilities get capabilities => const WorkspaceCapabilities(
    canExec: true,
    canWatch: false,
    isRemote: false,
  );

  @override
  Future<String> echo(String value) async => value;

  @override
  Future<List<WorkspaceEntry>> listDir(String path) async => const [];

  @override
  Future<String> readFile(String path) async => '';

  @override
  Future<WorkspaceShellSession> startShell({
    int columns = 80,
    int rows = 24,
    String? workingDirectory,
  }) async {
    final shell = FakeTerminalShell();
    shells.add(shell);
    if (connectGate != null) await connectGate!.future;
    return shell;
  }
}
