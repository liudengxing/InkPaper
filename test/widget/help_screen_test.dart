import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/screens/help_screen.dart';

import 'package:inkpaper/providers/app_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _HelpProvider extends AppProvider {
  @override
  bool get isStatisticsReady => true;
}

void main() {
  testWidgets('顶层帮助有菜单，设置子页可返回设置', (tester) async {
    final router = GoRouter(
      initialLocation: '/help',
      routes: [
        GoRoute(path: '/help', builder: (_, __) => const HelpScreen()),
        GoRoute(
          path: '/settings',
          builder: (_, __) => const Scaffold(body: Text('设置首页')),
          routes: [
            GoRoute(
              path: 'help',
              builder: (_, __) => const HelpScreen(showBackButton: true),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>(
        create: (_) => _HelpProvider(),
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    final menu = find.byType(DrawerButton);
    expect(menu.hitTestable(), findsOneWidget);
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    await tester.tap(menu);
    expect(scaffold.isDrawerOpen, isTrue);
    await tester.pumpAndSettle();
    scaffold.closeDrawer();
    await tester.pumpAndSettle();

    router.go('/settings/help');
    await tester.pumpAndSettle();
    expect(menu, findsNothing);
    final context = tester.element(find.byType(HelpScreen));
    final back =
        find.byTooltip(MaterialLocalizations.of(context).backButtonTooltip);
    expect(back.hitTestable(), findsOneWidget);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('设置首页'), findsOneWidget);
  });
}
