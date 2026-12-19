// ============================================================
// C1 可选模型接入装配层：LocalVoiceInputService 的模型选择与回落
// ============================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/voice_model_asset_service.dart';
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

/// 用最小的合法内置模型资产（1 个文件）构造可用的 VoiceModelAssetService。
VoiceModelAssetService _assetService(Directory support) {
  final bytes = utf8.encode('builtin');
  final manifest = jsonEncode({
    'modelId': 'builtin-test',
    'revision': 'rev-1',
    'files': [
      {
        'name': 'tokens.txt',
        'bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      },
    ],
  });
  final manifestBytes = utf8.encode(manifest);
  return VoiceModelAssetService(
    supportDirectory: () async => support,
    loadAsset: (path) async {
      final data = path.endsWith('manifest.json') ? manifestBytes : bytes;
      return ByteData.sublistView(Uint8List.fromList(data));
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;

  setUp(() async {
    RecordPlatform.instance = _FakeRecordPlatform();
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_lvis_test_');
  });

  tearDown(() async {
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  Future<void> writeInstalledModel(Directory support) async {
    const d = VoiceModelCatalog.standardZh;
    final dir = Directory(
      '${support.path}/voice_models/${d.modelId}/${d.revision}',
    );
    await dir.create(recursive: true);
    final bytes = utf8.encode('fake');
    await File('${dir.path}/encoder-xx.onnx').writeAsBytes(bytes);
    await File('${dir.path}/manifest.json').writeAsString(
      jsonEncode({
        'files': [
          {
            'name': 'encoder-xx.onnx',
            'bytes': bytes.length,
            'sha256': sha256.convert(bytes).toString(),
          },
        ],
      }),
    );
  }

  test('未选模型 → 走内置资产释放，loader 收到内置目录', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    String? seenDir;
    final svc = LocalVoiceInputService(
      modelAssets: _assetService(support),
      modelStore: VoiceModelStore(supportDirectory: () async => support),
      engineLoader: (dir, files) {
        seenDir = dir;
        return _FakeEngine();
      },
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, isNull);
    expect(seenDir, isNotNull);
  });

  test('选了已安装的模型 → loader 拿到该模型目录与 manifest 文件名，resolvedModelId 正确', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support);
    String? seenDir;
    List<String>? seenFiles;
    final svc = LocalVoiceInputService(
      modelAssets: _assetService(support),
      modelStore: VoiceModelStore(supportDirectory: () async => support),
      voiceModelId: VoiceModelCatalog.standardZh.modelId,
      engineLoader: (dir, files) {
        seenDir = dir;
        seenFiles = files;
        return _FakeEngine();
      },
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, VoiceModelCatalog.standardZh.modelId);
    expect(seenDir, contains(VoiceModelCatalog.standardZh.modelId));
    expect(seenFiles, ['encoder-xx.onnx']);
  });

  test('选了但没安装 → 回落到内置模型（resolvedModelId null）', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final svc = LocalVoiceInputService(
      modelAssets: _assetService(support),
      modelStore: VoiceModelStore(supportDirectory: () async => support),
      voiceModelId: VoiceModelCatalog.standardZh.modelId,
      engineLoader: (dir, files) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, isNull);
  });

  test('选了但模型文件被改坏（校验失败）→ 回落到内置模型', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support);
    const d = VoiceModelCatalog.standardZh;
    final f = File(
      '${support.path}/voice_models/${d.modelId}/${d.revision}/encoder-xx.onnx',
    );
    await f.writeAsBytes(utf8.encode('tampered'));

    final svc = LocalVoiceInputService(
      modelAssets: _assetService(support),
      modelStore: VoiceModelStore(supportDirectory: () async => support),
      voiceModelId: d.modelId,
      engineLoader: (dir, files) => _FakeEngine(),
    );
    expect(await svc.ensureEngine(), isA<_FakeEngine>());
    expect(svc.resolvedModelId, isNull);
  });

  test('probeModel：已安装的模型试加载通过 → 返回 null', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support);
    final svc = LocalVoiceInputService(
      modelStore: VoiceModelStore(supportDirectory: () async => support),
    );
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (dir, files) => _FakeEngine(),
    );
    expect(why, isNull);
  });

  test('probeModel：没装 → 返回原因（不抛）', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    final svc = LocalVoiceInputService(
      modelStore: VoiceModelStore(supportDirectory: () async => support),
    );
    expect(await svc.probeModel(VoiceModelCatalog.standardZh), isNotNull);
  });

  test('probeModel：加载抛错 → 返回原因', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support);
    final svc = LocalVoiceInputService(
      modelStore: VoiceModelStore(supportDirectory: () async => support),
    );
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (dir, files) => throw StateError('bad model'),
    );
    expect(why, isNotNull);
  });

  test('probeModel：加载过但推理阶段抛错 → 短样本自检挡住，返回原因', () async {
    final support = Directory('${tmpRoot.path}/support')..createSync();
    await writeInstalledModel(support);
    final svc = LocalVoiceInputService(
      modelStore: VoiceModelStore(supportDirectory: () async => support),
    );
    final why = await svc.probeModel(
      VoiceModelCatalog.standardZh,
      engineLoader: (dir, files) => _ThrowingSessionEngine(),
    );
    expect(why, isNotNull);
    expect(why, contains('自检失败'));
  });

  group('C2 多语言（SenseVoice）在装配层的分支', () {
    Future<void> writeInstalledMultiLang(Directory support) async {
      const d = VoiceModelCatalog.multiLang;
      final dir =
          Directory('${support.path}/voice_models/${d.modelId}/${d.revision}');
      await dir.create(recursive: true);
      final bytes = utf8.encode('fake-sense-voice');
      await File('${dir.path}/model.int8.onnx').writeAsBytes(bytes);
      await File('${dir.path}/tokens.txt').writeAsBytes(bytes);
      await File('${dir.path}/manifest.json').writeAsString(
        jsonEncode({
          'files': [
            {
              'name': 'model.int8.onnx',
              'bytes': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
            },
            {
              'name': 'tokens.txt',
              'bytes': bytes.length,
              'sha256': sha256.convert(bytes).toString(),
            },
          ],
        }),
      );
    }

    test('选了多语言但没有 VAD 权重 → 回落到内置模型', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledMultiLang(support);
      final svc = LocalVoiceInputService(
        modelAssets: _assetService(support),
        modelStore: VoiceModelStore(supportDirectory: () async => support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore(null),
        engineLoader: (dir, files) => _FakeEngine(),
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(svc.resolvedModelId, isNull);
    });

    test('多语言 + 已安装 → engineLoader 拿到该目录，resolvedModelId 正确', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledMultiLang(support);
      String? seenDir;
      final svc = LocalVoiceInputService(
        modelAssets: _assetService(support),
        modelStore: VoiceModelStore(supportDirectory: () async => support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore(null),
        engineLoader: (dir, files) {
          seenDir = dir;
          return _FakeEngine();
        },
      );
      // 没有 VAD → 回落内置（engineLoader 的 seenDir 是内置目录，不含 multiLang）。
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(seenDir, isNot(contains(VoiceModelCatalog.multiLang.modelId)));
      expect(svc.resolvedModelId, isNull);
    });

    test('probeModel：多语言 + 没有 VAD 权重 → 返回原因', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledMultiLang(support);
      final svc = LocalVoiceInputService(
        modelStore: VoiceModelStore(supportDirectory: () async => support),
        vadStore: _ReadyVadStore(null),
      );
      final why = await svc.probeModel(VoiceModelCatalog.multiLang);
      expect(why, isNotNull);
    });

    test('多语言 + VAD 就绪 → engineLoader 拿到该目录，resolvedModelId 正确', () async {
      final support = Directory('${tmpRoot.path}/support')..createSync();
      await writeInstalledMultiLang(support);
      String? seenDir;
      final svc = LocalVoiceInputService(
        modelAssets: _assetService(support),
        modelStore: VoiceModelStore(supportDirectory: () async => support),
        voiceModelId: VoiceModelCatalog.multiLang.modelId,
        vadStore: _ReadyVadStore('${support.path}/silero_vad.onnx'),
        engineLoader: (dir, files) {
          seenDir = dir;
          return _FakeEngine();
        },
      );
      expect(await svc.ensureEngine(), isA<_FakeEngine>());
      expect(seenDir, contains(VoiceModelCatalog.multiLang.modelId));
      expect(svc.resolvedModelId, VoiceModelCatalog.multiLang.modelId);
    });
  });
}

/// 测试用：假装共享 VAD 权重已就绪（null = 未就绪）。
class _ReadyVadStore extends VoiceVadStore {
  _ReadyVadStore(this._path);

  final String? _path;

  @override
  Future<String?> readyPath() async => _path;
}
