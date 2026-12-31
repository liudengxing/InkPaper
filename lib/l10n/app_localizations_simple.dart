import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/translations.dart';

/// 简单的应用国际化类 - 当前正式支持简体中文和英文。
class AppLocalizationsSimple {
  AppLocalizationsSimple(this.locale);
  final Locale locale;

  static AppLocalizationsSimple? of(BuildContext context) =>
      Localizations.of<AppLocalizationsSimple>(
        context,
        AppLocalizationsSimple,
      );

  static const LocalizationsDelegate<AppLocalizationsSimple> delegate =
      _AppLocalizationsDelegate();

  /// 统一的翻译获取方法
  String _t(String key, {String? fallback}) =>
      Translations.get(key, locale.languageCode, fallback: fallback);

  // ===== 应用基础 =====
  String get preferences => _t('preferences', fallback: '偏好设置');
  String get appearance => _t('appearance', fallback: '外观');
  String get themeSelection => _t('theme', fallback: '主题选择');
  String get fontSize => _t('fontSize', fallback: '字体大小');
  String get selectFontSize => _t('selectFontSize', fallback: '选择字体大小');
  String get fontFamily =>
      locale.languageCode == 'zh' ? '界面字体' : 'Interface font';
  String get noteBodyFont => _t('noteBodyFont');
  String get noteBodyFontFollowInterface => _t('noteBodyFontFollowInterface');
  String get noteBodyFontSerif => _t('noteBodyFontSerif');
  String get noteBodyFontSans => _t('noteBodyFontSans');
  String get noteBodyFontWenKai => _t('noteBodyFontWenKai');
  String get noteBodyFontSample => _t('noteBodyFontSample');
  String get noteBodyFontSampleBold => _t('noteBodyFontSampleBold');
  String get importInterfaceFont => _t('importInterfaceFont');
  String get importInterfaceFontFailed => _t('importInterfaceFontFailed');
  String get interfaceFontUnavailable => _t('interfaceFontUnavailable');
  String get language => _t('language', fallback: '语言选择');
  String get sync => _t('sync', fallback: '同步');
  String get privacy => _t('privacy', fallback: '隐私');
  String get help => _t('help', fallback: '帮助');
  String get about => _t('about', fallback: '关于');
  String get serverUrl => _t('serverUrl', fallback: '服务器地址');
  String get login => _t('login', fallback: '登录');
  String get username => _t('username', fallback: '用户名');
  String get password => _t('password', fallback: '密码');
  String get settings => _t('settings', fallback: '设置');
  String get settingsAccountAndConnection =>
      _t('settingsAccountAndConnection', fallback: '账户与连接');
  String get settingsGeneral => _t('settingsGeneral', fallback: '通用');
  String get settingsDataManagement =>
      _t('settingsDataManagement', fallback: '数据管理');
  String get settingsSupport => _t('settingsSupport', fallback: '支持');
  String get accountInfo => _t('accountInfo', fallback: '账户信息');
  String get importExport => _t('importExport', fallback: '备份与导入');
  String get dataCleanup => _t('dataCleanup', fallback: '数据清理');
  String get laboratory => _t('laboratory', fallback: '实验室');
  String get wereadSync => _t('wereadSync', fallback: '微信读书笔记同步');
  String get wereadSyncDescription => _t(
        'wereadSyncDescription',
        fallback: '把微信读书的划线与想法增量导入本地，一条划线一条笔记',
      );
  String get randomReview => _t('randomReview', fallback: '随机回顾');
  String get randomWalk => _t('randomWalk');
  String get randomWalkEmpty => _t('randomWalkEmpty');
  String get randomWalkError => _t('randomWalkError');
  String get randomWalkMissing => _t('randomWalkMissing');
  String get randomWalkBack => _t('randomWalkBack');
  String get randomWalkCenter => _t('randomWalkCenter');
  String get randomWalkZoomIn => _t('randomWalkZoomIn');
  String get randomWalkZoomOut => _t('randomWalkZoomOut');
  String get randomWalkJump => _t('randomWalkJump');
  String get randomWalkEnd => _t('randomWalkEnd');
  String get randomWalkAttachment => _t('randomWalkAttachment');
  String get randomWalkReference => _t('randomWalkReference');
  String get randomWalkBacklink => _t('randomWalkBacklink');
  String get randomWalkTag => _t('randomWalkTag');
  String get randomWalkText => _t('randomWalkText');
  String get randomWalkRecap => _t('randomWalkRecap');
  String get randomWalkRecapRange => _t('randomWalkRecapRange');
  String get randomWalkRecapFrom => _t('randomWalkRecapFrom');
  String get randomWalkRecapTo => _t('randomWalkRecapTo');
  String get randomWalkRecapNotes => _t('randomWalkRecapNotes');
  String get randomWalkRecapChars => _t('randomWalkRecapChars');
  String get randomWalkRecapFarthest => _t('randomWalkRecapFarthest');
  String get randomWalkContinue => _t('randomWalkContinue');
  String get randomWalkExit => _t('randomWalkExit');
  String randomWalkRecapDays(int days) => days == 1
      ? _t('randomWalkRecapDay')
      : _t('randomWalkRecapDays').replaceAll('{days}', '$days');
  String randomWalkRecapStep(int step) =>
      _t('randomWalkRecapStep').replaceAll('{step}', '$step');
  String get cognitiveMap => _t('cognitiveMap');
  String get cognitiveMapDescription => _t('cognitiveMapDescription');
  String get cognitiveMapRefresh => _t('cognitiveMapRefresh');
  String get cognitiveMapThemes => _t('cognitiveMapThemes');
  String get cognitiveMapRefreshFailed => _t('cognitiveMapRefreshFailed');
  String get cognitiveMapRetry => _t('cognitiveMapRetry');
  String get cognitiveMapZoomIn => _t('cognitiveMapZoomIn');
  String get cognitiveMapZoomOut => _t('cognitiveMapZoomOut');
  String get cognitiveMapOverview => _t('cognitiveMapOverview');
  String get cognitiveMapAllTime => _t('cognitiveMapAllTime');
  String get cognitiveMapTagFilter => _t('cognitiveMapTagFilter');
  String get cognitiveMapAllTags => _t('cognitiveMapAllTags');
  String get cognitiveMapEmptyMonth => _t('cognitiveMapEmptyMonth');
  String get cognitiveMapClearFilter => _t('cognitiveMapClearFilter');
  String get cognitiveMapBuilding => _t('cognitiveMapBuilding');
  String get cognitiveMapStageCollecting => _t('cognitiveMapStageCollecting');
  String get cognitiveMapStageComparing => _t('cognitiveMapStageComparing');
  String get cognitiveMapStageGrouping => _t('cognitiveMapStageGrouping');
  String get cognitiveMapStageLayout => _t('cognitiveMapStageLayout');
  String get cognitiveMapEmptyLibrary => _t('cognitiveMapEmptyLibrary');
  String get cognitiveMapEmptyLibraryHint => _t('cognitiveMapEmptyLibraryHint');
  String get cognitiveMapFailed => _t('cognitiveMapFailed');
  String get cognitiveMapNoteMissing => _t('cognitiveMapNoteMissing');
  String get cognitiveMapUngrouped => _t('cognitiveMapUngrouped');
  String get cognitiveMapUngroupedHint => _t('cognitiveMapUngroupedHint');
  String get cognitiveMapNoNotesInRange => _t('cognitiveMapNoNotesInRange');
  String get cognitiveMapRepresentative => _t('cognitiveMapRepresentative');
  String get cognitiveMapBrowseByTime => _t('cognitiveMapBrowseByTime');
  String get cognitiveMapLoadFailed => _t('cognitiveMapLoadFailed');
  String cognitiveMapNotesUnavailable(int count) => _t(
        'cognitiveMapNotesUnavailable',
      ).replaceAll('{count}', '$count');
  String get cognitiveMapEmptyNote => _t('cognitiveMapEmptyNote');
  String cognitiveMapSemantics(int themes, int notes) => _t(
        'cognitiveMapSemantics',
      ).replaceAll('{themes}', '$themes').replaceAll('{notes}', '$notes');
  String cognitiveMapNoteCount(int count) =>
      _t('cognitiveMapNoteCount').replaceAll('{count}', '$count');
  String cognitiveMapThemeRange(int count) =>
      _t('cognitiveMapThemeRange').replaceAll('{count}', '$count');
  String get imageGallery => _t('imageGallery', fallback: '有图片');
  String get videoGallery => _t('videoGallery', fallback: '有视频');
  String get mediaFilter => _t('mediaFilter', fallback: '筛选');
  String get noImageNotes => _t('noImageNotes', fallback: '还没有带图片的笔记');
  String get noVideoNotes => _t('noVideoNotes', fallback: '还没有带视频的笔记');
  String get noteHistory => _t('noteHistory', fallback: '历史版本');
  String get noHistory => _t('noHistory', fallback: '暂无历史版本');
  String get noHistoryHint => _t('noHistoryHint', fallback: '每次保存和编辑过程都会自动留档');
  String get restoreVersion => _t('restoreVersion', fallback: '恢复此版本');
  String get versionRestored => _t('versionRestored', fallback: '已恢复该版本');
  String get faq => _t('faq', fallback: '常见问题');
  String get fontSelection => _t('fontSelection', fallback: '字体选择');
  String get noteVisibility => _t('noteVisibility', fallback: '笔记状态');
  String get private => _t('private', fallback: '私有');
  String get public => _t('public', fallback: '公开');
  String get register => _t('register', fallback: '注册');
  String get confirmPassword => _t('confirmPassword', fallback: '确认密码');
  String get email => _t('email', fallback: '邮箱');
  String get save => _t('save', fallback: '保存');
  String get cancel => _t('cancel', fallback: '取消');
  String get delete => _t('delete', fallback: '删除');
  String get edit => _t('edit', fallback: '编辑');
  String get confirm => _t('confirm', fallback: '确认');
  String get logout => _t('logout', fallback: '退出登录');
  String get export => _t('export', fallback: '导出');
  String get import => _t('import', fallback: '导入');
  String get nickname => _t('nickname', fallback: '昵称');
  String get newPassword => _t('newPassword', fallback: '新密码');
  String get serverConnection => _t('serverConnection', fallback: '服务器连接');
  String get connectionStatus => _t('connectionStatus', fallback: '连接状态');
  String get connected => _t('connected', fallback: '已连接');
  String get diagnosing => _t('diagnosing', fallback: '诊断中...');
  String get connectionDiagnosis => _t('connectionDiagnosis', fallback: '连接诊断');
  String get connectionLog => _t('connectionLog', fallback: '连接日志');
  String get success => _t('success', fallback: '成功');
  String get failed => _t('failed', fallback: '失败');
  String get updateFailed => _t('updateFailed', fallback: '更新失败');
  String get syncSuccess => _t('syncSuccess', fallback: '同步成功');

  String get themeSystem => locale.languageCode == 'zh' ? '跟随系统' : 'System';
  String get themeLight => locale.languageCode == 'zh' ? '纸白' : 'Light';
  String get themeDark => locale.languageCode == 'zh' ? '幽谷' : 'Dark';
  String get themeSystemDesc =>
      locale.languageCode == 'zh' ? '跟随系统设置' : 'Follow system settings';
  String get themeLightDesc =>
      locale.languageCode == 'zh' ? '浅色主题' : 'Light theme';
  String get themeDarkDesc =>
      locale.languageCode == 'zh' ? '深色主题' : 'Dark theme';

  String get fontSizeMini => locale.languageCode == 'zh' ? '极小' : 'Mini';
  String get fontSizeSmall => locale.languageCode == 'zh' ? '小' : 'Small';
  String get fontSizeNormal => locale.languageCode == 'zh' ? '标准' : 'Normal';
  String get fontSizeLarge => locale.languageCode == 'zh' ? '大' : 'Large';
  String get fontSizeXLarge =>
      locale.languageCode == 'zh' ? '特大' : 'Extra Large';
  String get fontSizeMiniDesc => locale.languageCode == 'zh'
      ? '最小字体，节省空间'
      : 'Minimum font size, space-saving';
  String get fontSizeSmallDesc => locale.languageCode == 'zh'
      ? '适合阅读大量文字'
      : 'Suitable for reading large amounts of text';
  String get fontSizeNormalDesc =>
      locale.languageCode == 'zh' ? '默认字体大小' : 'Default font size';
  String get fontSizeLargeDesc =>
      locale.languageCode == 'zh' ? '更易于阅读' : 'Easier to read';
  String get fontSizeXLargeDesc =>
      locale.languageCode == 'zh' ? '最大字体' : 'Maximum font size';

  String get autoSync => locale.languageCode == 'zh' ? '自动同步' : 'Auto Sync';
  String get autoSyncDesc => locale.languageCode == 'zh'
      ? '定期自动同步笔记'
      : 'Automatically sync notes periodically';
  String get syncInterval =>
      locale.languageCode == 'zh' ? '同步间隔' : 'Sync Interval';

  String get rememberPassword =>
      locale.languageCode == 'zh' ? '记住密码' : 'Remember Password';
  String get rememberPasswordDesc => locale.languageCode == 'zh'
      ? '保存账号和密码到本地'
      : 'Save account and password locally';
  String get autoLogin => locale.languageCode == 'zh' ? '自动登录' : 'Auto Login';
  String get autoLoginDesc => locale.languageCode == 'zh'
      ? '启动应用时跳过登录页面直接进入'
      : 'Skip login page when starting the app';

  String get autoShowEditor =>
      locale.languageCode == 'zh' ? '启动自动弹出编辑框' : 'Auto Show Editor on Launch';
  String get autoShowEditorDesc => locale.languageCode == 'zh'
      ? '打开应用时自动弹出笔记编辑框，快速记录灵感'
      : 'Automatically open note editor when app starts, quickly capture inspiration';
  String get autoShowEditorEnabled => locale.languageCode == 'zh'
      ? '已开启启动自动弹出编辑框'
      : 'Auto show editor on launch enabled';
  String get autoShowEditorDisabled => locale.languageCode == 'zh'
      ? '已关闭启动自动弹出编辑框'
      : 'Auto show editor on launch disabled';

  String minutesFormat(int minutes) =>
      locale.languageCode == 'zh' ? '$minutes分钟' : '$minutes minutes';

  // ===== 语言名称 (23种语言) =====
  String get languageSystem => _t('languageSystem', fallback: '跟随系统');
  String get languageChineseSimplified =>
      _t('languageChineseSimplified', fallback: '简体中文');
  String get languageChineseTraditionalTW =>
      _t('languageChineseTraditionalTW', fallback: '繁体中文（台湾）');
  String get languageChineseTraditionalHK =>
      _t('languageChineseTraditionalHK', fallback: '繁体中文（香港）');
  String get languageEnglish => _t('languageEnglish', fallback: 'English');
  String get languageJapanese => _t('languageJapanese', fallback: '日本語');
  String get languageKorean => _t('languageKorean', fallback: '한국어');
  String get languageFrench => _t('languageFrench', fallback: 'Français');
  String get languageGerman => _t('languageGerman', fallback: 'Deutsch');
  String get languageSpanish => _t('languageSpanish', fallback: 'Español');
  String get languagePortuguesePT =>
      _t('languagePortuguesePT', fallback: 'Português (PT)');
  String get languagePortugueseBR =>
      _t('languagePortugueseBR', fallback: 'Português (BR)');
  String get languageItalian => _t('languageItalian', fallback: 'Italiano');
  String get languageRussian => _t('languageRussian', fallback: 'Русский');
  String get languageArabic => _t('languageArabic', fallback: 'العربية');
  String get languageThai => _t('languageThai', fallback: 'ไทย');
  String get languageVietnamese =>
      _t('languageVietnamese', fallback: 'Tiếng Việt');
  String get languageIndonesian =>
      _t('languageIndonesian', fallback: 'Bahasa Indonesia');
  String get languageMalay => _t('languageMalay', fallback: 'Bahasa Melayu');
  String get languageTurkish => _t('languageTurkish', fallback: 'Türkçe');
  String get languagePolish => _t('languagePolish', fallback: 'Polski');
  String get languageDutch => _t('languageDutch', fallback: 'Nederlands');
  String get languageHindi => _t('languageHindi', fallback: 'हिन्दी');

  String get selectTheme => _t('selectTheme', fallback: '选择主题');
  String get selectFont => _t('selectFont', fallback: '选择字体');
  String get selectNoteVisibility =>
      _t('selectNoteVisibility', fallback: '选择笔记状态');
  String get selectLanguage =>
      locale.languageCode == 'zh' ? '选择语言' : 'Select Language';
  String get downloadFonts =>
      locale.languageCode == 'zh' ? '下载字体' : 'Download fonts';
  String get fontSource => _t('fontSource', fallback: '下载来源');
  String get fontSourceHint =>
      locale.languageCode == 'zh' ? '切换下载线路' : 'Choose a download server';
  String get fontPacks => _t('fontPacks', fallback: '字体包');
  String get fontPackDownload => _t('fontPackDownload', fallback: '下载');
  String get fontPackReady => _t('fontPackReady', fallback: '已下载，可离线使用');
  String get fontDownloadInProgress =>
      _t('fontDownloadInProgress', fallback: '正在下载');
  String get fontDownloadCloseWait => locale.languageCode == 'zh'
      ? '下载完成后可关闭'
      : 'Close when the download finishes';
  String get fontDownloadFailed =>
      _t('fontDownloadFailed', fallback: '下载未完成。请检查网络，或切换下载来源后重试。');
  String get fontSourceSaveFailed => locale.languageCode == 'zh'
      ? '未能保存下载来源偏好。'
      : 'Could not save the font source preference.';

  String get privateDesc => _t('privateDesc', fallback: '仅自己可见');
  String get publicDesc => _t('publicDesc', fallback: '所有人可见');

  String get fontFamilyDefault => _t('fontFamilyDefault', fallback: '系统默认');
  String get fontFamilyNotoSans => _t('fontFamilyNotoSans', fallback: '系统黑体');
  String get fontFamilyNotoSerif => _t('fontFamilyNotoSerif', fallback: '系统宋体');

  String get fontFamilyDefaultDesc =>
      _t('fontFamilyDefaultDesc', fallback: '系统默认，清晰现代');
  String get fontFamilyNotoSansDesc =>
      _t('fontFamilyNotoSansDesc', fallback: 'Noto Sans SC，现代简洁');
  String get fontFamilyNotoSerifDesc =>
      _t('fontFamilyNotoSerifDesc', fallback: 'Noto Serif SC，优雅复古');

  String languageChanged(String language) => locale.languageCode == 'zh'
      ? '语言已切换为$language'
      : 'Language changed to $language';

  String fontChanged(String fontName) => locale.languageCode == 'zh'
      ? '字体已切换为$fontName'
      : 'Font changed to $fontName';

  // ===== 主页和通用 =====
  String get home => locale.languageCode == 'zh' ? '首页' : 'Home';
  String get notes => locale.languageCode == 'zh' ? '笔记' : 'Notes';
  String get search => locale.languageCode == 'zh' ? '搜索' : 'Search';
  String get add => locale.languageCode == 'zh' ? '添加' : 'Add';
  String get back => locale.languageCode == 'zh' ? '返回' : 'Back';
  String get done => locale.languageCode == 'zh' ? '完成' : 'Done';
  String get close => locale.languageCode == 'zh' ? '关闭' : 'Close';

  // ===== 侧边栏 =====
  String get allNotes => _t('allNotes', fallback: '全部笔记');
  String get allTags => _t('allTags', fallback: '全部标签');
  String get account => _t('account', fallback: '账号');
  String get tags => _t('tags', fallback: '标签');
  String get notifications =>
      locale.languageCode == 'zh' ? '通知' : 'Notifications';

  // ===== AI 洞察 =====
  String get aiInsight => _t('aiInsight', fallback: 'AI 洞察');
  String get aiInsightScope => _t('aiInsightScope', fallback: '分析范围');
  String get aiInsightSummarySetting => _t('aiInsightSummarySetting');
  String get aiInsightSummarySettingDescription =>
      _t('aiInsightSummarySettingDescription');
  String get aiInsightScopeAll => _t('aiInsightScopeAll', fallback: '全部笔记');
  String get aiInsightScope30 => _t('aiInsightScope30', fallback: '最近 30 天');
  String get aiInsightScope90 => _t('aiInsightScope90', fallback: '最近 90 天');
  String get aiInsightScopeYear => _t('aiInsightScopeYear', fallback: '最近一年');
  String get aiInsightPickLens =>
      _t('aiInsightPickLens', fallback: '选择一个视角，开始洞察');
  String get aiInsightNewLens => _t('aiInsightNewLens', fallback: '新建视角');
  String get aiInsightGenerating =>
      _t('aiInsightGenerating', fallback: '正在通读你的笔记…');
  String get aiInsightThinking => _t('aiInsightThinking');
  String get aiInsightWriting => _t('aiInsightWriting');
  String get aiInsightReasoningHeading => _t('aiInsightReasoningHeading');
  String get aiInsightReportHeading => _t('aiInsightReportHeading');
  String get aiInsightLatest => _t('aiInsightLatest');
  String get aiInsightRegenerate => _t('aiInsightRegenerate', fallback: '重新生成');
  String get aiInsightSwitchLens => _t('aiInsightSwitchLens', fallback: '换个视角');
  String get aiInsightCopy => _t('aiInsightCopy', fallback: '复制全文');
  String get aiInsightViewPrompt =>
      _t('aiInsightViewPrompt', fallback: '查看提示词');
  String get aiInsightEditPrompt =>
      _t('aiInsightEditPrompt', fallback: '编辑提示词');

  // ===== 笔记相关 =====
  String get createNote => locale.languageCode == 'zh' ? '新建笔记' : 'Create Note';
  String get editNote => locale.languageCode == 'zh' ? '编辑笔记' : 'Edit Note';
  String get deleteNote => locale.languageCode == 'zh' ? '删除笔记' : 'Delete Note';
  String get pinNote => locale.languageCode == 'zh' ? '置顶笔记' : 'Pin Note';
  String get unpinNote => locale.languageCode == 'zh' ? '取消置顶' : 'Unpin Note';
  String get pinned => _t('pinned', fallback: '已置顶');
  String get unpinned => _t('unpinned', fallback: '已取消置顶');
  String get shareNote => locale.languageCode == 'zh' ? '分享笔记' : 'Share Note';
  String get copyNote => locale.languageCode == 'zh' ? '复制笔记' : 'Copy Note';
  String get noteContent =>
      locale.languageCode == 'zh' ? '笔记内容' : 'Note Content';
  String get searchNotes =>
      locale.languageCode == 'zh' ? '搜索笔记' : 'Search notes';
  String searchResultsCount(int count) =>
      _t('searchResultsCount', fallback: '找到 {count} 条结果')
          .replaceAll('{count}', count.toString());
  String searchLoadedCount(int count) =>
      _t('searchLoadedCount', fallback: '已显示 {count} 条结果')
          .replaceAll('{count}', count.toString());
  String get noSearchResults => _t('noSearchResults', fallback: '没有找到相关笔记');
  String get searchEmptyTitle => _t('searchEmptyTitle', fallback: '搜索你的笔记');
  String get searchEmptyHint => _t(
        'searchEmptyHint',
        fallback: '输入关键词或标签，找回写下过的想法',
      );
  String get searchFailedToLoad =>
      _t('searchFailedToLoad', fallback: '加载搜索结果失败');

