// ============================================================
// C1 可选模型接入装配层：LocalVoiceInputService 的模型选择、回退与配置参数
//
// 模型权重不再随包内置：默认模型（轻量模型）也要求已下载安装；
// 没装任何模型 → ensureEngine 返回 null + needsModelDownload = true。
// ============================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:record/record.dart';

/// record 插件的假平台：unit test 里没有原生通道，构造 AudioRecorder 会抛
/// MissingPluginException（RecordingService.instance 的静态初始化要它）。
class _FakeRecordPlatform extends RecordPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<void> create(String recorderId) async {}
  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig c,
  ) async =>
      const Stream.empty();
  @override
  Future<String?> stop(String recorderId) async => null;
  @override
  Future<bool> isRecording(String recorderId) async => false;
  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      true;
  @override
  Future<void> dispose(String recorderId) async {}
  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {}
  @override
  Future<void> pause(String recorderId) async {}
  @override
  Future<void> resume(String recorderId) async {}
  @override
  Future<bool> isPaused(String recorderId) async => false;
  @override
  Future<Amplitude> getAmplitude(String recorderId) async =>
      Amplitude(current: 0, max: 0);
  @override
  Future<bool> isEncoderSupported(String recorderId, AudioEncoder e) async =>
      true;
  @override
  Future<List<InputDevice>> listInputDevices(String recorderId) async =>
      const [];
  @override
  Future<void> cancel(String recorderId) async {}
  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();
}

class _FakeEngine implements LocalSpeechEngine {
  @override
  LocalSpeechEngineSession beginSession() => _FakeSession();

  @override
  void dispose() {}
}

/// 正常会话：accept/inputFinished/takeFinal 都不抛，返回空串。
class _FakeSession implements LocalSpeechEngineSession {
  @override
  void acceptPcm16(Uint8List data) {}

  @override
  String get text => '';

  @override
  void inputFinished() {}

  @override
  String takeFinalAndReset() => '';

  @override
  bool get isEndpoint => false;

  @override
  void free() {}
}

/// 加载能过、但推理阶段（beginSession 或 accept）抛错的引擎——模拟「文件校验过、
/// 权重/词表坏到推理才炸」的模型，用于验证短样本自检能挡住它。
class _ThrowingSessionEngine implements LocalSpeechEngine {
  @override
  LocalSpeechEngineSession beginSession() => throw StateError('inference boom');

  @override
  void dispose() {}
}

/// 假云端清单服务：resolve 时直接把给定清单设为当前清单。
class _FakeCatalogService extends VoiceModelCatalogService {
  _FakeCatalogService(this.models)
      : super(
          client:
              MockClient((_) async => http.Response('', HttpStatus.notFound)),
        );

  final List<VoiceModelDescriptor> models;
  int resolveCalls = 0;

  @override
  Future<List<VoiceModelDescriptor>> resolve({
    bool preferRemote = true,
  }) async {
    resolveCalls++;
    VoiceModelCatalog.setActive(models);
    return models;
  }

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;

  setUp(() async {
    RecordPlatform.instance = _FakeRecordPlatform();
    VoiceModelCatalog.setActive(null);
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_lvis_test_');
  });

  tearDown(() async {
    VoiceModelCatalog.setActive(null);
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  /// 按 manifest 写一个「已下载安装」的模型目录（verify 可通过）。
  Future<void> writeInstalledModel(
    Directory support,
    VoiceModelDescriptor d, {
    Map<String, List<int>>? files,
  }) async {
    final entries = files ?? {'weight.onnx': utf8.encode('fake-${d.modelId}')};
    final dir = Directory(
      '${support.path}/voice_models/${d.modelId}/${d.revision}',
    );
    await dir.create(recursive: true);
    final manifestFiles = <Map<String, dynamic>>[];
    for (final e in entries.entries) {
      await File('${dir.path}/${e.key}').writeAsBytes(e.value);
      manifestFiles.add({
        'name': e.key,
        'bytes': e.value.length,
        'sha256': sha256.convert(e.value).toString(),
      });
    }
    await File('${dir.path}/manifest.json')
        .writeAsString(jsonEncode({'files': manifestFiles}));
  }

  VoiceModelStore storeOf(Directory support) =>
      VoiceModelStore(supportDirectory: () async => support);

  /// 从云端 catalog.json 条目反序列化的多语言描述符（带自定义参数）。
  VoiceModelDescriptor cloudMultiLang({Map<String, Object?>? params}) {
    final base = VoiceModelCatalog.multiLang.toJson();
    base['params'] = params ??
        {
          'numThreads': 3,
          'language': 'yue',
          'sampleRate': 16000,
          'vadThreshold': 0.6,
          'vadMinSilenceDuration': 0.4,
          'vadMinSpeechDuration': 0.2,
          'vadMaxSpeechDuration': 20.0,
        };
    return VoiceModelDescriptor.fromJson(base);
  }

  test('无任何模型（首启已去掉内置模型）→ ensureEngine null，needsModelDownload true', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      engineLoader: (config) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isNull);
    expect(svc.needsModelDownload, isTrue);
    expect(svc.resolvedModelId, isNull);
    expect(svc.isEngineLoaded, isFalse);
  });

