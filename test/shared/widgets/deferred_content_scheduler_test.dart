import 'package:aetherlink_flutter/shared/widgets/deferred_content.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final scheduler = DeferredContentScheduler.instance;

  testWidgets('放不下的下一项留到下一帧', (tester) async {
    final ran = <String>[];
    scheduler.enqueue(DeferredContentScheduler.frameBudget, () {
      ran.add('big');
    });
    scheduler.enqueue(1600, () => ran.add('small'));

    await tester.pump();
    expect(ran, ['small']);

    await tester.pump();
    expect(ran, ['small', 'big']);
    await tester.pumpAndSettle();
  });

  testWidgets('队列刚清空的那一帧仍算忙', (tester) async {
    scheduler.enqueue(2000, () {});
    expect(scheduler.isBusy, isTrue);

    await tester.pump();
    expect(scheduler.isBusy, isTrue);

    await tester.pump();
    expect(scheduler.isBusy, isFalse);
  });
}
