import 'package:inkpaper/models/imported_interface_font.dart';
import 'package:inkpaper/models/sidebar_config.dart';
import 'package:inkpaper/utils/logger.dart';

enum NoteBodyFont {
  followInterface(),
  sourceHanSerif('InkPaperSourceHanSerif'),
  sourceHanSans('InkPaperSourceHanSans'),
  lxgwWenKai('InkPaperLxgwWenKai');

  const NoteBodyFont([this.family]);

  final String? family;

  static NoteBodyFont fromJson(Object? value) => values.firstWhere(
        (font) => font.name == value,
        orElse: () => followInterface,
      );
}

class AppConfig {
  AppConfig({
    this.isDarkMode = false,
    this.themeMode = 'default',
    this.themeSelection = THEME_SYSTEM, // 默认跟随系统
    this.fontScale = FONT_SCALE_NORMAL, // 默认标准字体
    this.fontFamily = FONT_FAMILY_DEFAULT, // 默认字体家族
    this.noteBodyFont = NoteBodyFont.followInterface,
    this.importedNoteBodyFont,
    this.locale = LOCALE_SYSTEM, // 默认跟随系统
    this.aiApiUrl,
    this.aiApiKey,
    this.aiModel = AI_MODEL_DEEPSEEK, // 默认使用DeepSeek
    this.aiApiPreset = AI_PRESET_DEEPSEEK, // API 服务预设
    this.aiEnabled = false, // 默认不启用AI
    this.aiInsightSummaryEnabled = true,
    this.annualLetterEntryOverride,
    this.autoShowEditorOnLaunch = false, // 默认不自动弹出编辑框
    this.widgetReviewRefreshIntervalMinutes = 60,
    this.widgetReviewRangeDays = 0,
    this.speechRecognitionMode = SPEECH_MODE_IFLYTEK,
    this.iflytekSpeechEnabled = false,
    this.localSpeechEnabled = false,
    this.voiceModelId,
    this.iflytekAppId,
    this.iflytekApiKey,
    this.iflytekApiSecret,
    this.useCustomPrompt = false, // 默认不使用自定义Prompt
    this.customContinuationPrompt, // 自定义续写Prompt
    this.customPeriodicReviewPrompt, // 自定义周/月回顾Prompt
    SidebarConfig? sidebarConfig,
  }) : sidebarConfig = sidebarConfig ?? SidebarConfig();

  factory AppConfig.fromJson(Map<String, dynamic> json) {
    // 预设要先算出来：地址迁移只在 DeepSeek 预设下生效。
    final aiApiPreset = _inferAiApiPreset(
      json['aiApiPreset'],
      json['aiApiUrl'],
      json['aiModel'],
    );
    // 旧版本写在配置里的 Memos 字段（memosApiUrl / lastToken / isLocalMode …）
    // 到此已无消费方，读配置时直接忽略，不清除也不迁移。
    return AppConfig(
      isDarkMode: json['isDarkMode'] ?? false,
      themeMode: json['themeMode'] ?? 'default',
      themeSelection: json['themeSelection'] ?? THEME_SYSTEM,
      fontScale: json['fontScale'] ?? FONT_SCALE_NORMAL,
      fontFamily: normalizeInterfaceFont(json['fontFamily']),
      noteBodyFont: NoteBodyFont.fromJson(json['noteBodyFont']),
      importedNoteBodyFont: ImportedInterfaceFont.parse(json['noteBodyFont']),
      locale: json['locale'], // null表示跟随系统
      aiApiUrl: _migrateDeepSeekApiUrl(
        json['aiApiUrl']?.toString(),
        aiApiPreset,
      ),
      aiApiKey: _fixApiKeyEncoding(json['aiApiKey']), // 🔧 自动修复编码
      aiModel:
          normalizeAiModel(json['aiModel']?.toString() ?? AI_MODEL_DEEPSEEK),
      aiApiPreset: aiApiPreset,
      aiEnabled: json['aiEnabled'] ?? false,
      aiInsightSummaryEnabled: json['aiInsightSummaryEnabled'] != false,
      annualLetterEntryOverride: json.containsKey('annualLetterEntryOverride')
          ? json['annualLetterEntryOverride'] as bool?
          : (json['annualLetterEntryEnabled'] == false ? false : null),
      autoShowEditorOnLaunch: json['autoShowEditorOnLaunch'] ?? false,
      widgetReviewRefreshIntervalMinutes:
          json['widgetReviewRefreshIntervalMinutes'] ?? 60,
      widgetReviewRangeDays: json['widgetReviewRangeDays'] ?? 0,
      speechRecognitionMode:
          json['speechRecognitionMode'] ?? SPEECH_MODE_IFLYTEK,
      iflytekSpeechEnabled: json['iflytekSpeechEnabled'] ?? false,
      localSpeechEnabled: json['localSpeechEnabled'] ?? false,
      voiceModelId: json['voiceModelId'] as String?,
      iflytekAppId: json['iflytekAppId'],
      iflytekApiKey: json['iflytekApiKey'],
      iflytekApiSecret: json['iflytekApiSecret'],
      useCustomPrompt: json['useCustomPrompt'] ?? false,
      customContinuationPrompt: json['customContinuationPrompt'],
      customPeriodicReviewPrompt: json['customPeriodicReviewPrompt'],
      sidebarConfig: json['sidebarConfig'] != null
          ? SidebarConfig.fromJson(json['sidebarConfig'])
          : null,
    );
  }

