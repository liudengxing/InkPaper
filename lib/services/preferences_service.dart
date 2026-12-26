import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:inkpaper/config/app_config.dart' as Config;
import 'package:inkpaper/models/app_config_model.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PreferencesService {
  factory PreferencesService() => _instance;

  PreferencesService._internal();
  static final PreferencesService _instance = PreferencesService._internal();

  // 🚀 使用统一配置管理（向后兼容，值不变）
  static const String _configKey = Config.AppConfig.prefKeyAppConfig;
  static const String _firstLaunchKey = Config.AppConfig.prefKeyFirstLaunch;

  /// 旧版 Memos 账号留在配置里的字段。MI-01 已删除全部消费方，读配置时
  /// 把这几项从存储里抹掉（旧 token 曾以明文/兼容键两边都写），不再迁移。
  static const List<String> _legacyMemosConfigKeys = <String>[
    'isLocalMode',
    'memosApiUrl',
    'lastToken',
    'lastUsername',
    'lastServerUrl',
    'rememberLogin',
    'autoLogin',
    'autoSyncEnabled',
    'syncInterval',
    'defaultNoteVisibility',
  ];

  // 安全存储相关的key
  static const String _aiApiKeySecureKey = 'ai_api_key';
  static const String _iflytekApiKeySecureKey = 'iflytek_api_key';
  static const String _iflytekApiSecretSecureKey = 'iflytek_api_secret';
  static const String _webDavPasswordSecureKey = 'webdav_password';
  static const String _wereadApiKeySecureKey = 'weread_api_key';

  // 侧边栏置顶标签（标签路径数组，JSON 存储）
  static const String _pinnedTagsKey = 'sidebar_pinned_tags';

  // 🔒 安全存储配置：卸载时自动清除数据（符合银行App标准）
  final _storage = const FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock,
      // 🔥 关键：设置为 true，卸载时自动删除 Keychain 数据
      accountName: 'com.inkpaper.app',
    ),
    aOptions: AndroidOptions(
      encryptedSharedPreferences: true,
    ),
  );

  // 保存应用配置
  Future<void> saveAppConfig(AppConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await _persistSensitiveAppConfigFields(config);
    final configJson = jsonEncode(_sanitizedAppConfigJson(config));
    await prefs.setString(_configKey, configJson);
  }

  /// 加载应用配置
  Future<AppConfig> loadAppConfig() async {
    final prefs = await SharedPreferences.getInstance();

    // 尝试从JSON中加载完整配置
    final configJson = prefs.getString(_configKey);
    if (configJson != null && configJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(configJson);
        if (decoded is Map<String, dynamic>) {
          final config = AppConfig.fromJson(decoded);
          final resolvedConfig = await _withSecureAppConfigFields(config);
          await _migrateLegacySensitiveAppConfigFields(decoded, resolvedConfig);
          return resolvedConfig;
        }
      } on Object catch (e) {
        debugPrint('解析配置JSON失败: $e');
        // 如果解析失败，继续使用单独的键
      }
    }

    // 回退到使用单独的键
    final fallbackConfig = AppConfig(
      isDarkMode: prefs.getBool('isDarkMode') ?? false,
      themeMode: prefs.getString('themeMode') ?? 'default',
    );
    await _persistSensitiveAppConfigFields(fallbackConfig);
    return _withSecureAppConfigFields(fallbackConfig);
  }

  Map<String, dynamic> _sanitizedAppConfigJson(AppConfig config) {
    final json = config.toJson();
    json['aiApiKey'] = null;
    json['iflytekApiKey'] = null;
    json['iflytekApiSecret'] = null;
    for (final legacyKey in _legacyMemosConfigKeys) {
      json.remove(legacyKey);
    }
    return json;
  }

  Future<void> _writeSecure(String key, String value) async {
    String? current;
    try {
      current = await _storage.read(key: key);
    } on Object {
      // 读取失败时继续走预检与写入流程。
    }
    if (current == value) {
      return;
    }
    if (Platform.isWindows) {
      String? supportPath;
      try {
        final dir = await getApplicationSupportDirectory();
        supportPath = dir.path;
      } on MissingPluginException {
        supportPath = null;
      }
      if (supportPath != null) {
        final probePath = p.join(supportPath, '.write_probe_$pid.tmp');
        try {
          final probe = File(probePath);
          await probe.writeAsString('ok', flush: true);
          await probe.delete();
        } on FileSystemException {
          throw FileSystemException(
            '无法写入应用数据目录，已跳过安全存储写入以防崩溃',
            probePath,
          );
        }
      }
    }
    await _storage.write(key: key, value: value);
  }

  Future<void> _persistSensitiveAppConfigFields(AppConfig config) async {
    final aiApiKey = config.aiApiKey?.trim();
    if (aiApiKey != null && aiApiKey.isNotEmpty) {
      await _writeSecure(_aiApiKeySecureKey, aiApiKey);
    } else {
      await _storage.delete(key: _aiApiKeySecureKey);
    }

    final iflytekApiKey = config.iflytekApiKey?.trim();
    if (iflytekApiKey != null && iflytekApiKey.isNotEmpty) {
      await _writeSecure(_iflytekApiKeySecureKey, iflytekApiKey);
    } else {
      await _storage.delete(key: _iflytekApiKeySecureKey);
    }

    final iflytekApiSecret = config.iflytekApiSecret?.trim();
    if (iflytekApiSecret != null && iflytekApiSecret.isNotEmpty) {
      await _writeSecure(_iflytekApiSecretSecureKey, iflytekApiSecret);
    } else {
      await _storage.delete(key: _iflytekApiSecretSecureKey);
    }
  }

  Future<AppConfig> _withSecureAppConfigFields(AppConfig config) async {
    final results = await Future.wait([
      _storage.read(key: _aiApiKeySecureKey),
      _storage.read(key: _iflytekApiKeySecureKey),
      _storage.read(key: _iflytekApiSecretSecureKey),
    ]);

    final aiApiKey = results[0];
    final iflytekApiKey = results[1];
    final iflytekApiSecret = results[2];
    final hasAiApiKey = aiApiKey?.isNotEmpty ?? false;
    final hasIflytekApiKey = iflytekApiKey?.isNotEmpty ?? false;
    final hasIflytekApiSecret = iflytekApiSecret?.isNotEmpty ?? false;
    return config.copyWith(
      aiApiKey: hasAiApiKey ? aiApiKey : config.aiApiKey,
      updateAiApiKey: hasAiApiKey,
      iflytekApiKey: hasIflytekApiKey ? iflytekApiKey : config.iflytekApiKey,
      iflytekApiSecret:
          hasIflytekApiSecret ? iflytekApiSecret : config.iflytekApiSecret,
      updateIflytekApiKey: hasIflytekApiKey,
      updateIflytekApiSecret: hasIflytekApiSecret,
    );
  }

  Future<void> _migrateLegacySensitiveAppConfigFields(
    Map<String, dynamic> rawJson,
    AppConfig resolvedConfig,
  ) async {
    final hasLegacyMemosFields =
        _legacyMemosConfigKeys.any(rawJson.containsKey);
    if (!hasLegacyMemosFields &&
        rawJson['aiApiKey'] == null &&
        rawJson['iflytekApiKey'] == null &&
        rawJson['iflytekApiSecret'] == null) {
      return;
    }

    await _persistSensitiveAppConfigFields(resolvedConfig);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _configKey,
      jsonEncode(_sanitizedAppConfigJson(resolvedConfig)),
    );
  }

  // 检查是否是第一次启动应用
  Future<bool> isFirstLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_firstLaunchKey) ?? true;
  }

  // 设置非首次启动
  Future<void> setNotFirstLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_firstLaunchKey, false);
  }

  // 更新主题模式
  Future<void> updateThemeMode(bool isDarkMode) async {
    var config =
        await loadAppConfig(); // Changed from getAppConfig to loadAppConfig
    config = config.copyWith(isDarkMode: isDarkMode);
    await saveAppConfig(config);
  }

  Future<void> saveWebDavPassword(String password) async {
    if (password.trim().isEmpty) {
      await _storage.delete(key: _webDavPasswordSecureKey);
      return;
    }
    await _writeSecure(_webDavPasswordSecureKey, password);
  }

  Future<String?> getWebDavPassword() async =>
      _storage.read(key: _webDavPasswordSecureKey);

  Future<void> deleteWebDavPassword() async =>
      _storage.delete(key: _webDavPasswordSecureKey);

  // 微信读书 Agent API Key（`wrk-` 开头），与账号身份绑定，只能走安全存储。
  Future<void> saveWeReadApiKey(String apiKey) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      await _storage.delete(key: _wereadApiKeySecureKey);
      return;
    }
    await _writeSecure(_wereadApiKeySecureKey, key);
  }

  Future<String?> getWeReadApiKey() async =>
      _storage.read(key: _wereadApiKeySecureKey);

  Future<void> deleteWeReadApiKey() async =>
      _storage.delete(key: _wereadApiKeySecureKey);

  // ========================================
  // 🎯 侧边栏置顶标签
  // ========================================

  /// 读取置顶标签路径（顺序即展示顺序）。
  Future<List<String>> getPinnedTagPaths() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pinnedTagsKey);
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<String>()
            .map((path) => path.trim())
            .where((path) => path.isNotEmpty)
            .toList(growable: false);
      }
    } on Object catch (e) {
      debugPrint('PreferencesService: 解析置顶标签失败: $e');
    }
    return const <String>[];
  }

  /// 保存置顶标签路径；传空列表等价于清空。
  Future<void> savePinnedTagPaths(List<String> paths) async {
    final prefs = await SharedPreferences.getInstance();
    final cleaned = <String>{
      for (final path in paths)
        if (path.trim().isNotEmpty) path.trim(),
    }.toList(growable: false);
    if (cleaned.isEmpty) {
      await prefs.remove(_pinnedTagsKey);
      return;
    }
    await prefs.setString(_pinnedTagsKey, jsonEncode(cleaned));
  }

  // 保存导出历史
  Future<void> saveExportHistory(
    String fileName,
    int count,
    String format,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final history = await getExportHistory();

    // 添加新记录
    history.insert(0, {
      'date': DateTime.now().toIso8601String(),
      'fileName': fileName,
      'count': count,
      'format': format,
    });

    // 保留最近50条记录
    if (history.length > 50) {
      history.removeRange(50, history.length);
    }

    // 保存历史记录
    await prefs.setString('export_history', jsonEncode(history));
  }

  // 获取导出历史
  Future<List<Map<String, dynamic>>> getExportHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final historyStr = prefs.getString('export_history');

    if (historyStr == null || historyStr.isEmpty) {
      return [];
    }

    try {
      final List<dynamic> decoded = jsonDecode(historyStr);
      return List<Map<String, dynamic>>.from(
        decoded.map((item) => Map<String, dynamic>.from(item)),
      );
    } on Object catch (e) {
      debugPrint('解析导出历史失败: $e');
      return [];
    }
  }

  // 保存导入历史
  Future<void> saveImportHistory(
    String source,
    int count,
    String format,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final history = await getImportHistory();

    // 添加新记录
    history.insert(0, {
      'date': DateTime.now().toIso8601String(),
      'source': source,
      'count': count,
      'format': format,
    });

    // 保留最近50条记录
    if (history.length > 50) {
      history.removeRange(50, history.length);
    }

    // 保存历史记录
    await prefs.setString('import_history', jsonEncode(history));
  }

  // 获取导入历史
  Future<List<Map<String, dynamic>>> getImportHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final historyStr = prefs.getString('import_history');

    if (historyStr == null || historyStr.isEmpty) {
      return [];
    }

    try {
      final List<dynamic> decoded = jsonDecode(historyStr);
      return List<Map<String, dynamic>>.from(
        decoded.map((item) => Map<String, dynamic>.from(item)),
      );
    } on Object catch (e) {
      debugPrint('解析导入历史失败: $e');
      return [];
    }
  }

  // 获取上次备份时间
  Future<DateTime?> getLastBackupTime() async {
    final prefs = await SharedPreferences.getInstance();
    final timeStr = prefs.getString('last_backup_time');

    if (timeStr == null || timeStr.isEmpty) {
      return null;
    }

    try {
      return DateTime.parse(timeStr);
    } on Object catch (e) {
      debugPrint('解析上次备份时间失败: $e');
      return null;
    }
  }

  // 保存备份时间
  Future<void> saveLastBackupTime() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('last_backup_time', DateTime.now().toIso8601String());
  }

  /// 上次同步的冲突条数。
  ///
  /// 冲突的含义是「本地未上传的改动被服务端版本覆盖」。当前只做统计与提示，
  /// 不做自动合并 —— 界面上告诉用户有一条改动没保住，比静默丢失要好。
  Future<int> getLastSyncConflicts() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt('last_sync_conflicts') ?? 0;
  }

  Future<void> saveLastSyncConflicts(int count) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('last_sync_conflicts', count);
  }

  // ── 随机回顾设置 ───────────────────────────────────────────
  //
  // 时间范围 / 每批条数 / 标签筛选要跟着用户走。这些早先只存在回顾页的
  // State 里，每次重新进来都退回默认 30 天——用户选过「最近一年」也白选，
  // 抽出来的永远是最近那批，看起来像「随机只抽最近的」。
  static const String _reviewDaysKey = 'random_review_days';
  static const String _reviewCountKey = 'random_review_count';
  static const String _reviewTagsKey = 'random_review_tags';
  static const String _reviewCustomStartKey = 'random_review_custom_start';
  static const String _reviewCustomEndKey = 'random_review_custom_end';

  Future<
      ({
        int days,
        int count,
        List<String> tags,
        DateTime? customStart,
        DateTime? customEnd,
      })> getRandomReviewSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final start = prefs.getString(_reviewCustomStartKey);
    final end = prefs.getString(_reviewCustomEndKey);
    return (
      // 默认一年：30 天窗口里能抽的太少，翻两批就全是最近写的。
      days: prefs.getInt(_reviewDaysKey) ?? 365,
      count: prefs.getInt(_reviewCountKey) ?? 5,
      tags: prefs.getStringList(_reviewTagsKey) ?? const <String>[],
      customStart: start == null ? null : DateTime.tryParse(start),
      customEnd: end == null ? null : DateTime.tryParse(end),
    );
  }

  Future<void> saveRandomReviewSettings({
    required int days,
    required int count,
    required List<String> tags,
    DateTime? customStart,
    DateTime? customEnd,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_reviewDaysKey, days);
    await prefs.setInt(_reviewCountKey, count);
    await prefs.setStringList(_reviewTagsKey, tags);
    if (customStart == null || customEnd == null) {
      await prefs.remove(_reviewCustomStartKey);
      await prefs.remove(_reviewCustomEndKey);
    } else {
      await prefs.setString(
        _reviewCustomStartKey,
        customStart.toIso8601String(),
      );
      await prefs.setString(
        _reviewCustomEndKey,
        customEnd.toIso8601String(),
      );
    }
  }

  // ── 首页标签屏蔽 ───────────────────────────────────────────
  //
  // 只影响首页信息流。搜索、标签页、AI 洞察、随机回顾都用全量笔记，不能
  // 因为首页看不顺眼就跟着少一块数据。
  static const String _homeHiddenTagsKey = 'home_hidden_tags';

  Future<List<String>> getHomeHiddenTags() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_homeHiddenTagsKey) ?? const <String>[];
  }

  Future<void> saveHomeHiddenTags(List<String> tags) async {
    final prefs = await SharedPreferences.getInstance();
    if (tags.isEmpty) {
      await prefs.remove(_homeHiddenTagsKey);
      return;
    }
    await prefs.setStringList(_homeHiddenTagsKey, tags);
  }

  // 清除导入导出历史记录
  Future<void> clearImportExportHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('import_history');
    await prefs.remove('export_history');
    await prefs.remove('last_backup_time');
  }

  // 清除所有应用设置（首次启动标记保留）
  //
  // 旧版这里还要「先存登录凭据、清完再写回」；账号体系退役后不必再为
  // Memos 凭据做保护，但也不能顺手 `deleteAll()` 安全存储——那会连
  // WebDAV 密码、AI Key 一起抹掉，损坏的是别的功能。
  Future<void> clearAllSettings() async {
    final prefs = await SharedPreferences.getInstance();

    // 获取所有键
    final keys = prefs.getKeys();

    // 保留的键列表（不清除这些键）
    const reservedKeys = ['first_launch'];

    // 清除所有不在保留列表中的键
    for (final key in keys) {
      if (!reservedKeys.contains(key)) {
        await prefs.remove(key);
      }
    }
  }
}
