import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/widgets/pattern_pad.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_dots.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/app_lock_gate.dart';
import 'package:provider/provider.dart';

class _FakeBiometrics implements BiometricAuthenticator {
  _FakeBiometrics({
    this.available = true,
    this.outcome = BiometricOutcome.success,
  });

  bool available;
  List<String> enrolled = const ['fingerprint'];
  BiometricOutcome outcome;
  int calls = 0;

  /// 设了就让 authenticate 停在半路，模拟系统指纹框还开着。
  Completer<void>? authGate;

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async {
    calls++;
    final gate = authGate;
    if (gate != null) {
      await gate.future;
    }
    return outcome;
  }

  @override
  Future<List<String>> enrolledBiometrics() async => enrolled;

  @override
  Future<bool> isAvailable() async => available;
}

Future<AppLockController> _buildController({
  LockMethod method = LockMethod.pin,
  String secret = '123456',
  _FakeBiometrics? biometrics,
}) async {
  final store = InMemoryAppLockStore();
  final service = AppLockService(store: store, iterations: 500);
  await service.setCredential(method: method, secret: secret);
  final bio = biometrics ?? _FakeBiometrics(available: false);
  if (bio.available) {
    await service.setBiometricEnabled(true, enrolledBiometrics: bio.enrolled);
  }
  final controller = AppLockController(
    service: service,
    biometrics: bio,
  );
  await controller.initialize();
  return controller;
}

Widget _app(
  AppLockController controller, {
  Locale locale = const Locale('zh', 'CN'),
}) {
  return ChangeNotifierProvider<AppLockController>.value(
    value: controller,
    child: MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      localizationsDelegates: const [
        AppLocalizationsSimple.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: AppLockGate(
        controller: controller,
        child: const Scaffold(body: Center(child: Text('笔记正文'))),
      ),
    ),
  );
}

