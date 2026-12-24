import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';

class _FakeStore implements DesktopLayoutStore {
  final doubles = <String, double>{};
  final bools = <String, bool>{};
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
  });
}
