// WP-05 剪贴板图片粘贴。
//
// 对外接口摘要：
//
// 纯函数（无 IO，可直接单测）：
// - [stableHashHex]：字节内容的 FNV-1a 32 位稳定摘要（十六进制，8 位）。
// - [buildImageFileName]：生成 `img_<毫秒时间戳>_<6位hash>.png`。
// - [normalizeFileUri]：把本地路径转成正文里的标准 `file:///` URI（RFC 8089，
//   基于 `toLocalFileUri` 百分号编码，详见文件末尾「路径规则说明」）。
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
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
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

/// 判断字节流是否为 Windows BMP 位图（`BM` 魔数）。
bool isBmpImageBytes(Uint8List bytes) =>
    bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D;

({Uint8List bytes, String hash}) _prepareClipboardImagePayload(
  Uint8List rawBytes,
) {
  var output = rawBytes;
  if (isBmpImageBytes(rawBytes)) {
    final decoded = img.decodeBmp(rawBytes);
    if (decoded != null) {
      output = Uint8List.fromList(img.encodePng(decoded));
    }
  }
  return (bytes: output, hash: stableHashHex(output));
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
/// 统一走 [toLocalFileUri] 产出 RFC 8089 标准 `file:///` URI（Windows 为
/// `file:///C:/...`、正斜杠分隔，空格与非 ASCII 字符百分号编码）；若传入旧
/// `file://C:\...` 引用，也会先还原再规范化。
String normalizeFileUri(String osPath) {
  if (osPath.isEmpty) {
    return osPath;
  }
  return toLocalFileUri(osPath);
}

/// 把正文里的 `file://...` 引用还原为本地路径（兼容旧 `file://C:\...` 与标准 URI）。
String localPathFromFileRef(String ref) {
  return localPathFromFileUri(ref.trim());
}

String _escapeMarkdownLabel(String label) =>
    label.replaceAll('[', r'\[').replaceAll(']', r'\]');

/// 生成 Markdown 图片语法 `![alt](file://...)`。
String buildImageMarkdown(String osPath, {String alt = '图片'}) {
  return '![${_escapeMarkdownLabel(alt)}](${normalizeFileUri(osPath)})';
}

/// 生成 Markdown 附件语法 `[📎 文件名](file://...)`。
String buildAttachmentMarkdown(String displayName, String osPath) {
  return '[📎 ${_escapeMarkdownLabel(displayName)}](${normalizeFileUri(osPath)})';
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
    Duration cacheTtl = const Duration(seconds: 5),
    DateTime Function()? clock,
  })  : _adapter = adapter ?? const PasteboardClipboardAdapter(),
        _imagesDirResolver = imagesDirResolver ?? getAppImagesDirectory,
        _cacheTtl = cacheTtl,
        _clock = clock ?? DateTime.now;

  final DesktopClipboardAdapter _adapter;
  final Future<Directory> Function() _imagesDirResolver;
  final Duration _cacheTtl;
  final DateTime Function() _clock;

  /// 首次读取后的短时内存缓存：Windows 上 pasteboard 读完即删临时图，同一次
  /// `hasImage() → readAndPersistClipboardImage()` 复用同一份字节；超过
  /// `_cacheTtl` 自动失效，避免未完成粘贴时把数十 MB 位图长期钉在内存里。
  Uint8List? _cachedImage;
  DateTime? _cachedImageAt;

  /// 主动清空剪贴板图片内存缓存。
  void clearCache() {
    _cachedImage = null;
    _cachedImageAt = null;
  }

  /// 读取剪贴板图片字节；无图片返回 `null`。有图时在同一次粘贴流程内复用缓存。
  Future<Uint8List?> readImageBytes() async {
    final cached = _cachedImage;
    final cachedAt = _cachedImageAt;
    if (cached != null &&
        cachedAt != null &&
        _clock().difference(cachedAt) < _cacheTtl) {
      return cached;
    }
    clearCache();
    final bytes = await _adapter.readImageBytes();
    if (bytes != null && bytes.isNotEmpty) {
      _cachedImage = bytes;
      _cachedImageAt = _clock();
    }
    return _cachedImage;
  }

  /// 剪贴板当前是否含有图片。
  Future<bool> hasImage() async {
    final bytes = await readImageBytes();
    return bytes != null && bytes.isNotEmpty;
  }

  /// 读取剪贴板图片并落盘到图片目录，返回 Markdown 图片语法；无图片返回 `null`。
  ///
  /// Windows `pasteboard` 返回原始 BMP（单张截图可达 15–33MB）：此处在后台
  /// Isolate 转码为真正的 PNG 并计算摘要，既不阻塞 UI 又把体积压缩 10 倍以上。
  /// [altText] 为图片链接文字（正文显示用），默认「图片」。
  Future<String?> readAndPersistClipboardImage({String altText = '图片'}) async {
    final bytes = await readImageBytes();
    // 落盘（或确认无图）后释放缓存：下一次粘贴要重新读取系统剪贴板。
    clearCache();
    if (bytes == null || bytes.isEmpty) {
      return null;
    }
    final prepared = isBmpImageBytes(bytes) || bytes.length > 256 * 1024
        ? await Isolate.run(() => _prepareClipboardImagePayload(bytes))
        : (bytes: bytes, hash: stableHashHex(bytes));
    final imagesDir = await _imagesDirResolver();
    final timestampMs = _clock().millisecondsSinceEpoch;
    final fileName = 'img_${timestampMs}_${prepared.hash.substring(0, 6)}.png';
    final destPath = p.join(imagesDir.path, fileName);
    await File(destPath).writeAsBytes(prepared.bytes, flush: true);
    return buildImageMarkdown(destPath, alt: altText);
  }

  /// 把图片字节复制到系统剪贴板（灯箱「复制图片」使用）。
  Future<void> copyImageToClipboard(Uint8List bytes) async {
    clearCache();
    await _adapter.writeImageBytes(bytes);
  }
}

// ── 路径规则说明 ─────────────────────────────────────────────────────────────
//
// 统一使用 `local_file_uri.dart`：产出标准 RFC 8089 `file:///` URI（避免 Windows
// `file://C:\...` 触发 `FormatException: Invalid port`），读取端通过
// `localPathFromFileUri` 兼容旧格式并做百分号解码；文件名中的空格与 `%` 均可安全往返。
