import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/draft_service.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 草稿箱：列出编辑器自动暂存的草稿，可继续编辑或删除。
///
/// 草稿默认保留 [DraftService.retention]，过期后打开本页时自动清理。
class DraftBoxScreen extends StatefulWidget {
  const DraftBoxScreen({super.key});

  @override
  State<DraftBoxScreen> createState() => _DraftBoxScreenState();
}

class _DraftBoxScreenState extends State<DraftBoxScreen> {
  final DraftService _draftService = DraftService();
  List<NoteDraft> _drafts = const [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadDrafts();
  }

  Future<void> _loadDrafts() async {
    final drafts = await _draftService.list();
    if (!mounted) {
      return;
    }
    setState(() {
      _drafts = drafts;
      _isLoading = false;
    });
  }

  Future<void> _openDraft(NoteDraft draft) async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    Note? linkedNote;
    final draftNoteId = draft.noteId;
    if (draftNoteId != null && draftNoteId.isNotEmpty) {
      linkedNote = appProvider.getNoteById(draftNoteId) ??
          await appProvider.databaseService.getNoteById(draftNoteId);
      if (!mounted) {
        return;
      }
    }
    final note = linkedNote;

    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => NoteEditor(
        initialContent: draft.content,
        currentNoteId: note?.id,
        preserveDraftOnClose: true,
        onSave: (content) async {
          if (content.trim().isEmpty) {
            return null;
          }
          if (note != null) {
            await appProvider.updateNote(note, content);
            return note.id;
          } else {
            final created = await appProvider.createNote(content);
            return created.id;
          }
        },
      ),
    );

    await _loadDrafts();
  }

  Future<void> _deleteDraft(NoteDraft draft) async {
    await _draftService.clear(draft.draftId);
    await _loadDrafts();
    if (mounted) {
      SnackBarUtils.showInfo(context, '草稿已删除');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '草稿箱',
      children: _isLoading
          ? const [
              Padding(
                padding: EdgeInsets.only(top: 160),
                child: Center(child: CircularProgressIndicator()),
              ),
            ]
          : _drafts.isEmpty
              ? [_buildEmptyState(context)]
              : [
                  SettingsSection(
                    children: [
                      for (final draft in _drafts)
                        _buildDraftRow(context, draft),
                    ],
                  ),
                ],
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final secondaryTextColor = SettingsPalette.subtitle(context);
    return Padding(
      padding: const EdgeInsets.only(top: 140),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsIcon(
            SettingsGlyph.draft,
            size: 48,
            color: secondaryTextColor,
          ),
          const SizedBox(height: 12),
          Text(
            '暂无草稿',
            style: TextStyle(fontSize: 16, color: secondaryTextColor),
          ),
          const SizedBox(height: 8),
          Text(
            '编辑笔记时会自动暂存，误关编辑器也能在这里找回',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: secondaryTextColor),
          ),
        ],
      ),
    );
  }

  /// 单条草稿：纸本目录行，外框由 SettingsSection 的发丝线承担，不再用卡片。
  Widget _buildDraftRow(BuildContext context, NoteDraft draft) {
    final theme = Theme.of(context);
    final textColor = theme.colorScheme.onSurface;
    final secondaryTextColor = SettingsPalette.subtitle(context);

    return InkWell(
      borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
      onTap: () => _openDraft(draft),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          SettingsMetrics.rowHorizontalPadding,
          12,
          SettingsMetrics.rowHorizontalPadding,
          2,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SettingsIcon(
                draft.isNewNote ? SettingsGlyph.plus : SettingsGlyph.editNote,
                color: SettingsPalette.accent(context),
              ),
            ),
            const SizedBox(width: SettingsMetrics.iconGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          draft.isNewNote ? '新笔记草稿' : '编辑草稿',
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                            color: textColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        _formatTime(draft.updatedAt),
                        style: TextStyle(
                          fontSize: 12.5,
                          color: SettingsPalette.value(context),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _previewText(draft.content),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: secondaryTextColor,
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => _deleteDraft(draft),
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 32),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: SettingsIcon(
                        SettingsGlyph.trash,
                        size: 15,
                        color: secondaryTextColor,
                      ),
                      label: Text(
                        '删除',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: secondaryTextColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _previewText(String content) {
    final withoutImages = content.replaceAll(
      RegExp(r'!\[[^\]]*\]\([^)]*\)'),
      '[图片]',
    );
    final normalized = withoutImages.replaceAll(RegExp(r'\s+'), ' ').trim();
    return normalized.isEmpty ? '（空白草稿）' : normalized;
  }

  String _formatTime(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inMinutes < 1) {
      return '刚刚';
    }
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes} 分钟前';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours} 小时前';
    }
    if (diff.inDays < 7) {
      return '${diff.inDays} 天前';
    }
    return '${time.month}月${time.day}日';
  }
}