  // ===== 拆成卡片（CARD-01） =====
  String get noteCardSplit => _t('noteCardSplit', fallback: '拆成卡片');
  String get noteCardSplitDescription => _t('noteCardSplitDescription');
  String get noteCardSplitPickTitle =>
      _t('noteCardSplitPickTitle', fallback: '选一条笔记');
  String get noteCardSplitPickHint => _t(
        'noteCardSplitPickHint',
        fallback: '选中的笔记会被拆成几张卡片，原笔记不会改动',
      );
  String get noteCardSplitSearchHint => _t(
        'noteCardSplitSearchHint',
        fallback: '搜索笔记，可以找到很早以前的',
      );
  String get noteCardSplitEmptyLibrary =>
      _t('noteCardSplitEmptyLibrary', fallback: '还没有笔记可拆');
  String get noteCardSplitEmptyLibraryHint => _t(
        'noteCardSplitEmptyLibraryHint',
        fallback: '先写一条带正文的笔记，再回来拆成卡片',
      );
  String get noteCardSplitNoMatch =>
      _t('noteCardSplitNoMatch', fallback: '没有找到可拆的笔记');
  String get noteCardSplitNoMatchHint => _t(
        'noteCardSplitNoMatchHint',
        fallback: '换个关键词试试；只有附件的笔记不能拆成卡片',
      );
  String get noteCardSplitAttachmentOnly =>
      _t('noteCardSplitAttachmentOnly', fallback: '仅附件');
  String get noteCardSplitAttachmentOnlyHint => _t(
        'noteCardSplitAttachmentOnlyHint',
        fallback: '这条笔记只有附件，没有可以拆成卡片的正文',
      );
  String get noteCardSplitSelectedContent =>
      _t('noteCardSplitSelectedContent', fallback: '所选笔记正文');
  String get noteCardSplitUseNote =>
      _t('noteCardSplitUseNote', fallback: '用这条笔记拆卡');
  String get noteCardSplitLoadFailed =>
      _t('noteCardSplitLoadFailed', fallback: '加载笔记失败');
  String noteCardSplitLoadedCount(int count) =>
      _t('noteCardSplitLoadedCount', fallback: '已显示 {count} 条')
          .replaceAll('{count}', count.toString());

  // ===== 排序 =====
  String get sortBy => locale.languageCode == 'zh' ? '排序方式' : 'Sort By';
  String get relatedNotes => _t('relatedNotes', fallback: '相关笔记');
  String get relatedNotesSameSource => _t('relatedNotesSameSource');
  String get findingRelatedNotes =>
      _t('findingRelatedNotes', fallback: '正在查找相关笔记…');

  // ===== 设置 =====
  String get advancedSettings =>
      locale.languageCode == 'zh' ? '高级设置' : 'Advanced Settings';
  String get feedback => locale.languageCode == 'zh' ? '意见反馈' : 'Feedback';

  // ===== 同步 =====
  String get syncing => locale.languageCode == 'zh' ? '同步中...' : 'Syncing...';
  String get lastSync => locale.languageCode == 'zh' ? '上次同步' : 'Last sync';

  // ===== 时间 =====
  String get today => locale.languageCode == 'zh' ? '今天' : 'Today';
  String get yesterday => locale.languageCode == 'zh' ? '昨天' : 'Yesterday';
  String get thisWeek => locale.languageCode == 'zh' ? '本周' : 'This week';
  String get thisMonth => locale.languageCode == 'zh' ? '本月' : 'This month';

  // ===== 提示消息 =====
  String get loading => locale.languageCode == 'zh' ? '加载中...' : 'Loading...';
  String get operationFailed =>
      locale.languageCode == 'zh' ? '操作失败' : 'Operation failed';

  // ===== 删除确认 =====

  // ===== 导入导出 =====
  String get lastBackup => _t('lastBackup', fallback: '上次备份');
  String get neverBackedUp => _t('neverBackedUp', fallback: '从未备份');
  String get exportFormat => _t('exportFormat', fallback: '导出格式');
  String get includeImages => _t('includeImages', fallback: '包含图片');
  String get importHistory => _t('importHistory', fallback: '导入历史');
  String get startImport => _t('startImport', fallback: '开始导入');

  // ===== 实验室 =====
  String get inDevelopment => _t('inDevelopment', fallback: '开发中');

  // ===== 反馈 =====
  String get featureSuggestion => _t('featureSuggestion', fallback: '功能建议');
  String get uiOptimization => _t('uiOptimization', fallback: '界面优化');
  String get performanceIssue => _t('performanceIssue', fallback: '性能问题');
  String get other => _t('other', fallback: '其他');
  String get feedbackSuccess => _t('feedbackSuccess', fallback: '反馈发送成功！');

  // ===== 侧边栏扩展 =====
  String get logoutButton => _t('logoutButton', fallback: '退出登录');
  String get logoutConfirm => _t('logoutConfirm', fallback: '确认退出');
  String get logoutMessage => _t('logoutMessage', fallback: '退出登录时如何处理本地数据？');
  String get confirmLogout => _t('confirmLogout', fallback: '确定退出');
  String get logoutFailed => _t('logoutFailed', fallback: '退出登录失败');

  // ===== 随机回顾 =====
  String get updatingFailed => _t('updatingFailed', fallback: '更新失败');
  String get cannotOpenLink => _t('cannotOpenLink', fallback: '无法打开链接');
  String get linkError => _t('linkError', fallback: '链接错误');
  String get copiedToClipboard => _t('copiedToClipboard', fallback: '已复制到剪贴板');
  String get noteDeleted => _t('noteDeleted', fallback: '笔记已删除');
  String get noteRestored => _t('noteRestored', fallback: '笔记已恢复');
  String get undo => _t('undo', fallback: '撤销');
  String get deleteFailed => _t('deleteFailed', fallback: '删除失败');
  String get deleteNoteConfirmTitle =>
      _t('deleteNoteConfirmTitle', fallback: '删除笔记');
  String get deleteNoteConfirmBody => _t(
        'deleteNoteConfirmBody',
        fallback: '是否确认删除，删除笔记会移至回收站，30 天内可以前往回收站恢复',
      );
  String get showAll => _t('showAll', fallback: '显示全部');
  String get unknown => _t('unknown', fallback: '未知');

  // ===== AI设置 =====
  String get aiSettings => _t('aiSettings', fallback: 'AI 设置');
  String get aiFeatures => _t('aiFeatures', fallback: 'AI功能');
  String get apiConfiguration => _t('apiConfiguration', fallback: 'API配置');
  String get aiModel => _t('aiModel', fallback: 'AI模型');
  String get modelSelection => _t('modelSelection', fallback: '模型名称');
  String get selectModel => _t('selectModel', fallback: '常用模型示例');
  String get apiKey => _t('apiKey', fallback: 'API密钥');
  String get saveConfiguration => _t('saveConfiguration', fallback: 'AI配置已保存');

  // ===== 关于 & 帮助 =====
  String get aboutUs => _t('aboutUs', fallback: '关于我们');
  String get version => _t('version', fallback: '版本');
  String get contactUs => _t('contactUs', fallback: '联系我们');
  String get helpCenter => _t('helpCenter', fallback: '帮助中心');
  String get gettingStarted => _t('gettingStarted', fallback: '开始使用');
  String get noteFeatures => _t('noteFeatures', fallback: '笔记功能');
  String get tagFeatures => _t('tagFeatures', fallback: '标签功能');
  String get dataSync => _t('dataSync', fallback: '数据与备份');
  String get formatEditing => _t('formatEditing', fallback: '格式编辑');
  String get commonQuestions => _t('commonQuestions', fallback: '常见问题');

  // ===== 标签页 =====
  String get searchTags => _t('searchTags', fallback: '搜索标签...');

  // ===== 数据清理 =====
  String get cleanupConfirm => _t('cleanupConfirm', fallback: '确认清理');
  String get cleanupAllDataMessage =>
      _t('cleanupAllDataMessage', fallback: '此操作将删除所有本地笔记数据，且不可恢复。是否继续？');
  String get cleanupImagesMessage =>
      _t('cleanupImagesMessage', fallback: '此操作将删除所有未使用的图片文件。是否继续？');
  String get cleanupHistoryMessage =>
      _t('cleanupHistoryMessage', fallback: '此操作将删除所有导入导出历史记录。是否继续？');
  String get cleanupFailed => _t('cleanupFailed', fallback: '清理失败');
  String get deleteAllHistorySubtitle =>
      _t('deleteAllHistorySubtitle', fallback: '删除所有导入导出的历史记录');
  String get dangerOperationSubtitle =>
      _t('dangerOperationSubtitle', fallback: '危险操作：删除所有本地笔记数据，此操作不可恢复');
  String get notesItem => _t('notesItem', fallback: '条笔记');
  String get imagesItem => _t('imagesItem', fallback: '张图片');
  String get notesCount => _t('notesCount', fallback: '笔记数量');
  String get databaseSize => _t('databaseSize', fallback: '数据库大小');
  String get cacheSize => _t('cacheSize', fallback: '缓存大小');
  String get imagesCount => _t('imagesCount', fallback: '图片数量');
  String get dataStatistics => _t('dataStatistics', fallback: '数据统计');
  String get refreshData => _t('refreshData', fallback: '刷新数据');
  String get cleanupOperations => _t('cleanupOperations', fallback: '清理操作');
  String get cleanCache => _t('cleanCache', fallback: '清理缓存');
  String get allNotesCleanedSuccess =>
      _t('allNotesCleanedSuccess', fallback: '所有笔记已清理');

  // ===== 主页空状态 =====
  String get noNotesYet => _t('noNotesYet', fallback: '还没有笔记');
  String get clickToCreate => _t('clickToCreate', fallback: '点击右下角的按钮开始创建');

  // ===== 引导页 =====
  String get onboardingTitle1 => _t('onboardingTitle1', fallback: '随手记录');
  String get onboardingDesc1 =>
      _t('onboardingDesc1', fallback: '打开就写，文字、图片、待办和链接都能放在一条笔记里');
  String get onboardingTitle2 => _t('onboardingTitle2', fallback: '用标签整理');
  String get onboardingDesc2 =>
      _t('onboardingDesc2', fallback: '支持层级标签、搜索和回顾，记录多了也能找回来');
  String get onboardingTitle3 => _t('onboardingTitle3', fallback: '数据留在本机');
  String get onboardingDesc3 => _t(
        'onboardingDesc3',
        fallback: '笔记存在本机，不联网也能用；要带走就导出加密 ZIP 或同步到 WebDAV',
      );
  String get onboardingTitle4 => _t('onboardingTitle4', fallback: '多平台支持');
  String get onboardingDesc4 =>
      _t('onboardingDesc4', fallback: '支持手机、平板、电脑多端协作\n让你的创作思路在任何设备上延续');
  String get skip => _t('skip', fallback: '跳过');
  String get next => _t('next', fallback: '下一步');

  // ===== 侧边栏其他 =====
  String get activityLog => _t('activityLog', fallback: '活动记录');
  String get notificationCenter => _t('notificationCenter', fallback: '通知中心');
  String get activityLevel => _t('activityLevel', fallback: '活跃度');
  String unreadNotificationsCount(int count) {
    final template = _t('unreadNotificationsCount', fallback: '{count}条未读信息');
    return template.replaceAll('{count}', count.toString());
  }

  // ===== 登录注册 =====
  String get localMode => _t('localMode', fallback: '本地运行');

  // ===== 通用对话框 =====
  String get featureInDevelopment =>
      _t('featureInDevelopment', fallback: '该功能正在开发中，敬请期待！\n我们会尽快为您带来更多精彩功能。');
  String get ok => _t('ok', fallback: '好的');

  // ===== 账户信息 =====
  String get createdTime => _t('createdTime', fallback: '创建时间');
  String get createdTimeLabel => _t('createdTimeLabel', fallback: '创建时间：');
  String get emailNotSet => _t('emailNotSet', fallback: '未设置邮箱');
  String get basicInfo => _t('basicInfo', fallback: '基本信息');
  String get modifyNickname => _t('modifyNickname', fallback: '修改昵称');
  String get modifyEmail => _t('modifyEmail', fallback: '修改邮箱');
  String get modifyPassword => _t('modifyPassword', fallback: '修改密码');
  String get syncPersonalInfo => _t('syncPersonalInfo', fallback: '立即同步');
  String get syncPersonalInfoDesc =>
      _t('syncPersonalInfoDesc', fallback: '从服务器同步最新的个人资料');
  String get logoutDesc => _t('logoutDesc', fallback: '退出当前账号并返回登录页');
  String get notLoggedInOrAPINotInitialized =>
      _t('notLoggedInOrAPINotInitialized', fallback: '未登录或API服务未初始化');
  String get userInfoSyncFailed => _t('userInfoSyncFailed', fallback: '同步失败');
  String get resourceServiceNotInitialized =>
      _t('resourceServiceNotInitialized', fallback: '资源服务未初始化');
  String get uploadedAvatarUrlMissing =>
      _t('uploadedAvatarUrlMissing', fallback: '无法获取上传的头像URL');
  String get uploadAvatarFailed => _t('uploadAvatarFailed', fallback: '上传头像失败');
  String get emailUpdateSuccess => _t('emailUpdateSuccess', fallback: '邮箱更新成功');
  String get emailUpdateFailed => _t('emailUpdateFailed', fallback: '邮箱更新失败');
  String get welcomeToInkPaperShort =>
      _t('welcomeToInkPaperShort', fallback: '欢迎使用 InkPaper');
  String get loginToUnlockFeatures =>
      _t('loginToUnlockFeatures', fallback: '登录后解锁更多精彩功能');
  String get cloudSyncFeature => _t('cloudSyncFeature', fallback: '云端同步');
  String get cloudSyncDesc => _t('cloudSyncDesc', fallback: '笔记实时同步，随时随地访问');
  String get aiAssistantFeature => _t('aiAssistantFeature', fallback: 'AI 助手');
  String get aiAssistantDesc =>
      _t('aiAssistantDesc', fallback: '智能总结、扩展、改进笔记内容');
  String get remindersFeature => _t('remindersFeature', fallback: '定时提醒');
  String get remindersDesc => _t('remindersDesc', fallback: '重要事项不错过，高效管理时间');

  // ===== 服务器连接 =====
  String get connectionNormal =>
      _t('connectionNormal', fallback: '服务器连接正常，数据同步正常');
  String get pleaseCheckServerSettings =>
      _t('pleaseCheckServerSettings', fallback: '请检查服务器设置');
  String get host => _t('host', fallback: '主机地址');
  String get port => _t('port', fallback: '端口');
  String get latency => _t('latency', fallback: '延迟');
  String get lastSyncTime => _t('lastSyncTime', fallback: '上次同步');
  String get syncNowButton => _t('syncNowButton', fallback: '立即同步');
  String get serverAddress => _t('serverAddress', fallback: '服务器地址');
  String get portNumber => _t('portNumber', fallback: '端口号');
  String get enterAPIKey => _t('enterAPIKey', fallback: '请输入API密钥');

  // ===== 意见反馈 =====
  String get yourOpinionMatters =>
      _t('yourOpinionMatters', fallback: '您的意见很重要');
  String get quickFeedback => _t('quickFeedback', fallback: '快速反馈');
  String get uiBeautiful => _t('uiBeautiful', fallback: '界面很漂亮，体验很棒！');
  String get moreTemplates => _t('moreTemplates', fallback: '希望增加更多笔记模板');
  String get fasterSync => _t('fasterSync', fallback: '备份速度可以更快一些');
  String get moreFormats => _t('moreFormats', fallback: '希望支持更多文件格式');
  String get problemReport => _t('problemReport', fallback: '问题反馈');
  String get feedbackTypeRequired =>
      _t('feedbackTypeRequired', fallback: '反馈类型');
  String get contactMethod => _t('contactMethod', fallback: '联系方式');
  String get feedbackContentRequired =>
      _t('feedbackContentRequired', fallback: '反馈内容');
  String get feedbackContentPlaceholder => _t(
        'feedbackContentPlaceholder',
        fallback: '请详细描述您遇到的问题或建议...\n\n我们会认真对待每一条反馈，并尽快回复您。',
      );
  String get copyEmail => _t('copyEmail', fallback: '复制邮箱');
  String get feedbackSuccessMessage =>
      _t('feedbackSuccessMessage', fallback: '感谢您的反馈！我们会认真阅读并尽快回复您。');
  String get feedbackFailed =>
      _t('feedbackFailed', fallback: '发送失败，已为您复制反馈内容到剪贴板');
  String get feedbackCopied =>
      _t('feedbackCopied', fallback: '反馈内容已复制到剪贴板\n您可以直接发送到：');
  String get sendFeedback => _t('sendFeedback', fallback: '发送反馈');

  // ===== 导入导出 =====
  String get exportTab => _t('exportTab', fallback: '导出备份');
  String get importTab => _t('importTab', fallback: '导入历史');
  String get backupInfoTitle => _t('backupInfoTitle', fallback: '备份信息');
  String get lastBackupTime => _t('lastBackupTime', fallback: '上次备份');
  String get backupSizeLabel => _t('backupSizeLabel', fallback: '备份大小');
  String get exportOptionsTitle => _t('exportOptionsTitle', fallback: '导出选项');
  String get exportFormatLabel => _t('exportFormatLabel', fallback: '导出格式');
  String get includeImagesLabel => _t('includeImagesLabel', fallback: '包含图片');
  String get includeImagesDescription =>
      _t('includeImagesDescription', fallback: '所有格式都会打包为 ZIP，图片文件一并放进去');
  String get includeVideosLabel => _t('includeVideosLabel', fallback: '包含视频');
  String get includeVideosDescription => _t(
        'includeVideosDescription',
        fallback: '视频也一并打包；备份包会明显变大，单段超过 150MB 会跳过',
      );
  String get includeRecordingsLabel =>
      _t('includeRecordingsLabel', fallback: '包含录音');
  String get includeRecordingsDescription => _t(
        'includeRecordingsDescription',
        fallback: '把笔记里的录音一并打包进备份 ZIP；关闭后备份只含文字，不含录音',
      );
  String get includeTagsLabel => _t('includeTagsLabel', fallback: '包含标签');
  String get includeTagsDescription =>
      _t('includeTagsDescription', fallback: '保留笔记的标签信息');
  String get encryptionOptionsTitle =>
      _t('encryptionOptionsTitle', fallback: '加密选项');
  String get encryptBackupLabel => _t('encryptBackupLabel', fallback: '加密备份');
  String get encryptBackupDescription =>
      _t('encryptBackupDescription', fallback: '使用密码加密您的备份文件');
  String get encryptVideosWarning => _t(
        'encryptVideosWarning',
        fallback: '加密会把整个备份包再转一次 Base64，视频较大时容易失败；大视频建议改用 WebDAV 备份',
      );
  String get startExportButton => _t('startExportButton', fallback: '导出备份');

  // ===== 服务器信息页面 =====
  String get enabled => _t('enabled', fallback: '已启用');
  String get disabled => _t('disabled', fallback: '未启用');

  // ===== AI设置 =====
  String get enableAIAssistant => _t('enableAIAssistant', fallback: '启用AI助手');
  String get aiAssistantDescription =>
      _t('aiAssistantDescription', fallback: '开启后可使用AI辅助功能');
  String get apiAddressLabel => _t('apiAddressLabel', fallback: 'API地址');
  String get apiKeyLabel => _t('apiKeyLabel', fallback: 'API密钥');

  // ===== 数据清理补充 =====
  String get cleanCacheDescription =>
      _t('cleanCacheDescription', fallback: '缓存片段文档数据，不会影响笔记');
  String get cleanUnusedImagesDescription =>
      _t('cleanUnusedImagesDescription', fallback: '删除未关联到笔记的图片文件');

  // ===== 计数格式化 =====
  String notesCountFormatted(int count) => locale.languageCode == 'zh'
      ? '$count 条笔记'
      : '$count note${count == 1 ? '' : 's'}';

  String tagsCountFormatted(int count) => locale.languageCode == 'zh'
      ? '$count 个标签'
      : '$count tag${count == 1 ? '' : 's'}';

  // ===== 随机回顾 =====
  String get randomReviewTitle => _t('randomReviewTitle', fallback: '随机回顾');
  String get noNotesToReview => _t('noNotesToReview', fallback: '没有可回顾的笔记');
  String get reviewSettings => _t('reviewSettings', fallback: '回顾设置');
  String get reviewTimeRange => _t('reviewTimeRange', fallback: '回顾时间范围：');
  String get reviewNotesCount => _t('reviewNotesCount', fallback: '回顾笔记数量：');
  String get all => _t('all', fallback: '全部');
  String get days => _t('days', fallback: '天');
  String get items => _t('items', fallback: '条');
  String get characterCount => _t('characterCount', fallback: '字数统计');
  String get lastEdited => _t('lastEdited', fallback: '最后编辑');
  String get copyContent => _t('copyContent', fallback: '复制内容');
  String get itemsNote => _t('itemsNote', fallback: '条笔记');

  // ===== 周回顾 / 月回顾 =====
  String get periodicReview => _t('periodicReview', fallback: '周期回顾');
  String get askNotes => _t('askNotes', fallback: '问笔记');
  String get askNotesHint => _t('askNotesHint', fallback: '问问你的笔记…');
  String get reviewGenerating => _t('reviewGenerating', fallback: '正在生成回顾…');
  String get reviewRegenerate => _t('reviewRegenerate', fallback: '重新生成');
  String get reviewCopy => _t('reviewCopy', fallback: '复制');
  String get periodicReviewCopied =>
      _t('periodicReviewCopied', fallback: '已复制');
  String get reviewNoNotes => _t('reviewNoNotes', fallback: '这个周期还没有笔记');
  String get periodicReviewPrompt =>
      _t('periodicReviewPrompt', fallback: '回顾提示词');
  String get periodicReviewPromptHint => _t(
        'periodicReviewPromptHint',
        fallback: '用于侧边栏「回顾」里的周回顾 / 月回顾，留空使用默认提示词',
      );

  // ===== 反馈页面补充 =====
  String get feedbackTitle => _t('feedbackTitle', fallback: '意见反馈');
  String get feedbackWelcome =>
      _t('feedbackWelcome', fallback: '我们致力于为您提供最好的体验。您的每一个建议和反馈，都是我们前进的动力！');
  String get enterEmailOrWechat =>
      _t('enterEmailOrWechat', fallback: '请输入您的邮箱或微信号（选填）');
  String get enterFeedbackContent =>
      _t('enterFeedbackContent', fallback: '请输入您的反馈内容');
  String get sending => _t('sending', fallback: '发送中...');
  String get developerEmail => _t('developerEmail', fallback: '开发团队邮箱：');
  String get feedbackResponseTime =>
      _t('feedbackResponseTime', fallback: '我们会在 1-3 个工作日内回复您的反馈');
  String get complete => _t('complete', fallback: '完成');

  // ===== 通用计量单位 =====
  String get dayUnit => _t('dayUnit', fallback: '天');
  String get noteUnit => _t('noteUnit', fallback: '条');

  // ===== 时间相对表达 =====

