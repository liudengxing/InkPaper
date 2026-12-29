import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_actions.dart';

void main() {
  group('DesktopTagActions.renameTagInContent', () {
    test('重命名独立标签、标点边界标签、行尾标签与子标签，不误伤前缀相似标签', () {
      const input = '#工作 今天推进 #工作/项目A，另有 #工作2 和 #工作_草稿\n结尾 #工作';
      final result = DesktopTagActions.renameTagInContent(input, '工作', '研发');
      expect(
        result,
        '#研发 今天推进 #研发/项目A，另有 #工作2 和 #工作_草稿\n结尾 #研发',
      );
    });

    test('处理正则特殊字符标签名', () {
      const input = '笔记 #c++ (测试) #c++/stl';
      final result = DesktopTagActions.renameTagInContent(input, 'c++', 'cpp');
      expect(result, '笔记 #cpp (测试) #cpp/stl');
    });
  });

  group('DesktopTagActions.removeTagFromContent', () {
    test('删除标签及其子标签并折叠多余水平空格，保留换行与前缀相似标签', () {
      const input = '文字 #工作/项目A #另一个\n第二行 #工作，保留 #工作2';
      final result = DesktopTagActions.removeTagFromContent(input, '工作');
      expect(result, '文字 #另一个\n第二行 ，保留 #工作2');
    });
  });
}
