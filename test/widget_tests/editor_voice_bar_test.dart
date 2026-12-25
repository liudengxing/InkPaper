// ============================================================================
// WP-13 · EditorVoiceBar Widget 测试
// 覆盖：录音态渲染（时长 / 波形 / 预览）、完成 / 取消回调、定稿态插入回调、
// 不可用与模型缺失文案与关闭 / 下载模型回调、窄宽 360 / 600 无溢出。
// 状态 / 文本 / 回调全部参数注入，不依赖真实服务与平台通道。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';
import 'package:inkpaper/screens/desktop/editor/editor_voice_bar.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('录音态：时长、partial 预览与波形渲染，完成 / 取消回调', (tester) async {
    var stopped = 0;
    var cancelled = 0;
    await tester.pumpWidget(
      _wrap(
        EditorVoiceBar(
          state: DesktopSpeechState.recording,
          elapsed: const Duration(seconds: 5),
          partialText: '正在转写的内容',
          finalText: '',
          amplitude: 0.6,
          onStop: () => stopped += 1,
          onCancel: () => cancelled += 1,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('00:05'), findsOneWidget);
    expect(find.text('正在转写的内容'), findsOneWidget);
    expect(find.byKey(const Key('editor-voice-waveform')), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(find.bySemanticsLabel('完成并停止'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(cancelled, 1);

    await tester.tap(find.bySemanticsLabel('完成并停止'));
    await tester.pump();
    expect(stopped, 1);
  });

  testWidgets('定稿态：展示全文，插入回调收到定稿文本', (tester) async {
    String? inserted;
    var closed = 0;
    await tester.pumpWidget(
      _wrap(
        EditorVoiceBar(
          state: DesktopSpeechState.completed,
          elapsed: const Duration(seconds: 12),
          partialText: '',
          finalText: '今天下午三点开会',
          amplitude: 0,
          onInsert: (text) => inserted = text,
          onClose: () => closed += 1,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('转写完成'), findsOneWidget);
    expect(find.text('今天下午三点开会'), findsOneWidget);
    expect(find.text('插入'), findsOneWidget);

    await tester.tap(find.text('插入'));
    await tester.pump();
    expect(inserted, '今天下午三点开会');

    await tester.tap(find.bySemanticsLabel('关闭'));
    await tester.pump();
    expect(closed, 1);
  });

  testWidgets('麦克风不可用：中文提示 + 关闭回调', (tester) async {
    var closed = 0;
    await tester.pumpWidget(
      _wrap(
        EditorVoiceBar(
          state: DesktopSpeechState.error,
          elapsed: Duration.zero,
          partialText: '',
          finalText: '',
          amplitude: 0,
          availability: DesktopSpeechAvailability.microphoneUnavailable,
          onClose: () => closed += 1,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('未检测到可用麦克风'), findsOneWidget);
    expect(find.bySemanticsLabel('关闭'), findsOneWidget);

    await tester.tap(find.bySemanticsLabel('关闭'));
    await tester.pump();
    expect(closed, 1);
  });

  testWidgets('权限被拒绝：展示权限引导文案', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const EditorVoiceBar(
          state: DesktopSpeechState.error,
          elapsed: Duration.zero,
          partialText: '',
          finalText: '',
          amplitude: 0,
          availability: DesktopSpeechAvailability.permissionDenied,
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('麦克风权限被拒绝'), findsOneWidget);
  });

  testWidgets('模型缺失：下载模型回调 + 关闭回调', (tester) async {
    var opened = 0;
    var closed = 0;
    await tester.pumpWidget(
      _wrap(
        EditorVoiceBar(
          state: DesktopSpeechState.error,
          elapsed: Duration.zero,
          partialText: '',
          finalText: '',
          amplitude: 0,
          availability: DesktopSpeechAvailability.modelMissing,
          onRequestOpenModelSettings: () => opened += 1,
          onClose: () => closed += 1,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('尚未下载离线语音模型'), findsOneWidget);
    expect(find.text('下载模型'), findsOneWidget);

    await tester.tap(find.text('下载模型'));
    await tester.pump();
    expect(opened, 1);

    await tester.tap(find.bySemanticsLabel('关闭'));
    await tester.pump();
    expect(closed, 1);
  });

  testWidgets('自定义错误文案优先于可用性默认文案', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const EditorVoiceBar(
          state: DesktopSpeechState.error,
          elapsed: Duration.zero,
          partialText: '',
          finalText: '',
          amplitude: 0,
          availability: DesktopSpeechAvailability.modelMissing,
          errorMessage: '模型加载失败，请重试',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('模型加载失败，请重试'), findsOneWidget);
  });

  testWidgets('窄宽 360 与 600 无 RenderFlex 溢出', (tester) async {
    for (final width in <double>[360, 600]) {
      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: width,
            child: EditorVoiceBar(
              state: DesktopSpeechState.recording,
              elapsed: const Duration(seconds: 8),
              partialText: '窄宽下不应出现文字裁切或溢出条',
              finalText: '',
              amplitude: 0.4,
              onStop: () {},
              onCancel: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    }

    // 定稿态同样在窄宽下不溢出。
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 360,
          child: EditorVoiceBar(
            state: DesktopSpeechState.completed,
            elapsed: const Duration(seconds: 20),
            partialText: '',
            finalText: '定稿文本在窄宽下应被 ellipsis 截断而非溢出',
            amplitude: 0,
            onInsert: (_) {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