  // ===== 导出导入补充 =====
  String get importSuccess => _t('importSuccess', fallback: '导入成功');
  String get exporting => _t('exporting', fallback: '导出中...');
  String get importing => _t('importing', fallback: '导入中...');
  String get dataImported => _t('dataImported', fallback: '数据已成功导入');

  // ===== 通知页面 =====
  String get clear => _t('clear', fallback: '清除');
  String get markAllRead => _t('markAllRead', fallback: '全部已读');
  String get noNotifications => _t('noNotifications', fallback: '暂无通知');
  String get earlier => _t('earlier', fallback: '更早');
  String get notificationDeleted =>
      _t('notificationDeleted', fallback: '已删除通知');
  String get refreshNotificationsFailed =>
      _t('refreshNotificationsFailed', fallback: '刷新通知失败，请检查网络连接');
  String get noReadNotificationsToDelete =>
      _t('noReadNotificationsToDelete', fallback: '没有已读通知可清除');
  String get clearReadNotifications =>
      _t('clearReadNotifications', fallback: '清除已读通知');
  String get clearFailed => _t('clearFailed', fallback: '清除失败');

  // ===== 服务器连接页面 =====
  String get notSynced => _t('notSynced', fallback: '未同步');
  String get connectionAbnormal => _t('connectionAbnormal', fallback: '连接异常');
  String get timeout => _t('timeout', fallback: '超时');
  String get syncFailedMessage => _t('syncFailedMessage', fallback: '同步失败');
  String get protocol => _t('protocol', fallback: '协议');
  String get testingAPIConnection =>
      _t('testingAPIConnection', fallback: '测试API连接...');

  // ===== 导入导出页面补充 =====
  String get fileName => _t('fileName', fallback: '文件名');
  String get shareBackupFile => _t('shareBackupFile', fallback: '分享备份文件');
  String get saveToDevice => _t('saveToDevice', fallback: '保存到设备');
  String get share => _t('share', fallback: '分享');
  String get shareFailed => _t('shareFailed', fallback: '分享失败: 文件不存在');
  String get selectExportMethod => _t('selectExportMethod', fallback: '选择导出方式');
  String get selectHowToSaveExportedFile =>
      _t('selectHowToSaveExportedFile', fallback: '请选择要如何保存导出的文件：');

  // 格式化方法
  String confirmClearReadNotifications(int count) {
    final template = _t(
      'confirmClearReadNotifications',
      fallback: '确定要清除 {count} 条已读通知吗？此操作不可恢复。',
    );
    return template.replaceAll('{count}', count.toString());
  }

  String notificationsCleared(int count) {
    final template = _t('notificationsCleared', fallback: '已清除 {count} 条通知');
    return template.replaceAll('{count}', count.toString());
  }

  String syncWarning(int hours) {
    final template = _t('syncWarning', fallback: '同步警告: 距离上次同步已超过{hours}小时');
    return template.replaceAll('{hours}', hours.toString());
  }

  String dnsResolutionSuccess(int ms) {
    final template = _t('dnsResolutionSuccess', fallback: 'DNS解析成功，耗时: {ms}ms');
    return template.replaceAll('{ms}', ms.toString());
  }

  String apiConnectionSuccess(int ms) {
    final template =
        _t('apiConnectionSuccess', fallback: 'API连接成功，响应时间: {ms}ms');
    return template.replaceAll('{ms}', ms.toString());
  }

  // ===== 帮助中心 =====
  String get markdownSupport => _t('markdownSupport', fallback: 'Markdown支持');
  String get fullTextSearch => _t('fullTextSearch', fallback: '全文搜索');

  // ===== 关于页面 =====
  String get aboutInkPaper => _t('aboutInkPaper', fallback: '关于InkPaper');
  String get appTagline => _t('appTagline', fallback: '记录是为了成为更好的自己');
  String get appIntroduction => _t(
        'appIntroduction',
        fallback:
            'InkPaper 是一款本地优先的跨平台笔记应用，支持 Android 与 Windows 桌面端。笔记、标签和附件都保存在你自己的设备上，不需要账号，也不会自己联网；需要备份或换设备时，可以导出加密 ZIP 或同步到 WebDAV。',
      );
  String get appTechDescription => _t(
        'appTechDescription',
        fallback: '这些是当前版本已经开放的主要能力。全部数据都在本机数据库里，备份与恢复通过本地 ZIP 或 WebDAV 完成。',
      );
  String get technicalDetails => _t(
        'technicalDetails',
        fallback:
            '应用提供实时 Markdown 编辑、图片与附件、层级标签、全文搜索、提醒、随机回顾、WebDAV 同步、导入导出和可选 AI 功能。',
      );
  String get securityCommitment => _t(
        'securityCommitment',
        fallback:
            '笔记、标签和附件都保存在当前设备上，卸载或清除数据会一并删除；WebDAV 备份与 AI 相关配置由你主动设置，只有你自己打开的联网功能才会发请求。',
      );
  String get coreFeaturesTitle => _t('coreFeaturesTitle', fallback: '核心功能');
  String get contactMessage =>
      _t('contactMessage', fallback: '我们非常重视用户的反馈和建议。');
  String get officialWebsite => _t('officialWebsite', fallback: '官方网站');

  // ===== 功能标签 =====
  String get intelligentTagSystem =>
      _t('intelligentTagSystem', fallback: '层级标签');
  String get randomReviewFeature => _t('randomReviewFeature', fallback: '随机回顾');
  String get realtimeSync => _t('realtimeSync', fallback: '本地优先');
  String get localEncryption => _t('localEncryption', fallback: '本地加密');
  String get multiTheme => _t('multiTheme', fallback: '多主题切换');
  String get offlineUse => _t('offlineUse', fallback: '离线使用');
  String get dataExport => _t('dataExport', fallback: '数据导出');
  String get imageManagement => _t('imageManagement', fallback: '图片管理');
  String get privateDeployment => _t('privateDeployment', fallback: '私有化部署');

  // ===== P3 清理批次：补全直写中文的 UI 文案 =====
  String get addTag => _t('addTag', fallback: '添加标签');
  String get tagNameHint => _t('tagNameHint', fallback: '输入标签名称...');
  String get expandOptions => _t('expandOptions', fallback: '展开选项');
  String get notionTokenHint =>
      _t('notionTokenHint', fallback: '输入 Notion Integration Token');
  String get zoomIn => _t('zoomIn', fallback: '放大');
  String get zoomOut => _t('zoomOut', fallback: '缩小');
  String get reviewWidgetRefreshTitle =>
      _t('reviewWidgetRefreshTitle', fallback: '随机回顾刷新');
  String get reviewWidgetRefreshSubtitle =>
      _t('reviewWidgetRefreshSubtitle', fallback: '控制随机回顾小组件多久换一条内容');
  String get reviewWidgetRangeTitle =>
      _t('reviewWidgetRangeTitle', fallback: '随机回顾范围');
  String get reviewWidgetRangeSubtitle =>
      _t('reviewWidgetRangeSubtitle', fallback: '控制小组件优先从多久以前的笔记里抽取');
  String get more => _t('more', fallback: '更多');
  String get refreshBatch => _t('refreshBatch', fallback: '换一批');
  String get openSourceRepo => _t('openSourceRepo', fallback: '开源仓库');
  String get connectServer => _t('connectServer', fallback: '接入服务器');
  String get enterBackupPassword =>
      _t('enterBackupPassword', fallback: '输入备份密码');
  String get backupPassword => _t('backupPassword', fallback: '备份密码');
  String get importFromLocalFile =>
      _t('importFromLocalFile', fallback: '从本地文件导入');
  String get selectBackupFile => _t('selectBackupFile', fallback: '选择设备上的备份文件');
  String get syncFromCloud => _t('syncFromCloud', fallback: '从云端同步');
  String get syncWithCloudData => _t('syncWithCloudData', fallback: '与云端数据同步');

  // ===== 服务器信息页面 =====
  String get initializingServerConnection =>
      _t('initializingServerConnection', fallback: '初始化服务器连接页面...');
  String get loggedInStatusDetected =>
      _t('loggedInStatusDetected', fallback: '检测到已登录状态');
  String get currentServer => _t('currentServer', fallback: '当前服务器');
  String get usingProtocol => _t('usingProtocol', fallback: '使用协议');
  String get parseServerUrlFailed =>
      _t('parseServerUrlFailed', fallback: '解析服务器 URL 失败');

  // ===== 登录页面 =====
  String get loginFailedCheckCredentials =>
      _t('loginFailedCheckCredentials', fallback: '登录失败，请检查账号密码和服务器地址');
  String get loginSuccessful => _t('loginSuccessful', fallback: '登录成功！');
  String get welcomeBackPreparingSpace =>
      _t('welcomeBackPreparingSpace', fallback: '欢迎回来！正在为您准备个人笔记空间...');
  String get intelligentNoteManagement =>
      _t('intelligentNoteManagement', fallback: '记录是为了成为更好的自己');
  String get welcomeBack => _t('welcomeBack', fallback: '欢迎回来');
  String get continueCreativeJourney =>
      _t('continueCreativeJourney', fallback: '继续您的创作之旅');
  String get createAccount => _t('createAccount', fallback: '创建账户');
  String get startYourCreativeJourney =>
      _t('startYourCreativeJourney', fallback: '开启您的创作之旅');
  String get pleaseEnterUsername =>
      _t('pleaseEnterUsername', fallback: '请输入用户名');
  String get usernameNoSpaces => _t('usernameNoSpaces', fallback: '用户名不能包含空格');
  String get pleaseEnterPassword =>
      _t('pleaseEnterPassword', fallback: '请输入密码');
  String get passwordMinLength =>
      _t('passwordMinLength', fallback: '密码至少需要6个字符');
  String get server => _t('server', fallback: '服务器');
  String get change => _t('change', fallback: '更改');
  String get customize => _t('customize', fallback: '自定义');
  String get custom => _t('custom', fallback: '自定义');
  String get saveAccountLocally =>
      _t('saveAccountLocally', fallback: '保存账号和密码到本地');
  String get versionCompatibility =>
      _t('versionCompatibility', fallback: '版本兼容性说明');
  String get answerYourQuestions =>
      _t('answerYourQuestions', fallback: '为您解答使用中的疑问');
  String get whatIsServer => _t('whatIsServer', fallback: '什么是服务器？');
  String get whatIsServerAnswer => _t(
        'whatIsServerAnswer',
        fallback: '服务器用于存储和同步您的笔记数据。请填写你自己部署的 Memos 服务器地址。',
      );
  String get howToSyncData => _t('howToSyncData', fallback: '如何同步数据？');
  String get howToSyncDataAnswer => _t(
        'howToSyncDataAnswer',
        fallback: '登录后，您的笔记将自动同步到服务器。支持多端同步，在任何设备登录都能查看您的笔记。',
      );

  // ===== 注册页面 =====
  String get registrationSuccessful =>
      _t('registrationSuccessful', fallback: '注册成功！正在为您登录...');
  String get registrationFailed =>
      _t('registrationFailed', fallback: '注册失败，请检查信息后重试');
  String get joinInkPaper => _t('joinInkPaper', fallback: '加入 InkPaper');
  String get startIntelligentNoteJourney =>
      _t('startIntelligentNoteJourney', fallback: '创建你的笔记空间');
  String get startCreativeJourney =>
      _t('startCreativeJourney', fallback: '开启您的\n创作之旅');
  String get recordEachMoment =>
      _t('recordEachMoment', fallback: '加入 InkPaper，记录每一个值得珍藏的时刻');
  String get usernameMinLength3 =>
      _t('usernameMinLength3', fallback: '用户名至少需要3个字符');
  String get usernameInvalidChars =>
      _t('usernameInvalidChars', fallback: '用户名只能包含字母、数字、下划线和中文');
  String get passwordHint => _t('passwordHint', fallback: '至少8位，包含字母或数字');
  String get pleaseConfirmPassword =>
      _t('pleaseConfirmPassword', fallback: '请再次输入密码');
  String get passwordMismatch => _t('passwordMismatch', fallback: '两次输入的密码不一致');
  String get autoLoginAfterRegistration =>
      _t('autoLoginAfterRegistration', fallback: '注册后自动登录');
  String get betterExperience =>
      _t('betterExperience', fallback: '为您提供更便捷的使用体验');
  String get startCreating => _t('startCreating', fallback: '开始创作');
  String get alreadyHaveAccount =>
      _t('alreadyHaveAccount', fallback: '已有账号？立即登录');
  String get howToRegister => _t('howToRegister', fallback: '如何注册账号？');
  String get howToRegisterAnswer => _t(
        'howToRegisterAnswer',
        fallback: '填写用户名和密码（至少8位），勾选同意协议后点击"开始创作"即可注册。注册成功后将自动登录。',
      );
  String get whatFeaturesSupported =>
      _t('whatFeaturesSupported', fallback: '笔记支持哪些功能？');
  String get whatFeaturesAnswer => _t(
        'whatFeaturesAnswer',
        fallback: '支持富文本式编辑、Markdown 渲染、图片、标签、提醒、搜索、随机回顾和可选 AI 功能。',
      );
  String get isDataSafe => _t('isDataSafe', fallback: '数据安全吗？');
  String get isDataSafeAnswer => _t(
        'isDataSafeAnswer',
        fallback: '我们使用加密传输保护您的数据安全。本地数据也经过安全存储。建议定期备份重要笔记。',
      );
  String get whatIfForgotPassword =>
      _t('whatIfForgotPassword', fallback: '忘记密码怎么办？');
  String get whatIfForgotPasswordAnswer => _t(
        'whatIfForgotPasswordAnswer',
        fallback: '请联系你的服务器管理员重置密码。',
      );
  String get anyOtherQuestions => _t('anyOtherQuestions', fallback: '还有其他问题？');
  String get viewHelpCenter => _t('viewHelpCenter', fallback: '查看帮助中心');

  // ===== Home页面 =====
  String get createNoteFailed => _t('createNoteFailed', fallback: '创建笔记失败');
  // syncSuccess已在前面定义(line 81)
  String get refreshSuccess => _t('refreshSuccess', fallback: '刷新成功');
  String get refreshFailed => _t('refreshFailed', fallback: '刷新失败');
  // sortBy已在前面定义(line 186)
  String get newestFirst => _t('newestFirst', fallback: '创建时间：从新到旧');
  String get oldestFirst => _t('oldestFirst', fallback: '创建时间：从旧到新');
  String get updatedTime => _t('updatedTime', fallback: '编辑时间：从新到旧');
  String get oldestEdited => _t('oldestEdited', fallback: '编辑时间：从旧到新');
  String get createFailed => _t('createFailed', fallback: '创建失败');
  String get addedFromShare => _t('addedFromShare', fallback: '已添加来自分享的笔记');
  // updateFailed已在前面定义(line 80)
  // noteDeleted已在前面定义(line 277)
  // deleteFailed已在前面定义(line 278)
  // searchNotes已在前面定义(line 183)
  // loading已在前面定义(line 211)
  String loadedAllNotes(int count) {
    final template = _t('loadedAllNotes', fallback: '已加载全部 {count} 条笔记');
    return template.replaceAll('{count}', count.toString());
  }

  // ===== 笔记详情页面 =====
  String get unableToOpenLink => _t('unableToOpenLink', fallback: '无法打开链接');
  // linkError已在前面定义(line 274)
  // close已在前面定义(line 163)
  String get noteUpdated => _t('noteUpdated', fallback: '笔记已更新');
  // share已在前面定义(line 551)
  // edit已在前面定义(line 56)
  // pinNote已在前面定义(line 177)
  // unpinNote已在前面定义(line 178)
  // deleteNote已在前面定义(line 176)
  // copyContent已在前面定义(line 472)
  String get setReminder => _t('setReminder', fallback: '设置提醒');

  // ===== 账户信息页面 =====
  // unknown已在前面定义(line 280)
  // notLoggedInOrAPINotInitialized已在前面定义(line 378)
  String get currentUserInfoEmpty =>
      _t('currentUserInfoEmpty', fallback: '当前用户信息为空');
  String get userInfoSyncSuccess =>
      _t('userInfoSyncSuccess', fallback: '用户信息同步成功');
  String allAPIVersionsUpdateFailed(String v1Error, String v2Error) {
    final template = _t(
      'allAPIVersionsUpdateFailed',
      fallback: '所有API版本更新失败: v1({v1}), v2({v2})',
    );
    return template.replaceAll('{v1}', v1Error).replaceAll('{v2}', v2Error);
  }

  String allPasswordUpdateFailed(String v1Error, String v2Error) {
    final template = _t(
      'allPasswordUpdateFailed',
      fallback: '所有API版本密码更新失败: v1({v1}), v2({v2})',
    );
    return template.replaceAll('{v1}', v1Error).replaceAll('{v2}', v2Error);
  }

  // ===== 实验室页面 =====

  // AI 智能助手

  String get testing => _t('testing', fallback: '测试中');

  String get iKnow => _t('iKnow', fallback: '我知道了');

  // ===== AI设置页面 =====

  // ===== 设置页面 =====
  String get waitPatiently => _t('waitPatiently', fallback: '记录是为了');
  String get poiseToResound => _t('poiseToResound', fallback: '成为更好的自己');

  // ===== NoteEditor Widget =====
  String get saveFailed => _t('saveFailed', fallback: '保存失败');
  String get loadFailed => _t('loadFailed', fallback: '加载失败');
  String get noteUnavailable => _t('noteUnavailable');
  String get referenceTitle => _t('referenceTitle');
  String get retry => _t('retry');
  String homeTagFilterInherited(String tag) =>
      _t('homeTagFilterInherited').replaceAll('{tag}', tag);
  String get selectImageFailed => _t('selectImageFailed', fallback: '选择图片失败');
  String get noteNotFound => _t('noteNotFound', fallback: '找不到要引用的笔记');
  String get referenceFailed => _t('referenceFailed', fallback: '引用失败');

  // ===== NoteCard Widget =====
  String get cannotDisplayImage => _t('cannotDisplayImage', fallback: '无法显示图片');
  String get referenceDetails => _t('referenceDetails', fallback: '引用详情');

  // ===== Widget通用文本 =====
  String get later => _t('later', fallback: '稍后');

  // ===== 权限引导对话框 =====
  String get permissionsReady => _t('permissionsReady', fallback: '✅ 权限已就绪');
  String get permissionsRequired => _t('permissionsRequired', fallback: '需要权限');
  String get allPermissionsGrantedMessage =>
      _t('allPermissionsGrantedMessage', fallback: '所有权限已开启，可以正常使用提醒功能');
  String get pleaseEnablePermissionsMessage =>
      _t('pleaseEnablePermissionsMessage', fallback: '为了准时收到笔记提醒，请开启以下权限');
  String get notificationPermission =>
      _t('notificationPermission', fallback: '通知权限');
  String get allowAppNotifications =>
      _t('allowAppNotifications', fallback: '允许应用显示通知');
  String get exactAlarm => _t('exactAlarm', fallback: '精确闹钟');
  String get allowExactAlarmDescription =>
      _t('allowExactAlarmDescription', fallback: '允许在特定时间触发提醒');
  String get backgroundRunning => _t('backgroundRunning', fallback: '后台运行');
  String get allowBackgroundDescription =>
      _t('allowBackgroundDescription', fallback: '允许应用在后台保持活跃');
  String get openSettingsInstructions => _t(
        'openSettingsInstructions',
        fallback: '点击下方"打开设置"按钮，在应用设置中开启权限后，点击"重新检查"',
      );
  String get openSettings => _t('openSettings', fallback: '打开设置');
  String get recheck => _t('recheck', fallback: '重新检查');
  String get postponeSettings => _t('postponeSettings', fallback: '稍后设置');

  // ===== NoteCard侧滑按钮 =====

  // ===== 分享功能 =====
  String get shareImage => _t('shareImage', fallback: '分享图片');
  String get sharePermissionConfirmation =>
      _t('sharePermissionConfirmation', fallback: '分享权限确认');
  String get sharePermissionMessage => _t(
        'sharePermissionMessage',
        fallback: '要分享此笔记，需要将其设置为公开状态。\n任何拥有链接的人都可以查看该笔记的内容。',
      );
  String get confirmAndShare => _t('confirmAndShare', fallback: '确定并分享');
  String get savingImage => _t('savingImage', fallback: '正在保存图片...');
  String get changeTime => _t('changeTime', fallback: '修改时间');
  String get selectDate => _t('selectDate', fallback: '选择日期');
  String get selectTime => _t('selectTime', fallback: '选择时间');
  String get timeUpdated => _t('timeUpdated', fallback: '时间已更新');
  String get viewOriginalImage => _t('viewOriginalImage', fallback: '查看原图');
  String get saveImage => _t('saveImage', fallback: '保存图片');
  String get loadingHDImage => _t('loadingHDImage', fallback: '正在加载高清原图...');
  String get imageLoadError => _t('imageLoadError', fallback: '无法加载图片');

  String get liveUnavailable => _t('liveUnavailable', fallback: '无法播放');
  String get timeUpdateFailed => _t('timeUpdateFailed', fallback: '时间更新失败');
  String get detailedInfo => _t('detailedInfo', fallback: '详细信息');
  String get referenceCreated => _t('referenceCreated', fallback: '引用关系已创建');
  String get linkCopied => _t('linkCopied', fallback: '链接已复制到剪贴板');
  // Note: cancel and share are already defined above
  String get generatingShareLink =>
      _t('generatingShareLink', fallback: '正在生成分享链接...');
  String get reviewCopiedShort => _t('reviewCopiedShort', fallback: '✨ 点评已复制');
  String get aiReadingNote => _t('aiReadingNote', fallback: 'AI正在阅读笔记...');
  String startInsightWithCount(int count) =>
      _t('startInsightWithCount', fallback: '开始洞察 ({count} 条笔记)')
          .replaceAll('{count}', count.toString());
  // copyReview已在前面定义(line 796)
  // Note: close is already defined above
  // loadFailed已在前面定义(line 886)

  // ===== 导入导出页面补充 =====
  String get importDescription => _t('importDescription', fallback: '导入说明');
  String get supportedFormatsDescription =>
      _t('supportedFormatsDescription', fallback: '支持导入以下格式的备份文件：');
  String get markdownBatchImport =>
      _t('markdownBatchImport', fallback: '支持批量导入Markdown文件');
  String get txtImportDescription =>
      _t('txtImportDescription', fallback: '纯文本文件将作为单独笔记导入');
  String get jsonBackupDescription =>
      _t('jsonBackupDescription', fallback: '标准备份格式，笔记 ID 与时间一并保留');
  String get zipBackupDescription =>
      _t('zipBackupDescription', fallback: '四种格式的导出都是 ZIP 包，正文和图片在一起');
  String get importWarning =>
      _t('importWarning', fallback: '导入操作可能会影响现有数据，建议先备份当前数据');
  String get importOptions => _t('importOptions', fallback: '导入选项');
  String get overwriteExistingNotes =>
      _t('overwriteExistingNotes', fallback: '覆盖现有笔记');
  String get overwriteDescription =>
      _t('overwriteDescription', fallback: '如果导入的笔记与现有笔记ID相同，则覆盖现有笔记');
  String get importAsNewNotes => _t('importAsNewNotes', fallback: '作为新笔记导入');
  String get importAsNewDescription =>
      _t('importAsNewDescription', fallback: '所有导入的笔记将作为新笔记添加，不会影响现有笔记');
  String get refreshImportHistory =>
      _t('refreshImportHistory', fallback: '刷新导入历史');
  String get noImportHistory => _t('noImportHistory', fallback: '暂无导入历史记录');
  String get setPassword => _t('setPassword', fallback: '设置密码');
  String get rememberPasswordWarning =>
      _t('rememberPasswordWarning', fallback: '请记住您的密码，如果忘记将无法恢复备份数据');

