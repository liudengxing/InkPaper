// ============================================================================
// WP-11 · WebDAV 同步冲突对比视图（桌面纸本风）
//
// 组成：
// - 纯模型 [SyncConflictEntry]：本地 / 远端两侧的正文、标签、更新时间与冲突原因；
// - 纯函数行级 Diff [computeLineDiff]：LCS 求最长公共子序列，产出对齐编辑脚本，
//   高亮新增 / 删除 / 修改行；
// - 左右双栏对比视图（窄宽自动堆叠），四条决策回调：保留本地 / 保留远端 /
//   合并后保存 / 保留双份。
//
// 接线（主控第三步）：条目列表由 `readSyncConflictLog()` 读出后，结合本地笔记
// 与冲突副本组装成 [SyncConflictEntry]；决策回调接到 `AppProvider` 的
// 保存 / 覆盖 / 双份保留流程。本组件不直接访问数据库或平台通道。
// ============================================================================

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

// ── 纯模型与 Diff 算法 ────────────────────────────────────────────────────────

/// 一条待解决的同步冲突。
class SyncConflictEntry {
  const SyncConflictEntry({
    required this.id,
    required this.title,
    required this.localContent,
    required this.remoteContent,
    this.localTags = const <String>[],
    this.remoteTags = const <String>[],
    this.localUpdatedAt,
    this.remoteUpdatedAt,
    this.reason,
    this.conflictCopyId,
    this.remoteDeviceName,
    this.hasRemoteCopy = true,
  });

  /// 本地笔记 ID（冲突日志里的 `noteId`）。
  final String id;

  /// 展示用标题（一般取本地正文首行）。
  final String title;

  /// 本机当前正文。
  final String localContent;

  /// 远端冲突副本正文。
  final String remoteContent;

  /// 本机标签。
  final List<String> localTags;

  /// 远端标签。
  final List<String> remoteTags;

  /// 本机最近更新时间。
  final DateTime? localUpdatedAt;

  /// 远端最近更新时间。
  final DateTime? remoteUpdatedAt;

  /// 冲突原因 / 冲突日志消息。
  final String? reason;

  /// 远端版本另存的冲突副本 ID（若引擎已落盘）。
  final String? conflictCopyId;

  /// 远端设备名（用于面板副标题）。
  final String? remoteDeviceName;

  /// 远端冲突副本是否存在（为 false 时禁用「保留远端」，避免空正文覆盖本地）。
  final bool hasRemoteCopy;
}

/// Diff 行类型：未变 / 远端新增 / 本机删除 / 双方修改。
enum DiffLineKind { unchanged, added, removed, modified }

/// 一行对齐后的 Diff 结果。
class DiffRow {
  const DiffRow({
    required this.kind,
    this.localText,
    this.remoteText,
    this.localLineNo,
    this.remoteLineNo,
  });

  final DiffLineKind kind;

  /// 本机侧文本（删除 / 修改行有值；新增行为 null）。
  final String? localText;

  /// 远端侧文本（新增 / 修改行有值；删除行为 null）。
  final String? remoteText;

  /// 本机侧行号（从 1 开始，便于对照）。
  final int? localLineNo;

  /// 远端侧行号。
  final int? remoteLineNo;

  bool get hasLocal => localText != null;
  bool get hasRemote => remoteText != null;
}

List<String> _splitLines(String text) {
  if (text.isEmpty) {
    return const <String>[];
  }
  return const LineSplitter().convert(text);
}

