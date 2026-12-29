import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/ai_insight_screen.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_remote_trash_section.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/screens/desktop/views/desktop_embedded_workspace.dart';
import 'package:inkpaper/screens/desktop/views/desktop_sync_conflict_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_todo_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_trash_view.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:inkpaper/screens/random_walk_screen.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:provider/provider.dart';

/// 右侧主工作区装配：按 [DesktopWorkspaceController.view] 渲染待办中心、
/// 最近删除、随机漫步、AI 洞察、问笔记、同步冲突与远端归档回收站。
/// 左侧导航栏由壳层保留常驻，不再 `pushNamed` 全屏覆盖。
class DesktopWorkspacePanel extends StatelessWidget {
  const DesktopWorkspacePanel({
    required this.onOpenNote,
    this.onLocalMutation,
    super.key,
  });

  /// 从待办 / 回收站等视图定位到原笔记（由壳层 flush 编辑器并切回三栏）。
  final Future<void> Function(String noteId) onOpenNote;

  /// 本地数据变更后回调（刷新回收站 / 冲突计数并通知自动同步调度器）。
  final VoidCallback? onLocalMutation;

  @override
  Widget build(BuildContext context) {
    final view =
        context.select<DesktopWorkspaceController, DesktopWorkspaceView>(
      (c) => c.view,
    );
    switch (view) {
      case DesktopWorkspaceView.notes:
        return const SizedBox.shrink();
      case DesktopWorkspaceView.todo:
        return _TodoWorkspace(
          onOpenNote: onOpenNote,
          onLocalMutation: onLocalMutation,
        );
      case DesktopWorkspaceView.trash:
        return _TrashWorkspace(onLocalMutation: onLocalMutation);
      case DesktopWorkspaceView.randomWalk:
        return const DesktopEmbeddedWorkspace(
          title: '随机漫步',
          maxContentWidth: double.infinity,
          scrollable: false,
          padding: EdgeInsets.zero,
          child: RandomWalkScreen(embedded: true),
        );
      case DesktopWorkspaceView.aiInsight:
        return const DesktopEmbeddedWorkspace(
          title: 'AI 洞察',
          maxContentWidth: double.infinity,
          scrollable: false,
          padding: EdgeInsets.zero,
          child: AiInsightScreen(embedded: true),
        );
      case DesktopWorkspaceView.noteChat:
        return const DesktopEmbeddedWorkspace(
          title: '问笔记',
          maxContentWidth: double.infinity,
          scrollable: false,
          padding: EdgeInsets.zero,
          child: NoteChatScreen(embedded: true),
        );
      case DesktopWorkspaceView.annualLetter:
        final l10n = AppLocalizationsSimple.of(context);
        final year = NotesQaService.resolveAnnualLetterYear();
        return DesktopEmbeddedWorkspace(
          title: l10n?.annualLetterTitle(year) ?? '$year 的一封信',
          maxContentWidth: double.infinity,
          scrollable: false,
          padding: EdgeInsets.zero,
          child: const NoteChatScreen(
            embedded: true,
            annualLetterMode: true,
          ),
        );
      case DesktopWorkspaceView.syncConflict:
        return _SyncConflictWorkspace(onLocalMutation: onLocalMutation);
      case DesktopWorkspaceView.remoteTrash:
        return DesktopEmbeddedWorkspace(
          title: '远端归档回收站',
          subtitle: '删除传播到远端时归档的笔记，可恢复到本机',
          maxContentWidth: 1040,
          scrollable: false,
          child: DesktopRemoteTrashSection(onChanged: onLocalMutation),
        );
    }
  }
}

class _TodoWorkspace extends StatefulWidget {
  const _TodoWorkspace({required this.onOpenNote, this.onLocalMutation});

  final Future<void> Function(String noteId) onOpenNote;
  final VoidCallback? onLocalMutation;

  @override
  State<_TodoWorkspace> createState() => _TodoWorkspaceState();
}

