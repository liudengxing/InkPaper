// ============================================================
// 方案 §7.2「隐私：本地模式不发送音频」回归保护。
//
// 本地语音识别链路（录音 → 本地引擎 → 写文件 → 草稿）必须全程离线：
// 任何一环偷偷引入 HTTP / WebSocket / 原始 Socket 上传，都会把音频送出去。
// 这里对本地链路源码做静态扫描，锁死「无网络出口」这一隐私承诺。
//
// 允许的例外：voice_model_downloader.dart 负责「下载模型」（非音频），
// 不在本测试的音频链路清单内。
// ============================================================

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // 本地音频处理链路：录音、识别、写盘、草稿、性能采集、模型/权重本地读取。
  const audioPipelineFiles = <String>[
    'lib/services/local_voice_input_service.dart',
    'lib/services/sense_voice_recognizer.dart',
    'lib/services/voice_input_controller.dart',
    'lib/services/local_speech_recognizer.dart',
    'lib/services/recording_transcriber.dart',
    'lib/services/voice_perf_metrics.dart',
    'lib/services/voice_vad_store.dart',
    'lib/services/voice_model_store.dart',
    'lib/services/voice_model_asset_service.dart',
    'lib/services/recording_service.dart',
    'lib/services/recording_writer.dart',
  ];

  // 网络出口特征：任何一条出现在音频链路代码里都视为「可能上传音频」。
  final networkPatterns = <String>[
    'package:http/',
    'package:dio/',
    'package:web_socket',
    r'\bHttpClient\b',
    r'\bSocket\b',
    r'\bWebSocket\b',
    'MultipartRequest',
    r'\.post\(',
    r'\.put\(',
  ];

  test('本地音频链路源码不含任何网络出口（音频不外发）', () {
    final offenders = <String>[];
    for (final path in audioPipelineFiles) {
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '音频链路文件应存在: $path');
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        // 注释里可以说明性提到这些名字，代码里不行。
        if (line.startsWith('//')) {
          continue;
        }
        for (final pattern in networkPatterns) {
          if (RegExp(pattern).hasMatch(line)) {
            offenders.add('$path:${i + 1}  $pattern  $line');
          }
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '本地语音链路出现了网络出口，可能把音频发出去：\n${offenders.join('\n')}',
    );
  });
}
