// ============================================================
// C1 可选语音模型下载器：Range 续传 / SHA-256 校验 / 安全解包安装
// ============================================================

import 'dart:async';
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

VoiceModelDescriptor _withArchive(VoiceModelDescriptor d, List<int> bytes) =>
    VoiceModelDescriptor.fromJson({
      ...d.toJson(),
      'sizeBytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    });

/// 慢安装 VAD 的假存储：进入安装阶段后卡住，用来验证安装阶段取消。
class _SlowVadStore extends VoiceVadStore {
  _SlowVadStore(Directory dir) : super(supportDirectory: () async => dir);

  final Completer<void> installStarted = Completer<void>();
  final Completer<void> installGate = Completer<void>();
  int installCalls = 0;
  bool installed = false;

  @override
  Future<bool> isReady() async => false;

  @override
  Future<String?> installBytes(List<int> bytes) async {
    installCalls++;
    if (!installStarted.isCompleted) {
      installStarted.complete();
    }
    await installGate.future;
    installed = true;
    return '/fake/vad.onnx';
  }
}

void main() {
  // 本文件用真实 loopback HttpServer；flutter_test 的默认 HttpOverrides 会把
  // 请求拦成 HTTP 400，这里恢复真实 HttpClient（仅本测试文件作用域）。
  final savedHttpOverrides = HttpOverrides.current;
  setUpAll(() {
    HttpOverrides.global = null;
  });
  tearDownAll(() {
    HttpOverrides.global = savedHttpOverrides;
  });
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
    // 旧命名的残片自动迁移到按 ID+修订隔离的新路径。
    final migrated =
        File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
    expect(await migrated.length(), payload.length);
    expect(part.existsSync(), isFalse);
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

  test('本地导入：归档结构正确且长度匹配，但 SHA 不匹配时拒绝发布', () async {
    final installed = descriptor();
    final store = VoiceModelStore(supportDirectory: () async => tmpRoot);
    final file = File('${tmpRoot.path}/picked-valid.tar.bz2');
    await file.writeAsBytes(payload);
    final dl = downloader();
    expect(await dl.importFromFile(installed, file), isNotNull);
    final dir = (await store.installedPath(installed))!;
    final manifest = File('$dir/manifest.json');
    final oldManifest = await manifest.readAsString();

    // 相同目录、同样的文件长度，但云端指定的是不同的制品摘要。
    final wrongDescriptor = VoiceModelDescriptor.fromJson({
      ...installed.toJson(),
      'sha256': sha256.convert([1, 2, 3]).toString(),
    });
    expect(wrongDescriptor.sha256, isNot(installed.sha256));
    expect(await file.length(), wrongDescriptor.sizeBytes);
    var verified = false;
    final checked = VoiceModelDownloader(
      store: store,
      tempDirectory: () async => tmpRoot,
      candidateVerifier: (_, __) async {
        verified = true;
        return null;
      },
    );
    final result =
        await checked.importFromFileWithResult(wrongDescriptor, file);
    expect(result.status, VoiceModelInstallStatus.validationFailed);
    expect(verified, isFalse, reason: '制品摘要不匹配时不得进入候选模型验证');
    expect(await store.verify(installed), isTrue);
    expect(await manifest.readAsString(), oldManifest);
    expect((await store.installedModels()).single.sha256, installed.sha256);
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
      await File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part')
          .length(),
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

  group('修复 06：安装前验证与旧版本保留', () {
    VoiceModelDescriptor d() => descriptor();
    VoiceModelDownloader dlWith(VoiceModelCandidateVerifier? verifier) =>
        VoiceModelDownloader(
          store: VoiceModelStore(supportDirectory: () async => tmpRoot),
          tempDirectory: () async => tmpRoot,
          candidateVerifier: verifier,
        );

    test('同修订缺权重包（缺 joiner）→ 拒绝安装', () async {
      final missing = _tarBz2({
        'dir/encoder.int8.onnx': [1],
        'dir/decoder.onnx': [2],
        'dir/tokens.txt': utf8.encode('a'),
      });
      final out = await dlWith(null)
          .installArchiveBytes(_withArchive(d(), missing), missing);
      expect(out, isNull);
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      expect(await s.isInstalled(d()), isFalse);
    });

    test('验证器（可抛错 loader）失败 → 保留旧版本，旧版本仍 verify 通过', () async {
      final first = dlWith(null);
      expect(await first.installArchiveBytes(d(), payload), isNotNull);
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final oldManifest =
          await File('${(await s.installedPath(d()))!}/manifest.json')
              .readAsString();
      final newPayload = _tarBz2({
        'dir/encoder.int8.onnx': List<int>.filled(64, 8),
        'dir/decoder.onnx': List<int>.filled(32, 8),
        'dir/joiner.int8.onnx': List<int>.filled(16, 8),
        'dir/tokens.txt': utf8.encode('new tokens'),
      });
      String? seenDir;
      final failing = dlWith((desc, dirPath) async {
        seenDir = dirPath;
        throw StateError('loader boom');
      });
      expect(
        await failing.installArchiveBytes(
          _withArchive(d(), newPayload),
          newPayload,
        ),
        isNull,
      );
      expect(seenDir, isNotNull);
      expect(await s.verify(d()), isTrue, reason: '旧版本校验仍应通过');
      expect(
        await File('${(await s.installedPath(d()))!}/manifest.json')
            .readAsString(),
        oldManifest,
        reason: '旧版本内容不能被替换',
      );
    });

    test('验证器校验 staging 后可正常发布并记录安装索引', () async {
      String? checkedDir;
      final dl = dlWith((desc, dirPath) async {
        checkedDir = dirPath;
        expect(Directory(dirPath).path, endsWith('.staging'));
        return null;
      });
      expect(await dl.installArchiveBytes(d(), payload), isNotNull);
      expect(checkedDir, isNotNull);
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      expect(await s.verify(d()), isTrue);
      final installed = await s.installedModels();
      expect(installed.any((m) => m.key == d().key), isTrue);
    });
  });

  group('修复 09：206 续传范围与响应大小限制', () {
    VoiceModelDescriptor descFor(String url, String id) => VoiceModelDescriptor(
          modelId: id,
          revision: 'r1',
          label: '测试',
          languages: const ['zh'],
          streaming: true,
          sizeBytes: payload.length,
          sha256: sha256.convert(payload).toString(),
          recognizerFamily: 'zipformer-transducer',
          sources: [VoiceModelSource(id: 'test', url: url, label: 'test')],
        );

    test('错误 206 范围 → 丢弃并重发完整请求后成功', () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range != null) {
          rangeHits++;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            'content-range',
            'bytes 999-${999 + payload.length}/${payload.length}',
          );
          // 故意给一段不属于该范围的内容。
          req.response.add(List<int>.filled(payload.length, 7));
        } else {
          fullHits++;
          req.response.add(payload);
        }
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'wrong-206',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isTrue);
      expect(rangeHits, 1);
      expect(fullHits, 1);
      expect(await part.readAsBytes(), payload);
    });

    test('已有残片但服务端返回 200 → 整包覆盖成功', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        // 忽略 Range，直接回整包 200。
        req.response.add(payload);
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'overwrite-200',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(List<int>.filled(10, 9));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isTrue);
      expect(await part.readAsBytes(), payload);
    });

    test('响应字节超过模型大小 → 立即中止（抛错且不无限写入）', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        req.response.add(payload);
        req.response.add(List<int>.filled(1024 * 64, 1));
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'oversize',
      );
      final dl = downloader();
      await expectLater(dl.download(d), throwsA(isA<HttpException>()));
      await srv.close(force: true);
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      if (part.existsSync()) {
        expect(await part.length(), lessThanOrEqualTo(payload.length));
      }
    });
  });

  group('修复 08：任务隔离取消与主动断开', () {
    test('并发下载取消 A，B 正常完成（同 ID 不同修订也互不覆盖）', () async {
      final aHeaders = Completer<void>();
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        if (req.uri.path == '/a') {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.bufferOutput = false;
          await req.response.flush();
          if (!aHeaders.isCompleted) {
            aHeaders.complete();
          }
          // 只发响应头，后续挂住（模拟慢源）。
          await Completer<void>().future;
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          req.response.add(payload);
          await req.response.close();
        }
      });
      final base = 'http://${srv.address.address}:${srv.port}';
      final sha = sha256.convert(payload).toString();
      VoiceModelDescriptor make(String id, String rev, String path) =>
          VoiceModelDescriptor(
            modelId: id,
            revision: rev,
            label: id,
            languages: const ['zh'],
            streaming: true,
            sizeBytes: payload.length,
            sha256: sha,
            recognizerFamily: 'zipformer-transducer',
            sources: [
              VoiceModelSource(id: 't', url: '$base$path', label: 't'),
            ],
          );
      // 同 ID、不同修订，验证 part 文件也按 ID+修订隔离。
      final dA = make('same-model', 'rA', '/a');
      final dB = make('same-model', 'rB', '/b');
      final dl = downloader();
      final taskA = dl.startDownload(dA);
      await aHeaders.future.timeout(const Duration(seconds: 3));
      final taskB = dl.startDownload(dB);
      taskA.cancel();
      final stopwatch = Stopwatch()..start();
      expect(await taskA.done, isFalse);
      stopwatch.stop();
      expect(
        stopwatch.elapsedMilliseconds,
        lessThan(1500),
        reason: '取消应立刻断开请求',
      );
      expect(await taskB.done, isTrue);
      final partA =
          File('${tmpRoot.path}/voice_model_${dA.modelId}_${dA.revision}.part');
      final partB =
          File('${tmpRoot.path}/voice_model_${dB.modelId}_${dB.revision}.part');
      await dl.cancel(dA);
      expect(partA.existsSync(), isFalse);
      expect(await partB.readAsBytes(), payload);
      await srv.close(force: true);
    });

    test('只发响应头时取消也能立即退出（不等空闲超时）', () async {
      final gotHeaders = Completer<void>();
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.bufferOutput = false;
        await req.response.flush();
        if (!gotHeaders.isCompleted) {
          gotHeaders.complete();
        }
        await Completer<void>().future;
      });
      final d = VoiceModelDescriptor(
        modelId: 'header-only',
        revision: 'r1',
        label: 'h',
        languages: const ['zh'],
        streaming: true,
        sizeBytes: payload.length,
        sha256: sha256.convert(payload).toString(),
        recognizerFamily: 'zipformer-transducer',
        sources: [
          VoiceModelSource(
            id: 't',
            url: 'http://${srv.address.address}:${srv.port}/h',
            label: 't',
          ),
        ],
      );
      final dl = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      final task = dl.startDownload(d);
      await gotHeaders.future.timeout(const Duration(seconds: 3));
      final sw = Stopwatch()..start();
      task.cancel();
      expect(await task.done, isFalse);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1500));
      await srv.close(force: true);
    });

    test('空闲超时生效（超过 idleTimeout 失败而不是永久挂起）', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = payload.length;
        req.response.bufferOutput = false;
        await req.response.flush();
        await Completer<void>().future;
      });
      final d = VoiceModelDescriptor(
        modelId: 'idle-timeout',
        revision: 'r1',
        label: 't',
        languages: const ['zh'],
        streaming: true,
        sizeBytes: payload.length,
        sha256: sha256.convert(payload).toString(),
        recognizerFamily: 'zipformer-transducer',
        sources: [
          VoiceModelSource(
            id: 't',
            url: 'http://${srv.address.address}:${srv.port}/t',
            label: 't',
          ),
        ],
      );
      final dl = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
        idleTimeout: const Duration(milliseconds: 150),
      );
      await expectLater(
        dl.download(d).timeout(const Duration(seconds: 3)),
        throwsA(anything),
      );
      await srv.close(force: true);
    });
  });

  group('修复 10：Content-Range 实际响应长度校验', () {
    VoiceModelDescriptor descFor(String url, String id) => VoiceModelDescriptor(
          modelId: id,
          revision: 'r1',
          label: '测试',
          languages: const ['zh'],
          streaming: true,
          sizeBytes: payload.length,
          sha256: sha256.convert(payload).toString(),
          recognizerFamily: 'zipformer-transducer',
          sources: [VoiceModelSource(id: 'test', url: url, label: 'test')],
        );

    test('206 响应体长度与 Content-Range 声明不符（多给字节）→ 拒绝该响应并回退完整请求', () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range != null) {
          rangeHits++;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            'content-range',
            'bytes 10-20/${payload.length}',
          );
          // 声明只返回 11 字节，实际把剩余整段都发回来（超过声明范围）。
          req.response.add(payload.sublist(10));
        } else {
          fullHits++;
          req.response.add(payload);
        }
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'bad-range-length-long',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isTrue);
      expect(rangeHits, 1);
      expect(fullHits, 1, reason: '长度不匹配的 206 应丢弃并回退完整下载');
      expect(await part.readAsBytes(), payload);
    });

    test('206 响应体短于 Content-Range 声明 → 拒绝并回退完整请求', () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range != null) {
          rangeHits++;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            'content-range',
            'bytes 10-${payload.length - 1}/${payload.length}',
          );
          req.response.add(payload.sublist(10, 15)); // 只给 5 字节
        } else {
          fullHits++;
          req.response.add(payload);
        }
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'bad-range-length-short',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isTrue);
      expect(rangeHits, 1);
      expect(fullHits, 1, reason: '短于声明长度的 206 不能直接写进残片');
      expect(await part.readAsBytes(), payload);
    });
  });

  group('修复 06：VAD 下载与安装阶段完整取消', () {
    test('VAD 只收到响应头时取消也能立即退出（不等空闲超时）', () async {
      final gotHeaders = Completer<void>();
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = VoiceVadAsset.sizeBytes;
        req.response.bufferOutput = false;
        await req.response.flush();
        if (!gotHeaders.isCompleted) {
          gotHeaders.complete();
        }
        await Completer<void>().future;
      });
      var cancelled = false;
      final dl = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      final future = dl.downloadVad(
        vadStore: VoiceVadStore(supportDirectory: () async => tmpRoot),
        shouldCancel: () async => cancelled,
        urlOverride:
            'http://${srv.address.address}:${srv.port}/silero_vad.onnx',
      );
      await gotHeaders.future.timeout(const Duration(seconds: 3));
      cancelled = true;
      final sw = Stopwatch()..start();
      expect(
        await future.timeout(const Duration(seconds: 2)),
        isFalse,
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(1500));
      await srv.close(force: true);
    });

    test('VAD 进入安装阶段后取消应立即返回 false 且不发布', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.contentLength = VoiceVadAsset.sizeBytes;
        req.response.add(List<int>.filled(VoiceVadAsset.sizeBytes, 0));
        await req.response.close();
      });
      final vadStore = _SlowVadStore(tmpRoot);
      var cancelled = false;
      final dl = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      final future = dl.downloadVad(
        vadStore: vadStore,
        shouldCancel: () async => cancelled,
        urlOverride:
            'http://${srv.address.address}:${srv.port}/silero_vad.onnx',
      );
      await vadStore.installStarted.future.timeout(const Duration(seconds: 3));
      cancelled = true;
      final sw = Stopwatch()..start();
      try {
        expect(await future.timeout(const Duration(seconds: 2)), isFalse);
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(1500));
      } finally {
        if (!vadStore.installGate.isCompleted) {
          vadStore.installGate.complete();
        }
        await srv.close(force: true);
      }
    });

    test('下载任务在候选验证阶段被取消 → 不得发布新模型，保留旧版本', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final d = descriptor();
      // 先装好旧版本。
      final good = File('${tmpRoot.path}/good.tar.bz2');
      await good.writeAsBytes(payload);
      expect(
        await VoiceModelDownloader(store: s, tempDirectory: () async => tmpRoot)
            .importFromFile(d, good),
        isNotNull,
      );
      final oldManifest =
          await File('${(await s.installedPath(d))!}/manifest.json')
              .readAsString();

      late VoiceModelDownloadTask task;
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
        candidateVerifier: (desc, dirPath) async {
          task.cancel();
          return null;
        },
      );
      task = dl.startDownload(d);
      expect(await task.done, isTrue);
      expect(await dl.installArchive(d), isNull);
      expect(await s.verify(d), isTrue);
      expect(
        await File('${(await s.installedPath(d))!}/manifest.json')
            .readAsString(),
        oldManifest,
        reason: '取消后不能替换旧版本',
      );
    });
  });

  test('首次下载断流后从已接收的 100 字节处续传', () async {
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    var received = 0;
    String? retryRange;
    srv.listen((req) async {
      if (++requests == 1) {
        final sock = await req.response.detachSocket(writeHeaders: false);
        sock.write(
          'HTTP/1.1 200 OK\r\nContent-Length: ${payload.length}\r\nConnection: close\r\n\r\n',
        );
        sock.add(payload.sublist(0, 100));
        await sock.flush();
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await sock.close();
        return;
      }
      retryRange = req.headers.value('range');
      if (retryRange == 'bytes=100-') {
        req.response.statusCode = 206;
        req.response.headers.set(
          'content-range',
          'bytes 100-${payload.length - 1}/${payload.length}',
        );
        req.response.add(payload.sublist(100));
        await req.response.close();
        return;
      }
      req.response.add(payload);
      await req.response.close();
    });
    try {
      final d = VoiceModelDescriptor.fromJson({
        ...descriptor().toJson(),
        'sources': [
          {
            'id': 'test',
            'url': 'http://127.0.0.1:${srv.port}/model',
            'label': 'test',
          },
        ],
      });
      final dl = downloader();
      await expectLater(
        dl.download(
          d,
          onProgress: (n, total) {
            received = n;
          },
        ),
        throwsA(isA<HttpException>()),
      );
      expect(received, 100);
      expect(await dl.download(d), true);
      expect(
        retryRange,
        'bytes=100-',
        reason:
            'retry should reuse the first 100 bytes after a transport failure',
      );
    } finally {
      await srv.close(force: true);
    }
  });

  test('错误 206 后回退整包摘要不符，保留已有前缀', () async {
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    srv.listen((req) async {
      if (req.headers.value('range') != null) {
        req.response.statusCode = 206;
        req.response.headers
            .set('content-range', 'bytes 1-3/${payload.length}');
        req.response.add(payload.sublist(1, 4));
      } else {
        req.response.add(List<int>.filled(payload.length, 0));
      }
      await req.response.close();
    });
    try {
      final d = VoiceModelDescriptor.fromJson({
        ...descriptor().toJson(),
        'sources': [
          {
            'id': 'test',
            'url': 'http://127.0.0.1:${srv.port}/model',
            'label': 'test',
          },
        ],
      });
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      expect(await downloader().download(d), false);
      expect(
        await part.exists(),
        isTrue,
        reason: 'valid prefix should survive response rejected before append',
      );
      expect(await part.readAsBytes(), payload.sublist(0, 10));
    } finally {
      await srv.close(force: true);
    }
  });

  test('多个下载器同时续传同一路径只发出一次请求', () async {
    final d = descriptor();
    final part =
        File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
    await part.writeAsBytes(payload.sublist(0, 10));
    expect(
      await Future.wait([downloader().download(d), downloader().download(d)]),
      [true, true],
    );
    expect(hits, 1);
    expect(await part.readAsBytes(), payload);
  });

  group('修复 12：分段 206 续传、异常断流与安装提交阶段取消', () {
    VoiceModelDescriptor descFor(String url, String id) => VoiceModelDescriptor(
          modelId: id,
          revision: 'r1',
          label: '测试',
          languages: const ['zh'],
          streaming: true,
          sizeBytes: payload.length,
          sha256: sha256.convert(payload).toString(),
          recognizerFamily: 'zipformer-transducer',
          sources: [VoiceModelSource(id: 'test', url: url, label: 'test')],
        );

    test('连续多个合法 206：按 Content-Range 逐段累计，达到完整大小后通过整包 SHA', () async {
      var rangeHits = 0;
      final starts = <int>[];
      const chunkSize = 7;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range == null || !range.startsWith('bytes=')) {
          req.response.statusCode = HttpStatus.badRequest;
          await req.response.close();
          return;
        }
        final start = int.parse(range.substring(6).split('-').first);
        if (start >= payload.length) {
          req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          await req.response.close();
          return;
        }
        final end = (start + chunkSize - 1).clamp(0, payload.length - 1);
        rangeHits++;
        starts.add(start);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          'content-range',
          'bytes $start-$end/${payload.length}',
        );
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'multi-206',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isTrue, reason: '单下载源多段 206 应累计完成并校验通过');
      expect(rangeHits, greaterThan(2));
      expect(starts.first, 10);
      for (var i = 1; i < starts.length; i++) {
        expect(
          starts[i],
          greaterThan(starts[i - 1]),
          reason: '每次续传必须从上一次结束位置继续',
        );
      }
      expect(await part.readAsBytes(), payload);
    });

    test('连续多个 206 但末块损坏：回退整包也失败时保留进入该源前的前缀', () async {
      var rangeHits = 0;
      var fullHits = 0;
      const chunkSize = 9;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range == null) {
          fullHits++;
          // 完整回退也返回长度正确但 SHA 不符的制品。
          req.response.add(List<int>.filled(payload.length, 0));
          await req.response.close();
          return;
        }
        final start = int.parse(range.substring(6).split('-').first);
        final end = (start + chunkSize - 1).clamp(0, payload.length - 1);
        rangeHits++;
        final chunk = List<int>.from(payload.sublist(start, end + 1));
        if (end == payload.length - 1) {
          chunk[chunk.length - 1] ^= 0xff; // 损坏最后一块
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(
          'content-range',
          'bytes $start-$end/${payload.length}',
        );
        req.response.add(chunk);
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'multi-206-bad-tail',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      final ok = await downloader().download(d);
      await srv.close(force: true);
      expect(ok, isFalse);
      final expectedChunks =
          ((payload.length - 10) + chunkSize - 1) ~/ chunkSize;
      expect(rangeHits, expectedChunks, reason: '不能在第一个 206 分片后就提前做整包 SHA');
      expect(fullHits, 1, reason: '整包 SHA 失败后应尝试无 Range 回退');
      expect(
        await part.readAsBytes(),
        payload.sublist(0, 10),
        reason: '无法定位坏分片时退回进入该源之前的原始前缀',
      );
    });

    test('分段 206 中途异常断流：回退完整请求仍失败时抛 HttpException，不误判成功', () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range != null) {
          rangeHits++;
          final start = int.parse(range.substring(6).split('-').first);
          if (rangeHits == 1) {
            final end = start + 7;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers
                .set('content-range', 'bytes $start-$end/${payload.length}');
            req.response.add(payload.sublist(start, end + 1));
          } else {
            // 第二段声明 10 字节却只发 3 字节就断流。
            final end = start + 9;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers
                .set('content-range', 'bytes $start-$end/${payload.length}');
            req.response.add(payload.sublist(start, start + 3));
          }
        } else {
          fullHits++;
          req.response.statusCode = HttpStatus.internalServerError;
        }
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'multi-206-aborted',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      await expectLater(
        downloader().download(d),
        throwsA(isA<HttpException>()),
      );
      await srv.close(force: true);
      expect(rangeHits, 2);
      expect(fullHits, 1, reason: '分片断流后应回退完整请求一次');
      expect(
        await part.readAsBytes(),
        payload.sublist(0, 18),
        reason: '只回滚第二个异常分片，保留已完整接收的第一段',
      );
    });

    test('206 响应带 Content-Length 中途关闭 Socket：响应流抛 HttpException 时回退一次完整请求',
        () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        final range = req.headers.value('range');
        if (range != null) {
          rangeHits++;
          final start = int.parse(range.substring(6).split('-').first);
          if (rangeHits == 1) {
            final end = start + 7;
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers
                .set('content-range', 'bytes $start-$end/${payload.length}');
            req.response.add(payload.sublist(start, end + 1));
            await req.response.close();
            return;
          }
          // 第二段声明 10 字节却只发 3 字节就关闭原始 Socket。
          final end = start + 9;
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 206 Partial Content\r\n'
            'Content-Range: bytes $start-$end/${payload.length}\r\n'
            'Content-Length: 10\r\n'
            'Connection: close\r\n\r\n',
          );
          socket.add(payload.sublist(start, start + 3));
          await socket.flush();
          await socket.close();
          return;
        }
        fullHits++;
        req.response.statusCode = HttpStatus.internalServerError;
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'multi-206-raw-aborted',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      await expectLater(
        downloader().download(d),
        throwsA(isA<HttpException>()),
      );
      await srv.close(force: true);
      expect(rangeHits, 2);
      expect(fullHits, 1, reason: '响应流断流后应回退完整请求一次');
      expect(
        await part.readAsBytes(),
        payload.sublist(0, 18),
        reason: '只回滚第二个异常分片，保留已完整接收的第一段',
      );
    });

    test('错误 Content-Range 尚未写入任何字节 + 完整请求 503 → 保留已有有效残片', () async {
      var rangeHits = 0;
      var fullHits = 0;
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        if (req.headers.value('range') != null) {
          rangeHits++;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers
              .set('content-range', 'bytes 1-3/${payload.length}');
          req.response.add(payload.sublist(1, 4));
        } else {
          fullHits++;
          req.response.statusCode = HttpStatus.serviceUnavailable;
        }
        await req.response.close();
      });
      final d = descFor(
        'http://${srv.address.address}:${srv.port}/m.tar.bz2',
        'invalid-range-preserve-prefix',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
      await part.writeAsBytes(payload.sublist(0, 10));
      await expectLater(
        downloader().download(d),
        throwsA(isA<HttpException>()),
      );
      await srv.close(force: true);
      expect(rangeHits, 1);
      expect(fullHits, 1);
      expect(part.existsSync(), isTrue, reason: '错误 206 尚未追加任何字节，不能提前删除有效前缀');
      expect(await part.readAsBytes(), payload.sublist(0, 10));
    });

    test('本地导入：supportDirectory 解析异常统一返回 installFailed，不向调用方冒泡', () async {
      final file = File('${tmpRoot.path}/model.tar.bz2');
      await file.writeAsBytes(payload);
      final dl = VoiceModelDownloader(
        store: VoiceModelStore(
          supportDirectory: () async =>
              throw const FileSystemException('support unavailable'),
        ),
        tempDirectory: () async => tmpRoot,
      );
      final importResult =
          await dl.importFromFileWithResult(descriptor(), file);
      expect(importResult.status, VoiceModelInstallStatus.installFailed);
      expect(importResult.path, isNull);

      final bytesResult = await dl.installArchiveBytesWithResult(
        descriptor(),
        payload,
      );
      expect(bytesResult.status, VoiceModelInstallStatus.installFailed);
    });

    test('自检失败与用户取消同时发生 → 取消优先，返回 cancelled 而非校验失败', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final d = descriptor();
      late VoiceModelDownloadTask task;
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
        candidateVerifier: (desc, dirPath) async {
          task.cancel();
          return '模型自检未通过';
        },
      );
      task = dl.startDownload(d);
      expect(await task.done, isTrue);
      final result = await dl.installArchiveWithResult(d);
      expect(task.isCancelled, isTrue);
      expect(result.status, VoiceModelInstallStatus.cancelled);
      expect(result.path, isNull);
    });

    test('自检异常与用户取消同时发生 → 取消优先，返回 cancelled', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final d = descriptor();
      late VoiceModelDownloadTask task;
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
        candidateVerifier: (desc, dirPath) async {
          task.cancel();
          throw StateError('loader crashed');
        },
      );
      task = dl.startDownload(d);
      expect(await task.done, isTrue);
      final result = await dl.installArchiveWithResult(d);
      expect(task.isCancelled, isTrue);
      expect(result.status, VoiceModelInstallStatus.cancelled);
      expect(result.path, isNull);
    });

    test('取消后立即重试：旧任务清理不删除新任务残片、不清掉新任务句柄', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
      );
      final hanging = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      hanging.listen((req) async {
        try {
          // 只收请求不回响应，让新任务保持活动且尚未覆盖/继续写入残片。
          await req.response.done;
        } on Object catch (_) {}
      });
      final d = descFor(
        'http://${hanging.address.address}:${hanging.port}/hang.tar.bz2',
        'retry-cleanup-isolation',
      );
      final part =
          File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');

      final oldTask = dl.startDownload(d);
      oldTask.cancel();
      try {
        await oldTask.done.timeout(const Duration(seconds: 2));
      } on Object catch (_) {}
      final prefix = payload.sublist(0, 10);
      await part.writeAsBytes(prefix);

      // 取消后立即启动同 key 新任务：活动任务句柄切换为新任务。
      final newTask = dl.startDownload(d);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(newTask.isCancelled, isFalse);

      // 旧任务的清理必须识别出新任务已接管，不得删除新任务残片。
      await dl.cancelForTask(d, oldTask);
      expect(await part.exists(), isTrue, reason: '旧任务清理不得删除新任务残片');
      expect(await part.readAsBytes(), prefix);
      expect(newTask.isCancelled, isFalse);

      // 新任务仍可正常取消并清理自己的残片。
      newTask.cancel();
      try {
        await newTask.done.timeout(const Duration(seconds: 2));
      } on Object catch (_) {}
      await dl.cancelForTask(d, newTask);
      await hanging.close(force: true);
      expect(await part.exists(), isFalse);
    });

    test('安装提交前取消：不得替换原有可用模型，返回取消结果', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final d = descriptor();
      final oldPayload = _tarBz2({
        'zipformer-zh-int8-2025-06-30/encoder.int8.onnx':
            List<int>.filled(64, 1),
        'zipformer-zh-int8-2025-06-30/decoder.onnx': List<int>.filled(32, 2),
        'zipformer-zh-int8-2025-06-30/joiner.int8.onnx':
            List<int>.filled(16, 3),
        'zipformer-zh-int8-2025-06-30/tokens.txt': utf8.encode('old tokens'),
        'zipformer-zh-int8-2025-06-30/README.md': utf8.encode('license'),
      });
      expect(
        await VoiceModelDownloader(
          store: s,
          tempDirectory: () async => tmpRoot,
        ).installArchiveBytes(_withArchive(d, oldPayload), oldPayload),
        isNotNull,
      );
      final oldPath = await s.installedPath(d);
      final oldManifest = await File('$oldPath/manifest.json').readAsString();

      late VoiceModelDownloadTask task;
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
        candidateVerifier: (desc, dirPath) async {
          // 让取消发生在候选验证之后、正式替换模型目录的提交窗口内。
          Future<void>.delayed(Duration.zero, task.cancel);
          return null;
        },
      );
      task = dl.startDownload(d);
      expect(await task.done, isTrue);
      final result = await dl.installArchiveWithResult(d);
      expect(task.isCancelled, isTrue);
      expect(result.status, VoiceModelInstallStatus.cancelled);
      expect(result.path, isNull);
      expect(await s.verify(d), isTrue);
      expect(
        await File('${await s.installedPath(d)}/manifest.json').readAsString(),
        oldManifest,
        reason: '用户取消后不能意外覆盖原有可用模型',
      );
    });

    test('安装结果结构化区分校验失败与安装失败，且失败时保留旧模型', () async {
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final d = descriptor();
      final dl = VoiceModelDownloader(
        store: s,
        tempDirectory: () async => tmpRoot,
      );
      final validation = await dl.installArchiveBytesWithResult(
        d,
        utf8.encode('not a tar.bz2 archive'),
      );
      expect(validation.status, VoiceModelInstallStatus.validationFailed);
      expect(validation.path, isNull);

      // 先装好一个可用版本。
      expect(await dl.installArchiveBytes(d, payload), isNotNull);
      expect(await s.verify(d), isTrue);
      // 用普通文件占住 staging 路径，模拟写盘阶段失败。
      final dir = await s.modelDir(d.modelId, d.revision);
      await File('${dir.path}.staging').writeAsBytes([0]);
      final install = await dl.installArchiveBytesWithResult(d, payload);
      expect(install.status, VoiceModelInstallStatus.installFailed);
      expect(install.path, isNull);
      expect(await s.verify(d), isTrue, reason: '安装失败不能破坏旧模型');
    });

    test('退出设置页再进入并立即重试：跨下载器实例独立 staging 互不覆盖', () async {
      final d = descriptor();
      final started = List.generate(2, (_) => Completer<void>());
      final gate = List.generate(2, (_) => Completer<void>());
      VoiceModelDownloader make(int i) => VoiceModelDownloader(
            store: VoiceModelStore(supportDirectory: () async => tmpRoot),
            tempDirectory: () async => tmpRoot,
            candidateVerifier: (_, path) async {
              started[i].complete();
              await gate[i].future;
              return null;
            },
          );
      final a = make(0);
      final b = make(1);
      final ta = a.startDownload(d);
      expect(await ta.done, isTrue);
      final oldInstall = a.installArchiveWithResult(d);
      await started[0].future.timeout(const Duration(seconds: 3));
      ta.cancel();
      // 旧设置页退出后重新进入：新实例立即对同一模型重试安装。
      final tb = b.startDownload(d);
      expect(await tb.done, isTrue);
      final freshInstall = b.installArchiveWithResult(d);
      await started[1].future.timeout(const Duration(seconds: 3));
      // 验证两次安装确实使用不同的 staging 目录。
      final s = VoiceModelStore(supportDirectory: () async => tmpRoot);
      final dir = await s.modelDir(d.modelId, d.revision);
      final stagingDirs = dir.parent
          .listSync()
          .where((e) => e.path.endsWith('.staging'))
          .map((e) => e.path)
          .toList();
      expect(stagingDirs, hasLength(2), reason: '两个实例应各自使用独立 staging 目录');
      gate[0].complete();
      expect((await oldInstall).status, VoiceModelInstallStatus.cancelled);
      gate[1].complete();
      expect((await freshInstall).status, VoiceModelInstallStatus.installed);
      expect(
        await VoiceModelStore(supportDirectory: () async => tmpRoot).verify(d),
        isTrue,
      );
      final leftovers = dir.parent
          .listSync()
          .where((e) => e.path.endsWith('.staging') || e.path.endsWith('.old'))
          .toList();
      expect(leftovers, isEmpty, reason: '每个任务只清理自己的临时目录');
    });

    test('错误 206 后完整 200 中断流：完整回退使用临时文件，保留原有有效残片', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        if (req.headers.value('range') != null) {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers
              .set('content-range', 'bytes 1-3/${payload.length}');
          req.response.add(payload.sublist(1, 4));
          await req.response.close();
          return;
        }
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.write(
          'HTTP/1.1 200 OK\r\n'
          'Content-Length: ${payload.length}\r\n'
          'Connection: close\r\n\r\n',
        );
        socket.add(payload.sublist(0, 3));
        await socket.flush();
        await socket.close();
      });
      try {
        final d = VoiceModelDescriptor.fromJson({
          ...descriptor().toJson(),
          'sources': [
            {
              'id': 'test',
              'url': 'http://127.0.0.1:${srv.port}/model',
              'label': 'test',
            },
          ],
        });
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        await part.writeAsBytes(payload.sublist(0, 10));
        await expectLater(
          downloader().download(d),
          throwsA(isA<HttpException>()),
        );
        expect(await part.exists(), isTrue, reason: '完整回退失败时必须保留原有有效残片');
        expect(await part.readAsBytes(), payload.sublist(0, 10));
        final tempFiles = tmpRoot
            .listSync()
            .whereType<File>()
            .where((f) => f.path.contains('.full.tmp'))
            .toList();
        expect(tempFiles, isEmpty, reason: '失败的完整回退不得残留临时文件');
      } finally {
        await srv.close(force: true);
      }
    });
  });

  group('第六轮：首次断网续传、整包回退校验与跨实例并发安全', () {
    VoiceModelDescriptor descForUrl(String url, String id) =>
        VoiceModelDescriptor.fromJson({
          ...descriptor().toJson(),
          'modelId': id,
          'revision': 'r1',
          'sources': [
            {'id': 'test', 'url': url, 'label': 'test'},
          ],
        });

    test('旧实例网络失败后，新实例取消仍能清理自己的残片', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final started = Completer<void>();
      var requests = 0;
      server.listen((request) async {
        if (++requests == 1) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          await request.response.close();
        } else {
          started.complete();
        }
      });
      try {
        final d = descForUrl(
          'http://127.0.0.1:${server.port}/model',
          'failed-owner-cleanup',
        );
        await expectLater(
          downloader().startDownload(d).done,
          throwsA(isA<HttpException>()),
        );
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        await part.writeAsBytes(payload.sublist(0, 10));
        final retry = downloader();
        final task = retry.startDownload(d);
        await started.future.timeout(const Duration(seconds: 5));
        task.cancel();
        expect(await task.done, isFalse);
        await retry.cancelForTask(d, task);
        expect(await part.exists(), isFalse);
      } finally {
        await server.close(force: true);
      }
    });

    test('首次 200 下载中途断网：保留已接收数据，重试携带正确 Range 并最终通过 SHA', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      var received = 0;
      String? retryRange;
      srv.listen((req) async {
        if (++requests == 1) {
          final socket = await req.response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Length: ${payload.length}\r\n'
            'Connection: close\r\n\r\n',
          );
          socket.add(payload.sublist(0, 100));
          await socket.flush();
          await Future<void>.delayed(const Duration(milliseconds: 80));
          await socket.close();
          return;
        }
        retryRange = req.headers.value('range');
        req.response.add(payload);
        await req.response.close();
      });
      try {
        final d = descForUrl(
          'http://127.0.0.1:${srv.port}/model',
          'first-200-resume',
        );
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        final dl = downloader();
        await expectLater(
          dl.download(d, onProgress: (n, total) => received = n),
          throwsA(isA<HttpException>()),
        );
        expect(received, 100);
        expect(await part.length(), 100, reason: '首次 200 断网必须保留已接收前缀');
        expect(await dl.download(d), isTrue);
        expect(retryRange, 'bytes=100-', reason: '重试必须从已有前缀续传');
        expect(await part.readAsBytes(), payload);
      } finally {
        await srv.close(force: true);
      }
    });

    test('错误 206 回退到损坏的完整 200：整包校验失败保留原残片并清理临时文件', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((req) async {
        if (req.headers.value('range') != null) {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers
              .set('content-range', 'bytes 1-3/${payload.length}');
          req.response.add(payload.sublist(1, 4));
        } else {
          // 长度正确但内容损坏的完整整包。
          req.response.add(List<int>.filled(payload.length, 0));
        }
        await req.response.close();
      });
      try {
        final d = descForUrl(
          'http://127.0.0.1:${srv.port}/model',
          'fallback-corrupt-200',
        );
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        await part.writeAsBytes(payload.sublist(0, 10));
        expect(await downloader().download(d), isFalse);
        expect(await part.exists(), isTrue, reason: '完整回退哈希失败必须保留旧有效残片');
        expect(await part.readAsBytes(), payload.sublist(0, 10));
        final tempFiles = tmpRoot
            .listSync()
            .whereType<File>()
            .where((f) => f.path.contains('.full.tmp'))
            .toList();
        expect(tempFiles, isEmpty, reason: '本次任务创建的整包临时文件必须清理');
      } finally {
        await srv.close(force: true);
      }
    });

    test('两个下载器实例同时续传同一文件：按路径互斥，不重复追加', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var active = 0;
      var maxActive = 0;
      var requests = 0;
      srv.listen((req) async {
        requests++;
        active++;
        if (active > maxActive) {
          maxActive = active;
        }
        final range = req.headers.value('range');
        final start = range == null
            ? 0
            : int.parse(range.substring('bytes='.length).split('-').first);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (range != null) {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            'content-range',
            'bytes $start-${payload.length - 1}/${payload.length}',
          );
          req.response.add(payload.sublist(start));
        } else {
          req.response.add(payload);
        }
        active--;
        await req.response.close();
      });
      try {
        final d = descForUrl(
          'http://127.0.0.1:${srv.port}/model',
          'same-file-two-downloaders',
        );
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        await part.writeAsBytes(payload.sublist(0, 10));
        final dlA = VoiceModelDownloader(
          store: VoiceModelStore(supportDirectory: () async => tmpRoot),
          tempDirectory: () async => tmpRoot,
        );
        final dlB = VoiceModelDownloader(
          store: VoiceModelStore(supportDirectory: () async => tmpRoot),
          tempDirectory: () async => tmpRoot,
        );
        final results = await Future.wait([
          dlA.download(d),
          dlB.download(d),
        ]).timeout(const Duration(seconds: 5));
        expect(results, [true, true]);
        expect(maxActive, 1, reason: '同一模型同一修订的下载必须跨实例互斥');
        expect(requests, 1, reason: '第二个实例应直接复用已完成文件，不重复续传');
        expect(await part.readAsBytes(), payload, reason: '并发续传不得重复追加字节');
      } finally {
        await srv.close(force: true);
      }
    });

    test('不同模型的两个下载器实例可以并发下载，不被同路径锁串行化', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final bothArrived = Completer<void>();
      final release = Completer<void>();
      var active = 0;
      srv.listen((req) async {
        active++;
        if (active == 2 && !bothArrived.isCompleted) {
          bothArrived.complete();
        }
        await release.future;
        req.response.add(payload);
        await req.response.close();
      });
      try {
        final base = 'http://127.0.0.1:${srv.port}';
        final dA = descForUrl('$base/a', 'concurrent-model-a');
        final dB = descForUrl('$base/b', 'concurrent-model-b');
        final dlA = VoiceModelDownloader(
          store: VoiceModelStore(supportDirectory: () async => tmpRoot),
          tempDirectory: () async => tmpRoot,
        );
        final dlB = VoiceModelDownloader(
          store: VoiceModelStore(supportDirectory: () async => tmpRoot),
          tempDirectory: () async => tmpRoot,
        );
        final futureA = dlA.download(dA);
        final futureB = dlB.download(dB);
        await bothArrived.future.timeout(
          const Duration(seconds: 3),
          onTimeout: () => throw StateError('不同模型下载被错误串行化'),
        );
        release.complete();
        expect(
          await Future.wait([futureA, futureB]).timeout(
            const Duration(seconds: 5),
          ),
          [true, true],
        );
      } finally {
        if (!release.isCompleted) {
          release.complete();
        }
        await srv.close(force: true);
      }
    });

    test('跨实例旧任务取消清理：不得删除新任务残片或阻塞等待新任务锁', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      final secondRequest = Completer<void>();
      srv.listen((req) async {
        requests++;
        if (requests == 2 && !secondRequest.isCompleted) {
          secondRequest.complete();
        }
        try {
          await req.response.done;
        } on Object catch (_) {}
      });
      final dlOld = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      final dlNew = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      try {
        final d = descForUrl(
          'http://127.0.0.1:${srv.port}/hang',
          'cross-instance-cleanup',
        );
        final part =
            File('${tmpRoot.path}/voice_model_${d.modelId}_${d.revision}.part');
        final oldTask = dlOld.startDownload(d);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        oldTask.cancel();
        await oldTask.done.timeout(const Duration(seconds: 2));
        final prefix = payload.sublist(0, 10);
        await part.writeAsBytes(prefix);

        final newTask = dlNew.startDownload(d);
        await secondRequest.future.timeout(const Duration(seconds: 3));
        // 新任务持有路径锁且正在活跃下载；旧实例清理必须识别全局新任务并直接退出。
        await dlOld
            .cancelForTask(d, oldTask)
            .timeout(const Duration(seconds: 1));
        expect(await part.exists(), isTrue, reason: '旧任务清理不得删除新任务残片');
        expect(await part.readAsBytes(), prefix);
        expect(newTask.isCancelled, isFalse);

        newTask.cancel();
        await newTask.done.timeout(const Duration(seconds: 2));
        await dlNew
            .cancelForTask(d, newTask)
            .timeout(const Duration(seconds: 2));
        expect(await part.exists(), isFalse);
      } finally {
        await srv.close(force: true);
      }
    });

    test('等待同路径锁的任务被取消：立即结束，不永久等待锁释放', () async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var requests = 0;
      final firstRequest = Completer<void>();
      srv.listen((req) async {
        requests++;
        if (requests == 1 && !firstRequest.isCompleted) {
          firstRequest.complete();
        }
        try {
          await req.response.done;
        } on Object catch (_) {}
      });
      final dlA = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      final dlB = VoiceModelDownloader(
        store: VoiceModelStore(supportDirectory: () async => tmpRoot),
        tempDirectory: () async => tmpRoot,
      );
      try {
        final d = descForUrl(
          'http://127.0.0.1:${srv.port}/hang',
          'cancel-waiting-lock',
        );
        final taskA = dlA.startDownload(d);
        await firstRequest.future.timeout(const Duration(seconds: 3));
        final taskB = dlB.startDownload(d);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(requests, 1, reason: '任务 B 应在等待同一路径锁');
        final sw = Stopwatch()..start();
        taskB.cancel();
        expect(
          await taskB.done.timeout(const Duration(seconds: 1)),
          isFalse,
        );
        sw.stop();
        expect(
          sw.elapsedMilliseconds,
          lessThan(500),
          reason: '等待锁时取消必须立即完成，而不是等待持有锁的任务',
        );
        expect(taskA.isCancelled, isFalse);
        // 清理 B 也必须识别 A 仍在使用该文件，不能阻塞等待 A 或删除其进度。
        await dlB.cancelForTask(d, taskB).timeout(const Duration(seconds: 1));

        taskA.cancel();
        await taskA.done.timeout(const Duration(seconds: 2));
        await dlA.cancelForTask(d, taskA).timeout(const Duration(seconds: 2));
      } finally {
        await srv.close(force: true);
      }
    });
  });
}
