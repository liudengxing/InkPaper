// ============================================================================
// WP-11 · 远端归档回收站视图（桌面纸本风）
//
// 协议背景（见 `lib/services/webdav_folder_sync.dart`）：
// 删除被传播时，引擎先把笔记归档到远端 `sync/trash/<id>.json`（内容为
// `SyncNoteFile` 结构，`deleted: true`，带 `deletedAt` / `tags` / `content`），
// 再删除 `notes/` 下的活动文件。本视图读取该目录下的归档条目并一键恢复到本机。
//
// 纯模型 + 构造注入：条目解析 [RemoteTrashEntry.fromArchive] 为纯函数；列表加载、
// 单条 / 批量恢复均通过回调注入，组件不直接访问 WebDavService / 数据库 / 平台通道。
//
// 字段假设（协议缺失时优雅降级）：
// - 归档 JSON 缺 `id` 时回退用文件名 `<id>.json` 解析；
// - 缺 `tags` 时从正文 `#标签` 正则提取；
// - 缺 `deletedAt` 时回退 `updatedAt`；标题取首个非空正文行，空正文回退「未命名笔记」；
// - `sizeBytes` 来自目录列表的 `getcontentlength`，服务端不返回时为 null，不展示体积。
// ============================================================================

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/time_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

// ── 纯模型与解析辅助 ──────────────────────────────────────────────────────────

/// 远端 `sync/trash/` 下的一条归档记录。
class RemoteTrashEntry {
  const RemoteTrashEntry({
    required this.noteId,
    required this.archiveFileName,
    required this.title,
    this.content,
    this.tags = const <String>[],
    this.deletedAt,
    this.updatedAt,
    this.deviceId,
    this.sizeBytes,
  });

  /// 从归档 JSON（`SyncNoteFile` 结构）解析一条远端回收站条目。
  factory RemoteTrashEntry.fromArchive({
    required String fileName,
    required Map<String, dynamic> json,
    int? sizeBytes,
  }) {
    final rawId = json['id']?.toString() ?? '';
    final id = rawId.isNotEmpty
        ? rawId
        : remoteTrashNoteIdFromFileName(fileName) ?? fileName;
    final content = json['content']?.toString() ?? '';
    final tags = (json['tags'] as List<dynamic>? ?? const <dynamic>[])
        .map((e) => e.toString())
        .where((t) => t.isNotEmpty)
        .toList();
    final resolvedTags = tags.isNotEmpty ? tags : _tagsFromContent(content);
    final deletedAt = DateTime.tryParse(json['deletedAt']?.toString() ?? '');
    final updatedAt = DateTime.tryParse(json['updatedAt']?.toString() ?? '');
    return RemoteTrashEntry(
      noteId: id,
      archiveFileName: fileName,
      title: remoteTrashTitleFromContent(content),
      content: content.isEmpty ? null : content,
      tags: resolvedTags,
      deletedAt: deletedAt ?? updatedAt,
      updatedAt: updatedAt,
      deviceId: json['deviceId']?.toString(),
      sizeBytes: sizeBytes,
    );
  }

  /// 笔记 ID（与归档文件名 / 远端笔记 ID 对齐）。
  final String noteId;

  /// 归档文件名（`<id>.json`）。
  final String archiveFileName;

  /// 展示标题（正文首行，空正文兜底「未命名笔记」）。
  final String title;

  /// 归档正文（列表阶段可为空，由装配层按需下载填充）。
  final String? content;

  /// 标签文案（不带 `#` 前缀）。
  final List<String> tags;

  /// 删除时间（协议 `deletedAt`，缺失时回退 `updatedAt`）。
  final DateTime? deletedAt;

  /// 归档记录的最近更新时间。
  final DateTime? updatedAt;

  /// 归档设备 ID。
  final String? deviceId;

  /// 归档文件体积（字节，服务端不返回时为 null）。
  final int? sizeBytes;
}

final RegExp _remoteTrashJsonFileRegex = RegExp(r'^(.+)\.json$');
final RegExp _remoteTrashHeadingPrefixRegex = RegExp(r'^#+\s*');
final RegExp _remoteTrashListPrefixRegex = RegExp(r'^[-*+]\s+');
final RegExp _remoteTrashQuotePrefixRegex = RegExp(r'^>\s*');
final RegExp _remoteTrashImagePrefixRegex = RegExp(r'^!\[.*?\]\(.*?\)');
final RegExp _remoteTrashTagRegex = RegExp(r'#([^\s#]+)');

