import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_find_replace_bar.dart';

void main() {
  group('FindReplaceEngine 匹配与循环定位', () {
    test('多匹配返回全部非重叠区间，默认定位首个', () {
      final engine = FindReplaceEngine(text: 'foo foo foo', pattern: 'foo');
      expect(engine.matches.length, 3);
      expect(engine.currentIndex, 0);
      expect(engine.currentMatch?.start, 0);
    });

    test('next 循环：末尾回到开头', () {
      final engine = FindReplaceEngine(text: 'foo foo foo', pattern: 'foo');
      engine.next();
      expect(engine.currentIndex, 1);
      engine.next();
      expect(engine.currentIndex, 2);
      engine.next();
      expect(engine.currentIndex, 0);
    });

    test('previous 循环：开头回到末尾', () {
      final engine = FindReplaceEngine(text: 'foo foo foo', pattern: 'foo');
      engine.previous();
      expect(engine.currentIndex, 2);
      engine.previous();
      expect(engine.currentIndex, 1);
    });

    test('goTo 越界回退为 -1', () {
      final engine = FindReplaceEngine(text: 'foo foo', pattern: 'foo');
      engine.goTo(5);
      expect(engine.currentIndex, -1);
      engine.goTo(1);
      expect(engine.currentIndex, 1);
    });

    test('空搜索词无匹配，currentIndex 为 -1', () {
      final engine = FindReplaceEngine(text: '任意正文', pattern: '');
      expect(engine.matches, isEmpty);
      expect(engine.currentIndex, -1);
      expect(engine.currentMatch, isNull);
    });

    test('无匹配时 next / previous 保持 -1', () {
      final engine = FindReplaceEngine(text: 'abc', pattern: 'xyz');
      expect(engine.currentIndex, -1);
      engine.next();
      expect(engine.currentIndex, -1);
      engine.previous();
      expect(engine.currentIndex, -1);
    });
  });

  group('FindReplaceEngine 替换', () {
    test('replaceCurrent 替换当前匹配并把选区落在替换处', () {
      final engine = FindReplaceEngine(text: 'foo foo', pattern: 'foo');
      final result = engine.replaceCurrent('bar');
      expect(result.replacedCount, 1);
      expect(result.text, 'bar foo');
      expect(result.selection.start, 0);
    });

    test('无匹配时 replaceCurrent 原样返回，条数 0', () {
      final engine = FindReplaceEngine(text: 'abc', pattern: 'xyz');
      final result = engine.replaceCurrent('q');
      expect(result.replacedCount, 0);
      expect(result.text, 'abc');
    });

    test('replaceAll 替换全部并统计条数', () {
      final engine = FindReplaceEngine(text: 'foo foo foo', pattern: 'foo');
      final result = engine.replaceAll('bar');
      expect(result.replacedCount, 3);
      expect(result.text, 'bar bar bar');
      expect(result.selection.start, 0);
    });

    test('replaceAll 无匹配时文本不变', () {
      final engine = FindReplaceEngine(text: 'abc', pattern: 'xyz');
      final result = engine.replaceAll('q');
      expect(result.replacedCount, 0);
      expect(result.text, 'abc');
    });
  });

  group('FindReplaceEngine 匹配开关', () {
    test('默认大小写不敏感', () {
      final engine = FindReplaceEngine(text: 'Foo foo FOO', pattern: 'foo');
      expect(engine.matches.length, 3);
    });

    test('caseSensitive 仅匹配大小写一致项', () {
      final engine = FindReplaceEngine(
        text: 'Foo foo FOO',
        pattern: 'foo',
        caseSensitive: true,
      );
      expect(engine.matches.length, 1);
      expect(engine.currentMatch?.start, 4);
    });

    test('正则特殊字符按字面量处理', () {
      final engine = FindReplaceEngine(text: 'a.b axb', pattern: 'a.b');
      expect(engine.matches.length, 1);
      expect(engine.currentMatch?.start, 0);
    });

    test('wholeWord 跳过单词内部匹配', () {
      final engine = FindReplaceEngine(
        text: 'foo food',
        pattern: 'foo',
        wholeWord: true,
      );
      expect(engine.matches.length, 1);
      expect(engine.currentMatch?.start, 0);
    });

    test('wholeWord 普通模式下匹配单词内部', () {
      final engine = FindReplaceEngine(text: 'food', pattern: 'foo');
      expect(engine.matches.length, 1);
    });
  });
}
