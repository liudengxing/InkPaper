import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';

/// 右侧主工作区当前展示的视图（左侧导航栏常驻）。
enum DesktopWorkspaceView {
  /// 笔记三栏（导航 + 列表 + 编辑区）。
  notes,

  /// 待办中心（聚合全库待办）。
  todo,

  /// 最近删除（本地回收站）。
  trash,

  /// 随机漫步。
  randomWalk,

  /// AI 洞察。
  aiInsight,

  /// 问笔记。
  noteChat,

  /// 2026 年终来信。
  annualLetter,

  /// WebDAV 同步冲突对比与解决。
  syncConflict,

  /// 远端归档回收站。
  remoteTrash,
}

/// 桌面工作区视图状态：当前分区 / 标签、选中笔记与缓存、草稿态、多选集合、
/// 设置工作区显隐与当前 location、主工作区视图与多标签页。
///
/// 纯状态层：不碰 `AppProvider`、不碰 BuildContext，变更通过 [notifyListeners]
/// 广播，视图壳与各栏按需订阅。
class DesktopWorkspaceController extends ChangeNotifier {
  DesktopSection _section = DesktopSection.all;
  String? _activeTag;
  String? _selectedNoteId;
  Note? _cachedSelectedNote;
  final Map<String, Note> _tabNotes = <String, Note>{};
  bool _creatingDraft = false;
  String? _draftSeed;
  int _draftRevision = 0;
  final Set<String> _multiSelectIds = <String>{};
  Set<String> _multiSelectSnapshot = const <String>{};
  bool _settingsOpen = false;
  String _settingsLocation = '/preferences';
  DesktopWorkspaceView _view = DesktopWorkspaceView.notes;
  final List<String> _openTabs = <String>[];
  List<String> _openTabsSnapshot = const <String>[];

  void _syncOpenTabsSnapshot() {
    _openTabsSnapshot = _openTabs.isEmpty
        ? const <String>[]
        : List<String>.unmodifiable(_openTabs);
  }

  void _syncMultiSelectSnapshot() {
    _multiSelectSnapshot = _multiSelectIds.isEmpty
        ? const <String>{}
        : Set<String>.unmodifiable(_multiSelectIds);
  }

  /// 当前右侧主工作区展示的视图。
  DesktopWorkspaceView get view => _view;

  /// 编辑区多标签页（按打开顺序排列的笔记 id；引用稳定，仅在变更时更新快照）。
  List<String> get openTabs => _openTabsSnapshot;

  /// 切换到指定主工作区视图（待办中心 / 回收站 / 内嵌工作区等）。
  void setView(DesktopWorkspaceView view) {
    if (_view == view) {
      return;
    }
    _view = view;
    notifyListeners();
  }

  /// 当前所在的笔记分区（全部 / 最近 / 置顶 / 待办 / 标签）。
  DesktopSection get section => _section;

  /// 分区为 [DesktopSection.tag] 时当前选中的标签路径。
  String? get activeTag => _activeTag;

  /// 当前选中笔记的 id；草稿态为 null。
  String? get selectedNoteId => _selectedNoteId;

  /// 最近一次选中的笔记实例（provider 缓存未命中时的兜底）。
  Note? get cachedSelectedNote => _cachedSelectedNote;

  /// 是否处于「新建草稿」态（编辑区还没落库）。
  bool get creatingDraft => _creatingDraft;

  /// 草稿预填的种子正文（快捷方式带入的标签前缀等）。
  String? get draftSeed => _draftSeed;

  /// 草稿会话版本号：每次 [startNewNote] 递增，用于连续新建草稿时重置编辑器。
  int get draftRevision => _draftRevision;

  /// 多选集合占位（WP-09 批量操作接入；引用稳定，仅在变更时更新快照）。
  Set<String> get multiSelectIds => _multiSelectSnapshot;

  /// 设置工作区是否打开（打开后替换三栏 body）。
  bool get settingsOpen => _settingsOpen;

  /// 设置工作区左侧目录当前 location。
  String get settingsLocation => _settingsLocation;

  bool get hasSelection => _selectedNoteId != null;

  /// 切换到指定分区；标签分区由 [selectTag] 单独处理。
  void selectSection(DesktopSection section) {
    _section = section;
    _activeTag = null;
    _view = DesktopWorkspaceView.notes;
    notifyListeners();
  }

