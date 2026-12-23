// ============================================================
// C1 语音模型设置页：模型列表来自云端清单（动态渲染）、未安装时的下载/导入
// 入口、已安装时的卸载入口与确认弹窗、多语言「分段出字」说明。
//
// widget 测试的 fake-async 区无法完成真实文件 I/O，所以用
// VoiceModelStore.debugOverrideIsInstalled 直接指定「哪些模型已安装」，
// 用注入的假 VoiceModelCatalogService 提供模型清单，不真正联网/落盘。
// ============================================================

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/voice_model_settings_screen.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/voice_model_downloader.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:provider/provider.dart';

/// 假下载器：download 成功、installArchive 返回一个目录，但 downloadVad 失败，
/// 用于验证「语音段检测模型下载失败」提示。
class _FakeDownloader extends VoiceModelDownloader {
  _FakeDownloader();

  @override
  Future<bool> download(
    VoiceModelDescriptor d, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    onProgress?.call(d.sizeBytes, d.sizeBytes);
    return true;
  }

  @override
  Future<String?> installArchive(VoiceModelDescriptor d) async => '/fake/dir';

  @override
  Future<bool> downloadVad({
    VoiceVadStore? vadStore,
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
    String? urlOverride,
  }) async =>
      false;
}

/// 假清单服务：loadLocal 返回本地清单，fetchRemote 可选返回云端更新后的清单。
class _FakeCatalogService extends VoiceModelCatalogService {
  _FakeCatalogService({
    List<VoiceModelDescriptor>? local,
    this.remote,
  })  : local = local ?? VoiceModelCatalog.optional,
        super(
          client: MockClient((_) async => http.Response('', 404)),
        );

  final List<VoiceModelDescriptor> local;
  final List<VoiceModelDescriptor>? remote;

  @override
  Future<List<VoiceModelDescriptor>> loadLocal() async {
    VoiceModelCatalog.setActive(local);
    return local;
  }

  @override
  Future<List<VoiceModelDescriptor>?> fetchRemote() async {
    final r = remote;
    if (r == null) {
      return null;
    }
    VoiceModelCatalog.setActive(r);
    return r;
  }

  @override
  void dispose() {}
}

class _SettingsProvider extends AppProvider {
  _SettingsProvider(this._config);

  AppConfig _config;

  @override
  AppConfig get appConfig => _config;

  @override
  Future<void> updateConfig(AppConfig newConfig) async {
    _config = newConfig;
    notifyListeners();
  }
}

Widget _app(
  AppProvider provider, {
  VoiceModelDownloader? downloader,
  VoiceModelCatalogService? catalogService,
}) =>
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          AppLocalizationsSimple.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: VoiceModelSettingsScreen(
          downloader: downloader,
          catalogService: catalogService ?? _FakeCatalogService(),
        ),
      ),
    );

/// 首帧 _loading 有无限转圈动画，pumpAndSettle 会挂；用固定 pump 推进。
/// 清单加载 + _refresh 在 debugOverrideIsInstalled 后都是微任务，pump 几次即可。
/// 同时把测试视口拉高：设置页是懒加载 ListView，折叠以下的下载/卸载入口默认
/// 不会构建，放大视口后全部可见。
Future<void> _settle(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pump(); // 触发 initState 的 _loadCatalog
  await tester.pump(const Duration(milliseconds: 50)); // setState 后重建
  await tester.pump(const Duration(milliseconds: 50)); // 云端刷新回来后再重建
}

