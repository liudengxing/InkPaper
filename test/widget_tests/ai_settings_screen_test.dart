import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/ai_settings_screen.dart';
import 'package:inkpaper/widgets/default_prompt_panel.dart';
import 'package:provider/provider.dart';

class _SettingsProvider extends AppProvider {
  @override
  AppConfig appConfig = AppConfig(
    aiEnabled: true,
    aiApiKey: 'sk-test-key-for-widget',
    useCustomPrompt: true,
  );

  @override
  Future<void> updateConfig(AppConfig newConfig) async {
    appConfig = newConfig;
    notifyListeners();
  }
}

void main() {
  testWidgets('flat AI settings keep choices, masked fields, and save behavior',
      (tester) async {
    final provider = _SettingsProvider();
    addTearDown(provider.dispose);
    await tester.pumpWidget(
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
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (_) => const AiSettingsScreen(),
                  ),
                ),
                child: const Text('Open settings'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open settings'));
    await tester.pumpAndSettle();
    expect(find.byType(Card), findsNothing);
    expect(find.byType(DropdownButtonFormField<String>), findsNothing);

    Finder field(String label) => find.byWidgetPredicate(
          (widget) =>
              widget is TextField && widget.decoration?.labelText == label,
        );
    final pageScroll = find.byType(Scrollable).first;
    Future<void> reveal(Finder target) async {
      await tester.scrollUntilVisible(target, 110, scrollable: pageScroll);
      await tester.pumpAndSettle();
    }

    final serviceRow = find.text('API 服务');
    await reveal(serviceRow);
    await tester.tap(serviceRow);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义（兼容 OpenAI 格式）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field('API地址')).readOnly, isTrue);

    await tester.tap(serviceRow);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义（兼容 OpenAI 格式）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field('API地址')).readOnly, isFalse);
    expect(tester.widget<TextField>(field('API密钥')).obscureText, isTrue);
    await tester.enterText(field('API地址'), 'https://example.com/v1');

    final model = field('模型名称');
    await reveal(model);
    await tester.enterText(model, 'test-model');
    final continuation = field('续写提示词');
    await reveal(continuation);
    await tester.enterText(continuation, '保留原文的语气');
    expect(find.byType(DefaultPromptPanel), findsWidgets);
    expect(find.byTooltip('保存'), findsNothing);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(provider.appConfig.aiApiPreset, AppConfig.AI_PRESET_CUSTOM);
    expect(provider.appConfig.aiApiUrl, 'https://example.com/v1');
    expect(provider.appConfig.aiModel, 'test-model');
    expect(provider.appConfig.customContinuationPrompt, '保留原文的语气');
  });

  testWidgets('never shows Save button whether AI assistant is off or on',
      (tester) async {
    final provider = _SettingsProvider()..appConfig = AppConfig();
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: const MaterialApp(
          locale: Locale('zh', 'CN'),
          supportedLocales: [Locale('zh', 'CN')],
          localizationsDelegates: [
            AppLocalizationsSimple.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: AiSettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('保存'), findsNothing);

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(provider.appConfig.aiEnabled, isTrue);
    expect(find.byTooltip('保存'), findsNothing);
  });
}
