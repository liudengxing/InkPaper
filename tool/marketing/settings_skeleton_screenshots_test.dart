// 设置页新版式（纸本目录）的交付截图：settings / preferences / webdav 三页。
//
//   flutter test tool/marketing/settings_skeleton_screenshots_test.dart
//
// 产物落在 marketing/real/raw/skeleton-*.png。渲染的是真实页面组件，字体从
// 本地 fonts/ 加载，所以截图里看到的就是装机后的样子（不含系统状态栏）。
// ignore_for_file: invalid_use_of_visible_for_testing_member
// ignore_for_file: unnecessary_import, avoid_redundant_argument_values

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/about_screen.dart';
import 'package:inkpaper/screens/import_export_main_screen.dart';
import 'package:inkpaper/screens/laboratory_screen.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/screens/webdav_settings_screen.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const double _width = 393;
const double _height = 852;
const String _fontFamily = 'InkPaperSourceHanSans';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _loadFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('capture settings skeleton', (tester) async {
    await _capture(tester, 'skeleton-settings', _shell(const SettingsScreen()));
  });

  testWidgets('capture preferences skeleton', (tester) async {
    final provider = _StubProvider();
    addTearDown(provider.dispose);
    await _capture(
      tester,
      'skeleton-preferences',
      _shell(
        PreferencesScreen(prepareFont: (_) async {}),
        provider: provider,
      ),
    );
  });

  testWidgets('capture webdav skeleton', (tester) async {
    final provider = _StubProvider();
    addTearDown(provider.dispose);
    await _capture(
      tester,
      'skeleton-webdav',
      _shell(const WebDavSettingsScreen(), provider: provider),
    );
  });

  testWidgets('capture laboratory skeleton', (tester) async {
    await _capture(
      tester,
      'skeleton-laboratory',
      _shell(const LaboratoryScreen()),
    );
  });

  testWidgets('capture import/export skeleton', (tester) async {
    await _capture(
      tester,
      'skeleton-import-export',
      _shell(const ImportExportMainScreen()),
    );
  });

  testWidgets('capture about skeleton', (tester) async {
    await _capture(tester, 'skeleton-about', _shell(const AboutScreen()));
  });

  testWidgets('capture privacy skeleton', (tester) async {
    await _capture(
      tester,
      'skeleton-privacy',
      _shell(const PrivacyPolicyScreen(showProgramEntry: false)),
    );
  });
}

/// 只提供渲染需要的状态，不碰数据库 / SharedPreferences。
class _StubProvider extends AppProvider {
  _StubProvider();

  final AppConfig _config = AppConfig(locale: AppConfig.LOCALE_ZH_CN);

  @override
  AppConfig get appConfig => _config;

  @override
  Set<String> get hiddenHomeTags => <String>{'日常', '随手记'};

  @override
  WebDavConfig get webDavConfig => const WebDavConfig(
        serverUrl: 'https://dav.jianguoyun.com/dav/',
        username: 'starstorm@mail.com',
        password: '',
        syncPath: '/小纸备份/',
        enabled: true,
        autoSync: false,
        backupImages: true,
      );

  @override
  WebDavTransferResult? get lastWebDavResult => WebDavTransferResult(
        success: true,
        isBackup: true,
        notes: 128,
        resources: 34,
        videos: 3,
        videosDeferred: 0,
        resourcesSkipped: 6,
        resourcesUnavailable: 0,
        errors: 0,
        message: '',
        errorSamples: const <String>[],
        finishedAt: DateTime(2026, 12, 16, 23, 48),
      );

  @override
  Future<void> loadLastWebDavResult() async {}

  @override
  Future<void> updateConfig(AppConfig next) async {
    notifyListeners();
  }

  @override
  Future<void> setLocale(String? locale) async {}

  @override
  Future<void> setThemeSelection(String themeSelection) async {}

  @override
  void refreshWidgetSnapshotNow() {}
}

Widget _shell(Widget home, {AppProvider? provider}) {
  final app = MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.getTheme('default', false, fontFamily: _fontFamily),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      AppLocalizationsSimple.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (context) => MediaQuery(
        data: const MediaQueryData(
          size: Size(_width, _height),
          devicePixelRatio: 3,
          padding: EdgeInsets.only(top: 48, bottom: 34),
          textScaler: TextScaler.linear(1),
        ),
        child: home,
      ),
    ),
  );
  if (provider == null) {
    return app;
  }
  return ChangeNotifierProvider<AppProvider>.value(value: provider, child: app);
}

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> assets) async {
    final loader = FontLoader(family);
    var loaded = 0;
    for (final asset in assets) {
      final file = File(asset);
      if (!file.existsSync()) {
        continue;
      }
      loader.addFont(
        file.readAsBytes().then((bytes) => ByteData.view(bytes.buffer)),
      );
      loaded++;
    }
    if (loaded > 0) {
      await loader.load();
    }
  }

  await load(_fontFamily, [
    'fonts/sourceHanSans/SourceHanSansCN-Regular.otf',
    'fonts/sourceHanSans/SourceHanSansCN-Bold.otf',
  ]);
  await load('InkPaperSourceHanSerif', [
    'fonts/sourceHanSerif/SourceHanSerifCN-Regular.otf',
    'fonts/sourceHanSerif/SourceHanSerifCN-Bold.otf',
  ]);
}

Future<void> _capture(
  WidgetTester tester,
  String name,
  Widget child,
) async {
  await tester.binding.setSurfaceSize(const Size(_width, _height));
  tester.view.devicePixelRatio = 1;
  addTearDown(() async {
    await tester.binding.setSurfaceSize(null);
    tester.view.resetDevicePixelRatio();
  });

  final repaintKey = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: repaintKey,
      child: SizedBox(width: _width, height: _height, child: child),
    ),
  );
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }

  final boundary =
      repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  // toImage 等的是真实 GPU 回调，必须跳出 fake async，否则会一直挂着。
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  });
  final dir = Directory(p.join('marketing', 'real', 'raw'));
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  File(p.join(dir.path, '$name.png')).writeAsBytesSync(bytes!);
}
