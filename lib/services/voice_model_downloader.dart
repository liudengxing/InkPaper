import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:path/path.dart' as p;

/// 安装前对候选目录做可用性验证（加载 + 短样本自检）。
///
/// 返回 null = 通过；否则返回失败原因。由调用方注入（通常是
/// `LocalVoiceInputService().probeModelDirectory`），这样下载器本身不依赖原生引擎。
typedef VoiceModelCandidateVerifier = Future<String?> Function(
  VoiceModelDescriptor d,
  String dirPath,
);

/// 一次下载任务的句柄：独立令牌 + 进度完成 Future + 取消（主动关闭请求）。
///
/// 修复 08：设置页按「模型 ID + 修订」各持有一个任务，取消 A 不会影响 B；
/// 取消时立即 abort 当前请求/关闭连接，服务端只发响应头也能马上退出。
class _DownloadCancelled implements Exception {
  const _DownloadCancelled();
}

/// 安装结果状态：区分主动取消、校验失败与写盘/发布失败。
enum VoiceModelInstallStatus {
  installed,
  cancelled,
  validationFailed,
  installFailed,
}

/// 一次安装尝试的结构化结果。
class VoiceModelInstallResult {
  const VoiceModelInstallResult._(
    this.status, {
    this.path,
    this.message,
  });

  const VoiceModelInstallResult.installed(String path)
      : this._(VoiceModelInstallStatus.installed, path: path);

  const VoiceModelInstallResult.cancelled([String? message])
      : this._(VoiceModelInstallStatus.cancelled, message: message);

  const VoiceModelInstallResult.validationFailed([String? message])
      : this._(VoiceModelInstallStatus.validationFailed, message: message);

  const VoiceModelInstallResult.installFailed([String? message])
      : this._(VoiceModelInstallStatus.installFailed, message: message);

  final VoiceModelInstallStatus status;
  final String? path;
  final String? message;

  bool get isInstalled =>
      status == VoiceModelInstallStatus.installed && path != null;

  String? get installedPath => isInstalled ? path : null;
}

class _ResponseLengthMismatchException implements Exception {
  _ResponseLengthMismatchException(this.message);

  final String message;

  @override
  String toString() => message;
}

class VoiceModelDownloadTask {
  VoiceModelDownloadTask._(this.descriptor)
      : _cancelled = false,
        _done = Completer<bool>(),
        _fakeDone = null,
        _onCancel = null {
    _ignoreUnhandledDoneError();
  }

  /// 测试/自定义下载器用：由调用方提供完成结果与取消回调。
  @visibleForTesting
  VoiceModelDownloadTask.fake(
    this.descriptor, {
    required Future<bool> done,
    bool cancelled = false,
    void Function()? onCancel,
  })  : _cancelled = cancelled,
        _done = Completer<bool>(),
        _fakeDone = done,
        _onCancel = onCancel {
    _ignoreUnhandledDoneError();
  }

  final VoiceModelDescriptor descriptor;
  final Completer<bool> _done;
  final Future<bool>? _fakeDone;
  final void Function()? _onCancel;

  bool _cancelled;
  HttpClient? _client;
  HttpClientRequest? _request;
  HttpClientResponse? _response;
  final List<void Function()> _cancelListeners = [];

  bool get isCancelled => _cancelled;

  void _addCancelListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _cancelListeners.add(listener);
  }

  void _removeCancelListener(void Function() listener) {
    _cancelListeners.remove(listener);
  }

  /// 下载完成结果（true = 已完整下载且 SHA-256 通过）。
  Future<bool> get done => _fakeDone ?? _done.future;

  void _ignoreUnhandledDoneError() {
    // 避免调用方尚未 await done 时错误变成未处理的异步异常；
    // 真正 await task.done 的调用方仍会收到原始错误。
    unawaited(
      _done.future.then<void>(
        (_) {},
        onError: (Object _, StackTrace __) {},
      ),
    );
  }

  /// 主动取消：置令牌并立刻关闭进行中的请求/连接。
  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    final listeners = List<void Function()>.from(_cancelListeners);
    _cancelListeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } on Object catch (_) {}
    }
    final onCancel = _onCancel;
    if (onCancel != null) {
      try {
        onCancel();
      } on Object catch (_) {}
    }
    final request = _request;
    if (request != null) {
      try {
        request.abort(StateError('下载已取消'));
      } on Object catch (_) {}
    }
    final response = _response;
    if (response != null) {
      try {
        response.listen(null).cancel();
      } on Object catch (_) {}
    }
    final client = _client;
    if (client != null) {
      try {
        client.close(force: true);
      } on Object catch (_) {}
    }
  }

  void _attachClient(HttpClient client) {
    _client = client;
    if (_cancelled) {
      try {
        client.close(force: true);
      } on Object catch (_) {}
    }
  }

  void _attachRequest(HttpClientRequest request) {
    _request = request;
    if (_cancelled) {
      try {
        request.abort(StateError('下载已取消'));
      } on Object catch (_) {}
    }
  }

  void _attachResponse(HttpClientResponse response) {
    _response = response;
  }

  void _detach(HttpClient client) {
    if (identical(_client, client)) {
      _client = null;
      _request = null;
      _response = null;
    }
  }

  void _completeValue(bool value) {
    if (!_done.isCompleted) {
      _done.complete(value);
    }
  }

  void _completeError(Object error, StackTrace stackTrace) {
    if (!_done.isCompleted) {
      _done.completeError(error, stackTrace);
    }
  }
}

/// C1 可选语音模型的下载器（《本地语音识别与模型插件方案》3.5 / 4.4）。
///
/// 只做「下载 → 校验 → 安全解包 → 可用性验证 → 写 manifest 安装」这一条链路：
/// - 固定 URL（目录里写死的 GitHub Release 资产）、固定字节数与 SHA-256；
/// - 下载支持 Range 续传（.part 文件，按 modelId + revision 隔离）；
/// - 解包只挑白名单里的运行文件，拒绝路径穿越与符号链接；按模型族核对必需文件；
/// - 候选目录先验证（可选注入加载/自检验证器）再原子切换发布，旧版本保留到新版本
///   通过验证之后（修复 06）。
class VoiceModelDownloader {
  VoiceModelDownloader({
    VoiceModelStore? store,
    Future<Directory> Function()? tempDirectory,
    HttpClient Function()? httpClientFactory,
    this.candidateVerifier,
    this.firstByteTimeout = const Duration(seconds: 30),
    this.idleTimeout = const Duration(seconds: 30),
  })  : _store = store ?? VoiceModelStore(),
        _tempDirectory = tempDirectory,
        _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final VoiceModelStore _store;
  final Future<Directory> Function()? _tempDirectory;
  final HttpClient Function() _httpClientFactory;

  /// 当前下载任务句柄：安装阶段据此检查是否已取消（不改变既有公开方法签名）。
  final Map<String, VoiceModelDownloadTask> _activeTasks = {};

  /// 跨下载器实例共享的活动任务登记：多个设置页各自创建下载器时，
  /// 旧实例的清理也必须识别同 key 的其他活动任务，避免误删仍在使用的进度。
  static final Map<String, Set<VoiceModelDownloadTask>> _globalActiveTasks = {};

  static void _registerGlobalTask(
    String key,
    VoiceModelDownloadTask task,
  ) {
    _globalActiveTasks
        .putIfAbsent(key, () => <VoiceModelDownloadTask>{})
        .add(task);
  }

