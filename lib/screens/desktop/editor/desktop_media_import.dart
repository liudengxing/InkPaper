// WP-05 文件拖拽导入的纯逻辑层：分类、去重、落盘拷贝、插入文本生成。
//
// 本文件不依赖 Flutter Widget / Provider / 平台通道，全部 IO 经可注入接口，
// 分类与文本生成是纯 Dart，可直接单测。
//
// 对外接口摘要：
//
// 数据类型：
// - [MediaSourceFile]：一个待导入的拖拽文件（原始路径 + 显示名）。
// - [MediaImportKind]：image / attachment / markdown 三类。
// - [PlacedMediaFile]：一个已落盘文件（来源、落点路径、正文 Markdown 片段）。
// - [MediaImportPlan]：分发结果；[MediaImportPlan.insertionMarkdown] 为可直接
//   插入正文的拼接文本（图片与附件按拖拽顺序逐行生成；`.md` 不在其中）。
//
// IO 抽象：
// - [MediaImportIO]：存在性判断 + 文件拷贝；测试可注入 fake。
// - [FileSystemMediaImportIO]：dart:io 默认实现。
//
// 纯函数 / 流程：
// - [isImageFileName] / [isMarkdownFileName] / [classifyFileName]。
// - [sanitizeStorageName]：落盘文件名去非法字符与空白。
// - [resolveDuplicateDestPath]：同名已存在时追加 `_1`、`_2`…。
// - [planImport]：分类 → 落点去重 → 拷贝落盘 → 组装结果。
// - [defaultAttachmentsDirectory]：附件目录默认解析（`<数据根>/attachments`）。

import 'dart:io';

import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/desktop_clipboard_service.dart';
import 'package:path/path.dart' as p;

/// 可识别的图片扩展名（小写，不含点）。
const Set<String> kDesktopImageExtensions = <String>{
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'bmp',
};

/// 可识别的 Markdown 扩展名（小写，不含点）。
const Set<String> kDesktopMarkdownExtensions = <String>{'md', 'markdown'};

/// 待导入的拖拽文件（与 desktop_drop 的 DropItem 解耦）。
class MediaSourceFile {
  const MediaSourceFile({required this.path, required this.name});

  /// 原始绝对路径。
  final String path;

  /// 显示名（链接文字用）；缺省时由调用方用路径basename兜底。
  final String name;
}

/// 拖拽分发的三类结果。
enum MediaImportKind { image, attachment, markdown }

/// 一个已落盘的导入文件。
class PlacedMediaFile {
  const PlacedMediaFile({
    required this.kind,
    required this.sourcePath,
    required this.displayName,
    required this.destPath,
    required this.markdown,
  });

  final MediaImportKind kind;
  final String sourcePath;
  final String displayName;

  /// 落盘后的绝对路径。
  final String destPath;

  /// 可直接插入正文的 Markdown 片段（单行）。
  final String markdown;
}

/// 一次拖拽的分发结果。
class MediaImportPlan {
  const MediaImportPlan({
    required this.placed,
    required this.markdowns,
  });

  /// 已拷入 images/ 或 attachments/ 的文件（图片在前按拖拽顺序，附件在后按拖拽顺序）。
  final List<PlacedMediaFile> placed;

  /// 未自动拷入的 `.md` 文件，交由宿主询问「插入当前笔记 / 导入为新笔记」。
  final List<MediaSourceFile> markdowns;

  /// 图片与附件的插入文本，逐行拼接；没有可落盘文件时为空串。
  String get insertionMarkdown =>
      placed.map((PlacedMediaFile f) => f.markdown).join('\n');
}

/// 文件系统 IO 抽象。
abstract class MediaImportIO {
  /// 路径是否已存在（用于落点去重）。
  bool exists(String path);

  /// 把 [source] 拷贝到 [dest]（父目录由调用方保证存在）。
  Future<void> copyFile({required String source, required String dest});
}

/// dart:io 默认 IO 实现。
class FileSystemMediaImportIO implements MediaImportIO {
  const FileSystemMediaImportIO();

  @override
  bool exists(String path) => File(path).existsSync();

  @override
  Future<void> copyFile({required String source, required String dest}) =>
      File(source).copy(dest);
}

