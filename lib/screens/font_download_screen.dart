import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/services/font_pack_service.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

Future<bool> showFontDownloads(BuildContext context, {FontPack? pack}) async {
  final service = FontPackService.instance;
  final packs = pack == null ? await service.catalog() : [pack];
  final source = await service.source();
  if (!context.mounted) {
    return false;
  }
  return await showDialog<bool>(
        context: context,
        builder: (_) => FontDownloadsDialog(packs: packs, source: source),
      ) ??
      false;
}

class FontDownloadsDialog extends StatefulWidget {
  FontDownloadsDialog({
    required this.packs,
    required this.source,
    super.key,
    this.fetchCatalog = _fetchCatalog,
    this.saveSource = _saveFontSource,
    Future<bool> Function(FontPack pack, {FontSource? downloadFrom})? prepare,
    Future<bool> Function(
      FontPack pack, {
      FontSource? downloadFrom,
      ValueChanged<double>? onProgress,
    })? prepareWithProgress,
  }) : prepareWithProgress = prepareWithProgress ??
            (prepare == null
                ? _prepareFontPackWithProgress
                : (pack, {downloadFrom, onProgress}) =>
                    prepare(pack, downloadFrom: downloadFrom));

  final List<FontPack> packs;
  final FontSource source;
  final Future<bool> Function(
    FontPack pack, {
    FontSource? downloadFrom,
    ValueChanged<double>? onProgress,
  }) prepareWithProgress;
  final Future<void> Function() fetchCatalog;
  final Future<void> Function(FontSource source) saveSource;

  @override
  State<FontDownloadsDialog> createState() => _FontDownloadsState();
}

Future<bool> _prepareFontPackWithProgress(
  FontPack pack, {
  FontSource? downloadFrom,
  ValueChanged<double>? onProgress,
}) =>
    FontPackService.instance.prepareWithProgress(
      pack,
      downloadFrom: downloadFrom,
      onProgress: onProgress,
    );

Future<void> _fetchCatalog() async {
  await FontPackService.instance.catalog();
}

Future<void> _saveFontSource(FontSource source) =>
    FontPackService.instance.setSource(source);

class _FontDownloadsState extends State<FontDownloadsDialog> {
  late FontSource _source = widget.source;
  String? _loading;
  String? _downloading;
  double _progress = 0;
  String? _error;
  bool _savingSource = false;
  late final bool _openedAsSinglePack = widget.packs.length == 1;
  late final List<FontPack> _packs = widget.packs;

  Future<void> _download(FontPack pack) async {
    setState(() {
      _loading = pack.id;
      _downloading = pack.id;
      _progress = 0;
      _error = null;
    });
    try {
      var progress = 0.0;
      final ready = await widget.prepareWithProgress(
        pack,
        downloadFrom: _source,
        onProgress: (value) {
          if (mounted && _downloading == pack.id) {
            setState(() {
              if (!value.isFinite) {
                return;
              }
              final next = value.clamp(0, 1).toDouble();
              if (next > progress) {
                progress = next;
              }
              _progress = progress;
            });
          }
        },
      );
      if (!ready) {
        throw StateError('Font download is not ready');
      }
      if (!mounted) {
        return;
      }
      if (_openedAsSinglePack) {
        Navigator.pop(context, true);
        return;
      }
      try {
        await widget.fetchCatalog();
      } on Object {
        // 完整下载无需重复请求目录；本次弹层里保留原先的状态。
      }
      if (mounted) {
        setState(() {
          _progress = progress;
          _loading = null;
          _downloading = null;
        });
      }
    } on Object catch (_) {
      if (mounted) {
        setState(() {
          _downloading = null;
          _progress = 0;
          _error = AppLocalizationsSimple.of(context)?.fontDownloadFailed ??
              '下载未完成。请检查网络，或切换下载来源后重试。';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = null;
          _downloading = null;
          _progress = 0;
        });
      }
    }
  }