  // 🔧 修复 API Key 编码问题（UTF-16BE -> ASCII）
  static String? _fixApiKeyEncoding(String? apiKey) {
    if (apiKey == null || apiKey.isEmpty) {
      return apiKey;
    }

    // 检查是否包含非 ASCII 字符（可能是编码错误）
    if (apiKey.runes.any((rune) => rune > 127)) {
      try {
        // 尝试修复 UTF-16BE 编码错误
        // 如果字符的 Unicode 码点在 0xXX00 范围内，提取高字节
        final fixed = apiKey.runes
            .map(
              (r) => (r & 0xFF00) != 0 && (r & 0xFF) == 0
                  ? String.fromCharCode((r >> 8) & 0xFF)
                  : String.fromCharCode(r),
            )
            .join();

        // 验证修复后的结果是否为纯 ASCII
        if (fixed.runes.every((r) => r <= 127) && fixed.isNotEmpty) {
          Log.custom('AppConfig').info(
            'Fixed API key encoding',
            data: {
              'beforePrefix': apiKey.substring(0, 10),
              'afterPrefix': fixed.substring(0, 10),
            },
          );
          return fixed;
        }
      } on Object catch (e, stackTrace) {
        Log.custom('AppConfig').warning(
          'Failed to fix API key encoding',
          data: {'error': e, 'stackTrace': stackTrace},
        );
      }
    }

    return apiKey;
  }

  final bool isDarkMode; // 保留此字段以兼容旧版本
  final String themeMode; // 主题模式：default(默认), fenglan(凤蓝)
  final String themeSelection; // 主题选择：system(跟随系统)、light(纸白)、dark(幽谷)
  final double fontScale; // 字体缩放倍数：0.85(小), 1.0(标准), 1.15(大), 1.3(特大)
  final String fontFamily;
  final String? locale; // 语言选择：null(跟随系统), zh_CN(简体中文), en_US(English)
  final NoteBodyFont noteBodyFont;
  final ImportedInterfaceFont? importedNoteBodyFont;

  String get noteBodyFontSelection =>
      importedNoteBodyFont?.id ?? noteBodyFont.name;
  String? get noteBodyFontFamily =>
      importedNoteBodyFont?.family ?? noteBodyFont.family;
  final bool autoShowEditorOnLaunch; // 启动时自动弹出编辑框
  final int widgetReviewRefreshIntervalMinutes; // 随机回顾小组件刷新间隔（分钟）
  final int widgetReviewRangeDays; // 随机回顾小组件回顾范围（天，0表示全部）
  final String speechRecognitionMode; // 已废弃：系统识别移除后只剩讯飞，保留仅为兼容旧配置
  final bool iflytekSpeechEnabled; // 语音输入总开关（讯飞在线）
  final bool localSpeechEnabled; // 本地语音识别开关（模型需联网下载）
  /// 选中的本地识别模型（null = 默认模型，即云端清单里的轻量模型）。
  /// 只存 modelId；没有装好或加载失败的回退在加载层处理（方案 2.2）。
  final String? voiceModelId;
  final String? iflytekAppId; // 讯飞 APPID
  final String? iflytekApiKey; // 讯飞 APIKey
  final String? iflytekApiSecret; // 讯飞 APISecret

