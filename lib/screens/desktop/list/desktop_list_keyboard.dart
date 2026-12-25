// ============================================================================
// WP-09 · 笔记列表键盘导航与多选纯逻辑（无 Flutter 平台依赖）
//
// 输入「当前有序 id 列表 + 选中 / 多选 / 锚点状态」，输出新的选择状态与待触发
// 动作（打开 / 删除）。主控（列表连接器 / 壳层快捷键）只负责把真实事件映射到
// 这里的纯函数，再把结果写回 `DesktopWorkspaceController` 与业务回调。
//
// 本文件不引用 Flutter、不碰 SharedPreferences、不碰平台通道，可直接单测。
// ============================================================================

/// 键盘 / 指针交互产出的待执行动作。
enum DesktopListKeyboardAction {
  /// 无动作（仅选择态变化或边界停住）。
  none,

  /// Enter：打开（选中 / 打开）当前焦点笔记。
  open,

  /// Delete：删除待删集合（多选集非空时为多选集，否则为当前焦点条目）。
  delete,
}

/// 一次交互后的列表选择状态。
class DesktopListKeyboardState {
  const DesktopListKeyboardState({
    required this.orderedIds,
    this.selectedId,
    this.multiSelectIds = const <String>{},
    this.anchorId,
    this.isAllSelected = false,
  });

  /// 当前可见列表的有序 id（与界面展示顺序一致）。
  final List<String> orderedIds;

  /// 当前焦点 / 单选 id。
  final String? selectedId;

  /// 多选集合（不可变视图由调用方维护）。
  final Set<String> multiSelectIds;

  /// Shift 区间选择的锚点 id；Ctrl+Click 切换不改动锚点。
  final String? anchorId;

  /// 是否把当前有序列表全量选中。
  final bool isAllSelected;

  DesktopListKeyboardState copyWith({
    List<String>? orderedIds,
    String? selectedId,
    Set<String>? multiSelectIds,
    String? anchorId,
    bool? isAllSelected,
  }) {
    return DesktopListKeyboardState(
      orderedIds: orderedIds ?? this.orderedIds,
      selectedId: selectedId ?? this.selectedId,
      multiSelectIds: multiSelectIds ?? this.multiSelectIds,
      anchorId: anchorId ?? this.anchorId,
      isAllSelected: isAllSelected ?? this.isAllSelected,
    );
  }

  /// 计算多选集合是否等于当前有序列表全量。
  bool _computeAllSelected(Set<String> ids) {
    if (orderedIds.isEmpty) {
      return false;
    }
    return ids.length == orderedIds.length && ids.every(orderedIds.contains);
  }
}

/// 纯逻辑计算结果：新状态 + 待触发动作与待删除 id 集合。
class DesktopListKeyboardResult {
  const DesktopListKeyboardResult({
    required this.state,
    this.action = DesktopListKeyboardAction.none,
    this.deleteIds = const <String>{},
  });

  final DesktopListKeyboardState state;
  final DesktopListKeyboardAction action;
  final Set<String> deleteIds;
}

int _indexOf(List<String> ids, String? id) {
  if (id == null) {
    return -1;
  }
  return ids.indexOf(id);
}

/// Delete 键待删集合：多选集非空时删多选集，否则删当前焦点条目。
Set<String> resolveDeleteIds(DesktopListKeyboardState state) {
  if (state.multiSelectIds.isNotEmpty) {
    return Set<String>.unmodifiable(state.multiSelectIds);
  }
  final selected = state.selectedId;
  return selected == null ? const <String>{} : <String>{selected};
}

/// ↑：焦点上移一条；已在首行（或列表为空）时停住，不循环回绕。
DesktopListKeyboardResult moveUp(DesktopListKeyboardState state) {
  final ids = state.orderedIds;
  if (ids.isEmpty) {
    return DesktopListKeyboardResult(state: state);
  }
  final index = _indexOf(ids, state.selectedId);
  if (index <= 0) {
    // 空选中：↑ 落到末条（与 ↓ 落到首条对称）；已在首行则停住。
    if (index == -1) {
      final next = ids.last;
      return DesktopListKeyboardResult(
        state: state.copyWith(selectedId: next, anchorId: next),
      );
    }
    return DesktopListKeyboardResult(state: state);
  }
  final next = ids[index - 1];
  return DesktopListKeyboardResult(
    state: state.copyWith(selectedId: next, anchorId: next),
  );
}

/// ↓：焦点下移一条；已在末行（或列表为空）时停住，不循环回绕。
DesktopListKeyboardResult moveDown(DesktopListKeyboardState state) {
  final ids = state.orderedIds;
  if (ids.isEmpty) {
    return DesktopListKeyboardResult(state: state);
  }
  final index = _indexOf(ids, state.selectedId);
  if (index >= ids.length - 1) {
    if (index == -1) {
      final next = ids.first;
      return DesktopListKeyboardResult(
        state: state.copyWith(selectedId: next, anchorId: next),
      );
    }
    return DesktopListKeyboardResult(state: state);
  }
  final next = ids[index + 1];
  return DesktopListKeyboardResult(
    state: state.copyWith(selectedId: next, anchorId: next),
  );
}