  // ===== 数据清理页面补充 =====
  String get cleanCacheConfirm =>
      _t('cleanCacheConfirm', fallback: '此操作将清除应用缓存，可能会影响短期使用体验。是否继续？');
  String get cacheCleanedSuccess =>
      _t('cacheCleanedSuccess', fallback: '缓存已清理');
  String get cleanCacheFailed => _t('cleanCacheFailed', fallback: '清理缓存失败');
  String get imagesCleanedSuccess =>
      _t('imagesCleanedSuccess', fallback: '图片已清理');
  String get cleanImagesFailed => _t('cleanImagesFailed', fallback: '清理图片失败');
  String get confirmReset => _t('confirmReset', fallback: '确认重置');
  String get resetSettingsConfirm =>
      _t('resetSettingsConfirm', fallback: '此操作将重置所有应用设置到默认状态，但不会删除笔记数据。是否继续？');
  String get settingsResetSuccess =>
      _t('settingsResetSuccess', fallback: '应用设置已重置');
  String get resetSettingsFailed =>
      _t('resetSettingsFailed', fallback: '重置设置失败');
  String get historyCleanedSuccess =>
      _t('historyCleanedSuccess', fallback: '导入导出历史已清理');
  String get cleanHistoryFailed => _t('cleanHistoryFailed', fallback: '清理历史失败');
  String get advancedOperations => _t('advancedOperations', fallback: '高级操作');
  String get cleanUnusedImages => _t('cleanUnusedImages', fallback: '清理未使用图片');
  String get cleanImportExportHistory =>
      _t('cleanImportExportHistory', fallback: '清理导入导出历史');
  String get resetAppSettings => _t('resetAppSettings', fallback: '重置应用设置');
  String get deleteAllNotes => _t('deleteAllNotes', fallback: '清理所有笔记');

  // ===== 版本更新 =====
  String latestVersion(String version) =>
      _t('latestVersion', fallback: '最新版本：{version}')
          .replaceAll('{version}', version);
  // updateNow已在line 519定义

  // ===== 分享相关 =====
  String get sharedText => _t('sharedText', fallback: '收到分享的文本');
  String sharedImagesCount(int count) {
    final template = _t('sharedImagesCount', fallback: '来自分享的图片 ({count}张)');
    return template.replaceAll('{count}', count.toString());
  }

  // ===== 排序和筛选 =====
  String get tagCount => _t('tagCount', fallback: '标签数');

  // ===== 登录状态 =====
  String get online => _t('online', fallback: '在线');
  String get offline => _t('offline', fallback: '离线');
  String get clearLocalData => _t('clearLocalData', fallback: '清空本地数据');
  String get keepLocalData => _t('keepLocalData', fallback: '保留本地数据');

  // ===== 功能菜单 =====

  // ===== AI洞察相关 =====
  String get keywords => _t('keywords', fallback: '关键词');
  // includeTags已在line 233定义

  // ===== 权限和设置提示 =====
  String get permissionRequired => _t('permissionRequired', fallback: '需要通知权限');
  String get view => _t('view', fallback: '查看');

  // ===== 通知相关 =====

  // ===== 时间相关 =====
  String get last7Days => _t('last7Days', fallback: '近7天');
  String get last30Days => _t('last30Days', fallback: '近30天');

  // ===== 笔记详情页 =====
  String get noteDetail => _t('noteDetail', fallback: '笔记详情');
  String get linkNote => _t('linkNote', fallback: '链接');
  // referenceDetails已在line 900定义
  // viewReferenceRelations已在line 901定义
  // detailedInfo已在line 957定义
  String get reminderSet => _t('reminderSet', fallback: '提醒已设置');
  // setNoteReminderTime已在line 954定义
  // shareSettings已在line 955定义
  // createdTime已在line 369定义
  // characterCount已在line 470定义
  String get characters => _t('characters', fallback: '字符');
  // tagCount已在line 1044定义
  String get noteCreatedSuccess => _t('noteCreatedSuccess', fallback: '笔记已创建');
  // shareNote已在line 874定义
  // shareLink已在line 875定义
  // generateShareLink已在line 876定义
  // shareImage已在line 877定义
  // generateImageShare已在line 935定义

  // ===== AI提示词 =====

  // ===== 笔记编辑器 =====
  String get image => _t('image', fallback: '图片');
  String get addNoteReference => _t('addNoteReference', fallback: '添加笔记引用');
  String get selectNoteToReference =>
      _t('selectNoteToReference', fallback: '选择要引用的笔记，建立笔记间的关联关系');
  String get noNotesToReference =>
      _t('noNotesToReference', fallback: '暂无笔记可引用');
  String get noMatchingNotes => _t('noMatchingNotes', fallback: '没有找到相关笔记');
  String get tryOtherKeywords => _t('tryOtherKeywords', fallback: '试试其他关键词');

  // ===== NoteCard相关 =====
  String get expand => _t('expand', fallback: '展开');
  String get collapse => _t('collapse', fallback: '收起');
  // pleaseEnableNotificationFirst已在line 904定义
  // setReminderFailed已在line 905定义
  // needNotificationPermission已在line 906定义
  // batteryOptimization已在line 908定义
  // appSettings已在line 959定义

  // ===== Preferences相关 =====
  // unknown已在line 768定义
  // syncInterval已在line 101定义
  String get rememberPasswordEnabled =>
      _t('rememberPasswordEnabled', fallback: '已同时开启记住密码功能');

  // ===== AccountInfo相关 =====
  // userInfoEmpty已在line 829定义
  String get avatarUpdated => _t('avatarUpdated', fallback: '头像已更新');
  // modifyNickname已在line 374定义
  String get pleaseEnterNewNickname =>
      _t('pleaseEnterNewNickname', fallback: '请输入新的昵称');
  String get nicknameUpdateSuccess =>
      _t('nicknameUpdateSuccess', fallback: '昵称更新成功');
  String get nicknameUpdateFailed =>
      _t('nicknameUpdateFailed', fallback: '昵称更新失败');
  // bio已在line 63定义
  // modifyEmail已在line 375定义
  String get pleaseEnterNewEmail =>
      _t('pleaseEnterNewEmail', fallback: '请输入新的邮箱地址');
  String get currentPasswordLabel =>
      _t('currentPasswordLabel', fallback: '当前密码');
  String get enterCurrentPassword =>
      _t('enterCurrentPassword', fallback: '请输入当前密码');
  String get enterNewPassword => _t('enterNewPassword', fallback: '请输入新密码');
  String get enterNewPasswordWithMin =>
      _t('enterNewPasswordWithMin', fallback: '请输入新密码（至少3位）');
  String get confirmNewPassword => _t('confirmNewPassword', fallback: '确认新密码');
  String get enterNewPasswordAgain =>
      _t('enterNewPasswordAgain', fallback: '请再次输入新密码');
  String get newPasswordTooShort =>
      _t('newPasswordTooShort', fallback: '新密码至少需要3位');
  String get newPasswordMismatch =>
      _t('newPasswordMismatch', fallback: '两次输入的新密码不一致');
  String get newPasswordSameAsCurrent =>
      _t('newPasswordSameAsCurrent', fallback: '新密码不能与当前密码相同');
  String get passwordUpdateSuccessRelogin =>
      _t('passwordUpdateSuccessRelogin', fallback: '密码修改成功，请重新登录');
  String get passwordUpdateFailedCheckCurrent =>
      _t('passwordUpdateFailedCheckCurrent', fallback: '密码修改失败，请检查当前密码是否正确');
  String get passwordUpdateFailed =>
      _t('passwordUpdateFailed', fallback: '密码修改失败');

  // ===== 路由错误页 =====
  String get routeErrorTitle => _t('routeErrorTitle', fallback: '错误');
  String get invalidTagName => _t('invalidTagName', fallback: '标签名称无效');
  String get pageLoadFailed => _t('pageLoadFailed', fallback: '页面加载失败');
  String get pageNotFound => _t('pageNotFound', fallback: '页面未找到');
  String get pageLost => _t('pageLost', fallback: '哎呀，页面走丢了!');
  String requestPath(String path) {
    final template = _t('requestPath', fallback: '请求路径: {path}');
    return template.replaceAll('{path}', path);
  }

  // ===== 图片保存 =====
  String get saveImageToGallery =>
      _t('saveImageToGallery', fallback: '保存图片到相册');
  String get storagePermissionRequiredForImage =>
      _t('storagePermissionRequiredForImage', fallback: '需要存储权限才能保存图片');
  String get imageSavedToGallery =>
      _t('imageSavedToGallery', fallback: '图片已保存到相册');
  String get saveImageFailed => _t('saveImageFailed', fallback: '保存图片失败');
  String get downloadImageFailed =>
      _t('downloadImageFailed', fallback: '下载图片失败');
  String get imageDataEmpty => _t('imageDataEmpty', fallback: '图片数据为空');
  String get imagePathInvalid => _t('imagePathInvalid', fallback: '图片路径已失效');
  String get imageNotFound => _t('imageNotFound', fallback: '图片不存在');
  String referenceNoteMissing(String noteId) {
    final template =
        _t('referenceNoteMissing', fallback: '引用的笔记不存在或已被删除 (ID: {id})');
    return template.replaceAll('{id}', noteId);
  }

  // ===== 编辑器 =====
  String get addLink => _t('addLink', fallback: '添加链接');
  String get displayText => _t('displayText', fallback: '显示文字');
  String get linkAddress => _t('linkAddress', fallback: '链接地址');

  // ===== SnackBarUtils相关 =====
  String get connectionTimeout =>
      _t('connectionTimeout', fallback: '连接超时，请检查网络或稍后重试');

  // ===== DatabaseService相关 =====

  // ===== 引用关系相关 =====
  String get referenceRelations => _t('referenceRelations', fallback: '引用关系');
  // referenceCreated已在line 962定义
  // referenceFailed已在line 893定义
  // createReferenceFailed已在line 892定义
  String get references => _t('references', fallback: '引用关系');

  // ===== 侧滑操作 =====
  String get reminder => _t('reminder', fallback: '提醒');

  // ===== 关于我们 =====
  String get emailAddress => _t('emailAddress', fallback: '电子邮件');
  String get wechat => _t('wechat', fallback: '微信');

  // ===== 导入导出 =====
  String get selectImportMethod => _t('selectImportMethod', fallback: '选择导入方式');

  // ===== 笔记详情页-提醒相关(新增不重复的) =====
  // reminderSet已在line 1099定义
  // setReminder已在line 811定义
  // setNoteReminderTime已在line 954定义
  String get currentReminderTime =>
      _t('currentReminderTime', fallback: '当前提醒时间');
  // modifyReminderTime已在line 960定义
  // cancelReminder已在line 961定义
  // reminderCancelled已在line 1130定义
  String get enableNotificationFirst =>
      _t('enableNotificationFirst', fallback: '请先开启通知权限才能设置提醒');
  String get reminderTimeMustBeFuture =>
      _t('reminderTimeMustBeFuture', fallback: '提醒时间必须在未来');
  // setReminderFailed已在line 905定义

  // ===== 笔记详情页-详细信息 =====

  // ===== 笔记详情页-分享相关 =====
  // linkCopied已在line 963定义
  // copyLink已在line 964定义
  String get generateShareLinkFailed =>
      _t('generateShareLinkFailed', fallback: '生成分享链接失败，请稍后再试');
  String get serverUrlEmpty => _t('serverUrlEmpty', fallback: '服务器地址为空');

  // ===== 数据清理页面 =====
  String get resetSettingsDescription =>
      _t('resetSettingsDescription', fallback: '将所有应用设置恢复到默认状态，不会删除笔记数据');

  // ===== AI设置页面 =====

  // ===== 首页其他 =====

  // ===== 热力图统计 =====
  String get totalWords => _t('totalWords', fallback: '总字数');
  String get totalNotes => _t('totalNotes', fallback: '笔记数');
  String get totalDays => _t('totalDays', fallback: '记录天数');
  String get todayWords => _t('todayWords', fallback: '今日字数');
  String get todayNewNotes => _t('todayNewNotes', fallback: '新增笔记');
  String get todayNewTags => _t('todayNewTags', fallback: '新增标签');

  // ===== AI 功能 =====
  String get aiSummary =>
      locale.languageCode == 'zh' ? '智能摘要' : 'Smart Summary';
  String get aiContinueWritingProcessing =>
      locale.languageCode == 'zh' ? '✨ AI 正在续写中...' : '✨ AI is continuing...';
  String get aiContinueWritingSuccess =>
      locale.languageCode == 'zh' ? '✅ AI 续写完成！' : '✅ AI continue completed!';
  String get aiTagsProcessing => locale.languageCode == 'zh'
      ? '🏷️ AI 正在生成标签...'
      : '🏷️ AI is generating tags...';
  String aiTagsSuccess(int count) {
    final template = locale.languageCode == 'zh'
        ? '✅ 生成了 {count} 个标签！'
        : '✅ Generated {count} tags!';
    return template.replaceAll('{count}', count.toString());
  }

  String get aiRelatedNotesEmpty =>
      locale.languageCode == 'zh' ? '暂无相关笔记' : 'No related notes found';
  String get aiConfigRequired => locale.languageCode == 'zh'
      ? '请先在设置中配置 AI'
      : 'Please configure AI in settings first';
  String get aiApiConfigRequired => locale.languageCode == 'zh'
      ? '请先在 AI 设置中配置 API'
      : 'Please configure AI API in settings first';
  String get aiContentRequired => locale.languageCode == 'zh'
      ? '请先输入一些内容'
      : 'Please enter some content first';
  String get aiGenerateSummaryFailed => locale.languageCode == 'zh'
      ? '生成摘要失败，请稍后重试'
      : 'Failed to generate summary, please try again later';

  // 实验室功能

  // WebDAV 同步（部分key已存在，只添加新的）
  String get webdavSync =>
      locale.languageCode == 'zh' ? 'WebDAV 同步' : 'WebDAV Sync';
  String get enableWebdavSync =>
      locale.languageCode == 'zh' ? '启用 WebDAV 同步' : 'Enable WebDAV Sync';
  String get syncFolder =>
      locale.languageCode == 'zh' ? '同步文件夹' : 'Sync Folder';
  String get testNow => locale.languageCode == 'zh' ? '立即测试' : 'Test Now';
  String get backupNow => locale.languageCode == 'zh' ? '立即备份' : 'Backup Now';
  String get restoreFromWebdav =>
      locale.languageCode == 'zh' ? '从 WebDAV 恢复' : 'Restore from WebDAV';
  String get timedBackupSettings =>
      locale.languageCode == 'zh' ? '定时同步' : 'Scheduled Sync';
  String get backupImageAttachments => locale.languageCode == 'zh'
      ? '备份图片与视频附件'
      : 'Back Up Image and Video Attachments';
  String get backupImageAttachmentsDesc => locale.languageCode == 'zh'
      ? '开启后会把笔记里的图片和视频一起备份到 WebDAV；视频走增量，已备份过的不会重传'
      : 'Back up images and videos in notes to WebDAV. Videos are incremental — already-backed-up files are not re-uploaded';
  String get backupRecordings =>
      locale.languageCode == 'zh' ? '包含录音' : 'Include Recordings';
  String get backupRecordingsDesc => locale.languageCode == 'zh'
      ? '把笔记里的录音一起备份到 WebDAV（默认关）；开启后录音会上传到云端的 recordings 目录'
      : 'Include note recordings in WebDAV backups (off by default); recordings are uploaded to the recordings folder on the server';
  String webdavRecordingsUploaded(int count) =>
      _t('webdavRecordingsUploaded', fallback: '录音：{count} 个')
          .replaceAll('{count}', count.toString());
  String webdavRecordingsRestored(int count) =>
      _t('webdavRecordingsRestored', fallback: '恢复录音：{count} 个')
          .replaceAll('{count}', count.toString());
  String get enableTimedBackup =>
      locale.languageCode == 'zh' ? '启用自动同步' : 'Enable Auto Sync';
  String get autoBackupToWebdav => locale.languageCode == 'zh'
      ? '按所选时机自动执行双向同步'
      : 'Automatically run two-way sync on the selected schedule';
  String get backupTiming =>
      locale.languageCode == 'zh' ? '备份时机' : 'Backup Timing';
  String get everyStartup =>
      locale.languageCode == 'zh' ? '每次启动' : 'Every Startup';
  String get every15Minutes =>
      locale.languageCode == 'zh' ? '15分钟' : '15 Minutes';
  String get every30Minutes =>
      locale.languageCode == 'zh' ? '30分钟' : '30 Minutes';
  String get every1Hour => locale.languageCode == 'zh' ? '1小时' : '1 Hour';
  String get backingUp =>
      locale.languageCode == 'zh' ? '备份中...' : 'Backing up...';
  String get restoring =>
      locale.languageCode == 'zh' ? '恢复中...' : 'Restoring...';
  String get pleaseEnterServerAddress =>
      locale.languageCode == 'zh' ? '请输入服务器地址' : 'Please enter server address';
  String get pleaseEnterSyncFolderPath => locale.languageCode == 'zh'
      ? '请输入同步文件夹路径'
      : 'Please enter sync folder path';
  String get invalidServerAddress =>
      _t('invalidServerAddress', fallback: '服务器地址格式不正确');
  String get webdavHttpsRequired => _t(
        'webdavHttpsRequired',
        fallback: '请使用 https://。仅 localhost、127.0.0.1 和内网地址允许 http://',
      );
  String get syncPathMustStartWithSlash =>
      _t('syncPathMustStartWithSlash', fallback: '同步路径必须以 / 开头');
  String get connectionTestSuccess =>
      _t('connectionTestSuccess', fallback: '连接测试成功');
  String get connectionTestFailed =>
      _t('connectionTestFailed', fallback: '连接测试失败，请检查配置');
  String get testFailed => _t('testFailed', fallback: '测试失败');
  String get webdavConfigSaved =>
      locale.languageCode == 'zh' ? 'WebDAV 配置已保存' : 'WebDAV config saved';
  String get pleaseEnableWebdavFirst => locale.languageCode == 'zh'
      ? '请先启用 WebDAV 同步'
      : 'Please enable WebDAV sync first';
  String get backupCompleted => _t('backupCompleted', fallback: '备份完成');
  String get restoreCompleted => _t('restoreCompleted', fallback: '恢复完成');
  String get backupFailed => _t('backupFailed', fallback: '备份失败');
  String get restoreFailed => _t('restoreFailed', fallback: '恢复失败');
  String get backupServiceUnavailable =>
      _t('backupServiceUnavailable', fallback: '备份服务未初始化');
  String get restoreServiceUnavailable =>
      _t('restoreServiceUnavailable', fallback: '恢复服务未初始化');
  String webdavResourcesUploaded(int count) =>
      _t('webdavResourcesUploaded', fallback: '资源：{count} 个')
          .replaceAll('{count}', count.toString());
  String webdavVideosUploaded(int count) =>
      _t('webdavVideosUploaded', fallback: '视频：{count} 个')
          .replaceAll('{count}', count.toString());
  String webdavVideosRestored(int count) =>
      _t('webdavVideosRestored', fallback: '视频：{count} 个')
          .replaceAll('{count}', count.toString());
  String webdavVideosDeferred(int count) =>
      _t('webdavVideosDeferred', fallback: '按选择跳过视频：{count} 个')
          .replaceAll('{count}', count.toString());
  String get restoreVideosTitle =>
      locale.languageCode == 'zh' ? '同时恢复视频' : 'Also restore videos';
  String get restoreVideosSubtitle => locale.languageCode == 'zh'
      ? '视频体积较大；关闭后本次只恢复笔记与图片'
      : 'Videos are large; turn off to restore notes and images only';
  String webdavBackupNotesCount(int count) =>
      _t('webdavBackupNotesCount', fallback: '笔记：{count} 条')
          .replaceAll('{count}', count.toString());
  String restoredNotesCount(int count) =>
      _t('restoredNotesCount', fallback: '已恢复：{count} 条笔记')
          .replaceAll('{count}', count.toString());
  String errorsCount(int count) => _t('errorsCount', fallback: '错误：{count}')
      .replaceAll('{count}', count.toString());
  String get confirmRestore =>
      locale.languageCode == 'zh' ? '确认恢复' : 'Confirm Restore';
  String get confirmRestoreMessage => locale.languageCode == 'zh'
      ? '此操作将从 WebDAV 下载云备份并与本地合并：\n\n· 本地独有的笔记会保留\n· 两边都有的笔记取更新时间较新的版本\n· 恢复前会先把本地数据应急备份到 WebDAV\n· 旧快照可能带回之前删除的录音等历史附件\n\n是否继续？'
      : 'This downloads the cloud backup from WebDAV and merges it into local notes:\n\n· Notes that exist only locally are kept\n· Notes on both sides keep the newer version\n· A safety snapshot of local data is uploaded to WebDAV first\n· An old snapshot may also restore recordings and other attachments you already deleted\n\nContinue?';
  String get webdavHelpText => locale.languageCode == 'zh'
      ? '• 推荐使用坚果云等专业 WebDAV 服务\n• 坚果云需要使用"应用专用密码"而不是登录密码\n• 立即测试：测试 WebDAV 服务器连接\n• 立即备份：单向上传，完整备份所有数据到云端\n• 从 WebDAV 恢复：下载云备份并与本地合并，本地独有的笔记保留\n• 定时备份：可选择每次启动或定时自动备份'
      : '• Recommend using professional WebDAV services like Nutstore\n• Nutstore requires using "App-specific password" instead of login password\n• Test Now: Test WebDAV server connection\n• Backup Now: One-way upload, full backup of all data to cloud\n• Restore from WebDAV: Download cloud backup and merge into local notes, local-only notes are kept\n• Timed Backup: Choose to auto backup on every startup or timed intervals';

  // ===== 新增缺失的国际化字符串 =====
  String get undoDelete => _t('undoDelete', fallback: '已撤销删除');
  String get undoFailed => _t('undoFailed', fallback: '撤销失败');
  String get currentStatus => _t('currentStatus', fallback: '当前：{status}');
  String get alreadyPrivate => _t('alreadyPrivate', fallback: '当前已是私有');
  String get alreadyPublic => _t('alreadyPublic', fallback: '当前已是公开');
  String get setToPrivate => _t('setToPrivate', fallback: '已设为私有');
  String get setToPublic => _t('setToPublic', fallback: '已设为公开');
  String get setFailed => _t('setFailed', fallback: '设置失败');
  String get fullText => _t('fullText', fallback: '全文');
  String get editorPlaceholder =>
      _t('editorPlaceholder', fallback: '现在的想法是...');
  String get voiceListening => _t('voiceListening', fallback: '正在聆听...');
  String get voiceRecognizing => _t('voiceRecognizing', fallback: '识别中');
  String get clickToStop => _t('clickToStop', fallback: '点击停止');
  String get microphonePermissionRequired =>
      _t('microphonePermissionRequired', fallback: '需要麦克风权限才能使用语音识别');
  String get referenceCreationFailed =>
      _t('referenceCreationFailed', fallback: '创建引用关系失败');
  String get searchNoteContent =>
      _t('searchNoteContent', fallback: '搜索笔记内容...');
  String get createNotesFirstToReference =>
      _t('createNotesFirstToReference', fallback: '先创建一些笔记再来建立引用关系');
  String get foundNotesCount =>
      _t('foundNotesCount', fallback: '找到 {count} 个笔记');
  String get logoutDataPrompt =>
      _t('logoutDataPrompt', fallback: '退出登录前，请选择如何处理本地数据：');
  String get functionMenu => _t('functionMenu', fallback: '功能菜单');
  String get loadedAll => _t('loadedAll', fallback: '已加载全部 {count} 条笔记');
  String get copySuccess => _t('copySuccess', fallback: '已复制');