  /// 语音输入是否真正可用：设置里打开了开关 **且** 讯飞三件套填全。
  ///
  /// 首页输入条 / 编辑器里的麦克风按钮只在这个条件成立时出现——默认配置下
  /// 用户看不到任何语音入口，也就不会撞上「点了没反应」的历史问题。
  bool get iflytekSpeechInputEnabled =>
      iflytekSpeechEnabled &&
      (iflytekAppId?.trim().isNotEmpty ?? false) &&
      (iflytekApiKey?.trim().isNotEmpty ?? false) &&
      (iflytekApiSecret?.trim().isNotEmpty ?? false);

  /// 入口是否显示：讯飞可用，或者本地识别已开（模型首次使用前需下载）。
  bool get speechInputEnabled =>
      iflytekSpeechInputEnabled || localSpeechEnabled;

  // AI配置
  final String? aiApiUrl; // AI API地址
  final String? aiApiKey; // AI API密钥
  final String aiModel; // AI模型：deepseek-chat, gpt-3.5-turbo等
  final String aiApiPreset; // API 服务预设：AI_PRESET_DEEPSEEK / AI_PRESET_CUSTOM
  /// 是否处于年终来信自动展示窗口（每年 12 月 15 日至次年 1 月 15 日，含两端）。
  static bool isInAnnualLetterSeason([DateTime? now]) {
    final current = now ?? DateTime.now();
    return (current.month == 12 && current.day >= 15) ||
        (current.month == 1 && current.day <= 15);
  }

  /// 当前年终来信对应的年份（1 月归属上一年，其余月份归属当年）。
  static int resolveAnnualLetterYear([DateTime? now]) {
    final current = now ?? DateTime.now();
    return current.month == 1 ? current.year - 1 : current.year;
  }

  /// 首页「年终来信」礼盒入口是否应当显示。
  ///
  /// - `annualLetterEntryOverride == null`：按每年 12 月 15 日至次年 1 月 15 日自动展示；
  /// - `annualLetterEntryOverride == true`：实验室手动开启后常驻展示，不受日期限制；
  /// - `annualLetterEntryOverride == false`：长按隐藏或实验室手动关闭后隐藏。
  bool isAnnualLetterEntryVisible([DateTime? now]) =>
      annualLetterEntryOverride ?? isInAnnualLetterSeason(now);

  final bool aiEnabled; // 是否启用AI功能
  final bool aiInsightSummaryEnabled;
  final bool? annualLetterEntryOverride; // null=跟随季节窗口，true=常驻显示，false=强制隐藏

  // AI自定义Prompt配置
  final bool useCustomPrompt; // 是否使用自定义Prompt
  final String? customContinuationPrompt; // 自定义续写Prompt（用于：笔记编辑器AI续写）
  final String? customPeriodicReviewPrompt; // 自定义回顾Prompt（用于：周回顾/月回顾）

  // 侧边栏配置
  final SidebarConfig sidebarConfig; // 侧边栏自定义配置

  static const String THEME_SYSTEM = 'system';
  static const String THEME_LIGHT = 'light';
  static const String THEME_DARK = 'dark';

  // 笔记可见性选项
  static const String VISIBILITY_PRIVATE = 'PRIVATE';
  static const String VISIBILITY_PUBLIC = 'PUBLIC';

  // 字体大小选项（参考微信/支付宝标准）
  static const double FONT_SCALE_MINI = 0.8; // 极小：15*0.8=12pt
  static const double FONT_SCALE_SMALL = 0.9; // 小：15*0.9=13.5pt（调整为更接近微信）
  static const double FONT_SCALE_NORMAL = 1; // 标准：15pt
  static const double FONT_SCALE_LARGE = 1.15; // 大：15*1.15=17.25pt
  static const double FONT_SCALE_XLARGE = 1.3; // 特大：15*1.3=19.5pt

  // 字体家族选项
  static const String FONT_FAMILY_DEFAULT = 'default';
  static const String FONT_FAMILY_NOTO_SANS = 'noto-sans'; // 思源黑体
  static const String FONT_FAMILY_NOTO_SERIF = 'noto-serif'; // 思源宋体

