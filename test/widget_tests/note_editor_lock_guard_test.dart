// ============================================================
// B3 生命周期：启动锁未解开时，外部入口带来的 startWithSpeech 不得自动开麦
// ============================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

Future<AppLockController> _lockedController() async {
  final service =
      AppLockService(store: InMemoryAppLockStore(), iterations: 500);
  await service.setCredential(method: LockMethod.pin, secret: '123456');
  final controller = AppLockController(
    service: service,
    secureScreen: const _NoopSecureScreen(),
  );
  await controller.initialize();
  return controller;
}

Widget _app({
  required AppLockController lock,
  required bool startWithSpeech,
}) =>
    ChangeNotifierProvider<AppLockController>.value(
      value: lock,
      child: ChangeNotifierProvider<AppProvider>(
        create: (_) => AppProvider(
          initialConfig: AppConfig(localSpeechEnabled: true),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: NoteEditor(
              startWithSpeech: startWithSpeech,
              onSave: (_) async {},
            ),
          ),
        ),
      ),
    );

/// permission_handler 的麦克风权限在测试环境里是「拒绝」。
/// 有权限时编辑器会去走真正的本地模型加载（测试环境没有）。
void _mockMicrophoneDenied() {
  const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
  TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'checkPermissionStatus') {
      return 0; // denied
    }
    if (call.method == 'requestPermissions') {
      return <int, int>{};
    }
    return null;
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _mockMicrophoneDenied();
  });

  testWidgets('启动锁未解开：startWithSpeech 不会自动开麦', (tester) async {
    final lock = await _lockedController();
    expect(lock.locked, isTrue);

    await tester.pumpWidget(_app(lock: lock, startWithSpeech: true));
    // 阈值 320ms 的自动开麦回调
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();

    // 锁定时不自动开麦 → 不会走麦克风权限分支（不会弹权限提示）。
    expect(find.text('需要麦克风权限才能使用语音识别'), findsNothing);
    expect(find.byType(NoteEditor), findsOneWidget);
  });

  testWidgets('没锁时 startWithSpeech 仍会走自动开麦路径（guard 不误伤）', (tester) async {
    final controller = AppLockController(
      service: AppLockService(store: InMemoryAppLockStore(), iterations: 500),
      secureScreen: const _NoopSecureScreen(),
    );
    await controller.initialize();
    expect(controller.locked, isFalse);

    await tester.pumpWidget(_app(lock: controller, startWithSpeech: true));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump();
    await tester.pump();

    // 没锁 → 自动开麦 → 权限被拒 → 出现权限提示
    expect(find.text('需要麦克风权限才能使用语音识别'), findsOneWidget);
  });
}
