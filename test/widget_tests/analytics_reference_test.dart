import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';

class _Coordinator implements AnalyticsCoordinator {
  _Coordinator({required this.buildEnabled, this.installId});

  @override
  final bool buildEnabled;

  @override
  bool get isConsentLoaded => true;

  String? installId;
  int reads = 0;
  ConsentState consent = ConsentState.unknown;
  bool withdrawn = false;
  bool failConsentRead = false;
  bool failWithdrawal = false;
  bool throwOnWithdrawal = false;
  int withdrawalAttempts = 0;
  int grantAttempts = 0;
  int implicitDismissals = 0;
  @override
  final consentRevision = ValueNotifier<int>(0);

  @override
  Future<ConsentState> consentState() async {
    if (failConsentRead) {
      throw StateError('Temporary consent read failure');
    }
    return consent;
  }

  @override
  Future<bool> isParticipationActive() async =>
      buildEnabled && !withdrawn && installId != null;

  @override
  Future<bool> isOptedInForDisplay({required ConsentState consent}) async =>
      consent.allowsCollection;

  @override
  Future<AnalyticsExitReport> withdrawConsentDetailed() async {
    withdrawalAttempts++;
    withdrawn = true;
    if (throwOnWithdrawal) {
      throw StateError('Temporary withdrawal failure');
    }
    if (failWithdrawal) {
      return const AnalyticsExitReport(
        consentPersisted: false,
        cleanup: AnalyticsCleanupReport(['consent-marker']),
      );
    }
    consent = const ConsentState(status: ConsentStatus.declined);
    consentRevision.value++;
    return const AnalyticsExitReport(
      consentPersisted: true,
      cleanup: AnalyticsCleanupReport(),
    );
  }

  @override
  Future<AnalyticsGrantReport> grantConsentDetailed() async {
    grantAttempts++;
    return const AnalyticsGrantReport(status: AnalyticsGrantStatus.failed);
  }

  @override
  Future<void> dismissConsentPrompt() async {
    implicitDismissals++;
    consent = ConsentState(
      status: consent.status,
      version: consent.version,
      consentedAt: consent.consentedAt,
      declinedAt: consent.declinedAt ?? DateTime.utc(2026, 12, 19),
      roundId: consent.roundId,
      pendingCleanup: consent.pendingCleanup,
      cleanupId: consent.cleanupId,
      welcomeSeen: true,
    );
    if (buildEnabled) {
      withdrawn = true;
      consentRevision.value++;
    }
  }

