import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/screens/analytics_consent_screen.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/screens/user_agreement_screen.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

class _Consent implements AnalyticsCoordinator {
  final actions = <String>[];
  bool failGrant = false;
  @override
  final consentRevision = ValueNotifier<int>(0);

  @override
  bool buildEnabled = true;

  @override
  bool get isConsentLoaded => true;

  @override
  Future<bool> isParticipationActive() async => state.isAccepted;

  @override
  Future<bool> isOptedInForDisplay({required ConsentState consent}) async =>
      consent.allowsCollection;

  @override
  Future<String?> currentInstallId() async => null;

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
      state =
          const ConsentState(status: ConsentStatus.declined, welcomeSeen: true);
    }
    return AnalyticsExitReport(
      consentPersisted: !failExit,
      cleanup: const AnalyticsCleanupReport(),
    );
  }

  int welcomeSeenWrites = 0;

  @override
  Future<void> markWelcomeSeen() async {
    welcomeSeenWrites++;
    state = ConsentState(
      status: state.status,
      version: state.version,
      consentedAt: state.consentedAt,
      declinedAt: state.declinedAt,
      roundId: state.roundId,
      pendingCleanup: state.pendingCleanup,
      cleanupId: state.cleanupId,
      welcomeSeen: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_Consent> open(
    WidgetTester tester, {
    bool offer = true,
    ConsentState? initial,
  }) async {
    final consent = _Consent();
    if (initial != null) {
      consent.state = initial;
    }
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
          builder: (_, __) => PrivacyPolicyScreen(coordinator: consent),
        ),
        GoRoute(
          path: '/settings/agreement',
          builder: (_, __) => const UserAgreementScreen(),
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

  Future<void> tapFirstLink(WidgetTester tester, String link) async {
    final paragraph = tester.widget<Text>(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.textSpan != null &&
            w.textSpan!.toPlainText().contains(link),
      ),
    );
    final recognizer = <TextSpan>[];
    paragraph.textSpan!.visitChildren((span) {
      if (span is TextSpan && span.recognizer != null) {
        recognizer.add(span);
      }
      return true;
    });
    final span = recognizer.firstWhere((s) => s.text == link);
    (span.recognizer! as TapGestureRecognizer).onTap!();
    await tester.pumpAndSettle();
  }

  void expectEnterButton(WidgetTester tester) {
    final button = find.byType(SettingsPrimaryButton);
    expect(button, findsOneWidget);
    expect(tester.widget<SettingsPrimaryButton>(button).label, '进入 InkPaper');
    expect(find.byType(SettingsSecondaryButton), findsNothing);
  }

  testWidgets('首次启动是「用户服务协议和隐私政策」页：没有开关，只有「进入 InkPaper」', (tester) async {
    final consent = await open(tester);
    expect(find.text('用户服务协议和隐私政策'), findsOneWidget);
    expect(find.textContaining('《用户协议》'), findsWidgets);
    expect(find.textContaining('《隐私政策》'), findsWidgets);
    expect(find.text('进入 InkPaper'), findsOneWidget);
    expect(find.text('不同意并退出'), findsNothing);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('加入用户体验计划'), findsNothing);
    expectEnterButton(tester);
    expect(consent.actions, isEmpty);
  });

  testWidgets('还没作出选择的首次启动用户：隐私政策页的开关默认打开', (tester) async {
    final consent = await open(tester);
    await tapFirstLink(tester, '《隐私政策》');
    final control = find.byType(SettingsSwitch);
    expect(control, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(control).value, isTrue);
    expect(consent.actions, isEmpty);
  });

  testWidgets('点《隐私政策》能看到用户体验计划开关，默认打开；关闭后进入记为拒绝', (tester) async {
    final consent = await open(
      tester,
      initial:
          const ConsentState(status: ConsentStatus.accepted, roundId: 'r1'),
    );
    await tapFirstLink(tester, '《隐私政策》');
    expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
    expect(find.text('加入用户体验计划'), findsOneWidget);
    final control = find.byType(SettingsSwitch);
    expect(control, findsOneWidget);
    expect(tester.widget<SettingsSwitch>(control).value, isTrue);
    expect(consent.actions, isEmpty);

    // 关闭隐私政策页里的用户体验计划开关，等于拒绝。
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SettingsSwitch>(find.byType(SettingsSwitch)).value,
      isFalse,
    );
    expect(consent.actions, contains('decline'));

    await tester.tap(find.byType(AppBarNavButton));
    await tester.pumpAndSettle();
    expect(find.byType(AnalyticsConsentScreen), findsOneWidget);
    await tap(tester, '进入 InkPaper');
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('点《用户协议》进入用户协议页', (tester) async {
    await open(tester);
    await tapFirstLink(tester, '《用户协议》');
    expect(find.byType(UserAgreementScreen), findsOneWidget);
    expect(find.text('用户协议'), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(AnalyticsConsentScreen), findsOneWidget);
  });

  testWidgets('点「进入 InkPaper」即同意加入并进入首页，只记一次 welcomeSeen', (tester) async {
    final consent = await open(tester);
    await tap(tester, '进入 InkPaper');
    expect(consent.actions, ['join']);
    expect(find.text('首页'), findsOneWidget);
    expect(consent.welcomeSeenWrites, 1);
    expect(consent.state.welcomeSeen, isTrue);
  });

  testWidgets('未开放统计时仅欢迎，不写授权', (tester) async {
    final consent = await open(tester, offer: false);
    expect(find.byType(Switch), findsNothing);
    expect(find.text('加入用户体验计划'), findsNothing);
    expectEnterButton(tester);
    await tap(tester, '进入 InkPaper');
    expect(consent.actions, isEmpty);
    expect(find.text('首页'), findsOneWidget);
    expect(consent.welcomeSeenWrites, 1);
    expect(consent.state.welcomeSeen, isTrue);
  });

  testWidgets('设置只留隐私政策，政策页顶部就是用户体验计划开关', (tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    expect(find.text('隐私政策'), findsOneWidget);
    expect(find.text('用户体验计划'), findsNothing);
  });

  testWidgets('加入失败且已回滚，重试会重新提交授权', (tester) async {
    final consent = await open(tester);
    consent.failGrant = true;
    await tap(tester, '进入 InkPaper');
    expect(consent.state.isAccepted, isFalse);
    expect(find.text('首页'), findsNothing);
    consent.failGrant = false;
    await tap(tester, '进入 InkPaper');
    expect(consent.actions, ['join', 'decline', 'join']);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('老用户（已拒绝、尚未看过欢迎页）点进入：按同意申请加入', (tester) async {
    final consent = await open(
      tester,
      initial: const ConsentState(status: ConsentStatus.declined),
    );
    await tap(tester, '进入 InkPaper');
    expect(consent.actions, ['join']);
    expect(consent.state.isAccepted, isTrue);
    expect(consent.state.welcomeSeen, isTrue);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('老用户（已同意、尚未看过欢迎页）看一次欢迎页，进入是幂等的', (tester) async {
    final consent = await open(
      tester,
      initial: const ConsentState(
        status: ConsentStatus.accepted,
        version: 1,
        roundId: 'r1',
      ),
    );
    await tap(tester, '进入 InkPaper');
    expect(consent.state.welcomeSeen, isTrue);
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('老用户看欢迎页时按返回，不改变原有授权', (tester) async {
    final consent = await open(
      tester,
      initial:
          const ConsentState(status: ConsentStatus.accepted, roundId: 'r1'),
    );
    final result = await tester.binding.handlePopRoute();
    expect(result, isTrue);
    await tester.pumpAndSettle();
    expect(consent.actions, isEmpty);
    expect(consent.state.isAccepted, isTrue);
    expect(consent.state.welcomeSeen, isTrue);
    expect(find.text('首页'), findsOneWidget);
  });
}
