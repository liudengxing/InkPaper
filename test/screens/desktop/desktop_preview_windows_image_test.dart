import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/widgets/memos_markdown_renderer.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

class _PreviewFakeProvider extends AppProvider {
  _PreviewFakeProvider(this._item);

  final Note _item;

  @override
  bool get isInitialized => true;

  @override
  bool get isLoading => false;

  @override
  bool get hasMoreData => false;

  @override
  int get totalNotesCount => 1;

  @override
  List<Note> get notes => <Note>[_item];

  @override
  List<Note> get rawNotes => <Note>[_item];

  @override
  SortOrder get sortOrder => SortOrder.newest;

  @override
  Set<String> get pendingDeletedNoteIds => const <String>{};

  @override
  WebDavConfig get webDavConfig => const WebDavConfig();

  @override
  WebDavTransferResult? get lastWebDavResult => null;

  @override
  AppConfig get appConfig => AppConfig(aiApiPreset: AppConfig.AI_PRESET_CUSTOM);

  @override
  Note? getNoteById(String noteId) => noteId == _item.id ? _item : null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Note buildNote(String id, String content) {
    final now = DateTime(2026, 12, 25, 10);
    return Note(id: id, content: content, createdAt: now, updatedAt: now);
  }

  Future<void> pumpPane(
    WidgetTester tester, {
    required Note note,
    required AppProvider provider,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            AppLocalizationsSimple.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.lightTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 1100,
              height: 900,
              child: DesktopEditorPane(
                note: note,
                onCreated: (_) {},
                onDeleted: (_) {},
                onCancelDraft: () {},
                onTagTap: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pumpRealIo(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
  }

  Future<void> assertEyeCycleAndImageRendered(WidgetTester tester) async {
    expect(find.byType(DesktopEditorPane), findsOneWidget);
    expect(find.byType(EditorSplitView), findsOneWidget);
    expect(tester.takeException(), isNull);

    // edit → split（经更多菜单切换分栏预览）
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分栏预览'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await pumpRealIo(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(MemosMarkdownRenderer), findsWidgets);

    // split → preview（经更多菜单切换纯阅读预览）
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('纯阅读预览'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await pumpRealIo(tester);

    expect(tester.takeException(), isNull, reason: '预览切换不得红屏');
    expect(find.byType(MemosMarkdownRenderer), findsOneWidget);
    expect(find.byIcon(Icons.broken_image), findsNothing);
    expect(find.byType(Image), findsWidgets);
    final imageWidget = tester.widgetList<Image>(find.byType(Image)).first;
    expect(imageWidget.image, anyOf(isA<FileImage>(), isA<ResizeImage>()));
  }

  Future<void> unmountAndRelease(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    imageCache.clear();
    imageCache.clearLiveImages();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
  }

  group('桌面点眼睛预览 Windows file:// 图片', () {
    late Directory tempDir;
    const recordChannel = MethodChannel('com.llfbandit.record/messages');

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('win-preview-img-');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(recordChannel, (call) async {
        switch (call.method) {
          case 'create':
            return 1;
          case 'isRecording':
          case 'isPaused':
          case 'hasPermission':
          case 'isEncoderSupported':
            return false;
          default:
            return null;
        }
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(recordChannel, null);
      // Windows 解码流释放文件句柄略有滞后，有限重试清理临时目录。
      for (var attempt = 0; attempt < 5; attempt++) {
        if (!await tempDir.exists()) {
          break;
        }
        try {
          await tempDir.delete(recursive: true);
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    });

    testWidgets('(a) 新同步标准 file:///C:/... 真实 PNG 预览无异常、无破图', (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final imageDir = Directory(p.join(tempDir.path, '同步 图片'))
        ..createSync(recursive: true);
      final file = File(p.join(imageDir.path, '标准 图片.png'))
        ..writeAsBytesSync(pngBytes, flush: true);

      final standardUri = toLocalFileUri(file.path);
      expect(standardUri, startsWith('file:///'));

      final note = buildNote('std-1', '标准同步图片\n\n![图片]($standardUri)');
      final provider = _PreviewFakeProvider(note);
      addTearDown(provider.dispose);

      await pumpPane(tester, note: note, provider: provider);
      await assertEyeCycleAndImageRendered(tester);
      await unmountAndRelease(tester);
    });

    testWidgets(r'(b) 历史落库 file://C:\... 真实 PNG 预览不红屏且真实加载图片',
        skip: !Platform.isWindows, (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final dir = Directory(p.join(tempDir.path, '历史 图片'))
        ..createSync(recursive: true);
      final file = File(p.join(dir.path, '老图.png'))
        ..writeAsBytesSync(pngBytes, flush: true);

      // 历史落库形式：file:// + Windows 反斜杠路径（以及 %5C 变体另验）。
      final legacyRef = 'file://${file.path}';
      expect(legacyRef, startsWith('file://'));
      expect(legacyRef, contains(r'\'));

      final note = buildNote('legacy-1', '历史图片笔记\n\n![图片]($legacyRef)');
      final provider = _PreviewFakeProvider(note);
      addTearDown(provider.dispose);

      await pumpPane(tester, note: note, provider: provider);
      await assertEyeCycleAndImageRendered(tester);
      await unmountAndRelease(tester);
    });

    testWidgets('(c) 历史 file://C:%5C... 编码形式也不会 FormatException 或破图',
        skip: !Platform.isWindows, (tester) async {
      tester.view.physicalSize = const Size(1440, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final file = File(p.join(tempDir.path, 'encoded.png'))
        ..writeAsBytesSync(pngBytes, flush: true);
      // 把 `file:///C:/...` 转成 `file://C:%5C...` 形态。
      final standard = toLocalFileUri(file.path);
      final afterAuthority = standard.substring('file:///'.length); // C:/...
      final encodedLegacy =
          'file://${afterAuthority.replaceAll('/', '%5C')}'; // file://C:%5C...

      final note = buildNote('legacy-2', '编码旧图\n\n![图]($encodedLegacy)');
      final provider = _PreviewFakeProvider(note);
      addTearDown(provider.dispose);

      await pumpPane(tester, note: note, provider: provider);
      await assertEyeCycleAndImageRendered(tester);
      await unmountAndRelease(tester);
    });
  });
}
