import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/app_lock_gate.dart';
import 'package:provider/provider.dart';

class _FakeBiometrics implements BiometricAuthenticator {
  @override
  Future<BiometricOutcome> authenticate({required String reason}) async =>
      BiometricOutcome.unavailable;

  @override
  Future<List<String>> enrolledBiometrics() async => const <String>[];

  @override
  Future<bool> isAvailable() async => false;
}

class _ScriptedStore implements AppLockStore {
  AppLockReadResult result = const AppLockRecordMissing();

  @override
  Future<AppLockReadResult> read() async => result;

  @override
  Future<void> write(AppLockRecord record) async {}

  @override
  Future<void> clear() async {}
}

Future<AppLockController> _buildController({AppLockStore? store}) async {
  final actual = store ?? InMemoryAppLockStore();
  final service = AppLockService(store: actual, iterations: 500);
  await service.setCredential(method: LockMethod.pin, secret: '123456');
  final controller = AppLockController(
    service: service,
    biometrics: _FakeBiometrics(),
  );
  await controller.initialize();
  return controller;
}

/// 与 app.dart 的实际装法一致：AppLockGate 挂在 MaterialApp.builder 上，
/// 在 Navigator 之外（不是 home 里面）。
Widget _appOnBuilder(AppLockController controller) {
  return ChangeNotifierProvider<AppLockController>.value(
    value: controller,
    child: MaterialApp(
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        AppLocalizationsSimple.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) => AppLockGate(
        controller: controller,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: Center(child: Text('笔记正文'))),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel = MethodChannel('com.didichou.inkpaper/secure_window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(secureChannel, (call) async => true);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(secureChannel, null);
  });

  testWidgets('MaterialApp.builder 里的锁屏点忘记密码不再抛 Navigator 异常', (tester) async {
    final controller = await _buildController();
    await tester.pumpWidget(_appOnBuilder(controller));
    await tester.pump();

    await tester.tap(find.text('忘记密码？'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('启动锁无法找回'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.text('启动锁无法找回'), findsNothing);
    expect(controller.locked, isTrue);
    expect(find.text('小纸已上锁'), findsOneWidget);
  });

  testWidgets('读取启动锁记录失败时显示重试页，重试成功后出现密码盘', (tester) async {
    final recordStore = InMemoryAppLockStore();
    final seed = AppLockService(store: recordStore, iterations: 500);
    await seed.setCredential(method: LockMethod.pin, secret: '123456');
    final record = recordStore.record!;

    final store = _ScriptedStore()
      ..result = AppLockReadFailed(StateError('secure storage down'));
    final service = AppLockService(store: store, iterations: 500);
    final controller = AppLockController(
      service: service,
      biometrics: _FakeBiometrics(),
    );
    await controller.initialize();

    await tester.pumpWidget(_appOnBuilder(controller));
    await tester.pump();

    expect(find.text('启动锁记录读取失败，已保持锁定'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(controller.locked, isTrue);

    store.result = AppLockRecordFound(record);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(controller.loadFailed, isFalse);
    expect(find.text('启动锁记录读取失败，已保持锁定'), findsNothing);
    expect(find.text('1'), findsOneWidget);
  });
}
