import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_tag_suggestions.dart';

void main() {
  group('suggestTags 过滤与排序', () {
    test('空查询返回全部候选并按路径字典序排序', () {
      final result = suggestTags(<String>['工作', '生活', '工作/项目A'], '');
      expect(result.map((e) => e.fullPath), <String>['工作', '工作/项目A', '生活']);
    });

    test('包含匹配命中末级标签', () {
      final result = suggestTags(
        <String>['工作/项目A', '生活/读书笔记', '工作/日常'],
        '项目',
      );
      expect(result.length, 1);
      expect(result.first.fullPath, '工作/项目A');
      expect(result.first.label, '项目A');
      expect(result.first.depth, 1);
    });

    test('前缀匹配排在包含匹配之前', () {
      final result = suggestTags(
        <String>['生活/工作', '工作/项目A'],
        '工作',
      );
      expect(result.first.fullPath, '工作/项目A');
    });

    test('大小写不敏感', () {
      final result = suggestTags(<String>['abc/Def'], 'DEF');
      expect(result, isNotEmpty);
      expect(result.first.label, 'Def');
    });

    test('子序列匹配返回命中下标', () {
      final result = suggestTags(<String>['single', 'signal'], 'sl');
      expect(result.length, 2);
      expect(result.first.matchedIndexes, isNotEmpty);
    });

    test('无匹配返回空列表', () {
      expect(suggestTags(<String>['工作', '生活'], '不存在的词'), isEmpty);
    });

    test('去重：相同路径只保留一条', () {
      final result = suggestTags(<String>['工作', '工作', '工作'], '');
      expect(result.length, 1);
    });

    test('自动剥离候选前缀 `#`', () {
      final result = suggestTags(<String>['#工作/项目'], '');
      expect(result.first.fullPath, '工作/项目');
    });

    test('limit 限制返回条数', () {
      final result = suggestTags(
        <String>['a', 'b', 'c', 'd'],
        '',
        limit: 2,
      );
      expect(result.length, 2);
    });
  });
}
