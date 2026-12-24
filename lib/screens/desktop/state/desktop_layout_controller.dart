import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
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
  static const String keyPreviewMode = 'desktop.layout.editorPreview';

  // ── 安全默认值与可拖范围（对齐纸本审美规范 4.1） ──────────────────────────
  static const double defaultNavWidth = DesktopTokens.navExpandedWidth;
  static const double defaultListWidth = DesktopTokens.listWidth;
  static const double minNavWidth = 180;
  static const double maxNavWidth = 320;
  static const double minListWidth = 240;
  static const double maxListWidth = 460;

  double _navWidth = defaultNavWidth;
  double _listWidth = defaultListWidth;
  bool _navCollapsed = false;
  bool _zenMode = false;
  bool _previewMode = false;
  bool _loaded = false;

  /// 左栏宽度（px）。
  double get navWidth => _navWidth;

  /// 中栏（笔记列表）宽度（px）。
  double get listWidth => _listWidth;

  /// 左栏是否折叠为图标栏。
  bool get navCollapsed => _navCollapsed;

  /// 禅模式（专注写作，隐藏左 / 中栏）。
  bool get zenMode => _zenMode;

  /// 编辑器是否处于预览模式。
  bool get previewMode => _previewMode;

  /// 是否已从存储加载过一次。
  bool get isLoaded => _loaded;

  /// 从存储恢复持久化状态；任何读取异常都保留安全默认值。
  Future<void> load() async {
    try {
      final nav = await _store.readDouble(keyNavWidth);
      final list = await _store.readDouble(keyListWidth);
      final collapsed = await _store.readBool(keyNavCollapsed);
      final zen = await _store.readBool(keyZenMode);
      final preview = await _store.readBool(keyPreviewMode);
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
      if (preview != null) {
        _previewMode = preview;
      }
    } on Object {
      // 存储不可用 / 缺字段：保留字段默认值，不阻塞界面。
    }
    _loaded = true;
    notifyListeners();
  }

  void setNavWidth(double value) {
    _navWidth = _clamp(value, minNavWidth, maxNavWidth);
    unawaited(_persistDouble(keyNavWidth, _navWidth));
    notifyListeners();
  }

  void setListWidth(double value) {
    _listWidth = _clamp(value, minListWidth, maxListWidth);
    unawaited(_persistDouble(keyListWidth, _listWidth));
    notifyListeners();
  }

  void setNavCollapsed(bool value) {
    _navCollapsed = value;
    unawaited(_persistBool(keyNavCollapsed, value));
    notifyListeners();
  }

  void setZenMode(bool value) {
    _zenMode = value;
    unawaited(_persistBool(keyZenMode, value));
    notifyListeners();
  }

  void setPreviewMode(bool value) {
    _previewMode = value;
    unawaited(_persistBool(keyPreviewMode, value));
    notifyListeners();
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

  double _clamp(double value, double min, double max) =>
      value.isNaN ? min : value.clamp(min, max);
}
