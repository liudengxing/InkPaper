// ============================================================================
// WP-14 · 桌面字体栈 / 主题排版 / 滚动条配置测试
// 覆盖：回退栈常量、TextTheme 回退族注入、6px 纸本滚动条、禁用水波纹。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';

void main() {
  group('字体回退栈常量', () {
    test('正文栈优先思源 / 霞鹜文楷，Segoe UI 与雅黑兜底', () {
      expect(kDesktopFontFallback, contains('LXGW WenKai'));
      expect(kDesktopFontFallback, contains('Source Han Serif SC'));
      expect(kDesktopFontFallback, contains('Segoe UI'));
      expect(kDesktopFontFallback, contains('Microsoft YaHei UI'));
    });

    test('等宽栈包含 JetBrains Mono / Cascadia Mono / Consolas', () {
      expect(kDesktopMonoFontFallback, contains('JetBrains Mono'));
      expect(kDesktopMonoFontFallback, contains('Cascadia Mono'));
      expect(kDesktopMonoFontFallback, contains('Consolas'));
    });
  });

  group('applyDesktopTypography', () {
    final base = ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
      useMaterial3: true,
    );

    test('文本主题携带中英混排回退族', () {
      final themed = applyDesktopTypography(base, fontFamily: 'LXGW WenKai');
      final bodyLarge = themed.textTheme.bodyLarge!;
      expect(bodyLarge.fontFamily, 'LXGW WenKai');
      expect(bodyLarge.fontFamilyFallback, kDesktopFontFallback);
      final labelSmall = themed.textTheme.labelSmall!;
      expect(labelSmall.fontFamilyFallback, kDesktopFontFallback);
    });

    test('装配 6px 圆角 3 纸本滚动条', () {
      final themed = applyDesktopTypography(base);
      final scrollbar = themed.scrollbarTheme;
      final thickness = scrollbar.thickness!.resolve(<WidgetState>{})!;
      expect(thickness, 6);
      expect(scrollbar.radius, const Radius.circular(3));
    });

    test('禁用 Material 水波纹并使用标准桌面密度', () {
      final themed = applyDesktopTypography(base);
      expect(themed.splashFactory, NoSplash.splashFactory);
      expect(themed.visualDensity, VisualDensity.standard);
    });

    test('可传入自定义滚动条主题覆盖默认值', () {
      const custom = ScrollbarThemeData(thickness: WidgetStatePropertyAll(10));
      final themed = applyDesktopTypography(base, scrollbarTheme: custom);
      expect(themed.scrollbarTheme.thickness, custom.thickness);
    });
  });

  group('desktopPaperScrollbarTheme', () {
    test('厚度 6 / 圆角 3 / 无轨道底色', () {
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678));
      final theme = desktopPaperScrollbarTheme(scheme);
      expect(theme.thickness!.resolve(<WidgetState>{}), 6);
      expect(theme.radius, const Radius.circular(3));
      expect(theme.trackColor!.resolve(<WidgetState>{}), Colors.transparent);
    });
  });
}
