import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:provider/provider.dart';

class _LayoutProvider extends AppProvider {
  @override
  AppConfig get appConfig => AppConfig();

  @override
  Future<List<Note>> loadAllNotesSnapshot() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers.global/events',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          messenger.setMockMethodCallHandler(
            MethodChannel('xyz.luan/audioplayers/events/$id'),
            (_) async => null,
          );
        }
        return null;
      },
    );
  });

  for (final safeBottom in [0.0, 24.0, 48.0]) {
    for (final scale in [1.0, 1.4]) {
      testWidgets('角色贴合输入面板：安全区$safeBottom，字号$scale', (tester) async {
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final provider = _LayoutProvider();
        addTearDown(provider.dispose);
        var keyboard = 0.0;
        late StateSetter update;
        await tester.pumpWidget(
          ChangeNotifierProvider<AppProvider>.value(
            value: provider,
            child: MaterialApp(
              locale: const Locale('zh'),
              supportedLocales: const [Locale('zh'), Locale('en')],
              localizationsDelegates: const [
                AppLocalizationsSimple.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: StatefulBuilder(
                builder: (context, setState) {
                  update = setState;
                  return MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      padding: EdgeInsets.only(
                        bottom: keyboard > 0 ? 0 : safeBottom,
                      ),
                      viewPadding: EdgeInsets.only(bottom: safeBottom),
                      viewInsets: EdgeInsets.only(bottom: keyboard),
                      textScaler: TextScaler.linear(scale),
                    ),
                    child: const NoteChatScreen(),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final mascot = find.byWidgetPredicate((widget) {
          if (widget is! Image || widget.image is! AssetImage) {
            return false;
          }
          return (widget.image as AssetImage).assetName ==
              'assets/images/inkpaper_whale.webp';
        });
        final panel = find
            .ancestor(
              of: find.byType(TextField),
              matching: find.byType(SafeArea),
            )
            .first;
        void expectAligned() {
          expect(
            tester.getBottomRight(mascot).dy,
            closeTo(tester.getTopLeft(panel).dy, 0.01),
          );
          expect(tester.takeException(), isNull);
        }

        expectAligned();
        final initialTop = tester.getTopLeft(panel).dy;
        await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行\n第四行');
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(panel).dy, lessThan(initialTop));
        expectAligned();
        update(() => keyboard = 300);
        await tester.pumpAndSettle();
        expectAligned();
        update(() => keyboard = 0);
        await tester.pumpAndSettle();
        expectAligned();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }
}
