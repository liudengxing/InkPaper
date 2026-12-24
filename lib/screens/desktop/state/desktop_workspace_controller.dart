import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';

/// 桌面工作区视图状态：当前分区 / 标签、选中笔记与缓存、草稿态、多选集合、
/// 设置工作区显隐与当前 location。
///
/// 纯状态层：不碰 `AppProvider`、不碰 BuildContext，变更通过 [notifyListeners]
/// 广播，视图壳与各栏按需订阅。
class DesktopWorkspaceController extends ChangeNotifier {
  DesktopSection _section = DesktopSection.all;
  String? _activeTag;
  String? _selectedNoteId;
  Note? _cachedSelectedNote;
  bool _creatingDraft = false;
  String? _draftSeed;
  final Set<String> _multiSelectIds = <String>{};
  bool _settingsOpen = false;
  String _settingsLocation = '/preferences';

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

  /// 多选集合占位（WP-09 批量操作接入；当前为空）。
  Set<String> get multiSelectIds => Set<String>.unmodifiable(_multiSelectIds);

  /// 设置工作区是否打开（打开后替换三栏 body）。
  bool get settingsOpen => _settingsOpen;

  /// 设置工作区左侧目录当前 location。
  String get settingsLocation => _settingsLocation;

  bool get hasSelection => _selectedNoteId != null;

  /// 切换到指定分区；标签分区由 [selectTag] 单独处理。
  void selectSection(DesktopSection section) {
    _section = section;
    _activeTag = null;
    notifyListeners();
  }

  /// 选中某个标签路径。
  void selectTag(String tag) {
    _section = DesktopSection.tag;
    _activeTag = tag;
    notifyListeners();
  }

  /// 选中一篇已有笔记，退出草稿态。
  void selectNote(Note note) {
    _creatingDraft = false;
    _draftSeed = null;
    _selectedNoteId = note.id;
    _cachedSelectedNote = note;
    notifyListeners();
  }

  /// 进入新建草稿态；[seed] 为预填正文。
  void startNewNote({String? seed}) {
    _creatingDraft = true;
    _draftSeed = seed ?? '';
    _selectedNoteId = null;
    _cachedSelectedNote = null;
    notifyListeners();
  }

  /// 放弃草稿。
  void cancelDraft() {
    _creatingDraft = false;
    _draftSeed = null;
    notifyListeners();
  }

  /// 草稿首次落库成功后，把选中态切到新笔记。
  void onDraftCreated(Note note) {
    _creatingDraft = false;
    _draftSeed = null;
    _selectedNoteId = note.id;
    _cachedSelectedNote = note;
    notifyListeners();
  }

  /// 笔记被删除后：若删的是当前选中项，清空选中态。
  void onNoteDeleted(Note note) {
    if (_selectedNoteId == note.id) {
      _selectedNoteId = null;
      _cachedSelectedNote = null;
    }
    notifyListeners();
  }

  /// 清空选中态（provider 中找不到对应笔记时的兜底）。
  void clearSelection() {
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
    notifyListeners();
  }

  /// 清空多选集合。
  void clearMultiSelect() {
    if (_multiSelectIds.isEmpty) {
      return;
    }
    _multiSelectIds.clear();
    notifyListeners();
  }

  /// 原子替换多选集合（`Shift+Click` 连续区间选 / `Ctrl+A` 全选用）。
  ///
  /// 一次性写入并只广播一次，避免逐条 toggle 造成中间态重建。
  void setMultiSelect(Set<String> ids) {
    _multiSelectIds
      ..clear()
      ..addAll(ids);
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
