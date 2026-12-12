import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/workspace/application/workspace_session_pool.dart';
import 'package:aetherlink_flutter/features/workspace/presentation/mobile/session_terminal.dart';
import 'fake_terminal_backend.dart';

void _finish(FakeTerminalShell shell, {String tail = ''}) {
  final marker = RegExp(
    '__AETHER_DONE_[a-z0-9]+_',
  ).allMatches(shell.written.toString()).last[0];
  shell.emit('$tail\r\n${marker}0__\r\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeTerminalBackend backend;
  late WorkspaceSessionPool pool;

  setUp(() {
    backend = FakeTerminalBackend();
    var next = 0;
    pool = WorkspaceSessionPool(backend, nextId: () => 's${++next}');
  });

  test('构造时不同步回放历史，ready 后历史在前、期间实时输出在后', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    shell.emit('history\r\n');
    await Future<void>.delayed(Duration.zero);

    final view = SessionTerminalAttachment(session);
    expect(view.terminal.buffer.getText(), isNot(contains('history')));
    shell.emit('live\r\n');
    await view.ready;
    await Future<void>.delayed(Duration.zero);

    final text = view.terminal.buffer.getText();
    expect(text, contains('history'));
    expect(text.indexOf('history'), lessThan(text.indexOf('live')));
    await view.detach();
  });

  test('detach 后解除输出回调与订阅，不再回放', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    shell.emit('history\r\n');
    await Future<void>.delayed(Duration.zero);

    final view = SessionTerminalAttachment(session);
    await view.detach();
    await view.ready;
    shell.emit('late\r\n');
    await Future<void>.delayed(Duration.zero);

    expect(view.terminal.onOutput, isNull);
    final text = view.terminal.buffer.getText();
    expect(text, isNot(contains('history')));
    expect(text, isNot(contains('late')));
  });

  test('回放丢弃协议查询，暂存与后续实时查询由唯一主视图应答，不消费用户粘滞键', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    shell.emit('history\x1b[6n\r\n');
    await Future<void>.delayed(Duration.zero);
    final first = SessionTerminalAttachment(session);
    await first.ready;
    expect(shell.written.isEmpty, isTrue);

    final second = SessionTerminalAttachment(
      session,
      transform: (data) => 'key:$data',
    );
    shell.emit('pending\x1b[6n\r\n');
    await second.ready;
    await Future<void>.delayed(Duration.zero);
    final reply = RegExp(r'\x1b\[\d+;\d+R');
    expect(reply.allMatches(shell.written.toString()), hasLength(1));
    shell.emit('live\x1b[6n\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(reply.allMatches(shell.written.toString()), hasLength(2));
    expect(shell.written.toString(), isNot(contains('key:')));
    expect(session.isUserTyping, isFalse);
    first.terminal.textInput('unauthorized');
    second.terminal.textInput('ok');
    expect(shell.written.toString(), isNot(contains('unauthorized')));
    expect(shell.written.toString(), endsWith('key:ok'));
    await first.detach();
    await second.detach();
  });

  test('隐藏视图不占用会话、不改尺寸或回写，重新激活同步最新尺寸', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final first = SessionTerminalAttachment(session);
    first.terminal.resize(110, 40);
    final second = SessionTerminalAttachment(session);
    second.terminal.resize(90, 30);
    first.terminal.resize(50, 10);
    expect(shell.resizes, [(110, 40), (90, 30)]);
    first.setActive(false);
    second.setActive(false);
    expect(session.hasViewers, isFalse);
    first.terminal.resize(75, 20);
    first.terminal.textInput('hidden');
    shell.emit('\x1b[6n');
    await Future.wait([first.ready, second.ready]);
    await Future<void>.delayed(Duration.zero);
    expect(shell.resizes.last, (90, 30));
    expect(shell.written.isEmpty, isTrue);
    first.setActive(true);
    expect(shell.resizes.last, (75, 20));
    expect(session.hasViewers, isTrue);
    await first.detach();
    await second.detach();
    expect(session.hasViewers, isFalse);
  });

  test('预览只读且仅包含当前执行，保留结束时的尾块，不泄露前后命令', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    shell.emit('earlier\r\n');
    await Future<void>.delayed(Duration.zero);
    await session.exec('run', background: true);
    final id = session.executionId!;
    shell.emit('current\x1b[6n\r\n');
    await Future<void>.delayed(Duration.zero);
    final baseline = shell.written.toString();
    final preview = SessionTerminalAttachment(session, previewExecutionId: id);
    preview.setActive(true);
    preview.terminal.resize(32, 8);
    preview.terminal.paste('bad');
    preview.terminal.textInput('bad');
    shell.emit('realtime\x1b[6n\r\n');
    await preview.ready;
    _finish(shell, tail: 'final');
    await Future<void>.delayed(Duration.zero);
    expect(session.hasViewers, isFalse);
    expect(shell.resizes, isEmpty);
    expect(shell.written.toString(), baseline);
    expect(session.busy, isFalse);

    await session.exec('run', background: true);
    final stale = SessionTerminalAttachment(session, previewExecutionId: id);
    shell.emit('later\r\n');
    await stale.ready;
    await Future<void>.delayed(Duration.zero);
    final text = preview.terminal.buffer.getText();
    expect(text, contains('current'));
    expect(text, contains('realtime'));
    expect(text, contains('final'));
    expect(text, isNot(contains('earlier')));
    expect(text, isNot(contains('later')));
    expect(stale.terminal.buffer.getText().trim(), isEmpty);
    await preview.detach();
    await stale.detach();
    await session.close();
  });

  testWidgets('粘贴待返回期间视图切换或命令换代都取消，目标不变仍可写入', (tester) async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final view = SessionTerminalAttachment(session);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    final messenger = tester.binding.defaultBinaryMessenger;
    var clipboard = Completer<Map<String, String>>();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return clipboard.future;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final hidden = view.pasteClipboard(context);
    view.setActive(false);
    view.setActive(true);
    clipboard.complete({'text': 'hidden'});
    await hidden;
    expect(shell.written.isEmpty, isTrue);

    clipboard = Completer();
    final changed = view.pasteClipboard(context);
    await session.exec('run', background: true);
    _finish(shell);
    await tester.pump(Duration.zero);
    expect(session.busy, isFalse);
    clipboard.complete({'text': 'stale'});
    await changed;
    expect(shell.written.toString(), isNot(contains('stale')));
    clipboard = Completer();
    final stable = view.pasteClipboard(context);
    clipboard.complete({'text': 'valid'});
    await stable;
    expect(shell.written.toString(), endsWith('valid'));
    await tester.runAsync(() async {
      await view.detach();
      await session.close();
    });
    await tester.pump(Duration.zero);
  });

  testWidgets('上一条命令的状态栏回调不能中断下一条命令', (tester) async {
    final session = await pool.create();
    final shell = backend.shells.single;
    await session.exec('run', background: true);
    final view = SessionTerminalAttachment(session);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AiSessionStatusBar(view: view)),
      ),
    );
    final button = find.ancestor(
      of: find.text('中断'),
      matching: find.byType(GestureDetector),
    );
    final oldTap = tester.widget<GestureDetector>(button.first).onTap!;
    _finish(shell);
    await tester.pump(Duration.zero);
    await session.exec('run', background: true);
    oldTap();
    expect(shell.written.toString(), isNot(contains('\x03')));
    await tester.pump(Duration.zero);
    await tester.tap(find.text('中断'));
    expect(shell.written.toString(), contains('\x03'));
    await tester.runAsync(() async {
      await view.detach();
      await session.close();
    });
    await tester.pump(Duration.zero);
  });

  testWidgets('出现关闭确认后执行已换代，旧确认失效，重新确认才关闭', (tester) async {
    final session = await pool.create();
    final shell = backend.shells.single;
    await session.exec('run', background: true);
    var closeCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SessionChip(
              session: session,
              selected: true,
              onTap: () {},
              onClose: () => closeCount++,
            ),
          ),
        ),
      ),
    );
    Future<void> showConfirmation() async {
      await tester.longPress(find.byType(SessionChip));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭会话'));
      await tester.pumpAndSettle();
      expect(find.text('关闭'), findsOneWidget);
    }

    await showConfirmation();
    _finish(shell);
    await tester.pump(Duration.zero);
    await session.exec('run', background: true);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(closeCount, 0);
    expect(find.text('会话状态已变化，请重新确认关闭'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await showConfirmation();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(closeCount, 1);
    await tester.runAsync(session.close);
  });

  test('隐藏视图暂停订阅与解析，恢复可见时按游标补齐增量且不重复、不回写应答', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final view = SessionTerminalAttachment(session);
    await view.ready;
    expect(view.isSubscribed, isTrue);

    shell.emit('line1\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(view.terminal.buffer.getText(), contains('line1'));

    view.setActive(false);
    expect(view.isSubscribed, isFalse);
    shell.emit('hidden1\x1b[6n\r\n');
    shell.emit('hidden2\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(view.terminal.buffer.getText(), isNot(contains('hidden1')));
    expect(view.terminal.buffer.getText(), isNot(contains('hidden2')));

    view.setActive(true);
    expect(view.isSubscribed, isTrue);
    expect(shell.written.isEmpty, isTrue);
    shell.emit('live2\r\n');
    await Future<void>.delayed(Duration.zero);

    final text = view.terminal.buffer.getText();
    expect(RegExp('line1').allMatches(text), hasLength(1));
    expect(RegExp('hidden1').allMatches(text), hasLength(1));
    expect(RegExp('hidden2').allMatches(text), hasLength(1));
    expect(RegExp('live2').allMatches(text), hasLength(1));
    expect(text.indexOf('line1'), lessThan(text.indexOf('hidden1')));
    expect(text.indexOf('hidden1'), lessThan(text.indexOf('hidden2')));
    expect(text.indexOf('hidden2'), lessThan(text.indexOf('live2')));

    await view.detach();
    await session.close();
  });

  test('隐藏期间输出超过缓冲上限后恢复可见，补齐截断提示与最新保留正文', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    final view = SessionTerminalAttachment(session);
    await view.ready;
    shell.emit('start\r\n');
    await Future<void>.delayed(Duration.zero);

    view.setActive(false);
    final big = 'x' * (kSessionBufferLimit ~/ 2);
    shell.emit('$big\r\n');
    shell.emit('$big\r\n');
    shell.emit('tail-after-wrap\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(view.terminal.buffer.getText(), isNot(contains('tail-after-wrap')));

    view.setActive(true);
    shell.emit('after-resume\r\n');
    await Future<void>.delayed(Duration.zero);
    final text = view.terminal.buffer.getText();
    expect(text, contains('缓冲已截断'));
    expect(RegExp('tail-after-wrap').allMatches(text), hasLength(1));
    expect(RegExp('after-resume').allMatches(text), hasLength(1));

    await view.detach();
    await session.close();
  });

  test('焦点预览隐藏时暂停订阅，切回可见时只补齐本次执行输出', () async {
    final session = await pool.create();
    final shell = backend.shells.single;
    await session.exec('run', background: true);
    final id = session.executionId!;
    final preview = SessionTerminalAttachment(session, previewExecutionId: id);
    await preview.ready;
    expect(preview.isSubscribed, isTrue);

    shell.emit('part1\r\n');
    await Future<void>.delayed(Duration.zero);
    preview.setPreviewVisible(false);
    expect(preview.isSubscribed, isFalse);

    shell.emit('part2\r\n');
    await Future<void>.delayed(Duration.zero);
    expect(preview.terminal.buffer.getText(), isNot(contains('part2')));

    preview.setPreviewVisible(true);
    expect(preview.isSubscribed, isTrue);
    shell.emit('part3\r\n');
    await Future<void>.delayed(Duration.zero);

    final text = preview.terminal.buffer.getText();
    expect(RegExp('part1').allMatches(text), hasLength(1));
    expect(RegExp('part2').allMatches(text), hasLength(1));
    expect(RegExp('part3').allMatches(text), hasLength(1));

    await preview.detach();
    await session.close();
  });

  testWidgets('状态栏显示执行耗时、跟随输出入口与已关闭只读态', (tester) async {
    final session = await pool.create();
    final view = SessionTerminalAttachment(session);
    await session.exec('run', background: true);
    var dismissed = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AiSessionStatusBar(
            view: view,
            onDismissClosed: () => dismissed++,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('AI 执行中 · 00:00'), findsOneWidget);
    expect(find.text('跟随输出'), findsNothing);

    view.followingOutput.value = false;
    await tester.pump();
    expect(find.text('跟随输出'), findsOneWidget);
    await tester.tap(find.text('跟随输出'));
    await tester.pump();
    expect(view.followingOutput.value, isTrue);
    expect(find.text('跟随输出'), findsNothing);

    await tester.runAsync(session.close);
    await tester.pump();
    expect(find.text('会话已关闭 · 仅可查看历史'), findsOneWidget);
    expect(find.text('中断'), findsNothing);
    await tester.tap(find.text('关闭视图'));
    expect(dismissed, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(view.detach);
    await tester.pump(Duration.zero);
  });
}