  // 更新对话框相关
  String get downloading => _t('downloading', fallback: '正在下载...');

  // 标签相关
  String get statistics => _t('statistics', fallback: '统计图表');
  String get rename => _t('rename', fallback: '重命名');
  String get noteCount => _t('noteCount', fallback: '笔记数');

  // 导入导出相关
  String get localBackupRestore =>
      _t('localBackupRestore', fallback: '本地备份与恢复');
  String get localBackupDescription =>
      _t('localBackupDescription', fallback: '将笔记数据导出为本地文件，支持从备份文件恢复数据');
  String get flomoImport => _t('flomoImport', fallback: 'Flomo 笔记导入');
  String get flomoImportDescription =>
      _t('flomoImportDescription', fallback: '支持从 Flomo 导出的 HTML 文件批量导入笔记内容');
  String get backupTip =>
      _t('backupTip', fallback: '💡 数据安全提示：建议定期备份笔记数据。导入前请确认文件格式正确，避免数据丢失。');

  // 从 Obsidian 导入相关
  String get obsidianImport => _t('obsidianImport', fallback: '从 Obsidian 导入');
  String get obsidianImportDescription => _t(
        'obsidianImportDescription',
        fallback: '读取 Obsidian vault 里的 Markdown 和图片，导入为本地笔记',
      );
  String get obsidianImportTitle =>
      _t('obsidianImportTitle', fallback: '从 Obsidian 导入');
  String get obsidianImportIntro => _t(
        'obsidianImportIntro',
        fallback: '导入是只读的：只读取授权文件夹里的 Markdown 和图片，'
            '不会修改或删除 vault 里的任何内容。配置、Git 与回收站目录会被跳过。',
      );
  String get obsidianServiceUnavailable =>
      _t('obsidianServiceUnavailable', fallback: '导入服务尚未接入');
  String get obsidianServiceUnavailableHint => _t(
        'obsidianServiceUnavailableHint',
        fallback: '当前版本只能查看界面，不会真的写入笔记。',
      );
  String get obsidianNoVault =>
      _t('obsidianNoVault', fallback: '尚未选择 Obsidian 文件夹');
  String get obsidianVaultSelected =>
      _t('obsidianVaultSelected', fallback: '已选择文件夹');
  String get obsidianChooseVault =>
      _t('obsidianChooseVault', fallback: '选择文件夹');
  String get obsidianChangeVault => _t('obsidianChangeVault', fallback: '重新授权');
  String obsidianVaultCounts(int notes, int images, int skipped) => _t(
        'obsidianVaultCounts',
        fallback: '已暂存 {notes} 篇 Markdown、{images} 张图片，跳过 {skipped} 个文件',
      )
          .replaceAll('{notes}', '$notes')
          .replaceAll('{images}', '$images')
          .replaceAll('{skipped}', '$skipped');
  String get obsidianTemporaryGrant => _t(
        'obsidianTemporaryGrant',
        fallback: '本次是临时授权，重新进入或刷新快照时需要再次选择文件夹。',
      );
  String get obsidianChooseSource =>
      _t('obsidianChooseSource', fallback: '确认导入来源');
  String get obsidianChooseSourceHint => _t(
        'obsidianChooseSourceHint',
        fallback: '新建来源只登记当前文件夹；同名文件夹不会自动合并，'
            '要沿用历史请显式选择已有来源。',
      );
  String get obsidianNewSource => _t('obsidianNewSource', fallback: '新建来源');
  String get obsidianExistingSource =>
      _t('obsidianExistingSource', fallback: '使用已有来源');
  String get obsidianSourceName => _t('obsidianSourceName', fallback: '来源名称');
  String get obsidianSourceNameHint =>
      _t('obsidianSourceNameHint', fallback: '例如「个人知识库」');
  String get obsidianConfirmSource =>
      _t('obsidianConfirmSource', fallback: '确认来源');
  String get obsidianCurrentSource =>
      _t('obsidianCurrentSource', fallback: '当前导入来源');
  String get obsidianChangeSource =>
      _t('obsidianChangeSource', fallback: '更换来源');
  String get obsidianChooseSourceRequired =>
      _t('obsidianChooseSourceRequired', fallback: '请选择一个已有来源');
  String obsidianPickFailed(String error) =>
      _t('obsidianPickFailed', fallback: '选择文件夹失败：{error}')
          .replaceAll('{error}', error);
  String obsidianRegisterFailed(String error) =>
      _t('obsidianRegisterFailed', fallback: '登记来源失败：{error}')
          .replaceAll('{error}', error);
  String obsidianPreviewFailed(String error) =>
      _t('obsidianPreviewFailed', fallback: '生成预览失败：{error}')
          .replaceAll('{error}', error);
  String obsidianCommitFailed(String error) =>
      _t('obsidianCommitFailed', fallback: '导入失败：{error}')
          .replaceAll('{error}', error);
  String obsidianRetryFailedMessage(String error) =>
      _t('obsidianRetryFailedMessage', fallback: '重试失败：{error}')
          .replaceAll('{error}', error);
  String get obsidianVaultPermission => _t(
        'obsidianVaultPermission',
        fallback: '文件夹授权已失效，请重新选择文件夹',
      );
  String get obsidianVaultBusy =>
      _t('obsidianVaultBusy', fallback: '上一次目录选择还没结束，请稍候');
  String get obsidianVaultSession =>
      _t('obsidianVaultSession', fallback: '目录会话已失效，请重新选择文件夹');
  String get obsidianVaultLimit => _t(
        'obsidianVaultLimit',
        fallback: '文件夹内容超过扫描或复制上限，未生成完整快照',
      );
  String get obsidianVaultDisk =>
      _t('obsidianVaultDisk', fallback: '设备可用空间不足，无法复制快照');
  String get obsidianVaultUnavailable => _t(
        'obsidianVaultUnavailable',
        fallback: '当前环境不支持文件夹授权（仅 Android 可用）',
      );
  String get obsidianVaultRead =>
      _t('obsidianVaultRead', fallback: '读取文件夹失败，请重试或重新授权');
  String get obsidianBusyLeaveBlocked => _t(
        'obsidianBusyLeaveBlocked',
        fallback: '导入进行中，完成前不能离开',
      );
  String get obsidianPreviewTitle => _t('obsidianPreviewTitle', fallback: '预览');
  String get obsidianStatNotes => _t('obsidianStatNotes', fallback: '识别笔记');
  String get obsidianStatPending => _t('obsidianStatPending', fallback: '将导入');
  String get obsidianStatDuplicates =>
      _t('obsidianStatDuplicates', fallback: '重复（默认跳过）');
  String get obsidianStatImages => _t('obsidianStatImages', fallback: '图片');
  String get obsidianStatUnresolvedLinks =>
      _t('obsidianStatUnresolvedLinks', fallback: '未解析链接');
  String get obsidianStatUnsupported =>
      _t('obsidianStatUnsupported', fallback: '不支持的内容');
  String get obsidianStatTime => _t('obsidianStatTime', fallback: '时间取值');
  String get obsidianTimeImportTime =>
      _t('obsidianTimeImportTime', fallback: '使用导入时间');
  String obsidianPreviewFailures(int count) =>
      _t('obsidianPreviewFailures', fallback: '{count} 条记录无法导入')
          .replaceAll('{count}', '$count');
  String obsidianMoreItems(int count) =>
      _t('obsidianMoreItems', fallback: '还有 {count} 项')
          .replaceAll('{count}', '$count');
  String get obsidianFailuresNotCommitted => _t(
        'obsidianFailuresNotCommitted',
        fallback: '这些记录仍保留在计划里，提交时会跳过；补图后可以只重试它们。',
      );
  String get obsidianPlaceholderNote => _t(
        'obsidianPlaceholderNote',
        fallback: '（正文读取失败，仅保留身份用于重试）',
      );
  String get obsidianViewSample => _t('obsidianViewSample', fallback: '查看抽样');
  String get obsidianStartImport => _t('obsidianStartImport', fallback: '开始导入');
  String get obsidianPreviewStart =>
      _t('obsidianPreviewStart', fallback: '预览导入');
  String get obsidianPreparing => _t('obsidianPreparing', fallback: '正在生成预览…');
  String get obsidianImporting => _t('obsidianImporting', fallback: '导入中…');
  String get obsidianNothingPending => _t(
        'obsidianNothingPending',
        fallback: '计划里没有可新增的记录，提交不会写入任何内容。',
      );
  String get obsidianOutcomeCompleted =>
      _t('obsidianOutcomeCompleted', fallback: '导入完成');
  String get obsidianOutcomePartial =>
      _t('obsidianOutcomePartial', fallback: '部分成功');
  String get obsidianOutcomeAllDuplicates =>
      _t('obsidianOutcomeAllDuplicates', fallback: '全部重复，未新增');
  String get obsidianOutcomeFailed =>
      _t('obsidianOutcomeFailed', fallback: '导入失败');
  String get obsidianOutcomePendingPreview => _t(
        'obsidianOutcomePendingPreview',
        fallback: '部分完成，仍有记录待重新预览',
      );
  String obsidianBindingWriteFailed(int count) =>
      _t('obsidianBindingWriteFailed', fallback: '笔记已写入，{count} 条来源映射未保存。')
          .replaceAll('{count}', '$count');

  String obsidianPostProcessFailed(String error) =>
      _t('obsidianPostProcessFailed', fallback: '笔记已写入，但刷新笔记列表失败：{error}')
          .replaceAll('{error}', error);
  String get obsidianNoExistingSources =>
      _t('obsidianNoExistingSources', fallback: '还没有已有来源，可先新建一个');
  String obsidianSourceListFailed(String error) => _t(
        'obsidianSourceListFailed',
        fallback: '读取已有来源失败：{error}。可重试或直接新建来源',
      ).replaceAll('{error}', error);
  String get obsidianSourceListUnavailable => _t(
        'obsidianSourceListUnavailable',
        fallback: '来源列表读取失败，可重试或新建来源',
      );
  String get obsidianRetryLoadSources =>
      _t('obsidianRetryLoadSources', fallback: '重试读取来源');
  String get obsidianResultImported =>
      _t('obsidianResultImported', fallback: '新增笔记');
  String get obsidianResultSkipped =>
      _t('obsidianResultSkipped', fallback: '跳过重复');
  String get obsidianResultFailed => _t('obsidianResultFailed', fallback: '失败');
  String get obsidianResultMissingImages =>
      _t('obsidianResultMissingImages', fallback: '缺图');
  String obsidianFailedKeys(int count) =>
      _t('obsidianFailedKeys', fallback: '{count} 条记录失败，可补图后重试')
          .replaceAll('{count}', '$count');
  String get obsidianRetryButton =>
      _t('obsidianRetryButton', fallback: '重试失败项');
  String get obsidianPreviewAgain =>
      _t('obsidianPreviewAgain', fallback: '重新预览');
  String get obsidianRetryNothingToDo => _t(
        'obsidianRetryNothingToDo',
        fallback: '没有可自动重试的记录，已成功的不会重复提交。',
      );
  String obsidianRetryRequiresPreview(int count) => _t(
        'obsidianRetryRequiresPreview',
        fallback: '{count} 条记录的源文已变化，请重新预览后再导入。',
      ).replaceAll('{count}', '$count');
  String get obsidianDuplicateExact =>
      _t('obsidianDuplicateExact', fallback: '完全重复');
  String get obsidianDuplicateContentChanged =>
      _t('obsidianDuplicateContentChanged', fallback: '内容已变化');
  String get obsidianDuplicateLocalEdited =>
      _t('obsidianDuplicateLocalEdited', fallback: '本地已编辑');
  String get obsidianDiagnosticFileUnreadable =>
      _t('obsidianDiagnosticFileUnreadable', fallback: '文件读取失败');
  String get obsidianDiagnosticImageMissing =>
      _t('obsidianDiagnosticImageMissing', fallback: '图片缺失');
  String get obsidianDiagnosticEmptyNote =>
      _t('obsidianDiagnosticEmptyNote', fallback: '空笔记');
  String get obsidianDiagnosticLinkMissing =>
      _t('obsidianDiagnosticLinkMissing', fallback: '链接目标缺失');
  String get obsidianDiagnosticLinkAmbiguous =>
      _t('obsidianDiagnosticLinkAmbiguous', fallback: '链接目标不唯一');
  String get obsidianDiagnosticUnsupported =>
      _t('obsidianDiagnosticUnsupported', fallback: '不支持的内容');
  String get obsidianDiagnosticTime =>
      _t('obsidianDiagnosticTime', fallback: '时间无法解析');
  String get obsidianDiagnosticFrontmatter =>
      _t('obsidianDiagnosticFrontmatter', fallback: '属性无法解析');
  String get obsidianDiagnosticPath =>
      _t('obsidianDiagnosticPath', fallback: '路径无效');
  String get obsidianDiagnosticLink =>
      _t('obsidianDiagnosticLink', fallback: '链接降级');
  String get obsidianWarningsTitle =>
      _t('obsidianWarningsTitle', fallback: '导入警告');
  String get obsidianWarningsView =>
      _t('obsidianWarningsView', fallback: '查看警告');
  String obsidianWarningsCount(int count) =>
      _t('obsidianWarningsCount', fallback: '{count} 条警告')
          .replaceAll('{count}', '$count');
  String get obsidianWarningsHint => _t(
        'obsidianWarningsHint',
        fallback: '请核对以下属性、链接等内容的处理结果。',
      );
  String get obsidianClose => _t('obsidianClose', fallback: '关闭');

  // 从 Memos 导入相关
  String get memosImport => _t('memosImport', fallback: '从 Memos 导入');
  String get memosImportDescription =>
      _t('memosImportDescription', fallback: '填写服务器地址和访问令牌，把 Memos 里的笔记读到本机');
  String get memosImportIntro => _t(
        'memosImportIntro',
        fallback: '导入是只读的：只会读取笔记，不会修改服务器上的任何内容。'
            '访问令牌只用于这一次导入，不会被保存。',
      );
  String get memosServerAddress => _t('memosServerAddress', fallback: '服务器地址');
  String get memosAccessToken => _t('memosAccessToken', fallback: '访问令牌');
  String get memosAccessTokenHint =>
      _t('memosAccessTokenHint', fallback: '在 Memos 的「设置 → 访问令牌」里生成');
  String get memosReadScope => _t('memosReadScope', fallback: '读取上限');
  String get memosReadScopeHint => _t(
        'memosReadScopeHint',
        fallback: '这是本次要读取的完整清单上限。清单没读全就整次不写库，可以调大上限后重试。',
      );
  String get memosScopeRecent => _t('memosScopeRecent', fallback: '最多 100 条');
  String get memosScopeExtended =>
      _t('memosScopeExtended', fallback: '最多 500 条');
  String get memosScopeEverything =>
      _t('memosScopeEverything', fallback: '最多 2 万条');
  String get memosImportStart => _t('memosImportStart', fallback: '开始导入');
  String get memosImportRunning => _t('memosImportRunning', fallback: '正在导入…');
  String get memosImportFinished => _t('memosImportFinished', fallback: '导入完成');
  String get memosImportNoop => _t('memosImportNoop', fallback: '没有需要导入的新笔记');
  String get memosImportFailed =>
      _t('memosImportFailed', fallback: '导入失败，可稍后重试');
  String get memosImportResultTitle =>
      _t('memosImportResultTitle', fallback: '导入结果');
  String get memosImportFailedTitle =>
      _t('memosImportFailedTitle', fallback: '导入未完成');
  String get memosServerRequired =>
      _t('memosServerRequired', fallback: '请填写服务器地址');
  String get memosTokenRequired =>
      _t('memosTokenRequired', fallback: '请填写访问令牌');
  String get memosStatInserted => _t('memosStatInserted', fallback: '新增');
  String get memosStatRepairedAttachments =>
      _t('memosStatRepairedAttachments', fallback: '已补回附件的笔记');
  String get memosStatSkipped =>
      _t('memosStatSkipped', fallback: '跳过（已导入或已在回收站）');
  String get memosStatAttachments =>
      _t('memosStatAttachments', fallback: '已保存附件');
  String get memosStatReferences =>
      _t('memosStatReferences', fallback: '已改写引用');
  String get memosStatUnresolvedRefs =>
      _t('memosStatUnresolvedRefs', fallback: '未找到目标的引用');
  String get memosStatFailedAttachments =>
      _t('memosStatFailedAttachments', fallback: '附件不齐而整条跳过');
  String get memosHeadlineNoop =>
      _t('memosHeadlineNoop', fallback: '服务器上没有需要导入的新笔记。');
  String get memosHeadlineCompleted =>
      _t('memosHeadlineCompleted', fallback: '已从 {server} 读取并导入。');
  String get memosHeadlineIncomplete => _t(
        'memosHeadlineIncomplete',
        fallback: '笔记清单没有读完（{scope}），为避免导入残缺数据，这次一条都没有写入。',
      );
  String get memosHeadlineFailedList =>
      _t('memosHeadlineFailedList', fallback: '读取笔记清单失败，这次一条都没有写入。');
  String get memosHeadlineWriteFailed =>
      _t('memosHeadlineWriteFailed', fallback: '写入本地数据库失败，改动已回滚，可以直接重试。');
  String get memosHeadlineConnectFailed =>
      _t('memosHeadlineConnectFailed', fallback: '无法连接到服务器，请检查地址与访问令牌。');

  // 标签页面相关
  String get noTagsYet => _t('noTagsYet', fallback: '还没有任何标签');
  String get tagsHelp => _t('tagsHelp', fallback: '标签可以帮助你更好地组织和查找笔记');
  String get howToUseTags => _t('howToUseTags', fallback: '如何使用标签');
  String get expandAll => _t('expandAll', fallback: '展开所有');
  String get collapseAll => _t('collapseAll', fallback: '收起所有');
  String expandAllTagsWithCount(int count) {
    final template =
        _t('expandAllTagsWithCount', fallback: '展开全部 ({count}个标签)');
    return template.replaceAll('{count}', count.toString());
  }

  String get startWriting => _t('startWriting', fallback: '开始写笔记');
  String get noMatchingTags => _t('noMatchingTags', fallback: '未找到匹配的标签');

  // Flomo导入页面相关
  String get flomoNoteImport => _t('flomoNoteImport', fallback: 'Flomo 笔记导入');
  String get importInstructions => _t('importInstructions', fallback: '导入说明');
  String get flomoImportStep1 =>
      _t('flomoImportStep1', fallback: '1. 在 Flomo 应用中，进入"设置 > 账号详情 > 导出所有数据"');
  String get flomoImportStep2 =>
      _t('flomoImportStep2', fallback: '2. 导出后会得到一个包含 HTML 文件和 file 目录的文件夹');
  String get flomoImportStep3 => _t(
        'flomoImportStep3',
        fallback: '3. 📁 把整个导出文件夹解压到手机的下载目录或存储根目录',
      );
  String get flomoImportStep4 =>
      _t('flomoImportStep4', fallback: '4. 点击下方"选择Flomo导出文件夹"按钮');
  String get flomoImportStep5 =>
      _t('flomoImportStep5', fallback: '5. 标签会自动识别（以 # 开头的文本）');
  String get flomoExportWarning =>
      _t('flomoExportWarning', fallback: 'Flomo 每 7 天只能导出一次，请妥善保管导出的文件');
  String get selectFile => _t('selectFile', fallback: '选择文件');
  String get selectFlomoExportFolder =>
      _t('selectFlomoExportFolder', fallback: '选择 Flomo 导出文件夹');
  String get imageFileMissing => _t('imageFileMissing', fallback: '图片文件缺失');
  String get possibleReasons => _t('possibleReasons', fallback: '可能原因：');
  String get htmlAndFileSeparated =>
      _t('htmlAndFileSeparated', fallback: '• HTML文件和file目录不在同一位置');
  String get fileFolderMoved =>
      _t('fileFolderMoved', fallback: '• file目录被移动或删除');
  String get exportDataIncomplete =>
      _t('exportDataIncomplete', fallback: '• 导出数据不完整');
  String get solutionTip => _t('solutionTip', fallback: '💡 解决方法：');
  String get ensureHtmlAndFile =>
      _t('ensureHtmlAndFile', fallback: '1. 确保Flomo导出的HTML文件和file目录在同一文件夹中');
  String get reselectFolder => _t(
        'reselectFolder',
        fallback: '2. 重新点击"选择Flomo导出文件夹"，选择包含HTML和file目录的整个文件夹',
      );
  String get doNotMoveFiles =>
      _t('doNotMoveFiles', fallback: '3. 不要单独移动HTML文件或file目录');
  String get preserveTags => _t('preserveTags', fallback: '保留标签');
  String get preserveTagsDesc =>
      _t('preserveTagsDesc', fallback: '将 Flomo 中的 # 标签导入为笔记标签');
  String get preserveTime => _t('preserveTime', fallback: '保留时间');
  String get preserveTimeDesc =>
      _t('preserveTimeDesc', fallback: '尽可能保留笔记的创建时间');
  String get importAsNew => _t('importAsNew', fallback: '作为新笔记导入');
  String get importAsNewDesc =>
      _t('importAsNewDesc', fallback: '所有导入的笔记将作为新笔记添加');
  String get importImages => _t('importImages', fallback: '导入图片');
  String get importImagesDesc =>
      _t('importImagesDesc', fallback: '导入笔记中的图片附件（图片会被复制到本地存储）');
  String get smartDeduplication => _t('smartDeduplication', fallback: '智能去重');
  String get detectDuplicates => _t('detectDuplicates', fallback: '检测重复笔记');
  String get detectDuplicatesDesc =>
      _t('detectDuplicatesDesc', fallback: '基于内容和时间智能识别重复笔记');
  String get whenDuplicatesFound =>
      _t('whenDuplicatesFound', fallback: '发现重复笔记时：');
  String get autoSkip => _t('autoSkip', fallback: '自动跳过');
  String get autoSkipDesc => _t('autoSkipDesc', fallback: '静默跳过所有重复笔记');
  String get askMe => _t('askMe', fallback: '询问我');
  String get askMeDesc => _t('askMeDesc', fallback: '让我选择要导入哪些重复笔记（推荐）');
  String get importAll => _t('importAll', fallback: '全部导入');
  String get importAllDesc => _t('importAllDesc', fallback: '忽略重复检测，全部作为新笔记导入');
  String get notePreview => _t('notePreview', fallback: '笔记预览（前5条）');
  String get dirNotExist => _t('dirNotExist', fallback: '目录不存在');
  String get selectFolderFailed =>
      _t('selectFolderFailed', fallback: '选择文件夹失败');
  String get fileNotExist => _t('fileNotExist', fallback: '文件不存在');
  String get selectFileFailed => _t('selectFileFailed', fallback: '选择文件失败');
  String get previewFileFailed => _t('previewFileFailed', fallback: '预览文件失败');
  String get noValidNotesInFile =>
      _t('noValidNotesInFile', fallback: '文件中没有找到有效的笔记内容');
  String get pleaseSelectFileFirst =>
      _t('pleaseSelectFileFirst', fallback: '请先选择文件');
  String get userCancelledImport =>
      _t('userCancelledImport', fallback: '用户取消导入');
  String get importFailed => _t('importFailed', fallback: '导入失败');
  String get importSuccessful => _t('importSuccessful', fallback: '导入成功');
  String get importedFromFlomo =>
      _t('importedFromFlomo', fallback: '成功从 Flomo 导入：');
  String get contentOnly => _t('contentOnly', fallback: '内容相同');
  String get time => _t('time', fallback: '时间');
  String get skipAll => _t('skipAll', fallback: '全部跳过');
  String get toImport => _t('toImport', fallback: '待导入');
  String get existing => _t('existing', fallback: '已存在');
  String get viewSkippedDuplicates =>
      _t('viewSkippedDuplicates', fallback: '查看跳过的重复笔记');
  String get skippedDuplicates => _t('skippedDuplicates', fallback: '跳过的重复笔记');

