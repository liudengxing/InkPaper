import 'package:flutter/material.dart';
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
        builder: (_) => _FontDownloads(packs: packs, source: source),
      ) ??
      false;
}

class _FontDownloads extends StatefulWidget {
  const _FontDownloads({required this.packs, required this.source});

  final List<FontPack> packs;
  final FontSource source;

  @override
  State<_FontDownloads> createState() => _FontDownloadsState();
}

class _FontDownloadsState extends State<_FontDownloads> {
  late FontSource _source = widget.source;
  String? _loading;
  String? _error;

  Future<void> _download(FontPack pack) async {
    setState(() {
      _loading = pack.id;
      _error = null;
    });
    try {
      await FontPackService.instance.prepare(pack, downloadFrom: _source);
      if (mounted && widget.packs.length == 1) {
        Navigator.pop(context, true);
      }
    } on Object {
      if (mounted) {
        setState(() => _error = '下载未完成。请检查网络，或切换下载来源后重试。');
      }
    } finally {
      if (mounted) {
        setState(() => _loading = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = FontPackService.instance;
    final theme = Theme.of(context);
    return PopScope(
      canPop: _loading == null,
      child: Dialog(
        backgroundColor: theme.colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                  child: Text(
                    '下载字体',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.2,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                SettingsSection(
                  children: [
                    SettingsRow(
                      glyph: SettingsGlyph.cloud,
                      title: '下载来源',
                      trailing: DropdownButtonHideUnderline(
                        child: DropdownButton<FontSource>(
                          value: _source,
                          isDense: true,
                          borderRadius: BorderRadius.circular(10),
                          icon: SettingsIcon(
                            SettingsGlyph.arrowDown,
                            size: 15,
                            color: SettingsPalette.chevron(context),
                          ),
                          style: TextStyle(
                            fontSize: 13.5,
                            color: SettingsPalette.value(context),
                            fontFamily: theme.textTheme.bodyMedium?.fontFamily,
                          ),
                          items: [
                            for (final source in FontSource.values)
                              DropdownMenuItem(
                                value: source,
                                child: Text(source.label),
                              ),
                          ],
                          onChanged: _loading != null
                              ? null
                              : (source) async {
                                  if (source == null) {
                                    return;
                                  }
                                  setState(() => _source = source);
                                  try {
                                    await service.setSource(source);
                                  } on Object {
                                    if (mounted) {
                                      setState(() => _error = '未能保存下载来源偏好。');
                                    }
                                  }
                                },
                        ),
                      ),
                    ),
                  ],
                ),
                SettingsSection(
                  title: '字体包',
                  children: [
                    for (final pack in widget.packs)
                      SettingsRow(
                        glyph: SettingsGlyph.textSize,
                        title: pack.label,
                        subtitle: service.isReady(pack)
                            ? '已下载，可离线使用'
                            : '${(pack.size / 1000000).toStringAsFixed(1)} MB',
                        trailing: _loading == pack.id
                            ? const SettingsRowSpinner()
                            : service.isReady(pack)
                                ? SettingsIcon(
                                    SettingsGlyph.check,
                                    size: 18,
                                    color: SettingsPalette.accent(context),
                                  )
                                : SettingsSecondaryButton(
                                    label: '下载',
                                    onPressed: _loading == null
                                        ? () => _download(pack)
                                        : null,
                                  ),
                      ),
                  ],
                ),
                if (_error case final error?) SettingsInfo(error, danger: true),
                Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: SettingsSecondaryButton(
                    label: '关闭',
                    onPressed:
                        _loading != null ? null : () => Navigator.pop(context),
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
