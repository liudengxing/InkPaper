import 'package:flutter/services.dart';

/// Obsidian vault 目录会话失败的类别。
///
/// 页面按类别给不同反馈：取消不是错误（`pickVault` 返回 null）；授权失效要重新
/// 选择目录并授权，不再自动重试；超限与磁盘不足要说明具体原因；读取失败可以
/// 原地重试；`unavailable` 只出现在非 Android 环境或测试里。
enum ObsidianVaultFailure {
  /// 授权被回收或提供方只给了临时授权。
  permission,

  /// 读取或复制来源目录失败。
  read,

  /// 上一次目录选择还没结束。
  busy,

  /// 会话已被释放或不存在。
  session,

  /// 扫描或复制的数量、字节、层级超过预算。
  limit,

  /// 设备可用空间不足。
  disk,

  /// 当前环境没有这个通道（桌面、测试或插件未注册）。
  unavailable,
}

/// 目录会话异常，页面按 [failure] 选择提示文案。
class ObsidianVaultException implements Exception {
  const ObsidianVaultException(
    this.failure,
    this.message, {
    this.code,
  });

  final ObsidianVaultFailure failure;
  final String message;

  /// 平台返回的原始错误码，便于诊断。
  final String? code;

  @override
  String toString() => 'ObsidianVaultException($failure, $message, $code)';
}

/// 一次目录会话的快照信息。
///
/// [scannedNotes] / [scannedImages] 是原生在快照里复制成功的**文件**数量，不是
/// 去重后的可导入条数；重复、缺图和重复路径要等解析与查重（A/B 契约）之后才有
/// 结论，页面不能把这里的数字直接当成「将导入多少条」。
class ObsidianVaultSnapshot {
  const ObsidianVaultSnapshot({
    required this.sessionId,
    required this.localRootPath,
    this.persisted = false,
    this.scannedNotes = 0,
    this.scannedImages = 0,
    this.skippedFiles = 0,
    this.copiedBytes = 0,
  });

  /// 会话 ID，刷新与释放都用它。
  final String sessionId;

  /// 应用私有暂存区里的快照根目录。
  final String localRootPath;

  /// 是否拿到了持久授权。false 表示本次可用，但刷新或重新进入要重新选择。
  final bool persisted;

  /// 复制进快照的 Markdown 份数。
  final int scannedNotes;

  /// 复制进快照的图片份数。
  final int scannedImages;

  /// 按扩展名或隐藏文件规则忽略掉的文件数（Canvas、PDF、插件脚本等）。
  final int skippedFiles;

  /// 实际写入快照的字节数。
  final int copiedBytes;
}

/// 目录会话能力。
///
/// 页面只依赖这个接口：真机走 [ObsidianVaultDirectoryService]，测试注入假实现，
/// 不用把平台通道塞进 widget 测试。
abstract class ObsidianVaultSessionService {
  /// 选择 vault 目录并等待完整快照；用户取消返回 null。
  Future<ObsidianVaultSnapshot?> pickVault();

  /// 从同一授权树重新生成快照，返回新的根目录。
  Future<ObsidianVaultSnapshot> refreshVault(String sessionId);

  /// 释放会话暂存目录。重复释放安全。
  Future<void> releaseVault(String sessionId);
}