  static String normalizeInterfaceFont(Object? value) {
    if (value is String &&
        (value == FONT_FAMILY_NOTO_SANS || value == FONT_FAMILY_NOTO_SERIF)) {
      return value;
    }
    for (final font in NoteBodyFont.values) {
      if (font.family != null && font.family == value) {
        return font.family!;
      }
    }
    return ImportedInterfaceFont.parse(value)?.id ?? FONT_FAMILY_DEFAULT;
  }

  // 语言选项。当前产品入口只开放中英文，其它常量为后续多语言扩展预留。
  static const String? LOCALE_SYSTEM = null; // 跟随系统
  static const String LOCALE_ZH_CN = 'zh_CN'; // 简体中文
  static const String LOCALE_ZH_TW = 'zh_TW'; // 繁体中文（台湾）
  static const String LOCALE_ZH_HK = 'zh_HK'; // 繁体中文（香港）
  static const String LOCALE_EN_US = 'en_US'; // English (US)
  static const String LOCALE_EN_GB = 'en_GB'; // English (UK)
  static const String LOCALE_JA_JP = 'ja_JP'; // 日本語
  static const String LOCALE_KO_KR = 'ko_KR'; // 한국어
  static const String LOCALE_FR_FR = 'fr_FR'; // Français
  static const String LOCALE_DE_DE = 'de_DE'; // Deutsch
  static const String LOCALE_ES_ES = 'es_ES'; // Español
  static const String LOCALE_PT_PT = 'pt_PT'; // Português (PT)
  static const String LOCALE_PT_BR = 'pt_BR'; // Português (BR)
  static const String LOCALE_IT_IT = 'it_IT'; // Italiano
  static const String LOCALE_RU_RU = 'ru_RU'; // Русский
  static const String LOCALE_AR_SA = 'ar_SA'; // العربية
  static const String LOCALE_TH_TH = 'th_TH'; // ไทย
  static const String LOCALE_VI_VN = 'vi_VN'; // Tiếng Việt
  static const String LOCALE_ID_ID = 'id_ID'; // Bahasa Indonesia
  static const String LOCALE_MS_MY = 'ms_MY'; // Bahasa Melayu
  static const String LOCALE_TR_TR = 'tr_TR'; // Türkçe
  static const String LOCALE_PL_PL = 'pl_PL'; // Polski
  static const String LOCALE_NL_NL = 'nl_NL'; // Nederlands
  static const String LOCALE_HI_IN = 'hi_IN'; // हिन्दी

  /// 已废弃：系统识别移除后只剩讯飞；老配置里的 `'system'` 仍可被读入，但不再参与判断。
  static const String SPEECH_MODE_IFLYTEK = 'iflytek';

  // AI模型选项（仅保留兼容 OpenAI 格式的模型）
  // DeepSeek 系列：官方正式名见 api-docs.deepseek.com（2026-11）
  static const String AI_MODEL_DEEPSEEK = 'deepseek-flash'; // V4.1-Flash，支持视觉
  static const String AI_MODEL_DEEPSEEK_REASONER = 'deepseek-v4-pro'; // V4-Pro

  // OpenAI 系列（2025）
  static const String AI_MODEL_O1 = 'o1'; // 推理模型
  static const String AI_MODEL_O1_MINI = 'o1-mini'; // 轻量推理
  static const String AI_MODEL_O3_MINI = 'o3-mini'; // 最新推理
  static const String AI_MODEL_GPT4O = 'gpt-4o'; // 多模态旗舰
  static const String AI_MODEL_GPT4O_MINI = 'gpt-4o-mini';

  // 通义千问系列（2025）
  static const String AI_MODEL_QWEN_MAX = 'qwen-max'; // 旗舰版
  static const String AI_MODEL_QWEN_PLUS = 'qwen-plus';
  static const String AI_MODEL_QWEN_TURBO = 'qwen-turbo';

  // 智谱 GLM 系列（2025）
  static const String AI_MODEL_GLM_4_FLASH = 'glm-4-flash';
  static const String AI_MODEL_GLM_4_PLUS = 'glm-4-plus';
  static const String AI_MODEL_GLM_4_AIR = 'glm-4-air';

  // Moonshot（Kimi）系列
  static const String AI_MODEL_MOONSHOT = 'moonshot-v1-128k'; // 升级到128k

