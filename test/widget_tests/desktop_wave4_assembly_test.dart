// ============================================================================
// Wave 4 · 主控收官装配集成测试
// 覆盖：新补线框图标全量渲染、桌面 Toast 路由、Ctrl+/ 快捷键映射、
// 桌面更新信息映射与更新弹窗「稍后再说」交互。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_update_service.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_shortcuts.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/desktop_update_dialog.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

void main() {
  testWidgets('Wave 4 新增 SettingsGlyph 全部可渲染且不抛异常', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Wrap(
            children: <Widget>[
              for (final glyph in SettingsGlyph.values)
                SettingsIcon(glyph, size: 24, color: const Color(0xFF222222)),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byType(SettingsIcon),
      findsNWidgets(SettingsGlyph.values.length),
    );
  });

  testWidgets('桌面 ToastScope 下 SnackBarUtils 路由到右下角纸本 Toast', (tester) async {
    final controller = DesktopToastController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => DesktopToastScope(
          controller: controller,
          child: DesktopToastOverlay(
            controller: controller,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => SnackBarUtils.showSuccess(
                  context,
                  '已写入本地笔记',
                  duration: const Duration(milliseconds: 200),
                ),
                child: const Text('触发反馈'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发反馈'));
    await tester.pump();

    expect(find.text('已写入本地笔记'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(controller.entries, hasLength(1));

    // 清掉自动关闭定时器，避免测试结束时遗留 Timer。
    await tester.pump(const Duration(milliseconds: 500));
  });

  test('Ctrl+/ 与 ⌘+/ 映射到快捷键速查表回调', () {
    var shown = 0;
    final bindings = buildDesktopShellShortcuts(
      onNewNote: () {},
      onFocusSearch: () {},
      onSave: () {},
      onSelectSection: (_) {},
      onRefresh: () {},
      onClearSearch: () {},
      onShowShortcuts: () => shown++,
    );
    final slashBindings = <SingleActivator>[];
    for (final entry in bindings.entries) {
      final key = entry.key;
      if (key is SingleActivator &&
          key.trigger == LogicalKeyboardKey.slash &&
          !key.shift &&
          !key.alt) {
        slashBindings.add(key);
        entry.value();
      }
    }
    expect(slashBindings, hasLength(2));
    expect(slashBindings.any((k) => k.control), isTrue);
    expect(slashBindings.any((k) => k.meta), isTrue);
    expect(shown, 2);
  });

  test('DesktopUpdateInfo 映射到 UpdateCheckResult 字段完整', () {
    final info = DesktopUpdateInfo(
      currentVersion: '1.1.158',
      latestVersion: '1.1.159',
      releaseName: 'InkPaper v1.1.159',
      releaseNotes: '修复同步冲突与桌面端体验优化',
      downloadUrl: Uri.parse('https://example.com/InkPaper-Setup-1.1.159.exe'),
      sizeBytes: 42 * 1024 * 1024,
      sourceId: 'gitee',
    );
    final mapped = desktopUpdateInfoToCheckResult(info);
    expect(mapped.currentVersion, '1.1.158');
    expect(mapped.latestVersion, '1.1.159');
    expect(mapped.releaseName, 'InkPaper v1.1.159');
    expect(mapped.releaseNotes, contains('同步冲突'));
    expect(mapped.apkDownloadUrl, info.downloadUrl);
    expect(mapped.apkSizeBytes, 42 * 1024 * 1024);
    expect(mapped.sourceId, 'gitee');
    expect(mapped.sourceLabel, contains('Gitee'));
    expect(mapped.hasUpdate, isTrue);
  });

  testWidgets('桌面更新弹窗展示版本与说明，稍后再说触发回调', (tester) async {
    var postponed = false;
    const info = DesktopUpdateInfo(
      currentVersion: '1.1.158',
      latestVersion: '1.1.159',
      releaseName: 'InkPaper v1.1.159',
      releaseNotes: '本次更新修复若干同步与桌面端问题。',
      sizeBytes: 42 * 1024 * 1024,
      sourceId: 'github',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showDesktopUpdateDialog(
                  context,
                  info,
                  onPostpone: () => postponed = true,
                ),
                child: const Text('检查更新'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('检查更新'));
    await tester.pumpAndSettle();

    expect(find.text('发现新版本 v1.1.159'), findsOneWidget);
    expect(find.textContaining('当前版本 v1.1.158'), findsOneWidget);
    expect(find.text('本次更新修复若干同步与桌面端问题。'), findsOneWidget);

    await tester.tap(find.text('稍后再说'));
    await tester.pumpAndSettle();
    expect(postponed, isTrue);
  });
}
