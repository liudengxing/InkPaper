// WP-05 剪贴板图片粘贴。
//
// 对外接口摘要：
//
// 纯函数（无 IO，可直接单测）：
// - [stableHashHex]：字节内容的 FNV-1a 32 位稳定摘要（十六进制，8 位）。
// - [buildImageFileName]：生成 `img_<毫秒时间戳>_<6位hash>.png`。
// - [normalizeFileUri]：把本地路径转成正文里的 `file://` 引用（保持原生分隔符，
//   不做 URL 编码，与既有 `desktop_editor_pane.dart` / `webdav_folder_sync.dart`
//   的路径规则兼容，详见文件末尾「路径规则说明」）。
// - [localPathFromFileRef]：把正文里的 `file://...` 引用还原成本地路径。
// - [buildImageMarkdown]：生成 `![alt](file://...)` 图片语法。
// - [buildAttachmentMarkdown]：生成 `[📎 文件名](file://...)` 附件语法。
//
// 可注入适配器：
// - [DesktopClipboardAdapter]：剪贴板图片读写抽象；测试可注入 fake。
// - [PasteboardClipboardAdapter]：默认实现，桥接 pasteboard 0.6.2。
//
// 服务：
// - [DesktopClipboardService]：读取剪贴板图片 → 落盘 images 目录 → 返回 Markdown。
//   目录解析器可注入，默认走 [getAppImagesDirectory]。

import 'dart:io';
import 'dart:typed_data';

import 'package:inkpaper/platform/app_storage.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;

// ── 纯函数：摘要、文件名、路径规范化、Markdown 语法 ──────────────────────────

/// FNV-1a 32 位初始值与质数（不引入 crypto 依赖，字节顺序确定则摘要确定）。
const int _fnvOffsetBasis = 2166136261;
const int _fnvPrime = 16777619;
const int _mask32 = 0xFFFFFFFF;