/// 判断文件名是否为图片。
bool isImageFileName(String name) =>
    kDesktopImageExtensions.contains(_extensionOf(name));

/// 判断文件名是否为 Markdown 文档。
bool isMarkdownFileName(String name) =>
    kDesktopMarkdownExtensions.contains(_extensionOf(name));

/// 按扩展名分类；图片 → [MediaImportKind.image]，Markdown → [MediaImportKind.markdown]，
/// 其余一律按附件处理。
MediaImportKind classifyFileName(String name) {
  if (isImageFileName(name)) {
    return MediaImportKind.image;
  }
  if (isMarkdownFileName(name)) {
    return MediaImportKind.markdown;
  }
  return MediaImportKind.attachment;
}

/// 落盘文件名清洗：去掉文件系统非法字符与空白（空格/中文全角空格等），
/// 避免 `file://` 引用被 WebDAV 正则在空白处截断；中文与点号保留。
String sanitizeStorageName(String name) {
  var cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|\s]'), '_');
  // 折叠连续下划线，避免清洗后出现 `foo__bar` 这类重名段。
  cleaned = cleaned.replaceAll(RegExp('_+'), '_');
  return cleaned;
}

/// 解析不重名的落点路径：若 [directory]/[fileName] 已存在，依次追加
/// `_1`、`_2`…（扩展名前）。存在性判断经 [exists] 注入，便于单测。
String resolveDuplicateDestPath({
  required String directory,
  required String fileName,
  required bool Function(String path) exists,
}) {
  final ext = p.extension(fileName);
  final base = ext.isEmpty ? fileName : p.basenameWithoutExtension(fileName);
  var candidate = p.join(directory, fileName);
  if (!exists(candidate)) {
    return candidate;
  }
  var counter = 1;
  while (true) {
    final nextName = ext.isEmpty ? '${base}_$counter' : '${base}_$counter$ext';
    candidate = p.join(directory, nextName);
    if (!exists(candidate)) {
      return candidate;
    }
    counter++;
  }
}

/// 附件目录默认解析：`<数据根目录>/attachments`，不存在时创建。
Future<Directory> defaultAttachmentsDirectory() async {
  final root = await getAppDataDirectory();
  final dir = Directory(p.join(root.path, 'attachments'));
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dir;
}

/// 执行一次拖拽分发：分类 → 落点去重 → 拷贝落盘 → 组装结果。
///
/// [io] 默认走 dart:io；测试注入 fake 可避免真实文件拷贝。
/// [imagesDir] / [attachmentsDir] 由调用方提供（默认解析器在 drop zone 层组装）。
Future<MediaImportPlan> planImport({
  required List<MediaSourceFile> sources,
  required Directory imagesDir,
  required Directory attachmentsDir,
  MediaImportIO io = const FileSystemMediaImportIO(),
}) async {
  final placed = <PlacedMediaFile>[];
  final markdowns = <MediaSourceFile>[];

  for (final source in sources) {
    final kind = classifyFileName(source.name);
    switch (kind) {
      case MediaImportKind.markdown:
        markdowns.add(source);
      case MediaImportKind.image:
        final dest = resolveDuplicateDestPath(
          directory: imagesDir.path,
          fileName: sanitizeStorageName(source.name),
          exists: io.exists,
        );
        await io.copyFile(source: source.path, dest: dest);
        placed.add(
          PlacedMediaFile(
            kind: kind,
            sourcePath: source.path,
            displayName: source.name,
            destPath: dest,
            markdown: buildImageMarkdown(dest),
          ),
        );
      case MediaImportKind.attachment:
        final dest = resolveDuplicateDestPath(
          directory: attachmentsDir.path,
          fileName: sanitizeStorageName(source.name),
          exists: io.exists,
        );
        await io.copyFile(source: source.path, dest: dest);
        placed.add(
          PlacedMediaFile(
            kind: kind,
            sourcePath: source.path,
            displayName: source.name,
            destPath: dest,
            markdown: buildAttachmentMarkdown(source.name, dest),
          ),
        );
    }
  }

  return MediaImportPlan(placed: placed, markdowns: markdowns);
}

String _extensionOf(String name) {
  final ext = p.extension(name);
  if (ext.isEmpty) {
    return '';
  }
  return ext.substring(1).toLowerCase();
}
