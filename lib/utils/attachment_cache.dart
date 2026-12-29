import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:path/path.dart' as p;

/// 笔记附件的本地只读索引。
///
/// 正文里始终保留服务端路径（`/file/attachments/...`），渲染时按同一套
/// sha1 命名规则（[localFileNameForAttachment]）去 `<documents>/images/`
/// 找本地副本：有本地文件就读本地，没有才走网络。
///
/// flomo 导入写入的 `images/...` 相对路径也在同一目录直接读取，`pathFor`、
/// 缩略图与全屏查看器因此共用同一个正式文件，无需改写已导入的正文。
class AttachmentCache {
  AttachmentCache._();

  static final AttachmentCache instance = AttachmentCache._();

  String? _imagesDirPath;
  String? _normalizedImagesDirPath;
  Future<void>? _prepareFuture;

  /// 远程路径 → 本地绝对路径；空字符串表示「查过了，本机没有副本」。
  ///
  /// 结果会被记住，避免列表滚动时反复做文件 IO；下载/清理之后再
  /// 调 [invalidate] 让下一次查询重新落盘。
  final Map<String, String> _resolved = <String, String>{};

  /// 预热缓存目录。可重复调用，失败时下次会重试。
  Future<void> prepare() async {
    if (_imagesDirPath != null) {
      return;
    }
    final pending = _prepareFuture;
    if (pending != null) {
      await pending;
      return;
    }

    final future = _loadImagesDir();
    _prepareFuture = future;
    await future;
    if (_imagesDirPath == null) {
      // 目录拿不到（如插件未初始化）时允许下次重试。
      _prepareFuture = null;
    }
  }

  Future<void> _loadImagesDir() async {
    try {
      final appDir = await getAppDataDirectory();
      _imagesDirPath = '${appDir.path}/images';
      _normalizedImagesDirPath = p.normalize(_imagesDirPath!);
    } on Object catch (e) {
      debugPrint('附件缓存目录不可用: $e');
    }
  }

  /// 查询远程附件副本或导入笔记的 images/ 相对路径；目录未预热时返回 null。
  File? fileFor(String remotePath) {
    final dir = _imagesDirPath;
    if (dir == null || remotePath.isEmpty) {
      return null;
    }
    // flomo 导入的正文保留相对路径，文件已复制进正式 images 目录。
    // 仅缓存命中的本地文件，未命中不写负缓存，导入完成后可立即命中。
    if (remotePath.startsWith('images/')) {
      final cached = _resolved[remotePath];
      if (cached != null && cached.isNotEmpty) {
        return File(cached);
      }
      final root = _normalizedImagesDirPath ?? p.normalize(dir);
      final localPath = p.normalize(p.join(root, remotePath.substring(7)));
      if (!p.isWithin(root, localPath)) {
        return null;
      }
      final file = File(localPath);
      if (!file.existsSync()) {
        return null;
      }
      _resolved[remotePath] = localPath;
      return file;
    }
    if (!isRemoteAttachmentPath(remotePath)) {
      return null;
    }

    final resolved = _resolved[remotePath];
    if (resolved != null) {
      return resolved.isEmpty ? null : File(resolved);
    }

    final path = '$dir/${localFileNameForAttachment(remotePath)}';
    final exists = File(path).existsSync();
    _resolved[remotePath] = exists ? path : '';
    return exists ? File(path) : null;
  }

  /// 本机缓存的绝对路径，找不到返回 null（[fileFor] 的字符串版本）。
  String? pathFor(String remotePath) => fileFor(remotePath)?.path;

  /// 缓存内容发生变化（下载完成 / 清理孤儿）后调用。
  void invalidate() => _resolved.clear();

  /// 仅测试用：直接指定 images 目录，跳过 path_provider。
  @visibleForTesting
  void debugSetImagesDir(String? path) {
    _imagesDirPath = path;
    _prepareFuture = null;
    _resolved.clear();
  }
}
