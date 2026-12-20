import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 从窗口左侧抽出的设置目录（纸本目录版式）。
///
/// 桌面端不再整页跳进移动端的 `SettingsScreen`：设置入口改成贴着左缘滑出的
/// 纸面抽屉，内容与设置首页保持同一套分组、`SettingsRow` 行与 `SettingsGlyph`
/// 线框图标；点条目后先收起抽屉再进入对应子页。
class DesktopSettingsPanel extends StatelessWidget {
  const DesktopSettingsPanel({
    required this.onClose,
    required this.onSelectRoute,
    super.key,
  });

  /// 面板宽度；窄窗口由外壳按窗口宽度等比收窄。
  static const double panelWidth = 376;

  /// 关闭抽出的设置面板（点右上角关闭或按 Esc）。
  final VoidCallback onClose;

  /// 选中某一项目录：由外壳负责收起面板并打开对应路由。
  final ValueChanged<String> onSelectRoute;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final l10n = AppLocalizationsSimple.of(context);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): onClose,
      },
      child: Focus(
        autofocus: true,
        child: Material(
          color: colors.surface,
          surfaceTintColor: Colors.transparent,
          child: DecoratedBox(
            key: const Key('desktop-settings-panel'),
            decoration: BoxDecoration(
              border: Border(
                right: BorderSide(color: DesktopTokens.hairline(context)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            l10n?.settings ?? '设置',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                              letterSpacing: 0.2,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                      ),
                      DesktopPaperIconButton(
                        tooltip: '关闭设置',
                        glyph: SettingsGlyph.close,
                        onTap: onClose,
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SettingsSection(
                          title: l10n?.settingsGeneral ?? '通用',
                          children: [
                            SettingsRow(
                              glyph: SettingsGlyph.tune,
                              title: l10n?.preferences ?? '偏好设置',
                              onTap: () => onSelectRoute('preferences'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.sparkle,
                              title: l10n?.aiSettings ?? 'AI 助手',
                              onTap: () => onSelectRoute('aiSettings'),
                            ),
                          ],
                        ),
                        SettingsSection(
                          title: l10n?.settingsDataManagement ?? '数据管理',
                          children: [
                            SettingsRow(
                              glyph: SettingsGlyph.backup,
                              title: l10n?.importExport ?? '备份与导入',
                              onTap: () => onSelectRoute('importExport'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.draft,
                              title: '草稿箱',
                              onTap: () => onSelectRoute('draftBox'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.eraser,
                              title: l10n?.dataCleanup ?? '数据清理',
                              onTap: () => onSelectRoute('dataCleanup'),
                            ),
                          ],
                        ),
                        SettingsSection(
                          title: l10n?.advancedSettings ?? '高级',
                          children: [
                            SettingsRow(
                              glyph: SettingsGlyph.flask,
                              title: l10n?.laboratory ?? '实验室',
                              onTap: () => onSelectRoute('laboratory'),
                            ),
                          ],
                        ),
                        SettingsSection(
                          title: '产品体验',
                          children: [
                            SettingsRow(
                              glyph: SettingsGlyph.editNote,
                              title: '意见反馈',
                              subtitle: '告诉我们问题或建议，不需要参与统计',
                              onTap: () => onSelectRoute('feedback'),
                            ),
                          ],
                        ),
                        SettingsSection(
                          title: l10n?.settingsSupport ?? '支持',
                          children: [
                            SettingsRow(
                              glyph: SettingsGlyph.help,
                              title: l10n?.help ?? '帮助',
                              onTap: () => onSelectRoute('settingsHelp'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.info,
                              title: l10n?.about ?? '关于',
                              onTap: () => onSelectRoute('settingsAbout'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.shield,
                              title: '隐私政策',
                              subtitle: '了解我们收集什么、如何使用',
                              onTap: () => onSelectRoute('settingsPrivacy'),
                            ),
                            SettingsRow(
                              glyph: SettingsGlyph.heart,
                              title: '赞助捐赠',
                              subtitle: '支持 InkPaper 持续开发',
                              onTap: () => onSelectRoute('settingsDonate'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        Center(
                          child: Column(
                            children: [
                              Text(
                                '小 纸',
                                style: TextStyle(
                                  fontSize: 12,
                                  letterSpacing: 4,
                                  color:
                                      colors.onSurface.withValues(alpha: 0.42),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '本地优先 · 数据只属于你',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  letterSpacing: 0.3,
                                  color:
                                      colors.onSurface.withValues(alpha: 0.34),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
