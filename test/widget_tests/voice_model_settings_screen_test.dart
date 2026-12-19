// ============================================================
// C1 语音模型设置页：内置/可选模型展示、未安装时的下载/导入入口、
// 已安装时的卸载入口与「卸载当前模型 → 确认切回内置」弹窗。
//
// widget 测试的 fake-async 区无法完成真实文件 I/O，所以用
// VoiceModelStore.debugOverrideIsInstalled 直接指定「哪些模型已安装」，
// 不真正下载/落盘。
// ============================================================

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/voice_model_settings_screen.dart';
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

Widget _app(AppProvider provider, {VoiceModelDownloader? downloader}) =>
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
        home: VoiceModelSettingsScreen(downloader: downloader),
      ),
    );

/// 首帧 _loading 有无限转圈动画，pumpAndSettle 会挂；用固定 pump 推进。
/// _refresh 用 debugOverrideIsInstalled 后是纯同步判定，pump 一次即可完成。
Future<void> _settle(WidgetTester tester) async {
  await tester.pump(); // 触发 initState 的 _refresh
  await tester.pump(const Duration(milliseconds: 50)); // setState 后重建
}

void main() {
  tearDown(() {
    VoiceModelStore.debugOverrideIsInstalled(null);
  });

  testWidgets('默认内置模型选中；可选模型显示「未安装」+ 下载/导入入口', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled((_) => false);

    final provider = _SettingsProvider(AppConfig());
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    // 内置轻量模型行存在
    expect(find.text('内置轻量模型'), findsOneWidget);
    // 可选模型「标准中文」以未安装状态出现
    expect(find.text('标准中文'), findsOneWidget);
    expect(find.textContaining('未安装'), findsWidgets);
    // 未安装 → 有下载与本地导入入口
    expect(find.textContaining('下载「标准中文」'), findsOneWidget);
    expect(find.text('从本地导入'), findsWidgets);
  });

  testWidgets('已安装的可选模型：显示「已安装」+ 卸载入口，点击弹确认框', (tester) async {
    VoiceModelStore.debugOverrideIsInstalled(
      (d) => d.modelId == VoiceModelCatalog.standardZh.modelId,
    );

    // 当前已选中该可选模型 → 卸载时应弹「切回内置」确认框
    final provider = _SettingsProvider(
      AppConfig(voiceModelId: VoiceModelCatalog.standardZh.modelId),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider));
    await _settle(tester);

    expect(find.textContaining('已安装'), findsWidgets);
    final uninstall = find.textContaining('卸载「标准中文」');
    expect(uninstall, findsOneWidget);

    await tester.tap(uninstall);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 确认弹窗出现，含「卸载并切回内置」
    expect(find.textContaining('卸载「标准中文」？'), findsOneWidget);
    expect(find.text('卸载并切回内置'), findsOneWidget);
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

    await tester.tap(find.textContaining('卸载「标准中文」'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 弹窗消失、模型仍是原来那个
    expect(find.text('卸载并切回内置'), findsNothing);
    expect(
      provider.appConfig.voiceModelId,
      VoiceModelCatalog.standardZh.modelId,
    );
  });

  testWidgets('选多语言模型 → 显示「分段出字」说明 + 「切回实时中文」入口', (tester) async {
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

    // 点「切回实时中文」→ standardZh 未安装，应切回内置（voiceModelId = null）
    await tester.tap(find.text('切回实时中文'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(provider.appConfig.voiceModelId, isNull);
  });

  testWidgets('选内置模型（voiceModelId=null）→ 不显示多语言「分段出字」卡片', (tester) async {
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

    // 点「下载多语言」→ 确认弹窗 → 点「下载」
    await tester.tap(find.textContaining('下载「多语言」'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, '下载'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // download 成功 → installArchive 成功 → downloadVad 失败 → 提示
    expect(find.textContaining('语音段检测模型下载失败'), findsOneWidget);
  });
}
