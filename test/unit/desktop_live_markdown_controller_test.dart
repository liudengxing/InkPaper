import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';

class _StyledSlice {
  const _StyledSlice(this.start, this.end, this.text, this.style);

  final int start;
  final int end;
  final String text;
  final TextStyle style;
}

List<_StyledSlice> _flatten(TextSpan root) {
  final out = <_StyledSlice>[];
  var cursor = 0;

  void visit(InlineSpan span, TextStyle inherited) {
    final effective =
        span.style != null ? inherited.merge(span.style) : inherited;
    if (span is TextSpan) {
      final text = span.text;
      if (text != null && text.isNotEmpty) {
        out.add(_StyledSlice(cursor, cursor + text.length, text, effective));
        cursor += text.length;
      }
      final children = span.children;
      if (children != null) {
        for (final child in children) {
          visit(child, effective);
        }
      }
    }
  }

  visit(root, root.style ?? const TextStyle());
  return out;
}

_StyledSlice _sliceAt(List<_StyledSlice> slices, int index) {
  return slices.firstWhere((s) => index >= s.start && index < s.end);
}

void main() {
  Future<TextSpan> buildSpan(
    WidgetTester tester,
    LiveMarkdownEditingController controller, {
    bool withComposing = true,
    TextStyle baseStyle = const TextStyle(fontSize: 15, height: 1.75),
  }) async {
    late TextSpan result;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: Builder(
          builder: (context) {
            result = controller.buildTextSpan(
              context: context,
              style: baseStyle,
              withComposing: withComposing,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(result.toPlainText(), controller.text);
    expect(result.toPlainText().length, controller.text.length);
    return result;
  }

  group('LiveMarkdownEditingController', () {
    testWidgets('标题级别字号与字重，且非活跃行前缀缩微透明、活跃行温柔显示', (tester) async {
      const doc = '# H1标题\n## H2标题\n### H3标题';
      final controller = LiveMarkdownEditingController(text: doc)
        ..selection = const TextSelection.collapsed(offset: 10); // 光标在 H2 行
      addTearDown(controller.dispose);

      final span = await buildSpan(tester, controller);
      final slices = _flatten(span);

      // H1 非活跃行
      final h1Prefix = _sliceAt(slices, 0);
      final h1Body = _sliceAt(slices, 2);
      expect(h1Prefix.style.fontSize, 1.0);
      expect(h1Prefix.style.color, Colors.transparent);
      expect(h1Body.style.fontSize, 24);
      expect(h1Body.style.fontWeight, FontWeight.w700);

      // H2 活跃行
      final h2Start = doc.indexOf('## ');
      final h2Prefix = _sliceAt(slices, h2Start);
      final h2Body = _sliceAt(slices, h2Start + 3);
      expect(h2Prefix.style.color, isNot(Colors.transparent));
      expect(h2Body.style.fontSize, 19);
      expect(h2Body.style.fontWeight, FontWeight.w700);

      // H3 非活跃行
      final h3Start = doc.indexOf('### ');
      final h3Prefix = _sliceAt(slices, h3Start);
      final h3Body = _sliceAt(slices, h3Start + 4);
      expect(h3Prefix.style.fontSize, 1.0);
      expect(h3Body.style.fontSize, 16.5);
      expect(h3Body.style.fontWeight, FontWeight.w600);
    });

    testWidgets('行内加粗、斜体、删除线、行内代码、引用与标签样式正确', (tester) async {
      const doc = '> 引用\n**粗体** *斜体* ~~删除~~ `code` #工作/设计';
      final controller = LiveMarkdownEditingController(text: doc)
        ..selection = const TextSelection.collapsed(offset: -1);
      addTearDown(controller.dispose);

      late Color accent;
      late Color tagBg;
      late TextSpan span;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Builder(
            builder: (context) {
              accent = DesktopTokens.accent(context);
              tagBg = DesktopTokens.tagPillBg(context);
              span = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 15, height: 1.75),
                withComposing: false,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(span.toPlainText(), doc);
      final slices = _flatten(span);

      expect(
        _sliceAt(slices, doc.indexOf('引用')).style.fontStyle,
        FontStyle.italic,
      );
      expect(
        _sliceAt(slices, doc.indexOf('粗体')).style.fontWeight,
        FontWeight.w700,
      );
      expect(
        _sliceAt(slices, doc.indexOf('斜体')).style.fontStyle,
        FontStyle.italic,
      );
      expect(
        _sliceAt(slices, doc.indexOf('删除'))
            .style
            .decoration
            ?.contains(TextDecoration.lineThrough),
        isTrue,
      );
      expect(
        _sliceAt(slices, doc.indexOf('code')).style.fontFamilyFallback,
        kDesktopMonoFontFallback,
      );
      final tagSlice = _sliceAt(slices, doc.indexOf('#工作/设计'));
      expect(tagSlice.style.color, accent);
      expect(tagSlice.style.backgroundColor, tagBg);
    });

    testWidgets('围栏代码块使用等宽字体回退且不解析内部加粗或标签', (tester) async {
      const doc = '```dart\nfinal x = **notBold** #notTag\n```';
      final controller = LiveMarkdownEditingController(text: doc)
        ..selection = const TextSelection.collapsed(offset: 0);
      addTearDown(controller.dispose);

      final span = await buildSpan(tester, controller);
      final slices = _flatten(span);

      final boldSlice = _sliceAt(slices, doc.indexOf('notBold'));
      final tagSlice = _sliceAt(slices, doc.indexOf('#notTag'));
      expect(boldSlice.style.fontFamilyFallback, kDesktopMonoFontFallback);
      expect(boldSlice.style.fontWeight, isNot(FontWeight.w700));
      expect(tagSlice.style.fontFamilyFallback, kDesktopMonoFontFallback);
      expect(tagSlice.style.backgroundColor, isNotNull);
    });

    testWidgets('CJK 输入法组词安全：保持 1:1 偏移并精准下划线', (tester) async {
      const text = '你好zhongwen世界';
      final controller = LiveMarkdownEditingController()
        ..value = const TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: 9),
          composing: TextRange(start: 2, end: 9),
        );
      addTearDown(controller.dispose);

      final span = await buildSpan(tester, controller);
      final slices = _flatten(span);

      for (var i = 0; i < text.length; i++) {
        final hasUnderline = _sliceAt(slices, i)
                .style
                .decoration
                ?.contains(TextDecoration.underline) ??
            false;
        expect(hasUnderline, i >= 2 && i < 9, reason: 'offset=$i');
      }
    });

    testWidgets('未闭合语法、空文本与关闭实时渲染均保持 1:1 长度不变式', (tester) async {
      final samples = <String>[
        '',
        '**未闭合加粗 ~~未闭合删除 `未闭合代码',
        '---',
        '- [x] 已完成 **粗体**\n- [ ] 未完成',
      ];
      for (final sample in samples) {
        final controller = LiveMarkdownEditingController(text: sample);
        addTearDown(controller.dispose);
        await buildSpan(tester, controller);

        controller.livePreviewEnabled = false;
        await buildSpan(tester, controller);
      }
    });

    testWidgets('livePreviewEnabled=false 返回纯样式但保留 composing 下划线',
        (tester) async {
      const text = '# 标题 zhongwen';
      final controller = LiveMarkdownEditingController(
        livePreviewEnabled: false,
      )..value = const TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
          composing: TextRange(start: 5, end: 13),
        );
      addTearDown(controller.dispose);

      final span = await buildSpan(tester, controller);
      final slices = _flatten(span);

      expect(_sliceAt(slices, 2).style.fontSize, 15);
      expect(
        _sliceAt(slices, 6)
            .style
            .decoration
            ?.contains(TextDecoration.underline),
        isTrue,
      );
    });

    testWidgets('<u>下划线</u> 与 [链接](url) 在非活跃行隐藏标记并保留 1:1 偏移', (tester) async {
      const doc = '<u>下划线</u> 和 [链接](https://example.com#anchor)\n第二行';
      final controller = LiveMarkdownEditingController(text: doc)
        ..selection = TextSelection.collapsed(offset: doc.indexOf('第二行'));
      addTearDown(controller.dispose);

      late Color accent;
      late TextSpan span;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Builder(
            builder: (context) {
              accent = DesktopTokens.accent(context);
              span = controller.buildTextSpan(
                context: context,
                style: const TextStyle(fontSize: 15, height: 1.75),
                withComposing: true,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(span.toPlainText(), doc);
      expect(span.toPlainText().length, doc.length);
      final slices = _flatten(span);

      // 非活跃行：<u> 与 </u> 缩微透明，内部「下划线」带 underline。
      final uOpen = _sliceAt(slices, 0);
      final uBody = _sliceAt(slices, 3);
      final uClose = _sliceAt(slices, doc.indexOf('</u>'));
      expect(uOpen.style.fontSize, 1.0);
      expect(uOpen.style.color, Colors.transparent);
      expect(
        uBody.style.decoration?.contains(TextDecoration.underline),
        isTrue,
      );
      expect(uClose.style.fontSize, 1.0);
      expect(uClose.style.color, Colors.transparent);

      // 非活跃行：[ 与 ](url) 缩微透明，内部「链接」为 accent 色 + underline。
      final linkOpen = _sliceAt(slices, doc.indexOf('['));
      final linkLabel = _sliceAt(slices, doc.indexOf('链接'));
      final linkClose = _sliceAt(slices, doc.indexOf(']('));
      expect(linkOpen.style.fontSize, 1.0);
      expect(linkOpen.style.color, Colors.transparent);
      expect(linkLabel.style.color, accent);
      expect(
        linkLabel.style.decoration?.contains(TextDecoration.underline),
        isTrue,
      );
      expect(linkClose.style.fontSize, 1.0);
      expect(linkClose.style.color, Colors.transparent);

      // 活跃行：标记温柔显示（非透明、非 1.0）。
      controller.selection = TextSelection.collapsed(offset: doc.indexOf('链接'));
      final activeSpan = await buildSpan(tester, controller);
      final activeSlices = _flatten(activeSpan);
      expect(_sliceAt(activeSlices, 0).style.color, isNot(Colors.transparent));
      expect(
        _sliceAt(activeSlices, doc.indexOf('](')).style.fontSize,
        isNot(1.0),
      );
    });

    testWidgets('<u> 与 [链接] 在 CJK 组词期间保持 1:1 偏移不变式，且图片语法不误判为链接',
        (tester) async {
      const doc = '<u>你好</u> [文档](https://a.test) ![图](file:///C:/a.png)';
      final controller = LiveMarkdownEditingController()
        ..value = const TextEditingValue(
          text: doc,
          selection: TextSelection.collapsed(offset: 5),
          composing: TextRange(start: 3, end: 5),
        );
      addTearDown(controller.dispose);

      final span = await buildSpan(tester, controller);
      final slices = _flatten(span);
      final imgLabelSlice = _sliceAt(slices, doc.indexOf('图'));
      expect(
        imgLabelSlice.style.decoration?.contains(TextDecoration.underline) ??
            false,
        isFalse,
      );
    });
  });
}