  Future<void> _selectSource(FontSource source) async {
    final previous = _source;
    if (source == previous || _loading != null || _savingSource) {
      return;
    }
    setState(() {
      _source = source;
      _savingSource = true;
      _error = null;
    });
    try {
      await widget.saveSource(source);
    } on Object {
      if (mounted) {
        setState(() {
          _source = previous;
          _error = AppLocalizationsSimple.of(context)?.fontSourceSaveFailed ??
              '未能保存下载来源偏好。';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _savingSource = false);
      }
    }
  }

  Future<void> _chooseSource() async {
    final l10n = AppLocalizationsSimple.of(context);
    final picked = await showDialog<FontSource>(
      context: context,
      builder: (dialogContext) => SettingsDialog(
        title: l10n?.fontSource ?? '下载来源',
        leading: IconButton(
          tooltip: MaterialLocalizations.of(dialogContext).closeButtonTooltip,
          onPressed: () => Navigator.pop(dialogContext),
          icon: const SettingsIcon(SettingsGlyph.close, size: 18),
        ),
        children: [
          const SizedBox(height: 12),
          SettingsSection(
            children: [
              for (final source in FontSource.values)
                // Source labels come from the font pack service.
                SettingsChoiceRow(
                  label: source.label,
                  leading: const SettingsIcon(SettingsGlyph.serverPreferences),
                  selected: _source == source,
                  onTap: () => Navigator.pop(dialogContext, source),
                ),
            ],
          ),
        ],
      ),
    );
    if (!mounted || picked == null) {
      return;
    }
    await _selectSource(picked);
  }

  @override
  Widget build(BuildContext context) {
    final service = FontPackService.instance;
    final l10n = AppLocalizationsSimple.of(context);
    final accent = SettingsPalette.accent(context);
    final downloading = _loading != null;
    final sourceColor = downloading || _savingSource
        ? SettingsPalette.value(context).withValues(alpha: 0.5)
        : SettingsPalette.icon(context);
    return PopScope(
      canPop: !downloading,
      child: SettingsDialog(
        title: l10n?.downloadFonts ?? '下载字体',
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          onPressed: downloading ? null : () => Navigator.pop(context),
          icon: const SettingsIcon(SettingsGlyph.close, size: 18),
        ),
        children: [
          SettingsSection(
            children: [
              Semantics(
                label: l10n?.fontSource ?? '下载来源',
                button: true,
                enabled: !downloading && !_savingSource,
                hint: l10n?.fontSourceHint,
                value: _source.label,
                excludeSemantics: true,
                child: SettingsRow(
                  key: const ValueKey<String>('settings-font-source'),
                  glyph: SettingsGlyph.cloud,
                  title: l10n?.fontSource ?? '下载来源',
                  enabled: !downloading && !_savingSource,
                  showChevron: false,
                  onTap: downloading || _savingSource ? null : _chooseSource,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _source.label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                          color: sourceColor,
                        ),
                      ),
                      const SizedBox(width: 3),
                      SettingsIcon(
                        SettingsGlyph.chevronDown,
                        size: 14,
                        color: sourceColor.withValues(alpha: 0.82),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          SettingsSection(
            title: l10n?.fontPacks ?? '字体包',
            children: [
              for (final pack in _packs)
                _FontPackRow(
                  pack: pack,
                  ready: service.isReady(pack),
                  readyLabel: l10n?.fontPackReady ?? '已下载，可离线使用',
                  loading: _loading == pack.id,
                  downloading: downloading,
                  loadingLabel: l10n?.fontDownloadInProgress ?? '正在下载',
                  progress: _downloading == pack.id ? _progress : null,
                  downloadLabel: l10n?.fontPackDownload ?? '下载',
                  accent: accent,
                  onPressed: () => _download(pack),
                ),
            ],
          ),
          if (_error case final error?)
            Semantics(
              liveRegion: true,
              child: SettingsInfo(error, danger: true),
            ),
        ],
      ),
    );
  }
}

class _FontPackRow extends StatelessWidget {
  const _FontPackRow({
    required this.pack,
    required this.ready,
    required this.readyLabel,
    required this.loading,
    required this.downloading,
    required this.loadingLabel,
    required this.downloadLabel,
    required this.accent,
    required this.onPressed,
    this.progress,
  });

  final FontPack pack;
  final bool ready;
  final String readyLabel;
  final bool loading;
  final double? progress;
  final bool downloading;
  final String loadingLabel;
  final String downloadLabel;
  final Color accent;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final disabled = downloading;
    final fraction = progress?.clamp(0.0, 1.0);
    final percent = ((fraction ?? 0) * 100).floor();
    return SettingsRow(
      glyph: SettingsGlyph.textSize,
      title: pack.label,
      subtitle:
          ready ? readyLabel : '${(pack.size / 1000000).toStringAsFixed(1)} MB',
      trailing: SizedBox(
        width: 116,
        child: ready
            ? Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Semantics(
                  label: readyLabel,
                  excludeSemantics: true,
                  child: SettingsIcon(SettingsGlyph.check, color: accent),
                ),
              )
            : fraction != null
                ? TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0, end: fraction),
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    builder: (context, animated, child) => Semantics(
                      label: '$loadingLabel $percent%',
                      value: '$percent%',
                      excludeSemantics: true,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SettingsProgressBar(
                            key: ValueKey<String>(
                              'settings-font-progress-${pack.id}',
                            ),
                            value: animated,
                            color: accent,
                            trackColor: accent.withValues(alpha: 0.13),
                          ),
                          const SizedBox(height: 4),
                          ExcludeSemantics(
                            child: Text(
                              '$percent% · $loadingLabel',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                height: 1.3,
                                color: SettingsPalette.value(context),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : Semantics(
                    button: true,
                    enabled: !disabled,
                    label: '$downloadLabel ${pack.label}',
                    excludeSemantics: true,
                    child: SizedBox(
                      height: 40,
                      child: SettingsSecondaryButton(
                        key: ValueKey<String>(
                          'settings-font-download-${pack.id}',
                        ),
                        label: downloadLabel,
                        glyph: loading ? null : SettingsGlyph.download,
                        busy: loading,
                        dense: true,
                        onPressed: disabled ? null : onPressed,
                      ),
                    ),
                  ),
      ),
    );
  }
}
