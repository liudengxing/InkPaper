import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/views/desktop_remote_trash_view.dart';
import 'package:provider/provider.dart';

/// 把 [DesktopRemoteTrashView] 接到 AppProvider / WebDavService：
/// - 加载：列出远端 `sync/trash/`，下载并解析每个归档 JSON；
/// - 恢复：写回本地数据库（先复活同 ID 软删行或覆盖），再清理远端归档文件。
class DesktopRemoteTrashSection extends StatelessWidget {
  const DesktopRemoteTrashSection({super.key, this.onChanged});

  /// 恢复成功后回调（主控用于刷新计数 / 触发自动同步标记）。
  final VoidCallback? onChanged;

  Future<List<RemoteTrashEntry>> _load(BuildContext context) async {
    final provider = context.read<AppProvider>();
    final service = await provider.ensureDesktopWebDavService();
    if (service == null) {
      throw StateError('请先启用并配置 WebDAV 同步');
    }
    final files = await service.listFiles('sync/trash/');
    final entries = <RemoteTrashEntry>[];
    for (final file in files) {
      final name = file.name;
      if (name == null ||
          (file.isDir ?? false) ||
          !name.toLowerCase().endsWith('.json')) {
        continue;
      }
      try {
        final raw = await service.downloadFile('sync/trash/$name');
        final decoded = jsonDecode(raw);
        if (decoded is! Map) {
          continue;
        }
        entries.add(
          RemoteTrashEntry.fromArchive(
            fileName: name,
            json: Map<String, dynamic>.from(decoded),
            sizeBytes: file.size,
          ),
        );
      } on Object {
        // 单个归档损坏/下载失败不影响其余条目展示。
      }
    }
    entries.sort((a, b) {
      final at = a.deletedAt;
      final bt = b.deletedAt;
      if (at == null && bt == null) {
        return 0;
      }
      if (at == null) {
        return 1;
      }
      if (bt == null) {
        return -1;
      }
      return bt.compareTo(at);
    });
    return entries;
  }

  Future<void> _restore(
    BuildContext context,
    RemoteTrashEntry entry,
  ) async {
    final provider = context.read<AppProvider>();
    final content = entry.content ?? '';
    final now = DateTime.now();
    final updatedAt = entry.updatedAt ?? entry.deletedAt ?? now;
    final createdAt = entry.deletedAt ?? updatedAt;
    final note = Note(
      id: entry.noteId,
      content: content,
      createdAt: createdAt,
      updatedAt: updatedAt,
      tags: entry.tags.isNotEmpty
          ? entry.tags
          : Note.extractTagsFromContent(content),
      creator: 'local',
    );
    final ok = await provider.restoreRemoteArchiveNote(note);
    if (!ok) {
      throw StateError('写回本地笔记失败');
    }
    final service = await provider.ensureDesktopWebDavService();
    if (service != null) {
      try {
        await service.deleteFile('sync/trash/${entry.archiveFileName}');
      } on Object {
        // 本地已恢复成功；远端归档清理失败不阻断，下次可重试。
      }
    }
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return DesktopRemoteTrashView(
      onLoad: () => _load(context),
      onRestore: (entry) => _restore(context, entry),
    );
  }
}
