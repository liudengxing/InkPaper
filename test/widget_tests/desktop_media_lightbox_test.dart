// WP-05 桌面内联图片灯箱 Widget 测试。
//
// 使用内存字节（1×1 PNG）+ 注入的平台 IO，不触碰真实文件、剪贴板或进程。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_image_lightbox.dart';

/// 1×1 透明 PNG（base64）。
const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

List<int> get _pngBytes => base64Decode(_pngBase64);

LightboxPlatformAdapters _adapters({
  Future<List<int>?> Function(String path)? readBytes,
  Future<void> Function(String path)? reveal,
  Future<void> Function(String path)? saveAs,
  Future<bool> Function(List<int> bytes)? copy,
}) {
  return LightboxPlatformAdapters(
    readBytes: readBytes == null
        ? null
        : (path) async {
            final decoded = await readBytes(path);
            return decoded == null ? null : Uint8List.fromList(decoded);
          },
    revealInExplorer: reveal,
    saveAs: saveAs,
    copyImage:
        copy == null ? null : (bytes) async => copy(Uint8List.fromList(bytes)),
  );
}

Future<void> _pumpLightbox(
  WidgetTester tester, {
  LightboxPlatformAdapters? adapters,
  String? title,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: DesktopImageLightbox(
        imagePathOrUri: 'file:///tmp/photo.png',
        title: title ?? 'photo.png',
        adapters: adapters,
      ),
    ),
  );
  await tester.pump();
}

DesktopImageLightboxState _state(WidgetTester tester) =>
    tester.state<DesktopImageLightboxState>(
      find.byType(DesktopImageLightbox),
    );

void main() {
  testWidgets('TL-01 打开后显示标题与图片', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    expect(find.text('photo.png'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(_state(tester).hasImage, isTrue);
  });

  testWidgets('TL-02 旋转按钮顺时针转动 90°', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    await tester.tap(find.byTooltip('顺时针旋转 90°'));
    await tester.pump();
    expect(_state(tester).rotationTurns, 1);

    await tester.tap(find.byTooltip('顺时针旋转 90°'));
    await tester.pump();
    expect(_state(tester).rotationTurns, 2);
  });

  testWidgets('TL-03 1:1 按钮复位缩放为实际大小', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    await tester.tap(find.byTooltip('放大'));
    await tester.pump();
    expect(_state(tester).scale, greaterThan(1));

    await tester.tap(find.byTooltip('实际大小'));
    await tester.pump();
    expect(_state(tester).scale, closeTo(1, 1e-9));
  });

  testWidgets('TL-04 适应窗口复位缩放与旋转', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    await tester.tap(find.byTooltip('顺时针旋转 90°'));
    await tester.tap(find.byTooltip('放大'));
    await tester.pump();
    expect(_state(tester).rotationTurns, 1);
    expect(_state(tester).scale, greaterThan(1));

    await tester.tap(find.byTooltip('适应窗口'));
    await tester.pump();
    expect(_state(tester).scale, closeTo(1, 1e-9));
    expect(_state(tester).rotationTurns, 0);
  });

  testWidgets('TL-05 放大 / 缩小按钮调整缩放比例', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    await tester.tap(find.byTooltip('放大'));
    await tester.pump();
    final zoomedIn = _state(tester).scale;
    expect(zoomedIn, greaterThan(1));

    await tester.tap(find.byTooltip('缩小'));
    await tester.pump();
    expect(_state(tester).scale, lessThan(zoomedIn));
  });

  testWidgets('TL-06 Esc 关闭灯箱路由', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: Text('home'))),
    );

    final context = tester.element(find.byType(Scaffold));
    // push 返回的 Future 要等路由 pop 才完成，这里不能 await。
    unawaited(
      showDesktopImageLightbox(
        context,
        imagePathOrUri: 'file:///tmp/photo.png',
        adapters: _adapters(readBytes: (_) async => _pngBytes),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DesktopImageLightbox), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(DesktopImageLightbox), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('TL-07 图片读取失败显示占位，不崩溃', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => null),
    );

    expect(find.text('图片加载失败'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('TL-08 工具条包含全部动作按钮', (tester) async {
    await _pumpLightbox(
      tester,
      adapters: _adapters(readBytes: (_) async => _pngBytes),
    );

    for (final tooltip in <String>[
      '放大',
      '缩小',
      '实际大小',
      '适应窗口',
      '顺时针旋转 90°',
      '在资源管理器中显示',
      '另存为',
      '复制图片',
      '关闭 (Esc)',
    ]) {
      expect(find.byTooltip(tooltip), findsOneWidget, reason: tooltip);
    }
  });

  testWidgets('TL-09 资源管理器 / 另存为 / 复制图片调用注入适配器', (tester) async {
    var revealCalled = false;
    var saveAsCalled = false;
    var copyCalled = false;

    await _pumpLightbox(
      tester,
      adapters: _adapters(
        readBytes: (_) async => _pngBytes,
        reveal: (_) async => revealCalled = true,
        saveAs: (_) async => saveAsCalled = true,
        copy: (_) async {
          copyCalled = true;
          return true;
        },
      ),
    );

    await tester.tap(find.byTooltip('在资源管理器中显示'));
    await tester.tap(find.byTooltip('另存为'));
    await tester.tap(find.byTooltip('复制图片'));
    await tester.pump();

    expect(revealCalled, isTrue);
    expect(saveAsCalled, isTrue);
    expect(copyCalled, isTrue);
  });
}
