// ============================================================
// B2 内置模型资产：VoiceModelAssetService 的释放 / 校验 / 原子启用 / 清理
// ============================================================

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/voice_model_asset_service.dart';

void main() {
  late Directory tmpRoot;

  setUp(() async {
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_vmas_test_');
  });

  tearDown(() async {
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  // 构建一份很小的假模型（2 个文件 + manifest）。
  Future<Map<String, List<int>>> fakeModel() async {
    final a = List<int>.generate(64, (i) => i);
    final b = utf8.encode('tokens');
    return {'a.bin': a, 'b.txt': b};
  }

  Future<VoiceModelAssetService> buildService() async {
    final files = await fakeModel();
    final manifest = {
      'modelId': 'test-model',
      'revision': 'rev-1',
      'files': [
        for (final e in files.entries)
          {
            'name': e.key,
            'bytes': e.value.length,
            'sha256': sha256.convert(e.value).toString(),
          },
      ],
    };
    final assets = <String, List<int>>{
      '${VoiceModelManifest.assetRoot}/manifest.json':
          utf8.encode(jsonEncode(manifest)),
      for (final e in files.entries)
        '${VoiceModelManifest.assetRoot}/${e.key}': e.value,
    };
    return VoiceModelAssetService(
      supportDirectory: () async => tmpRoot,
      loadAsset: (key) async {
        final bytes = assets[key];
        if (bytes == null) {
          throw Exception('missing asset $key');
        }
        return ByteData.sublistView(Uint8List.fromList(bytes));
      },
    );
  }

  test('prepare 释放并校验通过；isReady true', () async {
    final svc = await buildService();
    expect(await svc.isReady(), isFalse);

    final dir = await svc.prepare();
    expect(dir, isNotNull);
    expect(dir!.path, contains('voice_models'));
    expect(await File('${dir.path}/a.bin').exists(), isTrue);
    expect(await svc.isReady(), isTrue);

    // 再次 prepare 直接返回已就绪目录
    final again = await svc.prepare();
    expect(again!.path, dir.path);
  });

  test('篡改文件后 isReady false', () async {
    final svc = await buildService();
    final dir = await svc.prepare();
    await File('${dir!.path}/a.bin').writeAsBytes([1, 2, 3]);
    expect(await svc.isReady(), isFalse);
  });

  test('pruneOldRevisions 删掉旧 revision', () async {
    final svc = await buildService();
    await svc.prepare();
    final stale = Directory('${tmpRoot.path}/voice_models/rev-0');
    await stale.create(recursive: true);
    await svc.pruneOldRevisions('rev-1');
    expect(await stale.exists(), isFalse);
    expect(await svc.isReady(), isTrue);
  });
}
