import 'package:flutter/material.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// C1 语音模型设置页：内置轻量模型（随包）与「标准中文」可选模型。
///
/// 方案 2.2：可下载/导入/切换/卸载；下载失败保留上次可用选择。
/// 目前 C1 只接了「切换选择」与「卸载」，下载与本地导入在下载器就绪后接入。
class VoiceModelSettingsScreen extends StatefulWidget {
  const VoiceModelSettingsScreen({super.key});

  @override
  State<VoiceModelSettingsScreen> createState() =>
      _VoiceModelSettingsScreenState();
}

class _VoiceModelSettingsScreenState extends State<VoiceModelSettingsScreen> {
  final _store = VoiceModelStore();
  bool _loading = true;
  final Set<String> _installed = {};

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final next = <String>{};
    for (final d in VoiceModelCatalog.optional) {
      if (await _store.isInstalled(d)) {
        next.add(d.modelId);
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _installed
        ..clear()
        ..addAll(next);
      _loading = false;
    });
  }

  String _text(String zh, String en) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  Future<void> _select(String? modelId) async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    await provider.updateConfig(
      provider.appConfig.copyWith(
        voiceModelId: modelId,
        updateVoiceModelId: true,
      ),
    );
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _uninstall(VoiceModelDescriptor d) async {
    await _store.uninstall(d);
    if (!mounted) {
      return;
    }
    final provider = Provider.of<AppProvider>(context, listen: false);
    if (provider.appConfig.voiceModelId == d.modelId) {
      await _select(null);
    }
    await _refresh();
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_text('已卸载「${d.label}」', 'Removed ${d.label}'))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final selected = provider.appConfig.voiceModelId;
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    Widget check() =>
        SettingsIcon(SettingsGlyph.check, size: 18, color: accent);
    return SettingsScaffold(
      title: _text('语音模型', 'Voice models'),
      children: [
        SettingsSection(
          title: _text('识别模型', 'Recognition model'),
          children: [
            SettingsRow(
              glyph: SettingsGlyph.mic,
              title: _text('内置轻量模型', 'Built-in light model'),
              subtitle: _text(
                '随安装包内置 · 离线可用 · 中英粤',
                'Bundled with the app · offline · zh/en/yue',
              ),
              trailing: selected == null ? check() : null,
              onTap: () => _select(null),
            ),
            for (final d in VoiceModelCatalog.optional)
              SettingsRow(
                glyph: SettingsGlyph.cloud,
                title: d.label,
                subtitle: _installed.contains(d.modelId)
                    ? _text('已安装 · 可切换', 'Installed · ready to use')
                    : _text('未安装 · 需下载或本地导入', 'Not installed'),
                trailing: selected == d.modelId ? check() : null,
                onTap: () => _select(d.modelId),
              ),
          ],
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        for (final d in VoiceModelCatalog.optional)
          if (_installed.contains(d.modelId))
            SettingsSection(
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.trash,
                  title: _text('卸载「${d.label}」', 'Uninstall ${d.label}'),
                  onTap: () => _uninstall(d),
                ),
              ],
            ),
        SettingsInfo(
          _text(
            '可选模型需先下载或从本地文件导入后才能切换。',
            'Optional models can be selected after you download or import them.',
          ),
        ),
      ],
    );
  }
}