/// 行级 Diff：以 LCS 为骨架做对齐编辑脚本，相邻的「本机删除 + 远端新增」
/// 配对为「修改」行；未配对的保留删除 / 新增语义。
///
/// 先剥离首尾公共未变行，仅对真正发生变化的中间区间跑 LCS；若极端大文档
/// 变化区间超过 `maxLcsCells`，回退到线性对比避免 UI 线程卡顿或内存飙升。
List<DiffRow> computeLineDiff(String localText, String remoteText) {
  const maxLcsCells = 250000;
  final a = _splitLines(localText);
  final b = _splitLines(remoteText);
  final n = a.length;
  final m = b.length;

  var prefix = 0;
  while (prefix < n && prefix < m && a[prefix] == b[prefix]) {
    prefix += 1;
  }
  var suffix = 0;
  while (suffix < n - prefix &&
      suffix < m - prefix &&
      a[n - 1 - suffix] == b[m - 1 - suffix]) {
    suffix += 1;
  }

  final rows = <DiffRow>[
    for (var p = 0; p < prefix; p += 1)
      DiffRow(
        kind: DiffLineKind.unchanged,
        localText: a[p],
        remoteText: b[p],
        localLineNo: p + 1,
        remoteLineNo: p + 1,
      ),
  ];

  final midN = n - prefix - suffix;
  final midM = m - prefix - suffix;
  if (midN > 0 || midM > 0) {
    final raw = <DiffRow>[];
    if (midN * midM <= maxLcsCells) {
      final dp = List<List<int>>.generate(
        midN + 1,
        (_) => List<int>.filled(midM + 1, 0),
      );
      for (var i = midN - 1; i >= 0; i -= 1) {
        for (var j = midM - 1; j >= 0; j -= 1) {
          dp[i][j] = a[prefix + i] == b[prefix + j]
              ? dp[i + 1][j + 1] + 1
              : (dp[i + 1][j] >= dp[i][j + 1] ? dp[i + 1][j] : dp[i][j + 1]);
        }
      }

      var i = 0;
      var j = 0;
      while (i < midN || j < midM) {
        if (i < midN && j < midM && a[prefix + i] == b[prefix + j]) {
          raw.add(
            DiffRow(
              kind: DiffLineKind.unchanged,
              localText: a[prefix + i],
              remoteText: b[prefix + j],
              localLineNo: prefix + i + 1,
              remoteLineNo: prefix + j + 1,
            ),
          );
          i += 1;
          j += 1;
        } else if (j == midM || (i < midN && dp[i + 1][j] >= dp[i][j + 1])) {
          raw.add(
            DiffRow(
              kind: DiffLineKind.removed,
              localText: a[prefix + i],
              localLineNo: prefix + i + 1,
            ),
          );
          i += 1;
        } else {
          raw.add(
            DiffRow(
              kind: DiffLineKind.added,
              remoteText: b[prefix + j],
              remoteLineNo: prefix + j + 1,
            ),
          );
          j += 1;
        }
      }
    } else {
      // 超长冲突文档变化区间过大时走线性降级，避免 O(N*M) 内存与主线程阻塞。
      for (var i = 0; i < midN; i += 1) {
        raw.add(
          DiffRow(
            kind: DiffLineKind.removed,
            localText: a[prefix + i],
            localLineNo: prefix + i + 1,
          ),
        );
      }
      for (var j = 0; j < midM; j += 1) {
        raw.add(
          DiffRow(
            kind: DiffLineKind.added,
            remoteText: b[prefix + j],
            remoteLineNo: prefix + j + 1,
          ),
        );
      }
    }

    // 相邻的 removed / added 配对为 modified。
    var k = 0;
    while (k < raw.length) {
      if (raw[k].kind != DiffLineKind.removed) {
        rows.add(raw[k]);
        k += 1;
        continue;
      }
      var removedEnd = k;
      while (removedEnd < raw.length &&
          raw[removedEnd].kind == DiffLineKind.removed) {
        removedEnd += 1;
      }
      var addedEnd = removedEnd;
      while (
          addedEnd < raw.length && raw[addedEnd].kind == DiffLineKind.added) {
        addedEnd += 1;
      }
      final removedRun = raw.sublist(k, removedEnd);
      final addedRun = raw.sublist(removedEnd, addedEnd);
      final pairs = removedRun.length < addedRun.length
          ? removedRun.length
          : addedRun.length;
      for (var p = 0; p < pairs; p += 1) {
        rows.add(
          DiffRow(
            kind: DiffLineKind.modified,
            localText: removedRun[p].localText,
            remoteText: addedRun[p].remoteText,
            localLineNo: removedRun[p].localLineNo,
            remoteLineNo: addedRun[p].remoteLineNo,
          ),
        );
      }
      for (var p = pairs; p < removedRun.length; p += 1) {
        rows.add(removedRun[p]);
      }
      for (var p = pairs; p < addedRun.length; p += 1) {
        rows.add(addedRun[p]);
      }
      k = addedEnd;
    }
  }

  for (var s = 0; s < suffix; s += 1) {
    final ai = n - suffix + s;
    final bi = m - suffix + s;
    rows.add(
      DiffRow(
        kind: DiffLineKind.unchanged,
        localText: a[ai],
        remoteText: b[bi],
        localLineNo: ai + 1,
        remoteLineNo: bi + 1,
      ),
    );
  }
  return rows;
}

