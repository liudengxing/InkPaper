// ============================================================================
// Wave 4 收官 · Windows 桌面端应用内更新弹窗
//
// 与 Android 的 `update_dialog.dart` 分开：桌面端更新包是 `.exe` 安装器，
// 流程为「查询 Release → 下载校验 SHA256 → 拉起 Inno Setup」，不依赖 APK
// 下载与安装 Intent。视觉沿用纸本设置语言（低圆角、发丝描边、无 Material 蓝）。
// ============================================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/platform/desktop_update_service.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/services/update_check_service.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 把桌面端检查结果映射为移动端同款 [UpdateCheckResult]，供
/// `UpdateCheckDiagnostics.recordSuccess` 落盘与关于页诊断行复用。
UpdateCheckResult desktopUpdateInfoToCheckResult(DesktopUpdateInfo info) {
  final source = info.sourceId.toLowerCase();
  final sourceLabel = source == 'github'
      ? UpdateSource.github.label
      : source == 'gitee'
          ? UpdateSource.gitee.label
          : info.sourceId;
  return UpdateCheckResult(
    currentVersion: info.currentVersion,
    latestVersion: info.latestVersion,
    releasePageUrl: Uri.parse(AppConfig.githubRepo),
    releaseName: info.releaseName,
    releaseNotes: info.releaseNotes,
    apkDownloadUrl: info.downloadUrl,
    apkSizeBytes: info.sizeBytes,
    publishedAt: info.publishedAt,
    sourceId: info.sourceId,
    sourceLabel: sourceLabel,
  );
}

/// 显示 Windows 桌面端更新弹窗。
///
/// 返回 true 表示已成功拉起安装器；用户点「稍后再说」时触发 [onPostpone]。
Future<bool> showDesktopUpdateDialog(
  BuildContext context,
  DesktopUpdateInfo info, {
  DesktopUpdateService? service,
  VoidCallback? onPostpone,
  Future<void> Function()? onExitForInstall,
}) async {
  final launched = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _DesktopUpdateDialog(
      info: info,
      service: service ?? DesktopUpdateService.instance,
      onPostpone: onPostpone,
      onExitForInstall: onExitForInstall,
    ),
  );
  return launched ?? false;
}

enum _DesktopUpdatePhase { idle, downloading, launching, error }

class _DesktopUpdateDialog extends StatefulWidget {
  const _DesktopUpdateDialog({
    required this.info,
    required this.service,
    this.onPostpone,
    this.onExitForInstall,
  });

  final DesktopUpdateInfo info;
  final DesktopUpdateService service;
  final VoidCallback? onPostpone;
  final Future<void> Function()? onExitForInstall;

  @override
  State<_DesktopUpdateDialog> createState() => _DesktopUpdateDialogState();
}

class _DesktopUpdateDialogState extends State<_DesktopUpdateDialog> {
  _DesktopUpdatePhase _phase = _DesktopUpdatePhase.idle;
  int _received = 0;
  int? _total;
  String? _error;

  bool get _working =>
      _phase == _DesktopUpdatePhase.downloading ||
      _phase == _DesktopUpdatePhase.launching;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = DesktopTokens.accent(context);
    final muted = DesktopTokens.muted(context);
    final danger = DesktopTokens.danger(context);
    final info = widget.info;