  test('默认模型（voiceModelId null）已安装 → 用默认轻量模型，参数来自配置', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    const d = VoiceModelCatalog.lightweight;
    await writeInstalledModel(
      support,
      d,
      files: {
        'encoder-chunk-32-left-128.fp16.onnx': utf8.encode('enc'),
        'decoder-chunk-32-left-128.onnx': utf8.encode('dec'),
        'joiner-chunk-32-left-128.fp16.onnx': utf8.encode('joi'),
        'tokens.txt': utf8.encode('tok'),
      },
    );
    VoiceEngineConfig? seen;
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      engineLoader: (config) {
        seen = config;
        return _FakeEngine();
      },
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.needsModelDownload, isFalse);
    expect(svc.resolvedModelId, d.modelId);
    expect(seen, isNotNull);
    expect(seen!.modelDir, contains(d.modelId));
    expect(seen!.files, contains('tokens.txt'));
    expect(seen!.recognizerFamily, 'zipformer-transducer');
    // 参数来自描述符 params（不是识别器里写死）。
    expect(seen!.numThreads, 2);
    expect(seen!.sampleRate, 16000);
    expect(seen!.language, '');
    expect(seen!.isSenseVoice, isFalse);
  });

  test('选中模型已安装 → loader 拿到该模型目录、manifest 文件名与配置参数', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    const d = VoiceModelCatalog.standardZh;
    await writeInstalledModel(
      support,
      d,
      files: {
        'encoder-xx.onnx': utf8.encode('fake'),
      },
    );
    VoiceEngineConfig? seen;
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      voiceModelId: d.modelId,
      engineLoader: (config) {
        seen = config;
        return _FakeEngine();
      },
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, d.modelId);
    expect(seen!.modelDir, contains(d.modelId));
    expect(seen!.files, ['encoder-xx.onnx']);
    expect(seen!.numThreads, d.intParam('numThreads', 2));
    expect(seen!.sampleRate, d.intParam('sampleRate', 16000));
  });

  test('选了但没安装、默认模型已安装 → 回退到默认模型', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support, VoiceModelCatalog.lightweight);
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      voiceModelId: VoiceModelCatalog.standardZh.modelId,
      engineLoader: (config) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, VoiceModelCatalog.defaultModelId);
    expect(svc.needsModelDownload, isFalse);
  });

  test('选了但没安装、默认模型也没装 → null + needsModelDownload true', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      voiceModelId: VoiceModelCatalog.standardZh.modelId,
      engineLoader: (config) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isNull);
    expect(svc.resolvedModelId, isNull);
    expect(svc.needsModelDownload, isTrue);
  });

  test('选了但模型文件被改坏（校验失败）→ 回退到已安装的默认模型', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    const d = VoiceModelCatalog.standardZh;
    await writeInstalledModel(
      support,
      d,
      files: {
        'encoder-xx.onnx': utf8.encode('fake'),
      },
    );
    // 默认模型也装好，作为回退目标。
    await writeInstalledModel(support, VoiceModelCatalog.lightweight);
    final f = File(
      '${support.path}/voice_models/${d.modelId}/${d.revision}/encoder-xx.onnx',
    );
    await f.writeAsBytes(utf8.encode('tampered'));

    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      voiceModelId: d.modelId,
      engineLoader: (config) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, VoiceModelCatalog.defaultModelId);
  });

  test('云端新增模型（当前清单里没有）→ 刷新清单后能加载，并使用云端 params', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final cloud = VoiceModelDescriptor.fromJson({
      ...VoiceModelCatalog.standardZh.toJson(),
      'modelId': 'cloud-new-model',
      'revision': '2026-12-01',
      'label': '云端新模型',
      'params': const {'numThreads': 4, 'sampleRate': 16000, 'language': 'zh'},
    });
    await writeInstalledModel(support, cloud);
    final catalog = _FakeCatalogService([cloud]);
    VoiceEngineConfig? seen;
    final svc = LocalVoiceInputService(
      modelStore: storeOf(support),
      catalogService: catalog,
      voiceModelId: 'cloud-new-model',
      engineLoader: (config) {
        seen = config;
        return _FakeEngine();
      },
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(catalog.resolveCalls, 1);
    expect(svc.resolvedModelId, 'cloud-new-model');
    expect(seen!.numThreads, 4);
    expect(seen!.sampleRate, 16000);
    expect(seen!.language, 'zh');
  });

  group('修复 03：已安装索引 / 下架模型 / 冷启动离线', () {
    VoiceModelDescriptor removedDescriptor() => VoiceModelDescriptor.fromJson({
          ...VoiceModelCatalog.standardZh.toJson(),
          'modelId': 'removed-model',
          'revision': 'r1',
          'label': '已下架模型',
          'params': const {
            'numThreads': 3,
            'sampleRate': 16000,
            'language': 'zh',
          },
        });

    test('已下架模型保留完整参数：离线冷启动仍可用，并且可卸载', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final removed = removedDescriptor();
      await writeInstalledModel(support, removed);
      final store = storeOf(support);
      // 安装时索引记录完整描述符/参数。
      await store.recordInstalled(removed);
      // 云端清单已经没有这个模型（且模拟离线）。
      VoiceModelCatalog.setActive(null);
      final catalog = _OfflineCatalogService([VoiceModelCatalog.lightweight]);
      VoiceEngineConfig? seen;
      final svc = LocalVoiceInputService(
        modelStore: store,
        catalogService: catalog,
        voiceModelId: removed.modelId,
        engineLoader: (config) {
          seen = config;
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, removed.modelId);
      expect(seen!.numThreads, 3);
      expect(VoiceModelCatalog.find(removed.modelId), isNull);

      final installed = await store.installedModels();
      expect(
        installed.where((d) => d.modelId == removed.modelId),
        hasLength(1),
      );
      expect(
        installed.firstWhere((d) => d.modelId == removed.modelId).params,
        removed.params,
      );

      await store.uninstall(removed);
      expect(await store.isInstalled(removed), isFalse);
      expect(
        (await store.installedModels())
            .where((d) => d.modelId == removed.modelId),
        isEmpty,
      );
    });

    test('云端升级 r2 但未安装：继续使用本地 r1，不强制替换', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      const r1 = VoiceModelCatalog.lightweight;
      await writeInstalledModel(support, r1);
      final store = storeOf(support);
      await store.recordInstalled(r1);
      final r2 = VoiceModelDescriptor.fromJson({
        ...r1.toJson(),
        'revision': 'r2',
        'label': '轻量模型 r2',
        'params': const {'numThreads': 6, 'sampleRate': 16000},
      });
      final catalog = _FakeCatalogService([r2]);
      VoiceModelCatalog.setActive([r2]);
      VoiceEngineConfig? seen;
      final svc = LocalVoiceInputService(
        modelStore: store,
        catalogService: catalog,
        engineLoader: (config) {
          seen = config;
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, r1.modelId);
      expect(svc.resolvedDescriptor!.revision, r1.revision);
      expect(seen!.numThreads, 2);
      expect(await store.isInstalled(r2), isFalse);
    });
  });

  group('修复 05：采样率只支持 16000', () {
    VoiceModelDescriptor withRate(int rate, {String id = 'rate-model'}) =>
        VoiceModelDescriptor.fromJson({
          ...VoiceModelCatalog.standardZh.toJson(),
          'modelId': id,
          'revision': 'r1',
          'label': '采样率测试',
          'params': {'numThreads': 2, 'sampleRate': rate},
        });

    for (final rate in [8000, 48000]) {
      test('不支持的采样率 $rate 被拒绝并保留可用模型（回退并提示）', () async {
        final support = Directory('${tmpRoot.path}/support')..createSync();
        final bad = withRate(rate);
        await writeInstalledModel(support, bad);
        await writeInstalledModel(support, VoiceModelCatalog.lightweight);
        final store = storeOf(support);
        await store.recordInstalled(bad);
        await store.recordInstalled(VoiceModelCatalog.lightweight);
        final catalog = _FakeCatalogService([bad]);
        VoiceEngineConfig? seen;
        final svc = LocalVoiceInputService(
          modelStore: store,
          catalogService: catalog,
          voiceModelId: bad.modelId,
          engineLoader: (config) {
            seen = config;
            return _FakeEngine();
          },
        );
        expect(await svc.ensureEngine(), isA<_FakeEngine>());
        expect(seen!.sampleRate, 16000);
        expect(svc.resolvedModelId, VoiceModelCatalog.defaultModelId);
        expect(svc.fallbackNotice, isNotNull);
        expect(svc.fallbackNotice, contains('轻量模型'));
      });
    }

    test('只有不支持采样率的模型 → ensureEngine 返回 null 且 lastError 说明原因', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final bad = withRate(8000, id: 'only-bad');
      await writeInstalledModel(support, bad);
      final store = storeOf(support);
      await store.recordInstalled(bad);
      final svc = LocalVoiceInputService(
        modelStore: store,
        catalogService: _FakeCatalogService([bad]),
        voiceModelId: bad.modelId,
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isNull);
      expect(svc.lastError, contains('不支持的采样率'));
      expect(svc.resolvedModelId, isNull);
    });

    test('16000 正常通过并传入引擎配置', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final ok = withRate(16000, id: 'good-rate');
      await writeInstalledModel(support, ok);
      final store = storeOf(support);
      await store.recordInstalled(ok);
      VoiceEngineConfig? seen;
      final svc = LocalVoiceInputService(
        modelStore: store,
        catalogService: _FakeCatalogService([ok]),
        voiceModelId: ok.modelId,
        engineLoader: (config) {
          seen = config;
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(seen!.sampleRate, 16000);
      expect(svc.fallbackNotice, isNull);
    });
  });

  group('修复 06：初始化失败回退与明确提示', () {
    test('选中模型加载抛错 → 回退到默认模型并提示实际模型', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.standardZh);
      await writeInstalledModel(support, VoiceModelCatalog.lightweight);
      final store = storeOf(support);
      final svc = LocalVoiceInputService(
        modelStore: store,
        voiceModelId: VoiceModelCatalog.standardZhId,
        engineLoader: (config) {
          if (config.modelDir.contains(VoiceModelCatalog.standardZhId)) {
            throw StateError('broken weights');
          }
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, VoiceModelCatalog.defaultModelId);
      expect(svc.lastError, isNull);
      expect(svc.fallbackNotice, isNotNull);
      expect(svc.fallbackNotice, contains('轻量模型'));
      expect(svc.fallbackNotice, contains('broken weights'));
    });

    test('probeModelDirectory 对不支持的采样率直接返回原因', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final d = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'params': const {'sampleRate': 48000},
      });
      await writeInstalledModel(support, d);
      final store = storeOf(support);
      final dir = await store.modelDir(d.modelId, d.revision);
      final svc = LocalVoiceInputService(modelStore: store);
      final why = await svc.probeModelDirectory(d, dir.path);
      expect(why, contains('不支持的采样率'));
    });

    test('probeModelDirectory 自检失败返回原因并释放临时引擎', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      const d = VoiceModelCatalog.lightweight;
      await writeInstalledModel(support, d);
      final store = storeOf(support);
      final dir = await store.modelDir(d.modelId, d.revision);
      final svc = LocalVoiceInputService(modelStore: store);
      final why = await svc.probeModelDirectory(
        d,
        dir.path,
        engineLoader: (config) => _ThrowingSessionEngine(),
      );
      expect(why, contains('自检失败'));
    });
  });

  group('修复 07：同 ID 调参不打断当前录音，下次会话生效', () {
    test('引擎按 ID+修订+参数指纹识别，旧引擎延迟释放', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      const base = VoiceModelCatalog.lightweight;
      await writeInstalledModel(support, base);
      final store = storeOf(support);
      await store.recordInstalled(base);
      VoiceModelCatalog.setActive([base]);
      final loaded = <_CountingEngine>[];
      final configs = <VoiceEngineConfig>[];
      final svc = LocalVoiceInputService(
        modelStore: store,
        engineLoader: (config) {
          configs.add(config);
          final e = _CountingEngine();
          loaded.add(e);
          return e;
        },
      );
      final engine1 = await svc.ensureEngine();
      expect(engine1, isNotNull);
      expect(configs.last.numThreads, 2);
      // 当前录音会话已在使用 engine1。
      final rec1 = LocalRecognitionController(engine: engine1!);
      final events = <LocalRecognitionEvent>[];
      final sub = rec1.events.listen(events.add);
      rec1.begin('s1');
      rec1.feed(Uint8List.fromList(List.filled(320, 1)));

      // 云端同 ID/修订调整参数（numThreads 2 → 4）。
      final tuned = VoiceModelDescriptor.fromJson({
        ...base.toJson(),
        'params': const {'numThreads': 4, 'sampleRate': 16000},
      });
      VoiceModelCatalog.setActive([tuned]);
      final engine2 = await svc.ensureEngine();
      expect(identical(engine2, engine1), isFalse);
      expect(configs.length, 2);
      expect(configs.last.numThreads, 4);
      // 当前录音使用的旧引擎没被释放，会话继续可用。
      expect(loaded.first.disposeCalls, 0);
      rec1.feed(Uint8List.fromList(List.filled(320, 2)));
      rec1.end();
      await Future<void>.delayed(Duration.zero);
      expect(events.any((e) => e.text.contains('旧')), isTrue);
      await sub.cancel();
      // 注意：LocalRecognitionController.dispose() 会释放传入的引擎；
      // 新引擎由 LocalVoiceInputService 统一持有并延迟释放，这里不提前释放。

      // 下一次会话复用新引擎。
      final engine3 = await svc.ensureEngine();
      expect(identical(engine3, engine2), isTrue);
      expect(configs.length, 2);
      // 整个服务销毁时才释放轮换下来的旧引擎。
      svc.dispose();
      expect(loaded.first.disposeCalls, 1);
      expect(loaded.last.disposeCalls, 1);
    });

    test('同 ID+revision 云端参数更新加载失败 → 回退到本地上一次完整参数与引擎', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      const base = VoiceModelCatalog.lightweight;
      await writeInstalledModel(support, base);
      final store = storeOf(support);
      await store.recordInstalled(base);
      VoiceModelCatalog.setActive([base]);
      final configs = <VoiceEngineConfig>[];
      final loaded = <_CountingEngine>[];
      final svc = LocalVoiceInputService(
        modelStore: store,
        engineLoader: (config) {
          configs.add(config);
          if (config.numThreads == 4) {
            throw StateError('tuned params broken');
          }
          final e = _CountingEngine();
          loaded.add(e);
          return e;
        },
      );
      final engine1 = await svc.ensureEngine();
      expect(engine1, isNotNull);
      expect(configs.single.numThreads, 2);

      // 云端在相同 ID+revision 上改参数（2 → 4），但新参数加载失败。
      final tuned = VoiceModelDescriptor.fromJson({
        ...base.toJson(),
        'params': const {'numThreads': 4, 'sampleRate': 16000},
      });
      VoiceModelCatalog.setActive([tuned]);
      final engine2 = await svc.ensureEngine();
      expect(engine2, same(engine1), reason: '应回退到本地上次可用引擎');
      expect(configs.length, 2, reason: '应尝试加载新参数一次后回退');
      expect(configs.last.numThreads, 4);
      expect(svc.resolvedDescriptor, isNotNull);
      expect(svc.resolvedDescriptor!.params['numThreads'], 2);
      expect(svc.resolvedDescriptor!.revision, base.revision);
      expect(svc.fallbackNotice, isNotNull);
      expect(loaded.length, 1);
      svc.dispose();
    });

    test('旧引擎在最后一个使用它的会话结束后及时释放', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      const base = VoiceModelCatalog.lightweight;
      await writeInstalledModel(support, base);
      final store = storeOf(support);
      await store.recordInstalled(base);
      VoiceModelCatalog.setActive([base]);
      final loaded = <_CountingEngine>[];
      final svc = LocalVoiceInputService(
        modelStore: store,
        engineLoader: (config) {
          final e = _CountingEngine();
          loaded.add(e);
          return e;
        },
      );
      final engine1 = await svc.ensureEngine();
      expect(engine1, isNotNull);
      final rec1 = LocalRecognitionController(engine: engine1!);
      rec1.begin('s1');
      rec1.feed(Uint8List.fromList(List.filled(320, 1)));

      final tuned = VoiceModelDescriptor.fromJson({
        ...base.toJson(),
        'params': const {'numThreads': 4, 'sampleRate': 16000},
      });
      VoiceModelCatalog.setActive([tuned]);
      final engine2 = await svc.ensureEngine();
      expect(engine2, isNotNull);
      expect(identical(engine2, engine1), isFalse);
      expect(loaded.first.disposeCalls, 0, reason: '会话仍在使用旧引擎');
      rec1.end();
      await Future<void>.delayed(Duration.zero);
      expect(loaded.first.disposeCalls, 1, reason: '最后一个会话结束后应释放旧引擎');
      expect(loaded.last.disposeCalls, 0, reason: '新引擎仍在使用中');
      svc.dispose();
      expect(loaded.first.disposeCalls, 1, reason: '旧引擎不能重复释放');
      expect(loaded.last.disposeCalls, 1);
    });

    test('重复开始录音复用已加载引擎，不重复校验所有已安装模型', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.standardZh);
      await writeInstalledModel(support, VoiceModelCatalog.lightweight);
      final counting = _CountingVerifyStore(() async => support);
      VoiceModelCatalog.setActive(VoiceModelCatalog.optional);
      final svc = LocalVoiceInputService(
        modelStore: counting,
        voiceModelId: VoiceModelCatalog.standardZhId,
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isNotNull);
      expect(
        counting.verifyCalls,
        lessThanOrEqualTo(1),
        reason: '首次只应校验真正选中的候选，不应校验所有已安装模型',
      );
      counting.verifyCalls = 0;
      expect(await svc.ensureEngine(), isNotNull);
      expect(counting.verifyCalls, 0, reason: '同一引擎再次开始录音不应重复校验已安装模型');
      svc.dispose();
    });
  });

  test('probeModel：已安装的模型试加载通过 → 返回 null', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support, VoiceModelCatalog.standardZh);
    final svc = LocalVoiceInputService(modelStore: storeOf(support));
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (config) => _FakeEngine(),
    );
    expect(why, isNull);
  });

  test('probeModel：没装 → 返回原因（不抛）', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final svc = LocalVoiceInputService(modelStore: storeOf(support));
    expect(await svc.probeModel(VoiceModelCatalog.standardZh), isNotNull);
  });

  test('probeModel：加载抛错 → 返回原因', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support, VoiceModelCatalog.standardZh);
    final svc = LocalVoiceInputService(modelStore: storeOf(support));
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (config) => throw StateError('bad model'),
    );
    expect(why, isNotNull);
  });

  test('probeModel：加载过但推理阶段抛错 → 短样本自检挡住，返回原因', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support, VoiceModelCatalog.standardZh);
    final svc = LocalVoiceInputService(modelStore: storeOf(support));
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (config) => _ThrowingSessionEngine(),
    );
    expect(why, isNotNull);
    expect(why, contains('自检失败'));
  });

  group('C2 多语言（SenseVoice）在装配层的分支', () {
    test('选了多语言但没装、默认模型也没装 → null + needsModelDownload', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore(null),
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isNull);
      expect(svc.needsModelDownload, isTrue);
    });

    test('多语言已装但缺 VAD、默认模型已装 → 回退到默认模型', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.multiLang);
      await writeInstalledModel(support, VoiceModelCatalog.lightweight);
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore(null),
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, VoiceModelCatalog.defaultModelId);
    });

    test('多语言已装但缺 VAD、默认模型也没装 → null + needsModelDownload', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.multiLang);
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore(null),
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isNull);
      expect(svc.needsModelDownload, isTrue);
    });

    test('probeModel：多语言 + 没有 VAD 权重 → 返回原因', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.multiLang);
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        vadStore: _ReadyVadStore(null),
      );
      final why = await svc.probeModel(VoiceModelCatalog.multiLang);
      expect(why, contains('VAD'));
    });

    test('多语言 + VAD 就绪 → 识别参数（language/numThreads/VAD）全部来自配置', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      final cloud = cloudMultiLang();
      VoiceModelCatalog.setActive([cloud]);
      await writeInstalledModel(support, cloud);

      VoiceEngineConfig? seen;
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        voiceModelId: cloud.modelId,
        vadStore: _ReadyVadStore('${support.path}/silero_vad.onnx'),
        engineLoader: (config) {
          seen = config;
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, cloud.modelId);
      expect(seen, isNotNull);
      expect(seen!.modelDir, contains(cloud.modelId));
      expect(seen!.isSenseVoice, isTrue);
      expect(seen!.numThreads, 3);
      expect(seen!.language, 'yue');
      expect(seen!.sampleRate, 16000);
      expect(seen!.vadModelPath, '${support.path}/silero_vad.onnx');
      expect(seen!.vadThreshold, 0.6);
      expect(seen!.vadMinSilenceDuration, 0.4);
      expect(seen!.vadMinSpeechDuration, 0.2);
      expect(seen!.vadMaxSpeechDuration, 20.0);
    });

    test('解析模型抛异常 → ensureEngine 不向外抛出，返回 null 并记录 lastError', () async {
      final svc = LocalVoiceInputService(
        modelStore: _ThrowingStore(),
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isNull);
      expect(svc.lastError, contains('模型解析失败'));
    });

    test('引擎加载抛异常 → ensureEngine 返回 null 并记录 lastError', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.lightweight);
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        engineLoader: (config) => throw StateError('boom'),
      );
      expect(await svc.ensureEngine(), isNull);
      expect(svc.lastError, contains('引擎加载失败'));
      expect(svc.lastError, contains('boom'));
    });

    test('录音目录不可用 → createController 返回 null 并记录 lastError', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledModel(support, VoiceModelCatalog.lightweight);
      final svc = LocalVoiceInputService(
        modelStore: storeOf(support),
        storage: _ThrowingStorage(),
        engineLoader: (config) => _FakeEngine(),
      );
      expect(await svc.createController(), isNull);
      expect(svc.lastError, contains('录音目录不可用'));
    });
  });
}