// ── 视图 ─────────────────────────────────────────────────────────────────────

/// 同步冲突对比视图：左侧冲突条目列表，右侧左右双栏 Diff 与决策条。
class DesktopSyncConflictView extends StatefulWidget {
  const DesktopSyncConflictView({
    required this.entries,
    required this.onKeepLocal,
    required this.onKeepRemote,
    required this.onMergeAndSave,
    required this.onKeepBoth,
    this.onRefresh,
    super.key,
  });

  /// 待解决的冲突条目（空列表展示空态）。
  final List<SyncConflictEntry> entries;

  /// 保留本机版本：id 为冲突条目 ID。
  final ValueChanged<String> onKeepLocal;

  /// 保留远端版本：用远端冲突副本覆盖本机。
  final ValueChanged<String> onKeepRemote;

  /// 合并后保存：mergedContent 为编辑器里确认的合并结果。
  final void Function(String id, String mergedContent) onMergeAndSave;

  /// 保留双份：本机版本与远端冲突副本都保留。
  final ValueChanged<String> onKeepBoth;

  /// 可选：刷新条目列表（重新读取冲突日志）。
  final VoidCallback? onRefresh;

  @override
  State<DesktopSyncConflictView> createState() =>
      _DesktopSyncConflictViewState();
}

class _DesktopSyncConflictViewState extends State<DesktopSyncConflictView> {
  String? _selectedId;
  late final TextEditingController _mergedController;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.entries.isEmpty ? null : widget.entries.first.id;
    _mergedController = TextEditingController(
      text: _activeEntry?.localContent ?? '',
    );
  }

  @override
  void didUpdateWidget(DesktopSyncConflictView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldSelectedId = _selectedId;
    final ids = widget.entries.map((e) => e.id).toSet();
    if (_selectedId == null || !ids.contains(_selectedId)) {
      _selectedId = widget.entries.isEmpty ? null : widget.entries.first.id;
    }
    final entry = _activeEntry;
    if (entry == null) {
      return;
    }
    SyncConflictEntry? oldEntry;
    for (final candidate in oldWidget.entries) {
      if (candidate.id == entry.id) {
        oldEntry = candidate;
        break;
      }
    }
    final selectionChanged = oldSelectedId != _selectedId;
    final localChanged =
        oldEntry != null && oldEntry.localContent != entry.localContent;
    if (selectionChanged || localChanged) {
      _mergedController.text = entry.localContent;
    }
  }

  @override
  void dispose() {
    _mergedController.dispose();
    super.dispose();
  }

  String? _diffEntryId;
  String? _diffLocalContent;
  String? _diffRemoteContent;
  List<DiffRow> _cachedDiffRows = const <DiffRow>[];

  List<DiffRow> _diffRowsFor(SyncConflictEntry entry) {
    if (_diffEntryId == entry.id &&
        _diffLocalContent == entry.localContent &&
        _diffRemoteContent == entry.remoteContent) {
      return _cachedDiffRows;
    }
    _diffEntryId = entry.id;
    _diffLocalContent = entry.localContent;
    _diffRemoteContent = entry.remoteContent;
    _cachedDiffRows = computeLineDiff(entry.localContent, entry.remoteContent);
    return _cachedDiffRows;
  }

  SyncConflictEntry? get _activeEntry {
    for (final entry in widget.entries) {
      if (entry.id == _selectedId) {
        return entry;
      }
    }
    return widget.entries.isEmpty ? null : widget.entries.first;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty) {
      return const DesktopEmptyConflictState();
    }
    final entry = _activeEntry!;
    final rows = _diffRowsFor(entry);

    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumns = constraints.maxWidth >= 720;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ConflictHeader(
              count: widget.entries.length,
              onRefresh: widget.onRefresh,
            ),
            Expanded(
              child: twoColumns
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _ConflictList(
                          entries: widget.entries,
                          selectedId: entry.id,
                          onSelect: (id) => setState(() {
                            _selectedId = id;
                            final next =
                                widget.entries.firstWhere((e) => e.id == id);
                            _mergedController.text = next.localContent;
                          }),
                        ),
                        Expanded(
                          child: _ConflictDetail(
                            entry: entry,
                            rows: rows,
                            twoColumns: true,
                            mergedController: _mergedController,
                            onKeepLocal: () => widget.onKeepLocal(entry.id),
                            onKeepRemote: () => widget.onKeepRemote(entry.id),
                            onMergeAndSave: () => widget.onMergeAndSave(
                              entry.id,
                              _mergedController.text,
                            ),
                            onKeepBoth: () => widget.onKeepBoth(entry.id),
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _ConflictChips(
                          entries: widget.entries,
                          selectedId: entry.id,
                          onSelect: (id) => setState(() {
                            _selectedId = id;
                            final next =
                                widget.entries.firstWhere((e) => e.id == id);
                            _mergedController.text = next.localContent;
                          }),
                        ),
                        Expanded(
                          child: _ConflictDetail(
                            entry: entry,
                            rows: rows,
                            twoColumns: false,
                            mergedController: _mergedController,
                            onKeepLocal: () => widget.onKeepLocal(entry.id),
                            onKeepRemote: () => widget.onKeepRemote(entry.id),
                            onMergeAndSave: () => widget.onMergeAndSave(
                              entry.id,
                              _mergedController.text,
                            ),
                            onKeepBoth: () => widget.onKeepBoth(entry.id),
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

// ── 头部 / 列表 / 选择条 ─────────────────────────────────────────────────────

class _ConflictHeader extends StatelessWidget {
  const _ConflictHeader({required this.count, this.onRefresh});

  final int count;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: isGlass
              ? const EdgeInsets.fromLTRB(18, 14, 16, 10)
              : const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Text('同步冲突', style: DesktopText.title(context)),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                  color: DesktopTokens.warning(context).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(isGlass ? 999 : 6),
                ),
                child: Text(
                  '$count 待处理',
                  style: DesktopText.meta(context).copyWith(
                    color: DesktopTokens.warning(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              if (onRefresh != null)
                DesktopPaperIconButton(
                  tooltip: '重新读取冲突日志',
                  glyph: SettingsGlyph.refresh,
                  onTap: onRefresh,
                ),
            ],
          ),
        ),
        if (isGlass) DesktopTokens.hairlineDivider(context),
      ],
    );
  }
}

class _ConflictList extends StatelessWidget {
  const _ConflictList({
    required this.entries,
    required this.selectedId,
    required this.onSelect,
  });

  final List<SyncConflictEntry> entries;
  final String selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 240,
      decoration: DesktopTokens.paneDivider(context),
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: entries.length,
        separatorBuilder: (_, __) =>
            Divider(height: 1, color: DesktopTokens.hairline(context)),
        itemBuilder: (context, index) {
          final entry = entries[index];
          final selected = entry.id == selectedId;
          return _ConflictListItem(
            entry: entry,
            selected: selected,
            onTap: () => onSelect(entry.id),
          );
        },
      ),
    );
  }
}