/// 字节内容的稳定十六进制摘要（8 位，小写）。空字节得到固定值。
String stableHashHex(Uint8List bytes) {
  var hash = _fnvOffsetBasis;
  for (final byte in bytes) {
    hash = (hash ^ byte) * _fnvPrime & _mask32;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// 生成图片落盘文件名：`img_<毫秒时间戳>_<6位内容hash>.png`。
///
/// 同一批截图在同一毫秒内落盘时，内容不同则 hash 不同，文件名不会互相覆盖；
/// 调用方仍应配合目录去重逻辑使用（见 `desktop_media_import.dart`）。
String buildImageFileName(Uint8List bytes, int timestampMs) {
  final hash = stableHashHex(bytes).substring(0, 6);
  return 'img_${timestampMs}_$hash.png';
}

/// 把本地文件路径规范化为正文引用。
///
/// 规则（与既有代码保持兼容，依据见文件末尾说明）：
/// * 已经是 `file://` 引用则原样返回；
/// * 否则前缀 `file://` 后直接拼接本地绝对路径，分隔符保持原生（Windows 为反斜杠），
///   **不做百分号编码**——既有渲染层用 `File(ref.replaceFirst('file://', ''))`
///   直接取文件，WebDAV 同步层用子串剥离 `file://` 解析，编码后反而会读不到文件。
String normalizeFileUri(String osPath) {
  if (osPath.isEmpty) {
    return osPath;
  }
  if (osPath.startsWith('file://')) {
    return osPath;
  }
  return 'file://$osPath';
}

/// 把正文里的 `file://...` 引用还原为本地路径（剥离 `file://` 与末尾 Markdown 括号）。
///
/// 与 `webdav_folder_sync.dart` 的 `localPathFromFileRef` 保持同一套子串规则，
/// 不做 URL 解码，避免把既有路径里的合法字符解坏。
String localPathFromFileRef(String ref) {
  var path = ref.trim();
  if (path.startsWith('file://')) {
    path = path.substring('file://'.length);
  }
  if (path.endsWith(')')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

/// 生成 Markdown 图片语法 `![alt](file://...)`。
String buildImageMarkdown(String osPath, {String alt = '图片'}) {
  return '![$alt](${normalizeFileUri(osPath)})';
}

/// 生成 Markdown 附件语法 `[📎 文件名](file://...)`。
String buildAttachmentMarkdown(String displayName, String osPath) {
  return '[📎 $displayName](${normalizeFileUri(osPath)})';
}

// ── 可注入适配器 ────────────────────────────────────────────────────────────

/// 剪贴板图片读写抽象。
///
/// 真实实现走 pasteboard；测试注入 fake 返回内存字节，不触碰系统剪贴板。
abstract class DesktopClipboardAdapter {
  /// 读取剪贴板中的图片字节；没有图片或读取失败返回 `null`。
  Future<Uint8List?> readImageBytes();

  /// 把图片字节写入系统剪贴板（灯箱「复制图片」使用）。
  Future<void> writeImageBytes(Uint8List? bytes);
}

/// 默认适配器：桥接 pasteboard 0.6.2。
///
/// pasteboard 在 Windows 上会把图片落到临时文件再读入字节并删除该临时文件，
/// 因此同一份剪贴板图片只适合读取一次——上层服务做了内存缓存（见
/// [DesktopClipboardService]）。
class PasteboardClipboardAdapter implements DesktopClipboardAdapter {
  const PasteboardClipboardAdapter();

  @override
  Future<Uint8List?> readImageBytes() => Pasteboard.image;

  @override
  Future<void> writeImageBytes(Uint8List? bytes) =>
      Pasteboard.writeImage(bytes);
}

// ── 服务 ────────────────────────────────────────────────────────────────────

/// 桌面剪贴板图片服务：判断剪贴板是否有图片、读取并落盘、回写图片到剪贴板。
///
/// 本类不依赖 `AppProvider` 或 shell 私有状态；目录与剪贴板 IO 均可注入，
/// 便于单测。真实接入点由主控在 `desktop_editor_pane.dart` 的粘贴拦截处调用。
class DesktopClipboardService {
  DesktopClipboardService({
    DesktopClipboardAdapter? adapter,
    Future<Directory> Function()? imagesDirResolver,
  })  : _adapter = adapter ?? const PasteboardClipboardAdapter(),
        _imagesDirResolver = imagesDirResolver ?? getAppImagesDirectory;

  final DesktopClipboardAdapter _adapter;
  final Future<Directory> Function() _imagesDirResolver;

  /// 首次读取后的内存缓存：Windows 上 pasteboard 读完即删临时图，重复读取会丢图。
  /// 只缓存「确实读到图片」的结果；落盘后立刻清空，下一次粘贴重新读剪贴板，
  /// 避免首次粘贴纯文本（无图）后把 null 永久缓存住。
  Uint8List? _cachedImage;

  /// 读取剪贴板图片字节；无图片返回 `null`。有图时在同一次粘贴流程内复用缓存。
  Future<Uint8List?> readImageBytes() async {
    final cached = _cachedImage;
    if (cached != null) {
      return cached;
    }
    final bytes = await _adapter.readImageBytes();
    _cachedImage = (bytes != null && bytes.isNotEmpty) ? bytes : null;
    return _cachedImage;
  }

  /// 剪贴板当前是否含有图片。
  Future<bool> hasImage() async {
    final bytes = await readImageBytes();
    return bytes != null && bytes.isNotEmpty;
  }

  /// 读取剪贴板图片并落盘到图片目录，返回 Markdown 图片语法；无图片返回 `null`。
  ///
  /// [altText] 为图片链接文字（正文显示用），默认「图片」。
  Future<String?> readAndPersistClipboardImage({String altText = '图片'}) async {
    final bytes = await readImageBytes();
    // 落盘（或确认无图）后释放缓存：下一次粘贴要重新读取系统剪贴板。
    _cachedImage = null;
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    final imagesDir = await _imagesDirResolver();
    final fileName = buildImageFileName(
      bytes,
      DateTime.now().millisecondsSinceEpoch,
    );
    final destPath = p.join(imagesDir.path, fileName);
    await File(destPath).writeAsBytes(bytes, flush: true);
    return buildImageMarkdown(destPath, alt: altText);
  }

  /// 把图片字节复制到系统剪贴板（灯箱「复制图片」使用）。
  Future<void> copyImageToClipboard(Uint8List bytes) =>
      _adapter.writeImageBytes(bytes);
}

// ── 路径规则说明（与既有代码对齐的依据）──────────────────────────────────────
//
// 1. `desktop_editor_pane.dart` 的 `_pickImages` / `_pickAttachments` 现有写法：
//    `![图片](file://$dest)` / `[📎 ${file.name}](file://$dest)`，其中 `$dest`
//    是 `p.join` 得到的原生绝对路径（Windows 保留反斜杠），未做 URL 编码。
// 2. `simple_memo_content.dart` 渲染本地图片时：
//    `Image.file(File(imagePath.replaceFirst('file://', '')))`，直接拿子串构造
//    `File`——百分号编码会导致 File 路径读不到文件。
// 3. `webdav_folder_sync.dart` 的 `extractLocalFileRefs` 用正则
//    `file://[^\s)]+` 抽取引用，`localPathFromFileRef` 只剥离 `file://` 前缀与
//    末尾 `)`，不做解码。因此正文引用里不能出现空白字符。
//
// 结论：本模块生成的 `file://` 引用保持原生路径、不编码；文件名（落盘侧）由
// 导入逻辑做非法字符与空白替换，保证引用子串不含空格与 `)`。
