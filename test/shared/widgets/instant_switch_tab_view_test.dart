import 'package:aetherlink_flutter/shared/widgets/instant_switch_tab_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('lazy 模式只构建看过的标签页，看过的保留', (tester) async {
    final controller = TabController(length: 3, vsync: tester);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: InstantSwitchTabView(
          controller: controller,
          lazy: true,
          children: const [Text('a'), Text('b'), Text('c')],
        ),
      ),
    );
    Finder tab(String label) => find.text(label, skipOffstage: false);

    expect(tab('a'), findsOneWidget);
    expect(tab('b'), findsNothing);
    expect(tab('c'), findsNothing);

    controller.index = 2;
    await tester.pump();

    expect(tab('a'), findsOneWidget);
    expect(tab('b'), findsNothing);
    expect(find.text('c'), findsOneWidget);
  });
}