class _CountingVerifyStore extends VoiceModelStore {
  _CountingVerifyStore(Future<Directory> Function() supportDirectory)
      : super(supportDirectory: supportDirectory);

  int verifyCalls = 0;

  @override
  Future<bool> verify(VoiceModelDescriptor d) {
    verifyCalls++;
    return super.verify(d);
  }
}

class _ThrowingStore extends VoiceModelStore {
  @override
  Future<String?> installedPath(VoiceModelDescriptor d) async {
    throw StateError('io failure');
  }
}

class _ThrowingStorage extends RecordingStorageService {
  @override
  Future<String> recordingsDirPath() async {
    throw StateError('disk full');
  }
}

/// 测试用：假装共享 VAD 权重已就绪（null = 未就绪）。
class _ReadyVadStore extends VoiceVadStore {
  _ReadyVadStore(this._path);

  final String? _path;

  @override
  Future<String?> readyPath() async => _path;
}

/// 模拟离线/云端已下架：resolve 不改网络，只把「云端剩余清单」设成当前清单。
class _OfflineCatalogService extends VoiceModelCatalogService {
  _OfflineCatalogService(this.models)
      : super(
          client:
              MockClient((_) async => throw const SocketException('offline')),
        );

  final List<VoiceModelDescriptor> models;

  @override
  Future<List<VoiceModelDescriptor>> resolve({
    bool preferRemote = true,
  }) async {
    VoiceModelCatalog.setActive(models);
    return models;
  }

  @override
  Future<List<VoiceModelDescriptor>> loadLocal() async {
    VoiceModelCatalog.setActive(models);
    return models;
  }

  @override
  void dispose() {}
}

class _CountingEngine implements LocalSpeechEngine {
  int disposeCalls = 0;

  @override
  LocalSpeechEngineSession beginSession() => _CountingSession();

  @override
  void dispose() {
    disposeCalls++;
  }
}

class _CountingSession implements LocalSpeechEngineSession {
  String _text = '';

  @override
  void acceptPcm16(Uint8List data) {
    _text = '旧会话';
  }

  @override
  String get text => _text;

  @override
  void inputFinished() {}

  @override
  String takeFinalAndReset() {
    final t = _text;
    _text = '';
    return t;
  }

  @override
  bool get isEndpoint => false;

  @override
  void free() {}
}
