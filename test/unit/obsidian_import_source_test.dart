// OBS-02 · 来源身份与 ID 派生单测
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/obsidian_import_source.dart';

void main() {
  const sourceA =
      ObsidianImportSource(key: 'vault-aaaa-1111', displayName: '工作');
  const sourceB =
      ObsidianImportSource(key: 'vault-bbbb-2222', displayName: '工作');

  group('ObsidianImportSource 身份', () {
    test('fingerprint 是 10 位十六进制且稳定', () {
      expect(sourceA.fingerprint, matches(RegExp(r'^[0-9a-f]{10}$')));
      const again = ObsidianImportSource(key: 'vault-aaaa-1111');
      expect(again.fingerprint, sourceA.fingerprint);
    });

    test('displayName 不参与身份：同名不同 key 指纹不同', () {
      expect(sourceA.displayName, sourceB.displayName);
      expect(sourceA.fingerprint, isNot(sourceB.fingerprint));
    });
  });

  group('localIdFor', () {
    test('同来源同路径 ID 稳定', () {
      final a = sourceA.localIdFor('日记/2026-01-01.md');
      final b = sourceA.localIdFor('日记/2026-01-01.md');
      expect(a, b);
    });

    test('两来源同路径不误合并', () {
      final a = sourceA.localIdFor('日记/2026-01-01.md');
      final b = sourceB.localIdFor('日记/2026-01-01.md');
      expect(a, isNot(b));
    });

    test('同来源不同路径 ID 不同', () {
      expect(
        sourceA.localIdFor('a.md'),
        isNot(sourceA.localIdFor('b.md')),
      );
    });

    test('大小写不折叠：A.md 与 a.md 是不同笔记', () {
      expect(
        sourceA.localIdFor('Notes/A.md'),
        isNot(sourceA.localIdFor('Notes/a.md')),
      );
    });

    test('前缀是 local_ 且整体为路由安全字符', () {
      final id = sourceA.localIdFor('深层/带 空格/中文.md');
      expect(id.startsWith('local_obsidian_'), isTrue);
      expect(Note.isLocalId(id), isTrue);
      // 路由安全：只含 A-Za-z0-9_- 与前缀里的下划线
      expect(id, matches(RegExp(r'^[A-Za-z0-9_\-]+$')));
      // 不含 base64Url 的补位/加号/斜杠
      expect(id.contains('='), isFalse);
      expect(id.contains('+'), isFalse);
      expect(id.contains('/'), isFalse);
      // 经过一次 URI 编解码往返不改变
      expect(Uri.decodeComponent(Uri.encodeComponent(id)), id);
    });

    test('主干大小写与字符差异都能区分（无碰撞）', () {
      final samples = <String>{
        'a.md',
        'A.md',
        'a/b.md',
        'a_b.md',
        'a b.md',
        '中文.md',
        '子/目录/名.md',
      };
      final ids = samples.map(sourceA.localIdFor).toSet();
      expect(ids.length, samples.length);
    });
  });
}
