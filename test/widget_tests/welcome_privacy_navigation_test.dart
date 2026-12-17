import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/screens/analytics_consent_screen.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

class _Consent implements AnalyticsCoordinator {
  final actions = <String>[];
  bool failGrant = false;
  bool failExit = false;
  ConsentState state = ConsentState.unknown;

  @override
  Future<ConsentState> consentState() async => state;

  @override
  Future<bool> grantConsent() async {
    actions.add('join');
    state = const ConsentState(status: ConsentStatus.accepted);
    return !failGrant;
  }

  @override
  Future<AnalyticsExitReport> withdrawConsentDetailed() async {
    actions.add('decline');
    if (!failExit) {
      state = const ConsentState(status: ConsentStatus.declined);
    }
    return AnalyticsExitReport(
      consentPersisted: !failExit,
      cleanup: const AnalyticsCleanupReport(),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_Consent> open(WidgetTester tester, {bool offer = true}) async {
    final consent = _Consent();
    final router = GoRouter(
      initialLocation: '/welcome',
      routes: [
        GoRoute(path: '/', builder: (_, __) => const Text('首页')),
        GoRoute(
          path: '/welcome',
          builder: (_, __) => AnalyticsConsentScreen(
            offerProgram: offer,
            coordinator: consent,
          ),
        ),
        GoRoute(
          path: '/settings/privacy',
          builder: (_, state) => PrivacyPolicyScreen(
            showProgramEntry: state.extra != false,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();
    return consent;
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('预选和阅读政策不授权，返回欢迎页后显式加入一次', (tester) async {
    final consent = await open(tester);
    expect(
      tester.widget<SettingsSwitchRow>(find.byType(SettingsSwitchRow)).value,
      isTrue,
    );
    await tap(tester, '阅读隐私政策');
    expect(find.text('用户体验计划'), findsNothing);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(consent.actions, isEmpty);
    await tap(tester, '同意加入并进入 Ink Paper');
    expect(consent.actions, ['join']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('加入部分成功后回滚失败，重试只能退出', (tester) async {
    final consent = await open(tester);
    consent.failGrant = true;
    consent.failExit = true;
    await tap(tester, '同意加入并进入 Ink Paper');
    expect(consent.actions, ['join', 'decline']);
    expect(find.text('首页'), findsNothing);
    expect(find.text('同意加入并进入 Ink Paper'), findsNothing);
    consent.failExit = false;
    await tap(tester, '重试退出并进入 Ink Paper');
    expect(consent.actions, ['join', 'decline', 'decline']);
    expect(consent.state.isAccepted, isFalse);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('加入失败且已回滚，重试会重新提交授权', (tester) async {
    final consent = await open(tester);
    consent.failGrant = true;
    await tap(tester, '同意加入并进入 Ink Paper');
    expect(consent.state.isAccepted, isFalse);
    consent.failGrant = false;
    await tap(tester, '同意加入并进入 Ink Paper');
    expect(consent.actions, ['join', 'decline', 'join']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('关闭开关后进入仅记录拒绝', (tester) async {
    final consent = await open(tester);
    await tap(tester, '加入用户体验计划');
    expect(find.text('同意加入并进入 Ink Paper'), findsNothing);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['decline']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('不加入也能直接进入', (tester) async {
    final consent = await open(tester);
    await tap(tester, '不加入，直接进入');
    expect(consent.actions, ['decline']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('未开放统计时仅欢迎，不写授权', (tester) async {
    final consent = await open(tester, offer: false);
    expect(find.byType(SettingsSwitchRow), findsNothing);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, isEmpty);
  });

  testWidgets('设置只留隐私政策，政策页提供计划入口', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    expect(find.text('隐私政策'), findsOneWidget);
    expect(find.text('用户体验计划'), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: PrivacyPolicyScreen()));
    expect(find.text('用户体验计划'), findsOneWidget);
  });
}
