import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/font_download_screen.dart';
import 'package:inkpaper/services/font_pack_service.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

// 两个字体样本无网络、无文件写入；验证真实组件只替换外部服务边界。
final _serif = FontPack.fromJson(<String, dynamic>{
  'id': 'demo-serif',
  'family': 'InkPaperPreviewSerif',
  'label': '思源宋体',
  'faces': [
    {'name': 'regular.otf', 'bytes': 23700000, 'sha256': ''},
  ],
});
final _sans = FontPack.fromJson(<String, dynamic>{
  'id': 'demo-sans',
  'family': 'InkPaperPreviewSans',
  'label': '思源黑体',
  'faces': [
    {'name': 'regular.otf', 'bytes': 17000000, 'sha256': ''},
  ],
});

Widget _app(Widget home) => MaterialApp(
      theme: ThemeData(useMaterial3: true, fontFamily: 'Roboto'),
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        AppLocalizationsSimple.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: home),
    );

Finder _source(String host) => find.descendant(
      of: find.byKey(const ValueKey<String>('settings-font-source')),
      matching: find.text(host),
    );

void main() {
  testWidgets('来源使用目录二级弹层，取消不写入，下载中不能重复触发或关闭', (tester) async {
    final pending = <Completer<bool>>[];
    final saved = <FontSource>[];
    var downloads = 0;
    final dialog = FontDownloadsDialog(
      packs: [_serif, _sans],
      source: FontSource.github,
      prepare: (_, {downloadFrom}) {
        downloads++;
        final request = Completer<bool>();
        pending.add(request);
        return request.future;
      },
      fetchCatalog: () async {},
      saveSource: (source) async => saved.add(source),
    );
    await tester.pumpWidget(_app(dialog));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byType(DropdownButton), findsNothing);
    expect(_source('GitHub'), findsOneWidget);

    await tester.tap(find.text('下载来源'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNWidgets(2));
    expect(find.text('Gitee'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    await tester.tap(find.byTooltip('关闭').last);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(saved, isEmpty);
    expect(_source('GitHub'), findsOneWidget);

    await tester.tap(find.text('下载来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gitee'));
    await tester.pumpAndSettle();
    expect(saved, [FontSource.gitee]);
    expect(_source('Gitee'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('settings-font-download-demo-serif')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-serif')),
    );
    await tester.pump();
    expect(find.text('下载'), findsOneWidget);
    expect(find.byType(SettingsProgressBar), findsOneWidget);
    expect(downloads, 1);
    expect(find.text('0% · 正在下载'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('settings-font-download-demo-sans')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SettingsRow>(
            find.byKey(const ValueKey<String>('settings-font-source')),
          )
          .onTap,
      isNull,
    );
    final progressTile =
        find.byKey(const ValueKey<String>('settings-font-progress-demo-serif'));
    for (final clickable in tester.widgetList<InkWell>(
      find.ancestor(of: progressTile, matching: find.byType(InkWell)),
    )) {
      expect(clickable.onTap, isNull);
    }
    expect(
      tester
          .widget<InkWell>(
            find.ancestor(
              of: find.text('下载'),
              matching: find.byType(InkWell),
            ),
          )
          .onTap,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('关闭'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    // 禁用态还要发一次真实指针事件，确保行、按钮和背景点击都不能退出或再次下载。
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-sans')),
      warnIfMissed: false,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-source')),
      warnIfMissed: false,
    );
    await tester.tap(find.byTooltip('关闭'), warnIfMissed: false);
    await tester.pump();
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(downloads, 1);

    await tester.runAsync(() async {
      pending.first.complete(false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('下载未完成'), findsOneWidget);
    expect(find.text('下载'), findsNWidgets(2));

    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-serif')),
    );
    await tester.pump();
    expect(find.text('0% · 正在下载'), findsOneWidget);
    expect(downloads, 2);
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-sans')),
    );
    await tester.pump();
    expect(downloads, 2);
    await tester.runAsync(() async {
      pending.last.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(find.byType(SettingsProgressBar), findsNothing);
    expect(find.textContaining('正在下载'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载中随进度更新，重试从零开始且不会带回旧百分比', (tester) async {
    final pending = <Completer<bool>>[];
    final progress = <ValueChanged<double>?>[];
    await tester.pumpWidget(
      _app(
        FontDownloadsDialog(
          packs: [_serif, _sans],
          source: FontSource.github,
          prepareWithProgress: (pack, {downloadFrom, onProgress}) {
            progress.add(onProgress);
            final request = Completer<bool>();
            pending.add(request);
            return request.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-serif')),
    );
    await tester.pumpAndSettle();
    progress.last!(0.24);
    await tester.pumpAndSettle();
    expect(find.text('24% · 正在下载'), findsOneWidget);
    expect(_progressWidth(tester, 'demo-serif'), closeTo(0.24, 0.0001));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    pending.last.complete(false);
    await tester.pumpAndSettle();
    expect(find.textContaining('下载未完成'), findsOneWidget);
    expect(find.textContaining('24%'), findsNothing);

    // 重试后：0% 立即可见，进度只增不减，100% 则在完成之前不出现。
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-font-download-demo-serif')),
    );
    await tester.pumpAndSettle();
    expect(find.text('0% · 正在下载'), findsOneWidget);
    final retry = progress.last!;
    retry(0.71);
    await tester.pumpAndSettle();
    expect(find.text('71% · 正在下载'), findsOneWidget);
    expect(_progressWidth(tester, 'demo-serif'), closeTo(0.71, 0.0001));
    retry(0.32);
    await tester.pumpAndSettle();
    expect(find.text('71% · 正在下载'), findsOneWidget);
    retry(double.nan);
    await tester.pumpAndSettle();
    expect(find.text('71% · 正在下载'), findsOneWidget);
    retry(1.0);
    await tester.pumpAndSettle();
    expect(find.text('100% · 正在下载'), findsOneWidget);
    pending.last.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsProgressBar), findsNothing);
    expect(find.textContaining('下载未完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

double _progressWidth(WidgetTester tester, String id) {
  final bar = find.byKey(ValueKey<String>('settings-font-progress-$id'));
  final filled =
      find.descendant(of: bar, matching: find.byType(FractionallySizedBox));
  return tester.widget<FractionallySizedBox>(filled).widthFactor!;
}