  // Flomo 导入页面：来源、预览与结果
  String get flomoChooseHtmlTitle =>
      _t('flomoChooseHtmlTitle', fallback: '选择要导入的 HTML 文件');
  String get flomoChooseHtmlMessage => _t(
        'flomoChooseHtmlMessage',
        fallback: '导出目录里有 {count} 个 HTML 文件，请选择要导入的那一个。',
      );
  String get flomoPreparing => _t('flomoPreparing', fallback: '正在解析并检查重复…');
  String get flomoPreviewFirst =>
      _t('flomoPreviewFirst', fallback: '请先完成预览再导入');
  String get flomoPreviewSummary =>
      _t('flomoPreviewSummary', fallback: '共 {count} 条可导入笔记');
  String get flomoSourceDraftCount =>
      _t('flomoSourceDraftCount', fallback: '预计导入 {count} 条笔记');
  String get flomoDuplicateSummary =>
      _t('flomoDuplicateSummary', fallback: '其中 {count} 条与已有笔记重复');
  String get flomoAttachmentSource =>
      _t('flomoAttachmentSource', fallback: '附件目录：{path}');
  String get flomoAttachmentSourceUnreliable => _t(
        'flomoAttachmentSourceUnreliable',
        fallback: '附件目录（缓存副本，可能不可用）：{path}',
      );
  String get flomoCachedCopyTitle =>
      _t('flomoCachedCopyTitle', fallback: '只取得 HTML 缓存副本');
  String get flomoCachedCopyMessage => _t(
        'flomoCachedCopyMessage',
        fallback: '文件选择器只返回了 HTML 的缓存副本，旁边的 file 目录不会被一起带过来，'
            '图片可能无法导入。请补选解压后的来源目录，按原始 HTML 及其同级 file 目录读取附件。',
      );
  String get flomoChooseSourceFolder =>
      _t('flomoChooseSourceFolder', fallback: '补选来源目录');
  String get flomoChangeFile => _t('flomoChangeFile', fallback: '更换文件');
  String get flomoChangeFolder => _t('flomoChangeFolder', fallback: '更换导出目录');
  String get flomoParseWarnings =>
      _t('flomoParseWarnings', fallback: '解析提示（{count} 条）');
  String get flomoRetryPreview => _t('flomoRetryPreview', fallback: '重新预览');
  String get flomoImageOnlyDraft =>
      _t('flomoImageOnlyDraft', fallback: '（纯图片笔记）');
  String get flomoDraftImages =>
      _t('flomoDraftImages', fallback: '{count} 张图片');
  String get flomoMoreIssues =>
      _t('flomoMoreIssues', fallback: '还有 {count} 条未显示');
  String get flomoResultCompleted =>
      _t('flomoResultCompleted', fallback: '导入完成');
  String get flomoResultPartial => _t('flomoResultPartial', fallback: '部分完成');
  String get flomoResultFailed => _t('flomoResultFailed', fallback: '导入失败');
  String get flomoResultAllDuplicates =>
      _t('flomoResultAllDuplicates', fallback: '没有新增笔记');
  String get flomoResultAllDuplicatesBody => _t(
        'flomoResultAllDuplicatesBody',
        fallback: '本次全部为重复笔记，已跳过 {count} 条，没有写入任何内容。',
      );
  String get flomoImportedNotes =>
      _t('flomoImportedNotes', fallback: '新增 {count} 条');
  String get flomoSkippedNotes =>
      _t('flomoSkippedNotes', fallback: '跳过重复 {count} 条');
  String get flomoFailedNotes =>
      _t('flomoFailedNotes', fallback: '失败 {count} 条');
  String get flomoSavedImages =>
      _t('flomoSavedImages', fallback: '保存图片 {count} 张');
  String get flomoMissingImages =>
      _t('flomoMissingImages', fallback: '缺图 {count} 张');
  String get flomoMissingImagesHint => _t(
        'flomoMissingImagesHint',
        fallback: '缺图只统计本次实际导入的笔记；被跳过的重复笔记不计入。',
      );
  String get flomoFailureDetails => _t('flomoFailureDetails', fallback: '失败详情');
  String get flomoRetryImport => _t('flomoRetryImport', fallback: '重试失败的笔记');
  String get flomoRetryHint => _t(
        'flomoRetryHint',
        fallback: '选项与来源保持不变，重试只提交尚未成功的笔记。',
      );
  String get flomoRetryScope =>
      _t('flomoRetryScope', fallback: '本次只提交 {count} 条未成功的笔记');
  String get flomoRetryUnknownScope => _t(
        'flomoRetryUnknownScope',
        fallback: '已有笔记写入成功，但失败的是哪几条无法确认。为避免重复导入，请重新预览后再导入。',
      );
  String get flomoStagingSource =>
      _t('flomoStagingSource', fallback: '正在准备导入副本…');
  String get flomoStagingHint => _t(
        'flomoStagingHint',
        fallback: '正在从系统授权的目录复制 HTML 与附件，复制完成后才开始预览。',
      );
  String get flomoSourceStagedCopy =>
      _t('flomoSourceStagedCopy', fallback: '已准备的导入副本');
  String get flomoStagedPathDiagnostic => _t(
        'flomoStagedPathDiagnostic',
        fallback: '暂存位置：{path}（仅本次会话可见）',
      );
  String get flomoDirectoryPermissionLost => _t(
        'flomoDirectoryPermissionLost',
        fallback: '来源目录授权已失效，请重新选择并授权导出目录。',
      );
  String get flomoDirectoryReadFailed =>
      _t('flomoDirectoryReadFailed', fallback: '读取来源目录失败');
  String get flomoDirectoryUnavailable => _t(
        'flomoDirectoryUnavailable',
        fallback: '当前环境不支持目录授权读取，请改用选择单个 HTML 文件。',
      );
  String get flomoDirectoryBusy => _t(
        'flomoDirectoryBusy',
        fallback: '上一次目录选择还没结束，请稍候。',
      );
  String get flomoRetryRefreshFailed => _t(
        'flomoRetryRefreshFailed',
        fallback: '刷新来源快照失败，本次没有提交任何笔记',
      );
  String get flomoRetryHtmlChanged => _t(
        'flomoRetryHtmlChanged',
        fallback: '源 HTML 内容已变化，已停止自动重试。请重新预览后再导入。',
      );
  String get flomoRetryHtmlMissing => _t(
        'flomoRetryHtmlMissing',
        fallback: '刷新后的快照里找不到原来选择的 HTML，请重新选择来源。',
      );
  String get flomoImportCancelled =>
      _t('flomoImportCancelled', fallback: '已取消导入');
  String get flomoImportLeaveBlocked => _t(
        'flomoImportLeaveBlocked',
        fallback: '导入进行中，完成后才能离开页面。',
      );
  String get flomoServiceUnavailable => _t(
        'flomoServiceUnavailable',
        fallback: '导入服务尚未接入，暂时无法解析或写入笔记。',
      );
  String get flomoDuplicatesTitle =>
      _t('flomoDuplicatesTitle', fallback: '发现重复笔记');
  String get flomoDuplicatesCount => _t(
        'flomoDuplicatesCount',
        fallback: '共 {count} 条（精确：{exact}，内容相同：{same}）',
      );
  String get flomoDuplicateHint => _t(
        'flomoDuplicateHint',
        fallback: '默认全部导入，取消勾选的笔记将跳过；关闭对话框表示本次不导入。',
      );
  String get flomoSelectAll => _t('flomoSelectAll', fallback: '全选');
  String get flomoDeselectAll => _t('flomoDeselectAll', fallback: '取消全选');
  String get exactMatch => _t('exactMatch', fallback: '精确匹配');
  String get flomoImportSelected =>
      _t('flomoImportSelected', fallback: '导入选中（{count}）');

  // 标签页面使用提示
  String get createTagByTyping =>
      _t('createTagByTyping', fallback: '在笔记中输入 #标签名 创建标签');
  String get hierarchicalTags =>
      _t('hierarchicalTags', fallback: '使用 / 创建层级标签，如 #工作/项目A');
  String get hierarchicalTagsShort =>
      _t('hierarchicalTagsShort', fallback: '使用 / 创建层级标签（如 #工作/项目A）');
  String get clickTagToView => _t('clickTagToView', fallback: '点击标签查看所有相关笔记');

  // WebDAV设置页面
  String get passwordAppSpecific =>
      _t('passwordAppSpecific', fallback: '密码（应用专用密码）');
  String get notLoginPassword =>
      _t('notLoginPassword', fallback: '⚠️ 不是登录密码！需在服务商处生成');
  String get clickHelpIcon =>
      _t('clickHelpIcon', fallback: '💡 点击右上角 ? 查看如何获取');

  // 偏好设置页面
  String get sidebarCustomization =>
      _t('sidebarCustomization', fallback: '侧边栏');
  String get adjustMenuDisplay =>
      _t('adjustMenuDisplay', fallback: '调整菜单显示与排序');

  // 侧边栏自定义页面
  String get customizeSidebar => _t('customizeSidebar', fallback: '自定义侧边栏');
  String get headerComponents => _t('headerComponents', fallback: '头部组件');
  String get showProfileCenter => _t('showProfileCenter', fallback: '显示个人中心');
  String get avatarUsernameLogin =>
      _t('avatarUsernameLogin', fallback: '头像、用户名和登录按钮');
  String get showActivityLog => _t('showActivityLog', fallback: '显示活动记录');
  String get showNoteCreationCalendar =>
      _t('showNoteCreationCalendar', fallback: '展示笔记创建活动日历');
  String get menuItems => _t('menuItems', fallback: '菜单项');
  String get longPressDragToReorder =>
      _t('longPressDragToReorder', fallback: '长按拖动可调整顺序');
  String get confirmResetSidebar => _t(
        'confirmResetSidebar',
        fallback: '确定要恢复侧边栏的默认设置吗？\n\n这将重置所有菜单项的显示状态和排序。',
      );
  String get defaultHome => _t('defaultHome', fallback: '默认首页');
  String get allNotesIsDefaultHome =>
      _t('allNotesIsDefaultHome', fallback: '💡 "全部笔记"是默认首页，无法隐藏或移动');
  String get restoreDefaultSettings =>
      _t('restoreDefaultSettings', fallback: '恢复默认设置');
  String get profileOrSettingsRequired => _t(
        'profileOrSettingsRequired',
        fallback: '设置菜单需要保留，否则无法再进入设置页',
      );
  String get defaultSettingsRestored =>
      _t('defaultSettingsRestored', fallback: '已恢复默认设置');
  String get sidebarConfigSaved =>
      _t('sidebarConfigSaved', fallback: '侧边栏配置已保存');

  String get justNow => locale.languageCode == 'zh' ? '刚刚' : 'Just now';
  String minutesAgo(int minutes) =>
      locale.languageCode == 'zh' ? '$minutes 分钟前' : '$minutes minutes ago';
  String hoursAgo(int hours) =>
      locale.languageCode == 'zh' ? '$hours 小时前' : '$hours hours ago';
  String daysAgo(int days) =>
      locale.languageCode == 'zh' ? '$days 天前' : '$days days ago';

  // AI设置 - 自定义提示词
  String get customPrompts =>
      locale.languageCode == 'zh' ? '自定义提示词' : 'Custom Prompts';
  String get enableCustomPrompts =>
      locale.languageCode == 'zh' ? '启用自定义提示词' : 'Enable Custom Prompts';
  String get continuationPrompt =>
      locale.languageCode == 'zh' ? '续写提示词' : 'Continuation Prompt';
  String get continuationPromptHint => locale.languageCode == 'zh'
      ? '自定义AI续写的提示词，留空使用默认提示词'
      : 'Customize AI continuation prompt, leave empty to use default';
  String get defaultSystemPrompt => locale.languageCode == 'zh'
      ? '查看系统默认提示词'
      : 'View built-in default prompt';
  // 引用关系侧边栏
  String get referencesCount =>
      locale.languageCode == 'zh' ? '个引用' : 'references';
  String get referencedNotes =>
      locale.languageCode == 'zh' ? '引用的笔记' : 'Referenced Notes';
  String get referencedByNotes =>
      locale.languageCode == 'zh' ? '被引用' : 'Referenced By';
  String get referenced => locale.languageCode == 'zh' ? '引用' : 'Referenced';
  String get referencedBy =>
      locale.languageCode == 'zh' ? '被引用' : 'Referenced By';
  String get noReferencesYet =>
      locale.languageCode == 'zh' ? '还没有引用关系' : 'No references yet';
  String get noOutgoingReferences =>
      locale.languageCode == 'zh' ? '没有引用其他笔记' : 'No outgoing references';
  String get noIncomingReferences =>
      locale.languageCode == 'zh' ? '没有被其他笔记引用' : 'No incoming references';

  // Notion 同步
  String get notionSync =>
      locale.languageCode == 'zh' ? 'Notion 数据同步' : 'Notion Sync';
  String get notionSyncDescription => locale.languageCode == 'zh'
      ? '与 Notion 工作区实时同步笔记数据，支持双向同步与自动同步功能'
      : 'Real-time sync with Notion workspace, supports bidirectional and auto-sync';
  String get notionSelectDatabase =>
      locale.languageCode == 'zh' ? '选择数据库' : 'Select Database';
  String get notionSelectDatabaseHint => locale.languageCode == 'zh'
      ? '选择一个 Notion 数据库'
      : 'Select a Notion database';
  String get notionSyncDirection =>
      locale.languageCode == 'zh' ? '同步方向' : 'Sync Direction';
  String get notionSyncToNotion =>
      locale.languageCode == 'zh' ? '仅同步到 Notion' : 'To Notion Only';
  String get notionSyncToNotionDesc =>
      locale.languageCode == 'zh' ? '本地笔记 → Notion' : 'Local → Notion';
  String get notionSyncFromNotion =>
      locale.languageCode == 'zh' ? '仅从 Notion 同步' : 'From Notion Only';
  String get notionSyncFromNotionDesc =>
      locale.languageCode == 'zh' ? 'Notion → 本地笔记' : 'Notion → Local';
  String get notionSyncBoth =>
      locale.languageCode == 'zh' ? '双向同步' : 'Bidirectional';
  String get notionSyncBothDesc =>
      locale.languageCode == 'zh' ? '本地笔记 ↔ Notion' : 'Local ↔ Notion';
  String get notionAutoSync =>
      locale.languageCode == 'zh' ? '自动同步' : 'Auto Sync';
  String get notionAutoSyncDesc => locale.languageCode == 'zh'
      ? '笔记创建或编辑时自动同步至 Notion'
      : 'Auto sync when creating or modifying notes';
  String get notionEnableSync =>
      locale.languageCode == 'zh' ? '启用 Notion 同步' : 'Enable Notion Sync';
  String get notionSyncFailed =>
      locale.languageCode == 'zh' ? '同步失败' : 'Sync failed';
  String get notionHowToGetToken => locale.languageCode == 'zh'
      ? '如何获取 Notion 访问令牌？'
      : 'How to get Notion access token?';
  String get notionTokenInstructions => locale.languageCode == 'zh'
      ? '1. 访问 https://www.notion.so/my-integrations\n'
          '2. 点击"New integration"创建集成\n'
          '3. 复制"Internal Integration Token"\n'
          '4. 在 Notion 中分享数据库给该集成'
      : '1. Visit https://www.notion.so/my-integrations\n'
          '2. Click "New integration" to create integration\n'
          '3. Copy "Internal Integration Token"\n'
          '4. Share database with the integration in Notion';

  // Notion 属性映射
  String get notionFieldMapping =>
      locale.languageCode == 'zh' ? '字段映射' : 'Field Mapping';
  String get notionFieldMappingDescription => locale.languageCode == 'zh'
      ? '配置笔记字段如何映射到 Notion 属性'
      : 'Configure how note fields map to Notion properties';
  String get notionNoteTitle =>
      locale.languageCode == 'zh' ? '笔记标题' : 'Note Title';
  String get notionNoteTags =>
      locale.languageCode == 'zh' ? '笔记标签' : 'Note Tags';
  String get notionNoteCreated =>
      locale.languageCode == 'zh' ? '创建时间' : 'Created Time';
  String get notionNoteUpdated =>
      locale.languageCode == 'zh' ? '更新时间' : 'Updated Time';
  String get notionNoteContent =>
      locale.languageCode == 'zh' ? '笔记内容' : 'Note Content';
  String get notionNoProperty =>
      locale.languageCode == 'zh' ? '不映射' : 'No Mapping';
  String get notionUseDefaultMapping =>
      locale.languageCode == 'zh' ? '使用默认映射' : 'Use Default Mapping';
  String get notionMappingRequired =>
      locale.languageCode == 'zh' ? '必需' : 'Required';
  String get notionMappingOptional =>
      locale.languageCode == 'zh' ? '可选' : 'Optional';
  String get notionContentMappingHint => locale.languageCode == 'zh'
      ? '不映射则写入页面正文'
      : 'If not mapped, write to page body';

  // 帮助对话框
  String get notionHelpTitle => locale.languageCode == 'zh' ? '常见问题' : 'FAQ';
  String get notionHelpKnowIt => locale.languageCode == 'zh' ? '知道了' : 'Got it';

  String get notionFaqSyncFailTitle =>
      locale.languageCode == 'zh' ? '❓ 同步失败怎么办？' : '❓ What if sync fails?';
  String get notionFaqSyncFailContent => locale.languageCode == 'zh'
      ? '1. 检查字段映射是否完整（标题必须映射）\n2. 确认已在 Notion 中分享数据库给集成\n3. 查看控制台日志了解具体错误\n4. 尝试完全重启应用'
      : '1. Check if field mapping is complete (title is required)\n2. Confirm database is shared with integration in Notion\n3. Check console logs for specific errors\n4. Try completely restarting the app';

  String get notionFaqSelectTagTitle => locale.languageCode == 'zh'
      ? '❓ 标签属性是单选怎么办？'
      : '❓ What if tag property is single-select?';
  String get notionFaqSelectTagContent => locale.languageCode == 'zh'
      ? '如果你的 Notion 数据库中标签属性是"单选"类型：\n• 只会同步第一个标签\n• 建议在 Notion 中改为"多选"类型'
      : 'If your Notion database tag property is "single-select":\n• Only the first tag will be synced\n• Recommend changing to "multi-select" in Notion';

  String get notionFaqSystemTimeTitle => locale.languageCode == 'zh'
      ? '❓ 创建时间/更新时间无法写入？'
      : '❓ Cannot write created/updated time?';
  String get notionFaqSystemTimeContent => locale.languageCode == 'zh'
      ? '如果映射到系统属性（created_time、last_edited_time）：\n• 这些是只读属性，由 Notion 自动管理\n• 建议映射到普通的"日期"类型属性'
      : 'If mapped to system properties (created_time, last_edited_time):\n• These are read-only, managed by Notion\n• Recommend mapping to regular "date" type properties';

  String get notionFaqGlobalKeyTitle => locale.languageCode == 'zh'
      ? '❓ GlobalKey 错误怎么办？'
      : '❓ What about GlobalKey error?';
  String get notionFaqGlobalKeyContent => locale.languageCode == 'zh'
      ? '这是 Flutter 热重载的已知问题：\n• 完全停止应用（按 q）\n• 重新运行 flutter run'
      : 'This is a known Flutter hot reload issue:\n• Stop the app completely (press q)\n• Re-run flutter run';

  String get notionFaqViewLogsTitle => locale.languageCode == 'zh'
      ? '❓ 如何查看详细日志？'
      : '❓ How to view detailed logs?';
  String get notionFaqViewLogsContent => locale.languageCode == 'zh'
      ? '在终端中查看以下标记的日志：\n• 📊 数据库信息\n• 🔍 字段映射\n• 📤 同步过程\n• ✅/❌ 成功/失败'
      : 'Check terminal for logs with these markers:\n• 📊 Database info\n• 🔍 Field mapping\n• 📤 Sync process\n• ✅/❌ Success/Failure';

  // 新增的国际化字符串
  String get notionSave => locale.languageCode == 'zh' ? '保存' : 'Save';
  String get notionTest => locale.languageCode == 'zh' ? '测试' : 'Test';
  String get notionAccessToken =>
      locale.languageCode == 'zh' ? '访问令牌' : 'Access Token';
  String get notionAutoSyncWhen => locale.languageCode == 'zh'
      ? '笔记创建或编辑时自动同步至 Notion'
      : 'Auto sync when creating or modifying notes';
  String get notionSyncNowButton =>
      locale.languageCode == 'zh' ? '立即同步' : 'Sync Now';
  String notionLastSyncTime(String time) =>
      locale.languageCode == 'zh' ? '最后同步于: $time' : 'Last synced: $time';
  String get notionSyncingToNotion =>
      locale.languageCode == 'zh' ? '同步到 Notion' : 'Syncing to Notion';
  String get notionSyncingFromNotion =>
      locale.languageCode == 'zh' ? '从 Notion 同步' : 'Syncing from Notion';
  String get notionSyncingProgress =>
      locale.languageCode == 'zh' ? '正在同步' : 'Syncing';
  String get notionPleaseEnableSync => locale.languageCode == 'zh'
      ? '请先启用 Notion 同步'
      : 'Please enable Notion sync first';
  String get notionPleaseSelectDatabase =>
      locale.languageCode == 'zh' ? '请选择数据库' : 'Please select a database';
  String get notionPleaseEnterToken =>
      locale.languageCode == 'zh' ? '请输入访问令牌' : 'Please enter access token';
  String get notionSettingsSaved =>
      locale.languageCode == 'zh' ? '✅ 设置已保存' : '✅ Settings saved';
  String get notionSaveSettingsFailed =>
      locale.languageCode == 'zh' ? '保存设置失败' : 'Failed to save settings';
  String notionSyncComplete(int success, int failed) =>
      locale.languageCode == 'zh'
          ? '同步完成: 成功 $success 条，失败 $failed 条'
          : 'Sync complete: $success succeeded, $failed failed';
  String notionSyncSuccess(int count) => locale.languageCode == 'zh'
      ? '同步成功！已同步 $count 条笔记'
      : 'Sync successful! $count notes synced';

