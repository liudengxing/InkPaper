import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/views/desktop_remote_trash_view.dart';
import 'package:provider/provider.dart';

class _ArchiveMeta {
  const _ArchiveMeta({
    this.createdAt,
    this.isPinned = false,
    this.reminderTime,
  });

  final DateTime? createdAt;
  final bool isPinned;
  final DateTime? reminderTime;
}

/// 把 [DesktopRemoteTrashView] 接到 AppProvider / WebDavService：
/// - 加载：列出远端 `<fullSyncPath>sync/trash/`，下载并解析每个归档 JSON；
/// - 恢复：写回本地数据库（保留原始创建时间、置顶与提醒），再清理远端归档文件。
class DesktopRemoteTrashSection extends StatefulWidget {
  const DesktopRemoteTrashSection({super.key, this.onChanged});

  /// 恢复成功后回调（主控用于刷新计数 / 触发自动同步标记）。
  final VoidCallback? onChanged;

  @override
  State<DesktopRemoteTrashSection> createState() =>
      _DesktopRemoteTrashSectionState();
}

class _DesktopRemoteTrashSectionState extends State<DesktopRemoteTrashSection> {
  final Map<String, _ArchiveMeta> _archiveMeta = <String, _ArchiveMeta>{};

  String _resolveTrashDir(String? fullSyncPath) {
    final raw = fullSyncPath?.trim() ?? '';
    if (raw.isEmpty) {
      return 'sync/trash/';
    }
    final baseDir = raw.endsWith('/') ? raw : '$raw/';
    return '${baseDir}sync/trash/';
  }

  Future<List<RemoteTrashEntry>> _load(BuildContext context) async {
    final provider = context.read<AppProvider>();
    final service = await provider.ensureDesktopWebDavService();
    if (service == null) {
      throw StateError('请先启用并配置 WebDAV 同步');
    }
    final trashDir = _resolveTrashDir(service.config?.fullSyncPath);
    final files = await service.listFiles(trashDir);
    final jsonFiles = files.where((file) {
      final name = file.name;
      return name != null &&
          !(file.isDir ?? false) &&
          name.toLowerCase().endsWith('.json');
    }).toList(growable: false);

    final entries = <RemoteTrashEntry>[];
    final parsedMeta = <String, _ArchiveMeta>{};
    var cursor = 0;
    const maxConcurrency = 5;
    final workerCount =
        jsonFiles.length < maxConcurrency ? jsonFiles.length : maxConcurrency;

    Future<void> worker() async {
      while (cursor < jsonFiles.length) {
        final file = jsonFiles[cursor++];
        final name = file.name!;
        try {
          final raw = await service.downloadFile('$trashDir$name');
          final decoded = jsonDecode(raw);
          if (decoded is! Map) {
            continue;
          }
          final map = Map<String, dynamic>.from(decoded);
          final entry = RemoteTrashEntry.fromArchive(
            fileName: name,
            json: map,
            sizeBytes: file.size,
          );
          parsedMeta[name] = _ArchiveMeta(
            createdAt: DateTime.tryParse(map['createdAt']?.toString() ?? ''),
            isPinned: map['isPinned'] == true,
            reminderTime:
                DateTime.tryParse(map['reminderTime']?.toString() ?? ''),
          );
          entries.add(entry);
        } on Object {
          // 单个归档损坏/下载失败不影响其余条目展示。
        }
      }
    }

    if (workerCount > 0) {
      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
    }
    _archiveMeta
      ..clear()
      ..addAll(parsedMeta);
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
    final meta = _archiveMeta[entry.archiveFileName];
    final content = entry.content ?? '';
    final now = DateTime.now();
    final updatedAt = entry.updatedAt ?? entry.deletedAt ?? now;
    final createdAt = meta?.createdAt ?? entry.deletedAt ?? updatedAt;
    final note = Note(
      id: entry.noteId,
      content: content,
      createdAt: createdAt,
      updatedAt: updatedAt,
      tags: entry.tags.isNotEmpty
          ? entry.tags
          : Note.extractTagsFromContent(content),
      isPinned: meta?.isPinned ?? false,
      reminderTime: meta?.reminderTime,
      creator: 'local',
    );
    final ok = await provider.restoreRemoteArchiveNote(note);
    if (!ok) {
      throw StateError('写回本地笔记失败');
    }
    final service = await provider.ensureDesktopWebDavService();
    if (service != null) {
      final trashDir = _resolveTrashDir(service.config?.fullSyncPath);
      try {
        await service.deleteFile('$trashDir${entry.archiveFileName}');
      } on Object {
        // 本地已恢复成功；远端归档清理失败不阻断，下次可重试。
      }
    }
    _archiveMeta.remove(entry.archiveFileName);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    return DesktopRemoteTrashView(
      onLoad: () => _load(context),
      onRestore: (entry) => _restore(context, entry),
    );
  }
}