  /// 选中某个标签路径。
  void selectTag(String tag) {
    _section = DesktopSection.tag;
    _activeTag = tag;
    _view = DesktopWorkspaceView.notes;
    notifyListeners();
  }

  /// 选中一篇已有笔记，退出草稿态；若该笔记未在标签页中则追加到当前激活页。
  void selectNote(Note note) {
    _creatingDraft = false;
    _draftSeed = null;
    _view = DesktopWorkspaceView.notes;
    _selectedNoteId = note.id;
    _cachedSelectedNote = note;
    _tabNotes[note.id] = note;
    if (!_openTabs.contains(note.id)) {
      _openTabs.add(note.id);
      _syncOpenTabsSnapshot();
    }
    notifyListeners();
  }

  /// 在新标签页中打开笔记（右键「在新标签页打开」/ 中键点击）；已打开则激活。
  void openTab(String noteId, {Note? note}) {
    _creatingDraft = false;
    _draftSeed = null;
    _view = DesktopWorkspaceView.notes;
    if (!_openTabs.contains(noteId)) {
      _openTabs.add(noteId);
      _syncOpenTabsSnapshot();
    }
    _selectedNoteId = noteId;
    if (note != null && note.id == noteId) {
      _tabNotes[noteId] = note;
      _cachedSelectedNote = note;
    } else {
      _cachedSelectedNote = _tabNotes[noteId];
    }
    notifyListeners();
  }

  /// 关闭指定标签页；关闭当前激活页时自动切到相邻标签（优先右侧，其次左侧）。
  void closeTab(String noteId) {
    final index = _openTabs.indexOf(noteId);
    if (index < 0) {
      return;
    }
    final wasActive = _selectedNoteId == noteId;
    _openTabs.removeAt(index);
    _syncOpenTabsSnapshot();
    _tabNotes.remove(noteId);
    if (wasActive) {
      if (_openTabs.isEmpty) {
        _selectedNoteId = null;
        _cachedSelectedNote = null;
      } else {
        final nextIndex =
            index < _openTabs.length ? index : _openTabs.length - 1;
        final nextId = _openTabs[nextIndex];
        _selectedNoteId = nextId;
        _cachedSelectedNote = _tabNotes[nextId];
      }
    }
    notifyListeners();
  }

  /// 关闭除 [keepId] 之外的全部标签页；若保留项存在则同时激活它。
  void closeOtherTabs(String keepId) {
    if (!_openTabs.contains(keepId)) {
      return;
    }
    _openTabs
      ..clear()
      ..add(keepId);
    _syncOpenTabsSnapshot();
    _tabNotes.removeWhere((id, _) => id != keepId);
    if (_selectedNoteId != keepId) {
      _selectedNoteId = keepId;
      _cachedSelectedNote = _tabNotes[keepId];
    }
    notifyListeners();
  }

  /// 关闭全部标签页并清空笔记选中态（不影响草稿）。
  void closeAllTabs() {
    if (_openTabs.isEmpty) {
      return;
    }
    _openTabs.clear();
    _syncOpenTabsSnapshot();
    _tabNotes.clear();
    _selectedNoteId = null;
    _cachedSelectedNote = null;
    notifyListeners();
  }

  /// 进入新建草稿态；[seed] 为预填正文。
  void startNewNote({String? seed}) {
    _creatingDraft = true;
    _draftSeed = seed ?? '';
    _draftRevision++;
    _selectedNoteId = null;
    _cachedSelectedNote = null;
    _view = DesktopWorkspaceView.notes;
    notifyListeners();
  }

  /// 放弃草稿。
  void cancelDraft() {
    _creatingDraft = false;
    _draftSeed = null;
    notifyListeners();
  }

  /// 草稿首次落库成功后，把选中态切到新笔记并追加标签页。
  void onDraftCreated(Note note) {
    _creatingDraft = false;
    _draftSeed = null;
    _selectedNoteId = note.id;
    _cachedSelectedNote = note;
    _tabNotes[note.id] = note;
    _view = DesktopWorkspaceView.notes;
    if (!_openTabs.contains(note.id)) {
      _openTabs.add(note.id);
      _syncOpenTabsSnapshot();
    }
    notifyListeners();
  }