/// Enter：触发打开当前焦点条目；选择态不变。
DesktopListKeyboardResult enter(DesktopListKeyboardState state) {
  if (state.selectedId == null) {
    return DesktopListKeyboardResult(state: state);
  }
  return DesktopListKeyboardResult(
    state: state,
    action: DesktopListKeyboardAction.open,
    deleteIds: <String>{state.selectedId!},
  );
}

/// Delete：返回待删集合（多选集优先，否则当前焦点条目），动作 = delete。
DesktopListKeyboardResult deleteKey(DesktopListKeyboardState state) {
  final deleteIds = resolveDeleteIds(state);
  if (deleteIds.isEmpty) {
    return DesktopListKeyboardResult(state: state);
  }
  return DesktopListKeyboardResult(
    state: state,
    action: DesktopListKeyboardAction.delete,
    deleteIds: Set<String>.unmodifiable(deleteIds),
  );
}

/// Ctrl/Cmd+Click：切换该 id 在多选集合中的显隐；锚点保留不变。
///
/// - 切换后焦点落到被点击条目；锚点原本为空时以被点击条目初始化。
/// - 普通单击（非 Ctrl）由主控直接走 `selectOnly`：单选并清空多选。
DesktopListKeyboardResult ctrlClick(
  DesktopListKeyboardState state,
  String id,
) {
  if (!state.orderedIds.contains(id)) {
    return DesktopListKeyboardResult(state: state);
  }
  final nextMulti = Set<String>.of(state.multiSelectIds);
  if (!nextMulti.remove(id)) {
    nextMulti.add(id);
  }
  final anchor = state.anchorId ?? id;
  final nextState = DesktopListKeyboardState(
    orderedIds: state.orderedIds,
    selectedId: id,
    multiSelectIds: Set<String>.unmodifiable(nextMulti),
    anchorId: anchor,
    isAllSelected: state._computeAllSelected(nextMulti),
  );
  return DesktopListKeyboardResult(state: nextState);
}

/// Shift+Click：以锚点（无锚点时用当前焦点）到目标 id 的连续区间替换多选集；
/// 锚点不变。
DesktopListKeyboardResult shiftClick(
  DesktopListKeyboardState state,
  String id,
) {
  if (!state.orderedIds.contains(id)) {
    return DesktopListKeyboardResult(state: state);
  }
  final anchor = state.anchorId ?? state.selectedId;
  final anchorIndex = _indexOf(state.orderedIds, anchor);
  if (anchorIndex == -1) {
    // 没有可用锚点：退化为单选该条目。
    final nextState = DesktopListKeyboardState(
      orderedIds: state.orderedIds,
      selectedId: id,
      anchorId: id,
    );
    return DesktopListKeyboardResult(state: nextState);
  }
  final targetIndex = state.orderedIds.indexOf(id);
  final low = anchorIndex < targetIndex ? anchorIndex : targetIndex;
  final high = anchorIndex > targetIndex ? anchorIndex : targetIndex;
  final range = <String>{
    for (var i = low; i <= high; i++) state.orderedIds[i],
  };
  final nextState = DesktopListKeyboardState(
    orderedIds: state.orderedIds,
    selectedId: id,
    multiSelectIds: Set<String>.unmodifiable(range),
    anchorId: state.anchorId ?? state.selectedId,
    isAllSelected: state._computeAllSelected(range),
  );
  return DesktopListKeyboardResult(state: nextState);
}

/// 普通单击：单选该条目并清空多选集合；锚点落到该条目。
DesktopListKeyboardResult selectOnly(
  DesktopListKeyboardState state,
  String id,
) {
  if (!state.orderedIds.contains(id)) {
    return DesktopListKeyboardResult(state: state);
  }
  final nextState = DesktopListKeyboardState(
    orderedIds: state.orderedIds,
    selectedId: id,
    anchorId: id,
  );
  return DesktopListKeyboardResult(state: nextState);
}

/// Ctrl/Cmd+A：全选当前有序列表。
DesktopListKeyboardResult selectAll(DesktopListKeyboardState state) {
  final all = Set<String>.unmodifiable(List<String>.of(state.orderedIds));
  final nextState = DesktopListKeyboardState(
    orderedIds: state.orderedIds,
    selectedId: state.selectedId,
    multiSelectIds: all,
    anchorId: state.anchorId,
    isAllSelected: state.orderedIds.isNotEmpty,
  );
  return DesktopListKeyboardResult(state: nextState);
}
