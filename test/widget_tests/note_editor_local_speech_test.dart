// ============================================================
// 本地语音入口：点麦克风必须有可见反馈（不能异常静默无反应）
// ============================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// record 插件在测试环境没有原生通道，AudioRecorder 构造会抛
/// MissingPluginException；这里把原生消息通道兜成空实现。
void _mockRecordChannel() {
  const channel = MethodChannel('com.llfbandit.record/messages');
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async => null);
}

class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

Future<AppLockController> _unlockedController() async {
  final controller = AppLockController(
    service: AppLockService(store: InMemoryAppLockStore(), iterations: 500),
    secureScreen: const _NoopSecureScreen(),
  );
  await controller.initialize();
  return controller;
}

Widget _app(AppLockController lock) =>
    ChangeNotifierProvider<AppLockController>.value(
      value: lock,
      child: ChangeNotifierProvider<AppProvider>(
        create: (_) => AppProvider(
          initialConfig: AppConfig(localSpeechEnabled: true),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: NoteEditor(
              onSave: (_) async {},
            ),
          ),
        ),
      ),
    );

/// permission_handler 的麦克风权限在测试环境里设为「已授权」。
void _mockMicrophoneGranted() {
  const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'checkPermissionStatus') {
      return 1; // granted
    }
    if (call.method == 'requestPermissions') {
      return <int, int>{1: 1};
    }
    return null;
  });
}

void main() {
  setUp(() {
    _mockRecordChannel();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _mockMicrophoneGranted();
  });

  testWidgets('已授权点麦克风：失败时给出提示，不会静默无反应', (tester) async {
    final lock = await _unlockedController();
    await tester.pumpWidget(_app(lock));
    await tester.pump();

    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    // 等待权限检查 + 模型解析（测试环境无 path_provider 插件，会走失败提示）。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
    // 失败后界面必须收回未聆听状态，可以再次点击。
    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    // 收尾：清掉淡出 Toast 与自动聚焦的延迟计时器。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('模型准备中显示「正在准备语音听写」并可点击取消', (tester) async {
    final gate = Completer<void>();
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        await gate.future;
        return '/tmp/inkpaper_nonexistent_support';
      }
      return null;
    });

    final lock = await _unlockedController();
    await tester.pumpWidget(_app(lock));
    await tester.pump();

    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('正在准备语音听写…'), findsOneWidget);
    expect(find.text('点击取消'), findsOneWidget);

    // 准备阶段再点一次：立刻取消并有可见反馈，不会静默忽略。
    await tester.tap(find.text('正在准备语音听写…'));
    await tester.pump();
    expect(find.text('已取消语音输入'), findsOneWidget);
    expect(find.byIcon(Icons.mic_none), findsOneWidget);

    gate.complete();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
  });
}