  // 官方API地址（兼容OpenAI格式）
  //
  // 按 https://api-docs.deepseek.com/zh-cn/ 的首次调用示例：base_url 是
  // `https://api.deepseek.com`，请求路径 `POST /chat/completions`——**不带 /v1**。
  // 这里的值会和 `/chat/completions` 直接拼接，别再加版本段。
  static const String DEEPSEEK_API_URL = 'https://api.deepseek.com';

  /// 历史版本用过的 DeepSeek 地址。
  ///
  /// 旧版默认值带 `/v1`（OpenAI 兼容层，之前也能通）。常量改了以后，
  /// 存量配置里存的还是老值：不认出来会被推断成「自定义服务」，
  /// 设置页就会掉到自定义那一档。
  static const List<String> LEGACY_DEEPSEEK_API_URLS = [
    'https://api.deepseek.com/v1',
  ];

  /// 地址是否属于 DeepSeek 官方（含历史值）。忽略结尾斜杠。
  static bool isDeepSeekApiUrl(String? url) {
    if (url == null) {
      return false;
    }
    final normalized = url.trim().replaceAll(RegExp(r'/+$'), '');
    return normalized == DEEPSEEK_API_URL ||
        LEGACY_DEEPSEEK_API_URLS.contains(normalized);
  }

  /// 规整用户粘贴进来的 API Key。
  ///
  /// 复制粘贴常带的几种污染，服务端一律只回一句「密钥无效」，用户根本
  /// 看不出是多了个字符：
  /// - 前后空格、换行、不换行空格（U+00A0）、全角空格（U+3000）
  /// - 零宽字符（U+200B~200D、U+FEFF）——`trim()` 不认它们
  /// - 整串被引号包住（从 JSON、网页、表格里拷的）
  /// - 把 `Bearer ` 前缀一起粘了进来
  static String sanitizeApiKey(String? raw) {
    if (raw == null || raw.isEmpty) {
      return '';
    }
    var value = raw
        .replaceAll(RegExp('[\u200B-\u200D\uFEFF]'), '')
        .replaceAll(RegExp(r'\s'), '')
        .replaceAll('\u3000', '');

    // 先剥 Bearer：`Bearer "sk-xxx"` 去掉空白后变成 `bearer"sk-xxx"`，
    // 顺序反了就只剥得掉一边的引号
    if (value.toLowerCase().startsWith('bearer')) {
      value = value
          .substring('bearer'.length)
          .replaceAll(RegExp(r'\s'), '')
          .replaceAll('\u3000', '');
    }

    // 引号可能配成对，也可能只粘到一半，前后都剥
    const quotes = ['"', "'", '`', '“', '”', '‘', '’', '「', '」', '《', '》'];
    var stripped = true;
    while (stripped && value.isNotEmpty) {
      stripped = false;
      for (final quote in quotes) {
        if (value.startsWith(quote)) {
          value = value.substring(quote.length);
          stripped = true;
        }
        if (value.isNotEmpty && value.endsWith(quote)) {
          value = value.substring(0, value.length - quote.length);
          stripped = true;
        }
      }
    }

    return value.replaceAll(RegExp(r'\s'), '');
  }

  // API 服务预设
  static const String AI_PRESET_DEEPSEEK = 'deepseek';
  static const String AI_PRESET_CUSTOM = 'custom';

  /// DeepSeek 官方在售模型（api-docs.deepseek.com，2026-11 取自官网）。
  /// deepseek-chat / deepseek-reasoner 已弃用；deepseek-v4-flash 与
  /// deepseek-v4-flash-vision-exp 是 legacy 别名，对应模型已退役，
  /// 请求会被路由到 V4.1-Flash，因此只保留两个正式名。
  static const List<String> DEEPSEEK_MODELS = [
    AI_MODEL_DEEPSEEK,
    AI_MODEL_DEEPSEEK_REASONER,
  ];

  /// DeepSeek 官方默认模型（快速、便宜）。
  static const String DEEPSEEK_DEFAULT_MODEL = AI_MODEL_DEEPSEEK;

  /// DeepSeek 旧模型名归一化成官方正式名。
  ///
  /// 老配置里可能存着已退役的名字：不转换的话「模型」下拉找不到匹配项，
  /// 会显示成自定义值，用户改无可改。
  static String normalizeAiModel(String model) {
    switch (model) {
      case 'deepseek-chat': // V3 时代
      case 'deepseek-v4-flash':
      case 'deepseek-v4-flash-vision-exp':
        return AI_MODEL_DEEPSEEK;
      case 'deepseek-reasoner':
        return AI_MODEL_DEEPSEEK_REASONER;
    }
    return model;
  }

