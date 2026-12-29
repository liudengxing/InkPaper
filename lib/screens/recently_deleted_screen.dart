import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/recording_cleanup_service.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/time_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 「最近删除」：软删笔记的回收站，支持恢复与彻底删除。
class RecentlyDeletedScreen extends StatefulWidget {
  const RecentlyDeletedScreen({super.key});

  /// 回收站保留期，超过后访问本页时自动清理。
  static const Duration retention = Duration(days: 30);

  @override
  State<RecentlyDeletedScreen> createState() => _RecentlyDeletedScreenState();
}

class _RecentlyDeletedScreenState extends State<RecentlyDeletedScreen> {
  static final RegExp _headingPrefixRegex = RegExp(r'^#{1,6}\s*');

  bool _isLoading = true;
  bool _purgedExpiredOnce = false;
  bool _purgingAll = false;
  final Set<String> _busyIds = <String>{};
  List<Note> _notes = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final provider = context.read<AppProvider>();
    if (_notes.isEmpty) {
      setState(() => _isLoading = true);
    }

    // 过期回收站数据只在首次进入本页时惰性清理一次，避免刷新/单条操作反复写库。
    if (!_purgedExpiredOnce) {
      _purgedExpiredOnce = true;
      try {
        final db = DatabaseService();
        // 先记下要到期的 id，删完笔记行后把它们的录音一起清掉（6.2 第 5 条）。
        final expiredIds = await db
            .getDeletedNoteIdsOlderThan(RecentlyDeletedScreen.retention);
        await db.purgeDeletedNotesOlderThan(RecentlyDeletedScreen.retention);
        if (expiredIds.isNotEmpty) {
          await RecordingCleanupService().purgeForNotes(expiredIds);
        }
      } on Object catch (e) {
        debugPrint('最近删除: 过期清理失败: $e');
      }
    }

    final notes = await provider.loadRecentlyDeletedNotes();