class _TodoWorkspaceState extends State<_TodoWorkspace> {
  List<DesktopTodoEntry> _entries = const <DesktopTodoEntry>[];
  final Map<String, Note> _notesById = <String, Note>{};
  final Map<String, Future<void>> _toggleQueues = <String, Future<void>>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_reload()));
  }

  static List<DesktopTodoEntry> _entriesForNote(Note note) {
    final todos = TodoParser.parseTodos(note.content);
    if (todos.isEmpty) {
      return const <DesktopTodoEntry>[];
    }
    final title = DesktopNoteText.titleOf(note.content).trim();
    final noteTitle = title.isEmpty ? '无标题笔记' : title;
    return <DesktopTodoEntry>[
      for (final item in todos)
        DesktopTodoEntry(
          noteId: note.id,
          noteTitle: noteTitle,
          todoText: item.text,
          lineIndex: item.lineNumber,
          checked: item.checked,
          tagLabels: note.tags,
        ),
    ];
  }

  Future<void> _reload() async {
    if (!mounted) {
      return;
    }
    try {
      final provider = context.read<AppProvider>();
      final notes = await provider.getAllVisibleNotes();
      final entries = <DesktopTodoEntry>[];
      final notesById = <String, Note>{};
      for (final note in notes) {
        final noteEntries = _entriesForNote(note);
        if (noteEntries.isEmpty) {
          continue;
        }
        notesById[note.id] = note;
        entries.addAll(noteEntries);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _notesById
          ..clear()
          ..addAll(notesById);
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _toggle(DesktopTodoToggle toggle) {
    // 同一笔记内的连续勾选串行执行，避免读到旧正文彼此覆盖；成功后原地刷新该笔记条目，免全库重载。
    final previous = _toggleQueues[toggle.noteId] ?? Future<void>.value();
    final next = previous.then((_) => _runSingleToggle(toggle));
    _toggleQueues[toggle.noteId] = next.whenComplete(() {
      if (identical(_toggleQueues[toggle.noteId], next)) {
        _toggleQueues.remove(toggle.noteId);
      }
    });
    return next;
  }

  Future<void> _runSingleToggle(DesktopTodoToggle toggle) async {
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    final note =
        _notesById[toggle.noteId] ?? provider.getNoteById(toggle.noteId);
    if (note == null) {
      return;
    }
    final updatedContent = TodoParser.toggleTodoAtLine(
      note.content,
      toggle.lineIndex,
    );
    if (updatedContent == note.content) {
      return;
    }
    final ok = await provider.updateNote(note, updatedContent);
    if (!ok || !mounted) {
      return;
    }
    final freshNote = provider.getNoteById(toggle.noteId) ??
        note.copyWith(content: updatedContent, updatedAt: DateTime.now());
    _notesById[toggle.noteId] = freshNote;
    final replacement = _entriesForNote(freshNote);
    final updatedEntries = <DesktopTodoEntry>[];
    var inserted = false;
    for (final entry in _entries) {
      if (entry.noteId == toggle.noteId) {
        if (!inserted) {
          updatedEntries.addAll(replacement);
          inserted = true;
        }
      } else {
        updatedEntries.add(entry);
      }
    }
    if (!inserted) {
      updatedEntries.addAll(replacement);
    }
    setState(() {
      _entries = updatedEntries;
    });
    widget.onLocalMutation?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Text('正在聚合全库待办…', style: DesktopText.meta(context)),
      );
    }
    if (_error != null) {
      return Center(
        child: Text('加载待办失败：$_error', style: DesktopText.meta(context)),
      );
    }
    return DesktopTodoView(
      entries: _entries,
      onToggleTodo: (toggle) => unawaited(_toggle(toggle)),
      onOpenNote: (noteId) => unawaited(widget.onOpenNote(noteId)),
    );
  }
}

class _TrashWorkspace extends StatefulWidget {
  const _TrashWorkspace({this.onLocalMutation});

  final VoidCallback? onLocalMutation;

  @override
  State<_TrashWorkspace> createState() => _TrashWorkspaceState();
}

class _TrashWorkspaceState extends State<_TrashWorkspace> {
  static const int _retentionDays = 30;