class _ConflictListItem extends StatelessWidget {
  const _ConflictListItem({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final SyncConflictEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    return Tooltip(
      message: entry.title,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '冲突条目 ${entry.title}',
        child: Material(
          color: selected
              ? DesktopTokens.selectedWash(context)
              : Colors.transparent,
          child: InkWell(
            onTap: onTap,
            hoverColor: DesktopTokens.hover(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: selected ? accent : Colors.transparent,
                      borderRadius: BorderRadius.circular(1),
                    ),
                    child: const SizedBox(width: 2, height: 28),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DesktopText.rowTitle(
                            context,
                            selected: selected,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          entry.reason ?? '两台设备同时修改了这篇笔记',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DesktopText.rowSnippet(context),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ConflictChips extends StatelessWidget {
  const _ConflictChips({
    required this.entries,
    required this.selectedId,
    required this.onSelect,
  });

  final List<SyncConflictEntry> entries;
  final String selectedId;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final entry in entries)
            _ConflictChip(
              label: entry.title,
              selected: entry.id == selectedId,
              onTap: () => onSelect(entry.id),
            ),
        ],
      ),
    );
  }
}

class _ConflictChip extends StatelessWidget {
  const _ConflictChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final shape = StadiumBorder(
      side: BorderSide(
        color: selected ? accent : DesktopTokens.hairline(context),
      ),
    );
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '冲突条目 $label',
        child: Material(
          color: selected
              ? DesktopTokens.selectedWash(context)
              : Colors.transparent,
          shape: shape,
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.navItem(context, selected: selected),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ── 详情：Diff 双栏 + 决策条 ─────────────────────────────────────────────────

class _ConflictDetail extends StatelessWidget {
  const _ConflictDetail({
    required this.entry,
    required this.rows,
    required this.twoColumns,
    required this.mergedController,
    required this.onKeepLocal,
    required this.onKeepRemote,
    required this.onMergeAndSave,
    required this.onKeepBoth,
  });

  final SyncConflictEntry entry;
  final List<DiffRow> rows;
  final bool twoColumns;
  final TextEditingController mergedController;
  final VoidCallback onKeepLocal;
  final VoidCallback onKeepRemote;
  final VoidCallback onMergeAndSave;
  final VoidCallback onKeepBoth;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ConflictMeta(entry: entry),
          const SizedBox(height: 12),
          _DiffPanel(
            rows: rows,
            twoColumns: twoColumns,
            localTags: entry.localTags,
            remoteTags: entry.remoteTags,
            remoteDeviceName: entry.remoteDeviceName,
            localUpdatedAt: entry.localUpdatedAt,
            remoteUpdatedAt: entry.remoteUpdatedAt,
          ),
          const SizedBox(height: 12),
          _MergeEditor(controller: mergedController),
          const SizedBox(height: 12),
          _DecisionBar(
            onKeepLocal: onKeepLocal,
            onKeepRemote: entry.hasRemoteCopy ? onKeepRemote : null,
            onMergeAndSave: onMergeAndSave,
            onKeepBoth: onKeepBoth,
          ),
        ],
      ),
    );
  }
}

