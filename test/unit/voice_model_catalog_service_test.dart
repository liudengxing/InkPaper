// ============================================================
// 云端语音模型清单（catalog）加载：拉取 / 解析 / 缓存 / 兜底 / 激活
// ============================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';

String _catalogJson(
  List<VoiceModelDescriptor> models, {
  int schemaVersion = 1,
}) =>
    jsonEncode({
      'schemaVersion': schemaVersion,
      'updatedAt': '2026-12-20T00:00:00Z',
      'models': models.map((m) => m.toJson()).toList(growable: false),
    });

void main() {
  late Directory tmpRoot;

  setUp(() async {
    tmpRoot = await Directory.systemTemp.createTemp('inkpaper_catalog_test_');
    VoiceModelCatalog.setActive(null);
  });

  tearDown(() async {
    VoiceModelCatalog.setActive(null);
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  VoiceModelCatalogService serviceWith(
    http.Client client, {
    String url = 'https://example.test/catalog.json',
  }) =>
      VoiceModelCatalogService(
        client: client,
        supportDirectory: () async => tmpRoot,
        catalogUrl: url,
      );

  Future<File> cacheFile() async =>
      File('${tmpRoot.path}/voice_models/catalog.json');

  final cloudModels = [
    VoiceModelCatalog.lightweight,
    VoiceModelCatalog.standardZh,
    VoiceModelCatalog.multiLang,
  ];

  group('fetchRemote', () {
    test('解析云端 catalog.json：模型字段与 params 完整保留，写缓存并激活当前清单', () async {
      var requests = 0;
      final client = MockClient((req) async {
        requests++;
        expect(req.url.toString(), 'https://example.test/catalog.json');
        return http.Response.bytes(
          utf8.encode(_catalogJson(cloudModels)),
          200,
        );
      });
      final svc = serviceWith(client);

      final models = await svc.fetchRemote();

      expect(requests, 1);
      expect(models, isNotNull);
      expect(models!.length, 3);
      expect(models.map((m) => m.modelId), cloudModels.map((m) => m.modelId));
      final multi = models.firstWhere(
        (m) => m.modelId == VoiceModelCatalog.multiLangId,
      );
      expect(multi.intParam('numThreads', 0), 2);
      expect(multi.intParam('sampleRate', 0), 16000);
      expect(multi.stringParam('language', 'x'), '');
      expect(multi.recognizerFamily, 'sense-voice');
      expect(multi.sources.first.url, contains('modelscope.cn'));

      // 已设为当前清单，全局 find 能命中云端条目。
      expect(VoiceModelCatalog.models.length, 3);
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId),
        isNotNull,
      );

      // 已写本地缓存，内容可被重新解析。
      final f = await cacheFile();
      expect(await f.exists(), isTrue);
      final cached = await svc.loadCached();
      expect(cached!.length, 3);
    });

    test('HTTP 非 200 → 返回 null，不动缓存与当前清单', () async {
      final client = MockClient(
        (_) async => http.Response('not found', 404),
      );
      final svc = serviceWith(client);

      expect(await svc.fetchRemote(), isNull);
      expect(await cacheFile().then((f) => f.exists()), isFalse);
      expect(VoiceModelCatalog.models, VoiceModelCatalog.optional);
    });

    test('网络异常 → 返回 null 不抛', () async {
      final client =
          MockClient((_) async => throw const SocketException('no net'));
      final svc = serviceWith(client);
      expect(await svc.fetchRemote(), isNull);
    });

    test('非法 JSON / 缺 models 字段 → 返回 null，不写缓存', () async {
      final bad1 = MockClient(
        (_) async => http.Response.bytes(utf8.encode('not json'), 200),
      );
      expect(await serviceWith(bad1).fetchRemote(), isNull);

      final bad2 = MockClient(
        (_) async =>
            http.Response.bytes(utf8.encode('{"schemaVersion":1}'), 200),
      );
      expect(await serviceWith(bad2).fetchRemote(), isNull);
      expect(await cacheFile().then((f) => f.exists()), isFalse);
    });

    test('单条模型配置非法 → 跳过该条，其余模型仍可用', () async {
      final payload = jsonEncode({
        'schemaVersion': 1,
        'models': [
          {'label': '缺 modelId 的坏条目'},
          VoiceModelCatalog.lightweight.toJson(),
        ],
      });
      final client = MockClient(
        (_) async => http.Response.bytes(utf8.encode(payload), 200),
      );
      final models = await serviceWith(client).fetchRemote();
      expect(models!.length, 1);
      expect(models.single.modelId, VoiceModelCatalog.defaultModelId);
    });
  });

  group('loadCached / loadLocal', () {
    test('缓存不存在 → null；损坏 → null', () async {
      final svc = serviceWith(MockClient((_) async => http.Response('', 404)));
      expect(await svc.loadCached(), isNull);

      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString('broken');
      expect(await svc.loadCached(), isNull);
    });

    test('loadLocal：有缓存读缓存（不联网）并激活', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 500);
      });
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.standardZh]));

      final models = await serviceWith(client).loadLocal();

      expect(requests, 0);
      expect(models.length, 1);
      expect(models.single.modelId, VoiceModelCatalog.standardZhId);
      expect(VoiceModelCatalog.models.length, 1);
    });

    test('loadLocal：无缓存 → 编译期兜底清单（不联网）', () async {
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 500);
      });
      final models = await serviceWith(client).loadLocal();
      expect(requests, 0);
      expect(models, VoiceModelCatalog.optional);
      expect(VoiceModelCatalog.models, VoiceModelCatalog.optional);
    });
  });

  group('resolve', () {
    test('preferRemote=true：云端成功 → 用云端并写缓存', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(_catalogJson([VoiceModelCatalog.standardZh])),
          200,
        ),
      );
      final svc = serviceWith(client);
      final models = await svc.resolve();
      expect(models.single.modelId, VoiceModelCatalog.standardZhId);
      expect(await cacheFile().then((f) => f.exists()), isTrue);
    });

    test('preferRemote=true：云端失败 → 回退本地缓存', () async {
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.multiLang]));

      final client = MockClient((_) async => throw const SocketException('x'));
      final models = await serviceWith(client).resolve();

      expect(models.single.modelId, VoiceModelCatalog.multiLangId);
      expect(VoiceModelCatalog.find(VoiceModelCatalog.multiLangId), isNotNull);
    });

    test('云端与缓存都不可用 → 回退编译期兜底清单', () async {
      final client = MockClient((_) async => throw const SocketException('x'));
      final models = await serviceWith(client).resolve();
      expect(models, VoiceModelCatalog.optional);
      expect(VoiceModelCatalog.models, VoiceModelCatalog.optional);
    });

    test('preferRemote=false 且有缓存 → 直接读缓存，不发 HTTP 请求', () async {
      var requests = 0;
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));

      final client = MockClient((_) async {
        requests++;
        return http.Response('', 500);
      });
      final models = await serviceWith(client).resolve(preferRemote: false);
      expect(requests, 0);
      expect(models.single.modelId, VoiceModelCatalog.defaultModelId);
    });

    test('preferRemote=false 且无缓存 → 拉云端成功', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(_catalogJson([VoiceModelCatalog.multiLang])),
          200,
        ),
      );
      final models = await serviceWith(client).resolve(preferRemote: false);
      expect(models.single.modelId, VoiceModelCatalog.multiLangId);
    });
  });

  group('修复 04：清单校验与缓存原子写', () {
    test('不支持的 schemaVersion → 整份拒绝，旧缓存不变', () async {
      final old = await cacheFile();
      await old.parent.create(recursive: true);
      await old.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      final oldText = await old.readAsString();
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(_catalogJson(cloudModels, schemaVersion: 99)),
          200,
        ),
      );
      final svc = serviceWith(client);
      expect(await svc.fetchRemote(), isNull);
      expect(await old.readAsString(), oldText);
      expect(
        (await svc.loadCached())!.single.modelId,
        VoiceModelCatalog.defaultModelId,
      );
    });

    test('重复模型 ID → 整份拒绝，不写入缓存', () async {
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(
            _catalogJson([
              VoiceModelCatalog.lightweight,
              VoiceModelCatalog.lightweight,
            ]),
          ),
          200,
        ),
      );
      expect(await serviceWith(client).fetchRemote(), isNull);
      expect(await cacheFile().then((f) => f.exists()), isFalse);
    });

    test('非法路径 / sha / 参数范围的条目被跳过，合法条目保留', () async {
      final badId = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'modelId': '../evil',
      });
      final badSha = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'modelId': 'bad-sha',
        'sha256': 'short',
      });
      final badThreads = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'modelId': 'bad-threads',
        'params': const {'numThreads': 99, 'sampleRate': 16000},
      });
      final badUrl = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.standardZh.toJson(),
        'modelId': 'bad-url',
        'sources': const [
          {'id': 'x', 'url': 'javascript:alert(1)', 'label': 'bad'},
        ],
      });
      final payload = jsonEncode({
        'schemaVersion': 1,
        'models': [
          badId.toJson(),
          badSha.toJson(),
          badThreads.toJson(),
          badUrl.toJson(),
          VoiceModelCatalog.lightweight.toJson(),
        ],
      });
      final client = MockClient(
        (_) async => http.Response.bytes(utf8.encode(payload), 200),
      );
      final models = await serviceWith(client).fetchRemote();
      expect(models, hasLength(1));
      expect(models!.single.modelId, VoiceModelCatalog.defaultModelId);
    });

    test('采样率不为 16000 的云端候选被拒绝并保留旧缓存配置', () async {
      final old = await cacheFile();
      await old.parent.create(recursive: true);
      await old.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      final bad = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.lightweight.toJson(),
        'params': const {'numThreads': 2, 'sampleRate': 48000},
      });
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(_catalogJson([bad])),
          200,
        ),
      );
      final svc = serviceWith(client);
      expect(await svc.fetchRemote(), isNull);
      final cached = await svc.loadCached();
      expect(cached!.single.intParam('sampleRate', 0), 16000);
      expect(cached.single.modelId, VoiceModelCatalog.defaultModelId);
    });

    test('缓存临时路径不可写 → 保留上次有效缓存', () async {
      final old = await cacheFile();
      await old.parent.create(recursive: true);
      await old.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      final oldText = await old.readAsString();
      // 占位目录让临时文件写入失败（模拟写入中断）。
      await Directory('${old.path}.tmp').create();
      final client = MockClient(
        (_) async => http.Response.bytes(
          utf8.encode(_catalogJson([VoiceModelCatalog.standardZh])),
          200,
        ),
      );
      final svc = serviceWith(client);
      final models = await svc.fetchRemote();
      expect(models, isNotNull);
      expect(await old.readAsString(), oldText);
      expect(
        (await svc.loadCached())!.single.modelId,
        VoiceModelCatalog.defaultModelId,
      );
    });
  });

  group('修复 12：清单版本新旧判断与请求乱序保护', () {
    String versionedCatalog(String updatedAt, String revision) {
      final model = VoiceModelDescriptor.fromJson({
        ...VoiceModelCatalog.lightweight.toJson(),
        'revision': revision,
      });
      return jsonEncode({
        'schemaVersion': 1,
        'updatedAt': updatedAt,
        'models': [model.toJson()],
      });
    }

    test('旧响应迟到：新版 r2 先返回后，旧版 r1 不得覆盖磁盘缓存与内存清单', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      VoiceModelCatalogService service(int n) => serviceWith(
            MockClient((_) async {
              if (n == 1) {
                started.complete();
                await release.future;
              }
              return http.Response.bytes(
                utf8.encode(
                  versionedCatalog(
                    '2026-12-2${n}T00:00:00Z',
                    'r$n',
                  ),
                ),
                200,
              );
            }),
          );
      final a = service(1);
      final b = service(2);
      final slow = a.fetchRemote();
      await started.future;
      final List<VoiceModelDescriptor>? newer;
      try {
        newer = await b.fetchRemote();
        expect(newer!.single.revision, 'r2');
      } finally {
        release.complete();
      }
      final stale = await slow;
      // 迟到的旧版本响应不能把结果、缓存或当前清单回退到 r1。
      expect(stale!.single.revision, 'r2');
      expect((await b.loadCached())!.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
      final raw = jsonDecode(await (await cacheFile()).readAsString())
          as Map<String, dynamic>;
      final models = raw['models'] as List;
      expect((models.single as Map)['revision'], 'r2');
    });

    test('相同 updatedAt 时按请求顺序保护：后发请求已提交后旧请求不得回写', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      VoiceModelCatalogService service(String revision) => serviceWith(
            MockClient((_) async {
              if (revision == 'r1') {
                started.complete();
                await release.future;
              }
              return http.Response.bytes(
                utf8.encode(
                  versionedCatalog('2026-12-20T00:00:00Z', revision),
                ),
                200,
              );
            }),
          );
      final a = service('r1');
      final b = service('r2');
      final slow = a.fetchRemote();
      await started.future;
      final List<VoiceModelDescriptor>? newer;
      try {
        newer = await b.fetchRemote();
        expect(newer!.single.revision, 'r2');
      } finally {
        release.complete();
      }
      await slow;
      expect((await b.loadCached())!.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
    });

    test('新请求失败：保留已缓存的新版清单与当前激活版本，不触发回退', () async {
      final online = serviceWith(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-22T00:00:00Z', 'r2')),
            200,
          ),
        ),
      );
      expect((await online.fetchRemote())!.single.revision, 'r2');

      final offline = serviceWith(
        MockClient(
          (_) async => throw const SocketException('offline'),
        ),
      );
      expect(await offline.fetchRemote(), isNull);
      expect((await offline.loadCached())!.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
      final resolved = await offline.resolve();
      expect(resolved.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
    });

    test('较新请求失败后，更早发出的旧响应迟到也不落地', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      final slowService = serviceWith(
        MockClient((_) async {
          started.complete();
          await release.future;
          return http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-21T00:00:00Z', 'r1')),
            200,
          );
        }),
      );
      final failingNewer = serviceWith(
        MockClient(
          (_) async => throw const SocketException('offline'),
        ),
      );
      final slow = slowService.fetchRemote();
      await started.future;
      expect(await failingNewer.fetchRemote(), isNull);
      release.complete();
      expect(await slow, isNull);
      expect(await slowService.loadCached(), isNull);
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        isNot('r1'),
        reason: '旧响应不能激活到内存清单',
      );
    });

    test('离线缓存恢复：冷启动读取 r2 缓存并激活，旧云端响应仍不能覆盖', () async {
      final writer = serviceWith(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-22T00:00:00Z', 'r2')),
            200,
          ),
        ),
      );
      expect(await writer.fetchRemote(), isNotNull);

      // 模拟冷启动内存为空，只保留磁盘缓存。
      VoiceModelCatalog.setActive(null);
      final offline = serviceWith(
        MockClient(
          (_) async => throw const SocketException('offline'),
        ),
      );
      final restored = await offline.loadLocal();
      expect(restored.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );

      // 甚至收到旧版 r1 响应，也不能倒退缓存/内存。
      final staleSource = serviceWith(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-21T00:00:00Z', 'r1')),
            200,
          ),
        ),
      );
      await staleSource.fetchRemote();
      expect((await staleSource.loadCached())!.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
    });

    test('缓存写入失败（内存已激活 r2、磁盘仍为 r1）：loadCached/loadLocal/resolve 不得降级',
        () async {
      final writer1 = serviceWith(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-21T00:00:00Z', 'r1')),
            200,
          ),
        ),
      );
      expect((await writer1.fetchRemote())!.single.revision, 'r1');

      // 占位目录让 r2 的缓存临时文件写入失败，磁盘保持 r1。
      final tmpPath = '${(await cacheFile()).path}.tmp';
      await Directory(tmpPath).create();
      final writer2 = serviceWith(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(versionedCatalog('2026-12-22T00:00:00Z', 'r2')),
            200,
          ),
        ),
      );
      expect((await writer2.fetchRemote())!.single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );

      // 读缓存、读本地、离线 resolve 都必须优先返回内存里的 r2。
      expect((await writer2.loadCached())!.single.revision, 'r2');
      expect((await writer2.loadLocal()).single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );

      final offline = serviceWith(
        MockClient(
          (_) async => throw const SocketException('offline'),
        ),
      );
      expect((await offline.resolve()).single.revision, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );
      expect(
        (await offline.resolve(preferRemote: false)).single.revision,
        'r2',
      );
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.revision,
        'r2',
      );

      // 磁盘旧缓存仍在，但不允许覆盖更新后的内存快照。
      final raw = jsonDecode(await (await cacheFile()).readAsString())
          as Map<String, dynamic>;
      expect(((raw['models'] as List).single as Map)['revision'], 'r1');
    });

    test('同 updatedAt/revision 仅参数修改且缓存写入失败：内存参数必须保持生效', () async {
      VoiceModelCatalogService service(int threads) => serviceWith(
            MockClient((_) async {
              final m = VoiceModelCatalog.lightweight.toJson()
                ..['params'] = {'numThreads': threads, 'sampleRate': 16000};
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'schemaVersion': 1,
                    'updatedAt': '2026-12-21T00:00:00Z',
                    'models': [m],
                  }),
                ),
                200,
              );
            }),
          );
      final a = service(1);
      final b = service(2);
      expect(
        (await a.fetchRemote())!.single.intParam('numThreads', 0),
        1,
      );
      await Directory('${(await cacheFile()).path}.tmp').create();
      expect(
        (await b.fetchRemote())!.single.intParam('numThreads', 0),
        2,
      );
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)
            ?.intParam('numThreads', 0),
        2,
      );
      await b.loadLocal();
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)
            ?.intParam('numThreads', 0),
        2,
        reason: '版本号相同但参数已更新，缓存写失败后不得降级为旧磁盘配置',
      );
    });

    test('同 updatedAt/revision 仅名称修改且缓存写入失败：内存名称必须保持生效', () async {
      VoiceModelCatalogService service(int n) => serviceWith(
            MockClient((_) async {
              final m = VoiceModelCatalog.lightweight.toJson()
                ..['label'] = 'r$n';
              return http.Response.bytes(
                utf8.encode(
                  jsonEncode({
                    'schemaVersion': 1,
                    'updatedAt': '2026-12-21T00:00:00Z',
                    'models': [m],
                  }),
                ),
                200,
              );
            }),
          );
      final a = service(1);
      final b = service(2);
      expect((await a.fetchRemote())!.single.label, 'r1');
      await Directory('${(await cacheFile()).path}.tmp').create();
      expect((await b.fetchRemote())!.single.label, 'r2');
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.label,
        'r2',
      );
      await b.loadLocal();
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.lightweight.modelId)?.label,
        'r2',
        reason: '版本号相同但名称已更新，缓存写失败后不得降级为旧磁盘配置',
      );
    });
  });

  group('修复 07：过期缓存后台刷新与离线不阻塞', () {
    test('缓存超过刷新周期 → preferRemote=false 也会向云端校验', () async {
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response.bytes(
          utf8.encode(_catalogJson([VoiceModelCatalog.standardZh])),
          200,
        );
      });
      final svc = VoiceModelCatalogService(
        client: client,
        supportDirectory: () async => tmpRoot,
        catalogUrl: 'https://example.test/catalog.json',
        refreshInterval: Duration.zero,
      );
      final models = await svc.resolve(preferRemote: false);
      expect(requests, 1);
      expect(models.single.modelId, VoiceModelCatalog.standardZhId);
    });

    test('缓存过期且断网 → 尝试刷新失败后仍返回旧缓存', () async {
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        throw const SocketException('offline');
      });
      final svc = VoiceModelCatalogService(
        client: client,
        supportDirectory: () async => tmpRoot,
        catalogUrl: 'https://example.test/catalog.json',
        refreshInterval: Duration.zero,
      );
      final models = await svc.resolve(preferRemote: false);
      expect(requests, 1);
      expect(models.single.modelId, VoiceModelCatalog.defaultModelId);
      expect(
        VoiceModelCatalog.find(VoiceModelCatalog.defaultModelId),
        isNotNull,
      );
    });

    test('缓存未过期 → 不发请求（避免每次启动都联网）', () async {
      final f = await cacheFile();
      await f.parent.create(recursive: true);
      await f.writeAsString(_catalogJson([VoiceModelCatalog.lightweight]));
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 500);
      });
      final svc = VoiceModelCatalogService(
        client: client,
        supportDirectory: () async => tmpRoot,
        catalogUrl: 'https://example.test/catalog.json',
      );
      await svc.resolve(preferRemote: false);
      expect(requests, 0);
    });

    test('修复 10：并发更新缓存串行化，最终缓存 JSON 合法且不丢更新', () async {
      // 多个服务实例同时写同一个 catalog.json：共享临时文件不能竞争损坏。
      final clients = <http.Client>[];
      final services = <VoiceModelCatalogService>[];
      for (var i = 0; i < 16; i++) {
        final model = VoiceModelDescriptor.fromJson({
          ...VoiceModelCatalog.standardZh.toJson(),
          'modelId': 'concurrent-catalog-$i',
          'revision': 'r$i',
        });
        final client = MockClient((_) async {
          await Future<void>.delayed(Duration(milliseconds: i % 3));
          return http.Response.bytes(
            utf8.encode(_catalogJson([model])),
            200,
          );
        });
        clients.add(client);
        services.add(serviceWith(client));
      }
      final results = await Future.wait(
        services.map((s) => s.fetchRemote()),
      );
      expect(results.every((e) => e != null && e.length == 1), isTrue);
      final f = await cacheFile();
      final decoded =
          jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      expect(decoded['schemaVersion'], 1);
      final models = decoded['models'] as List;
      expect(models, hasLength(1));
      final cached = await services.first.loadCached();
      expect(cached, isNotNull);
      expect(cached!.single.modelId, startsWith('concurrent-catalog-'));
      // 不应残留临时文件。
      final leftovers = f.parent
          .listSync()
          .whereType<File>()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftovers, isEmpty);
      for (final c in clients) {
        c.close();
      }
      for (final s in services) {
        s.dispose();
      }
    });

    test('修复 10：混合合法与非法条目（类型错误/空条目/非法字段）只保留合法模型', () async {
      final payload = jsonEncode({
        'schemaVersion': 1,
        'models': [
          null,
          123,
          'bad',
          {'modelId': 'only-id'},
          {
            ...VoiceModelCatalog.standardZh.toJson(),
            'modelId': 'bad-langs',
            'languages': ['zh', 123],
          },
          {
            ...VoiceModelCatalog.standardZh.toJson(),
            'modelId': 'bad-params',
            'params': {'numThreads': 'many', 'sampleRate': 16000},
          },
          {
            ...VoiceModelCatalog.standardZh.toJson(),
            'modelId': 'bad-source-entry',
            'sources': [null],
          },
          VoiceModelCatalog.lightweight.toJson(),
        ],
      });
      final client = MockClient(
        (_) async => http.Response.bytes(utf8.encode(payload), 200),
      );
      final svc = serviceWith(client);
      final models = await svc.fetchRemote();
      expect(models, hasLength(1));
      expect(models!.single.modelId, VoiceModelCatalog.defaultModelId);
      final cached = await svc.loadCached();
      expect(cached, hasLength(1));
      expect(cached!.single.modelId, VoiceModelCatalog.defaultModelId);
    });
  });
}
