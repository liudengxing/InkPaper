// OBS-03 · 暂存快照读取器
//
// 这一层只读原生复制好的私有暂存根，属于普通文件系统；它**不能**代替 Android
// SAF 真机证据（授权、复制、释放由原生单测与 Codex 真机验收覆盖）。
//
// 这里锁住三件事：真实文件名不解码、隐藏目录跳过、超限明确报错而不截断。
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart'
    show ObsidianVaultException, ObsidianVaultFailure;

Future<void> _write(String root, String relative, String content) async {
  final file = File('$root${Platform.pathSeparator}'
      '${relative.replaceAll('/', Platform.pathSeparator)}');
  await file.parent.create(recursive: true);
  await file.writeAsString(content);
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('obsidian_staging_');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  test('扫描按真实文件名建清单，不解码百分号、跳过隐藏目录', () async {
    await _write(root.path, 'notes/a.md', 'A');
    await _write(root.path, 'notes/a%20b.md', 'B');
    await _write(root.path, 'assets/p.png', 'png');
    await _write(root.path, '.obsidian/app.json', '{}');
    await _write(root.path, '.git/config', 'x');
    await _write(root.path, '.trash/old.md', 'x');

    final snapshot = await readObsidianStagingSnapshot(
      sourceId: 'obsidian-1',
      rootPath: root.path,
      now: () => DateTime(2026, 12, 6),
    );

    final paths =
        snapshot.files.map((file) => file.relativePath.value).toList();
    expect(paths, ['assets/p.png', 'notes/a%20b.md', 'notes/a.md']);
    expect(paths, isNot(contains('notes/a b.md')));
    expect(paths.any((path) => path.startsWith('.')), isFalse);

    final a = snapshot.files.firstWhere(
      (file) => file.relativePath.value == 'notes/a.md',
    );
    expect(a.fingerprint, sha1.convert('A'.codeUnits).toString());
    expect(a.kind, ObsidianFileKind.markdown);
    expect(snapshot.capturedAt, DateTime(2026, 12, 6));
  });

  test('超过上限明确报错，不返回截断清单', () async {
    await _write(root.path, 'a.md', 'A');
    await _write(root.path, 'b.md', 'B');

    await expectLater(
      readObsidianStagingSnapshot(
        sourceId: 'obsidian-1',
        rootPath: root.path,
        maxFiles: 1,
      ),
      throwsA(
        isA<ObsidianVaultException>().having(
          (error) => error.failure,
          'failure',
          ObsidianVaultFailure.limit,
        ),
      ),
    );
  });

  test('暂存根不存在时报读取失败', () async {
    await expectLater(
      readObsidianStagingSnapshot(
        sourceId: 'obsidian-1',
        rootPath: '${root.path}${Platform.pathSeparator}missing',
      ),
      throwsA(
        isA<ObsidianVaultException>().having(
          (error) => error.failure,
          'failure',
          ObsidianVaultFailure.read,
        ),
      ),
    );
  });
}