  /// 旧配置没有预设字段时推断：官方地址 + deepseek 系模型 → DeepSeek 预设。
  static String _inferAiApiPreset(
    Object? preset,
    Object? apiUrl,
    Object? model,
  ) {
    final presetValue = preset?.toString();
    if (presetValue == AI_PRESET_DEEPSEEK || presetValue == AI_PRESET_CUSTOM) {
      return presetValue!;
    }
    final url = apiUrl?.toString();
    final modelValue = model?.toString() ?? '';
    final isOfficialUrl = url == null || url.isEmpty || isDeepSeekApiUrl(url);
    // 兼容所有 deepseek 系名字（flash/pro/chat/reasoner 及 legacy 别名）
    final isDeepSeekModel = modelValue.startsWith('deepseek');
    return isOfficialUrl && isDeepSeekModel
        ? AI_PRESET_DEEPSEEK
        : AI_PRESET_CUSTOM;
  }

  /// 把存量配置里的旧 DeepSeek 地址换成当前官方地址。
  ///
  /// 只在 DeepSeek 预设下动手：自定义预设的地址是用户自己填的，
  /// 哪怕长得像官方地址也不该被改写。返回 null 表示「保持原样」。
  static String? _migrateDeepSeekApiUrl(String? url, String preset) {
    if (preset != AI_PRESET_DEEPSEEK || url == null || url.isEmpty) {
      return url;
    }
    final normalized = url.trim().replaceAll(RegExp(r'/+$'), '');
    return LEGACY_DEEPSEEK_API_URLS.contains(normalized)
        ? DEEPSEEK_API_URL
        : url;
  }

  static const String OPENAI_API_URL = 'https://api.openai.com/v1';
  static const String QWEN_API_URL =
      'https://dashscope.aliyuncs.com/compatible-mode/v1';
  static const String MOONSHOT_API_URL = 'https://api.moonshot.cn/v1';
  static const String ZHIPU_API_URL = 'https://open.bigmodel.cn/api/paas/v4/';

