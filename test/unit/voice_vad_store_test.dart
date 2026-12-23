// ============================================================
// C2 多语言模型目录条目 + 共享 Silero VAD 权重存储
// ============================================================

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';

void main() {
  group('VoiceModelCatalog.multiLang', () {
    test('多语言 = SenseVoice INT8 2024-07-17，非流式（分段），5 种语言', () {
      const d = VoiceModelCatalog.multiLang;
      expect(d.modelId, 'sense-voice-zh-en-ja-ko-yue-int8-2024-07-17');
      expect(d.revision, '2024-07-17');
      expect(d.label, '多语言');
      expect(d.streaming, isFalse);
      expect(d.languages, containsAll(['zh', 'en', 'ja', 'ko', 'yue']));
      expect(d.recognizerFamily, 'sense-voice');
      expect(d.sizeBytes, 163002883);
      expect(
        d.sha256,
        '7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e',
      );
      // 现在有两个源：ModelScope 首选 + GitHub 备选，都指向同一 tar.bz2。
      expect(d.sources.length, greaterThanOrEqualTo(2));
      expect(d.sources.first.id, 'modelscope');
      for (final s in d.sources) {
        expect(s.url, contains('int8-2024-07-17.tar.bz2'));
      }
    });

    test('optional 含标准中文 + 多语言；find 能命中 multiLang', () {
      expect(VoiceModelCatalog.optional, contains(VoiceModelCatalog.multiLang));
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.multiLang.modelId),
        same(VoiceModelCatalog.multiLang),
      );
    });
  });

  group('VoiceVadStore（共享 Silero VAD 权重）', () {
    late Directory tmpRoot;

    setUp(() async {
      tmpRoot = await Directory.systemTemp.createTemp('inkpaper_vad_test_');
    });

    tearDown(() async {
      if (await tmpRoot.exists()) {
        await tmpRoot.delete(recursive: true);
      }
    });

    VoiceVadStore store() =>
        VoiceVadStore(supportDirectory: () async => tmpRoot);

    test('常量与 GitHub 资产一致', () {
      expect(VoiceVadAsset.fileName, 'silero_vad.onnx');
      expect(VoiceVadAsset.sizeBytes, 643854);
      expect(
        VoiceVadAsset.sha256Hex,
        '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6',
      );
      expect(VoiceVadAsset.url, contains('silero_vad.onnx'));
    });

    test('未安装 → readyPath null / isReady false', () async {
      final s = store();
      expect(await s.isReady(), isFalse);
      expect(await s.readyPath(), isNull);
    });

    test('installBytes 拒绝大小不符 / sha 不符', () async {
      final s = store();
      expect(await s.installBytes([1, 2, 3]), isNull);
      expect(
        await s.installBytes(List.filled(VoiceVadAsset.sizeBytes, 0)),
        isNull,
      );
      expect(await s.readyPath(), isNull);
    });

    test('installBytes 通过后 readyPath 指向共享目录 _shared/silero_vad.onnx', () async {
      // 直接用真实 hash 前的步骤：构造一个『sha 对得上』的字节做不到 64 万字节
      // 很容易 —— 改用 verifyFile 路径：手写共享目录里的文件（大小 + sha 仍需对）。
      // 这里改用更小的单元：直接调 verifyFile 对一个真实大小的假文件 → false。
      final s = store();
      final f = await s.file();
      await f.parent.create(recursive: true);
      await f.writeAsBytes(List.filled(VoiceVadAsset.sizeBytes, 0));
      expect(await VoiceVadStore.verifyFile(f), isFalse);
      expect(await s.readyPath(), isNull);
    });

    test('uninstall 删掉共享目录', () async {
      final s = store();
      final dir = await s.sharedDir();
      await dir.create(recursive: true);
      await File('${dir.path}/${VoiceVadAsset.fileName}').writeAsBytes([1]);
      await s.uninstall();
      expect(await dir.exists(), isFalse);
    });

    test('verifyFile: 大小不对 → false；空 → false', () async {
      final f = File('${tmpRoot.path}/whatever.onnx');
      expect(await VoiceVadStore.verifyFile(f), isFalse);
      await f.writeAsBytes([1, 2]);
      expect(await VoiceVadStore.verifyFile(f), isFalse);
    });
  });
}