    return Dialog(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 18,
      insetPadding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: DesktopTokens.hairline(context)),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: DesktopTokens.selectedWash(context),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    alignment: Alignment.center,
                    child: SettingsIcon(
                      SettingsGlyph.download,
                      size: 19,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '发现新版本 v${info.latestVersion}',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            height: 1.25,
                            color: scheme.onSurface,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '当前版本 v${info.currentVersion} · '
                          '${_formatBytes(info.sizeBytes) ?? '桌面安装包'}'
                          '${info.sourceId.isEmpty ? '' : ' · ${info.sourceId.toUpperCase()}'}',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.35,
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '暂不更新',
                    onPressed: _working
                        ? null
                        : () {
                            Navigator.of(context).pop(false);
                            widget.onPostpone?.call();
                          },
                    icon: SettingsIcon(
                      SettingsGlyph.close,
                      size: 17,
                      color: DesktopTokens.icon(context),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(height: 1, color: DesktopTokens.hairline(context)),
              const SizedBox(height: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: SelectableText(
                    info.releaseNotes.trim().isEmpty
                        ? '本次更新包含稳定性改进与桌面端体验优化。'
                        : info.releaseNotes.trim(),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.65,
                      color: scheme.onSurface.withValues(alpha: 0.78),
                    ),
                  ),
                ),
              ),
              if (_phase != _DesktopUpdatePhase.idle) ...<Widget>[
                const SizedBox(height: 16),
                _buildProgress(context, accent, muted, danger),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: danger.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: danger.withValues(alpha: 0.25)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SettingsIcon(
                        SettingsGlyph.error,
                        size: 16,
                        color: danger,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            color: danger,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: _phase == _DesktopUpdatePhase.downloading
                        ? () => widget.service.cancel()
                        : _working
                            ? null
                            : () {
                                Navigator.of(context).pop(false);
                                widget.onPostpone?.call();
                              },
                    style: TextButton.styleFrom(
                      foregroundColor: muted,
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: Text(
                      _phase == _DesktopUpdatePhase.downloading
                          ? '取消下载'
                          : '稍后再说',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _working ? null : _downloadAndInstall,
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: DesktopTokens.onAccent(context),
                      disabledBackgroundColor: accent.withValues(alpha: 0.45),
                      disabledForegroundColor:
                          DesktopTokens.onAccent(context).withValues(
                        alpha: 0.8,
                      ),
                      elevation: 0,
                      minimumSize: const Size(112, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      textStyle: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    child: Text(_actionLabel()),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _actionLabel() {
    switch (_phase) {
      case _DesktopUpdatePhase.downloading:
        return '下载中…';
      case _DesktopUpdatePhase.launching:
        return '启动安装…';
      case _DesktopUpdatePhase.error:
        return '重试下载并安装';
      case _DesktopUpdatePhase.idle:
        return '下载并安装';
    }
  }

  Widget _buildProgress(
    BuildContext context,
    Color accent,
    Color muted,
    Color danger,
  ) {
    final total = _total;
    final ratio =
        total != null && total > 0 ? (_received / total).clamp(0.0, 1.0) : null;
    final label = switch (_phase) {
      _DesktopUpdatePhase.downloading => total != null && total > 0
          ? '正在下载 ${(_received / 1024 / 1024).toStringAsFixed(1)} / '
              '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
          : '正在下载并校验安装包…',
      _DesktopUpdatePhase.launching => '正在拉起安装程序…',
      _DesktopUpdatePhase.error => '更新未完成',
      _DesktopUpdatePhase.idle => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: _phase == _DesktopUpdatePhase.downloading ? ratio : null,
            minHeight: 4,
            backgroundColor:
                Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
            valueColor: AlwaysStoppedAnimation<Color>(
              _phase == _DesktopUpdatePhase.error ? danger : accent,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: TextStyle(fontSize: 11.5, height: 1.3, color: muted),
        ),
      ],
    );
  }

  Future<void> _downloadAndInstall() async {
    if (_working) {
      return;
    }
    setState(() {
      _phase = _DesktopUpdatePhase.downloading;
      _received = 0;
      _total = null;
      _error = null;
    });
    final download = await widget.service.downloadAndVerify(
      widget.info,
      onProgress: (received, total) {
        if (!mounted) {
          return;
        }
        setState(() {
          _received = received;
          _total = total;
        });
      },
    );
    if (!mounted) {
      return;
    }
    if (!download.ok || download.installerPath == null) {
      if (download.cancelled) {
        setState(() {
          _phase = _DesktopUpdatePhase.idle;
          _received = 0;
          _total = null;
          _error = null;
        });
        return;
      }
      setState(() {
        _phase = _DesktopUpdatePhase.error;
        _error = download.error ?? '下载失败，请稍后重试';
      });
      return;
    }
    setState(() => _phase = _DesktopUpdatePhase.launching);
    final launched = await widget.service.launchInstaller(
      download.installerPath!,
    );
    if (!mounted) {
      return;
    }
    if (!launched) {
      setState(() {
        _phase = _DesktopUpdatePhase.error;
        _error = widget.service.lastError ?? '安装程序启动失败';
      });
      return;
    }
    Navigator.of(context).pop(true);
    final exitCallback = widget.onExitForInstall ??
        (PlatformCapabilities.isWindows
            ? DesktopWindowService.instance.forceExit
            : null);
    if (exitCallback != null) {
      unawaited(exitCallback());
    }
  }

  static String? _formatBytes(int? bytes) {
    if (bytes == null || bytes <= 0) {
      return null;
    }
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(0)} KB';
    }
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
