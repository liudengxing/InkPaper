import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_editor_connector.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:provider/provider.dart';

Note _note(String id, String content) {
  final now = DateTime(2026, 12, 26, 12);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: now,
    updatedAt: now,
  );
}

class _EmptyProvider extends AppProvider {
  @override
  Note? getNoteById(String noteId) => null;

  @override
  List<Note> get notes => const <Note>[];
}

void main() {
  testWidgets(
      'DesktopEditorConnector 标签页标题优先回退 cachedNoteFor 与 tagIndex.allVisibleNotes',
      (tester) async {
    final cached = _note('n-cached', '缓存笔记标题\n正文');
    final indexed = _note('n-indexed', '索引笔记标题\n正文');
    final provider = _EmptyProvider();
    final workspace = DesktopWorkspaceController()
      ..openTab(cached.id, note: cached)
      ..openTab(indexed.id);
    final search = DesktopSearchController();
    final tagIndex = DesktopTagIndexController(
      fetchVisibleNotes: () async => <Note>[indexed],
    );
    addTearDown(provider.dispose);
    addTearDown(workspace.dispose);
    addTearDown(search.dispose);
    addTearDown(tagIndex.dispose);
    await tagIndex.reload();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppProvider>.value(value: provider),
          ChangeNotifierProvider<DesktopWorkspaceController>.value(
            value: workspace,
          ),
          ChangeNotifierProvider<DesktopSearchController>.value(value: search),
          ChangeNotifierProvider<DesktopTagIndexController>.value(
            value: tagIndex,
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DesktopEditorConnector(
              editorKey: GlobalKey(),
              onCreated: (_) {},
              onDeleted: (_) {},
              onCancelDraft: () {},
              onTagTap: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('缓存笔记标题'), findsOneWidget);
    expect(find.text('索引笔记标题'), findsOneWidget);
    expect(find.text('笔记'), findsNothing);
  });
}