class _ConflictMeta extends StatelessWidget {
  const _ConflictMeta({required this.entry});

  final SyncConflictEntry entry;

  @override
  Widget build(BuildContext context) {
    final reason = entry.reason;
    final device = entry.remoteDeviceName;
    final metaParts = <String>[
      if (device != null && device.isNotEmpty) '远端设备：$device',
      if (entry.localUpdatedAt != null)
        '本机 ${_formatTime(entry.localUpdatedAt!)}',
      if (entry.remoteUpdatedAt != null)
        '远端 ${_formatTime(entry.remoteUpdatedAt!)}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(entry.title, style: DesktopText.title(context)),
        if (reason != null && reason.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(reason, style: DesktopText.rowSnippet(context)),
        ],
        if (metaParts.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(metaParts.join(' · '), style: DesktopText.rowMeta(context)),
        ],
      ],
    );
  }
}

class _DiffPanel extends StatelessWidget {
  const _DiffPanel({
    required this.rows,
    required this.twoColumns,
    required this.localTags,
    required this.remoteTags,
    required this.remoteDeviceName,
    required this.localUpdatedAt,
    required this.remoteUpdatedAt,
  });

  final List<DiffRow> rows;
  final bool twoColumns;
  final List<String> localTags;
  final List<String> remoteTags;
  final String? remoteDeviceName;
  final DateTime? localUpdatedAt;
  final DateTime? remoteUpdatedAt;

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: isGlass ? DesktopTokens.contentCardSurface(context) : null,
        borderRadius: BorderRadius.circular(isGlass ? 14 : 10),
        border: Border.all(
          color: isGlass
              ? DesktopTokens.contentCardBorder(context)
              : DesktopTokens.hairline(context),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DiffPanelHeader(
            localTags: localTags,
            remoteTags: remoteTags,
            twoColumns: twoColumns,
            remoteDeviceName: remoteDeviceName,
          ),
          Divider(height: 1, color: DesktopTokens.hairline(context)),
          if (rows.length > 80)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) => _DiffRow(
                  row: rows[index],
                  twoColumns: twoColumns,
                ),
              ),
            )
          else
            for (final row in rows)
              _DiffRow(
                row: row,
                twoColumns: twoColumns,
              ),
        ],
      ),
    );
  }
}