  // Obsidian 同步
  String get obsidianSync =>
      locale.languageCode == 'zh' ? 'Obsidian 数据同步' : 'Obsidian Sync';
  String get obsidianSyncDescription => locale.languageCode == 'zh'
      ? '通过第三方插件连接 Obsidian，具体同步方向、冲突处理和每日笔记能力以插件配置为准'
      : 'Connect Obsidian via a third-party plugin. Sync direction, conflict handling, and daily-note support depend on the plugin settings.';
  // ===== 通用弹窗与操作 =====
  String get reset => _t('reset', fallback: '重置');

  // ===== 图片操作 =====
  String get imageActionsTitle => _t('imageActionsTitle', fallback: '图片操作');
  String get saveAction => _t('saveAction', fallback: '保存');
  String get preparingShareImage =>
      _t('preparingShareImage', fallback: '准备分享图片...');
  String get imageShareText =>
      _t('imageShareText', fallback: '来自 InkPaper 的图片分享');
  String get cannotGetImageFile =>
      _t('cannotGetImageFile', fallback: '无法获取图片文件');
  String get shareImageFailed => _t('shareImageFailed', fallback: '分享图片失败');
  String get savingFailed => _t('savingFailed', fallback: '保存失败');

  // ===== 分享图 =====
  String get shareImageTitle => _t('shareImageTitle', fallback: '生成分享图');
  String get shareImageGeneratingPreview =>
      _t('shareImageGeneratingPreview', fallback: '正在生成预览（加载图片中...）');
  String get shareImageLoadingImages =>
      _t('shareImageLoadingImages', fallback: '图片加载中，请稍候...');
  String get shareImageGenerationFailed =>
      _t('shareImageGenerationFailed', fallback: '预览生成失败');
  String get shareImageChangeTemplate =>
      _t('shareImageChangeTemplate', fallback: '更换模板');
  String get shareImageSave => _t('shareImageSave', fallback: '保存图片');
  String get shareImageShare => _t('shareImageShare', fallback: '分享');
  String get shareImageSaving => _t('shareImageSaving', fallback: '正在保存图片...');
  String get shareImageSaveFailed =>
      _t('shareImageSaveFailed', fallback: '保存失败，请检查权限或保存位置');
  String get shareImageShareFailed =>
      _t('shareImageShareFailed', fallback: '分享失败');
  String get shareImageWaitForPreview =>
      _t('shareImageWaitForPreview', fallback: '请等待预览生成完成');
  String get shareImageFontSizeTitle =>
      _t('shareImageFontSizeTitle', fallback: '字体大小');
  String get shareImageFontSizeDesc =>
      _t('shareImageFontSizeDesc', fallback: '拖动滑块实时预览效果');
  String get shareImageFontSizeReset =>
      _t('shareImageFontSizeReset', fallback: '重置 (17px)');
  String get shareImageFontSizeDone =>
      _t('shareImageFontSizeDone', fallback: '完成');
  String get shareImageFontSettings =>
      _t('shareImageFontSettings', fallback: '字体设置');
  String get shareTemplateSimple => _t('shareTemplateSimple', fallback: '简约风格');
  String get shareTemplateCard => _t('shareTemplateCard', fallback: '卡片风格');
  String get shareTemplateGradient =>
      _t('shareTemplateGradient', fallback: '渐变风格');
  String get shareTemplateMinimal =>
      _t('shareTemplateMinimal', fallback: '极简风格');
  String get shareTemplateMagazine =>
      _t('shareTemplateMagazine', fallback: '杂志风格');

  // ===== 标签配色 =====
  String get presetColors => _t('presetColors', fallback: '预设配色');
  String get backgroundColor => _t('backgroundColor', fallback: '背景色');
  String get textColor => _t('textColor', fallback: '文字色');

  // ===== 性能看板 =====
  String get performanceMonitoring =>
      _t('performanceMonitoring', fallback: '性能监控');
  String get performanceMetrics => _t('performanceMetrics', fallback: '性能指标');
  String get currentFps => _t('currentFps', fallback: '当前FPS');
  String get logStats => _t('logStats', fallback: '日志统计');
  String get errorCount => _t('errorCount', fallback: '错误');
  String get warningCount => _t('warningCount', fallback: '警告');
  String get totalCount => _t('totalCount', fallback: '总计');
  String get recentErrors => _t('recentErrors', fallback: '最近错误:');
  String get tracing => _t('tracing', fallback: '链路追踪');
  String recentOperationCount(int count) =>
      _t('recentOperationCount', fallback: '最近操作: {count}个')
          .replaceAll('{count}', count.toString());
  String get metricAppLaunch => _t('metricAppLaunch', fallback: '应用启动');
  String get metricPageLoad => _t('metricPageLoad', fallback: '页面加载');
  String get metricNetworkRequest =>
      _t('metricNetworkRequest', fallback: '网络请求');
  String get metricDatabaseQuery =>
      _t('metricDatabaseQuery', fallback: '数据库查询');
  String get metricImageLoad => _t('metricImageLoad', fallback: '图片加载');

  // ===== 语音识别 =====
  String get suggestion => _t('suggestion', fallback: '💡 建议');

  // ===== Flomo 导入 =====
  String get htmlFileNotFoundTitle =>
      _t('htmlFileNotFoundTitle', fallback: '未找到HTML文件');
  String get htmlFileNotFoundMessage => _t(
        'htmlFileNotFoundMessage',
        fallback:
            '在选择的文件夹中未找到HTML文件。\n\n这可能是Android文件访问权限问题。\n\n建议：请直接选择HTML文件而不是文件夹。',
      );
  String get selectHtmlFile => _t('selectHtmlFile', fallback: '选择HTML文件');

  // ===== 本地备份保存 =====
  String get errorTitle => _t('errorTitle', fallback: '错误');
  String get chooseSaveLocation => _t('chooseSaveLocation', fallback: '选择保存位置');
  String get userCancelledSave => _t('userCancelledSave', fallback: '用户取消保存');
  String get fileSaveFailed => _t('fileSaveFailed', fallback: '文件保存失败');
  String get saveToAppDirectoryFailed =>
      _t('saveToAppDirectoryFailed', fallback: '保存到应用目录失败');
  String get backupShareSubject =>
      _t('backupShareSubject', fallback: 'InkPaper 备份');
  String backupShareText(String fileName) =>
      _t('backupShareText', fallback: 'InkPaper 导出备份：{fileName}')
          .replaceAll('{fileName}', fileName);
  String get fileSharedToSave =>
      _t('fileSharedToSave', fallback: '文件已通过分享发送，您可以选择保存到文件管理器');
  String get localSaveSuccessTitle =>
      _t('localSaveSuccessTitle', fallback: '保存成功');
  String get fileSavedTo => _t('fileSavedTo', fallback: '文件已成功保存到：');
  String get findFileInManager =>
      _t('findFileInManager', fallback: '您可以在文件管理器中找到该文件。');
  String get fileSavedTitle => _t('fileSavedTitle', fallback: '文件已保存');
  String fileSavedToPrivateDirectory(String fileName) =>
      _t('fileSavedToPrivateDirectory', fallback: '文件已保存到应用私有目录：{fileName}')
          .replaceAll('{fileName}', fileName);
  String get androidSaveLimitHint => _t(
        'androidSaveLimitHint',
        fallback: '由于Android系统限制，建议您通过分享将文件保存到可访问的位置。',
      );
  String get shareNow => _t('shareNow', fallback: '立即分享');
  String get localSaveFailedTitle =>
      _t('localSaveFailedTitle', fallback: '本地保存失败');
  String get localSaveFailedMessage => _t(
        'localSaveFailedMessage',
        fallback: '无法将文件保存到本地存储。是否改用分享方式，您可以通过分享选择保存位置？',
      );
  String get shareSave => _t('shareSave', fallback: '分享保存');

  // ===== 最近删除（回收站） =====
  String get recentlyDeleted => _t('recentlyDeleted', fallback: '最近删除');
  String get recentlyDeletedEmpty =>
      _t('recentlyDeletedEmpty', fallback: '最近删除是空的');
  String recentlyDeletedRetention(int days) => _t(
        'recentlyDeletedRetention',
        fallback: '删除的笔记会在这里保留 {days} 天',
      ).replaceAll('{days}', days.toString());
  String get purgeForever => _t('purgeForever', fallback: '彻底删除');
  String get purgeForeverMessage => _t(
        'purgeForeverMessage',
        fallback: '这条笔记将被永久删除，无法恢复。',
      );
  String get purgeAllTitle => _t('purgeAllTitle', fallback: '清空最近删除');
  String purgeAllMessage(int count) => _t(
        'purgeAllMessage',
        fallback: '最近删除中的 {count} 条笔记将被永久删除，无法恢复。',
      ).replaceAll('{count}', count.toString());
  String get purgeAllAction => _t('purgeAllAction', fallback: '全部删除');
  String purgeAllSuccess(int count) => _t(
        'purgeAllSuccess',
        fallback: '已彻底删除 {count} 条笔记',
      ).replaceAll('{count}', count.toString());
  String get notePurged => _t('notePurged', fallback: '已彻底删除');
  String get restoreAction => _t('restoreAction', fallback: '恢复');
  String get restoreFailedRetry =>
      _t('restoreFailedRetry', fallback: '恢复失败，请重试');
  String get deleteFailedRetry => _t('deleteFailedRetry', fallback: '删除失败，请重试');
  String deletedAtLabel(String time) =>
      _t('deletedAtLabel', fallback: '删除于 {time}').replaceAll('{time}', time);
  String get deletedAtUnknown => _t('deletedAtUnknown', fallback: '删除时间未知');
  String noteCharCount(int count) =>
      _t('noteCharCount', fallback: '共 {count} 字')
          .replaceAll('{count}', count.toString());
  String get untitledNote => _t('untitledNote', fallback: '无标题笔记');
  String get emptyTrashAction => _t('emptyTrashAction', fallback: '清空');
  String get recentlyDeletedNoDeleted =>
      _t('recentlyDeletedNoDeleted', fallback: '没有已删除的笔记');
  String recentlyDeletedWithCount(int count, int days) => _t(
        count == 1 ? 'recentlyDeletedWithCountOne' : 'recentlyDeletedWithCount',
        fallback: '{count} 条已删除笔记，可恢复或彻底删除（保留 {days} 天）',
      )
          .replaceAll('{count}', count.toString())
          .replaceAll('{days}', days.toString());

  // ===== 首页欢迎笔记 =====
  String get welcomeNoteContent => _t(
        'welcomeNoteContent',
        fallback: '小纸是一款本地优先的 Android 笔记应用。'
            '笔记、标签和附件都存在这台手机上，不需要账号，也不会自己联网。'
            '应用提供 Markdown 编辑、图片与视频、层级标签、提醒、搜索、WebDAV 备份、'
            '导入导出、系统分享、小组件和可选 AI 辅助等能力。'
            '（本条笔记在您正式使用后会自动删除）',
      );
  String get welcomeNoteHint => _t(
        'welcomeNoteHint',
        fallback: '这是示例笔记，创建第一条笔记后会自动消失',
      );
  String get noteComposerHint => _t('noteComposerHint', fallback: '记点什么…');

  // ===== 登录页校验与提示 =====
  String get usernameRequired =>
      _t('usernameRequired', fallback: '请填写用户名，不能为空');
  String get usernameTooShort =>
      _t('usernameTooShort', fallback: '用户名太短了，至少需要 2 个字符');
  String get passwordRequired => _t('passwordRequired', fallback: '请填写密码，不能为空');
  String get passwordTooShort =>
      _t('passwordTooShort', fallback: '密码太短了，至少需要 6 位');
  String get serverUrlRequired => _t(
        'serverUrlRequired',
        fallback: '请填写服务器地址，例如：https://demo.memos.app',
      );
  String get serverUrlInvalid => _t(
        'serverUrlInvalid',
        fallback: '地址格式不对，需要以 https:// 开头\n示例：https://demo.memos.app',
      );
  String get loginServerTips => _t(
        'loginServerTips',
        fallback: '✅ 支持常见 Memos 版本，并按检测结果选择接口\n'
            '🔒 建议使用 HTTPS，登录凭证会保存在系统安全存储中\n'
            '📱 登录并同步成功后，可在多个设备查看笔记',
      );
  String get loginHelpHint => _t(
        'loginHelpHint',
        fallback: '遇到问题？点右上角 ? 查看常见问题解答',
      );
  String get loginMoreQuestions =>
      _t('loginMoreQuestions', fallback: '还有其他问题？');
  String get loginViewHelpCenter =>
      _t('loginViewHelpCenter', fallback: '查看帮助中心');

  // ===== 笔记操作服务提示 =====
  String shareFailedDetail(Object error) =>
      _t('shareFailedDetail', fallback: '分享失败: {error}')
          .replaceAll('{error}', '$error');
  String get serverConfigMissing =>
      _t('serverConfigMissing', fallback: '未登录或服务器配置错误');
  String get localReviewUsed =>
      _t('localReviewUsed', fallback: 'AI暂不可用，已使用本地点评');
  String get localReview => _t('localReview', fallback: '本地点评');

  // ===== 相对时间 =====
  /// 相对时间文案（如「3 天前」），按当前语言输出。
  String relativeTime(DateTime dateTime) {
    final difference = DateTime.now().difference(dateTime);
    if (difference.inDays > 365) {
      return _t('relativeYearsAgo', fallback: '{count} 年前').replaceAll(
        '{count}',
        '${(difference.inDays / 365).floor()}',
      );
    }
    if (difference.inDays > 30) {
      return _t('relativeMonthsAgo', fallback: '{count} 个月前').replaceAll(
        '{count}',
        '${(difference.inDays / 30).floor()}',
      );
    }
    if (difference.inDays > 0) {
      return _t('relativeDaysAgo', fallback: '{count} 天前')
          .replaceAll('{count}', '${difference.inDays}');
    }
    if (difference.inHours > 0) {
      return _t('relativeHoursAgo', fallback: '{count} 小时前')
          .replaceAll('{count}', '${difference.inHours}');
    }
    if (difference.inMinutes > 0) {
      return _t('relativeMinutesAgo', fallback: '{count} 分钟前')
          .replaceAll('{count}', '${difference.inMinutes}');
    }
    return _t('relativeJustNow', fallback: '刚刚');
  }

  /// 相对时间的括号包裹（中文用全角括号，英文用半角）。
  String relativeTimeInParens(String value) =>
      _t('relativeTimeInParens', fallback: '（{value}）')
          .replaceAll('{value}', value);

  // ===== 拆成卡片（CARD-03）=====
  String get noteCardSplitTitle => _t('noteCardSplitTitle', fallback: '拆成卡片');
  String get noteCardSplitSourceLabel =>
      _t('noteCardSplitSourceLabel', fallback: '来源笔记');
  String get noteCardSplitSourceHint =>
      _t('noteCardSplitSourceHint', fallback: '要拆成卡片的正文');
  String noteCardSplitSendRange(int count) =>
      _t('noteCardSplitSendRange', fallback: '将发送 {count} 字')
          .replaceAll('{count}', count.toString());
  String get noteCardSplitKeepSource => _t(
        'noteCardSplitKeepSource',
        fallback: '原笔记不会被改动，卡片里会写上回链',
      );
  String noteCardSplitTooLong(int count) =>
      _t('noteCardSplitTooLong', fallback: '正文超过 {count} 字，请先选一段再生成')
          .replaceAll('{count}', count.toString());
  String get noteCardSplitPickRange =>
      _t('noteCardSplitPickRange', fallback: '选片段');
  String noteCardSplitRangeHint(int count) =>
      _t('noteCardSplitRangeHint', fallback: '只把这一段发出去，最多 {count} 字')
          .replaceAll('{count}', count.toString());
  String get noteCardSplitTakeStart =>
      _t('noteCardSplitTakeStart', fallback: '取开头');
  String get noteCardSplitTakeEnd =>
      _t('noteCardSplitTakeEnd', fallback: '取结尾');
  String get noteCardSplitUseRange =>
      _t('noteCardSplitUseRange', fallback: '用这一段');
  String get noteCardSplitCancel => _t('noteCardSplitCancel', fallback: '取消');
  String get noteCardSplitGenerate =>
      _t('noteCardSplitGenerate', fallback: '生成卡片草稿');
  String get noteCardSplitGenerating =>
      _t('noteCardSplitGenerating', fallback: '正在生成…');
  String get noteCardSplitSendNotice => _t(
        'noteCardSplitSendNotice',
        fallback: '点击后会把上面这段正文（或你选的那一段）发给已配置的 AI 服务',
      );
  String get noteCardSplitDraftsTitle => _t(
        'noteCardSplitDraftsTitle',
        fallback: '卡片草稿（勾选要保存的）',
      );
  String noteCardSplitDraftIndex(int index) =>
      _t('noteCardSplitDraftIndex', fallback: '卡片 {count}')
          .replaceAll('{count}', index.toString());
  String get noteCardSplitTitleHint =>
      _t('noteCardSplitTitleHint', fallback: '标题');
  String get noteCardSplitBodyHint =>
      _t('noteCardSplitBodyHint', fallback: '正文');
  String get noteCardSplitExcerptLabel =>
      _t('noteCardSplitExcerptLabel', fallback: '原文摘录');
  String noteCardSplitSave(int count) =>
      _t('noteCardSplitSave', fallback: '保存选中的 {count} 张')
          .replaceAll('{count}', count.toString());
  String noteCardSplitSavedCount(int count) =>
      _t('noteCardSplitSavedCount', fallback: '已保存 {count} 张卡片')
          .replaceAll('{count}', count.toString());
  String noteCardSplitInvalidSkipped(int count) =>
      _t('noteCardSplitInvalidSkipped', fallback: '{count} 张空白卡片没有保存')
          .replaceAll('{count}', count.toString());
  String get noteCardSplitNothingSelected =>
      _t('noteCardSplitNothingSelected', fallback: '还没有勾选要保存的卡片');
  String get noteCardSplitSourceMissing => _t(
        'noteCardSplitSourceMissing',
        fallback: '来源笔记已经不在了，没有写入任何卡片',
      );
  String noteCardSplitWriteFailed(int count) =>
      _t('noteCardSplitWriteFailed', fallback: '保存失败，已写入 {count} 张')
          .replaceAll('{count}', count.toString());
  String noteCardSplitReferenceFailed(int count) =>
      _t('noteCardSplitReferenceFailed', fallback: '{count} 张卡片的回链还没建好')
          .replaceAll('{count}', count.toString());
  String get noteCardSplitRetryReferences =>
      _t('noteCardSplitRetryReferences', fallback: '补建回链');
  String noteCardSplitReferencesRepaired(int count) => _t(
        'noteCardSplitReferencesRepaired',
        fallback: '已补好 {count} 张卡片的回链',
      ).replaceAll('{count}', count.toString());
  String get noteCardSplitReferenceRepairFailed => _t(
        'noteCardSplitReferenceRepairFailed',
        fallback: '回链还没补上，可以再试一次',
      );
  String get noteCardSplitRetry => _t('noteCardSplitRetry', fallback: '重试');
  String get noteCardSplitGoSettings =>
      _t('noteCardSplitGoSettings', fallback: '去设置');
  String get noteCardSplitErrorAiNotConfigured => _t(
        'noteCardSplitErrorAiNotConfigured',
        fallback: '还没有配置 AI 服务，去设置里填好之后再回来',
      );
  String get noteCardSplitErrorEmptySource =>
      _t('noteCardSplitErrorEmptySource', fallback: '先写点内容再生成');
  String get noteCardSplitErrorSourceTooLong => _t(
        'noteCardSplitErrorSourceTooLong',
        fallback: '正文太长了，请先选一段再生成',
      );
  String get noteCardSplitErrorNetwork =>
      _t('noteCardSplitErrorNetwork', fallback: '网络不通，稍后重试');
  String get noteCardSplitErrorInvalidOutput => _t(
        'noteCardSplitErrorInvalidOutput',
        fallback: 'AI 返回的内容读不出来，可以重试一次',
      );

