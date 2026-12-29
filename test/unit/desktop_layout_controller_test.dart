import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';

class _FakeStore implements DesktopLayoutStore {
  final doubles = <String, double>{};
  final bools = <String, bool>{};
  final strings = <String, String>{};
  bool failOnRead = false;

  @override
  Future<double?> readDouble(String key) async {
    if (failOnRead) {
      throw StateError('read down');
    }
    return doubles[key];
  }

  @override
  Future<void> writeDouble(String key, double value) async {
    doubles[key] = value;
  }

  @override
  Future<bool?> readBool(String key) async {
    if (failOnRead) {
      throw StateError('read down');
    }
    return bools[key];
  }

  @override
  Future<void> writeBool(String key, bool value) async {
    bools[key] = value;
  }

  @override
  Future<String?> readString(String key) async {
    if (failOnRead) {
      throw StateError('read down');
    }
    return strings[key];
  }

  @override
  Future<void> writeString(String key, String value) async {
    strings[key] = value;
  }
}

void main() {
  group('DesktopLayoutController 默认值', () {
    test('空存储回退到与原硬编码一致的安全默认值', () async {
      final controller = DesktopLayoutController(store: _FakeStore());
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.navWidth, 224);
      expect(controller.listWidth, 316);
      expect(controller.navCollapsed, isFalse);
      expect(controller.zenMode, isFalse);
      expect(controller.previewMode, isFalse);
    });

    test('读取失败时保留安全默认值，不阻塞界面', () async {
      final store = _FakeStore()..failOnRead = true;
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);

      await controller.load();

      expect(controller.navWidth, 224);
      expect(controller.listWidth, 316);
      expect(controller.navCollapsed, isFalse);
    });
  });

  group('DesktopLayoutController 持久化', () {
    test('宽度 / 折叠 / 禅模式 / 预览模式写入存储并可被新实例读回', () async {
      final store = _FakeStore();
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();

      controller.setNavWidth(260);
      controller.setListWidth(360);
      controller.setNavCollapsed(true);
      controller.setZenMode(true);
      controller.setPreviewMode(true);

      expect(store.doubles[DesktopLayoutController.keyNavWidth], 260);
      expect(store.doubles[DesktopLayoutController.keyListWidth], 360);
      expect(store.bools[DesktopLayoutController.keyNavCollapsed], isTrue);
      expect(store.bools[DesktopLayoutController.keyZenMode], isTrue);
      expect(store.bools[DesktopLayoutController.keyPreviewMode], isTrue);

      // 新实例从同一存储恢复。
      final restored = DesktopLayoutController(store: store);
      addTearDown(restored.dispose);
      await restored.load();

      expect(restored.navWidth, 260);
      expect(restored.listWidth, 360);
      expect(restored.navCollapsed, isTrue);
      expect(restored.zenMode, isTrue);
      expect(restored.previewMode, isTrue);
    });

    test('宽度越界时按纸本规范范围钳制后再持久化', () async {
      final store = _FakeStore();
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();

      controller.setNavWidth(100); // 低于最小 180
      expect(controller.navWidth, 180);
      expect(store.doubles[DesktopLayoutController.keyNavWidth], 180);

      controller.setListWidth(999); // 高于最大 460
      expect(controller.listWidth, 460);
      expect(store.doubles[DesktopLayoutController.keyListWidth], 460);
    });

    test('拖拽过程中 persist=false 不写盘，flushWidthPersistence 时一次性落盘', () async {
      final store = _FakeStore();
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();

      var notifications = 0;
      controller.addListener(() => notifications++);

      controller.setNavWidth(250, persist: false);
      expect(controller.navWidth, 250);
      expect(store.doubles[DesktopLayoutController.keyNavWidth], isNull);
      expect(notifications, 1);

      // 小于 0.5px 抖动短路，不重复通知
      controller.setNavWidth(250.2, persist: false);
      expect(notifications, 1);

      controller.flushWidthPersistence();
      expect(store.doubles[DesktopLayoutController.keyNavWidth], 250);
    });
  });

  group('DesktopLayoutController 编辑器三态视图', () {
    test('edit / split / preview 三态写入字符串键并可被新实例读回', () async {
      for (final mode in EditorViewMode.values) {
        final store = _FakeStore();
        final controller = DesktopLayoutController(store: store);
        addTearDown(controller.dispose);
        await controller.load();
        expect(controller.viewMode, EditorViewMode.edit, reason: '默认纯编辑');

        controller.setViewMode(mode);
        await Future<void>.delayed(Duration.zero);
        expect(
          store.strings[DesktopLayoutController.keyEditorViewMode],
          mode.persistenceName,
        );
        expect(
          store.bools[DesktopLayoutController.keyPreviewMode],
          mode == EditorViewMode.preview,
          reason: '旧布尔键同步写入，便于降级回退',
        );

        final restored = DesktopLayoutController(store: store);
        addTearDown(restored.dispose);
        await restored.load();
        expect(restored.viewMode, mode);
        expect(restored.previewMode, mode == EditorViewMode.preview);
      }
    });

    test('仅有旧布尔键 true 时回退为纯阅读预览', () async {
      final store = _FakeStore()
        ..bools[DesktopLayoutController.keyPreviewMode] = true;
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.viewMode, EditorViewMode.preview);
    });

    test('字符串键非法时回退到旧布尔键；都没有则为纯编辑', () async {
      final store = _FakeStore()
        ..strings[DesktopLayoutController.keyEditorViewMode] = 'bogus';
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.viewMode, EditorViewMode.edit);

      final store2 = _FakeStore()
        ..strings[DesktopLayoutController.keyEditorViewMode] = 'bogus'
        ..bools[DesktopLayoutController.keyPreviewMode] = true;
      final controller2 = DesktopLayoutController(store: store2);
      addTearDown(controller2.dispose);
      await controller2.load();
      expect(controller2.viewMode, EditorViewMode.preview);
    });

    test('旧版持久化 split 一次性迁移到 edit，此后显式切换 split 正常保留', () async {
      final store = _FakeStore()
        ..strings[DesktopLayoutController.keyEditorViewMode] = 'split';
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();
      await Future<void>.delayed(Duration.zero);

      expect(controller.viewMode, EditorViewMode.edit);
      expect(
        store.bools[DesktopLayoutController.keyLivePreviewMigrated],
        isTrue,
      );
      expect(
        store.strings[DesktopLayoutController.keyEditorViewMode],
        EditorViewMode.edit.persistenceName,
      );
      expect(store.bools[DesktopLayoutController.keyPreviewMode], isFalse);

      // 此后用户在 v2.0 显式选择 split，新实例应保持 split。
      controller.setViewMode(EditorViewMode.split);
      await Future<void>.delayed(Duration.zero);

      final restored = DesktopLayoutController(store: store);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.viewMode, EditorViewMode.split);
    });
  });

  group('DesktopLayoutController 纸面皮肤', () {
    test('默认 cleanWhite，写入 warmPaper 后可被新实例恢复', () async {
      final store = _FakeStore();
      final controller = DesktopLayoutController(store: store);
      addTearDown(controller.dispose);
      await controller.load();
      expect(controller.paperSkin, DesktopPaperSkin.cleanWhite);

      controller.setPaperSkin(DesktopPaperSkin.warmPaper);
      await Future<void>.delayed(Duration.zero);
      expect(
        store.strings[DesktopLayoutController.keyPaperSkin],
        DesktopPaperSkin.warmPaper.persistenceName,
      );

      final restored = DesktopLayoutController(store: store);
      addTearDown(restored.dispose);
      await restored.load();
      expect(restored.paperSkin, DesktopPaperSkin.warmPaper);
    });
  });
}
