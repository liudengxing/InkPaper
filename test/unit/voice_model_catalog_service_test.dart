// ============================================================
// 云端语音模型清单（catalog）加载：拉取 / 解析 / 缓存 / 兜底 / 激活
// ============================================================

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
}