  List<DesktopTrashItem> _items = const <DesktopTrashItem>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_reload()));
  }

  Future<void> _reload() async {
    if (!mounted) {
      return;
    }
    try {
      final provider = context.read<AppProvider>();
      final notes = await provider.loadRecentlyDeletedNotes();
      final now = DateTime.now();
      final items = notes.map((note) {
        final title = DesktopNoteText.titleOf(note.content).trim();
        return DesktopTrashItem(
          id: note.id,
          title: title.isEmpty ? '无标题笔记' : title,
          snippet: DesktopNoteText.snippetOf(note.content),
          deletedAt: note.deletedAt,
          remainingDays: trashRemainingDays(
            note.deletedAt,
            now,
            _retentionDays,
          ),
          tagLabels: note.tags,
        );
      }).toList();
      if (!mounted) {
        return;
      }
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _restore(String id) async {
    final provider = context.read<AppProvider>();
    await provider.restoreRecentlyDeletedNote(id);
    await _reload();
    widget.onLocalMutation?.call();
  }

  Future<void> _restoreMany(Set<String> ids) async {
    final provider = context.read<AppProvider>();
    await provider.restoreRecentlyDeletedNotes(ids);
    await _reload();
    widget.onLocalMutation?.call();
  }

  Future<void> _purge(String id) async {
    final provider = context.read<AppProvider>();
    await provider.purgeRecentlyDeletedNote(id);
    await _reload();
    widget.onLocalMutation?.call();
  }

  Future<void> _purgeMany(Set<String> ids) async {
    final provider = context.read<AppProvider>();
    await provider.purgeRecentlyDeletedNotes(ids);
    await _reload();
    widget.onLocalMutation?.call();
  }

  Future<void> _emptyTrash() async {
    final provider = context.read<AppProvider>();
    await provider.purgeAllRecentlyDeletedNotes();
    await _reload();
    widget.onLocalMutation?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Text('正在读取回收站…', style: DesktopText.meta(context)),
      );
    }
    if (_error != null) {
      return Center(
        child: Text('加载回收站失败：$_error', style: DesktopText.meta(context)),
      );
    }
    return DesktopTrashView(
      items: _items,
      onRestore: (id) => unawaited(_restore(id)),
      onRestoreMany: (ids) => unawaited(_restoreMany(ids)),
      onPurge: (id) => unawaited(_purge(id)),
      onPurgeMany: (ids) => unawaited(_purgeMany(ids)),
      onEmptyTrash: () => unawaited(_emptyTrash()),
    );
  }
}

class _SyncConflictWorkspace extends StatefulWidget {
  const _SyncConflictWorkspace({this.onLocalMutation});

  final VoidCallback? onLocalMutation;

  @override
  State<_SyncConflictWorkspace> createState() => _SyncConflictWorkspaceState();
}

class _ConflictContext {
  const _ConflictContext({
    required this.record,
    required this.noteId,
    required this.localNote,
    required this.copyId,
    required this.remoteContent,
    required this.hasRemoteCopy,
  });

  final Map<String, dynamic> record;
  final String noteId;
  final Note? localNote;
  final String? copyId;
  final String remoteContent;
  final bool hasRemoteCopy;
}

