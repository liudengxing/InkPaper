// ============================================================
// C1 可选语音模型：VoiceModelCatalog / VoiceModelStore 的目录与安装态
// ============================================================

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/voice_model_store.dart';

void main() {
  late Directory tmpRoot;

  setUp(() async {
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_vms_store_test_');
  });

  tearDown(() async {
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  VoiceModelStore store() =>
      VoiceModelStore(supportDirectory: () async => tmpRoot);

  const descriptor = VoiceModelDescriptor(
    modelId: 'test-standard-zh',
    revision: 'rev-1',
    label: '标准中文',
    languages: ['zh'],
    streaming: true,
    sizeBytes: 100,
    sha256: '',
    recognizerFamily: 'zipformer-transducer',
    sources: [],
  );

  Future<void> writeModel(
    VoiceModelStore s, {
    required Map<String, List<int>> files,
  }) async {
    final dir = await s.modelDir(descriptor.modelId, descriptor.revision);
    await dir.create(recursive: true);
    final entries = <Map<String, dynamic>>[];
    for (final e in files.entries) {
      await File('${dir.path}/${e.key}').writeAsBytes(e.value);
      entries.add({
        'name': e.key,
        'bytes': e.value.length,
        'sha256': sha256.convert(e.value).toString(),
      });
    }
    await File('${dir.path}/manifest.json')
        .writeAsString(jsonEncode({'files': entries}));
  }

  group('VoiceModelCatalog', () {
    test('目录里有标准中文可选模型，默认不是流式以外的类型', () {
      const d = VoiceModelCatalog.standardZh;
      expect(d.label, '标准中文');
      expect(d.streaming, isTrue);
      expect(d.languages, contains('zh'));
      expect(VoiceModelCatalog.optional, contains(d));
    });

    test('find 按 modelId 命中；未知 id 返回 null', () {
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.standardZh.modelId),
        same(VoiceModelCatalog.standardZh),
      );
      expect(VoiceModelCatalog.find('nope'), isNull);
      expect(VoiceModelCatalog.find(null), isNull);
    });

    test('内置模型可下载版：与内置同权重，ModelScope 源，含真实 size/sha', () {
      const d = VoiceModelCatalog.builtinDownload;
      expect(d.modelId, 'xiaomi-zipformer-small-35m');
      expect(d.revision, 'chunk-32-left-128');
      expect(d.recognizerFamily, 'zipformer-transducer');
      expect(d.streaming, isTrue);
      expect(d.languages, containsAll(['zh', 'en', 'yue']));
      expect(d.sizeBytes, 73486726);
      expect(d.sha256, hasLength(64));
      expect(d.sources, isNotEmpty);
      expect(d.sources.first.id, 'modelscope');
      expect(d.sources.first.url, contains('xiaomi-zipformer-small-35m'));
      // 在可选列表里，可被 find 命中。
      expect(VoiceModelCatalog.optional, contains(d));
      expect(VoiceModelCatalog.find(d.modelId), same(d));
    });
  });

  group('VoiceModelStore', () {
    test('未安装 → isInstalled false，installedPath null', () async {
      final s = store();
      expect(await s.isInstalled(descriptor), isFalse);
      expect(await s.installedPath(descriptor), isNull);
    });

    test('写入合法模型 → isInstalled / verify true，installedPath 指向目录', () async {
      final s = store();
      await writeModel(
        s,
        files: {
          'a.bin': List<int>.generate(16, (i) => i),
          'b.txt': utf8.encode('tokens'),
        },
      );
      expect(await s.isInstalled(descriptor), isTrue);
      expect(await s.verify(descriptor), isTrue);
      expect(await s.installedPath(descriptor), isNotNull);
    });

    test('文件被改坏一个字节 → verify false', () async {
      final s = store();
      await writeModel(s, files: {'a.bin': List<int>.generate(16, (i) => i)});
      final dir = await s.modelDir(descriptor.modelId, descriptor.revision);
      final f = File('${dir.path}/a.bin');
      await f.writeAsBytes(List<int>.generate(16, (i) => i + 1));
      expect(await s.verify(descriptor), isFalse);
    });

    test('空 manifest files → verify false', () async {
      final s = store();
      final dir = await s.modelDir(descriptor.modelId, descriptor.revision);
      await dir.create(recursive: true);
      await File('${dir.path}/manifest.json')
          .writeAsString(jsonEncode({'files': []}));
      expect(await s.verify(descriptor), isFalse);
    });

    test('uninstall 只删该模型目录，其它模型不受影响', () async {
      final s = store();
      final small = <String, List<int>>{
        'a.bin': [1, 2, 3],
      };
      await writeModel(s, files: small);
      final other = await s.modelDir('other-model', 'rev-1');
      await other.create(recursive: true);
      await File('${other.path}/keep.bin').writeAsBytes([9]);

      await s.uninstall(descriptor);

      expect(await s.isInstalled(descriptor), isFalse);
      expect(await other.exists(), isTrue);
    });

    test('usedBytes 统计 voice_models 下全部文件字节', () async {
      final s = store();
      final small = <String, List<int>>{
        'a.bin': [1, 2, 3],
      };
      await writeModel(s, files: small);
      // manifest.json 自身也算在内
      final total = await s.usedBytes();
      expect(total, greaterThan(3));
    });
  });
}
