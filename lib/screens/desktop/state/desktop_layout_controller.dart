import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 桌面布局持久化存储接口。
///
/// 抽象出来是为了让 [DesktopLayoutController] 可以用内存 fake 注入做单测，
/// 而不必依赖 `SharedPreferences.getInstance()` 的平台通道；生产实现默认走
/// [SharedPreferences]。
abstract class DesktopLayoutStore {
  Future<double?> readDouble(String key);

  Future<void> writeDouble(String key, double value);

  Future<bool?> readBool(String key);

  Future<void> writeBool(String key, bool value);

  /// 读取字符串偏好；未实现 / 无该键时回退 `null`。
  Future<String?> readString(String key) async => null;

  /// 写入字符串偏好；未实现时静默忽略。
  Future<void> writeString(String key, String value) async {}
}

/// 生产实现：读写 [SharedPreferences]。
class SharedPreferencesDesktopLayoutStore implements DesktopLayoutStore {
  const SharedPreferencesDesktopLayoutStore();

  @override
  Future<double?> readDouble(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getDouble(key);
  }

  @override
  Future<void> writeDouble(String key, double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(key, value);
  }

  @override
  Future<bool?> readBool(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(key);
  }

  @override
  Future<void> writeBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }

  @override
  Future<String?> readString(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> writeString(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }
}

/// 桌面布局状态：左栏宽、中栏宽、左栏折叠态、禅模式、编辑器预览模式。
///
/// 持久化经 [DesktopLayoutStore] 注入；缺省 / 读取失败时回退到与原硬编码
/// 一致的安全默认值（左栏 [DesktopTokens.navExpandedWidth]、中栏
/// [DesktopTokens.listWidth]）。
class DesktopLayoutController extends ChangeNotifier {
  DesktopLayoutController({DesktopLayoutStore? store})
      : _store = store ?? const SharedPreferencesDesktopLayoutStore();

  final DesktopLayoutStore _store;

  // ── 持久化 key（命名带 `desktop.layout.` 前缀，避免与既有偏好串键） ──────────
  static const String keyNavWidth = 'desktop.layout.navWidth';
  static const String keyListWidth = 'desktop.layout.listWidth';
  static const String keyNavCollapsed = 'desktop.layout.navCollapsed';
  static const String keyZenMode = 'desktop.layout.zenMode';

  /// 旧版编辑器预览布尔键（仅作文档降级兼容回退读取；新写入走 [keyEditorViewMode]）。
  static const String keyPreviewMode = 'desktop.layout.editorPreview';

  /// 编辑器三态视图持久化键（`edit` / `split` / `preview`）。
  static const String keyEditorViewMode = 'desktop.layout.editorView';

  /// v2.0 单画布 Live Preview 默认迁移标记（仅将旧版 `split` 一次性迁至 `edit`）。
  static const String keyLivePreviewMigrated =
      'desktop.layout.livePreviewV2Migrated';

  /// 浅色/液态玻璃纸面皮肤持久化键（`cleanWhite` / `warmPaper` / `liquidGlass`）。
  static const String keyPaperSkin = 'desktop.layout.paperSkin';

  /// 液态玻璃底景模式持久化键（`aurora` / `desktopMica` / `desktopAcrylic`）。
  static const String keyGlassBackdropMode = 'desktop.layout.glassBackdropMode';

  // ── 安全默认值与可拖范围（对齐纸本审美规范 4.1） ──────────────────────────
  static const double defaultNavWidth = DesktopTokens.navExpandedWidth;
  static const double defaultListWidth = DesktopTokens.listWidth;
  static const double minNavWidth = 180;
  static const double maxNavWidth = 320;
  static const double minListWidth = 240;
  static const double maxListWidth = 460;

