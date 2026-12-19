// ============================================================
// C1 可选语音模型下载器：Range 续传 / SHA-256 校验 / 安全解包安装
// ============================================================

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/voice_model_downloader.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';

/// 把若干文件打成 tar.bz2（与 GitHub Release 的制品同格式）。
List<int> _tarBz2(Map<String, List<int>> files) {
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  final tar = TarEncoder().encode(archive);
  return BZip2Encoder().encode(tar);
}

void main() {
  late Directory tmpRoot;
  late HttpServer server;
  late List<int> payload; // tar.bz2 内容
  late int hits;

  setUp(() async {
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_vmdl_test_');
    payload = _tarBz2({
      'zipformer-zh-int8-2025-06-30/encoder.int8.onnx': List<int>.filled(64, 1),
      'zipformer-zh-int8-2025-06-30/decoder.onnx': List<int>.filled(32, 2),
      'zipformer-zh-int8-2025-06-30/joiner.int8.onnx': List<int>.filled(16, 3),
      'zipformer-zh-int8-2025-06-30/tokens.txt': utf8.encode('a b\nc d\n'),
      'zipformer-zh-int8-2025-06-30/README.md': utf8.encode('license'),
      'zipformer-zh-int8-2025-06-30/test_wavs/1.wav': [0, 0],
      '../../evil.txt': [9, 9],
    });
    hits = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      hits++;
      final range = req.headers.value('range');
      if (range != null && range.startsWith('bytes=')) {
        final start = int.parse(range.substring(6).split('-').first);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          'content-range',
          'bytes $start-${payload.length - 1}/${payload.length}',
        );
        req.response.add(payload.sublist(start));
      } else {
        req.response.add(payload);
      }
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  VoiceModelDescriptor descriptor() => VoiceModelDescriptor(
        modelId: 'zipformer-zh-int8-2025-06-30',
        revision: '2025-06-30',
        label: '标准中文',
        languages: const ['zh'],
        streaming: true,
        sizeBytes: payload.length,
        sha256: sha256.convert(payload).toString(),
        recognizerFamily: 'zipformer-transducer',
        sources: [
          VoiceModelSource(
            id: 'github',
            url: 'http://${server.address.address}:${server.port}/m.tar.bz2',
            label: 'test',
          ),
        ],
      );

  VoiceModelDownloader downloader() => VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );

  test('完整下载 → sha256 通过 → 解包只留白名单 → manifest → verify true', () async {
    final d = descriptor();
    final dl = downloader();
    final ok = await dl.download(d);
    expect(ok, isTrue);
    final dir = await dl.installArchive(d);
    expect(dir, isNotNull);
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
    expect(await s.verify(d), isTrue);

    // 白名单：test_wavs 不进；路径穿越条目被拒。
    final names =
        Directory(dir!).listSync().map((e) => e.uri.pathSegments.last).toSet();
    expect(names, containsAll(<String>['encoder.int8.onnx', 'tokens.txt']));
    expect(names, isNot(contains('1.wav')));
    expect(names, contains('manifest.json'));
    expect(File('${tmpRoot.path}/evil.txt').existsSync(), isFalse);
  });

  test('续传：已有 .part 残片 → 只取剩余 Range → 通过校验', () async {
    final d = descriptor();
    final dl = downloader();
    final part = File('${tmpRoot.path}/voice_model_${d.modelId}.part');
    await part.writeAsBytes(payload.sublist(0, 10));

    final ok = await dl.download(d);
    expect(ok, isTrue);
    expect(hits, 1);
    expect(await part.length(), payload.length);
  });

  test('整包 sha256 不符 → 返回 false 且删除残片', () async {
    final d = VoiceModelDescriptor(
      modelId: 'zipformer-zh-int8-2025-06-30',
      revision: '2025-06-30',
      label: '标准中文',
      languages: const ['zh'],
      streaming: true,
      sizeBytes: payload.length,
      sha256: '0' * 64,
      recognizerFamily: 'zipformer-transducer',
      sources: [
        VoiceModelSource(
          id: 'github',
          url: 'http://${server.address.address}:${server.port}/m.tar.bz2',
          label: 'test',
        ),
      ],
    );
    final dl = downloader();
    expect(await dl.download(d), isFalse);
    expect(
      File('${tmpRoot.path}/voice_model_${d.modelId}.part').existsSync(),
      isFalse,
    );
  });

  test('非 tar.bz2 的坏文件 → installArchive 返回 null 且不留 manifest', () async {
    final d = descriptor();
    final part = File('${tmpRoot.path}/voice_model_${d.modelId}.part');
    await part.writeAsBytes(List<int>.filled(payload.length, 7));
    final dl = downloader();
    expect(await dl.installArchive(d), isNull);
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
    expect(await s.isInstalled(d), isFalse);
  });

  test('cancel 删除残片与 staging', () async {
    final d = descriptor();
    final dl = downloader();
    await File('${tmpRoot.path}/voice_model_${d.modelId}.part')
        .writeAsBytes([1, 2, 3]);
    await dl.cancel(d);
    expect(
      File('${tmpRoot.path}/voice_model_${d.modelId}.part').existsSync(),
      isFalse,
    );
  });

  test('本地导入：从用户选中的 tar.bz2 文件安装 → verify true', () async {
    final d = descriptor();
    final file = File('${tmpRoot.path}/picked.tar.bz2');
    await file.writeAsBytes(payload);
    final dl = downloader();
    final dir = await dl.importFromFile(d, file);
    expect(dir, isNotNull);
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
    expect(await s.verify(d), isTrue);
  });

  test('本地导入：不是 tar.bz2 的文件 → null', () async {
    final d = descriptor();
    final file = File('${tmpRoot.path}/bad.tar.bz2');
    await file.writeAsBytes(utf8.encode('not an archive'));
    expect(await downloader().importFromFile(d, file), isNull);
  });

  test('标准中文目录填了真实制品信息（size / sha256 / 来源）', () {
    const d = VoiceModelCatalog.standardZh;
    expect(d.sizeBytes, 132634597);
    expect(d.sha256, hasLength(64));
    expect(d.sources, isNotEmpty);
    expect(d.sources.first.url, startsWith('https://'));
  });

  test('downloadVad：返回的字节 size/sha 对不上 → false（不入库）', () async {
    final dl = downloader();
    final ok = await dl.downloadVad(
      vadStore: VoiceVadStore(supportDirectory: () async => tmpRoot),
      urlOverride: 'http://${server.address.address}:${server.port}/vad.onnx',
    );
    // server 回的是 tar.bz2 的 payload → 不是 643854 字节 → 校验不过。
    expect(ok, isFalse);
  });

  test('downloadVad：HTTP 404 → false', () async {
    final server404 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server404.listen((req) async {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    final dl = downloader();
    final ok = await dl.downloadVad(
      vadStore: VoiceVadStore(supportDirectory: () async => tmpRoot),
      urlOverride:
          'http://${server404.address.address}:${server404.port}/vad.onnx',
    );
    await server404.close(force: true);
    expect(ok, isFalse);
  });
}