class _DiffPanelHeader extends StatelessWidget {
  const _DiffPanelHeader({
    required this.localTags,
    required this.remoteTags,
    required this.twoColumns,
    required this.remoteDeviceName,
  });

  final List<String> localTags;
  final List<String> remoteTags;
  final bool twoColumns;
  final String? remoteDeviceName;

  @override
  Widget build(BuildContext context) {
    final localHeader = _sideHeader(
      context,
      title: '本机版本',
      tags: localTags,
      tint: DesktopTokens.accent(context),
    );
    final remoteHeader = _sideHeader(
      context,
      title: '远端版本${remoteDeviceName == null ? '' : ' · $remoteDeviceName'}',
      tags: remoteTags,
      tint: DesktopTokens.danger(context),
    );
    if (twoColumns) {
      return Row(
        children: [
          Expanded(child: localHeader),
          Container(
            width: 1,
            height: 36,
            color: DesktopTokens.hairline(context),
          ),
          Expanded(child: remoteHeader),
        ],
      );
    }
    return Column(
      children: [localHeader, remoteHeader],
    );
  }

  Widget _sideHeader(
    BuildContext context, {
    required String title,
    required List<String> tags,
    required Color tint,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Text(
            title,
            style: DesktopText.sectionLabel(context).copyWith(color: tint),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(
              spacing: 6,
              children: [
                for (final tag in tags)
                  Text(
                    '#$tag',
                    style: DesktopText.rowMeta(context),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DiffRow extends StatelessWidget {
  const _DiffRow({required this.row, required this.twoColumns});

  final DiffRow row;
  final bool twoColumns;

  @override
  Widget build(BuildContext context) {
    final (localCell, remoteCell) = _cells(context);
    if (twoColumns) {
      return DecoratedBox(
        decoration: BoxDecoration(color: _wash(context)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Prefix(kind: row.kind),
            Expanded(child: localCell),
            Expanded(child: remoteCell),
          ],
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(color: _wash(context)),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Prefix(kind: row.kind),
              Expanded(child: localCell),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Prefix(kind: row.kind),
              Expanded(child: remoteCell),
            ],
          ),
        ],
      ),
    );
  }

  (Widget, Widget) _cells(BuildContext context) {
    switch (row.kind) {
      case DiffLineKind.unchanged:
        return (
          _Cell(text: row.localText, tint: null, faded: true),
          _Cell(text: row.remoteText, tint: null, faded: true),
        );
      case DiffLineKind.added:
        return (
          const _Cell(text: null, tint: null, faded: true),
          _Cell(
            text: row.remoteText,
            tint: DesktopTokens.accent(context),
            faded: false,
          ),
        );
      case DiffLineKind.removed:
        return (
          _Cell(
            text: row.localText,
            tint: DesktopTokens.danger(context),
            faded: false,
          ),
          const _Cell(text: null, tint: null, faded: true),
        );
      case DiffLineKind.modified:
        return (
          _Cell(
            text: row.localText,
            tint: DesktopTokens.warning(context),
            faded: false,
          ),
          _Cell(
            text: row.remoteText,
            tint: DesktopTokens.warning(context),
            faded: false,
          ),
        );
    }
  }

  Color? _wash(BuildContext context) {
    switch (row.kind) {
      case DiffLineKind.unchanged:
        return null;
      case DiffLineKind.added:
        return DesktopTokens.accent(context).withValues(alpha: 0.06);
      case DiffLineKind.removed:
        return DesktopTokens.danger(context).withValues(alpha: 0.06);
      case DiffLineKind.modified:
        return DesktopTokens.warning(context).withValues(alpha: 0.06);
    }
  }
}

class _Prefix extends StatelessWidget {
  const _Prefix({required this.kind});

  final DiffLineKind kind;

  @override
  Widget build(BuildContext context) {
    final (symbol, color) = switch (kind) {
      DiffLineKind.unchanged => ('·', DesktopTokens.faint(context)),
      DiffLineKind.added => ('+', DesktopTokens.accent(context)),
      DiffLineKind.removed => ('−', DesktopTokens.danger(context)),
      DiffLineKind.modified => ('~', DesktopTokens.warning(context)),
    };
    return SizedBox(
      width: 24,
      child: Text(
        symbol,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({required this.text, required this.tint, required this.faded});

  final String? text;
  final Color? tint;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    final content = text ?? '';
    if (content.isEmpty) {
      return const SizedBox(height: 22);
    }
    final ink = Theme.of(context).colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
      child: Text(
        content,
        softWrap: true,
        style: DesktopText.body(context).copyWith(
          color: tint ?? ink.withValues(alpha: faded ? 0.55 : 0.86),
          height: 1.6,
        ),
      ),
    );
  }
}

class _MergeEditor extends StatelessWidget {
  const _MergeEditor({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 12 : 8);
    final borderColor = isGlass
        ? DesktopTokens.contentCardBorder(context)
        : DesktopTokens.hairline(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('合并结果（可编辑）', style: DesktopText.sectionLabel(context)),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          minLines: 4,
          maxLines: 12,
          style: DesktopText.body(context),
          decoration: InputDecoration(
            filled: isGlass,
            fillColor:
                isGlass ? DesktopTokens.contentCardSurface(context) : null,
            hoverColor: Colors.transparent,
            hintText: '在此整理合并后的正文，保存后写回本机笔记',
            hintStyle: DesktopText.rowSnippet(context),
            border: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(color: borderColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(color: borderColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: radius,
              borderSide: BorderSide(
                color: DesktopTokens.accent(context),
                width: 1.2,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DecisionBar extends StatelessWidget {
  const _DecisionBar({
    required this.onKeepLocal,
    required this.onKeepRemote,
    required this.onMergeAndSave,
    required this.onKeepBoth,
  });

  final VoidCallback onKeepLocal;
  final VoidCallback? onKeepRemote;
  final VoidCallback onMergeAndSave;
  final VoidCallback onKeepBoth;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _DecisionButton(
          label: '保留本地',
          tooltip: '保留本机版本，放弃远端冲突副本',
          onTap: onKeepLocal,
          primary: true,
        ),
        _DecisionButton(
          label: '保留远端',
          tooltip: onKeepRemote == null ? '远端冲突副本不存在或已删除' : '用远端版本覆盖本机笔记',
          onTap: onKeepRemote,
        ),
        _DecisionButton(
          label: '合并后保存',
          tooltip: '把上方编辑器里的合并结果写回本机',
          onTap: onMergeAndSave,
        ),
        _DecisionButton(
          label: '保留双份',
          tooltip: '本机版本与远端冲突副本都保留',
          onTap: onKeepBoth,
        ),
      ],
    );
  }
}

class _DecisionButton extends StatelessWidget {
  const _DecisionButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final String tooltip;
  final VoidCallback? onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    final foreground = !enabled
        ? DesktopTokens.faint(context)
        : (primary ? DesktopTokens.onAccent(context) : accent);
    final bgColor = primary && enabled
        ? accent
        : (isGlass && enabled
            ? DesktopTokens.contentCardSurface(context)
            : Colors.transparent);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: Material(
          color: bgColor,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: isGlass && !primary && enabled
                ? BorderSide(color: DesktopTokens.contentCardBorder(context))
                : BorderSide.none,
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: primary
                ? accent.withValues(alpha: 0.85)
                : DesktopTokens.hover(context),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isGlass ? 16 : 14,
                vertical: 8,
              ),
              child: Text(
                label,
                style: DesktopText.navItem(context, selected: primary)
                    .copyWith(color: foreground, fontSize: 13.5),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 空态：没有待处理冲突。
class DesktopEmptyConflictState extends StatelessWidget {
  const DesktopEmptyConflictState({super.key});

  @override
  Widget build(BuildContext context) {
    return const DesktopEmptyState(
      glyph: SettingsGlyph.warning,
      title: '暂无同步冲突',
      hint: '两台设备同时编辑同一篇笔记时，冲突会出现在这里',
    );
  }
}

String _formatTime(DateTime time) {
  final local = time.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
