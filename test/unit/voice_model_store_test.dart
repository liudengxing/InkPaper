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
    VoiceModelCatalog.setActive(null);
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

    test('轻量模型（原内置可下载版）：ModelScope 源，含真实 size/sha，是默认模型', () {
      const d = VoiceModelCatalog.lightweight;
      expect(d.modelId, 'xiaomi-zipformer-small-35m');
      expect(d.modelId, VoiceModelCatalog.defaultModelId);
      expect(d.label, '轻量模型');
      expect(d.revision, 'chunk-32-left-128');
      expect(d.recognizerFamily, 'zipformer-transducer');
      expect(d.streaming, isTrue);
      expect(d.languages, containsAll(['zh', 'en', 'yue']));
      expect(d.sizeBytes, 73486726);
      expect(d.sha256, hasLength(64));
      expect(d.sources, isNotEmpty);
      expect(d.sources.first.id, 'modelscope');
      expect(d.sources.first.url, contains('xiaomi-zipformer-small-35m'));
      // 在兜底清单里，可被 find 命中；默认模型指向它。
      expect(VoiceModelCatalog.optional, contains(d));
      expect(VoiceModelCatalog.find(d.modelId), same(d));
      expect(VoiceModelCatalog.defaultModel, same(d));
    });

    test('params 读取：intParam / stringParam / doubleParam 支持缺省回退与类型转换', () {
      const d = VoiceModelDescriptor(
        modelId: 'p',
        revision: 'r',
        label: 'l',
        languages: ['zh'],
        streaming: true,
        sizeBytes: 1,
        sha256: 'x',
        recognizerFamily: 'zipformer-transducer',
        sources: [],
        params: {
          'numThreads': 4,
          'sampleRate': '8000',
          'ratio': 1.5,
          'ratioFloat': '0.25',
          'language': 'zh',
          'badInt': 'abc',
        },
      );
      expect(d.intParam('numThreads', 2), 4);
      expect(d.intParam('sampleRate', 16000), 8000);
      expect(d.intParam('badInt', 2), 2);
      expect(d.intParam('missing', 2), 2);
      expect(d.stringParam('language', ''), 'zh');
      expect(d.stringParam('missing', 'auto'), 'auto');
      expect(d.doubleParam('ratio', 0.5), 1.5);
      expect(d.doubleParam('ratioFloat', 0.5), 0.25);
      expect(d.doubleParam('missing', 0.5), 0.5);
    });

    test('fromJson/toJson 往返：字段与 params 完整保留', () {
      const original = VoiceModelCatalog.multiLang;
      final json = original.toJson();
      final decoded = VoiceModelDescriptor.fromJson(json);
      expect(decoded.modelId, original.modelId);
      expect(decoded.revision, original.revision);
      expect(decoded.label, original.label);
      expect(decoded.languages, original.languages);
      expect(decoded.streaming, original.streaming);
      expect(decoded.sizeBytes, original.sizeBytes);
      expect(decoded.sha256, original.sha256);
      expect(decoded.recognizerFamily, original.recognizerFamily);
      expect(decoded.license, original.license);
      expect(decoded.note, original.note);
      expect(decoded.params, original.params);
      expect(decoded.sources.length, original.sources.length);
      expect(decoded.sources.first.id, original.sources.first.id);
      expect(decoded.sources.first.url, original.sources.first.url);
      expect(decoded.sources.first.label, original.sources.first.label);
      // 再序列化一次应与第一次一致。
      expect(decoded.toJson(), json);
    });

    test('fromJson 缺省字段：params 缺省为空、streaming 默认 true', () {
      final d = VoiceModelDescriptor.fromJson(const <String, dynamic>{
        'modelId': 'm',
        'revision': 'r',
        'label': 'L',
        'sizeBytes': 10,
        'sha256': 's',
        'sources': [
          {'id': 'modelscope', 'url': 'https://example.com/a.tar.bz2'},
        ],
      });
      expect(d.params, isEmpty);
      expect(d.streaming, isTrue);
      expect(d.recognizerFamily, 'zipformer-transducer');
      expect(d.sources.single.label, 'modelscope');
    });

    test('setActive 替换当前清单，find 跟随；传 null 恢复兜底清单', () {
      final cloudOnly = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'modelId': 'cloud-only',
        'label': '云端模型',
      });
      VoiceModelCatalog.setActive([cloudOnly]);
      expect(VoiceModelCatalog.models, [cloudOnly]);
      expect(VoiceModelCatalog.find('cloud-only'), same(cloudOnly));
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.standardZh.modelId),
        isNull,
      );
      // 云端下掉默认模型时，findDefault 退而取第一个流式模型。
      expect(
        VoiceModelCatalog.findDefault(VoiceModelCatalog.models),
        same(cloudOnly),
      );
      expect(VoiceModelCatalog.defaultModel, same(cloudOnly));

      VoiceModelCatalog.setActive(null);
      expect(VoiceModelCatalog.models, VoiceModelCatalog.optional);
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.standardZh.modelId),
        same(VoiceModelCatalog.standardZh),
      );
      expect(
        VoiceModelCatalog.defaultModel,
        same(VoiceModelCatalog.lightweight),
      );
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