    if (!mounted) {
      return;
    }
    setState(() {
      _notes = notes;
      _isLoading = false;
    });
  }

  Future<void> _restore(Note note) async {
    if (_purgingAll || _busyIds.contains(note.id)) {
      return;
    }
    setState(() => _busyIds.add(note.id));
    try {
      final l10n = AppLocalizationsSimple.of(context);
      final provider = context.read<AppProvider>();
      final restored = await provider.restoreRecentlyDeletedNote(note.id);
      if (!mounted) {
        return;
      }
      if (restored) {
        setState(() {
          _notes = _notes.where((n) => n.id != note.id).toList(growable: false);
        });
        SnackBarUtils.showSuccess(context, l10n?.noteRestored ?? '笔记已恢复');
      } else {
        SnackBarUtils.showError(
          context,
          l10n?.restoreFailedRetry ?? '恢复失败，请重试',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(note.id));
      }
    }
  }

  Future<void> _purge(Note note) async {
    if (_purgingAll || _busyIds.contains(note.id)) {
      return;
    }
    final l10n = AppLocalizationsSimple.of(context);
    final confirmed = await _confirm(
      title: l10n?.purgeForever ?? '彻底删除',
      content: l10n?.purgeForeverMessage ?? '这条笔记将被永久删除，无法恢复。',
      confirmText: l10n?.purgeForever ?? '彻底删除',
    );
    if (confirmed != true || !mounted) {
      return;
    }

    setState(() => _busyIds.add(note.id));
    try {
      final purged =
          await context.read<AppProvider>().purgeRecentlyDeletedNote(note.id);
      if (!mounted) {
        return;
      }
      if (purged) {
        setState(() {
          _notes = _notes.where((n) => n.id != note.id).toList(growable: false);
        });
        SnackBarUtils.showSuccess(context, l10n?.notePurged ?? '已彻底删除');
      } else {
        SnackBarUtils.showError(
          context,
          l10n?.deleteFailedRetry ?? '删除失败，请重试',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busyIds.remove(note.id));
      }
    }
  }

  Future<void> _purgeAll() async {
    if (_purgingAll) {
      return;
    }
    final l10n = AppLocalizationsSimple.of(context);
    final confirmed = await _confirm(
      title: l10n?.purgeAllTitle ?? '清空最近删除',
      content: l10n?.purgeAllMessage(_notes.length) ??
          '最近删除中的 ${_notes.length} 条笔记将被永久删除，无法恢复。',
      confirmText: l10n?.purgeAllAction ?? '全部删除',
    );
    if (confirmed != true || !mounted) {
      return;
    }

    setState(() => _purgingAll = true);
    try {
      final removed =
          await context.read<AppProvider>().purgeAllRecentlyDeletedNotes();
      if (!mounted) {
        return;
      }
      setState(() => _notes = const []);
      SnackBarUtils.showSuccess(
        context,
        l10n?.purgeAllSuccess(removed) ?? '已彻底删除 $removed 条笔记',
      );
    } finally {
      if (mounted) {
        setState(() => _purgingAll = false);
      }
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String content,
    required String confirmText,
  }) =>
      showSettingsConfirmDialog(
        context,
        title: title,
        message: content,
        cancelLabel: AppLocalizationsSimple.of(context)?.cancel ?? '取消',
        confirmLabel: confirmText,
        destructive: true,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsScaffold(
      title: l10n?.recentlyDeleted ?? '最近删除',
      actions: [
        if (_notes.isNotEmpty)
          IconButton(
            tooltip: l10n?.emptyTrashAction ?? '清空',
            icon: SettingsIcon(
              SettingsGlyph.trash,
              size: 21,
              color: SettingsPalette.accent(context),
            ),
            onPressed: _purgeAll,
          ),
      ],
      scrollable: false,
      padding: EdgeInsets.zero,
      children: [
        Expanded(child: _buildBody(Theme.of(context))),
      ],
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_notes.isEmpty) {
      final l10n = AppLocalizationsSimple.of(context);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsIcon(
              SettingsGlyph.trash,
              size: 48,
              color: SettingsPalette.chevron(context),
            ),
            const SizedBox(height: 14),
            Text(
              l10n?.recentlyDeletedEmpty ?? '最近删除是空的',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                color: SettingsPalette.subtitle(context),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l10n?.recentlyDeletedRetention(
                    RecentlyDeletedScreen.retention.inDays,
                  ) ??
                  '删除的笔记会在这里保留 '
                      '${RecentlyDeletedScreen.retention.inDays} 天',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
                color: SettingsPalette.chevron(context),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(
          SettingsMetrics.pageHorizontalPadding,
          8,
          SettingsMetrics.pageHorizontalPadding,
          32,
        ),
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: _notes.length,
        separatorBuilder: (_, __) => Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: SettingsMetrics.rowHorizontalPadding,
          ),
          child: Container(
            height: 1,
            color: SettingsPalette.divider(context),
          ),
        ),
        itemBuilder: (context, index) {
          final note = _notes[index];
          return _buildNoteItem(note, theme);
        },
      ),
    );
  }

  Widget _buildNoteItem(Note note, ThemeData theme) {
    final l10n = AppLocalizationsSimple.of(context);
    final preview = _previewText(note.content);
    final deletedAt = note.deletedAt;
    final String subtitle;
    if (deletedAt == null) {
      subtitle = l10n?.deletedAtUnknown ?? '删除时间未知';
    } else {
      final formatted = TimeUtils.formatDateTime(deletedAt);
      final label = l10n?.deletedAtLabel(formatted) ?? '删除于 $formatted';
      final relative =
          l10n?.relativeTime(deletedAt) ?? TimeUtils.getRelativeTime(deletedAt);
      final wrapped = l10n?.relativeTimeInParens(relative) ?? '（$relative）';
      subtitle = '$label$wrapped';
    }

    final errorColor = theme.brightness == Brightness.dark
        ? const Color(0xFFE08A78)
        : const Color(0xFFB4533F);

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsMetrics.rowHorizontalPadding,
        vertical: 11,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  preview.isEmpty ? (l10n?.untitledNote ?? '无标题笔记') : preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: SettingsPalette.subtitle(context),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n?.noteCharCount(note.content.length) ??
                      '共 ${note.content.length} 字',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: SettingsPalette.chevron(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: l10n?.restoreAction ?? '恢复',
            visualDensity: VisualDensity.compact,
            icon: SettingsIcon(
              SettingsGlyph.history,
              color: SettingsPalette.icon(context),
            ),
            onPressed: _purgingAll || _busyIds.contains(note.id)
                ? null
                : () => _restore(note),
          ),
          IconButton(
            tooltip: l10n?.purgeForever ?? '彻底删除',
            visualDensity: VisualDensity.compact,
            icon: SettingsIcon(
              SettingsGlyph.trash,
              color: errorColor,
            ),
            onPressed: _purgingAll || _busyIds.contains(note.id)
                ? null
                : () => _purge(note),
          ),
        ],
      ),
    );
  }

  String _previewText(String content) {
    for (final line in content.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      return trimmed.replaceFirst(_headingPrefixRegex, '');
    }
    return '';
  }
}
