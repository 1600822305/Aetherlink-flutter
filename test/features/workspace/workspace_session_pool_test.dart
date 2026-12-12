import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'fake_terminal_backend.dart';

/// 中断收尾的探针哨兵 nonce（`p` 前缀）。
String _probeNonceOf(FakeTerminalShell shell) {
  final match = RegExp(
    '__AETHER_DONE_(p[a-z0-9]+)_',
  ).firstMatch(shell.written.toString());
  expect(match, isNotNull, reason: '中断后应写入探针哨兵');
  return match!.group(1)!;
}

String _nonceOf(FakeTerminalShell shell) {
  final match = RegExp(
    '__AETHER_DONE_([a-z0-9]+)_',
  ).firstMatch(shell.written.toString());
  expect(match, isNotNull, reason: '哨兵输入应已写入 shell');
  return match!.group(1)!;
}

void main() {
  late FakeTerminalBackend backend;
  late WorkspaceSessionPool pool;

  setUp(() {
    backend = FakeTerminalBackend();
    var next = 0;
    pool = WorkspaceSessionPool(backend, nextId: () => 's${++next}');
  });

  test('exec 正常完成：哨兵回来即返回输出与退出码，会话空闲', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('echo hi');
    await Future<void>.delayed(Duration.zero);
    final nonce = _nonceOf(shell);
    shell.emit('hi\n__AETHER_DONE_${nonce}_0__\n');
    final result = await future;
    expect(result.output, contains('hi'));
    expect(result.exitCode, 0);
    expect(result.timedOut, isFalse);
    expect(session.busy, isFalse);
  });

  test('exec 超时后会话保持占用，哨兵回来才释放', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final result = await session.exec(
      'sleep 999',
      timeout: const Duration(milliseconds: 20),
    );
    expect(result.timedOut, isTrue);
    // 仍定位到同一会话，但不能把下一条命令送入旧进程。
    expect(session.busy, isTrue);
    final selected = await pool.acquireDefault();
    expect(selected, same(session));
    expect(shell.written.toString(), isNot(contains('\x03')));
    final before = shell.written.toString();
    await expectLater(
      selected.exec('ls'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(shell.written.toString(), before);
    // 哨兵终于回来：释放会话。
    final nonce = _nonceOf(shell);
    shell.emit('done\n__AETHER_DONE_${nonce}_0__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
  });

  test('手动标记等交互：exec 带已有输出提前返回，busy 保持，哨兵回来才释放', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('npx create-app');
    await Future<void>.delayed(Duration.zero);
    shell.emit('Ok to proceed? (y)');
    await Future<void>.delayed(Duration.zero);
    // 用户在工具卡片点了「在等交互输入」。
    expect(session.markWaitingInput(), isTrue);
    final result = await future;
    expect(result.waitingInput, isTrue);
    expect(result.timedOut, isFalse);
    expect(result.exitCode, isNull);
    expect(result.output, contains('Ok to proceed?'));
    await Future<void>.delayed(Duration.zero);
    // 命令还在前台等输入：busy 不释放，新命令不能抢占该会话。
    expect(session.busy, isTrue);
    expect(
      () => session.exec('echo hi'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    // 写 stdin 回答后命令跑完，哨兵回来释放会话。
    session.writeInput('y\n');
    final nonce = _nonceOf(shell);
    shell.emit('done\n__AETHER_DO');
    shell.emit('NE_${nonce}_7__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
    expect(session.lastExitCode, 7);
  });

  test('没有正在等结果的 exec 时手动标记返回 false', () async {
    final session = await pool.create();
    expect(session.markWaitingInput(), isFalse);
    expect(
      WorkspaceSessionPoolManager().executionFor((
        workspaceId: 'w',
        taskId: 'task',
        eventId: 'missing',
      )),
      isNull,
    );
  });

  test('超时占用中的会话拒绝新 exec', () async {
    final session = await pool.create();
    await session.exec('sleep 999', timeout: const Duration(milliseconds: 20));
    expect(
      () => session.exec('echo hi'),
      throwsA(isA<WorkspaceSessionException>()),
    );
  });

  test('interrupt 向会话写 Ctrl-C，会话保活', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    session.interrupt();
    expect(shell.written.toString(), contains('\x03'));
    expect(session.alive, isTrue);
  });

  test('close 让超时后仍在后台等哨兵的 exec 立即收尾，不永久悬挂', () async {
    final session = await pool.create();
    await session.exec('sleep 999', timeout: const Duration(milliseconds: 20));
    expect(session.busy, isTrue);
    await pool.close(session.id);
    await Future<void>.delayed(Duration.zero);
    expect(session.alive, isFalse);
    expect(pool.list(), isEmpty);
  });

  test('close 让正在等待中的 exec 出错返回', () async {
    final session = await pool.create();
    final future = expectLater(
      session.exec('sleep 999'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    await Future<void>.delayed(Duration.zero);
    await pool.close(session.id);
    await future;
  });

  test('background exec 立即返回，哨兵回来后释放 busy 并记录退出码', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final result = await session.exec('make -j', background: true);
    expect(result.background, isTrue);
    expect(result.exitCode, isNull);
    expect(session.busy, isTrue);
    expect(session.lastExitCode, isNull);
    final nonce = _nonceOf(shell);
    shell.emit('built\n__AETHER_DONE_${nonce}_3__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
    expect(session.lastExitCode, 3);
    expect(session.tailOutput(), contains('built'));
  });

  test('splitStderr exec 把 stderr 分流到结果字段', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('make', splitStderr: true);
    await Future<void>.delayed(Duration.zero);
    expect(shell.written.toString(), contains('__AETHER_ERR_'));
    final nonce = _nonceOf(shell);
    shell.emit(
      'building\n__AETHER_ERR_${nonce}__\nwarn: x\n'
      '\n__AETHER_DONE_${nonce}_0__\n',
    );
    final result = await future;
    expect(result.output.trim(), 'building');
    expect(result.stderr, 'warn: x');
  });

  test('outputSince 增量游标：只取新增输出，cursor 单调递增', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    shell.emit('first\n');
    await Future<void>.delayed(Duration.zero);
    final r1 = session.outputSince(0);
    expect(r1.output, 'first\n');
    shell.emit('second\n');
    await Future<void>.delayed(Duration.zero);
    final r2 = session.outputSince(r1.cursor);
    expect(r2.output, 'second\n');
    expect(r2.cursor, greaterThan(r1.cursor));
    // 无新增时返回空串，cursor 不变。
    final r3 = session.outputSince(r2.cursor);
    expect(r3.output, isEmpty);
    expect(r3.cursor, r2.cursor);
    expect(session.outputCursor, r2.cursor);
  });

  test('截断提示不占用游标，过期、边界和边界后一位读到正确正文', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final log = 'x' * kSessionBufferLimit + '尾';
    shell.emit(log);
    await Future<void>.delayed(Duration.zero);
    final base = log.length - kSessionBufferLimit ~/ 2;
    final expired = session.outputSince(base - 1);
    expect(expired.output, session.snapshot());
    expect(expired.output, startsWith('\x1b[0m…（缓冲已截断'));
    expect(expired.cursor, log.length);
    expect(session.outputSince(base).output, log.substring(base));
    expect(session.outputSince(base + 1).output, log.substring(base + 1));
    expect(session.outputSince(expired.cursor).output, isEmpty);
    shell.emit('下一块');
    await Future<void>.delayed(Duration.zero);
    expect(session.outputSince(expired.cursor).output, '下一块');
    expect(session.outputCursor, log.length + 3);
    await session.close();
  });

  test('无换行历史截断落在 emoji、CSI 和 OSC 内时跳过残片', () async {
    for (final sequence in ['😀', '\x1b[1;32m', '\x1b]0;标题\x07']) {
      final session = await pool.create();
      final shell = backend.shells.last;
      final suffix = 'z' * (kSessionBufferLimit ~/ 2 - sequence.length + 1);
      final text = 'a' * kSessionBufferLimit + sequence + suffix;
      shell.emit(text);
      await Future<void>.delayed(Duration.zero);
      expect(session.outputCursor, text.length);
      expect(session.outputSince(text.length - suffix.length).output, suffix);
      expect(session.snapshot().split('\r\n').last, suffix);
      await session.close();
    }
  });

  test('未闭合 OSC 跨过回看截断点时，下一块残片不进入回放', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final first = '\x1b]0;${'x' * kSessionBufferLimit}';
    const second = '剩余标题\x07正常输出';
    shell.emit(first);
    await Future<void>.delayed(Duration.zero);
    expect(session.outputCursor, first.length);
    shell.emit(second);
    await Future<void>.delayed(Duration.zero);
    expect(session.outputCursor, first.length + second.length);
    expect(session.snapshot().split('\r\n').last, '正常输出');
    expect(session.outputSince(0).output, isNot(contains('剩余标题')));
    await session.close();
  });

  test('无换行的彩色密码提示会进入等待结果与回调', () {
    fakeAsync((async) {
      late PooledWorkspaceSession session;
      pool.create().then((s) => session = s);
      async.flushMicrotasks();
      const prompt = '\x1b[31mPassword:\x1b[0m';
      final live = StringBuffer();
      WorkspaceSessionExecResult? result;
      session.exec('login', onOutput: live.write).then((r) => result = r);
      for (final c in prompt.split('')) {
        backend.shells.single.emit(c);
      }
      async.elapse(kInteractiveSilenceThreshold);
      expect(result?.waitingInput, isTrue);
      expect(result?.output, prompt);
      expect(live.toString(), prompt);
      pool.closeAll();
      async.flushMicrotasks();
    });
  });

  test('超时只返回净化后的有界正文，迟到的哨兵仍然释放会话', () {
    fakeAsync((async) {
      late PooledWorkspaceSession session;
      pool.create().then((s) => session = s);
      async.flushMicrotasks();
      final shell = backend.shells.single;
      WorkspaceSessionExecResult? result;
      session
          .exec('build', timeout: const Duration(seconds: 1))
          .then((r) => result = r);
      final nonce = _nonceOf(shell);
      shell.emit('{\r\n> build\r\n> }; pri');
      shell.emit("ntf '\\n__AETHER_DONE_${nonce}_%s__\\n' \"\$?\"\r\n");
      shell.emit('真实开头${'x' * 80000}真实结尾');
      async.elapse(const Duration(seconds: 1));
      expect(result?.timedOut, isTrue);
      expect(result?.output, startsWith('真实开头'));
      expect(result?.output, endsWith('真实结尾'));
      expect(result?.output.length, lessThanOrEqualTo(30000));
      expect(session.busy, isTrue);
      shell.emit('\n__AETHER_DONE_${nonce}_1__\n');
      async.flushMicrotasks();
      expect(session.busy, isFalse);
      expect(session.lastExitCode, 1);
    });
  });

  test('用户半行输入和手动 REPL 期间不会清行或注入命令', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    session.writeUserInput('python');
    expect(session.confirmPrompt(session.confirmationId), isFalse);
    await expectLater(
      session.exec('ls'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(shell.written.toString(), 'python');
    session.writeUserInput('\r');
    expect(session.isUserTyping, isFalse);
    expect(session.hasUserInput, isTrue);
    await expectLater(
      session.exec('ls'),
      throwsA(isA<WorkspaceSessionException>()),
    );
    expect(shell.written.toString(), 'python\r');
    final stale = session.confirmationId;
    session.writeUserInput('exit()\r');
    expect(session.confirmPrompt(stale), isFalse);
    expect(session.confirmPrompt(session.confirmationId), isTrue);
    expect(await pool.acquireDefault(), same(session));
    await session.exec('ls', background: true);
    expect(shell.written.toString(), contains('ls'));
    await session.close();
  });

  test('AI 命令运行期间用户写 stdin 不算占用', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('read x');
    await Future<void>.delayed(Duration.zero);
    session.writeUserInput('abc');
    final nonce = _nonceOf(shell);
    shell.emit('__AETHER_DONE_${nonce}_0__\n');
    await future;
    expect(session.isUserTyping, isFalse);
  });

  test('exec 期间 interrupt 立即返回结果，但等探针回来（shell 回到提示符）才释放', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('sleep 999');
    await Future<void>.delayed(Duration.zero);
    session.interrupt();
    final result = await future;
    expect(result.canceled, isTrue);
    // 旧进程可能还在收尾：先保持占用。
    expect(session.busy, isTrue);
    final probe = _probeNonceOf(shell);
    // 回显里的 `%s__` 原文不算数。
    shell.emit("printf '\\n__AETHER_DONE_${probe}_%s__\\n'\n");
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isTrue);
    shell.emit('\n__AETHER_DONE_${probe}_0__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
  });

  test('自动检测交互后只停止工具回调，跨块哨兵仍能结束执行', () {
    fakeAsync((async) {
      late PooledWorkspaceSession session;
      pool.create().then((s) => session = s);
      async.flushMicrotasks();
      final shell = backend.shells.single;
      final chunks = <String>[];
      WorkspaceSessionExecResult? result;
      var releases = 0;
      session.busyListenable.addListener(() {
        if (!session.busy) releases++;
      });
      session.exec('read x', onOutput: chunks.add).then((r) => result = r);
      shell.emit('Continue?');
      async.elapse(kInteractiveSilenceThreshold);
      expect(result?.waitingInput, isTrue);
      expect(session.busy, isTrue);
      expect(session.markWaitingInput(), isFalse);
      expect(session.needsKeepAlive, isTrue);
      session.writeInput('y\n');
      shell.emit('ok\n__AETHER_DONE_');
      shell.emit('${_nonceOf(shell)}_0__\n');
      async.flushMicrotasks();
      expect(chunks, ['Continue?']);
      expect(session.lastExitCode, 0);
      expect(releases, 1);
      expect(session.needsKeepAlive, isFalse);
    });
  });

  test('全屏程序持续重绘也会返回等待输入，退出后才释放', () {
    fakeAsync((async) {
      late PooledWorkspaceSession session;
      pool.create().then((s) => session = s);
      async.flushMicrotasks();
      final shell = backend.shells.single;
      WorkspaceSessionExecResult? result;
      session.exec('top').then((r) => result = r);
      shell.emit('\x1b[?1049h');
      async.elapse(kInteractiveSilenceThreshold ~/ 2);
      shell.emit('refresh');
      async.elapse(kInteractiveSilenceThreshold ~/ 2);
      expect(result?.fullScreen, isTrue);
      expect(session.busy, isTrue);
      shell.emit('\x1b[?1049l\n__AETHER_DONE_${_nonceOf(shell)}_0__\n');
      async.flushMicrotasks();
      expect(session.busy, isFalse);
    });
  });

  test('中断探针超时不释放，迟到确认后才允许下一条命令', () {
    fakeAsync((async) {
      late PooledWorkspaceSession session;
      pool.create().then((s) => session = s);
      async.flushMicrotasks();
      final shell = backend.shells.single;
      session.exec('npm install');
      session.interrupt();
      expect(session.recovery.value, SessionRecovery.confirming);
      final probe = _probeNonceOf(shell);
      async.elapse(kInterruptSettleTimeout);
      expect(session.isRecoveryUnknown, isTrue);
      expect(session.busy, isTrue);
      expect(session.needsKeepAlive, isTrue);
      final before = shell.written.toString();
      Object? failure;
      session
          .exec('ls')
          .then<void>(
            (_) => fail('不应提交'),
            onError: (Object e) {
              failure = e;
            },
          );
      async.flushMicrotasks();
      expect(failure, isA<WorkspaceSessionException>());
      expect(shell.written.toString(), before);
      shell.emit('__AETHER_DONE_${probe}_');
      shell.emit('130__\n');
      async.flushMicrotasks();
      expect(session.busy, isFalse);
      expect(session.isRecoveryUnknown, isFalse);
      session.exec('next', background: true);
      shell.emit('__AETHER_DONE_${probe}_0__\n');
      async.flushMicrotasks();
      expect(session.busy, isTrue);
      pool.closeAll();
      async.flushMicrotasks();
    });
  });

  test('未知状态宽限期满后撤销保活，只关闭无人查看的会话', () {
    fakeAsync((async) {
      late PooledWorkspaceSession idle, visible, running;
      pool.create().then((s) => idle = s);
      pool.create().then((s) => visible = s);
      pool.create().then((s) => running = s);
      async.flushMicrotasks();
      visible.addViewer();
      for (final session in [idle, visible, running]) {
        session.exec('task', background: true);
      }
      idle.interrupt();
      visible.interrupt();
      async.elapse(kInterruptSettleTimeout + kSessionIdleTimeout);
      expect(idle.alive, isFalse);
      expect(visible.alive, isTrue);
      expect(visible.busy, isTrue);
      expect(visible.needsKeepAlive, isFalse);
      expect(running.needsKeepAlive, isTrue);
      expect(pool.list(), [visible, running]);
      pool.closeAll();
      async.flushMicrotasks();
    });
  });

  test('连接尚未完成时取消，未交付的前台和后台 Shell 均不写入', () async {
    for (final background in [false, true]) {
      final gate = backend.connectGate = Completer<void>();
      var canceled = false;
      final opening = background
          ? pool.create(
              name: 'bg-build',
              greeting: 'hello',
              isCanceled: () => canceled,
            )
          : pool.acquireDefault(
              environment: {'A': '1'},
              isCanceled: () => canceled,
            );
      final shell = backend.shells.last;
      canceled = true;
      gate.complete();
      await expectLater(opening, throwsA(isA<WorkspaceSessionException>()));
      expect(shell.written.isEmpty, isTrue);
      expect(shell.closeCount, 1);
      expect(pool.list(), isEmpty);
    }
  });

  test('已取消的调用复用已有会话时不发送清行、命令或 Ctrl-C', () async {
    final session = await pool.create();
    for (final background in [false, true]) {
      final result = await session.exec(
        'ls',
        cancelSignal: Future.value(),
        background: background,
      );
      expect(result.canceled, isTrue);
      expect(session.busy, isFalse);
      expect(session.alive, isTrue);
    }
    expect(backend.shells.single.written.isEmpty, isTrue);
  });

  test('运行中取消只发一次 Ctrl-C，原命令先退出也能收尾', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final cancel = Completer<void>();
    final result = session.exec('build', cancelSignal: cancel.future);
    await Future<void>.delayed(Duration.zero);
    cancel.complete();
    expect((await result).canceled, isTrue);
    session.interrupt();
    expect('\x03'.allMatches(shell.written.toString()), hasLength(1));
    shell.emit('__AETHER_DONE_${_nonceOf(shell)}_130__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
    expect(session.lastExitCode, 130);
  });

  test('迟到取消不能影响下一次执行', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final cancel = Completer<void>();
    final first = session.exec('first', cancelSignal: cancel.future);
    await Future<void>.delayed(Duration.zero);
    shell.emit('__AETHER_DONE_${_nonceOf(shell)}_0__\n');
    await first;
    shell.written.clear();
    await session.exec('second', background: true);
    cancel.complete();
    await Future<void>.delayed(Duration.zero);
    expect(session.currentCommand, 'second');
    expect(shell.written.toString(), isNot(contains('\x03')));
    await session.close();
  });

  test('自然退出保留最后一块退出码并立即通知池移除会话', () async {
    final manager = WorkspaceSessionPoolManager();
    final session = await manager.poolFor(backend).create();
    var changes = 0;
    manager.addListener(() => changes++);
    final shell = backend.shells.single;
    final result = session.exec('compile');
    shell.emit('finished\n__AETHER_DONE_');
    shell.emit('${_nonceOf(shell)}_3__\n');
    await shell.close();
    expect((await result).exitCode, 3);
    expect(session.busy, isFalse);
    expect(manager.find(session.id), isNull);
    expect(changes, 1);
    await session.close();
    expect(changes, 1);
    expect(shell.closeCount, 1);
  });

  test('连接异常时立即结束等待，后台执行和中断探针也不悬挂', () async {
    for (final mode in ['foreground', 'background', 'interrupt', 'waiting']) {
      final session = await pool.create();
      final shell = backend.shells.last;
      final pending = session.exec('task', background: mode == 'background');
      if (mode == 'interrupt') session.interrupt();
      if (mode == 'waiting') session.markWaitingInput();
      final checked = mode == 'foreground'
          ? expectLater(pending, throwsA(isA<WorkspaceSessionException>()))
          : pending.then<void>((_) {});
      final drained = session.chunks.drain<void>();
      shell.disconnect();
      await drained.timeout(const Duration(seconds: 1));
      await checked;
      expect(session.busy, isFalse);
      expect(session.currentCommand, isNull);
      expect(session.lastExitCode, isNull);
      expect(pool.list(), isEmpty);
    }
  });

  test('提交或取消写入失败时关闭损坏的会话，取消回调不抛异步异常', () async {
    for (final beforeSubmit in [true, false]) {
      final session = await pool.create();
      final shell = backend.shells.last;
      final cancel = Completer<void>();
      shell.hasWriteError = beforeSubmit;
      final pending = expectLater(
        session.exec('compile', cancelSignal: cancel.future),
        throwsA(
          beforeSubmit ? isA<StateError>() : isA<WorkspaceSessionException>(),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      shell.hasWriteError = true;
      cancel.complete();
      await pending;
      expect(session.alive, isFalse);
      expect(session.busy, isFalse);
      await session.close();
      expect(shell.closeCount, 1);
    }
  });

  test('输出流报错或提前关闭时回收仍存活的 Shell', () async {
    for (final error in [true, false]) {
      final session = await pool.create();
      final shell = backend.shells.last;
      final result = expectLater(
        session.exec('sleep 30'),
        throwsA(isA<WorkspaceSessionException>()),
      );
      if (error) {
        shell.failOutput();
      } else {
        await shell.endOutput();
      }
      await result;
      await session.close();
      expect(shell.closeCount, 1);
      expect(session.busy, isFalse);
      expect(pool.list(), isEmpty);
    }
  });

  test('连接期间工作区被移除或换后端，迟到的 Shell 不会交付', () async {
    for (final replace in [false, true]) {
      final manager = WorkspaceSessionPoolManager();
      final gate = backend.connectGate = Completer<void>();
      final old = manager.poolFor(backend, workspaceId: 'ws');
      final pending = old.create(greeting: 'init');
      if (replace) {
        manager.poolFor(FakeTerminalBackend(), workspaceId: 'ws');
      } else {
        await manager.closeWorkspace('ws');
      }
      gate.complete();
      await expectLater(pending, throwsA(isA<WorkspaceSessionException>()));
      expect(backend.shells.last.closeCount, 1);
      expect(backend.shells.last.written.isEmpty, isTrue);
      expect(old.list(), isEmpty);
      expect(manager.allSessions(), isEmpty);
    }
  });

  test('并发主动关闭只释放一次 Shell', () async {
    final session = await pool.create();
    await session.exec('task', background: true);
    await Future.wait([session.close(), session.close()]);
    expect(backend.shells.single.closeCount, 1);
    expect(session.busy, isFalse);
    expect(pool.list(), isEmpty);
  });

  test('超时后 interrupt 释放仍在等哨兵的 busy 会话', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    await session.exec('sleep 999', timeout: const Duration(milliseconds: 20));
    expect(session.busy, isTrue);
    session.writeInput('\x03');
    await Future<void>.delayed(Duration.zero);
    // 等 shell 回到提示符（探针哨兵）才释放。
    expect(session.busy, isTrue);
    final probe = _probeNonceOf(shell);
    shell.emit('\n__AETHER_DONE_${probe}_130__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.busy, isFalse);
    shell.written.clear();
    final next = session.exec('echo hi');
    await Future<void>.delayed(Duration.zero);
    final nonce = _nonceOf(shell);
    shell.emit('hi\n__AETHER_DONE_${nonce}_0__\n');
    expect((await next).exitCode, 0);
  });

  test('提交命令时不再主动发送清行键', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final future = session.exec('echo hi');
    await Future<void>.delayed(Duration.zero);
    expect(shell.written.toString(), isNot(contains('\x05\x15')));
    final nonce = _nonceOf(shell);
    shell.emit('__AETHER_DONE_${nonce}_0__\n');
    await future;
  });

  test('resize 转发到 shell，尺寸未变时不重复转发', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    session.resize(45, 30);
    session.resize(45, 30);
    session.resize(kDefaultSessionColumns, kDefaultSessionRows);
    expect(shell.resizes, [
      (45, 30),
      (kDefaultSessionColumns, kDefaultSessionRows),
    ]);
  });

  test('仅标记同工作区内指定事件，不受相同命令影响', () async {
    final manager = WorkspaceSessionPoolManager();
    final p = manager.poolFor(backend, workspaceId: 'w', taskId: 't');
    addTearDown(p.closeAll);
    const first = (workspaceId: 'w', taskId: 't', eventId: 'a');
    const second = (workspaceId: 'w', taskId: 't', eventId: 'b');
    final a = await p.create(name: 'build');
    final b = await p.create(name: 'ask');
    final futureA = a.exec('make', invocation: first);
    final futureB = b.exec('make', invocation: second);
    await Future<void>.delayed(Duration.zero);
    expect(manager.executionFor(second)?.markWaitingInput(), isTrue);
    expect(manager.executionFor(first)?.canMarkWaiting, isTrue);
    expect(manager.executionFor(second), same(b));
    final resultB = await futureB;
    expect(resultB.waitingInput, isTrue);
    // 未命中的会话不受影响，仍在等哨兵。
    expect(a.busy, isTrue);
    b.markWaitingInput();
    a.markWaitingInput();
    await futureA;
  });
  group('共用终端：人和 AI 用同一个会话', () {
    test('acquireDefault 复用用户手动新建的会话', () async {
      final user = await pool.create(name: 'mine', owner: SessionOwner.user);
      final picked = await pool.acquireDefault();
      expect(picked.id, user.id);
    });

    test('acquireDefault 不因用户正在键入而另开会话', () async {
      final typing = await pool.create();
      typing.writeUserInput('git sta');
      final picked = await pool.acquireDefault();
      expect(picked.id, typing.id);
    });

    test('共用会话正忙时 acquireDefault 仍返回它，由 exec 拒绝且不另开', () async {
      final s = await pool.create();
      final running = s.exec(
        'sleep 100',
        timeout: const Duration(milliseconds: 1),
      );
      await running; // 超时返回，命令仍在前台
      expect(s.busy, isTrue);
      final picked = await pool.acquireDefault();
      expect(picked.id, s.id);
      await expectLater(
        picked.exec('ls'),
        throwsA(
          isA<WorkspaceSessionException>().having(
            (e) => e.message,
            'message',
            contains('没有执行'),
          ),
        ),
      );
      expect(pool.list(), hasLength(1));
    });

    test('后台任务会话不作为共用终端', () async {
      await pool.create(name: 'server', purpose: SessionPurpose.background);
      final front = await pool.create(name: '${kBackgroundSessionPrefix}x');
      final picked = await pool.acquireDefault();
      expect(picked, same(front));
      expect(pool.list(), hasLength(2));
    });

    test('create 默认 owner 为 ai（兼容旧调用）', () async {
      final s = await pool.create();
      expect(s.owner, SessionOwner.ai);
    });
  });

  group('视图接入期间不被空闲回收', () {
    test('有视图时跳过回收，视图断开后照常回收', () {
      fakeAsync((async) {
        late PooledWorkspaceSession s;
        pool.create().then((v) => s = v);
        async.flushMicrotasks();

        s.addViewer();
        expect(s.hasViewers, isTrue);
        s.lastUsedAt = DateTime.now().subtract(
          kSessionIdleTimeout + const Duration(minutes: 1),
        );
        async.elapse(const Duration(minutes: 1, seconds: 1));
        async.flushMicrotasks();
        expect(s.alive, isTrue, reason: '有视图接入不应被回收');

        s.removeViewer();
        expect(s.hasViewers, isFalse);
        // removeViewer 重新计时：刚断开不立刻回收。
        async.elapse(const Duration(minutes: 1));
        async.flushMicrotasks();
        expect(s.alive, isTrue, reason: '断开视图后应重新计时');

        s.lastUsedAt = DateTime.now().subtract(
          kSessionIdleTimeout + const Duration(minutes: 1),
        );
        async.elapse(const Duration(minutes: 1));
        async.flushMicrotasks();
        expect(s.alive, isFalse, reason: '无视图且空闲超时应被回收');
      });
    });

    test('removeViewer 不会减到负数', () async {
      final s = await pool.create();
      s.removeViewer();
      expect(s.hasViewers, isFalse);
      s.addViewer();
      expect(s.hasViewers, isTrue);
    });
  });
  group('会话 ID 与跨工作区标记', () {
    test('管理器分配的会话 ID 带启动标识（s1-xxx），不同启动不撞号', () async {
      final m1 = WorkspaceSessionPoolManager();
      final s = await m1.poolFor(backend).create();
      expect(s.id, matches(RegExp(r'^s1-[a-z0-9]{3}$')));
      // 不传 name 时 name 与 id 一致。
      expect(s.name, s.id);
    });

    test('工作区和任务必须都匹配，错误工作区在写入前拒绝', () async {
      final manager = WorkspaceSessionPoolManager();
      final a = await manager
          .poolFor(backend, workspaceId: 'ws-a', taskId: 't')
          .create(name: 'build');
      final b = await manager
          .poolFor(backend, workspaceId: 'ws-b', taskId: 't2')
          .create(name: 'build');
      addTearDown(a.close);
      addTearDown(b.close);
      const first = (workspaceId: 'ws-a', taskId: 't', eventId: 'e');
      const second = (workspaceId: 'ws-b', taskId: 't2', eventId: 'e');
      await expectLater(
        a.exec('make', invocation: second),
        throwsA(isA<WorkspaceSessionException>()),
      );
      expect(backend.shells.first.written.isEmpty, isTrue);
      final futureA = a.exec('make', invocation: first);
      final futureB = b.exec('make', invocation: second);
      await Future<void>.delayed(Duration.zero);
      expect(
        manager.executionFor((
          workspaceId: 'ws-b',
          taskId: 'other',
          eventId: 'e',
        )),
        isNull,
      );
      expect(manager.executionFor(second)?.markWaitingInput(), isTrue);
      expect(manager.executionFor(first)?.canMarkWaiting, isTrue);
      expect((await futureB).waitingInput, isTrue);
      expect(a.busy, isTrue);
      a.markWaitingInput();
      await futureA;
    });
  });
  group('工作区生命周期：配置变化重建 / 上限分开 / 移除关闭', () {
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    String key({String root = '/a', String? conn}) => workspaceConfigKey(
      backendType: 'ssh',
      root: root,
      connectionId: conn ?? 'c1',
      scope: 'project',
    );

    test('配置指纹不变：复用同一个池，改名只更新展示名', () async {
      final m = WorkspaceSessionPoolManager();
      final p1 = m.poolFor(
        backend,
        workspaceId: 'ws',
        workspaceLabel: '旧名',
        configKey: key(),
      );
      final s = await p1.create();
      final p2 = m.poolFor(
        backend,
        workspaceId: 'ws',
        workspaceLabel: '新名',
        configKey: key(),
      );
      expect(identical(p1, p2), isTrue);
      expect(p2.workspaceLabel, '新名');
      expect(s.alive, isTrue);
    });

    test('根目录 / 连接变了：关掉旧池会话并重建', () async {
      final m = WorkspaceSessionPoolManager();
      final p1 = m.poolFor(backend, workspaceId: 'ws', configKey: key());
      final a = await p1.create();
      final b = await p1.create(owner: SessionOwner.user);
      final p2 = m.poolFor(
        backend,
        workspaceId: 'ws',
        configKey: key(root: '/b'),
      );
      await settle();
      expect(identical(p1, p2), isFalse);
      expect(a.alive, isFalse);
      expect(b.alive, isFalse);
      expect(m.find(a.id), isNull);
      expect(m.allSessions(), isEmpty);

      final p3 = m.poolFor(
        backend,
        workspaceId: 'ws',
        configKey: key(root: '/b', conn: 'c2'),
      );
      expect(identical(p2, p3), isFalse);
    });

    test('后端实例换了（SSH 连接改绑）：即使不传指纹也重建', () async {
      final m = WorkspaceSessionPoolManager();
      final p1 = m.poolFor(backend, workspaceId: 'ws');
      final s = await p1.create();
      final other = FakeTerminalBackend();
      final p2 = m.poolFor(other, workspaceId: 'ws');
      await settle();
      expect(identical(p1, p2), isFalse);
      expect(s.alive, isFalse);
      expect(identical(p2.backend, other), isTrue);
    });

    test('旧池未记录指纹（null）时不因指纹误判重建', () async {
      final m = WorkspaceSessionPoolManager();
      final p1 = m.poolFor(backend, workspaceId: 'ws');
      final p2 = m.poolFor(backend, workspaceId: 'ws', configKey: key());
      expect(identical(p1, p2), isTrue);
    });

    test('会话数量不设上限', () async {
      for (var i = 0; i < 10; i++) {
        await pool.create();
        await pool.create(owner: SessionOwner.user);
      }
      expect(pool.list(), hasLength(20));
    });

    test('closeWorkspace 关掉该工作区全部会话，不影响其他工作区', () async {
      final m = WorkspaceSessionPoolManager();
      final a1 = await m.poolFor(backend, workspaceId: 'ws-a').create();
      final a2 = await m
          .poolFor(backend, workspaceId: 'ws-a')
          .create(owner: SessionOwner.user);
      final b1 = await m.poolFor(backend, workspaceId: 'ws-b').create();
      var notified = 0;
      m.addListener(() => notified++);
      await m.closeWorkspace('ws-a');
      expect(a1.alive, isFalse);
      expect(a2.alive, isFalse);
      expect(b1.alive, isTrue);
      expect(m.allSessions().map((s) => s.id), [b1.id]);
      expect(notified, greaterThan(0));
      // 再关一次 / 关不存在的工作区：无副作用。
      await m.closeWorkspace('ws-a');
      await m.closeWorkspace('nope');
    });

    test('closeWorkspace 让后台等哨兵的 exec 收尾，不悬挂', () async {
      final m = WorkspaceSessionPoolManager();
      final s = await m.poolFor(backend, workspaceId: 'ws').create();
      await s.exec('sleep 999', timeout: const Duration(milliseconds: 20));
      expect(s.busy, isTrue);
      await m.closeWorkspace('ws');
      await settle();
      expect(s.alive, isFalse);
    });
  });
  test('currentCommand：执行期间记录命令原文，结束后清空', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    expect(session.currentCommand, isNull);
    final future = session.exec('npm run build');
    await Future<void>.delayed(Duration.zero);
    expect(session.currentCommand, 'npm run build');
    final nonce = _nonceOf(shell);
    shell.emit('ok\n__AETHER_DONE_${nonce}_0__\n');
    await future;
    expect(session.currentCommand, isNull);
  });

  test('currentCommand：超时后仍在跑时保留，哨兵回来才清空', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    await session.exec('sleep 999', timeout: const Duration(milliseconds: 20));
    expect(session.currentCommand, 'sleep 999');
    shell.emit('\n__AETHER_DONE_${_nonceOf(shell)}_0__\n');
    await Future<void>.delayed(Duration.zero);
    expect(session.currentCommand, isNull);
  });
}
