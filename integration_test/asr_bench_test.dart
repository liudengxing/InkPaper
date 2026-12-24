// ============================================================
// §7.1 模型对测（在模拟器/真机上跑真实 sherpa-onnx 引擎）。
//
// 语料来源（按优先级）：
//   1) --dart-define=ASR_CORPUS_DIR=<设备路径>（推荐：用 adb push 到
//      app 外部私有目录 /sdcard/Android/data/<pkg>/files/asr_corpus/，
//      app 自己可读，且不污染 APK）。
//   2) 未指定时回落到打包 asset assets/asr_bench/（仅本地快速验证用）。
//
// 用法：
//   adb push tool/asr_bench/corpus/. /sdcard/Android/data/com.didichou.inkpaper/files/asr_corpus/
//   flutter test integration_test/asr_bench_test.dart -d emulator-5554 \
//     --dart-define=ASR_CORPUS_DIR=/sdcard/Android/data/com.didichou.inkpaper/files/asr_corpus
//
// 结果：每条识别文本 print 到日志；同时尝试写 /sdcard/Download/asr_bench_result.json。
// CER/WER 在宿主机算（见 tool/asr_bench/score.py）。
// ============================================================

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:path/path.dart' as p;

const _assetDir = 'assets/asr_bench';
const _corpusDir = String.fromEnvironment('ASR_CORPUS_DIR');
const _resultPath = String.fromEnvironment(
  'ASR_RESULT_PATH',
  defaultValue: '/sdcard/Download/asr_bench_result.json',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '真实引擎逐条转写语料，输出识别结果 JSON',
    () async {
      // 1) 取已下载安装的默认轻量模型（模型权重不再随包内置，需先在应用内下载一次）。
      final store = VoiceModelStore();
      const descriptor = VoiceModelCatalog.lightweight;
      final installedDir = await store.installedPath(descriptor);
      expect(
        installedDir,
        isNotNull,
        reason: '未找到已下载的轻量模型：请先在应用「设置 → 语音输入 → 语音模型」'
            '里下载「轻量模型」再跑本对测',
      );
      expect(await store.verify(descriptor), isTrue, reason: '已安装模型校验失败');

      // 2) 按模型目录加载真实 sherpa-onnx 流式引擎。
      const modelFiles = [
        'decoder-chunk-32-left-128.onnx',
        'encoder-chunk-32-left-128.fp16.onnx',
        'joiner-chunk-32-left-128.fp16.onnx',
        'tokens.txt',
      ];
      final engine = SherpaOnlineSpeechEngine.loadWithFiles(
        modelDir: installedDir!,
        files: modelFiles,
      );
      final transcriber = RecordingTranscriber(engine: engine);

      // 3) 读 manifest：优先设备路径，否则回落 asset。
      final useDevice = _corpusDir.isNotEmpty;
      final List<Map> manifest;
      if (useDevice) {
        final mf = File('$_corpusDir/manifest.json');
        expect(
          mf.existsSync(),
          isTrue,
          reason: '设备上找不到 $_corpusDir/manifest.json，请先 adb push',
        );
        manifest = (jsonDecode(mf.readAsStringSync()) as List).cast<Map>();
      } else {
        final s = await rootBundle.loadString('$_assetDir/manifest.json');
        manifest = (jsonDecode(s) as List).cast<Map>();
      }
      // ignore: avoid_print
      print(
        'ASR-BENCH: 共 ${manifest.length} 条语料'
        '（来源=${useDevice ? _corpusDir : "asset"}）',
      );

      final tmpDir = Directory.systemTemp.createTempSync('asr_bench_');
      final results = <Map<String, dynamic>>[];

      for (final item in manifest) {
        final name = item['file'] as String;
        String wavPath;
        if (useDevice) {
          wavPath = p.join(_corpusDir, name);
        } else {
          final data = await rootBundle.load('$_assetDir/$name');
          final f = File(p.join(tmpDir.path, name));
          f.writeAsBytesSync(data.buffer.asUint8List());
          wavPath = f.path;
        }

        final sw = Stopwatch()..start();
        String? text;
        Object? err;
        try {
          text = await transcriber.transcribeFile(wavPath);
        } on Object catch (e) {
          err = e.toString();
        }
        sw.stop();
        final audioMs = (item['durationMs'] as num?)?.toInt() ?? 0;
        results.add({
          'file': name,
          'reference': item['reference'],
          'lang': item['lang'],
          'category': item['category'],
          'hypothesis': text ?? '',
          'error': err,
          'decodeMs': sw.elapsedMilliseconds,
          'audioMs': audioMs,
          'rtf': audioMs > 0 ? sw.elapsedMilliseconds / audioMs : null,
        });
        // ignore: avoid_print
        print(
          'ASR-BENCH: $name -> ${text ?? '<null>'} '
          '(${sw.elapsedMilliseconds}ms / ${audioMs}ms)',
        );
      }

      // 4) 写结果 JSON（失败则只靠 print 日志）。
      try {
        File(_resultPath).writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(results),
        );
        // ignore: avoid_print
        print('ASR-BENCH: 结果已写 $_resultPath');
      } on Object catch (e) {
        // ignore: avoid_print
        print('ASR-BENCH: 写结果文件失败（用日志即可）: $e');
      }

      engine.dispose();
      expect(results, isNotEmpty);
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
