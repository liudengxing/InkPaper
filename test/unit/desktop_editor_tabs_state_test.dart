// ============================================================================
// WP-10 · 编辑区标签页纯逻辑测试
// 覆盖：关闭其他（保留指定 id、顺序保持、keepId 不存在兜底）、关闭全部。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';

void main() {
  final tabs = <DesktopEditorTab>[
    const DesktopEditorTab(id: 'a', title: '笔记 A'),
    const DesktopEditorTab(id: 'b', title: '笔记 B', isDirty: true),
    const DesktopEditorTab(id: 'c', title: '笔记 C'),
  ];

  test('closeOthers：除 keepId 外返回待关闭 id，保持原顺序', () {
    final toClose = DesktopEditorTab.closeOthers(tabs, 'b');

    expect(toClose, <String>['a', 'c']);
  });

  test('closeOthers：keepId 不存在时返回空列表', () {
    final toClose = DesktopEditorTab.closeOthers(tabs, 'missing');

    expect(toClose, isEmpty);
  });

  test('closeOthers：keepId 本身不会被列入待关闭', () {
    final toClose = DesktopEditorTab.closeOthers(tabs, 'a');

    expect(toClose, <String>['b', 'c']);
    expect(toClose, isNot(contains('a')));
  });

  test('closeAll：返回全部标签 id，保持原顺序', () {
    final toClose = DesktopEditorTab.closeAll(tabs);

    expect(toClose, <String>['a', 'b', 'c']);
  });

  test('空标签列表：两类操作都返回空', () {
    expect(DesktopEditorTab.closeOthers(const [], 'x'), isEmpty);
    expect(DesktopEditorTab.closeAll(const []), isEmpty);
  });
}
