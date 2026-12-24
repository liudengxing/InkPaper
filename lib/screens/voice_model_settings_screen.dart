import 'package:flutter/material.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/voice_model_downloader.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 语音模型设置页：模型列表来自云端 catalog.json（[VoiceModelCatalogService]）。
///
/// 方案 2.2：可下载/导入/切换/卸载；下载失败保留上次可用选择。
/// 已去掉随包内置模型：首次使用需从云端下载（设置页引导）。
class VoiceModelSettingsScreen extends StatefulWidget {
  const VoiceModelSettingsScreen({
    super.key,
    this.store,
    this.downloader,
    this.catalogService,
  });

  /// 测试用：注入 store / downloader / 清单服务（默认用真实实例）。
  final VoiceModelStore? store;
  final VoiceModelDownloader? downloader;
  final VoiceModelCatalogService? catalogService;

  @override
  State<VoiceModelSettingsScreen> createState() =>
      _VoiceModelSettingsScreenState();
}

class _VoiceModelSettingsScreenState extends State<VoiceModelSettingsScreen> {
  late final _store = widget.store ?? VoiceModelStore();
  late final _downloader = widget.downloader ?? VoiceModelDownloader();
  VoiceModelCatalogService? _ownedCatalogService;
  late final VoiceModelCatalogService _catalog = widget.catalogService ??
      (_ownedCatalogService = VoiceModelCatalogService());

  /// 当前模型清单（先本地缓存 / 兜底，随后升级为云端最新）。
  List<VoiceModelDescriptor> _models = const [];
  bool _loading = true;
  final Set<String> _installed = {};

  /// 正在下载的模型：进度 0..1。
  final Map<String, double> _progress = {};
  bool _cancelRequested = false;

  /// 正在试加载校验中的模型 id（防止重复点击，并给行尾展示加载指示器）。
  String? _probingModelId;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  @override
  void dispose() {
    _ownedCatalogService?.dispose();
    super.dispose();
  }

  Future<void> _loadCatalog() async {
    // 1) 先展示本地可用清单（缓存 / 兜底），不阻塞在网络上，离线也能看列表。
    final local = await _catalog.loadLocal();
    if (!mounted) {
      return;
    }
    _models = local;
    await _refresh();
    // 2) 后台向云端刷新：改云端 catalog.json 即可增删模型，无需发版。
    final remote = await _catalog.fetchRemote();
    if (!mounted || remote == null) {
      return;
    }
    setState(() => _models = remote);
    await _refresh();
  }