  // ===== 启动锁 =====
  String get appLock => _t('appLock', fallback: '启动锁');
  String get appLockEntrySubtitle =>
      _t('appLockEntrySubtitle', fallback: '密码、图案或指纹');
  String get appLockDescription => _t(
        'appLockDescription',
        fallback: '打开小纸前先验证密码、图案或指纹',
      );
  String get appLockOn => _t('appLockOn', fallback: '已开启');
  String get appLockOff => _t('appLockOff', fallback: '未开启');
  String get appLockUnlockMethod => _t('appLockUnlockMethod', fallback: '解锁方式');
  String get appLockMethodPin => _t('appLockMethodPin', fallback: '6 位数字密码');
  String get appLockMethodPattern =>
      _t('appLockMethodPattern', fallback: '九点图案');
  String get appLockChangeCredential =>
      _t('appLockChangeCredential', fallback: '修改密码或图案');
  String get appLockBiometric => _t('appLockBiometric', fallback: '指纹解锁');
  String get appLockBiometricUnavailable => _t(
        'appLockBiometricUnavailable',
        fallback: '这台设备不支持指纹，或还没有录入',
      );
  String get appLockBiometricHint => _t(
        'appLockBiometricHint',
        fallback: '指纹失败时仍可用密码或图案',
      );
  String get appLockImmediate => _t('appLockImmediate', fallback: '立即锁定');
  String get appLockImmediateHint =>
      _t('appLockImmediateHint', fallback: '每次离开小纸，回来都要重新解锁');
  String get appLockSecurityNote => _t(
        'appLockSecurityNote',
        fallback: '启动锁挡的是 App 入口，不会加密本地笔记库。设备被 root、或存储文件被直接拿走，仍可能读到内容。',
      );
  String get appLockSetTitle => _t('appLockSetTitle', fallback: '设置启动锁');
  String get appLockChangeTitle => _t('appLockChangeTitle', fallback: '修改解锁方式');
  String get appLockSetupSubtitle =>
      _t('appLockSetupSubtitle', fallback: '设置后每次打开小纸都需要解锁');
  String get appLockEnterPin => _t('appLockEnterPin', fallback: '输入 6 位数字密码');
  String get appLockConfirmPin => _t('appLockConfirmPin', fallback: '再输入一次');
  String get appLockEnterPattern =>
      _t('appLockEnterPattern', fallback: '绘制解锁图案');
  String get appLockConfirmPattern =>
      _t('appLockConfirmPattern', fallback: '再绘制一次');
  String get appLockPatternHint =>
      _t('appLockPatternHint', fallback: '至少连接 4 个点');
  String get appLockPinMismatch => _t(
        'appLockPinMismatch',
        fallback: '两次密码不一致，请重新输入',
      );
  String get appLockPatternMismatch => _t(
        'appLockPatternMismatch',
        fallback: '两次图案不一致，请重新绘制',
      );
  String get appLockWrongPin => _t('appLockWrongPin', fallback: '密码不正确');
  String get appLockWrongPattern =>
      _t('appLockWrongPattern', fallback: '图案不正确');
  String get appLockWrongCurrent =>
      _t('appLockWrongCurrent', fallback: '当前密码或图案不正确');
  String get appLockTooManyAttempts => _t(
        'appLockTooManyAttempts',
        fallback: '尝试次数过多，请 %s 后再试',
      );
  String get appLockAttemptsLeft =>
      _t('appLockAttemptsLeft', fallback: '还可以尝试 %d 次');
  String get appLockPinProgress =>
      _t('appLockPinProgress', fallback: '密码已输入 %d / %s 位');
  String get appLockBiometricReason =>
      _t('appLockBiometricReason', fallback: '验证指纹以解锁小纸');
  String get appLockBiometricFailed =>
      _t('appLockBiometricFailed', fallback: '指纹没有通过，请重试');
  String get appLockBiometricFallback => _t(
        'appLockBiometricFallback',
        fallback: '指纹连续失败，请使用密码或图案',
      );
  String get appLockBiometricEnrollmentChanged => _t(
        'appLockBiometricEnrollmentChanged',
        fallback: '设备的指纹或人脸信息已变更，请用密码或图案解锁',
      );
  String get appLockUseBiometric => _t('appLockUseBiometric', fallback: '使用指纹');
  String get appLockEnterToContinue =>
      _t('appLockEnterToContinue', fallback: '输入密码继续');
  String get appLockDrawToContinue =>
      _t('appLockDrawToContinue', fallback: '绘制图案继续');
  String get appLockForgot => _t('appLockForgot', fallback: '忘记密码？');
  String get appLockForgotTitle =>
      _t('appLockForgotTitle', fallback: '启动锁无法找回');
  String get appLockForgotBody => _t(
        'appLockForgotBody',
        fallback:
            '密码和图案只保存在这台设备上，没有服务器可以帮你找回。如果确实想不起来，只能卸载重装并用备份恢复笔记；在此之前，本机笔记打不开。',
      );
  String get appLockTurnOff => _t('appLockTurnOff', fallback: '关闭启动锁');
  String get appLockEnableBiometricTitle => _t(
        'appLockEnableBiometricTitle',
        fallback: '开启指纹解锁？',
      );
  String get appLockEnableBiometricBody => _t(
        'appLockEnableBiometricBody',
        fallback: '设置完成后可以用指纹快速解锁；指纹失败 3 次会回到密码或图案。',
      );
  String get appLockLater => _t('appLockLater', fallback: '以后再说');
  String get appLockEnable => _t('appLockEnable', fallback: '开启');
  String get appLockDone => _t('appLockDone', fallback: '完成');
  String get appLockLockedTitle => _t('appLockLockedTitle', fallback: '小纸已上锁');
  String get appLockLockedSubtitle =>
      _t('appLockLockedSubtitle', fallback: '你的笔记只有你能打开');
  String get appLockSaveFailed => _t('appLockSaveFailed', fallback: '保存失败，请重试');
  String get appLockLoadFailed => _t(
        'appLockLoadFailed',
        fallback: '启动锁记录读取失败，已保持锁定',
      );
  String get appLockRetry => _t('appLockRetry', fallback: '重试');
  String get appLockVerifyFailed =>
      _t('appLockVerifyFailed', fallback: '验证失败，请重试');
  String get appLockBiometricReenable => _t(
        'appLockBiometricReenable',
        fallback: '密码已更换，指纹解锁已关闭，可在安全设置里重新开启。',
      );
  String get appLockVerifyTitle => _t('appLockVerifyTitle', fallback: '验证身份');
  String get appLockBack => _t('appLockBack', fallback: '返回');
  String get appLockDelete => _t('appLockDelete', fallback: '删除');
  String get appLockPatternTooShort =>
      _t('appLockPatternTooShort', fallback: '至少连接 4 个点');
  String get appLockSettingUp => _t('appLockSettingUp', fallback: '正在保存…');
  String get appLockVerifying => _t('appLockVerifying', fallback: '正在验证…');
  String get appLockBetaWarning => _t(
        'appLockBetaWarning',
        fallback: '当前功能还在测试阶段，开启此功能请启用数据备份。',
      );

  // ===== 年终来信 =====
  String annualLetterEntryLabel(int year) => _t(
        'annualLetterEntryLabel',
        fallback: '$year 年终来信',
      ).replaceAll('{year}', '$year');
  String get annualLetterHeadline => _t(
        'annualLetterHeadline',
        fallback: '这一年，你的笔记能告诉你什么？',
      );
  String annualLetterTitle(int year) => _t(
        'annualLetterTitle',
        fallback: '$year 的一封信',
      ).replaceAll('{year}', '$year');
  String annualLetterFullYear(int year) => _t(
        'annualLetterFullYear',
        fallback: '$year 全年',
      ).replaceAll('{year}', '$year');
  String get annualLetterSwitchAllTime => _t(
        'annualLetterSwitchAllTime',
        fallback: '切换为「全部时间」',
      );
  String annualLetterOpenButton(int year) => _t(
        'annualLetterOpenButton',
        fallback: '拆开 $year 年的一封信',
      ).replaceAll('{year}', '$year');
  String get annualLetterCopyExternal => _t(
        'annualLetterCopyExternal',
        fallback: '复制提示词 + 笔记，发给外部 AI',
      );
  String get annualLetterCopyExternalPrimary => _t(
        'annualLetterCopyExternalPrimary',
        fallback: '复制提示词 + 笔记，发给常用 AI',
      );
  String get annualLetterOpenAiSettings => _t(
        'annualLetterOpenAiSettings',
        fallback: '或配置内置 AI 直接在 App 内生成',
      );
  String annualLetterQuotePreview(int year) => _t(
        'annualLetterQuotePreview',
        fallback:
            '「$year年快要结束了，请给我写一封信吧。我们已经认识了很久，这一年里，你也见过许多不同状态下的我……请不要局限于我们最近的聊天，尽可能回顾这一年来你所认识的我。至于写什么、怎么写、写多长，都由你决定。」',
      ).replaceAll('{year}', '$year');
  String annualLetterSubtitleLoading(String range, int year) => _t(
        'annualLetterSubtitleLoading',
        fallback: '准备重读你 $range 的笔记（不含图片），为你写一封真正属于 $year 年的信。',
      ).replaceAll('{range}', range).replaceAll('{year}', '$year');
  String annualLetterSubtitleReady(String range, int count, int year) => _t(
        'annualLetterSubtitleReady',
        fallback:
            '已准备好本机 $range 的 $count 条笔记（不含图片），跨时段回顾后，为你写一封真正属于 $year 年的信。',
      )
          .replaceAll('{range}', range)
          .replaceAll('{count}', '$count')
          .replaceAll('{year}', '$year');
  String annualLetterSubtitleReadyCapped(
    String range,
    int selected,
    int total,
    int year,
  ) =>
      _t(
        'annualLetterSubtitleReadyCapped',
        fallback:
            '已准备好本机 $range 的 $selected 条笔记（共 $total 条，上限 $selected 条，不含图片），跨时段回顾后，为你写一封真正属于 $year 年的信。',
      )
          .replaceAll('{range}', range)
          .replaceAll('{selected}', '$selected')
          .replaceAll('{total}', '$total')
          .replaceAll('{year}', '$year');
  String annualLetterSubtitleEmpty(String range) => _t(
        'annualLetterSubtitleEmpty',
        fallback: '本机 $range 还没有笔记，可以先切换为「全部时间」再拆开这封信。',
      ).replaceAll('{range}', range);
  String get annualLetterSubtitleEmptyAll => _t(
        'annualLetterSubtitleEmptyAll',
        fallback: '本机还没有可用笔记，先随手写下几条记录，再来拆开这封信吧。',
      );
  String annualLetterWriting(int year) => _t(
        'annualLetterWriting',
        fallback: '正在重读你 $year 年的笔记，为你写信…',
      ).replaceAll('{year}', '$year');
  String get annualLetterFollowUpHint => _t(
        'annualLetterFollowUpHint',
        fallback: '读完信后，想接着聊点什么…',
      );
  String get annualLetterSaveAsNote => _t(
        'annualLetterSaveAsNote',
        fallback: '存为笔记',
      );
  String get annualLetterSavedAsNote => _t(
        'annualLetterSavedAsNote',
        fallback: '已存为笔记',
      );
  String annualLetterSaveSuccess(int year) => _t(
        'annualLetterSaveSuccess',
        fallback: '已存为笔记，并打上 #$year年终来信',
      ).replaceAll('{year}', '$year');
  String get annualLetterSaveFailed => _t(
        'annualLetterSaveFailed',
        fallback: '保存笔记失败，请稍后重试',
      );
  String get annualLetterCopyEmptyWarning => _t(
        'annualLetterCopyEmptyWarning',
        fallback: '当前范围内还没有可用的文字笔记，可先在右上角切换时间范围。',
      );
  String annualLetterCopySuccess(int count) => _t(
        'annualLetterCopySuccess',
        fallback: '已复制写信提示词与 $count 条笔记，去粘贴给常用 AI 吧',
      ).replaceAll('{count}', '$count');
  String annualLetterHideDialogTitle(int year) => _t(
        'annualLetterHideDialogTitle',
        fallback: '隐藏「$year 年终来信」入口？',
      ).replaceAll('{year}', '$year');
  String get annualLetterHideDialogMessage => _t(
        'annualLetterHideDialogMessage',
        fallback: '隐藏后，可随时在「设置 → 实验室」中重新开启。',
      );
  String get annualLetterHideConfirm => _t(
        'annualLetterHideConfirm',
        fallback: '隐藏',
      );
  String get annualLetterHiddenNotice => _t(
        'annualLetterHiddenNotice',
        fallback: '已隐藏入口，可在「设置 → 实验室」重新打开',
      );
  String get annualLetterLabSubtitle => _t(
        'annualLetterLabSubtitle',
        fallback: '每年 12 月 15 日至次年 1 月 15 日自动展示，手动开关后不受日期限制（长按首页礼盒可隐藏）',
      );
  String get annualLetterExportExternal => _t(
        'annualLetterExportExternal',
        fallback: '导出提示词 + 笔记文件，发给外部 AI',
      );
  String get annualLetterExportExternalPrimary => _t(
        'annualLetterExportExternalPrimary',
        fallback: '导出提示词 + 笔记文件，发给常用 AI',
      );
  String annualLetterExportSuccess(int count) => _t(
        'annualLetterExportSuccess',
        fallback: '已导出提示词与 $count 条笔记，可发给常用 AI',
      ).replaceAll('{count}', '$count');
  String get annualLetterExportFailed => _t(
        'annualLetterExportFailed',
        fallback: '导出文件失败，请稍后重试',
      );
  String get annualLetterExcludeWeReadTitle => _t(
        'annualLetterExcludeWeReadTitle',
        fallback: '排除微信读书同步笔记',
      );
  String get annualLetterExcludeWeReadSubtitle => _t(
        'annualLetterExcludeWeReadSubtitle',
        fallback: '默认不纳入从实验室「微信读书同步」导入的划线、想法与档案',
      );

  // ===== MCP 服务 =====
  String get mcpService => _t('mcpService', fallback: 'MCP 服务');
  String get mcpServiceSubtitle => _t(
        'mcpServiceSubtitle',
        fallback: '在本机提供 MCP 接口，让外部 AI 检索笔记、认知地图与六视角洞察',
      );
  String get mcpDesktopIntro => _t(
        'mcpDesktopIntro',
        fallback:
            '在本机 127.0.0.1 启动 MCP 服务，供 Cursor、Claude Desktop、Antigravity 等外部 AI 客户端安全访问你的笔记与认知地图。',
      );
  String get mcpDesktopOnlyNotice => _t(
        'mcpDesktopOnlyNotice',
        fallback: 'MCP 本地服务仅支持 Windows 桌面端；手机端通过 WebDAV 同步与桌面端共享笔记',
      );
  String get mcpSectionService => _t('mcpSectionService', fallback: '服务');
  String get mcpEnableService => _t('mcpEnableService', fallback: '启用 MCP 服务');
  String get mcpEnableServiceSubtitle => _t(
        'mcpEnableServiceSubtitle',
        fallback: '仅监听本机回环地址，不会向局域网或公网开放',
      );
  String get mcpUnsupportedPlatform => _t(
        'mcpUnsupportedPlatform',
        fallback: '当前平台不支持启动本地 MCP 服务',
      );
  String get mcpCurrentStatus => _t('mcpCurrentStatus', fallback: '当前状态');
  String get mcpStatusRunning => _t('mcpStatusRunning', fallback: '运行中');
  String get mcpStatusStopped => _t('mcpStatusStopped', fallback: '已停止');
  String get mcpStatusNotStarted => _t('mcpStatusNotStarted', fallback: '未启动');
  String mcpStatusEndpointTapToCopy(String url) => _t(
        'mcpStatusEndpointTapToCopy',
        fallback: '$url（点击复制）',
      ).replaceAll('{url}', url);
  String get mcpCopiedEndpoint => _t('mcpCopiedEndpoint', fallback: '已复制服务地址');
  String get mcpAutoStart => _t('mcpAutoStart', fallback: '随桌面端自动启动');
  String get mcpAutoStartSubtitle => _t(
        'mcpAutoStartSubtitle',
        fallback: '启动 Windows 桌面端时自动拉起已启用的 MCP 服务',
      );
  String get mcpListenPort => _t('mcpListenPort', fallback: '本地监听端口');
  String get mcpListenPortRunningSubtitle => _t(
        'mcpListenPortRunningSubtitle',
        fallback: '修改端口后将自动重启服务',
      );
  String mcpListenPortStoppedSubtitle(
    int defaultPort,
    int minPort,
    int maxPort,
  ) =>
      _t(
        'mcpListenPortStoppedSubtitle',
        fallback: '默认 $defaultPort，范围 $minPort–$maxPort',
      )
          .replaceAll('{defaultPort}', '$defaultPort')
          .replaceAll('{minPort}', '$minPort')
          .replaceAll('{maxPort}', '$maxPort');
  String get mcpSectionSecurity => _t('mcpSectionSecurity', fallback: '安全与隐私');
  String get mcpAllowWrite => _t('mcpAllowWrite', fallback: '允许 AI 写入');
  String get mcpAllowWriteSubtitle => _t(
        'mcpAllowWriteSubtitle',
        fallback: '默认只读；开启后支持新建/追加/局部替换/待办勾选与保存洞察报告，修改前自动保存编辑历史快照，不开放删除',
      );
  String get mcpNotifyOnWrite =>
      _t('mcpNotifyOnWrite', fallback: 'AI 写入时发送桌面通知');
  String get mcpNotifyOnWriteSubtitle => _t(
        'mcpNotifyOnWriteSubtitle',
        fallback: '外部 AI 新建、修改笔记或保存洞察报告时弹出桌面通知',
      );
  String get mcpRequireUnlocked =>
      _t('mcpRequireUnlocked', fallback: '启动锁锁定时拒绝访问');
  String get mcpRequireUnlockedSubtitle => _t(
        'mcpRequireUnlockedSubtitle',
        fallback: '当应用处于锁定状态时，拒绝所有 MCP 请求',
      );
  String get mcpMaskSensitiveData =>
      _t('mcpMaskSensitiveData', fallback: '敏感凭据自动脱敏');
  String get mcpMaskSensitiveDataSubtitle => _t(
        'mcpMaskSensitiveDataSubtitle',
        fallback: '返回内容前自动隐藏疑似 API Key、密码与令牌',
      );
  String get mcpExcludedTags => _t('mcpExcludedTags', fallback: '排除隐私标签');
  String get mcpExcludedTagsSubtitle => _t(
        'mcpExcludedTagsSubtitle',
        fallback: '带有这些标签的笔记不会暴露给外部 AI 客户端',
      );
  String get mcpExcludedTagsNone => _t('mcpExcludedTagsNone', fallback: '无');
  String mcpExcludedTagsMore(String preview, int count) => _t(
        'mcpExcludedTagsMore',
        fallback: '$preview 等 $count 个',
      ).replaceAll('{preview}', preview).replaceAll('{count}', '$count');
  String get mcpBearerToken =>
      _t('mcpBearerToken', fallback: '访问令牌（Bearer Token）');
  String get mcpBearerTokenSubtitle => _t(
        'mcpBearerTokenSubtitle',
        fallback: '点击可复制或重新生成令牌',
      );
  String get mcpTokenNotGenerated =>
      _t('mcpTokenNotGenerated', fallback: '未生成');
  String get mcpSectionClients =>
      _t('mcpSectionClients', fallback: '接入外部 AI 客户端');
  String get mcpCopyHttpConfig =>
      _t('mcpCopyHttpConfig', fallback: '复制 Streamable HTTP 配置 JSON');
  String get mcpCopyHttpConfigSubtitle => _t(
        'mcpCopyHttpConfigSubtitle',
        fallback: '适用于 Cursor、Antigravity 等原生支持 HTTP MCP 的客户端',
      );
  String get mcpCopiedHttpConfig =>
      _t('mcpCopiedHttpConfig', fallback: '已复制 Streamable HTTP 配置 JSON');
  String get mcpCopyStdioConfig =>
      _t('mcpCopyStdioConfig', fallback: '复制 stdio 桥接配置 JSON');
  String get mcpCopyStdioConfigSubtitle => _t(
        'mcpCopyStdioConfigSubtitle',
        fallback: '适用于 Claude Desktop 等仅支持 stdio 的客户端',
      );
  String get mcpCopiedStdioConfig =>
      _t('mcpCopiedStdioConfig', fallback: '已复制 stdio 桥接配置 JSON');
  String get mcpCopySkill => _t('mcpCopySkill', fallback: '一键复制配套 SKILL.md');
  String get mcpCopySkillSubtitle => _t(
        'mcpCopySkillSubtitle',
        fallback: '复制配套技能说明，方便导入 Claude Code / Cursor / Antigravity',
      );
  String get mcpCopiedSkill => _t('mcpCopiedSkill', fallback: '已复制 SKILL.md');
  String mcpCopiedSkillWithPath(String path) => _t(
        'mcpCopiedSkillWithPath',
        fallback: '已复制 SKILL.md（文件位置：$path）',
      ).replaceAll('{path}', path);
  String get mcpSectionAuditLog => _t('mcpSectionAuditLog', fallback: '最近调用记录');
  String mcpAuditLogCount(int count) => _t(
        'mcpAuditLogCount',
        fallback: '最近 $count 条',
      ).replaceAll('{count}', '$count');
  String get mcpAuditLogEmpty => _t('mcpAuditLogEmpty', fallback: '暂无调用记录');
  String get mcpAuditLogEmptySubtitle => _t(
        'mcpAuditLogEmptySubtitle',
        fallback: '外部客户端访问 MCP 工具后，最近的调用日志会显示在这里',
      );
  String get mcpClearAuditLog => _t('mcpClearAuditLog', fallback: '清空日志');
  String get mcpAuditLogCleared =>
      _t('mcpAuditLogCleared', fallback: '已清空 MCP 调用日志');
  String mcpOperationFailed(String error) => _t(
        'mcpOperationFailed',
        fallback: '操作失败：$error',
      ).replaceAll('{error}', error);
  String mcpPortFieldLabel(int minPort, int maxPort) => _t(
        'mcpPortFieldLabel',
        fallback: '端口号（$minPort–$maxPort）',
      ).replaceAll('{minPort}', '$minPort').replaceAll('{maxPort}', '$maxPort');
  String mcpPortInvalid(int minPort, int maxPort) => _t(
        'mcpPortInvalid',
        fallback: '请输入 $minPort 到 $maxPort 之间的整数',
      ).replaceAll('{minPort}', '$minPort').replaceAll('{maxPort}', '$maxPort');
  String mcpPortUpdated(int port) => _t(
        'mcpPortUpdated',
        fallback: '监听端口已更新为 $port',
      ).replaceAll('{port}', '$port');
  String get mcpExcludedTagsHint => _t(
        'mcpExcludedTagsHint',
        fallback: '使用逗号或换行分隔标签名，可不带 # 号',
      );
  String get mcpExcludedTagsPlaceholder => _t(
        'mcpExcludedTagsPlaceholder',
        fallback: '例如：私密, 密码, 账单',
      );
  String get mcpExcludedTagsCleared =>
      _t('mcpExcludedTagsCleared', fallback: '已清空排除标签');
  String mcpExcludedTagsUpdated(int count) => _t(
        'mcpExcludedTagsUpdated',
        fallback: '已更新排除标签（$count 个）',
      ).replaceAll('{count}', '$count');
  String get mcpTokenShow => _t('mcpTokenShow', fallback: '显示令牌');
  String get mcpTokenHide => _t('mcpTokenHide', fallback: '隐藏令牌');
  String get mcpTokenCopy => _t('mcpTokenCopy', fallback: '复制 Token');
  String get mcpTokenCopied =>
      _t('mcpTokenCopied', fallback: '已复制 Bearer Token');
  String get mcpTokenRegenerate =>
      _t('mcpTokenRegenerate', fallback: '重新生成 Token');
  String get mcpTokenRegenerateTitle =>
      _t('mcpTokenRegenerateTitle', fallback: '重新生成访问令牌');
  String get mcpTokenRegenerateMessage => _t(
        'mcpTokenRegenerateMessage',
        fallback: '重新生成后，旧令牌将立即失效，已连接的外部 AI 客户端需要更新配置才能继续访问。确定继续吗？',
      );
  String get mcpTokenRegenerated =>
      _t('mcpTokenRegenerated', fallback: '已重新生成 Bearer Token');
  String mcpTokenRegenerateFailed(String error) => _t(
        'mcpTokenRegenerateFailed',
        fallback: '重新生成失败：$error',
      ).replaceAll('{error}', error);
  String get mcpTestConnection => _t('mcpTestConnection', fallback: '测试连接');
  String get mcpTestConnectionSubtitle => _t(
        'mcpTestConnectionSubtitle',
        fallback: '检查本地 /health 与 tools/list 接口连通性',
      );
  String get mcpIncludedTags => _t('mcpIncludedTags', fallback: '仅允许指定标签（白名单）');
  String get mcpIncludedTagsEmpty => _t(
        'mcpIncludedTagsEmpty',
        fallback: '未启用（允许全部非排除标签）',
      );
  String get mcpIncludedTagsHint => _t(
        'mcpIncludedTagsHint',
        fallback: '使用逗号或换行分隔标签名，留空表示不启用白名单',
      );
  String get mcpAutoWriteClaude =>
      _t('mcpAutoWriteClaude', fallback: '一键写入 Claude Desktop 配置');
  String get mcpAutoWriteCursor =>
      _t('mcpAutoWriteCursor', fallback: '一键写入 Cursor 配置');
  String mcpClientConfigured(String path) => _t(
        'mcpClientConfigured',
        fallback: '已配置 · $path',
      ).replaceAll('{path}', path);
  String mcpClientNotConfigured(String path) => _t(
        'mcpClientNotConfigured',
        fallback: '未配置 · $path',
      ).replaceAll('{path}', path);
  String mcpClientPreviewTitle(String client) => _t(
        'mcpClientPreviewTitle',
        fallback: '预览 $client 配置',
      ).replaceAll('{client}', client);
  String get mcpClientConfirmWrite =>
      _t('mcpClientConfirmWrite', fallback: '写入配置');
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizationsSimple> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => ['zh', 'en'].contains(locale.languageCode);

  @override
  Future<AppLocalizationsSimple> load(Locale locale) async =>
      AppLocalizationsSimple(locale);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}
