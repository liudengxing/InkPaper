// OBS-02 · 本地 ID 派生
//
// 验的是「稳定」与「路由安全」两条不变式：它们错了，重导会造副本、
// `/note/$id` 会查不到库。
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';

ObsidianNoteIdentity _identity(String sourceId, String path) {
  final relative = ObsidianRelativePath.tryParseScanned(path);
  expect(relative, isNotNull, reason: '样本路径必须合法：$path');
  return ObsidianNoteIdentity(sourceId: sourceId, relativePath: relative!);
}

void main() {
  test('同一身份恒定同 ID，重导与重试都不会串位', () {
    final first =
        ObsidianLocalIdScheme.resolve(_identity('vault-a', '日记/2026.md'));
    final second =
        ObsidianLocalIdScheme.resolve(_identity('vault-a', '日记/2026.md'));
    expect(first, second);
  });

  test('来源不同或路径不同必得不同 ID', () {
    final base = ObsidianLocalIdScheme.resolve(_identity('vault-a', 'a.md'));
    final otherSource =
        ObsidianLocalIdScheme.resolve(_identity('vault-b', 'a.md'));
    final otherPath =
        ObsidianLocalIdScheme.resolve(_identity('vault-a', 'b.md'));
    expect(base, isNot(otherSource));
    expect(base, isNot(otherPath));
  });

  test('ID 只含路由安全字符：拼进笔记路由不会被解码改样', () {
    final id = ObsidianLocalIdScheme.resolve(
      _identity('vault a|带 空格', '目录/文件名 %20 空格 & #符号.md'),
    );
    expect(id, startsWith(ObsidianLocalIdScheme.localIdPrefix));
    expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id), isTrue, reason: id);
    expect(Uri.decodeComponent(id), id);
  });

  test('百分号文件名不二次解码：a%20b.md 与 a b.md 是两个身份', () {
    final escaped =
        ObsidianLocalIdScheme.resolve(_identity('vault-a', 'a%20b.md'));
    final literal =
        ObsidianLocalIdScheme.resolve(_identity('vault-a', 'a b.md'));
    expect(escaped, isNot(literal));
  });

  test('注入用的 resolver 与静态方法等价', () {
    final identity = _identity('vault-a', 'x/y.md');
    expect(
      ObsidianLocalIdScheme.resolver(identity),
      ObsidianLocalIdScheme.resolve(identity),
    );
  });
}
