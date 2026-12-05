// OBS-02 · 合成 vault 夹具自检
//
// 夹具本身也要有测试，否则后面用它断言「零新增」「共享图片」时，
// 一旦夹具造错（比如文件没写进去、跳过目录真被当笔记），失败会指向
// 被测代码而不是夹具。这里只验「造的目录/文件确实存在且内容对」。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '_obs_samples/obsidian_vault_samples.dart';

void main() {
  group('SyntheticVault 夹具', () {
    late SyntheticVault vault;

    setUp(() async {
      vault = await SyntheticVault.create(prefix: 'obs_selftest_');
    });

    tearDown(() async {
      await vault.dispose();
    });

    test('写 Markdown 会自动建父目录且内容一致', () async {
      final file = await vault.writeMarkdown('子目录/深层/note.md', '# 标题\n正文\n');
      expect(await file.exists(), isTrue);
      expect(await file.readAsString(), '# 标题\n正文\n');
      expect(file.path, contains('子目录'));
    });

    test('同名二进制默认字节相同，显式 bytes 可造不同内容', () async {
      final a = await vault.writeBinary('img/pic.png', size: 8);
      final b = await vault.writeBinary('img/pic.png', size: 8);
      expect(await a.readAsBytes(), await b.readAsBytes());

      await vault.writeBinary('img/other.png', bytes: const [9, 9, 9]);
      final other = File('${vault.path}/img/other.png');
      expect(await other.readAsBytes(), const [9, 9, 9]);
    });

    test('dispose 之后根目录不再存在', () async {
      final rootPath = vault.path;
      await vault.dispose();
      expect(await Directory(rootPath).exists(), isFalse);
    });
  });

  group('buildMinimalVault 结构', () {
    test('首页/笔记A/图片齐备，.obsidian 也在（由解析层负责跳过）', () async {
      final vault = await buildMinimalVault();
      addTearDown(vault.dispose);

      expect(await File('${vault.path}/首页.md').exists(), isTrue);
      expect(await File('${vault.path}/笔记A.md').exists(), isTrue);
      expect(await File('${vault.path}/assets/pic.png').exists(), isTrue);
      expect(
        await File('${vault.path}/.obsidian/workspace.json').exists(),
        isTrue,
      );

      final home = await File('${vault.path}/首页.md').readAsString();
      expect(home, contains('[[笔记A]]'));
      expect(home, contains('assets/pic.png'));
    });
  });

  group('buildTwoSamePathVaults', () {
    test('两 vault 同路径但内容不同', () async {
      final (a, b) = await buildTwoSamePathVaults();
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      final fromA = await File('${a.path}/日记/2026-01-01.md').readAsString();
      final fromB = await File('${b.path}/日记/2026-01-01.md').readAsString();
      expect(fromA, contains('vault A'));
      expect(fromB, contains('vault B'));
      expect(fromA, isNot(equals(fromB)));
    });
  });
}