  static void _unregisterGlobalTask(
    String key,
    VoiceModelDownloadTask task,
  ) {
    final tasks = _globalActiveTasks[key];
    if (tasks == null) {
      return;
    }
    tasks.remove(task);
    if (tasks.isEmpty) {
      _globalActiveTasks.remove(key);
    }
  }

  /// 跨实例按模型目标路径串行化发布/回滚操作，避免两个下载器同时重命名
  /// 同一个模型目录或互相覆盖 `.old` 备份。
  static final Map<String, Future<void>> _publishQueues = {};

  static int _stagingCounter = 0;
  static int _fullTempCounter = 0;

  /// 按模型 key 串行化「取消清理」与新任务启动：旧任务的残片清理尚未结束时，
  /// 立即重试的新任务会先等清理收尾，避免清理动作误删新任务的进度。
  final Map<String, Future<void>> _pendingCleanup = {};

  /// [cancelForTask] 正在清理的任务身份（仅在该次串行清理执行期间存在）。
  final Map<String, VoiceModelDownloadTask> _cancelContext = {};

  /// 基础 [installArchive] 最近一次结构化安装结果（供 UI 区分取消/校验/安装失败，
  /// 同时兼容只覆写 [installArchive] 的测试假下载器）。
  final Map<String, VoiceModelInstallResult> _lastInstallResults = {};

  /// 候选目录发布前的加载 + 解码自检；null = 只做结构与摘要校验。
  final VoiceModelCandidateVerifier? candidateVerifier;

  /// 从发出请求到收到响应头的超时（修复 08）。
  final Duration firstByteTimeout;

  /// 响应体空闲超时（两段数据之间的最大等待时间，修复 08）。
  final Duration idleTimeout;

  /// 白名单：解包时只留这些运行文件（方案 3.3 必需文件：encoder.int8.onnx、
  /// decoder.onnx、joiner.int8.onnx、tokens.txt，外加 README.md 许可说明）。
  ///
  /// C2 多语言 SenseVoice 包：model.int8.onnx + tokens.txt（+ LICENSE）。
  /// 内置 Xiaomi Zipformer-Small 包（可下载版）：encoder/decoder/joiner 用官方
  /// chunk-32-left-128 原始文件名 + tokens.txt + vocab。
  /// 示例音频 test_wavs、export-onnx.py 等非运行必需资源一律不进。
  static const Set<String> runtimeFiles = {
    'encoder.int8.onnx',
    'decoder.onnx',
    'joiner.int8.onnx',
    'tokens.txt',
    'README.md',
    'model.int8.onnx',
    'LICENSE',
    // 内置 Xiaomi Zipformer-Small 35M（chunk-32-left-128）原始文件名。
    'encoder-chunk-32-left-128.fp16.onnx',
    'decoder-chunk-32-left-128.onnx',
    'joiner-chunk-32-left-128.fp16.onnx',
    'zh-en-yue-11661.vocab',
  };

  Future<Directory> _tempRoot() async {
    final custom = _tempDirectory;
    if (custom != null) {
      return custom();
    }
    return Directory.systemTemp;
  }

  /// 按模型目标路径跨实例串行化发布：进入临界区后重新检查取消状态。
  Future<T> _withPublishLock<T>(
    String targetPath,
    Future<T> Function() action,
  ) {
    final previous = _publishQueues[targetPath] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;
    Future<void> run() async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    }