  @override
  Future<String?> currentInstallId() async {
    reads++;
    return buildEnabled ? installId : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const reference = '11111111-1111-4111-8111-000000000001';

  Future<void> open(WidgetTester tester, _Coordinator coordinator) async {
    await tester.pumpWidget(
      MaterialApp(
        home: PrivacyPolicyScreen(coordinator: coordinator),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('关闭统计的构建不读取编号，仍显示不收集数据的参与开关', (tester) async {
    final coordinator = _Coordinator(buildEnabled: false, installId: reference);
    await open(tester, coordinator);
    expect(find.text(reference), findsNothing);
    expect(find.text('加入用户体验计划'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    expect(find.textContaining('不会收集或上报数据'), findsOneWidget);
    expect(find.text('复制编号'), findsNothing);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.textContaining('不会收集或上报数据'), findsOneWidget);
    expect(coordinator.grantAttempts, 0);
    expect(coordinator.withdrawalAttempts, 1);
    expect(coordinator.implicitDismissals, 0);
    expect(coordinator.reads, 0);
  });

  testWidgets('关闭统计时已有同意记录同样不读取编号却清楚显示退出结果', (tester) async {
    final coordinator = _Coordinator(buildEnabled: false, installId: reference)
      ..consent = const ConsentState(
        status: ConsentStatus.accepted,
        declinedAt: null,
        welcomeSeen: true,
      );
    await open(tester, coordinator);
    expect(find.text(reference), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(coordinator.reads, 0);
    expect(coordinator.grantAttempts, 0);
  });

  testWidgets('主动点击才复制当前编号，旧编号不可复制', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference);
    final copied = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await open(tester, coordinator);
    expect(find.text(reference), findsOneWidget);
    expect(copied, isEmpty);
    await tester.tap(find.text('复制编号'));
    await tester.pumpAndSettle();
    expect(copied, [reference]);

    // 模拟另一个引擎已经撤回，但当前界面仍显示旧编号。
    coordinator.installId = null;
    await tester.tap(find.text('复制编号'));
    await tester.pumpAndSettle();
    expect(copied, [reference]);
    expect(find.text(reference), findsNothing);
  });

  testWidgets('参与状态变化后刷新编号', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference);
    await open(tester, coordinator);
    coordinator.installId = null;
    coordinator.consentRevision.value++;
    await tester.pumpAndSettle();
    expect(find.text(reference), findsNothing);
    expect(find.text('复制编号'), findsNothing);
  });

  testWidgets('退出写盘失败后，返回再进入仍可重试退出', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference)
      ..consent = const ConsentState(status: ConsentStatus.accepted)
      ..failWithdrawal = true;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );

    Future<void> enter() async {
      navigator.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => PrivacyPolicyScreen(coordinator: coordinator),
        ),
      );
      await tester.pumpAndSettle();
    }

    await enter();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(coordinator.consent.isAccepted, isTrue);
    expect(coordinator.withdrawn, isTrue);
    expect(find.byType(Switch), findsNothing);
    expect(find.text(reference), findsNothing);
    expect(find.text('重试退出'), findsOneWidget);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await enter();
    expect(find.byType(Switch), findsNothing);
    coordinator.failWithdrawal = false;
    await tester.tap(find.text('重试退出'));
    await tester.pumpAndSettle();

    expect(coordinator.withdrawalAttempts, 2);
    expect(coordinator.grantAttempts, 0);
    expect(coordinator.consent.status, ConsentStatus.declined);
    expect(find.text('重试退出'), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('读状态和退出遇到临时异常后仍可重试', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference)
      ..failConsentRead = true
      ..throwOnWithdrawal = true;
    await open(tester, coordinator);
    expect(find.byType(Switch), findsNothing);

    coordinator.failConsentRead = false;
    await tester.tap(find.text('重新读取'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('重试退出'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);

    coordinator.throwOnWithdrawal = false;
    await tester.tap(find.text('重试退出'));
    await tester.pumpAndSettle();
    expect(coordinator.withdrawalAttempts, 2);
    expect(coordinator.grantAttempts, 0);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('保存的授权仍为同意但协调器已停发时，直接显示重试退出', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference)
      ..consent = const ConsentState(status: ConsentStatus.accepted)
      ..withdrawn = true;
    await open(tester, coordinator);
    expect(find.text('重试退出'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.text(reference), findsNothing);
  });

  testWidgets('关闭统计但已有同意轨迹时仍能关闭开关并退出', (tester) async {
    final coordinator = _Coordinator(buildEnabled: false, installId: reference)
      ..consent = const ConsentState(status: ConsentStatus.accepted);
    await open(tester, coordinator);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(coordinator.withdrawalAttempts, 1);
    expect(coordinator.grantAttempts, 0);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(find.text(reference), findsNothing);
    expect(find.textContaining('不会收集或上报数据'), findsOneWidget);
  });

  testWidgets('关闭统计且退出写入失败时重试，不重新请求收集授权', (tester) async {
    final coordinator = _Coordinator(buildEnabled: true, installId: reference)
      ..consent = const ConsentState(status: ConsentStatus.accepted)
      ..failWithdrawal = true;
    await open(tester, coordinator);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(find.text('重试退出'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    await tester.tap(find.text('重试退出'));
    await tester.pumpAndSettle();
    expect(find.text('重试退出'), findsOneWidget);
    expect(coordinator.grantAttempts, 0);
  });
}
