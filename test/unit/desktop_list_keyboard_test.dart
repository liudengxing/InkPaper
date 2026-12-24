// ============================================================================
// WP-09 · 键盘导航纯逻辑测试
// 覆盖：↑/↓ 边界停住、Enter 打开、Delete 待删集合、Ctrl+Click 切换保留锚点、
// Shift+Click 连续区间替换、Ctrl+A 全选与 isAllSelected、非法 id 兜底。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/list/desktop_list_keyboard.dart';

DesktopListKeyboardState _state(
  List<String> ids, {
  String? selected,
  Set<String> multi = const {},
  String? anchor,
}) {
  return DesktopListKeyboardState(
    orderedIds: List<String>.of(ids),
    selectedId: selected,
    multiSelectIds: Set<String>.of(multi),
    anchorId: anchor,
  );
}

void main() {
  group('↑ / ↓ 焦点移动', () {
    test('空选中时 ↓ 落到首条，↑ 落到末条', () {
      final state = _state(<String>['a', 'b', 'c']);

      final down = moveDown(state);
      expect(down.state.selectedId, 'a');
      expect(down.action, DesktopListKeyboardAction.none);

      final up = moveUp(state);
      expect(up.state.selectedId, 'c');
    });

    test('↓ 逐条下移，末行停住不回绕', () {
      var state = _state(<String>['a', 'b', 'c'], selected: 'a');

      state = moveDown(state).state;
      expect(state.selectedId, 'b');
      state = moveDown(state).state;
      expect(state.selectedId, 'c');

      final stopped = moveDown(state);
      expect(stopped.state.selectedId, 'c');
      expect(stopped.state.orderedIds, <String>['a', 'b', 'c']);
    });

    test('↑ 逐条上移，首行停住不回绕', () {
      var state = _state(<String>['a', 'b', 'c'], selected: 'c');

      state = moveUp(state).state;
      expect(state.selectedId, 'b');
      state = moveUp(state).state;
      expect(state.selectedId, 'a');

      final stopped = moveUp(state);
      expect(stopped.state.selectedId, 'a');
    });

    test('空列表移动保持原状', () {
      final state = _state(<String>[]);
      expect(moveUp(state).state.selectedId, isNull);
      expect(moveDown(state).state.selectedId, isNull);
    });
  });

  group('Enter 打开', () {
    test('Enter 触发 open 并返回当前焦点 id', () {
      final state = _state(<String>['a', 'b'], selected: 'b');
      final result = enter(state);

      expect(result.action, DesktopListKeyboardAction.open);
      expect(result.deleteIds, <String>{'b'});
      expect(result.state.selectedId, 'b');
    });

    test('无选中时 Enter 无动作', () {
      final state = _state(<String>['a', 'b']);
      final result = enter(state);
      expect(result.action, DesktopListKeyboardAction.none);
      expect(result.deleteIds, isEmpty);
    });
  });

  group('Delete 待删集合', () {
    test('单选时删除当前焦点条目', () {
      final state = _state(<String>['a', 'b'], selected: 'a');
      final result = deleteKey(state);

      expect(result.action, DesktopListKeyboardAction.delete);
      expect(result.deleteIds, <String>{'a'});
    });

    test('多选非空时删除多选集，优先于单选', () {
      final state = _state(
        <String>['a', 'b', 'c'],
        selected: 'a',
        multi: <String>{'b', 'c'},
      );
      final result = deleteKey(state);

      expect(result.action, DesktopListKeyboardAction.delete);
      expect(result.deleteIds, <String>{'b', 'c'});
    });

    test('无选中且无多选时无动作', () {
      final state = _state(<String>['a', 'b']);
      final result = deleteKey(state);
      expect(result.action, DesktopListKeyboardAction.none);
      expect(result.deleteIds, isEmpty);
    });

    test('resolveDeleteIds 兜底：多选优先，否则单选', () {
      expect(
        resolveDeleteIds(_state(<String>['a'], selected: 'a')),
        <String>{'a'},
      );
      expect(
        resolveDeleteIds(
          _state(<String>['a'], multi: <String>{'a'}),
        ),
        <String>{'a'},
      );
      expect(resolveDeleteIds(_state(<String>[])), isEmpty);
    });
  });

  group('Ctrl/Cmd+Click 切换多选', () {
    test('加入 / 移除切换，锚点保留', () {
      var state = _state(<String>['a', 'b', 'c'], selected: 'a', anchor: 'a');

      state = ctrlClick(state, 'b').state;
      expect(state.multiSelectIds, <String>{'b'});
      expect(state.anchorId, 'a');
      expect(state.selectedId, 'b');

      state = ctrlClick(state, 'c').state;
      expect(state.multiSelectIds, <String>{'b', 'c'});

      state = ctrlClick(state, 'b').state;
      expect(state.multiSelectIds, <String>{'c'});
      expect(state.anchorId, 'a');
    });

    test('锚点为空时以被点击条目初始化锚点', () {
      final state = _state(<String>['a', 'b'], selected: 'a');
      final result = ctrlClick(state, 'b');
      expect(result.state.anchorId, 'b');
    });

    test('点击不在列表中的 id 保持原状', () {
      final state = _state(<String>['a', 'b'], selected: 'a');
      final result = ctrlClick(state, 'zzz');
      expect(result.state.multiSelectIds, isEmpty);
      expect(result.state.selectedId, 'a');
    });
  });

  group('Shift+Click 区间选择', () {
    test('锚点到目标的连续区间替换多选集，锚点不变', () {
      final state = _state(
        <String>['a', 'b', 'c', 'd', 'e'],
        selected: 'b',
        anchor: 'b',
      );

      final result = shiftClick(state, 'd');
      expect(result.state.multiSelectIds, <String>{'b', 'c', 'd'});
      expect(result.state.anchorId, 'b');
      expect(result.state.selectedId, 'd');
      expect(result.state.isAllSelected, isFalse);
    });

    test('反向区间（目标在锚点之前）同样连续闭合', () {
      final state = _state(
        <String>['a', 'b', 'c', 'd', 'e'],
        selected: 'd',
        anchor: 'd',
      );
      final result = shiftClick(state, 'b');
      expect(result.state.multiSelectIds, <String>{'b', 'c', 'd'});
      expect(result.state.anchorId, 'd');
    });

    test('无锚点时退化为单选该条目', () {
      final state = _state(<String>['a', 'b', 'c']);
      final result = shiftClick(state, 'c');
      expect(result.state.multiSelectIds, isEmpty);
      expect(result.state.selectedId, 'c');
      expect(result.state.anchorId, 'c');
    });
  });

  group('普通单击与全选', () {
    test('selectOnly 单选并清空多选集合', () {
      final state = _state(
        <String>['a', 'b', 'c'],
        selected: 'a',
        multi: <String>{'a', 'b'},
        anchor: 'a',
      );
      final result = selectOnly(state, 'c');
      expect(result.state.selectedId, 'c');
      expect(result.state.multiSelectIds, isEmpty);
      expect(result.state.anchorId, 'c');
    });

    test('Ctrl+A 全选并置位 isAllSelected', () {
      final state = _state(<String>['a', 'b', 'c'], selected: 'a');
      final result = selectAll(state);

      expect(result.state.multiSelectIds, <String>{'a', 'b', 'c'});
      expect(result.state.isAllSelected, isTrue);
      expect(result.state.selectedId, 'a');
      expect(result.state.anchorId, isNull);
    });

    test('空列表全选不置位 isAllSelected', () {
      final state = _state(<String>[]);
      final result = selectAll(state);
      expect(result.state.multiSelectIds, isEmpty);
      expect(result.state.isAllSelected, isFalse);
    });
  });
}