/// 从归档文件名 `<id>.json` 解析笔记 ID；不匹配时返回 null。
String? remoteTrashNoteIdFromFileName(String fileName) {
  final match = _remoteTrashJsonFileRegex.firstMatch(fileName);
  return match?.group(1);
}

/// 从正文提取标题：首个非空行，剥离 Markdown 标题 / 列表 / 引用前缀；
/// 空正文回退「未命名笔记」。
String remoteTrashTitleFromContent(String content) {
  for (final line in const LineSplitter().convert(content)) {
    var title = line.trim();
    if (title.isEmpty) {
      continue;
    }
    title = title.replaceAll(_remoteTrashHeadingPrefixRegex, '');
    title = title.replaceAll(_remoteTrashListPrefixRegex, '');
    title = title.replaceAll(_remoteTrashQuotePrefixRegex, '');
    title = title.replaceAll(_remoteTrashImagePrefixRegex, '');
    title = title.trim();
    if (title.isEmpty) {
      continue;
    }
    return title;
  }
  return '未命名笔记';
}

List<String> _tagsFromContent(String content) {
  if (!content.contains('#')) {
    return const <String>[];
  }
  final tags = <String>{};
  for (final match in _remoteTrashTagRegex.allMatches(content)) {
    final tag = match.group(1);
    if (tag != null && tag.isNotEmpty) {
      tags.add(tag);
    }
  }
  return tags.toList();
}

// ── 视图 ─────────────────────────────────────────────────────────────────────

/// 远端归档回收站：拉取 `sync/trash/` 列表，单条 / 批量恢复到本机。
class DesktopRemoteTrashView extends StatefulWidget {
  const DesktopRemoteTrashView({
    required this.onLoad,
    required this.onRestore,
    this.onRestoreBatch,
    super.key,
  });

  /// 加载远端归档列表（装配层负责 listFiles + 下载归档 JSON + 解析）。
  final Future<List<RemoteTrashEntry>> Function() onLoad;

  /// 单条恢复回调；成功后组件内部把该条移出列表。
  final Future<void> Function(RemoteTrashEntry entry) onRestore;

  /// 可选批量恢复回调；不传时组件按顺序逐条调用 [onRestore]。
  final Future<void> Function(List<RemoteTrashEntry> entries)? onRestoreBatch;

  @override
  State<DesktopRemoteTrashView> createState() => _DesktopRemoteTrashViewState();
}

