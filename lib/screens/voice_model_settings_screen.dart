import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/voice_model_downloader.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// C1 语音模型设置页：内置轻量模型（随包）与「标准中文」可选模型。
///
/// 方案 2.2：可下载/导入/切换/卸载；下载失败保留上次可用选择。
class VoiceModelSettingsScreen extends StatefulWidget {
  const VoiceModelSettingsScreen({super.key});

  @override
  State<VoiceModelSettingsScreen> createState() =>
      _VoiceModelSettingsScreenState();
}

class _VoiceModelSettingsScreenState extends State<VoiceModelSettingsScreen> {
  final _store = VoiceModelStore();
  final _downloader = VoiceModelDownloader();
  bool _loading = true;
  final Set<String> _installed = {};

  /// 正在下载的模型：进度 0..1。
  final Map<String, double> _progress = {};
  bool _cancelRequested = false;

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

  /// 模型卡的一句话特征：语言 + 实时/分段 + 下载量。
  String _modelTrait(VoiceModelDescriptor d) {
    final lang = d.languages.contains('zh')
        ? _text('中文', 'Chinese')
        : d.languages.join('/');
    final mode =
        d.streaming ? _text('实时', 'real-time') : _text('分段', 'segmented');
    final mb = (d.sizeBytes / 1024 / 1024).round();
    return '$lang · $mode · $mb MiB';
  }

  Future<void> _select(String? modelId) async {
    // 方案 2.2-5：录音或收尾期间禁止替换正在使用的模型。
    if (RecordingService.instance.isRecording) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_text('正在录音，请结束后再切换模型', 'Recording — try again later')),
        ),
      );
      return;
    }
    if (modelId != null) {
      final d = VoiceModelCatalog.find(modelId);
      if (d == null) {
        return;
      }
      // 方案 2.2-4：选用前试加载；失败保留上次可用选择，不写配置。
      final why = await LocalVoiceInputService().probeModel(d);
      if (!mounted) {
        return;
      }
      if (why != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_text('无法使用「${d.label}」：$why', why))),
        );
        return;
      }
    }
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
    // 方案 2.2-5：删除当前可选模型前确认切回内置版。
    final provider0 = Provider.of<AppProvider>(context, listen: false);
    if (provider0.appConfig.voiceModelId == d.modelId) {
      final go = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(_text('卸载「${d.label}」？', 'Uninstall ${d.label}?')),
          content: Text(
            _text(
              '这是当前正在使用的模型。卸载后会切回内置轻量模型，已有录音仍可播放。',
              'This is the model in use. Uninstalling switches back to the '
                  'built-in model; existing recordings are unaffected.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(_text('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(_text('卸载并切回内置', 'Uninstall and switch back')),
            ),
          ],
        ),
      );
      if (go != true || !mounted) {
        return;
      }
    }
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

  Future<void> _download(VoiceModelDescriptor d) async {
    if (_progress.containsKey(d.modelId)) {
      return;
    }
    // 方案 3.5：下载前展示大小及所需存储空间。
    final mb = (d.sizeBytes / 1024 / 1024).round();
    final go = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_text('下载「${d.label}」？', 'Download ${d.label}?')),
        content: Text(
          _text(
            '将下载约 $mb MiB 的模型文件，需要同样大小的可用存储空间。'
                '下载会连接第三方站点（GitHub）。',
            'Will download about $mb MiB; the same amount of free '
                'storage is needed. Downloads connect to a third-party site.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(_text('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(_text('下载', 'Download')),
          ),
        ],
      ),
    );
    if (go != true || !mounted) {
      return;
    }
    _cancelRequested = false;
    setState(() => _progress[d.modelId] = 0);
    try {
      final ok = await _downloader.download(
        d,
        onProgress: (received, total) {
          if (!mounted) {
            return;
          }
          setState(() {
            _progress[d.modelId] =
                total <= 0 ? 0 : (received / total).clamp(0, 1);
          });
        },
        shouldCancel: () async => _cancelRequested,
      );
      if (!mounted) {
        return;
      }
      if (_cancelRequested) {
        await _downloader.cancel(d);
        setState(() => _progress.remove(d.modelId));
        return;
      }
      if (!ok) {
        setState(() => _progress.remove(d.modelId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_text('下载校验失败，请重试', 'Checksum failed'))),
        );
        return;
      }
      final dir = await _downloader.installArchive(d);
      if (!mounted) {
        return;
      }
      setState(() => _progress.remove(d.modelId));
      if (dir == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_text('安装失败', 'Install failed'))),
        );
        return;
      }
      await _refresh();
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _text('「${d.label}」已下载', '${d.label} downloaded'),
          ),
        ),
      );
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() => _progress.remove(d.modelId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_text('下载失败，请重试', 'Download failed'))),
      );
    }
  }

  Future<void> _import(VoiceModelDescriptor d) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['bz2', 'tar'],
    );
    if (result == null || result.files.single.path == null) {
      return;
    }
    final path = result.files.single.path;
    if (path == null) {
      return;
    }
    final dir = await _downloader.importFromFile(d, File(path));
    if (!mounted) {
      return;
    }
    if (dir == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_text('导入失败：文件不匹配', 'Import failed'))),
      );
      return;
    }
    await _refresh();
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_text('已导入「${d.label}」', 'Imported ${d.label}'))),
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
                subtitle: _progress.containsKey(d.modelId)
                    ? _text(
                        '下载中 ${(_progress[d.modelId]! * 100).round()}%',
                        'Downloading ${(_progress[d.modelId]! * 100).round()}%',
                      )
                    : '${_modelTrait(d)} · ${_installed.contains(d.modelId) ? _text('已安装', 'Installed') : _text('未安装', 'Not installed')}',
                trailing: selected == d.modelId ? check() : null,
                onTap: _installed.contains(d.modelId)
                    ? () => _select(d.modelId)
                    : null,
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
          if (!_installed.contains(d.modelId))
            SettingsSection(
              children: [
                if (_progress.containsKey(d.modelId))
                  SettingsRow(
                    glyph: SettingsGlyph.close,
                    title: _text('取消下载', 'Cancel download'),
                    onTap: () => setState(() => _cancelRequested = true),
                  )
                else ...[
                  SettingsRow(
                    glyph: SettingsGlyph.download,
                    title: _text('下载「${d.label}」', 'Download ${d.label}'),
                    subtitle: '${(d.sizeBytes / 1024 / 1024).round()} MiB',
                    onTap: () => _download(d),
                  ),
                  SettingsRow(
                    glyph: SettingsGlyph.folder,
                    title: _text('从本地导入', 'Import from file'),
                    onTap: () => _import(d),
                  ),
                ],
              ],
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
            '可选模型需先下载或从本地文件导入后才能切换。下载会连接第三方站点。',
            'Optional models must be downloaded or imported first. '
                'Downloading connects to a third-party site.',
          ),
        ),
      ],
    );
  }
}
