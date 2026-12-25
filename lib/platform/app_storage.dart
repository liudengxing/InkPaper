import 'dart:io';

import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 应用私有数据根目录（图片、附件、备份默认落点）。
///
/// - Android/iOS：保持原来的 `getApplicationDocumentsDirectory()`（应用私有
///   目录），行为不变。
/// - 桌面端（Windows）：使用 `getApplicationSupportDirectory()`，即
///   `%APPDATA%\com.didichou\inkpaper`，不往用户的「文档」目录里散落文件。
Future<Directory> getAppDataDirectory() async {
  if (PlatformCapabilities.isDesktop) {
    final support = await getApplicationSupportDirectory();
    if (!await support.exists()) {
      await support.create(recursive: true);
    }
    return support;
  }
  return getApplicationDocumentsDirectory();
}

/// 应用私有图片目录（`<数据根目录>/images`），不存在时立即创建。
Future<Directory> getAppImagesDirectory() async {
  final root = await getAppDataDirectory();
  final dir = Directory(p.join(root.path, 'images'));
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dir;
}