  AppConfig copyWith({
    bool? isDarkMode,
    String? themeMode,
    String? themeSelection,
    double? fontScale,
    String? fontFamily,
    NoteBodyFont? noteBodyFont,
    ImportedInterfaceFont? importedNoteBodyFont,
    String? locale,
    bool updateLocale = false, // 标记是否要更新locale（因为locale可能是null）
    String? aiApiUrl,
    String? aiApiKey,
    String? aiModel,
    String? aiApiPreset,
    bool? aiEnabled,
    bool? aiInsightSummaryEnabled,
    bool? annualLetterEntryOverride,
    bool clearAnnualLetterEntryOverride = false,
    bool updateAiApiUrl = false,
    bool updateAiApiKey = false,
    bool? autoShowEditorOnLaunch,
    int? widgetReviewRefreshIntervalMinutes,
    int? widgetReviewRangeDays,
    String? speechRecognitionMode,
    bool? iflytekSpeechEnabled,
    bool? localSpeechEnabled,
    String? voiceModelId,
    bool updateVoiceModelId = false,
    String? iflytekAppId,
    String? iflytekApiKey,
    String? iflytekApiSecret,
    bool updateIflytekAppId = false,
    bool updateIflytekApiKey = false,
    bool updateIflytekApiSecret = false,
    bool? useCustomPrompt,
    String? customContinuationPrompt,
    String? customPeriodicReviewPrompt,
    bool updateCustomContinuationPrompt = false,
    bool updateCustomPeriodicReviewPrompt = false,
    SidebarConfig? sidebarConfig,
  }) =>
      AppConfig(
        isDarkMode: isDarkMode ?? this.isDarkMode,
        themeMode: themeMode ?? this.themeMode,
        themeSelection: themeSelection ?? this.themeSelection,
        fontScale: fontScale ?? this.fontScale,
        fontFamily: fontFamily ?? this.fontFamily,
        noteBodyFont: noteBodyFont ?? this.noteBodyFont,
        importedNoteBodyFont: importedNoteBodyFont ??
            (noteBodyFont == null ? this.importedNoteBodyFont : null),
        locale: updateLocale
            ? locale
            : (locale ??
                this.locale), // 如果updateLocale为true，则使用传入的locale（可能是null）
        aiApiUrl: updateAiApiUrl ? aiApiUrl : (aiApiUrl ?? this.aiApiUrl),
        aiApiKey: updateAiApiKey ? aiApiKey : (aiApiKey ?? this.aiApiKey),
        aiModel: aiModel ?? this.aiModel,
        aiApiPreset: aiApiPreset ?? this.aiApiPreset,
        aiEnabled: aiEnabled ?? this.aiEnabled,
        aiInsightSummaryEnabled:
            aiInsightSummaryEnabled ?? this.aiInsightSummaryEnabled,
        annualLetterEntryOverride: clearAnnualLetterEntryOverride
            ? null
            : (annualLetterEntryOverride ?? this.annualLetterEntryOverride),
        autoShowEditorOnLaunch:
            autoShowEditorOnLaunch ?? this.autoShowEditorOnLaunch,
        widgetReviewRefreshIntervalMinutes:
            widgetReviewRefreshIntervalMinutes ??
                this.widgetReviewRefreshIntervalMinutes,
        widgetReviewRangeDays:
            widgetReviewRangeDays ?? this.widgetReviewRangeDays,
        speechRecognitionMode:
            speechRecognitionMode ?? this.speechRecognitionMode,
        iflytekSpeechEnabled: iflytekSpeechEnabled ?? this.iflytekSpeechEnabled,
        localSpeechEnabled: localSpeechEnabled ?? this.localSpeechEnabled,
        voiceModelId: updateVoiceModelId
            ? voiceModelId
            : (voiceModelId ?? this.voiceModelId),
        iflytekAppId: updateIflytekAppId
            ? iflytekAppId
            : (iflytekAppId ?? this.iflytekAppId),
        iflytekApiKey: updateIflytekApiKey
            ? iflytekApiKey
            : (iflytekApiKey ?? this.iflytekApiKey),
        iflytekApiSecret: updateIflytekApiSecret
            ? iflytekApiSecret
            : (iflytekApiSecret ?? this.iflytekApiSecret),
        useCustomPrompt: useCustomPrompt ?? this.useCustomPrompt,
        customContinuationPrompt: updateCustomContinuationPrompt
            ? customContinuationPrompt
            : (customContinuationPrompt ?? this.customContinuationPrompt),
        customPeriodicReviewPrompt: updateCustomPeriodicReviewPrompt
            ? customPeriodicReviewPrompt
            : (customPeriodicReviewPrompt ?? this.customPeriodicReviewPrompt),
        sidebarConfig: sidebarConfig ?? this.sidebarConfig,
      );

  Map<String, dynamic> toJson() => {
        'isDarkMode': isDarkMode,
        'themeMode': themeMode,
        'themeSelection': themeSelection,
        'fontScale': fontScale,
        'fontFamily': fontFamily,
        'noteBodyFont': noteBodyFontSelection,
        'locale': locale,
        'aiApiUrl': aiApiUrl,
        'aiApiKey': aiApiKey,
        'aiModel': aiModel,
        'aiApiPreset': aiApiPreset,
        'aiEnabled': aiEnabled,
        'aiInsightSummaryEnabled': aiInsightSummaryEnabled,
        'annualLetterEntryOverride': annualLetterEntryOverride,
        'autoShowEditorOnLaunch': autoShowEditorOnLaunch,
        'widgetReviewRefreshIntervalMinutes':
            widgetReviewRefreshIntervalMinutes,
        'widgetReviewRangeDays': widgetReviewRangeDays,
        'speechRecognitionMode': speechRecognitionMode,
        'iflytekSpeechEnabled': iflytekSpeechEnabled,
        'localSpeechEnabled': localSpeechEnabled,
        'voiceModelId': voiceModelId,
        'iflytekAppId': iflytekAppId,
        'iflytekApiKey': iflytekApiKey,
        'iflytekApiSecret': iflytekApiSecret,
        'useCustomPrompt': useCustomPrompt,
        'customContinuationPrompt': customContinuationPrompt,
        'customPeriodicReviewPrompt': customPeriodicReviewPrompt,
        'sidebarConfig': sidebarConfig.toJson(),
      };
}
