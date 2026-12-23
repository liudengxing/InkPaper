import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 云端语音模型清单（catalog）加载器。
///
/// 目标：把「模型列表 + 每个模型的识别参数」从编译期常量改成**运行期从云端拉取**。
/// - 首选从 [defaultCatalogUrl] 拉 `catalog.json`（ModelScope 仓库，免登录）；
/// - 拉取成功后缓存到本地 `voice_models/catalog.json`（离线可用）；
/// - 拉取失败时回退到本地缓存；本地也没有则回退到编译期兜底清单
///   `VoiceModelCatalog.optional`（保证首启无网时设置页仍有可下载的模型列表）。
///
/// 每次拿到清单后会调用 [VoiceModelCatalog.setActive] 设为当前清单，
/// 设置页 / 识别层 / 标签展示统一走 `VoiceModelCatalog.find`。
///
/// catalog.json 结构：
/// ```json
/// {
///   "schemaVersion": 1,
///   "updatedAt": "2026-12-20T00:00:00Z",
///   "models": [ { ...VoiceModelDescriptor.toJson()... } ]
/// }
/// ```
class VoiceModelCatalogService {
  VoiceModelCatalogService({
    http.Client? client,
    Future<Directory> Function()? supportDirectory,
    String? catalogUrl,
  })  : _client = client ?? http.Client(),
        _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
        _catalogUrl = catalogUrl ?? defaultCatalogUrl;

  final http.Client _client;
  final Future<Directory> Function() _supportDirectory;
  final String _catalogUrl;

  /// 默认云端清单地址（ModelScope 公开仓库，下载免登录）。
  static const String defaultCatalogUrl =
      'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/catalog.json';

  /// 本地缓存文件：`<support>/voice_models/catalog.json`。
  Future<File> _cacheFile() async {
    final root = await _supportDirectory();
    return File(p.join(root.path, 'voice_models', 'catalog.json'));
  }

  /// 拉取云端清单（带超时）。成功返回模型列表、写本地缓存并设为当前清单；
  /// 失败返回 null（不动缓存与当前清单）。
  Future<List<VoiceModelDescriptor>?> fetchRemote() async {
    try {
      final resp = await _client
          .get(Uri.parse(_catalogUrl))
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        debugPrint('VoiceModelCatalogService: catalog HTTP ${resp.statusCode}');
        return null;
      }
      final text = utf8.decode(resp.bodyBytes);
      final models = _parse(text);
      if (models == null) {
        return null;
      }
      // 拉取成功 → 写本地缓存（失败不影响本次返回）。
      try {
        final f = await _cacheFile();
        await f.parent.create(recursive: true);
        await f.writeAsString(text);
      } on Object catch (e) {
        debugPrint('VoiceModelCatalogService: 写缓存失败 $e');
      }
      VoiceModelCatalog.setActive(models);
      return models;
    } on Object catch (e) {
      debugPrint('VoiceModelCatalogService: 拉取云端清单失败 $e');
      return null;
    }
  }

  /// 读本地缓存的清单（离线，不联网）。没有/损坏返回 null。
  Future<List<VoiceModelDescriptor>?> loadCached() async {
    try {
      final f = await _cacheFile();
      if (!await f.exists()) {
        return null;
      }
      return _parse(await f.readAsString());
    } on Object catch (e) {
      debugPrint('VoiceModelCatalogService: 读缓存失败 $e');
      return null;
    }
  }

  /// 取本地可用清单（缓存 → 编译期兜底），**不联网**；同时设为当前清单。
  ///
  /// 设置页先用它立即渲染，再在后台调 [fetchRemote] 升级到云端最新清单。
  Future<List<VoiceModelDescriptor>> loadLocal() async {
    final cached = await loadCached();
    if (cached != null) {
      VoiceModelCatalog.setActive(cached);
      return cached;
    }
    debugPrint('VoiceModelCatalogService: 无本地缓存，使用编译期兜底清单');
    VoiceModelCatalog.setActive(null);
    return VoiceModelCatalog.optional;
  }

  /// 综合解析：云端 → 本地缓存 → 编译期兜底清单。
  ///
  /// [preferRemote] 为 false 时先读缓存（省流量/离线优先），仍失败再拉云端。
  Future<List<VoiceModelDescriptor>> resolve({
    bool preferRemote = true,
  }) async {
    if (preferRemote) {
      final remote = await fetchRemote();
      if (remote != null) {
        return remote;
      }
      final cached = await loadCached();
      if (cached != null) {
        VoiceModelCatalog.setActive(cached);
        return cached;
      }
    } else {
      final cached = await loadCached();
      if (cached != null) {
        VoiceModelCatalog.setActive(cached);
        return cached;
      }
      final remote = await fetchRemote();
      if (remote != null) {
        return remote;
      }
    }
    // 兜底：编译期清单（首启无网也能看到可下载的模型列表）。
    debugPrint('VoiceModelCatalogService: 云端与缓存均不可用，回退编译期兜底清单');
    VoiceModelCatalog.setActive(null);
    return VoiceModelCatalog.optional;
  }

  /// 解析 catalog.json 文本 → 模型列表。失败返回 null。
  ///
  /// 单条模型配置非法时跳过该条，不拖垮整份清单（云端编辑容错）。
  List<VoiceModelDescriptor>? _parse(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final modelsJson = json['models'];
      if (modelsJson is! List) {
        return null;
      }
      final models = <VoiceModelDescriptor>[];
      for (final e in modelsJson) {
        try {
          models.add(VoiceModelDescriptor.fromJson(e as Map<String, dynamic>));
        } on Object catch (err) {
          debugPrint('VoiceModelCatalogService: 跳过无效模型条目 $err');
        }
      }
      return models.isEmpty ? null : models;
    } on Object catch (e) {
      debugPrint('VoiceModelCatalogService: 解析清单失败 $e');
      return null;
    }
  }

  void dispose() {
    _client.close();
  }
}
