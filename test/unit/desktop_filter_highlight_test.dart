// ============================================================================
// WP-09 · 搜索词高亮工具测试
// 覆盖：空 query / 空串安全、忽略大小写、空白分词、正则元字符按字面匹配、
// 中文匹配、重叠词合并、样式透传、无命中回退原文。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';

TextSpan _span(InlineSpan span) => span as TextSpan;

List<String> _texts(List<InlineSpan> spans) =>
    spans.map((s) => _span(s).text ?? '').toList();

void main() {
  group('highlightSearchTerms 安全兜底', () {
    test('空 query 返回单条原文 span', () {
      final spans = highlightSearchTerms('一段正文', '');
      expect(spans, hasLength(1));
      expect(_texts(spans), <String>['一段正文']);
    });

    test('空白 query 返回单条原文 span', () {
      final spans = highlightSearchTerms('一段正文', '   \t ');
      expect(spans, hasLength(1));
      expect(_texts(spans), <String>['一段正文']);
    });

    test('空文本返回单条空 span', () {
      final spans = highlightSearchTerms('', 'abc');
      expect(spans, hasLength(1));
      expect(_span(spans.first).text, '');
    });

    test('无命中时返回单条原文 span，不抛异常', () {
      final spans = highlightSearchTerms('完全无关的内容', 'xyz');
      expect(spans, hasLength(1));
      expect(_texts(spans), <String>['完全无关的内容']);
    });
  });

  group('分词与匹配', () {
    test('忽略大小写命中', () {
      final spans = highlightSearchTerms('Hello World', 'hello');
      expect(_texts(spans), <String>['Hello', ' World']);
      expect(_span(spans.first).style?.fontWeight, FontWeight.w700);
    });

    test('空白分词：多个词分别高亮', () {
      final spans = highlightSearchTerms('苹果 香蕉 橙子 香蕉', '香蕉 苹果');
      expect(_texts(spans), <String>['苹果', ' ', '香蕉', ' 橙子 ', '香蕉']);
      final highlighted = spans
          .where((s) => _span(s).style?.fontWeight == FontWeight.w700)
          .map((s) => _span(s).text)
          .toList();
      expect(highlighted, <String>['苹果', '香蕉', '香蕉']);
    });

    test('中文子串匹配', () {
      final spans = highlightSearchTerms('今天去菜市场买了苹果', '菜市场');
      expect(_texts(spans), <String>['今天去', '菜市场', '买了苹果']);
    });

    test('正则元字符按字面匹配，不抛异常', () {
      const text = '价格 (a)+99 元，公式 a.b*c';
      final spans = highlightSearchTerms(text, '(a)+');
      expect(_texts(spans), <String>['价格 ', '(a)+', '99 元，公式 a.b*c']);
      final spans2 = highlightSearchTerms(text, 'a.b*c');
      expect(_texts(spans2), <String>['价格 (a)+99 元，公式 ', 'a.b*c']);
    });

    test('重叠 / 相邻命中区间合并为一条高亮', () {
      final spans = highlightSearchTerms('abcbc', 'bc c');
      // 命中区间：bc(1-3)、bc(3-5)、c(2)、c(4) → 相邻区间合并为 1-5
      expect(_texts(spans), <String>['a', 'bcbc']);
      final highlighted = spans
          .where((s) => _span(s).style?.fontWeight == FontWeight.w700)
          .map((s) => _span(s).text)
          .toList();
      expect(highlighted, <String>['bcbc']);
    });
  });

  group('样式透传', () {
    test('baseStyle 作用于原文片段', () {
      const base = TextStyle(fontSize: 13, color: Colors.black);
      final spans = highlightSearchTerms('正文', '不存在', baseStyle: base);
      expect(_span(spans.first).style, base);
    });

    test('highlightStyle 覆盖缺省加粗', () {
      const highlight = TextStyle(color: Color(0xFF2C9678));
      final spans =
          highlightSearchTerms('苹果香蕉', '香蕉', highlightStyle: highlight);
      final highlighted = spans.firstWhere(
        (s) => _span(s).style?.color == highlight.color,
      );
      expect(_span(highlighted).text, '香蕉');
    });
  });
}
