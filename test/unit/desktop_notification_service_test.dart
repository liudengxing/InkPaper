// ============================================================================
// WP-12 · DesktopNotificationService 单元测试
// 覆盖：初始化幂等 / 非 Windows 短路 / 标题正文下发 / 点击路由 / 关闭与清除 /
// 重复点击不串号 / 适配器异常降级 / 释放。
// 全程注入 fake 适配器，不触碰真实 local_notifier 平台通道。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_notification_service.dart';

/// 内存 fake 通知适配器：记录展示 / 关闭调用，可模拟初始化 / 展示失败。
class FakeNotificationAdapter implements DesktopNotificationAdapter {
  final List<DesktopNotificationDescriptor> shown =
      <DesktopNotificationDescriptor>[];
  final List<String> closed = <String>[];
  int closeAllCalls = 0;
  int disposeCalls = 0;
  bool setupFail = false;
  bool notifyFail = false;

  @override
  Future<void> setup({required String appName}) async {
    if (setupFail) {
      throw StateError('setup failed');
    }
  }

  @override
  Future<void> notify(DesktopNotificationDescriptor descriptor) async {
    if (notifyFail) {
      throw StateError('notify failed');
    }
    shown.add(descriptor);
  }

  @override
  Future<void> close(String identifier) async {
    closed.add(identifier);
  }

  @override
  Future<void> closeAll() async {
    closeAllCalls += 1;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

DesktopNotificationService _buildService({
  FakeNotificationAdapter? adapter,
  bool isWindows = true,
}) {
  return DesktopNotificationService(
    adapter: adapter ?? FakeNotificationAdapter(),
    isWindows: isWindows,
  );
}

void main() {
  group('初始化与平台短路', () {
    test('ensureInitialized 幂等，重复调用只 setup 一次', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();
      await service.ensureInitialized();

      expect(service.isInitialized, isTrue);
      expect(adapter.shown, isEmpty);
    });

    test('非 Windows 环境短路：不初始化、不展示', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter, isWindows: false);

      await service.ensureInitialized();
      final identifier = await service.show(title: '提醒', body: '正文');

      expect(service.isPlatformEnabled, isFalse);
      expect(identifier, isNull);
      expect(adapter.shown, isEmpty);
    });

    test('setup 失败降级记录 lastError，不向外抛出', () async {
      final adapter = FakeNotificationAdapter()..setupFail = true;
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(service.isInitialized, isFalse);
      expect(service.lastError, isNotNull);
      expect(service.lastError, contains('setup failed'));
    });
  });

  group('展示与点击路由', () {
    test('标题 / 正文原样下发到适配器', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);

      await service.show(title: '该写速记了', body: '下午三点的提醒');

      expect(adapter.shown.length, 1);
      expect(adapter.shown.first.title, '该写速记了');
      expect(adapter.shown.first.body, '下午三点的提醒');
    });

    test('点击通知按映射路由到 onNotificationTap 的 noteId / reminderId', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);
      String? tappedNoteId;
      String? tappedReminderId;
      service.configureCallbacks(
        onNotificationTap: (noteId, reminderId) {
          tappedNoteId = noteId;
          tappedReminderId = reminderId;
        },
      );

      await service.show(
        title: '提醒',
        noteId: 'note-uuid-1',
        reminderId: 'reminder-42',
      );

      adapter.shown.single.onClick?.call();

      expect(tappedNoteId, 'note-uuid-1');
      expect(tappedReminderId, 'reminder-42');
    });

    test('两条通知点击互不串号，且点击后移除绑定不重复触发', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);
      final taps = <List<String?>>[];
      service.configureCallbacks(
        onNotificationTap: (noteId, reminderId) => taps.add(
          <String?>[noteId, reminderId],
        ),
      );

      await service.show(title: '第一条', noteId: 'note-1');
      await service.show(title: '第二条', noteId: 'note-2');

      adapter.shown[1].onClick?.call();
      adapter.shown[0].onClick?.call();
      adapter.shown[0].onClick?.call();

      expect(taps, <List<String?>>[
        <String?>['note-2', null],
        <String?>['note-1', null],
      ]);
      expect(service.activeNotificationCount, 0);
    });

    test('通知 onClose 回调移除绑定表记录', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);

      await service.show(title: '待关闭', noteId: 'note-close');
      expect(service.activeNotificationCount, 1);

      adapter.shown.single.onClose?.call();
      expect(service.activeNotificationCount, 0);
    });

    test('无点击回调时点击安全忽略', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);

      await service.show(title: '提醒');
      adapter.shown.single.onClick?.call();

      expect(service.lastError, isNull);
    });
  });

  group('关闭与清除', () {
    test('close 关闭指定通知并下发适配器', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);
      final first = await service.show(title: '第一条');
      await service.show(title: '第二条');

      await service.close(first!);

      expect(adapter.closed, <String>[first]);
      expect(service.activeNotificationCount, 1);
    });

    test('closeAll 清除全部通知', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);
      await service.show(title: '第一条');
      await service.show(title: '第二条');

      await service.closeAll();

      expect(adapter.closeAllCalls, 1);
      expect(service.activeNotificationCount, 0);
    });

    test('关闭不存在的通知安全忽略', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);

      await service.close('not-exist');

      expect(adapter.closed, isEmpty);
    });
  });

  group('失败降级与释放', () {
    test('notify 失败返回 null 并记录 lastError，不向外抛出', () async {
      final adapter = FakeNotificationAdapter()..notifyFail = true;
      final service = _buildService(adapter: adapter);

      final identifier = await service.show(title: '提醒');

      expect(identifier, isNull);
      expect(service.lastError, isNotNull);
      expect(service.lastError, contains('notify failed'));
      expect(service.activeNotificationCount, 0);
    });

    test('dispose 释放适配器并复位初始化状态', () async {
      final adapter = FakeNotificationAdapter();
      final service = _buildService(adapter: adapter);
      await service.show(title: '提醒');

      await service.dispose();

      expect(adapter.disposeCalls, 1);
      expect(service.isInitialized, isFalse);
      expect(service.activeNotificationCount, 0);
    });
  });

  group('纯函数：文案截断', () {
    test('短文案原样保留并去空白', () {
      expect(truncateDesktopNotificationText('  速记  ', 64), '速记');
    });

    test('超长标题按省略号截断', () {
      final text = 'a' * 80;
      final result = truncateDesktopNotificationText(text, 10);

      expect(result.length, 10);
      expect(result, 'aaaaaaaaa…');
    });
  });
}