Future<void> _enterPin(WidgetTester tester, String pin) async {
  for (final digit in pin.split('')) {
    await tester.tap(find.text(digit));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _drawPattern(WidgetTester tester, List<int> indices) async {
  final pad = find.byType(PatternPad);
  final topLeft = tester.getTopLeft(pad);
  final size = tester.getSize(pad).width;
  final points = [
    for (final index in indices) topLeft + PatternPad.centerOf(index, size),
  ];
  final gesture = await tester.startGesture(points.first);
  await tester.pump(const Duration(milliseconds: 20));
  for (final point in points.skip(1)) {
    await gesture.moveTo(point);
    await tester.pump(const Duration(milliseconds: 20));
  }
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 原生窗口防护通道：widget 测试里没有 Android 端，得自己挂一个假实现，
  // 否则 MethodChannel.invokeMethod 的 Future 永远不会完成（await 卡死）。
  const secureChannel = MethodChannel('com.didichou.inkpaper/secure_window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(secureChannel, (call) async => true);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(secureChannel, null);
  });

  testWidgets('锁屏挡住内容，输入正确密码后进入', (tester) async {
    final controller = await _buildController();
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    expect(find.text('小纸已上锁'), findsOneWidget);
    expect(find.text('笔记正文'), findsOneWidget); // 仍在树里，但被门禁盖住

    await _enterPin(tester, '123456');
    expect(find.text('小纸已上锁'), findsNothing);
    expect(controller.locked, isFalse);
  });

  testWidgets('密码错误时提示并保持锁定', (tester) async {
    final controller = await _buildController();
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    await _enterPin(tester, '000000');
    expect(find.textContaining('密码不正确'), findsOneWidget);
    expect(controller.locked, isTrue);
  });

  testWidgets('指纹通过自动进入', (tester) async {
    final biometrics = _FakeBiometrics();
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    // 锁屏挂载后延迟 320ms 弹指纹。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));

    expect(biometrics.calls, 1);
    expect(controller.locked, isFalse);
    expect(find.text('小纸已上锁'), findsNothing);
  });

  testWidgets('指纹连续失败 3 次后收起指纹入口，回到密码盘', (tester) async {
    final biometrics = _FakeBiometrics(outcome: BiometricOutcome.failed);
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 50));
    // 自动那一次失败后，指纹键仍在，用户可手动再试两次。
    await tester.tap(find.byIcon(Icons.fingerprint_rounded));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byIcon(Icons.fingerprint_rounded));
    await tester.pump(const Duration(milliseconds: 100));

    expect(biometrics.calls, 3);
    expect(find.textContaining('指纹连续失败'), findsOneWidget);
    expect(find.byIcon(Icons.fingerprint_rounded), findsNothing);
    // 密码盘仍然可用。
    expect(find.text('1'), findsOneWidget);
    expect(controller.locked, isTrue);
  });

  testWidgets('九点图案按顺序解锁', (tester) async {
    final controller = await _buildController(
      method: LockMethod.pattern,
      secret: '0-1-2-5',
    );
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    await _drawPattern(tester, const [0, 1, 2, 5]);
    expect(controller.locked, isFalse);
    expect(find.text('小纸已上锁'), findsNothing);
  });

  testWidgets('错误的九点图案会被拒绝', (tester) async {
    final controller = await _buildController(
      method: LockMethod.pattern,
      secret: '0-1-2-5',
    );
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    await _drawPattern(tester, const [0, 1, 5, 2]);
    expect(controller.locked, isTrue);
    expect(find.textContaining('图案不正确'), findsOneWidget);
  });

  testWidgets('输满六位立刻验证，不再空等 90ms', (tester) async {
    final controller = await _buildController();
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    for (final digit in '123456'.split('')) {
      await tester.tap(find.text(digit));
      await tester.pump();
    }
    await tester.pump();

    expect(
      controller.locked,
      isFalse,
      reason: '最后一位输入后不该再等 90ms 才开始验证',
    );
    expect(find.text('小纸已上锁'), findsNothing);
  });

  testWidgets('锁屏挂载后 160ms 自动弹指纹', (tester) async {
    final biometrics = _FakeBiometrics();
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 150));
    expect(biometrics.calls, 0);
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump();

    expect(biometrics.calls, 1);
    expect(controller.locked, isFalse);
  });

  testWidgets('从真正的后台回到锁屏会重新自动弹指纹', (tester) async {
    final biometrics = _FakeBiometrics(outcome: BiometricOutcome.cancelled);
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(biometrics.calls, 1);
    expect(controller.locked, isTrue);

    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    // 用户取消后把 App 切到后台再回来：不是指纹框自己收起，应该重新弹一次。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await controller.onAppPaused();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(biometrics.calls, 2);
  });

  testWidgets('指纹框自己收起触发的 resumed 不会再自动弹一次', (tester) async {
    final biometrics = _FakeBiometrics(outcome: BiometricOutcome.cancelled);
    biometrics.authGate = Completer<void>();
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(biometrics.calls, 1);

    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    // 系统指纹框弹出 → Activity 失去前台 → 用户取消、框收起 → 恢复前台。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    biometrics.authGate!.complete();
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      biometrics.calls,
      1,
      reason: '用户刚取消，不能被自己触发的 resumed 立刻再弹一次',
    );
  });

  testWidgets('冷却中重建锁屏会恢复倒计时，键盘不可用', (tester) async {
    final controller = await _buildController();
    for (var i = 0; i < AppLockService.maxAttemptsBeforeCooldown; i++) {
      await controller.submitPin('000000');
    }
    // 模拟锁屏重新挂载（例如从后台回来）。
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    expect(find.textContaining('尝试次数过多'), findsOneWidget);
    expect(find.textContaining('00:'), findsOneWidget);
    expect(tester.widget<PinDots>(find.byType(PinDots)).filled, 0);

    // 冷却里点键盘不该输入任何一位。
    await tester.tap(find.text('1'), warnIfMissed: false);
    await tester.pump();
    expect(tester.widget<PinDots>(find.byType(PinDots)).filled, 0);
    expect(controller.locked, isTrue);

    await tester.pumpWidget(const SizedBox()); // 释放冷却定时器
  });

  testWidgets('英文界面下键盘和密码圆点的语义标签跟随语言', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = await _buildController(biometrics: _FakeBiometrics());
    await tester.pumpWidget(_app(controller, locale: const Locale('en')));
    await tester.pump();

    expect(find.bySemanticsLabel('Use fingerprint'), findsOneWidget);
    expect(find.bySemanticsLabel('Delete'), findsOneWidget);
    expect(find.bySemanticsLabel('PIN: 0 of 6 digits entered'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 200)); // 让自动指纹定时器落地
    await tester.pump();
    handle.dispose();
  });

  testWidgets('锁屏时下层页面跳过绘制、动画静音，解锁后恢复', (tester) async {
    final controller = await _buildController();
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    final visibility = find.ancestor(
      of: find.text('笔记正文'),
      matching: find.byType(Visibility),
    );
    final tickers = find.ancestor(
      of: find.text('笔记正文'),
      matching: find.byType(TickerMode),
    );
    expect(tester.widget<Visibility>(visibility.first).visible, isFalse);
    expect(
      tester.widgetList<TickerMode>(tickers).any((mode) => !mode.enabled),
      isTrue,
      reason: '锁屏时下层页面的 Ticker 应该被静音',
    );

    await _enterPin(tester, '123456');
    expect(find.text('小纸已上锁'), findsNothing);
    expect(tester.widget<Visibility>(visibility.first).visible, isTrue);
    expect(
      tester.widgetList<TickerMode>(tickers).every((mode) => mode.enabled),
      isTrue,
    );
  });

  testWidgets('图案盘按住还未移动时取消自动指纹', (tester) async {
    final biometrics = _FakeBiometrics();
    final controller = await _buildController(
      method: LockMethod.pattern,
      secret: '0-1-2-5',
      biometrics: biometrics,
    );
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    final pad = find.byType(PatternPad);
    final start = tester.getTopLeft(pad) +
        PatternPad.centerOf(0, tester.getSize(pad).width);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 300));

    expect(biometrics.calls, 0);
    expect(controller.locked, isTrue);
    await gesture.up();
  });

  testWidgets('用户已经开始输密码，自动指纹不再打断', (tester) async {
    final biometrics = _FakeBiometrics();
    final controller = await _buildController(biometrics: biometrics);
    await tester.pumpWidget(_app(controller));
    await tester.pump();

    // 自动指纹要等 160ms；这之前先敲一位密码。
    await tester.tap(find.text('1'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(biometrics.calls, 0);
    expect(tester.widget<PinDots>(find.byType(PinDots)).filled, 1);
  });

  testWidgets('英文界面下九点图案的语义标签跟随语言', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = await _buildController(
      method: LockMethod.pattern,
      secret: '0-1-2-5',
    );
    await tester.pumpWidget(_app(controller, locale: const Locale('en')));
    await tester.pump();

    expect(find.bySemanticsLabel('9-dot pattern'), findsOneWidget);

    handle.dispose();
  });
}
