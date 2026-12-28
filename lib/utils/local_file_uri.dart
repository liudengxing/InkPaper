// 本地 `file://` URI 与磁盘路径互转工具。
//
// 历史上客户端直接把 `'file://' + 原生路径` 拼进正文，在 Windows 上生成
// `file://C:\Users\...`（或 `%5C` 编码形式）。这类字符串不是合法 URI：
// `Uri.parse` 会把 `C` 当成 authority 主机名、`:` 后当成端口，进而抛出
// `FormatException: Invalid port`，导致 Markdown 预览直接红屏。
//
// 约定：
// - 写入与输出只产出 RFC 8089 标准 `file:///` URI（如 `file:///C:/...`、
//   `file:///data/...`），空格与非 ASCII 字符由 [Uri.file] 做百分号编码；
// - 读取兼容历史 `file://C:\...`、`file://C:%5C...`、标准 `file:///...` 与
//   裸本地路径，任何输入都不抛出 `FormatException`；
// - 纯函数、无插件/Widget 依赖，Windows、macOS、Linux、Android 行为一致。

import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

final RegExp _windowsDrive = RegExp(r'^[a-zA-Z]:[/\\]');
final RegExp _rootedWindowsDrive = RegExp(r'^/[a-zA-Z]:[/\\]');
final RegExp _legacyDriveAuthority = RegExp('^[a-zA-Z]:');
final RegExp _legacyMdAnglePattern = RegExp(
  r'(\]\(\s*<)(file:\/\/[^>\r\n]+)(>)',
  caseSensitive: false,
);
final RegExp _legacyMdPlainPattern = RegExp(
  r'''(\]\(\s*)(file:\/\/(?:[^()\r\n]|\([^()\r\n]*\))*?)(\s*(?:["'][^"'\r\n]*["']\s*)?\))''',
  caseSensitive: false,
);
final RegExp _legacyHtmlSrcPattern = RegExp(
  r'''(\bsrc\s*=\s*["'])(file:\/\/[^"']+)(["'])''',
  caseSensitive: false,
);

/// 把本地绝对路径转为标准 RFC 8089 `file:///` URI。
///
/// - Windows 盘符路径：`file:///C:/Users/...`（基于 `Uri.file(path, windows: true)`）
/// - POSIX / Android 路径：`file:///data/...`（基于 `Uri.file(path, windows: false)`）
/// - 传入旧 `file://C:\...` 引用时也会先还原再重新产出标准 URI。
String toLocalFileUri(String localPath) {
  var value = localPath.trim();
  if (value.isEmpty) {
    return value;
  }
  if (value.length >= 2 && value.startsWith('<') && value.endsWith('>')) {
    value = value.substring(1, value.length - 1).trim();
  }
  if (value.toLowerCase().startsWith('file:')) {
    value = localPathFromFileUri(value);
  }
  if (value.isEmpty) {
    return value;
  }
  // `/C:/Users/...` 是历史错误剥离 `file://` 留下的根相对盘符写法，去掉前导斜杠。
  if (_rootedWindowsDrive.hasMatch(value)) {
    value = value.substring(1);
  }
  final isWindowsStyle =
      _windowsDrive.hasMatch(value) || value.startsWith(r'\\');
  return Uri.file(value, windows: isWindowsStyle).toString();
}