class _DesktopRemoteTrashViewState extends State<DesktopRemoteTrashView> {
  bool _loading = true;
  bool _batchRestoring = false;
  int _loadSeq = 0;
  List<RemoteTrashEntry> _entries = <RemoteTrashEntry>[];
  String? _error;
  final Set<String> _restoring = <String>{};
  final Set<String> _selected = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  Future<void> _reload() async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entries = await widget.onLoad();
      if (!mounted || seq != _loadSeq) {
        return;
      }
      setState(() {
        _entries = entries;
        _loading = false;
        _selected.clear();
      });
    } on Object catch (error) {
      if (!mounted || seq != _loadSeq) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _restoreOne(RemoteTrashEntry entry) async {
    if (!mounted || _restoring.contains(entry.noteId)) {
      return;
    }
    setState(() => _restoring.add(entry.noteId));
    try {
      await widget.onRestore(entry);
      if (!mounted) {
        return;
      }
      setState(() {
        _entries.removeWhere((e) => e.noteId == entry.noteId);
        _selected.remove(entry.noteId);
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() => _restoring.remove(entry.noteId));
      }
    }
  }

  Future<void> _restoreSelected() async {
    if (_batchRestoring) {
      return;
    }
    final selected =
        _entries.where((e) => _selected.contains(e.noteId)).toList();
    if (selected.isEmpty) {
      return;
    }
    setState(() => _batchRestoring = true);
    try {
      final batch = widget.onRestoreBatch;
      if (batch != null) {
        final selectedIds = <String>{for (final e in selected) e.noteId};
        await batch(selected);
        if (!mounted) {
          return;
        }
        setState(() {
          _entries.removeWhere((e) => selectedIds.contains(e.noteId));
          _selected.removeAll(selectedIds);
        });
      } else {
        for (final entry in selected) {
          if (!mounted) {
            break;
          }
          await _restoreOne(entry);
        }
      }
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() => _batchRestoring = false);
      }
    }
  }

  void _toggleOne(String id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
      } else {
        _selected.add(id);
      }
    });
  }

  void _toggleAll() {
    setState(() {
      if (_selected.length == _entries.length) {
        _selected.clear();
      } else {
        _selected.addAll(_entries.map((e) => e.noteId));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _TrashHeader(
          count: _entries.length,
          loading: _loading,
          onRefresh: _loading ? null : _reload,
        ),
        if (_error != null)
          _ErrorBar(
            message: _error!,
            onRetry: _reload,
          ),
        Expanded(child: _body()),
      ],
    );
  }

  Widget _body() {
    if (_loading && _entries.isEmpty) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 1.6),
        ),
      );
    }
    if (_entries.isEmpty) {
      return const DesktopEmptyState(
        glyph: SettingsGlyph.trash,
        title: '远端没有归档笔记',
        hint: '在其他设备删除并同步的笔记，会先归档到这里',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SelectAllRow(
          checked: _selected.length == _entries.length,
          label: '全选（${_entries.length}）',
          onToggle: _toggleAll,
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            itemCount: _entries.length,
            separatorBuilder: (_, __) =>
                Divider(height: 1, color: DesktopTokens.hairline(context)),
            itemBuilder: (context, index) {
              final entry = _entries[index];
              return _TrashRow(
                entry: entry,
                checked: _selected.contains(entry.noteId),
                restoring: _restoring.contains(entry.noteId),
                onToggle: () => _toggleOne(entry.noteId),
                onRestore: () => _restoreOne(entry),
              );
            },
          ),
        ),
        if (_selected.isNotEmpty)
          _BatchBar(
            count: _selected.length,
            restoring: _batchRestoring,
            onRestore: _batchRestoring ? null : _restoreSelected,
            onClear: _batchRestoring ? null : () => setState(_selected.clear),
          ),
      ],
    );
  }
}

// ── 头部 / 错误条 / 批量条 ───────────────────────────────────────────────────

class _TrashHeader extends StatelessWidget {
  const _TrashHeader({
    required this.count,
    required this.loading,
    required this.onRefresh,
  });

  final int count;
  final bool loading;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          Text('远端归档回收站', style: DesktopText.title(context)),
          const SizedBox(width: 8),
          Text(
            count == 0 ? '没有归档' : '$count 条归档',
            style: DesktopText.meta(context),
          ),
          const Spacer(),
          DesktopPaperIconButton(
            tooltip: '刷新远端归档列表',
            glyph: SettingsGlyph.refresh,
            onTap: onRefresh,
          ),
        ],
      ),
    );
  }
}