/// Android 文档树会话的 Dart 端。
///
/// 与原生 `com.didichou.inkpaper/obsidian_import` 通道对齐：
/// - `pickVault` → `{sessionId, localRootPath, persisted, scannedNotes, ...}` 或 null；
/// - `refreshVault(sessionId)` → 同结构；
/// - `releaseVault(sessionId)` → 任意返回值。
///
/// 通道、暂存根与错误码都独立于 flomo：后者是 HTML 导入、有 `notFoundHtml`
/// 语义，两者不能共用。
class ObsidianVaultDirectoryService implements ObsidianVaultSessionService {
  ObsidianVaultDirectoryService({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.didichou.inkpaper/obsidian_import';

  /// 与原生 `ObsidianImportErrors` 一一对应的错误码。
  static const String codePick = 'OBS_PICK';
  static const String codePermission = 'OBS_PERMISSION';
  static const String codeRead = 'OBS_READ';
  static const String codeBusy = 'OBS_BUSY';
  static const String codeSession = 'OBS_SESSION';
  static const String codeLimit = 'OBS_LIMIT';
  static const String codeDisk = 'OBS_DISK';

  final MethodChannel _channel;

  @override
  Future<ObsidianVaultSnapshot?> pickVault() async {
    final result = await _invokeMap('pickVault');
    if (result == null) {
      return null;
    }
    return _toSnapshot(result);
  }

  @override
  Future<ObsidianVaultSnapshot> refreshVault(String sessionId) async {
    final result = await _invokeMap(
      'refreshVault',
      <String, Object?>{'sessionId': sessionId},
    );
    if (result == null) {
      throw const ObsidianVaultException(
        ObsidianVaultFailure.session,
        '刷新失败：原生端没有返回新快照',
      );
    }
    return _toSnapshot(result);
  }

  @override
  Future<void> releaseVault(String sessionId) async {
    try {
      await _channel.invokeMethod<Object?>(
        'releaseVault',
        <String, Object?>{'sessionId': sessionId},
      );
    } on MissingPluginException {
      // 非 Android 环境没有这个通道，释放是空操作。
    } on PlatformException catch (error) {
      // 会话已经不在了等同于释放成功；其它失败交给下次启动的清理兜底。
      if (error.code != codeSession) {
        throw _mapError(error);
      }
    }
  }

  Future<Map<String, Object?>?> _invokeMap(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(method, arguments);
      if (raw == null) {
        return null;
      }
      if (raw is Map) {
        return <String, Object?>{
          for (final entry in raw.entries) '${entry.key}': entry.value,
        };
      }
      throw ObsidianVaultException(
        ObsidianVaultFailure.read,
        '原生返回的数据格式不正确：$raw',
      );
    } on MissingPluginException {
      throw const ObsidianVaultException(
        ObsidianVaultFailure.unavailable,
        '当前环境不支持 Obsidian 目录授权读取',
        code: 'MISSING_PLUGIN',
      );
    } on PlatformException catch (error) {
      throw _mapError(error);
    }
  }

  ObsidianVaultSnapshot _toSnapshot(Map<String, Object?> map) {
    final sessionId = map['sessionId'];
    final root = map['localRootPath'];
    if (sessionId is! String ||
        sessionId.isEmpty ||
        root is! String ||
        root.isEmpty) {
      throw const ObsidianVaultException(
        ObsidianVaultFailure.read,
        '原生返回的会话信息不完整',
      );
    }
    return ObsidianVaultSnapshot(
      sessionId: sessionId,
      localRootPath: root,
      persisted: map['persisted'] == true,
      scannedNotes: _intOf(map['scannedNotes']),
      scannedImages: _intOf(map['scannedImages']),
      skippedFiles: _intOf(map['skippedFiles']),
      copiedBytes: _intOf(map['copiedBytes']),
    );
  }

  ObsidianVaultException _mapError(PlatformException error) {
    final code = error.code;
    final message = error.message ?? '目录操作失败';
    switch (code) {
      case codePermission:
        return ObsidianVaultException(
          ObsidianVaultFailure.permission,
          message,
          code: code,
        );
      case codeBusy:
        return ObsidianVaultException(
          ObsidianVaultFailure.busy,
          message,
          code: code,
        );
      case codeSession:
        return ObsidianVaultException(
          ObsidianVaultFailure.session,
          message,
          code: code,
        );
      case codeLimit:
        return ObsidianVaultException(
          ObsidianVaultFailure.limit,
          message,
          code: code,
        );
      case codeDisk:
        return ObsidianVaultException(
          ObsidianVaultFailure.disk,
          message,
          code: code,
        );
      case codePick:
      case 'MISSING_PLUGIN':
        return ObsidianVaultException(
          ObsidianVaultFailure.unavailable,
          message,
          code: code,
        );
      default:
        return ObsidianVaultException(
          ObsidianVaultFailure.read,
          message,
          code: code,
        );
    }
  }

  static int _intOf(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? 0;
    }
    return 0;
  }
}