  double _navWidth = defaultNavWidth;
  double _listWidth = defaultListWidth;
  bool _navWidthPendingPersist = false;
  bool _listWidthPendingPersist = false;
  bool _navCollapsed = false;
  bool _zenMode = false;
  EditorViewMode _viewMode = EditorViewMode.edit;
  DesktopPaperSkin _paperSkin = DesktopPaperSkin.cleanWhite;
  DesktopGlassBackdropMode _glassBackdropMode = DesktopGlassBackdropMode.aurora;
  bool _loaded = false;
  bool _disposed = false;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 左栏宽度（px）。
  double get navWidth => _navWidth;

  /// 中栏（笔记列表）宽度（px）。
  double get listWidth => _listWidth;

  /// 左栏是否折叠为图标栏。
  bool get navCollapsed => _navCollapsed;

  /// 禅模式（专注写作，隐藏左 / 中栏）。
  bool get zenMode => _zenMode;

  /// 编辑器三态视图：纯编辑 / 左右分栏 / 纯阅读预览。
  EditorViewMode get viewMode => _viewMode;

  /// 当前浅色/液态玻璃皮肤（素白 / 暖纸 / 液态玻璃）。
  DesktopPaperSkin get paperSkin => _paperSkin;

  /// 当前液态玻璃底景模式（内置极光 / 透视桌面 Mica / 透视桌面 Acrylic）。
  DesktopGlassBackdropMode get glassBackdropMode => _glassBackdropMode;

  /// 兼容旧接口：当前是否处于纯阅读预览（等价于 `viewMode == preview`）。
  bool get previewMode => _viewMode == EditorViewMode.preview;

  /// 是否已从存储加载过一次。
  bool get isLoaded => _loaded;

  /// 从存储恢复持久化状态；任何读取异常都保留安全默认值。
  Future<void> load() async {
    try {
      final nav = await _store.readDouble(keyNavWidth);
      final list = await _store.readDouble(keyListWidth);
      final collapsed = await _store.readBool(keyNavCollapsed);
      final zen = await _store.readBool(keyZenMode);
      final storedViewName = await _store.readString(keyEditorViewMode);
      final legacyPreview = await _store.readBool(keyPreviewMode);
      final migrated = await _store.readBool(keyLivePreviewMigrated) ?? false;
      final storedSkinName = await _store.readString(keyPaperSkin);
      final storedBackdropName = await _store.readString(keyGlassBackdropMode);
      if (nav != null) {
        _navWidth = _clamp(nav, minNavWidth, maxNavWidth);
      }
      if (list != null) {
        _listWidth = _clamp(list, minListWidth, maxListWidth);
      }
      if (collapsed != null) {
        _navCollapsed = collapsed;
      }
      if (zen != null) {
        _zenMode = zen;
      }
      final fromName = EditorViewModeX.fromPersistenceName(storedViewName);
      if (fromName != null) {
        if (!migrated && fromName == EditorViewMode.split) {
          _viewMode = EditorViewMode.edit;
          unawaited(_persistBool(keyLivePreviewMigrated, true));
          unawaited(
            _persistString(
              keyEditorViewMode,
              EditorViewMode.edit.persistenceName,
            ),
          );
          unawaited(_persistBool(keyPreviewMode, false));
        } else {
          _viewMode = fromName;
        }
      } else if (legacyPreview != null) {
        // 旧布尔键兼容回退：true → 纯阅读预览，false → 纯编辑。
        _viewMode =
            legacyPreview ? EditorViewMode.preview : EditorViewMode.edit;
      }
      if (storedSkinName != null) {
        _paperSkin = DesktopPaperSkin.fromPersistenceName(storedSkinName);
      }
      if (storedBackdropName != null) {
        _glassBackdropMode = DesktopGlassBackdropMode.fromPersistenceName(
          storedBackdropName,
        );
      }
    } on Object {
      // 存储不可用 / 缺字段：保留字段默认值，不阻塞界面。
    }
    if (_disposed) {
      return;
    }
    _loaded = true;
    _safeNotify();
  }