class _ErrorBar extends StatelessWidget {
  const _ErrorBar({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final danger = DesktopTokens.danger(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: danger.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: danger.withValues(alpha: 0.35)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  message,
                  style:
                      DesktopText.rowSnippet(context).copyWith(color: danger),
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: '重新读取远端归档列表',
                waitDuration: const Duration(milliseconds: 450),
                child: Semantics(
                  button: true,
                  label: '重试',
                  child: Material(
                    color: Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onRetry,
                      hoverColor: DesktopTokens.hover(context),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Text(
                          '重试',
                          style: DesktopText.navItem(context, selected: false)
                              .copyWith(color: danger, fontSize: 13),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BatchBar extends StatelessWidget {
  const _BatchBar({
    required this.count,
    required this.onRestore,
    required this.onClear,
    this.restoring = false,
  });

  final int count;
  final VoidCallback? onRestore;
  final VoidCallback? onClear;
  final bool restoring;

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final barContent = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Text(
            restoring ? '正在恢复 $count 条…' : '已选 $count 条',
            style: DesktopText.meta(context),
          ),
          const Spacer(),
          _BatchButton(
            label: restoring ? '恢复中…' : '恢复选中',
            tooltip: '把选中的 $count 条归档恢复到本机',
            onTap: onRestore,
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: '取消选择',
            waitDuration: const Duration(milliseconds: 450),
            child: Semantics(
              button: true,
              label: '取消选择',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onClear,
                  hoverColor: DesktopTokens.hover(context),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: SettingsIcon(
                      SettingsGlyph.close,
                      size: 15,
                      color: DesktopTokens.icon(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: isGlass
          ? LiquidGlassSurface(
              borderRadius: 16,
              tintColor:
                  isDark ? const Color(0xD2181B24) : const Color(0xD6FFFFFF),
              shadows: isDark
                  ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                  : DesktopLiquidGlassTokens.floatingPillShadow,
              enableCursorSpecular: false,
              child: barContent,
            )
          : DecoratedBox(
              decoration: BoxDecoration(
                color: DesktopTokens.elevatedSurface(context),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: DesktopTokens.hairline(context)),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.10),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: barContent,
            ),
    );
  }
}

class _BatchButton extends StatelessWidget {
  const _BatchButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final onAccent = DesktopTokens.onAccent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: onTap == null ? accent.withValues(alpha: 0.55) : accent,
          borderRadius: BorderRadius.circular(isGlass ? 999 : 6),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: accent.withValues(alpha: 0.85),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isGlass ? 14 : 12,
                vertical: 7,
              ),
              child: Text(
                label,
                style: DesktopText.navItem(context, selected: true).copyWith(
                  fontSize: 13,
                  color: onAccent,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 列表行 ───────────────────────────────────────────────────────────────────

class _SelectAllRow extends StatelessWidget {
  const _SelectAllRow({
    required this.checked,
    required this.label,
    required this.onToggle,
  });

  final bool checked;
  final String label;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: InkWell(
        onTap: onToggle,
        borderRadius: BorderRadius.circular(6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _RowCheckbox(checked: checked, onTap: onToggle),
            const SizedBox(width: 6),
            Text(label, style: DesktopText.meta(context)),
          ],
        ),
      ),
    );
  }
}

class _TrashRow extends StatelessWidget {
  const _TrashRow({
    required this.entry,
    required this.checked,
    required this.restoring,
    required this.onToggle,
    required this.onRestore,
  });

  final RemoteTrashEntry entry;
  final bool checked;
  final bool restoring;
  final VoidCallback onToggle;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final metaParts = <String>[
      if (entry.deletedAt != null)
        '删除于 ${TimeUtils.formatDateTime(entry.deletedAt!.toLocal())}',
      if (entry.sizeBytes != null) _formatSize(entry.sizeBytes),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _RowCheckbox(checked: checked, onTap: onToggle),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DesktopText.rowTitle(context),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    if (metaParts.isNotEmpty)
                      Text(
                        metaParts.join(' · '),
                        style: DesktopText.rowMeta(context),
                      ),
                    for (final tag in entry.tags)
                      Text('#$tag', style: DesktopText.rowMeta(context)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _RestoreButton(
            label: restoring ? '恢复中…' : '恢复',
            tooltip: restoring ? '正在恢复该归档' : '把这条归档恢复到本机',
            enabled: !restoring,
            onTap: onRestore,
          ),
        ],
      ),
    );
  }
}

class _RestoreButton extends StatelessWidget {
  const _RestoreButton({
    required this.label,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: enabled,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onTap : null,
            hoverColor: DesktopTokens.hover(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                label,
                style: DesktopText.navItem(context, selected: false).copyWith(
                  fontSize: 13,
                  color: enabled ? accent : DesktopTokens.faint(context),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RowCheckbox extends StatelessWidget {
  const _RowCheckbox({required this.checked, required this.onTap});

  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    return Tooltip(
      message: checked ? '取消选择' : '选择',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: checked ? '取消选择' : '选择',
        selected: checked,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: checked ? accent : DesktopTokens.hairline(context),
                  width: isGlass ? 1.4 : 1.0,
                ),
                color: checked
                    ? (isGlass ? accent : DesktopTokens.selectedWash(context))
                    : Colors.transparent,
              ),
              child: checked
                  ? Center(
                      child: SettingsIcon(
                        SettingsGlyph.check,
                        size: 12,
                        color: isGlass ? Colors.white : accent,
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}

String _formatSize(int? bytes) {
  if (bytes == null) {
    return '';
  }
  if (bytes < 1024) {
    return '$bytes B';
  }
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}
