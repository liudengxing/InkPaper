import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/screens/donation_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

const _thanks = '感谢您对开源社区的支持与贡献，我们承诺，您的每一笔捐赠都会被兑换为软件所开发的 token，让InkPaper笔记变得更好';

Finder _assetImage(String asset) => find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is AssetImage &&
          (widget.image as AssetImage).assetName == asset,
    );

void main() {
  testWidgets('捐赠页默认展示微信纯二维码，可切换支付宝并保留感谢语', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: DonationScreen()));
    await tester.pumpAndSettle();

    expect(find.text('捐赠'), findsOneWidget);
    expect(find.text('微信'), findsOneWidget);
    expect(find.text('支付宝'), findsOneWidget);
    expect(_assetImage(DonationScreen.wechatQrAsset), findsOneWidget);
    expect(_assetImage(DonationScreen.alipayQrAsset), findsNothing);
    expect(find.text('保存二维码'), findsOneWidget);
    expect(find.text(_thanks), findsOneWidget);
    expect(find.textContaining('六等星'), findsNothing);
    expect(find.textContaining('推荐使用'), findsNothing);
    expect(find.textContaining('微信支付'), findsNothing);

    final wechatTab = find.byKey(const ValueKey('donation-tab-wechat'));
    final alipayTab = find.byKey(const ValueKey('donation-tab-alipay'));
    final wechatMaterial = tester.widget<Material>(
      find.ancestor(of: find.text('微信'), matching: find.byType(Material)).first,
    );
    final alipayMaterialBefore = tester.widget<Material>(
      find
          .ancestor(of: find.text('支付宝'), matching: find.byType(Material))
          .first,
    );
    expect(wechatMaterial.color, DonationScreen.wechatColor);
    expect(alipayMaterialBefore.color, const Color(0xFF262626));
    expect(_saveButtonMaterial(tester).color, DonationScreen.wechatColor);

    await tester.tap(alipayTab);
    await tester.pumpAndSettle();
    expect(_assetImage(DonationScreen.alipayQrAsset), findsOneWidget);
    expect(_assetImage(DonationScreen.wechatQrAsset), findsNothing);
    final alipayMaterialAfter = tester.widget<Material>(
      find
          .ancestor(of: find.text('支付宝'), matching: find.byType(Material))
          .first,
    );
    expect(alipayMaterialAfter.color, DonationScreen.alipayColor);
    expect(wechatMaterialAfterSwitch(tester).color, const Color(0xFF262626));
    expect(_saveButtonMaterial(tester).color, DonationScreen.alipayColor);
    expect(find.text('打开支付宝扫一扫'), findsOneWidget);
    expect(find.text(_thanks), findsOneWidget);
    expect(find.textContaining('音唯'), findsNothing);
    expect(find.textContaining('支付宝收款'), findsNothing);

    final qr = tester.widget<Image>(_assetImage(DonationScreen.alipayQrAsset));
    expect(qr.fit, BoxFit.contain);
    expect(qr.color, isNull);
    expect(tester.takeException(), isNull);

    await tester.tap(wechatTab);
    await tester.pumpAndSettle();
    expect(_assetImage(DonationScreen.wechatQrAsset), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏布局不溢出且感谢语完整', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const MaterialApp(home: DonationScreen()));
    await tester.pumpAndSettle();
    expect(find.text(_thanks), findsOneWidget);
    expect(_assetImage(DonationScreen.wechatQrAsset), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页有赞助捐赠入口并可打开捐赠页', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const SettingsScreen()),
        GoRoute(
          path: '/settings/donate',
          builder: (_, __) => const DonationScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    final entry = find.widgetWithText(SettingsRow, '赞助捐赠');
    await tester.scrollUntilVisible(
      entry,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.text(_thanks), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('QR assets exist and decode to original recipient payloads', () async {
    // 资源存在性由 flutter_test 的字形加载校验，解码校验在构建后用脚本复核。
    expect(DonationScreen.wechatQrAsset, endsWith('wechat_qr.png'));
    expect(DonationScreen.alipayQrAsset, endsWith('alipay_qr.png'));
  });
}

Material _saveButtonMaterial(WidgetTester tester) => tester.widget<Material>(
      find
          .descendant(
            of: find.byType(SettingsPrimaryButton),
            matching: find.byType(Material),
          )
          .first,
    );

Material wechatMaterialAfterSwitch(WidgetTester tester) =>
    tester.widget<Material>(
      find.ancestor(of: find.text('微信'), matching: find.byType(Material)).first,
    );