  Future<void> _refresh() async {
    final next = <String>{};
    for (final d in _models) {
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

  VoiceModelDescriptor? _find(String? modelId) {
    if (modelId == null) {
      return null;
    }
    for (final d in _models) {
      if (d.modelId == modelId) {
        return d;
      }
    }
    return null;
  }

  /// 当前默认模型 id（配置里没存时按它高亮）。
  String? get _defaultModelId =>
      VoiceModelCatalog.findDefault(_models)?.modelId;

  /// 模型卡的一句话特征：语言 + 实时/分段 + 下载量。
  String _modelTrait(VoiceModelDescriptor d) {
    final lang = d.languages.length == 1 && d.languages.first == 'zh'
        ? _text('中文', 'Chinese')
        : d.languages.join('/');
    final mode =
        d.streaming ? _text('实时', 'real-time') : _text('分段', 'segmented');
    final mb = (d.sizeBytes / 1024 / 1024).round();
    return '$lang · $mode · $mb MiB';
  }

  /// 模型的一句话介绍，帮助用户直观区分不同模型的定位。
  String _modelSummary(VoiceModelDescriptor d) {
    if (d.modelId == VoiceModelCatalog.lightweight.modelId) {
      return _text(
        '体积最小、识别最快，适合日常中文速记',
        'Smallest and fastest, ideal for everyday Chinese notes',
      );
    }
    if (d.modelId == VoiceModelCatalog.standardZhId) {
      return _text(
        '中文识别更准确，兼顾实时出字与速度',
        'Higher Chinese accuracy with real-time transcription',
      );
    }
    if (d.modelId == VoiceModelCatalog.multiLangId) {
      return _text(
        '支持中/英/日/韩/粤语混说，说完分段转写',
        'Supports ZH/EN/JA/KO/YUE mixed speech, transcribed per segment',
      );
    }
    return d.note;
  }

  Future<void> _select(String? modelId) async {
    if (_probingModelId != null) {
      return;
    }
    final provider = Provider.of<AppProvider>(context, listen: false);
    final currentEffective = provider.appConfig.voiceModelId ?? _defaultModelId;
    final targetEffective = modelId ?? _defaultModelId;
    if (currentEffective == targetEffective) {
      return;
    }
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
      final d = _find(modelId);
      if (d == null) {
        return;
      }
      setState(() => _probingModelId = modelId);
      // 让一帧先画出来再做同步加载，避免界面看起来毫无反馈。
      await Future<void>.delayed(const Duration(milliseconds: 16));
      final String? why;
      try {
        if (d.recognizerFamily == 'sense-voice' &&
            !await VoiceVadStore().isReady()) {
          final vadOk = await _downloader.downloadVad();
          if (!vadOk) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    _text(
                      '语音段检测模型下载失败，请检查网络后重试',
                      'Voice activity model download failed',
                    ),
                  ),
                ),
              );
            }
            return;
          }
        }
        // 方案 2.2-4：选用前试加载；失败保留上次可用选择，不写配置。
        why = await LocalVoiceInputService().probeModel(d);
      } finally {
        if (mounted) {
          setState(() => _probingModelId = null);
        }
      }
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
    LocalVoiceInputService.invalidateShared();
    await provider.updateConfig(
      provider.appConfig.copyWith(
        voiceModelId: modelId,
        updateVoiceModelId: true,
        localSpeechEnabled: modelId != null ? true : null,
      ),
    );
    if (mounted) {
      setState(() {});
    }
  }

  /// 多语言（分段出字）→ 切回实时模型：优先标准中文，其次默认模型。
  Future<void> _switchBackToRealtime() async {
    const standardId = VoiceModelCatalog.standardZhId;
    if (_installed.contains(standardId) && _find(standardId) != null) {
      await _select(standardId);
      return;
    }
    final defaultId = VoiceModelCatalog.findDefault(_models)?.modelId;
    if (defaultId != null &&
        defaultId != VoiceModelCatalog.multiLangId &&
        _installed.contains(defaultId)) {
      await _select(null);
      return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _text('请先下载其他实时模型', 'Download another real-time model first'),
          ),
        ),
      );
    }
  }

  Future<void> _uninstall(VoiceModelDescriptor d) async {
    // 方案 2.2-5：删除当前正在用的模型前确认。
    final provider0 = Provider.of<AppProvider>(context, listen: false);
    final selected = provider0.appConfig.voiceModelId;
    final usingThis = selected == d.modelId ||
        (selected == null &&
            d.modelId == VoiceModelCatalog.findDefault(_models)?.modelId);
    if (usingThis) {
      final go = await showSettingsConfirmDialog(
        context,
        title: _text('卸载「${d.label}」？', 'Uninstall ${d.label}?'),
        message: _text(
          '这是当前正在使用的模型。卸载后需要重新下载才能继续使用本地语音输入，已有录音仍可播放。',
          'This is the model in use. Uninstalling means you will need to '
              'download it again to use on-device voice input; existing '
              'recordings are unaffected.',
        ),
        confirmLabel: _text('卸载', 'Uninstall'),
        cancelLabel: _text('取消', 'Cancel'),
        destructive: true,
      );
      if (go != true || !mounted) {
        return;
      }
    }
    await _store.uninstall(d);
    LocalVoiceInputService.invalidateShared();
    if (d.recognizerFamily == 'sense-voice') {
      // 共享资源按引用清理（方案 4.3）：还有别的已安装 sense-voice 模型就留着。
      final stillNeeded = <bool>[];
      for (final other in _models) {
        if (other.modelId != d.modelId &&
            other.recognizerFamily == 'sense-voice' &&
            await _store.isInstalled(other)) {
          stillNeeded.add(true);
        }
      }
      if (stillNeeded.isEmpty) {
        await VoiceVadStore().uninstall();
      }
    }
    if (!mounted) {
      return;
    }
    if (usingThis) {
      // 卸载后不再有随包内置模型兜底：切回默认模型（若被卸载的就是默认模型，
      // 下次语音输入会提示前往本页重新下载）。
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
    final go = await showSettingsConfirmDialog(
      context,
      title: _text('下载「${d.label}」？', 'Download ${d.label}?'),
      message: _text(
        '将下载约 $mb MiB 的模型文件，需要同样大小的可用存储空间。'
            '下载会连接第三方站点（ModelScope / GitHub）。',
        'Will download about $mb MiB; the same amount of free '
            'storage is needed. Downloads connect to a third-party site.',
      ),
      confirmLabel: _text('下载', 'Download'),
      cancelLabel: _text('取消', 'Cancel'),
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
      // C2：多语言（SenseVoice）还要 Silero VAD 共享权重（方案 4.3）。
      if (d.recognizerFamily == 'sense-voice') {
        final vadOk = await _downloader.downloadVad();
        if (!mounted) {
          return;
        }
        if (!vadOk) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                _text(
                  '语音段检测模型下载失败，请重试',
                  'Voice activity model download failed',
                ),
              ),
            ),
          );
          return;
        }
      }
      await _refresh();
      if (!mounted) {
        return;
      }
      final provider = Provider.of<AppProvider>(context, listen: false);
      if (!provider.appConfig.localSpeechEnabled) {
        await provider.updateConfig(
          provider.appConfig.copyWith(localSpeechEnabled: true),
        );
      }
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

  Widget _buildModelTile(
    BuildContext context, {
    required VoiceModelDescriptor d,
    required bool installed,
    required bool selected,
    required double? progress,
    required Color accent,
  }) {
    final theme = Theme.of(context);
    final isDownloading = progress != null;
    final isProbing = _probingModelId == d.modelId;
    final subtitleColor = SettingsPalette.subtitle(context);
    final dangerRed = SettingsPalette.danger(context);

    final isActive = selected && installed;
    final summary = _modelSummary(d);

    final Widget leading;
    if (isActive) {
      leading = Container(
        key: ValueKey('selected-${d.modelId}'),
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: accent,
          shape: BoxShape.circle,
        ),
        alignment: Alignment.center,
        child: const SettingsIcon(
          SettingsGlyph.check,
          size: 13,
          color: Colors.white,
        ),
      );
    } else if (installed) {
      leading = Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: subtitleColor.withValues(alpha: 0.55),
            width: 1.5,
          ),
        ),
      );
    } else {
      leading = SettingsIcon(
        SettingsGlyph.cloud,
        color: SettingsPalette.icon(context),
      );
    }

    final Widget trailing;
    if (isDownloading) {
      trailing = IconButton(
        tooltip: _text('取消下载', 'Cancel download'),
        icon: SettingsIcon(
          SettingsGlyph.close,
          size: 18,
          color: subtitleColor,
        ),
        onPressed: () => setState(() => _cancelRequested = true),
        visualDensity: VisualDensity.compact,
      );
    } else if (!installed) {
      trailing = IconButton(
        key: ValueKey('download-${d.modelId}'),
        tooltip: _text('下载「${d.label}」', 'Download ${d.label}'),
        icon: SettingsIcon(
          SettingsGlyph.download,
          color: accent,
        ),
        onPressed: () => _download(d),
        visualDensity: VisualDensity.compact,
      );
    } else {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isProbing)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          TextButton(
            key: ValueKey('uninstall-${d.modelId}'),
            onPressed: isProbing ? null : () => _uninstall(d),
            style: TextButton.styleFrom(
              foregroundColor: dangerRed,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              _text('卸载', 'Uninstall'),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      );
    }

    return InkWell(
      onTap: installed && _probingModelId == null && !isDownloading
          ? () => _select(d.modelId)
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                leading,
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        d.label,
                        style: SettingsPalette.rowTitle.copyWith(
                          color:
                              isActive ? accent : theme.colorScheme.onSurface,
                          fontWeight:
                              isActive ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      if (summary.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          summary,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.72),
                          ),
                        ),
                      ],
                      const SizedBox(height: 2),
                      Text(
                        isDownloading
                            ? _text(
                                '下载中 ${(progress * 100).round()}%',
                                'Downloading ${(progress * 100).round()}%',
                              )
                            : '${_modelTrait(d)} · ${installed ? _text('已安装', 'Installed') : _text('未安装', 'Not installed')}',
                        style: TextStyle(fontSize: 11.5, color: subtitleColor),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                trailing,
              ],
            ),
            if (isDownloading) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  color: accent,
                  backgroundColor: accent.withValues(alpha: 0.14),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    final selected = provider.appConfig.voiceModelId;
    // 配置里没存（null）= 默认模型。
    final effectiveSelected = selected ?? _defaultModelId;
    final selectedDesc = _find(effectiveSelected);
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    return SettingsScaffold(
      title: _text('语音模型', 'Voice models'),
      children: [
        // C2（方案 2.2-2）：选多语言后明确显示「分段出字」，并提供切回实时中文入口。
        if (selectedDesc?.recognizerFamily == 'sense-voice') ...[
          SettingsInfo(
            _text(
              '多语言模型按语音段转写：说完一段才出字（分段出字），不是实时出字。',
              'The multilingual model transcribes per speech segment: text '
                  'appears after each segment (segmented), not in real time.',
            ),
          ),
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.mic,
                title: _text('切回实时中文', 'Back to real-time Chinese'),
                onTap: _switchBackToRealtime,
              ),
            ],
          ),
        ],
        SettingsSection(
          title: _text('识别模型', 'Recognition model'),
          children: [
            for (final d in _models)
              _buildModelTile(
                context,
                d: d,
                installed: _installed.contains(d.modelId),
                selected: effectiveSelected == d.modelId,
                progress: _progress[d.modelId],
                accent: accent,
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
        SettingsInfo(
          _text(
            '模型与识别参数均来自云端配置，下载后点击模型即可切换使用。',
            'Models and recognition parameters come from cloud config. '
                'Download a model and tap it to switch.',
          ),
        ),
      ],
    );
  }
}
