import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

void main() {
  testWidgets('开关行只暴露一个带名称、状态和操作的读屏节点', (tester) async {
    final semantics = tester.ensureSemantics();
    addTearDown(semantics.dispose);
    var value = false;
    var changes = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SettingsSwitchRow(
              title: '加密备份',
              subtitle: '需要密码才能恢复',
              value: value,
              onChanged: (next) {
                setState(() {
                  value = next;
                  changes++;
                });
              },
            ),
          ),
        ),
      ),
    );

    final row = find.bySemanticsLabel('加密备份\n需要密码才能恢复');
    expect(row, findsOneWidget);
    final node = tester.getSemantics(row);
    expect(
      node,
      isSemantics(
        hasToggledState: true,
        isToggled: false,
        hasTapAction: true,
      ),
    );
    expect(node.childrenCount, 0);

    node.owner!.performAction(node.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(changes, 1);
    expect(tester.getSemantics(row), isSemantics(isToggled: true));

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(changes, 2);
    expect(tester.getSemantics(row), isSemantics(isToggled: false));
  });

  testWidgets('两个密码框分别带有名称及密码输入语义', (tester) async {
    final semantics = tester.ensureSemantics();
    addTearDown(semantics.dispose);
    const labels = ['设置密码', '确认密码'];

    await tester.pumpWidget(
      const MaterialApp(
        home: SettingsScaffold(
          title: '备份',
          children: [
            SettingsField(label: '设置密码', obscure: true),
            SettingsField(label: '确认密码', obscure: true),
          ],
        ),
      ),
    );

    for (final label in labels) {
      final field = find.bySemanticsLabel(label);
      expect(field, findsOneWidget);
      expect(
        tester.getSemantics(field),
        isSemantics(isTextField: true, isObscured: true, hasTapAction: true),
      );
    }
  });
}
