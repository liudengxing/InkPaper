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

  // 方案 §7.2「模型资源：空间不足」：安装时写 staging 失败（模拟磁盘写不进），
  // 应返回 null（不抛）、清掉 staging 残渣、旧模型保持不动。
  test('空间不足：写 staging 失败 → 返回 null、不残留 staging、旧模型不动', () async {
    final d = descriptor();
    final dl = downloader();
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);

    // 先正常装好一版。
    final good = File('${tmpRoot.path}/good.tar.bz2');
    await good.writeAsBytes(payload);
    expect(await dl.importFromFile(d, good), isNotNull);
    expect(await s.verify(d), isTrue);

    // 制造「写不进」：把 <dir>.staging 占成一个普通文件，staging.create() 会失败。
    final dir = await s.modelDir(d.modelId, d.revision);
    final stagingPath = '${dir.path}.staging';
    await File(stagingPath).writeAsBytes([0]);

    final dirAfter = await dl.importFromFile(d, good);
    expect(dirAfter, isNull, reason: '写 staging 失败应返回 null 而不是抛异常');
    // 旧模型必须还在、还能用。
    expect(await s.isInstalled(d), isTrue, reason: '旧模型不应被破坏');
    expect(await s.verify(d), isTrue, reason: '旧模型校验仍应通过');
    // 不该残留 staging 目录（占位文件本身不算 staging 目录，允许存在）。
    expect(
      Directory(stagingPath).existsSync(),
      isFalse,
      reason: '不应残留 staging 目录',
    );
  });

  test('本地导入：不是 tar.bz2 的文件 → null', () async {
    final d = descriptor();
    final file = File('${tmpRoot.path}/bad.tar.bz2');
    await file.writeAsBytes(utf8.encode('not an archive'));
    expect(await downloader().importFromFile(d, file), isNull);
  });

  test('本地导入：文件读不出来（用目录冒充文件）→ null 不抛', () async {
    final d = descriptor();
    // 用目录冒充「文件」：exists 为 true，但 readAsBytes 会抛。
    final dir = Directory('${tmpRoot.path}/not_a_file.tar.bz2');
    await dir.create(recursive: true);
    expect(await downloader().importFromFile(d, File(dir.path)), isNull);
  });

  // 方案 §7.2「模型资源：更新回滚」：已装好一个模型后，再拿一个坏包去覆盖安装，
  // 坏包应在触碰旧模型目录之前就返回 null，旧模型保持完好可用（不被删、不被破坏）。
  test('更新回滚：已装好模型后再装坏包 → 返回 null，旧模型仍 verify 通过', () async {
    final d = descriptor();
    final dl = downloader();
    // 先正常装好一版。
    final file = File('${tmpRoot.path}/good.tar.bz2');
    await file.writeAsBytes(payload);
    expect(await dl.importFromFile(d, file), isNotNull);
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
    expect(await s.verify(d), isTrue, reason: '旧模型应已装好');

    // 再拿坏包（不是 tar.bz2）去覆盖安装 → 应失败。
    final bad = File('${tmpRoot.path}/bad_overwrite.tar.bz2');
    await bad.writeAsBytes(utf8.encode('garbage not an archive'));
    expect(await dl.importFromFile(d, bad), isNull, reason: '坏包安装应失败');

    // 旧模型必须还在、还能用（没被坏包删掉或破坏）。
    expect(await s.isInstalled(d), isTrue, reason: '旧模型不应被坏包覆盖删掉');
    expect(await s.verify(d), isTrue, reason: '旧模型校验仍应通过');
    // 不应残留半成品 staging 目录。
    final dir = await s.modelDir(d.modelId, d.revision);
    expect(
      Directory('${dir.path}.staging').existsSync(),
      isFalse,
      reason: '失败安装不应残留 staging',
    );
  });

  // 方案 §7.2「模型资源：缺文件」：安装后若磁盘上的模型文件被删掉一个，
  // verify 必须失败（不能把缺文件当成可用）。
  test('缺文件：装好后删掉一个权重文件 → verify false', () async {
    final d = descriptor();
    final dl = downloader();
    final file = File('${tmpRoot.path}/good.tar.bz2');
    await file.writeAsBytes(payload);
    final dir = await dl.importFromFile(d, file);
    expect(dir, isNotNull);
    final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
    expect(await s.verify(d), isTrue);

    // 删掉一个被 manifest 记录的文件。
    final weight = File('$dir/encoder.int8.onnx');
    expect(weight.existsSync(), isTrue);
    await weight.delete();

    expect(await s.verify(d), isFalse, reason: '缺文件时 verify 必须失败');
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

  // 多源回退：第一个源（国内镜像）404，自动换第二个源（GitHub 备选）下载成功。
  test('多源回退：首选源 404 → 自动切备选源下载成功', () async {
    final bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    bad.listen((req) async {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    final d = VoiceModelDescriptor(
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
          id: 'modelscope',
          url: 'http://${bad.address.address}:${bad.port}/m.tar.bz2',
          label: '镜像(坏)',
        ),
        VoiceModelSource(
          id: 'github',
          url: 'http://${server.address.address}:${server.port}/m.tar.bz2',
          label: 'GitHub(好)',
        ),
      ],
    );
    final dl = downloader();
    final ok = await dl.download(d);
    await bad.close(force: true);
    expect(ok, isTrue, reason: '首选源失败应自动回退到备选源');
    expect(
      await File('${tmpRoot.path}/voice_model_${d.modelId}.part').length(),
      payload.length,
    );
  });

  // 多源回退：首选源返回坏包（sha 不符），也应换备选源。
  test('多源回退：首选源坏包(sha 不符) → 切备选源下载成功', () async {
    final bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    bad.listen((req) async {
      req.response.add(List<int>.filled(payload.length, 9)); // 内容错
      await req.response.close();
    });
    final d = VoiceModelDescriptor(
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
          id: 'modelscope',
          url: 'http://${bad.address.address}:${bad.port}/m.tar.bz2',
          label: '镜像(坏包)',
        ),
        VoiceModelSource(
          id: 'github',
          url: 'http://${server.address.address}:${server.port}/m.tar.bz2',
          label: 'GitHub(好)',
        ),
      ],
    );
    final dl = downloader();
    final ok = await dl.download(d);
    await bad.close(force: true);
    expect(ok, isTrue, reason: '首选源坏包应自动回退到备选源');
  });

  // 所有源都失败 → 抛 HttpException。
  test('多源全部失败 → 抛 HttpException', () async {
    final bad = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    bad.listen((req) async {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });
    final d = VoiceModelDescriptor(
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
          id: 'modelscope',
          url: 'http://${bad.address.address}:${bad.port}/m.tar.bz2',
          label: '镜像(坏)',
        ),
        VoiceModelSource(
          id: 'github',
          url: 'http://${bad.address.address}:${bad.port}/m2.tar.bz2',
          label: 'GitHub(坏)',
        ),
      ],
    );
    final dl = downloader();
    await expectLater(dl.download(d), throwsA(isA<HttpException>()));
    await bad.close(force: true);
  });

  // 目录里所有可选模型都应把 ModelScope 放首选；标准中文/多语言还应有 GitHub 备选。
  test('可选模型的源顺序：ModelScope 首选、标准中文/多语言有 GitHub 备选', () {
    for (final d in VoiceModelCatalog.optional) {
      expect(d.sources, isNotEmpty, reason: '${d.modelId} 应有下载源');
      expect(
        d.sources.first.id,
        'modelscope',
        reason: '${d.modelId} 首选应为 ModelScope',
      );
      expect(d.sources.first.url, contains('modelscope.cn'));
    }
    // 标准中文 / 多语言：应有 GitHub 备选。
    for (final d in [
      VoiceModelCatalog.standardZh,
      VoiceModelCatalog.multiLang,
    ]) {
      expect(
        d.sources.any((s) => s.id == 'github'),
        isTrue,
        reason: '${d.modelId} 应有 GitHub 备选',
      );
    }
  });
}