void main() {
  tearDown(() {
    VoiceModelStore.debugOverrideIsInstalled(null);
    VoiceModelCatalog.setActive(null);
  });

  testWidgets('模型列表来自云端清单；默认轻量模型选中，未安装的显示下载/导入入口', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled((_) => false);

    final provider = _SettingsProvider(AppConfig());
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    // 不再有随包「内置轻量模型」行；默认模型是云端清单里的轻量模型。
    expect(find.text('内置轻量模型'), findsNothing);
    expect(find.text('轻量模型'), findsOneWidget);
    expect(find.text('标准中文'), findsOneWidget);
    expect(find.text('多语言'), findsOneWidget);
    expect(find.textContaining('未安装'), findsWidgets);
    // 未安装 → 行右侧有下载按钮，不再有本地导入入口
    expect(
      find.byKey(ValueKey('download-${VoiceModelCatalog.lightweight.modelId}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('download-${VoiceModelCatalog.standardZh.modelId}')),
      findsOneWidget,
    );
    expect(find.text('从本地导入'), findsNothing);
  });

  testWidgets('改云端清单即可增删模型：列表跟随注入的云端 catalog 渲染', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled((_) => false);

    final cloudExtra = VoiceModelDescriptor.fromJson({
      ...VoiceModelCatalog.standardZh.toJson(),
      'modelId': 'cloud-extra',
      'revision': '2026-12-01',
      'label': '云端新模型',
    });
    final catalog = _FakeCatalogService(
      local: [VoiceModelCatalog.lightweight, cloudExtra],
      remote: [VoiceModelCatalog.lightweight, cloudExtra],
    );

    final provider = _SettingsProvider(AppConfig());
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, catalogService: catalog));
    await _settle(tester);

    // 云端新增的模型出现；不在云端清单里的标准中文/多语言不出现。
    expect(find.text('云端新模型'), findsWidgets);
    expect(find.text('标准中文'), findsNothing);
    expect(find.text('多语言'), findsNothing);
  });

  testWidgets('已安装的模型：显示「已安装」+ 卸载入口，点击弹确认框', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled(
      (d) => d.modelId == VoiceModelCatalog.standardZh.modelId,
    );

    // 当前已选中该模型 → 卸载时应弹确认框
    final provider = _SettingsProvider(
      AppConfig(voiceModelId: VoiceModelCatalog.standardZh.modelId),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    expect(find.textContaining('已安装'), findsWidgets);
    final uninstall = find.byKey(
      ValueKey('uninstall-${VoiceModelCatalog.standardZh.modelId}'),
    );
    expect(uninstall, findsOneWidget);

    await tester.tap(uninstall);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 确认弹窗出现（不再有「切回内置」文案）
    expect(find.textContaining('卸载「标准中文」？'), findsOneWidget);
    expect(find.text('卸载'), findsWidgets);
    expect(find.text('卸载并切回内置'), findsNothing);
    expect(find.text('取消'), findsOneWidget);
  });

  testWidgets('卸载确认框点「取消」→ 不卸载、不切模型', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled(
      (d) => d.modelId == VoiceModelCatalog.standardZh.modelId,
    );

    final provider = _SettingsProvider(
      AppConfig(voiceModelId: VoiceModelCatalog.standardZh.modelId),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    await tester.tap(
      find.byKey(ValueKey('uninstall-${VoiceModelCatalog.standardZh.modelId}')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 弹窗消失、模型仍是原来那个
    expect(find.textContaining('卸载「标准中文」？'), findsNothing);
    expect(
      provider.appConfig.voiceModelId,
      VoiceModelCatalog.standardZh.modelId,
    );
  });

  testWidgets('选多语言模型 → 显示「分段出字」说明 + 「切回实时中文」入口；无实时模型可切时提示', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled(
      (d) => d.modelId == VoiceModelCatalog.multiLang.modelId,
    );

    final provider = _SettingsProvider(
      AppConfig(voiceModelId: VoiceModelCatalog.multiLang.modelId),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    // 多语言卡片说明 + 切回实时中文入口出现
    expect(find.textContaining('分段出字'), findsWidgets);
    expect(find.text('切回实时中文'), findsOneWidget);

    // 没有已安装的实时模型 → 提示先下载，不切换
    await tester.tap(find.text('切回实时中文'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('请先下载其他实时模型'), findsOneWidget);
    expect(
      provider.appConfig.voiceModelId,
      VoiceModelCatalog.multiLang.modelId,
    );
  });

  testWidgets('未选模型（默认轻量）→ 不显示多语言「分段出字」卡片', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled((_) => false);

    final provider = _SettingsProvider(AppConfig());
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    expect(find.textContaining('分段出字'), findsNothing);
    expect(find.text('切回实时中文'), findsNothing);
  });

  testWidgets('下载多语言模型但 VAD 下载失败 → 提示「语音段检测模型下载失败」', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled((_) => false);

    final provider = _SettingsProvider(AppConfig());
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      _app(provider, downloader: _FakeDownloader()),
    );
    await _settle(tester);

    // 点多语言行右侧下载按钮 → 确认弹窗 → 点「下载」
    await tester.tap(
      find.byKey(ValueKey('download-${VoiceModelCatalog.multiLang.modelId}')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, '下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // download 成功 → installArchive 成功 → downloadVad 失败 → 提示
    expect(find.textContaining('语音段检测模型下载失败'), findsOneWidget);
  });
}