  /// 笔记被删除后：从标签页移除；若删的是当前选中项，清空或切到相邻标签。
  void onNoteDeleted(Note note) {
    removeDeletedTabs(<String>{note.id});
  }

  /// 批量移除已删除笔记对应的标签页；若当前选中项被移除，自动切到相邻存活标签或清空。
  void removeDeletedTabs(Set<String> ids) {
    if (ids.isEmpty) {
      return;
    }
    var changed = false;
    var removedActiveIndex = -1;
    final selectedId = _selectedNoteId;
    if (selectedId != null && ids.contains(selectedId)) {
      removedActiveIndex = _openTabs.indexOf(selectedId);
    }
    final beforeLen = _openTabs.length;
    _openTabs.removeWhere(ids.contains);
    if (_openTabs.length != beforeLen) {
      _syncOpenTabsSnapshot();
      changed = true;
    }
    for (final id in ids) {
      if (_tabNotes.remove(id) != null) {
        changed = true;
      }
    }
    if (selectedId != null && ids.contains(selectedId)) {
      changed = true;
      if (_openTabs.isEmpty) {
        _selectedNoteId = null;
        _cachedSelectedNote = null;
      } else {
        final nextIndex =
            removedActiveIndex >= 0 && removedActiveIndex < _openTabs.length
                ? removedActiveIndex
                : _openTabs.length - 1;
        final nextId = _openTabs[nextIndex];
        _selectedNoteId = nextId;
        _cachedSelectedNote = _tabNotes[nextId];
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// 按 id 取回已打开标签页缓存的笔记快照（用于不在当前分页内的较旧笔记）。
  Note? cachedNoteFor(String id) => _tabNotes[id];

  /// 清空选中态（provider 中找不到对应笔记时的兜底）。
  void clearSelection() {
    if (_selectedNoteId != null) {
      _tabNotes.remove(_selectedNoteId);
    }
    _selectedNoteId = null;
    _cachedSelectedNote = null;
    notifyListeners();
  }

  /// 打开设置工作区；[location] 为左侧目录项路径。
  void openSettings(String location) {
    _settingsLocation = location;
    _settingsOpen = true;
    notifyListeners();
  }

  Future<void> Function()? _flushEditor;

  /// 注册当前编辑器的落盘回调（供批量操作在写库前刷新未保存正文）。
  void setFlushEditorCallback(Future<void> Function()? callback) {
    _flushEditor = callback;
  }

  /// 调用已注册的编辑器落盘回调（未注册时为无操作）。
  Future<void> flushEditor() async {
    final cb = _flushEditor;
    if (cb != null) {
      await cb();
    }
  }

  /// 退出设置工作区，回到三栏笔记壳。
  void closeSettings() {
    if (!_settingsOpen) {
      return;
    }
    _settingsOpen = false;
    notifyListeners();
  }

  /// 切换多选集合里的某条笔记。
  void toggleMultiSelect(String noteId) {
    if (!_multiSelectIds.remove(noteId)) {
      _multiSelectIds.add(noteId);
    }
    _syncMultiSelectSnapshot();
    notifyListeners();
  }

  /// 清空多选集合。
  void clearMultiSelect() {
    if (_multiSelectIds.isEmpty) {
      return;
    }
    _multiSelectIds.clear();
    _syncMultiSelectSnapshot();
    notifyListeners();
  }

  /// 原子替换多选集合（`Shift+Click` 连续区间选 / `Ctrl+A` 全选用）。
  ///
  /// 一次性写入并只广播一次，避免逐条 toggle 造成中间态重建。
  void setMultiSelect(Set<String> ids) {
    _multiSelectIds
      ..clear()
      ..addAll(ids);
    _syncMultiSelectSnapshot();
    notifyListeners();
  }

  /// 标签被重命名后：若当前正停在旧标签（或其子标签）上，跟随换成新路径。
  void retagActiveTag(String oldTag, String newTag) {
    final active = _activeTag;
    if (active == null) {
      return;
    }
    if (active == oldTag || active.startsWith('$oldTag/')) {
      _activeTag = newTag + active.substring(oldTag.length);
      notifyListeners();
    }
  }
}
