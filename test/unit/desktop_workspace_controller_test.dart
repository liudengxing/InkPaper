import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';

Note _note(String id) => Note(
      id: id,
      content: '正文 $id',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

void main() {
  group('DesktopWorkspaceController 选择态', () {
    test('selectNote 退出草稿并记录选中 id 与缓存', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);

      controller.selectNote(_note('n1'));

      expect(controller.selectedNoteId, 'n1');
      expect(controller.cachedSelectedNote?.id, 'n1');
      expect(controller.creatingDraft, isFalse);
      expect(controller.hasSelection, isTrue);
    });

    test('startNewNote 进入草稿态，onDraftCreated 落到新笔记', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);

      controller.startNewNote(seed: '#工作 ');
      expect(controller.creatingDraft, isTrue);
      expect(controller.draftSeed, '#工作 ');
      expect(controller.selectedNoteId, isNull);

      final note = _note('n2');
      controller.onDraftCreated(note);
      expect(controller.creatingDraft, isFalse);
      expect(controller.selectedNoteId, 'n2');
      expect(controller.draftSeed, isNull);
    });

    test('onNoteDeleted 仅在删的是当前选中项时清空选中', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);
      controller.selectNote(_note('keep'));

      controller.onNoteDeleted(_note('other'));
      expect(controller.selectedNoteId, 'keep');

      controller.onNoteDeleted(_note('keep'));
      expect(controller.selectedNoteId, isNull);
    });
  });

  group('DesktopWorkspaceController 分区与设置', () {
    test('selectSection 切换分区并清空标签选中', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);
      controller.selectTag('工作');

      controller.selectSection(DesktopSection.pinned);
      expect(controller.section, DesktopSection.pinned);
      expect(controller.activeTag, isNull);
    });

    test('openSettings / closeSettings 控制设置工作区显隐与 location', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);

      controller.openSettings('/webdav-settings');
      expect(controller.settingsOpen, isTrue);
      expect(controller.settingsLocation, '/webdav-settings');

      controller.closeSettings();
      expect(controller.settingsOpen, isFalse);
    });

    test('retagActiveTag 把当前旧标签路径跟随换成新路径', () {
      final controller = DesktopWorkspaceController();
      addTearDown(controller.dispose);
      controller.selectTag('旧分类/子项');

      controller.retagActiveTag('旧分类', '新分类');
      expect(controller.activeTag, '新分类/子项');
    });
  });
}
