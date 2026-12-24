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
    VoiceModelDescriptor? d,
  }) async {
    final target = d ?? descriptor;
    final dir = await s.modelDir(target.modelId, target.revision);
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

    test('修复 04：非法路径段（穿越/分隔符/保留名）被拒绝且不能删任意目录', () async {
      final s = store();
      await expectLater(
        s.modelDir('../evil', 'r1'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        s.modelDir('a/b', 'r1'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        s.modelDir('model', '..'),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        s.modelDir('CON', 'r1'),
        throwsA(isA<FormatException>()),
      );

      // 即使伪造一个非法描述符，uninstall 也不能越界删除。
      const evil = VoiceModelDescriptor(
        modelId: '..',
        revision: 'evil',
        label: 'evil',
        languages: ['zh'],
        streaming: true,
        sizeBytes: 1,
        sha256: '',
        recognizerFamily: 'zipformer-transducer',
        sources: [],
      );
      final keep = File('${tmpRoot.path}/keep.txt')..writeAsStringSync('x');
      await s.uninstall(evil);
      expect(keep.existsSync(), isTrue);
      expect(await s.isInstalled(evil), isFalse);
    });

    test('修复 03：索引保留完整参数与旧版本，卸载单个修订不影响其它修订', () async {
      final s = store();
      final r1 = VoiceModelDescriptor.fromJson({
        ...descriptor.toJson(),
        'params': const {
          'numThreads': 3,
          'sampleRate': 16000,
          'language': 'zh',
        },
      });
      final r2 = VoiceModelDescriptor.fromJson({
        ...descriptor.toJson(),
        'revision': 'rev-2',
        'label': 'v2',
        'params': const {'numThreads': 5, 'sampleRate': 16000},
      });
      for (final d in [r1, r2]) {
        final dir = await s.modelDir(d.modelId, d.revision);
        await dir.create(recursive: true);
        final bytes = utf8.encode('weight-${d.revision}');
        await File('${dir.path}/weight.bin').writeAsBytes(bytes);
        await File('${dir.path}/manifest.json').writeAsString(
          jsonEncode({
            'files': [
              {
                'name': 'weight.bin',
                'bytes': bytes.length,
                'sha256': sha256.convert(bytes).toString(),
              }
            ],
          }),
        );
        await s.recordInstalled(d);
      }
      final installed = await s.installedModels();
      expect(installed.length, 2);
      expect(
        installed.firstWhere((d) => d.revision == 'rev-1').params['numThreads'],
        3,
      );
      expect(
        installed.firstWhere((d) => d.revision == 'rev-2').params['numThreads'],
        5,
      );
      final forModel = await s.installedModelsFor(descriptor.modelId);
      expect(forModel.length, 2);

      await s.uninstall(r1);
      expect(await s.isInstalled(r1), isFalse);
      expect(await s.isInstalled(r2), isTrue);
      final left = await s.installedModels();
      expect(left.single.revision, 'rev-2');
    });

    test('并发 recordInstalled / installedModels 写索引：串行化后 JSON 始终合法且不丢条目',
        () async {
      final s = store();
      final all = List.generate(24, (i) {
        return VoiceModelDescriptor.fromJson({
          ...descriptor.toJson(),
          'modelId': 'concurrent-$i',
          'revision': 'r1',
        });
      });
      for (final d in all) {
        await writeModel(
          s,
          d: d,
          files: {
            'weight.bin': [1, 2, i2(d)],
          },
        );
      }
      // 安装索引与扫描迁移同时发生，必须共用串行队列与隔离临时文件。
      await Future.wait([
        for (final d in all) s.recordInstalled(d),
        for (var i = 0; i < 12; i++) s.installedModels(),
      ]);
      final idx = File('${tmpRoot.path}/voice_models/installed_index.json');
      final decoded = jsonDecode(await idx.readAsString());
      expect(decoded, isA<Map<String, dynamic>>());
      final models = ((decoded as Map<String, dynamic>)['models'] as List)
          .cast<Map<String, dynamic>>();
      for (final e in models) {
        expect(e['descriptor'], isA<Map>());
        expect((e['descriptor'] as Map)['modelId'], isA<String>());
      }
      expect(models.length, 24);
      expect(
        models
            .map((e) => (e['descriptor'] as Map)['modelId'] as String)
            .toSet()
            .length,
        24,
      );
      // 不应残留共享/并发临时文件。
      final leftovers = Directory('${tmpRoot.path}/voice_models')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('并发卸载与安装不损坏索引，且只移除对应条目', () async {
      final s = store();
      final all = List.generate(10, (i) {
        return VoiceModelDescriptor.fromJson({
          ...descriptor.toJson(),
          'modelId': 'uninstall-concurrent-$i',
          'revision': 'r1',
        });
      });
      for (final d in all) {
        await writeModel(
          s,
          d: d,
          files: {
            'weight.bin': [1, 2, 3],
          },
        );
        await s.recordInstalled(d);
      }
      await Future.wait([
        for (final d in all.take(5)) s.uninstall(d),
        for (final d in all.skip(5)) s.recordInstalled(d),
        s.installedModels(),
      ]);
      final idx = File('${tmpRoot.path}/voice_models/installed_index.json');
      final decoded =
          jsonDecode(await idx.readAsString()) as Map<String, dynamic>;
      final models = decoded['models'] as List;
      expect(models, hasLength(5));
      final ids = models
          .map((e) => ((e as Map)['descriptor'] as Map)['modelId'] as String)
          .toSet();
      for (final d in all.skip(5)) {
        expect(ids, contains(d.modelId));
      }
    });

    test('安装提交中断：正式目录缺失时恢复 .old 中已验证过的旧模型', () async {
      final d = VoiceModelDescriptor.fromJson({
        ...descriptor.toJson(),
        'params': const {
          'numThreads': 4,
          'sampleRate': 16000,
          'language': 'zh',
        },
      });
      final original = store();
      await writeModel(
        original,
        d: d,
        files: {
          'weight.bin': [1, 2, 3],
        },
      );
      await original.recordInstalled(d);
      expect(await original.verify(d), isTrue);
      final dir = await original.modelDir(d.modelId, d.revision);
      // 模拟正式目录已经移到 .old，新 staging 尚未发布时进程中断。
      final backup = await dir.rename('${dir.path}.old');
      final staging = Directory('${dir.path}.123.staging');
      await staging.create(recursive: true);
      await File('${staging.path}/weight.bin').writeAsBytes([9, 9, 9]);
      expect(await dir.exists(), isFalse);

      final restarted = store();
      final installed = await restarted.installedModels();
      expect(installed.single.toJson(), d.toJson());
      expect(await restarted.isInstalled(d), isTrue);
      expect(await restarted.installedPath(d), dir.path);
      expect(await restarted.verify(d), isTrue);
      expect(await File('${dir.path}/weight.bin').readAsBytes(), [1, 2, 3]);
      expect(await backup.exists(), isFalse);
    });

    test('索引提交中断：仅存 .bak 时恢复已下架模型的完整描述符', () async {
      final d = VoiceModelDescriptor.fromJson({
        ...descriptor.toJson(),
        'label': '已下架的多语言模型',
        'languages': const ['zh', 'en', 'ja'],
        'streaming': false,
        'sizeBytes': 1234,
        'sha256': sha256.convert([8, 9]).toString(),
        'recognizerFamily': 'sense-voice',
        'sources': const [
          {
            'id': 'mirror',
            'url': 'https://example.com/model.tar.bz2',
            'label': '镜像',
          },
        ],
        'license': 'MIT',
        'note': '旧版配置',
        'params': const {
          'numThreads': 3,
          'sampleRate': 16000,
          'language': 'ja',
        },
      });
      final original = store();
      await writeModel(
        original,
        d: d,
        files: {
          'model.int8.onnx': [5, 6, 7],
        },
      );
      await original.recordInstalled(d);
      expect(VoiceModelCatalog.find(d.modelId), isNull);
      final index = File('${tmpRoot.path}/voice_models/installed_index.json');
      // 模拟旧索引已经移成唯一命名的 .bak，新索引尚未替换就退出。
      await index.rename('${index.path}.123.1000.0.bak');
      expect(await index.exists(), isFalse);

      final restarted = store();
      final installed = await restarted.installedModels();
      expect(
        installed.single.toJson(),
        d.toJson(),
        reason: '磁盘扫描不能推断下架模型曾经的语言、参数、来源与摘要',
      );
      expect(await restarted.verify(d), isTrue);
      final decoded = jsonDecode(await index.readAsString()) as Map;
      final firstModel =
          (decoded['models'] as List).single as Map<String, dynamic>;
      expect(firstModel['descriptor'], d.toJson());
    });

    test('扫描与索引隔离 .staging / .old 未发布目录，不当作已安装模型', () async {
      final s = store();
      await writeModel(
        s,
        files: {
          'weight.bin': [1, 2, 3],
        },
      );
      final realDir = await s.modelDir(descriptor.modelId, descriptor.revision);
      final manifest =
          await File('${realDir.path}/manifest.json').readAsString();
      final staging = Directory('${realDir.path}.staging');
      await staging.create(recursive: true);
      await File('${staging.path}/weight.bin').writeAsBytes([1, 2, 3]);
      await File('${staging.path}/manifest.json').writeAsString(manifest);
      final old = Directory('${realDir.path}.old');
      await old.create(recursive: true);
      await File('${old.path}/weight.bin').writeAsBytes([1, 2, 3]);
      await File('${old.path}/manifest.json').writeAsString(manifest);

      final installed = await s.installedModels();
      expect(installed.map((d) => d.key).toList(), [descriptor.key]);
      expect(installed.any((d) => d.revision.endsWith('.staging')), isFalse);
      expect(installed.any((d) => d.revision.endsWith('.old')), isFalse);
    });
  });
}

int i2(VoiceModelDescriptor d) => d.modelId.length;