/// 安全还原本地文件路径（绝不抛出 `FormatException`）。
///
/// 兼容：
/// (a) 标准 `file:///C:/Users/...`（含中文/空格百分号编码）与 `file:///data/...`；
/// (b) 历史错误格式 `file://C:\Users\...`、`file://C:/...`、`file://C:%5CUsers%5C...`；
/// (c) 普通绝对路径 `C:\...` 或 `/data/...`（原样返回，不误做百分号解码）。
String localPathFromFileUri(String raw) {
  var text = raw.trim();
  if (text.isEmpty) {
    return text;
  }
  if (text.length >= 2 && text.startsWith('<') && text.endsWith('>')) {
    text = text.substring(1, text.length - 1).trim();
  }
  if (!text.toLowerCase().startsWith('file:')) {
    // 普通本地路径原样返回：文件名里的合法 `%`（如 `100%`）不能被当成转义。
    return text;
  }

  final afterScheme = text.substring('file:'.length);
  final body =
      afterScheme.startsWith('//') ? afterScheme.substring(2) : afterScheme;

  // (b) `file://C:\...` / `file://C:%5C...`：盘符被当成 authority（主机+端口），
  // 绝不能交给 Uri.parse，先剥离并做安全百分号解码、规整分隔符。
  if (_legacyDriveAuthority.hasMatch(body)) {
    return _percentDecode(body).replaceAll('/', r'\');
  }

  try {
    final uri = Uri.tryParse(text);
    if (uri != null && uri.scheme.toLowerCase() == 'file') {
      // 标准 file:///C:/...（host 为空）或 file://localhost/... 走 toFilePath。
      if (uri.host.isEmpty || uri.host.toLowerCase() == 'localhost') {
        final decodedPath = _percentDecode(uri.path);
        final isWindowsTarget = _rootedWindowsDrive.hasMatch(decodedPath) ||
            _windowsDrive.hasMatch(decodedPath) ||
            uri.path.startsWith('//');
        if (isWindowsTarget) {
          return uri.toFilePath(windows: true);
        }
        // POSIX 路径（/data/...）显式用 windows:false，避免在 Windows 上测试
        // 跨平台回环时把 Android 路径误转成反斜杠 `\data\...`。
        return uri.toFilePath(windows: false);
      }
      if (uri.path.isNotEmpty) {
        // UNC 路径：file://server/share/a.png → \\server\share\a.png
        return uri.toFilePath(windows: true);
      }
    }
  } on Object {
    // 落到下方安全兜底，不向外抛 FormatException。
  }

  // 非标准兜底（例如 `file://C` 之类不完整输入）：剥离多余前导斜杠后解码返回。
  final decodedBody = _percentDecode(body);
  if (_rootedWindowsDrive.hasMatch(decodedBody)) {
    return decodedBody.substring(1).replaceAll('/', r'\');
  }
  return decodedBody;
}

/// 在交给 `flutter_markdown` 解析前，把正文里遗留的非标准 `file://` 引用
/// 规范化为标准 `file:///...` URI；已是标准形式的引用原样保留（幂等）。
String normalizeMarkdownLocalFileUris(String markdown) {
  if (!markdown.toLowerCase().contains('file://')) {
    return markdown;
  }
  var result = markdown.replaceAllMapped(
    _legacyMdAnglePattern,
    (m) => '${m.group(1)}${_normalizeUriIfLegacy(m.group(2)!)}${m.group(3)}',
  );
  result = result.replaceAllMapped(
    _legacyMdPlainPattern,
    (m) =>
        '${m.group(1)}${_normalizeUriIfLegacy(m.group(2)!.trim())}${m.group(3)}',
  );
  result = result.replaceAllMapped(
    _legacyHtmlSrcPattern,
    (m) =>
        '${m.group(1)}${_normalizeUriIfLegacy(m.group(2) ?? '')}${m.group(3)}',
  );
  return result;
}

String _normalizeUriIfLegacy(String uriText) {
  if (!_isLegacyLocalFileUri(uriText)) {
    return uriText;
  }
  final localPath = localPathFromFileUri(uriText);
  if (localPath.isEmpty) {
    return uriText;
  }
  return toLocalFileUri(localPath);
}

bool _isLegacyLocalFileUri(String ref) {
  final lower = ref.toLowerCase();
  if (!lower.startsWith('file://')) {
    return false;
  }
  final rest = ref.substring('file://'.length);
  return rest.contains(r'\') ||
      rest.toLowerCase().contains('%5c') ||
      rest.contains(' ') ||
      _legacyDriveAuthority.hasMatch(rest);
}

int _hexValue(int codeUnit) {
  if (codeUnit >= 0x30 && codeUnit <= 0x39) {
    return codeUnit - 0x30;
  }
  if (codeUnit >= 0x41 && codeUnit <= 0x46) {
    return codeUnit - 0x41 + 10;
  }
  if (codeUnit >= 0x61 && codeUnit <= 0x66) {
    return codeUnit - 0x61 + 10;
  }
  return -1;
}

/// 逐字节做百分号解码：遇到非法 `%` 序列时保留原字符，不抛异常。
String _percentDecode(String input) {
  if (!input.contains('%')) {
    return input;
  }
  final bytes = BytesBuilder();
  for (var i = 0; i < input.length; i++) {
    final unit = input.codeUnitAt(i);
    if (unit == 0x25 && i + 2 < input.length) {
      final hi = _hexValue(input.codeUnitAt(i + 1));
      final lo = _hexValue(input.codeUnitAt(i + 2));
      if (hi >= 0 && lo >= 0) {
        bytes.addByte((hi << 4) | lo);
        i += 2;
        continue;
      }
    }
    if (unit >= 0xD800 &&
        unit <= 0xDBFF &&
        i + 1 < input.length &&
        input.codeUnitAt(i + 1) >= 0xDC00 &&
        input.codeUnitAt(i + 1) <= 0xDFFF) {
      // Preserve non-BMP UTF-16 surrogate pairs (e.g. emoji in paths).
      bytes.add(utf8.encode(input.substring(i, i + 2)));
      i += 1;
      continue;
    }
    bytes.add(utf8.encode(input[i]));
  }
  return utf8.decode(bytes.toBytes(), allowMalformed: true);
}
