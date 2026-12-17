import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/imported_interface_font.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/font_download_screen.dart';
import 'package:inkpaper/screens/sidebar_customization_screen.dart';
import 'package:inkpaper/services/font_pack_service.dart';
import 'package:inkpaper/services/interface_font_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class PreferencesScreen extends StatelessWidget {
  const PreferencesScreen({super.key, this.prepareFont});

  final Future<void> Function(String)? prepareFont;

  Future<void> _prepareFont(BuildContext context, String id) async {
    final customPreparation = prepareFont;
    if (customPreparation != null) {
      return customPreparation(id);
    }
    final service = FontPackService.instance;
    final pack = await service.find(id);
    if (pack == null) {
      return InterfaceFontService.instance.prepare(id);
    }
    if (await service.prepare(pack)) {
      return;
    }
    if (!context.mounted || !await showFontDownloads(context, pack: pack)) {
      throw const FormatException('Font download cancelled');
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AppProvider>();
    final config = provider.appConfig;
    final l10n = AppLocalizationsSimple.of(context);
    final theme = Theme.of(context);
    final hiddenCount = provider.hiddenHomeTags.length;
    final isEnglish = l10n?.locale.languageCode == 'en';

    final themes = {
      AppConfig.THEME_SYSTEM: l10n?.themeSystem ?? '跟随系统',
      AppConfig.THEME_LIGHT: l10n?.themeLight ?? '纸白',
      AppConfig.THEME_DARK: l10n?.themeDark ?? '幽谷',
    };
    final sizes = {
      AppConfig.FONT_SCALE_MINI: l10n?.fontSizeMini ?? '极小',
      AppConfig.FONT_SCALE_SMALL: l10n?.fontSizeSmall ?? '小',
      AppConfig.FONT_SCALE_NORMAL: l10n?.fontSizeNormal ?? '标准',
      AppConfig.FONT_SCALE_LARGE: l10n?.fontSizeLarge ?? '大',
      AppConfig.FONT_SCALE_XLARGE: l10n?.fontSizeXLarge ?? '特大',
    };
    final bodyFonts = {
      NoteBodyFont.followInterface: l10n?.noteBodyFontFollowInterface ?? '跟随界面',
      NoteBodyFont.sourceHanSerif: l10n?.noteBodyFontSerif ?? '思源宋体 · 书页',
      NoteBodyFont.sourceHanSans: l10n?.noteBodyFontSans ?? '思源黑体',
      NoteBodyFont.lxgwWenKai: l10n?.noteBodyFontWenKai ?? '霞鹜文楷（轻便版）',
    };
    final systemFontLabel = l10n?.fontFamilyDefault ?? '系统默认';
    final isApple = theme.platform == TargetPlatform.iOS ||
        theme.platform == TargetPlatform.macOS;
    final interfaceFonts = {
      AppConfig.FONT_FAMILY_DEFAULT:
          isApple ? '$systemFontLabel · SF Pro' : systemFontLabel,
      AppConfig.FONT_FAMILY_NOTO_SANS: l10n?.fontFamilyNotoSans ?? '系统黑体',
      AppConfig.FONT_FAMILY_NOTO_SERIF: l10n?.fontFamilyNotoSerif ?? '系统宋体',
      for (final entry in bodyFonts.entries)
        if (entry.key.family case final family?) family: entry.value,
    };
    final languages = {
      for (final locale in [
        AppConfig.LOCALE_SYSTEM,
        AppConfig.LOCALE_ZH_CN,
        AppConfig.LOCALE_EN_US,
      ])
        locale: _getLanguageName(locale, l10n),
    };

    String refreshLabel(int minutes) {
      if (minutes < 60) {
        return isEnglish ? '$minutes min' : '$minutes 分钟';
      }
      final hours = minutes ~/ 60;
      return isEnglish ? '$hours hr' : '$hours 小时';
    }

    final ranges = {
      30: isEnglish ? 'Past 30 days' : '近 30 天',
      90: isEnglish ? 'Past 90 days' : '近 90 天',
      180: isEnglish ? 'Past 6 months' : '近半年',
      365: isEnglish ? 'Past year' : '近一年',
      0: isEnglish ? 'All notes' : '全部',
    };

    return SettingsScaffold(
      title: l10n?.preferences ?? '偏好设置',
      children: [
        SettingsSection(
          title: l10n?.appearance ?? '外观',
          children: [
            _choice(
              context,
              glyph: SettingsGlyph.theme,
              title: l10n?.themeSelection ?? '主题选择',
              options: themes,
              selected: config.themeSelection,
              currentLabel: themes[config.themeSelection] ??
                  themes[AppConfig.THEME_SYSTEM],
              onSelected: provider.setThemeSelection,
            ),
            _choice(
              context,
              glyph: SettingsGlyph.textSize,
              title: l10n?.fontSize ?? '字体大小',
              options: sizes,
              selected: config.fontScale,
              currentLabel:
                  sizes[config.fontScale] ?? sizes[AppConfig.FONT_SCALE_NORMAL],
              preview: (scale) => Text(
                l10n?.noteBodyFontSample.trim() ?? '把今天的想法写下来。',
                style: TextStyle(fontSize: 16 * scale),
              ),
              onSelected: (scale) => provider.updateConfig(
                provider.appConfig.copyWith(fontScale: scale),
              ),
            ),
            _choice(
              context,
              glyph: SettingsGlyph.typeface,
              title: l10n?.fontFamily ?? '界面字体',
              options: interfaceFonts,
              selected: config.fontFamily,
              currentLabel: interfaceFonts[config.fontFamily] ??
                  ImportedInterfaceFont.parse(config.fontFamily)?.name ??
                  interfaceFonts[AppConfig.FONT_FAMILY_DEFAULT],
              preview: (font) => _fontPreview(
                context,
                l10n,
                AppTheme.getFontStyle(font)?.fontFamily,
                system: font == AppConfig.FONT_FAMILY_DEFAULT,
              ),
              loadOptions: _loadImportedFonts,
              importOption: _pickFont,
              prepare: (font) => _prepareFont(context, font),
              onSelected: (font) => provider.updateConfig(
                provider.appConfig.copyWith(fontFamily: font),
              ),
            ),
            _choice(
              context,
              glyph: SettingsGlyph.paragraph,
              title: l10n?.noteBodyFont ?? '笔记正文字体',
              options: {
                for (final entry in bodyFonts.entries)
                  entry.key.name: entry.value,
              },
              selected: config.noteBodyFontSelection,
              currentLabel: config.importedNoteBodyFont?.name,
              preview: (font) => _fontPreview(
                context,
                l10n,
                ImportedInterfaceFont.parse(font)?.family ??
                    NoteBodyFont.fromJson(font).family,
              ),
              loadOptions: _loadImportedFonts,
              importOption: _pickFont,
              prepare: (font) => _prepareFont(context, font),
              onSelected: (font) => provider.updateConfig(
                provider.appConfig.copyWith(
                  noteBodyFont: NoteBodyFont.fromJson(font),
                  importedNoteBodyFont: ImportedInterfaceFont.parse(font),
                ),
              ),
            ),
            SettingsRow(
              glyph: SettingsGlyph.download,
              title: '下载字体',
              subtitle: '管理离线字体与下载来源',
              onTap: () => showFontDownloads(context),
            ),
            _choice(
              context,
              glyph: SettingsGlyph.language,
              title: l10n?.language ?? '语言选择',
              options: languages,
              selected: config.locale,
              currentLabel: _getLanguageName(config.locale, l10n),
              onSelected: provider.setLocale,
            ),
            SettingsRow(
              glyph: SettingsGlyph.sidebar,
              title: l10n?.sidebarCustomization ?? '侧边栏',
              subtitle: l10n?.adjustMenuDisplay ?? '调整菜单显示与排序',
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => const SidebarCustomizationScreen(),
                ),
              ),
            ),
          ],
        ),
        SettingsSection(
          title: l10n?.home ?? '首页',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.filter,
              title: isEnglish ? 'Hidden tags' : '首页标签屏蔽',
              subtitle: isEnglish
                  ? 'Hide notes with these tags from Home'
                  : '带这些标签的笔记不在首页显示',
              value: isEnglish
                  ? (hiddenCount == 0 ? 'None' : '$hiddenCount')
                  : (hiddenCount == 0 ? '未设置' : '$hiddenCount 个'),
              onTap: () => context.push('/preferences/home-tag-filter'),
            ),
          ],
        ),
        SettingsSection(
          title: isEnglish ? 'Home screen widget' : '桌面小组件',
          children: [
            _choice(
              context,
              glyph: SettingsGlyph.clock,
              title: l10n?.reviewWidgetRefreshTitle ?? '随机回顾刷新',
              description:
                  l10n?.reviewWidgetRefreshSubtitle ?? '控制随机回顾小组件多久换一条内容',
              options: {
                for (final minutes in [15, 30, 60, 180, 360, 720])
                  minutes: refreshLabel(minutes),
              },
              selected: config.widgetReviewRefreshIntervalMinutes,
              currentLabel: refreshLabel(
                config.widgetReviewRefreshIntervalMinutes,
              ),
              onSelected: (minutes) async {
                await provider.updateConfig(
                  provider.appConfig.copyWith(
                    widgetReviewRefreshIntervalMinutes: minutes,
                  ),
                );
                provider.refreshWidgetSnapshotNow();
              },
            ),
            _choice(
              context,
              glyph: SettingsGlyph.history,
              title: l10n?.reviewWidgetRangeTitle ?? '随机回顾范围',
              description:
                  l10n?.reviewWidgetRangeSubtitle ?? '控制小组件优先从多久以前的笔记里抽取',
              options: ranges,
              selected: config.widgetReviewRangeDays,
              currentLabel: ranges[config.widgetReviewRangeDays] ??
                  (isEnglish
                      ? '${config.widgetReviewRangeDays} days'
                      : '${config.widgetReviewRangeDays} 天'),
              onSelected: (days) async {
                await provider.updateConfig(
                  provider.appConfig.copyWith(widgetReviewRangeDays: days),
                );
                provider.refreshWidgetSnapshotNow();
              },
            ),
          ],
        ),
        SettingsSection(
          title: l10n?.other ?? '其他',
          children: [
            SettingsSwitchRow(
              glyph: SettingsGlyph.editNote,
              title: l10n?.autoShowEditor ?? '启动自动弹出编辑框',
              subtitle: l10n?.autoShowEditorDesc ?? '打开应用时自动弹出笔记编辑框，快速记录灵感',
              value: config.autoShowEditorOnLaunch,
              onChanged: (enabled) async {
                await provider.updateConfig(
                  provider.appConfig.copyWith(autoShowEditorOnLaunch: enabled),
                );
                if (context.mounted) {
                  SnackBarUtils.showSuccess(
                    context,
                    enabled
                        ? l10n?.autoShowEditorEnabled ?? '已开启启动自动弹出编辑框'
                        : l10n?.autoShowEditorDisabled ?? '已关闭启动自动弹出编辑框',
                  );
                }
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _fontPreview(
    BuildContext context,
    AppLocalizationsSimple? l10n,
    String? family, {
    bool system = false,
  }) =>
      Text.rich(
        TextSpan(
          text: l10n?.noteBodyFontSample ?? '把今天的想法写下来。\n',
          children: [
            TextSpan(
              text: l10n?.noteBodyFontSampleBold ?? '这是加粗后的文字。',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
        style: TextStyle(
          inherit: !system,
          fontFamily: family,
          fontSize: 16,
          height: 1.6,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      );

  Future<Map<String, String>> _loadImportedFonts() async => {
        for (final font in await InterfaceFontService.instance.list())
          font.id: font.name,
      };

  Future<MapEntry<String, String>?> _pickFont() async {
    final result = await FilePicker.platform.pickFiles();
    if (result == null) {
      return null;
    }
    final picked = result.files.single;
    final path = picked.path;
    if (path == null) {
      throw const FileSystemException('Font path unavailable');
    }
    final font = await InterfaceFontService.instance.importFile(
      File(path),
      picked.name,
    );
    return MapEntry(font.id, font.name);
  }

  Widget _choice<T>(
    BuildContext context, {
    required SettingsGlyph glyph,
    required String title,
    required Map<T, String> options,
    required T selected,
    required Future<void> Function(T) onSelected,
    String? currentLabel,
    String? description,
    Widget Function(T)? preview,
    Future<Map<T, String>> Function()? loadOptions,
    Future<MapEntry<T, String>?> Function()? importOption,
    Future<void> Function(T)? prepare,
  }) {
    return SettingsRow(
      glyph: glyph,
      title: title,
      subtitle: currentLabel ?? options[selected],
      onTap: () async {
        final availableOptions = {...options};
        final l10n = AppLocalizationsSimple.of(context);
        final unavailable = l10n?.interfaceFontUnavailable ?? '无法打开这个字体文件。';
        String? error;
        var shouldLoadOptions = loadOptions != null;
        var draft = selected;
        var busy = false;
        // 用结果包裹值，区分取消弹窗和选择「跟随系统」的 null。
        final choice = await showDialog<({T value})>(
          context: context,
          builder: (dialogContext) => StatefulBuilder(
            builder: (context, setDialogState) {
              if (shouldLoadOptions) {
                shouldLoadOptions = false;
                unawaited(
                  Future.microtask(() async {
                    try {
                      final imported = await loadOptions!();
                      if (context.mounted) {
                        setDialogState(() => availableOptions.addAll(imported));
                      }
                    } on Object {
                      if (context.mounted) {
                        setDialogState(() => error ??= unavailable);
                      }
                    }
                  }),
                );
              }
              final theme = Theme.of(context);
              final colors = theme.colorScheme;
              final accent = theme.brightness == Brightness.dark
                  ? colors.secondary
                  : colors.primary;
              final l10n = AppLocalizationsSimple.of(context);
              return AlertDialog(
                title: Text(title),
                scrollable: true,
                contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (description != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
                        child: Text(
                          description,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    for (final entry in availableOptions.entries)
                      ListTile(
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        title: Text(entry.value),
                        selected: draft == entry.key,
                        selectedColor: accent,
                        selectedTileColor: accent.withValues(alpha: 0.12),
                        trailing: draft == entry.key
                            ? SettingsIcon(
                                SettingsGlyph.check,
                                size: 18,
                                color: accent,
                              )
                            : null,
                        onTap: busy
                            ? null
                            : () async {
                                if (prepare == null) {
                                  setDialogState(() => draft = entry.key);
                                  return;
                                }
                                setDialogState(() {
                                  busy = true;
                                  error = null;
                                });
                                try {
                                  await prepare(entry.key);
                                  draft = entry.key;
                                } on Object {
                                  error = unavailable;
                                } finally {
                                  if (context.mounted) {
                                    setDialogState(() => busy = false);
                                  }
                                }
                              },
                      ),
                    if (importOption != null)
                      TextButton.icon(
                        icon: SettingsIcon(
                          SettingsGlyph.download,
                          size: 17,
                          color: theme.colorScheme.primary,
                        ),
                        label: Text(
                          l10n?.importInterfaceFont ?? '导入字体（TTF / OTF）',
                        ),
                        onPressed: busy
                            ? null
                            : () async {
                                setDialogState(() {
                                  busy = true;
                                  error = null;
                                });
                                try {
                                  final imported = await importOption();
                                  if (imported != null) {
                                    availableOptions[imported.key] =
                                        imported.value;
                                    draft = imported.key;
                                  }
                                } on Object {
                                  error = l10n?.importInterfaceFontFailed ??
                                      '无法导入字体。请选择小于 48 MiB 的有效 TTF 或 OTF 文件。';
                                } finally {
                                  if (context.mounted) {
                                    setDialogState(() => busy = false);
                                  }
                                }
                              },
                      ),
                    if (busy) const LinearProgressIndicator(),
                    if (error case final message?)
                      Text(message, style: TextStyle(color: colors.error)),
                    if (preview != null)
                      Container(
                        margin: const EdgeInsets.only(top: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: preview(draft),
                      ),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(
                      l10n?.cancel ??
                          MaterialLocalizations.of(context).cancelButtonLabel,
                    ),
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => Navigator.pop(dialogContext, (value: draft)),
                    child: Text(
                      l10n?.confirm ??
                          MaterialLocalizations.of(context).okButtonLabel,
                    ),
                  ),
                ],
              );
            },
          ),
        );
        if (!context.mounted || choice == null || choice.value == selected) {
          return;
        }
        await onSelected(choice.value);
      },
    );
  }

  String _getLanguageName(String? locale, AppLocalizationsSimple? l10n) {
    switch (locale) {
      case AppConfig.LOCALE_SYSTEM:
        return l10n?.languageSystem ?? '跟随系统';
      case AppConfig.LOCALE_ZH_CN:
        return l10n?.languageChineseSimplified ?? '简体中文';
      case AppConfig.LOCALE_ZH_TW:
        return l10n?.languageChineseTraditionalTW ?? '繁体中文（台湾）';
      case AppConfig.LOCALE_ZH_HK:
        return l10n?.languageChineseTraditionalHK ?? '繁体中文（香港）';
      case AppConfig.LOCALE_EN_US:
      case AppConfig.LOCALE_EN_GB:
        return l10n?.languageEnglish ?? 'English';
      case AppConfig.LOCALE_JA_JP:
        return l10n?.languageJapanese ?? '日本語';
      case AppConfig.LOCALE_KO_KR:
        return l10n?.languageKorean ?? '한국어';
      case AppConfig.LOCALE_FR_FR:
        return l10n?.languageFrench ?? 'Français';
      case AppConfig.LOCALE_DE_DE:
        return l10n?.languageGerman ?? 'Deutsch';
      case AppConfig.LOCALE_ES_ES:
        return l10n?.languageSpanish ?? 'Español';
      case AppConfig.LOCALE_PT_PT:
        return l10n?.languagePortuguesePT ?? 'Português (PT)';
      case AppConfig.LOCALE_PT_BR:
        return l10n?.languagePortugueseBR ?? 'Português (BR)';
      case AppConfig.LOCALE_IT_IT:
        return l10n?.languageItalian ?? 'Italiano';
      case AppConfig.LOCALE_RU_RU:
        return l10n?.languageRussian ?? 'Русский';
      case AppConfig.LOCALE_AR_SA:
        return l10n?.languageArabic ?? 'العربية';
      case AppConfig.LOCALE_TH_TH:
        return l10n?.languageThai ?? 'ไทย';
      case AppConfig.LOCALE_VI_VN:
        return l10n?.languageVietnamese ?? 'Tiếng Việt';
      case AppConfig.LOCALE_ID_ID:
        return l10n?.languageIndonesian ?? 'Bahasa Indonesia';
      case AppConfig.LOCALE_MS_MY:
        return l10n?.languageMalay ?? 'Bahasa Melayu';
      case AppConfig.LOCALE_TR_TR:
        return l10n?.languageTurkish ?? 'Türkçe';
      case AppConfig.LOCALE_PL_PL:
        return l10n?.languagePolish ?? 'Polski';
      case AppConfig.LOCALE_NL_NL:
        return l10n?.languageDutch ?? 'Nederlands';
      case AppConfig.LOCALE_HI_IN:
        return l10n?.languageHindi ?? 'हिन्दी';
      default:
        return l10n?.languageSystem ?? '跟随系统';
    }
  }
}