  void setNavWidth(double value, {bool persist = true}) {
    final next = _clamp(value, minNavWidth, maxNavWidth);
    final changed = (next - _navWidth).abs() >= 0.5;
    if (changed) {
      _navWidth = next;
    }
    if (persist) {
      if (changed || _navWidthPendingPersist) {
        _navWidthPendingPersist = false;
        unawaited(_persistDouble(keyNavWidth, _navWidth));
      }
    } else if (changed) {
      _navWidthPendingPersist = true;
    }
    if (changed) {
      _safeNotify();
    }
  }

  void setListWidth(double value, {bool persist = true}) {
    final next = _clamp(value, minListWidth, maxListWidth);
    final changed = (next - _listWidth).abs() >= 0.5;
    if (changed) {
      _listWidth = next;
    }
    if (persist) {
      if (changed || _listWidthPendingPersist) {
        _listWidthPendingPersist = false;
        unawaited(_persistDouble(keyListWidth, _listWidth));
      }
    } else if (changed) {
      _listWidthPendingPersist = true;
    }
    if (changed) {
      _safeNotify();
    }
  }

  /// 将拖拽期间暂存的栏宽一次性落盘，避免 60–120fps 拖动触发高频磁盘写入。
  void flushWidthPersistence() {
    if (_navWidthPendingPersist) {
      _navWidthPendingPersist = false;
      unawaited(_persistDouble(keyNavWidth, _navWidth));
    }
    if (_listWidthPendingPersist) {
      _listWidthPendingPersist = false;
      unawaited(_persistDouble(keyListWidth, _listWidth));
    }
  }

  void setNavCollapsed(bool value) {
    _navCollapsed = value;
    unawaited(_persistBool(keyNavCollapsed, value));
    _safeNotify();
  }

  void setZenMode(bool value) {
    _zenMode = value;
    unawaited(_persistBool(keyZenMode, value));
    _safeNotify();
  }

  /// 切换编辑器三态视图（纯编辑 / 分栏 / 纯阅读）。
  void setViewMode(EditorViewMode mode) {
    _viewMode = mode;
    unawaited(_persistBool(keyLivePreviewMigrated, true));
    unawaited(_persistString(keyEditorViewMode, mode.persistenceName));
    // 同步旧布尔键：降级回旧版本时仍能识别「是否在预览」。
    unawaited(_persistBool(keyPreviewMode, mode == EditorViewMode.preview));
    _safeNotify();
  }

  /// 切换桌面皮肤（素白 / 暖纸 / 液态玻璃）。
  void setPaperSkin(DesktopPaperSkin skin) {
    if (_paperSkin == skin) {
      return;
    }
    _paperSkin = skin;
    unawaited(_persistString(keyPaperSkin, skin.persistenceName));
    _safeNotify();
  }

  /// 切换液态玻璃底景模式（内置极光 / 透视桌面 Mica / 透视桌面 Acrylic）。
  void setGlassBackdropMode(DesktopGlassBackdropMode mode) {
    if (_glassBackdropMode == mode) {
      return;
    }
    _glassBackdropMode = mode;
    unawaited(_persistString(keyGlassBackdropMode, mode.persistenceName));
    _safeNotify();
  }

  /// 兼容旧接口：布尔预览模式（true → preview，false → edit）。
  void setPreviewMode(bool value) {
    setViewMode(value ? EditorViewMode.preview : EditorViewMode.edit);
  }

  Future<void> _persistDouble(String key, double value) async {
    try {
      await _store.writeDouble(key, value);
    } on Object {
      // 写失败不回滚内存态：下次启动再回默认即可。
    }
  }

  Future<void> _persistBool(String key, bool value) async {
    try {
      await _store.writeBool(key, value);
    } on Object {
      // 同上：忽略写入失败。
    }
  }

  Future<void> _persistString(String key, String value) async {
    try {
      await _store.writeString(key, value);
    } on Object {
      // 同上：忽略写入失败。
    }
  }

  double _clamp(double value, double min, double max) =>
      value.isNaN ? min : value.clamp(min, max);

  @override
  void dispose() {
    flushWidthPersistence();
    _disposed = true;
    super.dispose();
  }
}