class _SyncConflictWorkspaceState extends State<_SyncConflictWorkspace> {
  List<SyncConflictEntry> _entries = const <SyncConflictEntry>[];
  final Map<String, _ConflictContext> _contexts = <String, _ConflictContext>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_reload()));
  }

  /// 冲突副本正文开头带有引擎写入的提示引用块，对比 / 覆盖前剥掉。
  static String stripConflictBanner(String text) {
    const marker = '> ⚠️ 同步冲突副本：';
    if (!text.startsWith(marker)) {
      return text;
    }
    final sep = text.indexOf('\n\n');
    if (sep < 0) {
      return text.substring(marker.length).trimLeft();
    }
    return text.substring(sep + 2);
  }

  Future<void> _reload() async {
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    try {
      final records = await provider.readDesktopSyncConflictLog();
      final missingIds = <String>{};
      for (final record in records) {
        final noteId = record['noteId']?.toString() ?? '';
        if (noteId.isEmpty) {
          continue;
        }
        if (provider.getNoteById(noteId) == null) {
          missingIds.add(noteId);
        }
        final rawCopyId = record['conflictCopyId']?.toString();
        if (rawCopyId != null &&
            rawCopyId.isNotEmpty &&
            provider.getNoteById(rawCopyId) == null) {
          missingIds.add(rawCopyId);
        }
      }
      final fetchedList = missingIds.isEmpty
          ? const <Note>[]
          : await provider.databaseService.getNotesByIds(missingIds);
      final fetchedById = <String, Note>{
        for (final note in fetchedList) note.id: note,
      };

      final entries = <SyncConflictEntry>[];
      final contexts = <String, _ConflictContext>{};
      for (var i = 0; i < records.length; i++) {
        final record = records[i];
        final noteId = record['noteId']?.toString() ?? '';
        if (noteId.isEmpty) {
          continue;
        }
        final rawCopyId = record['conflictCopyId']?.toString();
        final copyId =
            (rawCopyId == null || rawCopyId.isEmpty) ? null : rawCopyId;
        final localNote = provider.getNoteById(noteId) ?? fetchedById[noteId];
        final copyNote = copyId == null
            ? null
            : (provider.getNoteById(copyId) ?? fetchedById[copyId]);
        final hasRemoteCopy = copyNote != null;
        final remoteContent =
            copyNote == null ? '' : stripConflictBanner(copyNote.content);
        final localContent = localNote?.content ?? '';
        final title = DesktopNoteText.titleOf(localContent).trim();
        final entryId = '$noteId#${record['at'] ?? i}';
        entries.add(
          SyncConflictEntry(
            id: entryId,
            title: title.isEmpty ? '无标题笔记' : title,
            localContent: localContent,
            remoteContent: remoteContent,
            localTags: localNote?.tags ?? const <String>[],
            remoteTags: copyNote?.tags ?? const <String>[],
            localUpdatedAt: localNote?.updatedAt,
            remoteUpdatedAt: copyNote?.updatedAt,
            reason: record['message']?.toString(),
            conflictCopyId: copyId,
            remoteDeviceName: record['deviceId']?.toString(),
            hasRemoteCopy: hasRemoteCopy,
          ),
        );
        contexts[entryId] = _ConflictContext(
          record: record,
          noteId: noteId,
          localNote: localNote,
          copyId: copyId,
          remoteContent: remoteContent,
          hasRemoteCopy: hasRemoteCopy,
        );
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
        _contexts
          ..clear()
          ..addAll(contexts);
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _finishConflict(
    _ConflictContext? ctx, {
    bool discardCopy = false,
  }) async {
    if (ctx == null) {
      return;
    }
    final provider = context.read<AppProvider>();
    if (discardCopy && ctx.copyId != null) {
      await provider.discardSyncConflictCopy(ctx.copyId!);
    }
    await provider.markDesktopSyncConflictResolved(ctx.record);
    await _reload();
    widget.onLocalMutation?.call();
  }

  Future<void> _handleKeepLocal(String id) async {
    await _finishConflict(_contexts[id], discardCopy: true);
  }

  Future<void> _handleKeepRemote(String id) async {
    final ctx = _contexts[id];
    if (ctx == null || !ctx.hasRemoteCopy) {
      return;
    }
    if (ctx.localNote != null) {
      final provider = context.read<AppProvider>();
      await provider.updateNote(ctx.localNote!, ctx.remoteContent);
    }
    await _finishConflict(ctx, discardCopy: true);
  }

  Future<void> _handleMergeAndSave(String id, String mergedContent) async {
    final ctx = _contexts[id];
    if (ctx == null) {
      return;
    }
    if (ctx.localNote != null) {
      final provider = context.read<AppProvider>();
      await provider.updateNote(ctx.localNote!, mergedContent);
    }
    await _finishConflict(ctx, discardCopy: true);
  }

  Future<void> _handleKeepBoth(String id) async {
    await _finishConflict(_contexts[id]);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Center(
        child: Text('正在读取同步冲突…', style: DesktopText.meta(context)),
      );
    }
    if (_error != null) {
      return Center(
        child: Text('读取同步冲突失败：$_error', style: DesktopText.meta(context)),
      );
    }
    return DesktopEmbeddedWorkspace(
      title: '同步冲突',
      subtitle: '本机与远端同时修改过的笔记，逐条选择保留哪一份',
      maxContentWidth: 1040,
      scrollable: false,
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 0),
      child: DesktopSyncConflictView(
        entries: _entries,
        onKeepLocal: (id) => unawaited(_handleKeepLocal(id)),
        onKeepRemote: (id) => unawaited(_handleKeepRemote(id)),
        onMergeAndSave: (id, merged) =>
            unawaited(_handleMergeAndSave(id, merged)),
        onKeepBoth: (id) => unawaited(_handleKeepBoth(id)),
        onRefresh: () => unawaited(_reload()),
      ),
    );
  }
}
