import 'package:flutter/material.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 旧菜单组件 → 新设置骨架的兼容层。
///
/// 设置页改版后，统一规格搬到了 `settings_kit.dart`（`SettingsSection` /
/// `SettingsRow` / `SettingsSwitchRow`）。这里保留原来的类名，让还没迁移的页面
/// （AI 设置、隐私政策、安全设置、关于、实验室、备份导入……）在**不改一行代码**
/// 的情况下跟着换上新版式，避免一次性改十几个文件。
///
/// 新写的页面请直接用 `settings_kit.dart` 里的组件，并用
/// `SettingsGlyph`（`settings_icons.dart`）的线框图标，不要再用 `Icons.*`。
/// 这里只是为了不破坏既有调用点。

/// 旧的紧凑行高常量，保留给外部引用。
const menuListDensity = VisualDensity(vertical: -2);

/// 旧的紧凑开关，现在就是统一尺寸的 [SettingsSwitch]。
class CompactMenuSwitch extends StatelessWidget {
  const CompactMenuSwitch({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) =>
      SettingsSwitch(value: value, onChanged: onChanged);
}

/// 旧的开关行。
class MenuSwitch extends StatelessWidget {
  const MenuSwitch({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SettingsSwitchRow(
        icon: icon,
        title: title,
        subtitle: subtitle,
        value: value,
        onChanged: onChanged,
      );
}

/// 旧的分组标题 + 分组容器。
class MenuSection extends StatelessWidget {
  const MenuSection({
    required this.title,
    required this.children,
    super.key,
  });

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      SettingsSection(title: title, children: children);
}

/// 旧的普通行。
class MenuRow extends StatelessWidget {
  const MenuRow({
    required this.icon,
    required this.title,
    required this.onTap,
    super.key,
    this.subtitle,
    this.value,
    this.iconColor,
    this.trailingIcon = Icons.chevron_right_rounded,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String? value;
  final Color? iconColor;

  /// 已废弃：新骨架统一用 16px 的线框 chevron。保留参数只为不破坏调用点。
  final IconData trailingIcon;

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SettingsRow(
        icon: icon,
        title: title,
        subtitle: subtitle,
        value: value,
        onTap: onTap,
      );
}
