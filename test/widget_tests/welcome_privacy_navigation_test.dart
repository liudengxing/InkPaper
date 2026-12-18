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

  void expectProgramSwitch(
    WidgetTester tester, {
    required bool value,
    bool enabled = true,
  }) {
    final control = find.byType(SettingsSwitch);
    expect(control, findsOneWidget);
    final settingsSwitch = tester.widget<SettingsSwitch>(control);
    final materialSwitch = tester.widget<Switch>(
      find.descendant(of: control, matching: find.byType(Switch)),
    );
    expect(settingsSwitch.value, value);
    expect(materialSwitch.value, value);
    expect(settingsSwitch.onChanged, enabled ? isNotNull : isNull);
    expect(materialSwitch.onChanged, enabled ? isNotNull : isNull);
  }

  void expectEnterButton(WidgetTester tester) {
    final button = find.byType(SettingsPrimaryButton);
    expect(button, findsOneWidget);
    expect(tester.widget<SettingsPrimaryButton>(button).label, '进入 Ink Paper');
    expect(find.byType(SettingsSecondaryButton), findsNothing);
  }

  Future<void> openProgramDialog(WidgetTester tester) async {
    final info = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '了解用户体验计划',
    );
    expect(info, findsOneWidget);
    await tester.ensureVisible(info);
    expect(
      tester.getTopLeft(info).dx,
      greaterThanOrEqualTo(tester.getTopRight(find.text('加入用户体验计划')).dx),
    );
    await tester.tap(info);
    await tester.pumpAndSettle();

    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      tester.widget<AlertDialog>(dialog).title,
      isA<Text>().having((text) => text.data, 'data', '用户体验计划'),
    );
    expect(
      find.descendant(of: dialog, matching: find.text('阅读隐私政策')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('知道了')),
      findsOneWidget,
    );
  }

  testWidgets('预选、开闭说明和阅读政策不授权，返回欢迎页后显式加入一次', (tester) async {
    final consent = await open(tester);
    expect(find.text('加入用户体验计划'), findsOneWidget);
    expectProgramSwitch(tester, value: true);
    expectEnterButton(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('阅读隐私政策'), findsNothing);
    expect(consent.actions, isEmpty);

    await openProgramDialog(tester);
    expectProgramSwitch(tester, value: true);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await tap(tester, '知道了');
    expect(find.byType(AlertDialog), findsNothing);
    expectProgramSwitch(tester, value: true);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);

    await openProgramDialog(tester);
    expectProgramSwitch(tester, value: true);
    expect(consent.actions, isEmpty);
    await tap(tester, '阅读隐私政策');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
    expect(find.text('用户体验计划'), findsNothing);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyPolicyScreen), findsNothing);
    expect(find.byType(AnalyticsConsentScreen), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expectProgramSwitch(tester, value: true);
    expectEnterButton(tester);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['join']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('加入部分成功后回滚失败，重试只能退出', (tester) async {
    final consent = await open(tester);
    consent.failGrant = true;
    consent.failExit = true;
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['join', 'decline']);
    expect(find.text('首页'), findsNothing);
    expectProgramSwitch(tester, value: false, enabled: false);
    expectEnterButton(tester);
    await tap(tester, '加入用户体验计划');
    expectProgramSwitch(tester, value: false, enabled: false);
    expect(consent.actions, ['join', 'decline']);
    consent.failExit = false;
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['join', 'decline', 'decline']);
    expect(consent.state.isAccepted, isFalse);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('加入失败且已回滚，重试会重新提交授权', (tester) async {
    final consent = await open(tester);
    consent.failGrant = true;
    await tap(tester, '进入 Ink Paper');
    expect(consent.state.isAccepted, isFalse);
    expectProgramSwitch(tester, value: true);
    expectEnterButton(tester);
    consent.failGrant = false;
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['join', 'decline', 'join']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('点击计划行文字关闭开关后进入仅记录拒绝', (tester) async {
    final consent = await open(tester);
    await tap(tester, '加入用户体验计划');
    expectProgramSwitch(tester, value: false);
    expectEnterButton(tester);
    expect(consent.actions, isEmpty);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['decline']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('不加入也能直接进入', (tester) async {
    final consent = await open(tester);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expectProgramSwitch(tester, value: false);
    await openProgramDialog(tester);
    expectProgramSwitch(tester, value: false);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await tap(tester, '知道了');
    expect(find.byType(AlertDialog), findsNothing);
    expectProgramSwitch(tester, value: false);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await openProgramDialog(tester);
    expectProgramSwitch(tester, value: false);
    expect(consent.actions, isEmpty);
    await tap(tester, '阅读隐私政策');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
    expect(consent.actions, isEmpty);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyPolicyScreen), findsNothing);
    expect(find.byType(AnalyticsConsentScreen), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expectProgramSwitch(tester, value: false);
    expectEnterButton(tester);
    expect(consent.actions, isEmpty);
    expect(consent.state.hasDecided, isFalse);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, ['decline']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('未开放统计时仅欢迎，不写授权', (tester) async {
    final consent = await open(tester, offer: false);
    expect(find.byType(SettingsSwitch), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('加入用户体验计划'), findsNothing);
    expect(find.byTooltip('了解用户体验计划'), findsNothing);
    expectEnterButton(tester);
    await tap(tester, '进入 Ink Paper');
    expect(consent.actions, isEmpty);
    expect(find.text('首页'), findsOneWidget);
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