    current =
        previous.then((_) => run(), onError: (_) => run()).whenComplete(() {
      if (identical(_publishQueues[targetPath], current)) {
        _publishQueues.remove(targetPath);
      }
    });
    _publishQueues[targetPath] = current;
    return completer.future;
  }

  /// 每次安装独立的未发布目录，避免不同下载器实例互相覆盖/清理。
  /// 目录名仍以 `.staging` 结尾，扫描与校验逻辑会把它视为未发布内容。
  Directory _newStagingDirectory(Directory targetDir) {
    final nonce =
        '${DateTime.now().microsecondsSinceEpoch}_${++_stagingCounter}';
    return Directory('${targetDir.path}.$nonce.staging');
  }

  /// 完整 200 回退写入的独立临时文件；成功接收完整后再替换已有残片。
  File _newFullTempFile(File part) {
    final nonce =
        '${DateTime.now().microsecondsSinceEpoch}_${++_fullTempCounter}';
    return File('${part.path}.$nonce.full.tmp');
  }

  static void _renameSyncWithRetry(
    FileSystemEntity entity,
    String newPath, {
    int maxAttempts = 6,
  }) {
    for (var attempt = 1;; attempt++) {
      try {
        entity.renameSync(newPath);
        return;
      } on FileSystemException {
        if (attempt >= maxAttempts) {
          rethrow;
        }
        sleep(Duration(milliseconds: 15 * attempt));
      }
    }
  }

  static Future<void> _renameWithRetry(
    FileSystemEntity entity,
    String newPath, {
    int maxAttempts = 8,
  }) async {
    for (var attempt = 1;; attempt++) {
      try {
        await entity.rename(newPath);
        return;
      } on FileSystemException {
        if (attempt >= maxAttempts) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 20 * attempt));
      }
    }
  }

  /// 用完整下载的临时文件替换残片；替换失败时回滚已有有效残片。
  Future<void> _replacePartWithTemp(File temp, File part) async {
    await part.parent.create(recursive: true);
    File? backup;
    if (await part.exists()) {
      final nonce =
          '${DateTime.now().microsecondsSinceEpoch}_${++_fullTempCounter}';
      backup = File('${part.path}.$nonce.prev.tmp');
      await _renameWithRetry(part, backup.path);
    }
    try {
      await _renameWithRetry(temp, part.path);
    } on Object {
      if (backup != null && await backup.exists()) {
        try {
          if (await part.exists()) {
            await part.delete();
          }
          await _renameWithRetry(backup, part.path);
        } on Object catch (_) {}
      }
      rethrow;
    }
    if (backup != null && await backup.exists()) {
      try {
        await backup.delete();
      } on Object catch (_) {}
    }
  }

  /// 下载中的临时文件：`<tmp>/voice_model_download_<modelId>_<revision>.part`。
  ///
  /// 修复 08：按 ID + 修订隔离，避免同 ID 不同修订的并发下载互相覆盖残片。
  Future<File> _partFile(VoiceModelDescriptor d) async {
    final root = await _tempRoot();
    return File(
      p.join(root.path, 'voice_model_${d.modelId}_${d.revision}.part'),
    );
  }

  Future<File> _legacyPartFile(VoiceModelDescriptor d) async {
    final root = await _tempRoot();
    return File(p.join(root.path, 'voice_model_${d.modelId}.part'));
  }

  /// 取残片文件；旧版本（按 modelId 命名）的残片自动迁移过来保留续传能力。
  Future<File> _preparePartFile(VoiceModelDescriptor d) async {
    final part = await _partFile(d);
    if (!await part.exists()) {
      final legacy = await _legacyPartFile(d);
      if (await legacy.exists()) {
        try {
          await legacy.rename(part.path);
        } on Object catch (_) {
          try {
            await legacy.copy(part.path);
            await legacy.delete();
          } on Object catch (_) {}
        }
      }
    }
    return part;
  }

  /// 下载：带 Range 续传，多源自动回退。
  ///
  /// 按 [VoiceModelDescriptor.sources] 顺序依次尝试（国内镜像 ModelScope 优先、
  /// GitHub 备选）。某个源网络错误或校验失败时自动换下一个源；全部失败才抛
  /// [HttpException]。
  ///
  /// 返回 true = 完整下载完且整包 SHA-256 通过；false = 用户取消或所有源校验失败
  /// （调用方重新调 download 即可）。抛 [HttpException] 表示所有源都网络错误。
  Future<bool> download(
    VoiceModelDescriptor d, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    final task = VoiceModelDownloadTask._(d);
    try {
      final ok = await _runDownload(
        d,
        task,
        onProgress: onProgress,
        shouldCancel: shouldCancel,
      );
      task._completeValue(ok);
      return ok;
    } on Object catch (e, st) {
      task._completeError(e, st);
      rethrow;
    }
  }

  /// 启动一个可独立取消的下载任务（修复 08：设置页按 ID+修订持有）。
  VoiceModelDownloadTask startDownload(
    VoiceModelDescriptor d, {
    void Function(int received, int total)? onProgress,
  }) {
    final task = VoiceModelDownloadTask._(d);
    _activeTasks[d.key] = task;
    _registerGlobalTask(d.key, task);
    task._addCancelListener(() => _unregisterGlobalTask(d.key, task));
    unawaited(() async {
      try {
        final ok = await _runDownload(d, task, onProgress: onProgress);
        if (!ok) {
          releaseTask(d, task);
        }
        task._completeValue(ok);
      } on Object catch (e, st) {
        releaseTask(d, task);
        task._completeError(e, st);
      }
    }());
    return task;
  }

  /// 下载成功后继续保护残片，直到安装结束或调用方放弃后续步骤。
  /// 仅撤销当前任务的登记，保留可供下次续传的文件。
  void releaseTask(VoiceModelDescriptor d, VoiceModelDownloadTask task) {
    _unregisterGlobalTask(d.key, task);
    if (identical(_activeTasks[d.key], task)) {
      _activeTasks.remove(d.key);
    }
  }

  Future<bool> _isCancelled(
    VoiceModelDownloadTask task,
    Future<bool> Function()? shouldCancel,
  ) async {
    if (task.isCancelled) {
      return true;
    }
    if (shouldCancel != null) {
      try {
        return await shouldCancel();
      } on Object {
        return false;
      }
    }
    return false;
  }

  Future<bool> _runDownload(
    VoiceModelDescriptor d,
    VoiceModelDownloadTask task, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    final sources = d.sources.where((s) => s.url.isNotEmpty).toList();
    if (sources.isEmpty) {
      throw StateError('模型 ${d.modelId} 没有可用的下载源');
    }
    if (await _isCancelled(task, shouldCancel)) {
      return false;
    }
    final pendingCleanup = _pendingCleanup[d.key];
    if (pendingCleanup != null) {
      try {
        await pendingCleanup;
      } on Object catch (_) {}
      if (await _isCancelled(task, shouldCancel)) {
        return false;
      }
    }

    // 不同页面的下载器也可能写同一文件。下载、续传和取消清理共用路径锁。
    final path = (await _partFile(d)).absolute.path;
    return _withDownloadLock(path, task, () async {
      if (await _isCancelled(task, shouldCancel)) {
        return false;
      }
      return _downloadLocked(d, task, sources, onProgress, shouldCancel);
    });
  }

  /// 可取消地等待下载路径锁：任务在排队期间被取消时立即返回 false，
  /// 队列条目随后检测到取消只做空操作并释放，不阻塞后续任务或永久等待。
  Future<bool> _withDownloadLock(
    String path,
    VoiceModelDownloadTask task,
    Future<bool> Function() action,
  ) {
    if (task.isCancelled) {
      return Future<bool>.value(false);
    }
    final previous = _publishQueues[path] ?? Future<void>.value();
    final completer = Completer<bool>();
    late final Future<void> current;
    late final void Function() onCancelled;
    onCancelled = () {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
    };
    Future<void> run() async {
      if (task.isCancelled) {
        if (!completer.isCompleted) {
          completer.complete(false);
        }
        return;
      }
      try {
        final result = await action();
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      } on Object catch (e, st) {
        if (!completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    }

    task._addCancelListener(onCancelled);
    current =
        previous.then((_) => run(), onError: (_) => run()).whenComplete(() {
      task._removeCancelListener(onCancelled);
      if (identical(_publishQueues[path], current)) {
        _publishQueues.remove(path);
      }
    });
    _publishQueues[path] = current;
    if (task.isCancelled) {
      onCancelled();
    }
    return completer.future;
  }

  Future<bool> _downloadLocked(
    VoiceModelDescriptor d,
    VoiceModelDownloadTask task,
    List<VoiceModelSource> sources,
    void Function(int, int)? onProgress,
    Future<bool> Function()? shouldCancel,
  ) async {
    final part = await _preparePartFile(d);
    await part.parent.create(recursive: true);

    // 残片比成品还大，肯定坏了：先清掉。
    if (await part.exists() && await part.length() > d.sizeBytes) {
      await part.delete();
    }
    // 已下满且校验通过：直接返回，不用再下。
    if (await part.exists() &&
        await part.length() == d.sizeBytes &&
        await _checkSha256(part, d)) {
      return true;
    }

    Object? lastError;
    for (final source in sources) {
      if (await _isCancelled(task, shouldCancel)) {
        return false;
      }
      try {
        final ok = await _downloadFromSource(
          d,
          source,
          part,
          task,
          onProgress: onProgress,
          shouldCancel: shouldCancel,
        );
        if (ok) {
          return true;
        }
        // 用户取消：不再换源。
        if (await _isCancelled(task, shouldCancel)) {
          return false;
        }
        // 校验器只删除校验失败的候选文件。下一镜像仍可使用旧前缀。
      } on Object catch (e) {
        if (await _isCancelled(task, shouldCancel)) {
          return false;
        }
        lastError = e;
        debugPrint('模型 ${d.modelId} 从 ${source.id} 下载失败：$e，尝试下一个源');
        // 网络错误：保留残片（支持续传），换下一个源。
      }
    }

    if (await _isCancelled(task, shouldCancel)) {
      return false;
    }
    if (lastError != null) {
      throw HttpException('所有下载源均失败：$lastError');
    }
    return false;
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      final sub = response.listen(null);
      await sub.cancel();
    } on Object catch (_) {}
  }

  /// 从单个源下载到 [part]（带 Range 续传）。返回 true = 下满且校验通过。
  ///
  /// 修复 09：
  /// - 续传响应的 Content-Range 起点不匹配时，丢弃该响应并重发不带 Range 的
  ///   完整请求（最多重试 1 次），不会把局部响应当作完整包写入；
  /// - 正确 206 保持续传；返回 200 时整包覆盖；
  /// - 响应总字节超过模型大小时立即中止。
  Future<bool> _downloadFromSource(
    VoiceModelDescriptor d,
    VoiceModelSource source,
    File part,
    VoiceModelDownloadTask task, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    var existing = await part.exists() ? await part.length() : 0;
    if (existing > d.sizeBytes) {
      await part.delete();
      existing = 0;
    }
    if (existing == d.sizeBytes) {
      return _checkSha256(part, d);
    }

    final sourcePrefix = existing;
    var useRange = existing > 0;
    var allowFullFallback = true;
    var chunkRequests = 0;
    const maxChunkRequests = 10000;

    while (existing < d.sizeBytes) {
      if (await _isCancelled(task, shouldCancel)) {
        return false;
      }
      if (++chunkRequests > maxChunkRequests) {
        throw const HttpException('续传分片请求过多');
      }
      final client = _httpClientFactory();
      client.connectionTimeout = firstByteTimeout;
      task._attachClient(client);
      var responseStatus = 0;
      File? fullTemp;
      var fullTempPublished = false;
      try {
        final request = await client
            .getUrl(Uri.parse(source.url))
            .timeout(firstByteTimeout);
        task._attachRequest(request);
        if (useRange) {
          request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
        }
        final response = await request.close().timeout(firstByteTimeout);
        task._attachResponse(response);
        if (await _isCancelled(task, shouldCancel)) {
          await _discardResponse(response);
          return false;
        }

        final status = response.statusCode;
        responseStatus = status;
        if (status != HttpStatus.ok && status != HttpStatus.partialContent) {
          await _discardResponse(response);
          throw HttpException('下载失败：HTTP $status');
        }

        var append = false;
        var writeStart = 0;
        late final int expectedResponseBytes;
        if (status == HttpStatus.partialContent) {
          final contentRange =
              (response.headers.value('content-range') ?? '').trim();
          final match =
              RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(contentRange);
          final rangeStart =
              match == null ? null : int.tryParse(match.group(1)!);
          final rangeEnd = match == null ? null : int.tryParse(match.group(2)!);
          final rangeTotal = match == null || match.group(3) == '*'
              ? null
              : int.tryParse(match.group(3)!);
          // 合法的分段 206：起点必须等于当前残片长度，终点允许小于文件末尾
          // （服务端可把剩余内容拆成多个 206 分片）。
          final rangeValid = rangeStart != null &&
              rangeEnd != null &&
              rangeStart == existing &&
              rangeEnd >= rangeStart &&
              rangeEnd < d.sizeBytes &&
              (rangeTotal == null || rangeTotal == d.sizeBytes);
          if (!rangeValid) {
            // 错误/不匹配的续传范围：响应尚未写入任何字节，丢弃它并
            // 重发不带 Range 的完整请求一次。此时不得提前删除已有有效残片：
            // 完整请求失败或切换镜像时仍需保留它继续续传。
            await _discardResponse(response);
            if (allowFullFallback) {
              allowFullFallback = false;
              useRange = false;
              continue;
            }
            throw HttpException('续传范围不匹配：$contentRange');
          }
          append = existing > 0;
          writeStart = existing;
          // 206 的响应体必须恰好等于 Content-Range 声明的区间长度。
          expectedResponseBytes = rangeEnd - rangeStart + 1;
        } else {
          // 200：整包覆盖。
          append = false;
          writeStart = 0;
          final contentLength = response.contentLength;
          if (contentLength > d.sizeBytes) {
            await _discardResponse(response);
            throw HttpException('响应超出模型大小：$contentLength');
          }
          if (contentLength >= 0 && contentLength != d.sizeBytes) {
            await _discardResponse(response);
            throw HttpException(
              '响应长度与模型大小不匹配：$contentLength != ${d.sizeBytes}',
            );
          }
          existing = 0;
          expectedResponseBytes = d.sizeBytes;
          // 首次下载直接累积续传前缀。已有进度时先隔离整包，避免覆盖。
          if (await part.exists() && await part.length() > 0) {
            fullTemp = _newFullTempFile(part);
          }
        }

        final target = fullTemp ?? part;
        final sink = target.openWrite(
          mode: status == HttpStatus.partialContent
              ? (append ? FileMode.append : FileMode.write)
              : FileMode.write,
        );
        var received = writeStart;
        var responseBytes = 0;
        try {
          await for (final chunk in response.timeout(idleTimeout)) {
            if (await _isCancelled(task, shouldCancel)) {
              return false;
            }
            responseBytes += chunk.length;
            if (responseBytes > expectedResponseBytes) {
              throw _ResponseLengthMismatchException(
                '响应体超出声明长度：$responseBytes > $expectedResponseBytes',
              );
            }
            if (writeStart + responseBytes > d.sizeBytes) {
              throw const HttpException('下载内容超出模型大小');
            }
            sink.add(chunk);
            received = writeStart + responseBytes;
            onProgress?.call(received, d.sizeBytes);
          }
          if (responseBytes != expectedResponseBytes) {
            throw _ResponseLengthMismatchException(
              '响应体长度与声明不符：$responseBytes != $expectedResponseBytes',
            );
          }
          if (await _isCancelled(task, shouldCancel)) {
            return false;
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (await _isCancelled(task, shouldCancel)) {
          return false;
        }
        if (fullTemp != null) {
          // 完整回退包必须先核对大小，再校验整包 SHA-256，全部通过后才替换
          // 原有有效残片；任何失败都只清理本次临时文件。
          if (!await fullTemp.exists() ||
              await fullTemp.length() != d.sizeBytes ||
              !await _checkSha256(fullTemp, d) ||
              await _isCancelled(task, shouldCancel)) {
            return false;
          }
          await _replacePartWithTemp(fullTemp, part);
          fullTempPublished = true;
          return true;
        }
        existing = writeStart + responseBytes;
        if (existing > d.sizeBytes) {
          throw const HttpException('下载内容超出模型大小');
        }
        if (existing == d.sizeBytes) {
          // 只有累计到完整模型大小后才做整包 SHA-256 校验。
          final resumed = status == HttpStatus.partialContent;
          final valid = await _checkSha256(
            part,
            d,
            preserveBytes: resumed ? sourcePrefix : 0,
          );
          if (!valid && resumed && allowFullFallback) {
            allowFullFallback = false;
            existing = sourcePrefix;
            useRange = false;
            continue;
          }
          return valid;
        }
        // 合法的 206 分片但尚未收齐：带上新的 Range 继续请求剩余内容。
        useRange = true;
        continue;
      } on _ResponseLengthMismatchException catch (e) {
        if (await _isCancelled(task, shouldCancel)) {
          return false;
        }
        if (responseStatus == HttpStatus.partialContent) {
          await _restorePartPrefix(part, existing);
        }
        if (responseStatus == HttpStatus.partialContent && allowFullFallback) {
          debugPrint('VoiceModelDownloader: 续传响应长度异常，回退完整下载：$e');
          allowFullFallback = false;
          useRange = false;
          continue;
        }
        throw HttpException('下载响应长度不匹配：${e.message}');
      } on Object catch (e) {
        if (await _isCancelled(task, shouldCancel)) {
          return false;
        }
        // 206 响应体读取途中真实断流（例如带 Content-Length 的 Socket 提前
        // 关闭）时，响应流可能抛出 HttpException/SocketException，而不会走到
        // 上面的长度不匹配分支。回滚本次不完整分片，保留此前完整接收的字节。
        final transportAbort = e is HttpException ||
            e is SocketException ||
            e is TimeoutException ||
            (e is IOException && e is! FileSystemException);
        if (responseStatus == HttpStatus.partialContent && transportAbort) {
          await _restorePartPrefix(part, existing);
        }
        if (responseStatus == HttpStatus.partialContent &&
            allowFullFallback &&
            transportAbort) {
          debugPrint('VoiceModelDownloader: 续传响应流异常，回退完整下载：$e');
          allowFullFallback = false;
          useRange = false;
          continue;
        }
        rethrow;
      } finally {
        if (fullTemp != null && !fullTempPublished) {
          try {
            if (await fullTemp.exists()) {
              await fullTemp.delete();
            }
          } on Object catch (_) {}
        }
        task._detach(client);
        try {
          client.close(force: true);
        } on Object catch (_) {}
      }
    }
    return false;
  }

  Future<void> _restorePartPrefix(File part, int length) async {
    if (!await part.exists()) {
      return;
    }
    if (length == 0) {
      await part.delete();
      return;
    }
    if (await part.length() <= length) {
      return;
    }
    final handle = await part.open(mode: FileMode.append);
    try {
      await handle.truncate(length);
    } finally {
      await handle.close();
    }
  }

  Future<bool> _checkSha256(
    File part,
    VoiceModelDescriptor d, {
    int preserveBytes = 0,
  }) async {
    final digest = await sha256.bind(part.openRead()).first;
    if (digest.toString() != d.sha256.toLowerCase()) {
      await _restorePartPrefix(part, preserveBytes);
      return false;
    }
    return true;
  }

  /// 把下载好的 .part 解包并安装到 VoiceModelStore 的模型目录。
  ///
  /// 失败返回 null，成功返回 model dir。
  Future<String?> installArchive(VoiceModelDescriptor d) async {
    final task = _activeTasks[d.key];
    final result = await _installArchiveFromPart(d, task: task);
    _lastInstallResults[d.key] = result;
    if (task != null) {
      releaseTask(d, task);
    }
    return result.installedPath;
  }

  /// 安装并返回结构化结果，供 UI 区分主动取消、校验失败与安装失败。
  ///
  /// 仍通过虚方法 [installArchive] 执行，兼容只覆写该方法的测试假下载器。
  Future<VoiceModelInstallResult> installArchiveWithResult(
    VoiceModelDescriptor d,
  ) async {
    final task = _activeTasks[d.key];
    _lastInstallResults.remove(d.key);
    if (task?.isCancelled ?? false) {
      if (task != null) {
        _unregisterGlobalTask(d.key, task);
        if (identical(_activeTasks[d.key], task)) {
          _activeTasks.remove(d.key);
        }
      }
      return const VoiceModelInstallResult.cancelled();
    }
    try {
      final path = await installArchive(d);
      final recorded = _lastInstallResults.remove(d.key);
      if (recorded != null) {
        if (recorded.isInstalled) {
          return recorded;
        }
        // 取消优先级最高：自检失败与用户取消同时发生时不得误报为校验/安装失败。
        if (task?.isCancelled ?? false) {
          return const VoiceModelInstallResult.cancelled();
        }
        return recorded;
      }
      if (task?.isCancelled ?? false) {
        return const VoiceModelInstallResult.cancelled();
      }
      if (path != null) {
        return VoiceModelInstallResult.installed(path);
      }
      return const VoiceModelInstallResult.validationFailed();
    } on Object catch (e) {
      if (task?.isCancelled ?? false) {
        return const VoiceModelInstallResult.cancelled();
      }
      debugPrint('VoiceModelDownloader: 安装过程抛出异常 $e');
      return VoiceModelInstallResult.installFailed(e.toString());
    }
  }

  Future<VoiceModelInstallResult> _installArchiveFromPart(
    VoiceModelDescriptor d, {
    VoiceModelDownloadTask? task,
  }) async {
    bool cancelled() => task?.isCancelled ?? false;
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }
    try {
      final part = await _preparePartFile(d);
      final exists = await part.exists();
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      if (!exists) {
        return const VoiceModelInstallResult.validationFailed('缺少已下载的模型文件');
      }
      if (await part.length() != d.sizeBytes) {
        return const VoiceModelInstallResult.validationFailed('模型包大小不匹配');
      }
      final result = await _installArchiveFromFile(d, part, task: task);
      if (result.isInstalled) {
        try {
          if (await part.exists()) {
            await part.delete();
          }
        } on Object catch (e) {
          debugPrint('VoiceModelDownloader: 清理已安装的下载临时文件失败 $e');
        }
      }
      return result;
    } on Object catch (e) {
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      debugPrint('VoiceModelDownloader: 读取下载文件失败 $e');
      return VoiceModelInstallResult.installFailed(e.toString());
    }
  }

  Future<VoiceModelInstallResult> importFromFileWithResult(
    VoiceModelDescriptor d,
    File file,
  ) async {
    try {
      if (!await file.exists()) {
        return const VoiceModelInstallResult.validationFailed('导入文件不存在');
      }
      if (await file.length() != d.sizeBytes) {
        return const VoiceModelInstallResult.validationFailed('模型包大小不匹配');
      }
      return await _installArchiveFromFile(d, file);
    } on Object catch (e) {
      // 文件系统 / 路径解析等异常统一收敛为安装失败结果，绝不向 Flutter 冒泡。
      debugPrint('VoiceModelDownloader: 本地导入失败 $e');
      return VoiceModelInstallResult.installFailed(e.toString());
    }
  }

  /// 从用户选中的本地 tar.bz2 文件导入（方案 3.5「本地文件导入」）。
  ///
  /// 和下载后安装走同一条校验/白名单链路。返回 model dir，失败 null。
  Future<String?> importFromFile(VoiceModelDescriptor d, File file) async {
    final result = await importFromFileWithResult(d, file);
    return result.installedPath;
  }

  /// 模型族必需文件核对（修复 06）。
  static bool _hasRequiredRuntimeFiles(
    String recognizerFamily,
    Set<String> names,
  ) {
    final lower = names.map((e) => e.toLowerCase()).toSet();
    if (recognizerFamily == 'sense-voice') {
      return lower.contains('model.int8.onnx') && lower.contains('tokens.txt');
    }
    bool has(String keyword) => lower.any(
          (n) => n.contains(keyword) && n.endsWith('.onnx'),
        );
    return has('encoder') &&
        has('decoder') &&
        has('joiner') &&
        lower.contains('tokens.txt');
  }

  /// 从本地压缩包文件流式校验 + 后台 Isolate 解包 + 原子安装（下载与本地导入共用）。
  ///
  /// 避免将 160–228 MB 的 tar.bz2 一次性读入主线程内存导致 OOM 或主线程 ANR。
  Future<VoiceModelInstallResult> _installArchiveFromFile(
    VoiceModelDescriptor d,
    File archiveFile, {
    VoiceModelDownloadTask? task,
  }) async {
    bool cancelled() => task?.isCancelled ?? false;
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }
    if (!isSafeVoicePathSegment(d.modelId) ||
        !isSafeVoicePathSegment(d.revision)) {
      debugPrint('VoiceModelDownloader: 非法模型路径段 ${d.modelId}/${d.revision}');
      return const VoiceModelInstallResult.validationFailed('非法模型路径');
    }

    Directory? stagingDir;
    try {
      final dir = await _store.modelDir(d.modelId, d.revision);
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      final legacyStagingType =
          await FileSystemEntity.type('${dir.path}.staging');
      if (legacyStagingType != FileSystemEntityType.notFound &&
          legacyStagingType != FileSystemEntityType.directory) {
        throw FileSystemException('staging 路径被占用', '${dir.path}.staging');
      }
      final staging = _newStagingDirectory(dir);
      stagingDir = staging;
      await staging.create(recursive: true);

      final extracted = await _runVoiceArchiveExtractInIsolate(
        archivePath: archiveFile.path,
        stagingPath: staging.path,
        expectedSizeBytes: d.sizeBytes,
        expectedSha256: d.sha256.toLowerCase(),
        recognizerFamily: d.recognizerFamily,
        runtimeFiles: runtimeFiles,
      );
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      if (extracted.validationError != null) {
        return VoiceModelInstallResult.validationFailed(
          extracted.validationError,
        );
      }
      if (extracted.installError != null) {
        return VoiceModelInstallResult.installFailed(extracted.installError);
      }
      return await _finalizeAndPublishStaging(
        d: d,
        dir: dir,
        staging: staging,
        entries: extracted.entries!,
        task: task,
      );
    } on Object catch (e) {
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      debugPrint('VoiceModelDownloader: 安装失败（可能空间不足）$e');
      return VoiceModelInstallResult.installFailed(e.toString());
    } finally {
      final staging = stagingDir;
      if (staging != null) {
        try {
          if (await staging.exists()) {
            await staging.delete(recursive: true);
          }
        } on Object catch (_) {}
      }
    }
  }

  /// 解包 + 校验 + 可用性验证 + 安装（直接传入内存字节的调用方使用）。
  Future<String?> installArchiveBytes(
    VoiceModelDescriptor d,
    List<int> bytes,
  ) async {
    final result = await installArchiveBytesWithResult(d, bytes);
    return result.installedPath;
  }

  Future<VoiceModelInstallResult> installArchiveBytesWithResult(
    VoiceModelDescriptor d,
    List<int> bytes,
  ) async {
    try {
      return await _installArchiveBytes(d, bytes);
    } on Object catch (e) {
      debugPrint('VoiceModelDownloader: 安装模型包异常 $e');
      return VoiceModelInstallResult.installFailed(e.toString());
    }
  }

  Future<VoiceModelInstallResult> _installArchiveBytes(
    VoiceModelDescriptor d,
    List<int> bytes, {
    VoiceModelDownloadTask? task,
  }) async {
    bool cancelled() => task?.isCancelled ?? false;
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }
    // 下载/导入的目录段必须安全。
    if (!isSafeVoicePathSegment(d.modelId) ||
        !isSafeVoicePathSegment(d.revision)) {
      debugPrint('VoiceModelDownloader: 非法模型路径段 ${d.modelId}/${d.revision}');
      return const VoiceModelInstallResult.validationFailed('非法模型路径');
    }
    if (bytes.length != d.sizeBytes ||
        sha256.convert(bytes).toString() != d.sha256.toLowerCase()) {
      return const VoiceModelInstallResult.validationFailed('模型包大小或摘要不匹配');
    }
    // tar.bz2 → tar 字节 → tar 条目。
    final Archive archive;
    try {
      final tar = BZip2Decoder().decodeBytes(bytes);
      archive = TarDecoder().decodeBytes(tar);
    } on Object catch (e) {
      return VoiceModelInstallResult.validationFailed('模型包解压失败：$e');
    }

    final picked = <ArchiveFile>[];
    final pickedNames = <String>{};
    for (final f in archive.files) {
      if (!f.isFile) {
        continue;
      }
      final base = p.posix.basename(f.name);
      if (!runtimeFiles.contains(base)) {
        continue;
      }
      // 路径穿越 / 绝对路径一律拒绝。
      if (f.name.contains('..') || f.name.startsWith('/')) {
        return const VoiceModelInstallResult.validationFailed('模型包路径非法');
      }
      picked.add(f);
      pickedNames.add(base);
    }
    if (picked.isEmpty) {
      return const VoiceModelInstallResult.validationFailed('模型包没有可用文件');
    }
    if (!_hasRequiredRuntimeFiles(d.recognizerFamily, pickedNames)) {
      debugPrint(
        'VoiceModelDownloader: 模型包缺少 ${d.recognizerFamily} 必需文件：$pickedNames',
      );
      return const VoiceModelInstallResult.validationFailed('模型包缺少必需文件');
    }

    Directory? stagingDir;
    try {
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      final dir = await _store.modelDir(d.modelId, d.revision);
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      final legacyStagingType =
          await FileSystemEntity.type('${dir.path}.staging');
      if (legacyStagingType != FileSystemEntityType.notFound &&
          legacyStagingType != FileSystemEntityType.directory) {
        throw FileSystemException('staging 路径被占用', '${dir.path}.staging');
      }
      final staging = _newStagingDirectory(dir);
      stagingDir = staging;
      await staging.create(recursive: true);

      final entries = <Map<String, dynamic>>[];
      for (final f in picked) {
        if (cancelled()) {
          return const VoiceModelInstallResult.cancelled();
        }
        final name = p.posix.basename(f.name);
        final content =
            f.content as Uint8List? ?? Uint8List.fromList(f.content);
        final out = File(p.join(staging.path, name));
        await out.writeAsBytes(content);
        entries.add({
          'name': name,
          'bytes': content.length,
          'sha256': sha256.convert(content).toString(),
        });
      }
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }

      return await _finalizeAndPublishStaging(
        d: d,
        dir: dir,
        staging: staging,
        entries: entries,
        task: task,
      );
    } on Object catch (e) {
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      debugPrint('VoiceModelDownloader: 安装失败（可能空间不足）$e');
      return VoiceModelInstallResult.installFailed(e.toString());
    } finally {
      final staging = stagingDir;
      if (staging != null) {
        try {
          if (await staging.exists()) {
            await staging.delete(recursive: true);
          }
        } on Object catch (_) {}
      }
    }
  }

  /// 写 manifest → 校验 staging → 候选模型自检 → 原子切换发布。
  Future<VoiceModelInstallResult> _finalizeAndPublishStaging({
    required VoiceModelDescriptor d,
    required Directory dir,
    required Directory staging,
    required List<Map<String, dynamic>> entries,
    VoiceModelDownloadTask? task,
  }) async {
    bool cancelled() => task?.isCancelled ?? false;

    // manifest.json 必须最后写（VoiceModelStore.isInstalled 靠它判定）。
    await File(p.join(staging.path, 'manifest.json'))
        .writeAsString(_manifestJson(entries));
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }

    // 发布前校验 staging 自身摘要。
    final stagingValid = await _store.verifyDirectory(staging.path);
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }
    if (!stagingValid) {
      debugPrint('VoiceModelDownloader: staging 摘要校验失败');
      return const VoiceModelInstallResult.validationFailed('staging 摘要校验失败');
    }

    // 发布前做加载 + 解码自检（修复 06）：不通过就不替换旧版本。
    final verifier = candidateVerifier;
    if (verifier != null) {
      String? why;
      try {
        why = await verifier(d, staging.path);
      } on Object catch (e) {
        why = '候选模型验证异常：$e';
      }
      if (cancelled()) {
        debugPrint('VoiceModelDownloader: 候选验证期间任务已取消');
        return const VoiceModelInstallResult.cancelled();
      }
      if (why != null) {
        debugPrint('VoiceModelDownloader: 候选模型验证失败：$why');
        return VoiceModelInstallResult.validationFailed(why);
      }
    }
    if (cancelled()) {
      return const VoiceModelInstallResult.cancelled();
    }

    // 跨实例按模型目标路径协调发布：先清掉上次崩溃遗留的备份（不触碰当前
    // 可用目录），再进入同步提交临界区。每个下载器实例各自持有独立
    // staging，finally 只清理自己的目录。
    final backup = Directory('${dir.path}.old');
    final preCommitResult =
        await _withPublishLock<VoiceModelInstallResult?>(dir.path, () async {
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }
      await _store.recoverModelDirectory(d.modelId, d.revision);
      if (await backup.exists()) {
        await backup.delete(recursive: true);
      }
      if (cancelled()) {
        return const VoiceModelInstallResult.cancelled();
      }

      // 提交临界区（全部同步文件操作，Dart 单线程事件循环里任务取消无法
      // 插入其中，避免「检查取消后、替换目录前」的竞态）。
      // 提交点：staging 成功 rename 为正式目录。
      // 提交点之前任何失败/取消都回滚旧目录；提交点之后才删除旧备份。
      var movedOld = false;
      var published = false;
      try {
        dir.parent.createSync(recursive: true);
        final hadOld = dir.existsSync();
        if (hadOld) {
          _renameSyncWithRetry(dir, backup.path);
          movedOld = true;
        }
        if (cancelled()) {
          // 取消仍发生在正式发布前：同步回滚旧目录，旧模型保持可用。
          if (movedOld && backup.existsSync()) {
            _renameSyncWithRetry(backup, dir.path);
            movedOld = false;
          }
          return const VoiceModelInstallResult.cancelled();
        }
        _renameSyncWithRetry(staging, dir.path);
        published = true;
      } on Object {
        // 正式发布失败：把旧模型换回来，避免两头落空。
        if (movedOld && !published && backup.existsSync()) {
          try {
            if (dir.existsSync()) {
              dir.deleteSync(recursive: true);
            }
            _renameSyncWithRetry(backup, dir.path);
            movedOld = false;
          } on Object catch (rollbackError) {
            debugPrint('VoiceModelDownloader: 回滚旧模型失败 $rollbackError');
          }
        }
        rethrow;
      }

      // 与同路径发布串行，避免后完成的索引写入覆盖更新的安装描述符。
      try {
        await _store.recordInstalled(d);
      } on Object catch (e) {
        debugPrint('VoiceModelDownloader: 写安装索引失败（不影响本次安装）$e');
      }
      // 已过提交点：新模型已就位。清理旧备份失败不影响安装结果。
      if (await backup.exists()) {
        try {
          await backup.delete(recursive: true);
        } on Object catch (e) {
          debugPrint('VoiceModelDownloader: 清理旧模型备份失败 $e');
        }
      }
      return null;
    });
    if (preCommitResult != null) {
      return preCommitResult;
    }
    if (task != null) {
      _unregisterGlobalTask(d.key, task);
      if (identical(_activeTasks[d.key], task)) {
        _activeTasks.remove(d.key);
      }
    }
    return VoiceModelInstallResult.installed(dir.path);
  }

  String _manifestJson(List<Map<String, dynamic>> entries) {
    final buf = StringBuffer('{"files": [');
    for (var i = 0; i < entries.length; i++) {
      if (i > 0) {
        buf.write(',');
      }
      final e = entries[i];
      buf.write(
        '{"name": "${e['name']}", "bytes": ${e['bytes']}, '
        '"sha256": "${e['sha256']}"}',
      );
    }
    buf.write(']}');
    return buf.toString();
  }

  /// 下载共享的 Silero VAD 权重（C2 多语言模型：方案 4.3 随多语言模型按需获取并校验）。
  ///
  /// 走同一条 HttpClient；单文件，整文件 sha256 校验后写 <support>/voice_models/_shared/。
  /// 返回 true = 已就绪；false = 失败。
  Future<bool> downloadVad({
    VoiceVadStore? vadStore,
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
    String? urlOverride,
  }) async {
    final store = vadStore ?? VoiceVadStore();
    final candidates = urlOverride != null ? [urlOverride] : VoiceVadAsset.urls;
    for (final url in candidates) {
      final client = _httpClientFactory();
      client.connectionTimeout = firstByteTimeout;
      final cancelCompleter = Completer<void>();
      var stopped = false;
      var watcherStarted = false;

      void stopWatcher() {
        stopped = true;
      }

      void startWatcher() {
        if (shouldCancel == null || watcherStarted) {
          return;
        }
        watcherStarted = true;
        unawaited(() async {
          while (!stopped && !cancelCompleter.isCompleted) {
            var cancelled = false;
            try {
              cancelled = await shouldCancel();
            } on Object {
              cancelled = false;
            }
            if (cancelled) {
              if (!cancelCompleter.isCompleted) {
                cancelCompleter.complete();
              }
              try {
                client.close(force: true);
              } on Object catch (_) {}
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }());
      }

      Future<T> guard<T>(Future<T> future) {
        if (shouldCancel == null) {
          return future;
        }
        if (cancelCompleter.isCompleted) {
          return Future<T>.error(const _DownloadCancelled());
        }
        return Future.any<T>([
          future,
          cancelCompleter.future
              .then<T>((_) => throw const _DownloadCancelled()),
        ]);
      }

      startWatcher();
      try {
        if (await guard(store.isReady())) {
          return true;
        }
        if (cancelCompleter.isCompleted) {
          return false;
        }
        final request = await guard(
          client.getUrl(Uri.parse(url)).timeout(firstByteTimeout),
        );
        final response = await guard(request.close().timeout(firstByteTimeout));
        if (cancelCompleter.isCompleted) {
          return false;
        }
        if (response.statusCode != HttpStatus.ok) {
          continue;
        }
        if (response.contentLength > VoiceVadAsset.sizeBytes) {
          continue;
        }
        final bytes = <int>[];
        final iterator = StreamIterator<List<int>>(
          response.timeout(idleTimeout),
        );
        var tooLarge = false;
        try {
          while (await guard(iterator.moveNext())) {
            if (cancelCompleter.isCompleted) {
              return false;
            }
            final chunk = iterator.current;
            if (bytes.length + chunk.length > VoiceVadAsset.sizeBytes) {
              tooLarge = true;
              break;
            }
            bytes.addAll(chunk);
            onProgress?.call(bytes.length, VoiceVadAsset.sizeBytes);
            if (shouldCancel != null && await shouldCancel()) {
              return false;
            }
          }
        } finally {
          try {
            await iterator.cancel();
          } on Object catch (_) {}
        }
        if (tooLarge) {
          continue;
        }
        if (cancelCompleter.isCompleted) {
          return false;
        }
        if (bytes.length != VoiceVadAsset.sizeBytes) {
          continue;
        }
        if (cancelCompleter.isCompleted) {
          return false;
        }
        Future<bool> installCancelled() async {
          if (cancelCompleter.isCompleted || stopped) {
            return true;
          }
          if (shouldCancel == null) {
            return false;
          }
          try {
            return await shouldCancel();
          } on Object {
            return true;
          }
        }

        final result = store.runtimeType == VoiceVadStore
            ? await guard(
                store.installBytesCancellable(bytes, installCancelled),
              )
            : await guard(store.installBytes(bytes));
        if (cancelCompleter.isCompleted || stopped) {
          return false;
        }
        if (result != null) {
          return true;
        }
      } on _DownloadCancelled {
        return false;
      } on Object catch (e) {
        debugPrint('VoiceModelDownloader: 下载 VAD 权重失败（$url）$e');
        continue;
      } finally {
        stopWatcher();
        client.close(force: true);
      }
    }
    return false;
  }

  /// 清理下载残片（取消下载时调用）。
  Future<void> cancel(VoiceModelDescriptor d) async {
    final contextTask = _cancelContext[d.key];
    if (contextTask != null) {
      // 由 cancelForTask 在串行清理队列中调用：按任务归属判断是否仍是旧任务。
      await _performCancel(
        d,
        isStale: () => _isStaleTask(d, contextTask),
      );
      return;
    }
    await _enqueueCleanup(
      d.key,
      () => _performCancel(d, isStale: () => false),
    );
  }

  /// 按任务身份清理残片：若同 key 已有新任务启动（用户取消后立即重试），
  /// 旧任务的清理必须让路，不能删掉新任务的下载进度或安装 staging。
  /// 清理与同 key 新任务启动按队列串行，避免清理中途开始下载导致文件竞争。
  ///
  /// 内部仍调用虚方法 [cancel]，兼容只覆写 [cancel] 的测试假下载器。
  Future<void> cancelForTask(
    VoiceModelDescriptor d,
    VoiceModelDownloadTask task,
  ) async {
    if (_isStaleTask(d, task)) {
      debugPrint('VoiceModelDownloader: 跳过旧任务的残片清理 ${d.key}');
      return;
    }
    await _enqueueCleanup(d.key, () async {
      if (_isStaleTask(d, task)) {
        return;
      }
      _cancelContext[d.key] = task;
      try {
        await cancel(d);
      } finally {
        if (identical(_cancelContext[d.key], task)) {
          _cancelContext.remove(d.key);
        }
      }
    });
  }

  bool _isStaleTask(VoiceModelDescriptor d, VoiceModelDownloadTask task) {
    final active = _activeTasks[d.key];
    if (active != null && !identical(active, task)) {
      return true;
    }
    final globalActive = _globalActiveTasks[d.key];
    if (globalActive == null) {
      return false;
    }
    return globalActive.any((active) => !identical(active, task));
  }

  Future<void> _enqueueCleanup(
    String key,
    Future<void> Function() action,
  ) {
    final previous = _pendingCleanup[key];
    final completer = Completer<void>();
    late final Future<void> current;
    Future<void> run() async {
      try {
        await action();
      } on Object catch (e) {
        debugPrint('VoiceModelDownloader: 清理下载残片失败 $e');
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }

    current = (previous ?? Future<void>.value())
        .then((_) => run(), onError: (_) => run())
        .whenComplete(() {
      if (identical(_pendingCleanup[key], current)) {
        _pendingCleanup.remove(key);
      }
    });
    _pendingCleanup[key] = current;
    return completer.future;
  }

  Future<void> _performCancel(
    VoiceModelDescriptor d, {
    required bool Function() isStale,
  }) async {
    if (isStale()) {
      return;
    }
    try {
      final part = await _partFile(d);
      if (isStale()) {
        return;
      }
      await _withPublishLock(part.absolute.path, () async {
        if (await part.exists() && !isStale()) {
          await part.delete();
        }
        final legacy = await _legacyPartFile(d);
        if (isStale()) {
          return;
        }
        if (await legacy.exists() && !isStale()) {
          await legacy.delete();
        }
      });
      // 每个安装任务只清理自己持有的唯一 staging 目录（在安装流程 finally
      // 内完成）；这里不能再按固定路径删除，否则跨下载器实例会误删新任务。
    } on Object catch (e) {
      debugPrint('VoiceModelDownloader: 清理下载残片失败 $e');
    }
  }
}

typedef _VoiceArchiveExtractOutcome = ({
  String? validationError,
  String? installError,
  List<Map<String, dynamic>>? entries,
});

/// 顶层包装：确保传给 `Isolate.run` 的闭包只捕获纯原始参数，不隐式捕获外部
/// 方法栈上的 `this` 或 `VoiceModelDownloadTask`（含不可跨 Isolate 传递的 Completer）。
Future<_VoiceArchiveExtractOutcome> _runVoiceArchiveExtractInIsolate({
  required String archivePath,
  required String stagingPath,
  required int expectedSizeBytes,
  required String expectedSha256,
  required String recognizerFamily,
  required Set<String> runtimeFiles,
}) =>
    Isolate.run(
      () => _extractVoiceArchiveFileInIsolate(
        archivePath: archivePath,
        stagingPath: stagingPath,
        expectedSizeBytes: expectedSizeBytes,
        expectedSha256: expectedSha256,
        recognizerFamily: recognizerFamily,
        runtimeFiles: runtimeFiles,
      ),
    );

/// 在独立后台 Isolate 中流式校验 SHA-256 并解压 tar.bz2 到 [stagingPath]。
///
/// 避免 160–228 MB 模型包在主线程同步 `readAsBytes()` / BZip2 / Tar 全内存解压
/// 导致的 500–900 MB OOM 峰值与 15–40 秒 UI 卡死（ANR）。
Future<_VoiceArchiveExtractOutcome> _extractVoiceArchiveFileInIsolate({
  required String archivePath,
  required String stagingPath,
  required int expectedSizeBytes,
  required String expectedSha256,
  required String recognizerFamily,
  required Set<String> runtimeFiles,
}) async {
  final archiveFile = File(archivePath);
  final tmpTarPath = p.join(stagingPath, '.extract.tar.tmp');
  try {
    final size = await archiveFile.length();
    if (size != expectedSizeBytes) {
      return (
        validationError: '模型包大小或摘要不匹配',
        installError: null,
        entries: null,
      );
    }
    final digest = await sha256.bind(archiveFile.openRead()).first;
    if (digest.toString() != expectedSha256) {
      return (
        validationError: '模型包大小或摘要不匹配',
        installError: null,
        entries: null,
      );
    }

    // 1. 流式 BZip2 解压到临时 .tar 文件，不在堆上保留数百 MB 的 tar 字节数组。
    try {
      final bz2Input = InputFileStream(archivePath);
      final tarOutput = OutputFileStream(tmpTarPath);
      try {
        BZip2Decoder().decodeBuffer(bz2Input, output: tarOutput);
      } finally {
        await tarOutput.close();
        await bz2Input.close();
      }
    } on Object catch (e) {
      return (
        validationError: '模型包解压失败：$e',
        installError: null,
        entries: null,
      );
    }

    // 2. 流式遍历 .tar 条目，按白名单过滤后逐文件写盘并流式算摘要。
    final tarInput = InputFileStream(tmpTarPath);
    try {
      final Archive archive;
      try {
        archive = TarDecoder().decodeBuffer(tarInput);
      } on Object catch (e) {
        return (
          validationError: '模型包解压失败：$e',
          installError: null,
          entries: null,
        );
      }

      final picked = <ArchiveFile>[];
      final pickedNames = <String>{};
      for (final f in archive.files) {
        if (!f.isFile) {
          continue;
        }
        final base = p.posix.basename(f.name);
        if (!runtimeFiles.contains(base)) {
          continue;
        }
        if (f.name.contains('..') || f.name.startsWith('/')) {
          return (
            validationError: '模型包路径非法',
            installError: null,
            entries: null,
          );
        }
        picked.add(f);
        pickedNames.add(base);
      }
      if (picked.isEmpty) {
        return (
          validationError: '模型包没有可用文件',
          installError: null,
          entries: null,
        );
      }
      if (!VoiceModelDownloader._hasRequiredRuntimeFiles(
        recognizerFamily,
        pickedNames,
      )) {
        return (
          validationError: '模型包缺少必需文件',
          installError: null,
          entries: null,
        );
      }

      final entries = <Map<String, dynamic>>[];
      for (final f in picked) {
        final name = p.posix.basename(f.name);
        final outPath = p.join(stagingPath, name);
        final outStream = OutputFileStream(outPath);
        try {
          f.writeContent(outStream);
        } finally {
          await outStream.close();
        }
        final outFile = File(outPath);
        final fileBytes = await outFile.length();
        final fileDigest = await sha256.bind(outFile.openRead()).first;
        entries.add(<String, dynamic>{
          'name': name,
          'bytes': fileBytes,
          'sha256': fileDigest.toString(),
        });
      }
      return (
        validationError: null,
        installError: null,
        entries: entries,
      );
    } finally {
      await tarInput.close();
    }
  } on Object catch (e) {
    return (
      validationError: null,
      installError: e.toString(),
      entries: null,
    );
  } finally {
    try {
      final tmpTar = File(tmpTarPath);
      if (await tmpTar.exists()) {
        await tmpTar.delete();
      }
    } on Object catch (_) {}
  }
}
