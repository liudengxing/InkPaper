import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/routes/app_router.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 只提供 AppRouter.forStartup 需要的那一小块接口。
class _FakeCoordinator implements AnalyticsCoordinator {
  _FakeCoordinator({required this.buildEnabled, required this.state});

  @override
  final bool buildEnabled;

  ConsentState state;

  @override
  Future<ConsentState> consentState() async => state;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('没看过欢迎页（unc decided）→ 进入欢迎页并带出体验计划邀请', () async {
    final router = await AppRouter.forStartup(
      AppProvider(),
      coordinator: _FakeCoordinator(
        buildEnabled: true,
        state: ConsentState.unknown,
      ),
    );
    expect(router.startsWithWelcome, isTrue);
    router.router.dispose();
  });

  test('已作出选择但没有 welcomeSeen 的老用户 → 仍会看到欢迎页', () async {
    final router = await AppRouter.forStartup(
      AppProvider(),
      coordinator: _FakeCoordinator(
        buildEnabled: true,
        state: const ConsentState(
          status: ConsentStatus.accepted,
          version: 1,
          roundId: 'r1',
        ),
      ),
    );
    expect(router.startsWithWelcome, isTrue);
    router.router.dispose();
  });

  test('welcomeSeen 为 true → 直接进首页，不再弹欢迎页', () async {
    final router = await AppRouter.forStartup(
      AppProvider(),
      coordinator: _FakeCoordinator(
        buildEnabled: true,
        state: const ConsentState(
          status: ConsentStatus.accepted,
          version: 1,
          roundId: 'r1',
          welcomeSeen: true,
        ),
      ),
    );
    expect(router.startsWithWelcome, isFalse);
    router.router.dispose();
  });

  test('不开放统计的构建：仍按首次启动标记弹一次欢迎（不带计划邀请）', () async {
    final first = await AppRouter.forStartup(
      AppProvider(),
      coordinator:
          _FakeCoordinator(buildEnabled: false, state: ConsentState.unknown),
      firstLaunch: true,
    );
    expect(first.startsWithWelcome, isTrue);
    first.router.dispose();

    final second = await AppRouter.forStartup(
      AppProvider(),
      coordinator:
          _FakeCoordinator(buildEnabled: false, state: ConsentState.unknown),
      firstLaunch: false,
    );
    expect(second.startsWithWelcome, isFalse);
    second.router.dispose();
  });
}
