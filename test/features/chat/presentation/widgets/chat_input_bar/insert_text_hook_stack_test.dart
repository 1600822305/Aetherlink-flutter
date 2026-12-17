import 'package:flutter_test/flutter_test.dart';

import 'package:aetherlink_flutter/features/chat/presentation/widgets/chat_input_bar/chat_input_bar.dart';

void main() {
  tearDown(ChatInputBar.debugResetInsertTextHooks);

  group('ChatInputBar insertTextHook 栈', () {
    test('没有输入框时为 null', () {
      expect(ChatInputBar.insertTextHook, isNull);
    });

    test('后挂载的在栈顶；它销毁后恢复到下面那个（聊天页 → 智能体页 → 返回）', () {
      final got = <String>[];
      void chat(String s) => got.add('chat:$s');
      void agent(String s) => got.add('agent:$s');

      ChatInputBar.registerInsertTextHook(chat);
      ChatInputBar.registerInsertTextHook(agent);
      ChatInputBar.insertTextHook!('a');

      ChatInputBar.unregisterInsertTextHook(agent);
      ChatInputBar.insertTextHook!('b');

      expect(got, ['agent:a', 'chat:b']);
    });

    test('新页面先挂载、旧页面后销毁（路由替换）时不会被清空', () {
      void oldBar(String _) {}
      void newBar(String _) {}

      ChatInputBar.registerInsertTextHook(oldBar);
      ChatInputBar.registerInsertTextHook(newBar);
      ChatInputBar.unregisterInsertTextHook(oldBar);

      expect(ChatInputBar.insertTextHook, same(newBar));
    });

    test('重复注册只保留一份并移到栈顶', () {
      void a(String _) {}
      void b(String _) {}

      ChatInputBar.registerInsertTextHook(a);
      ChatInputBar.registerInsertTextHook(b);
      ChatInputBar.registerInsertTextHook(a);
      expect(ChatInputBar.insertTextHook, same(a));

      ChatInputBar.unregisterInsertTextHook(a);
      expect(ChatInputBar.insertTextHook, same(b));

      ChatInputBar.unregisterInsertTextHook(b);
      expect(ChatInputBar.insertTextHook, isNull);
    });
  });
}
