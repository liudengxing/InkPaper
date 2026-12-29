/// 桌面列表/编辑区共用的笔记文本处理（纯函数，便于单元测试）。
abstract final class DesktopNoteText {
  const DesktopNoteText._();

  static final RegExp _headingPrefix = RegExp(r'^#{1,6}\s*');
  static final RegExp _listPrefix =
      RegExp(r'^(?:[-*+]\s+(?:\[[ xX]\]\s+)?|\d{1,9}[.)]\s+|>\s*)');
  static final RegExp _imageMd = RegExp(r'!\[[^\]]*\]\([^)]*\)');
  static final RegExp _linkMd = RegExp(r'\[([^\]]*)\]\([^)]*\)');
  static final RegExp _inlineMarks = RegExp('[*_`~]+');
  static final RegExp _hrLine = RegExp(r'^[-*_]{3,}\s*$');
  static final RegExp _tableDivider = RegExp(r'^\|?[\s:|-]+\|?$');
  static final RegExp _whitespace = RegExp(r'\s+');

  /// 笔记标题：取第一行有实际文字的内容，去掉 Markdown 记号。
  static String titleOf(String content, {int maxLength = 80}) {
    for (final raw in content.split('\n')) {
      final cleaned = _cleanInline(raw);
      if (cleaned.isNotEmpty) {
        return cleaned.length > maxLength
            ? '${cleaned.substring(0, maxLength)}…'
            : cleaned;
      }
    }
    return '无标题';
  }

  /// 列表摘要：除标题行外的正文，压掉图片/链接等噪声，折叠空白。
  static String snippetOf(String content, {int maxLength = 120}) {
    final lines = content.split('\n');
    var skippedTitle = false;
    final buffer = StringBuffer();
    for (final raw in lines) {
      final cleaned = _cleanInline(raw);
      if (cleaned.isEmpty) {
        continue;
      }
      if (!skippedTitle) {
        // 第一条有文字的行已作为标题展示，不再重复进摘要。
        skippedTitle = true;
        continue;
      }
      if (buffer.isNotEmpty) {
        buffer.write(' ');
      }
      buffer.write(cleaned);
      if (buffer.length >= maxLength) {
        break;
      }
    }
    final text = buffer.toString();
    return text.length > maxLength ? '${text.substring(0, maxLength)}…' : text;
  }

  static String _cleanInline(String raw) {
    var line = raw.trim();
    if (line.isEmpty ||
        _hrLine.hasMatch(line) ||
        _tableDivider.hasMatch(line)) {
      return '';
    }
    line = line.replaceFirst(_headingPrefix, '');
    line = line.replaceFirst(_listPrefix, '');
    line = line.replaceAll(_imageMd, '');
    line = line.replaceAllMapped(_linkMd, (m) => m.group(1) ?? '');
    line = line.replaceAll(_inlineMarks, '');
    line = line.replaceAll(_whitespace, ' ').trim();
    return line;
  }

  static bool _isWhitespaceCodeUnit(int code) {
    if (code <= 0x20) {
      return code == 0x20 || (code >= 0x09 && code <= 0x0D);
    }
    if (code < 0xA0) {
      return false;
    }
    return code == 0xA0 ||
        code == 0x1680 ||
        (code >= 0x2000 && code <= 0x200A) ||
        code == 0x2028 ||
        code == 0x2029 ||
        code == 0x202F ||
        code == 0x205F ||
        code == 0x3000 ||
        code == 0xFEFF;
  }

  /// 字数：非空白字符数（零分配循环扫描，中文按字计，英文按字符计）。
  static int characterCount(String content) {
    var count = 0;
    for (var i = 0; i < content.length; i++) {
      if (!_isWhitespaceCodeUnit(content.codeUnitAt(i))) {
        count++;
      }
    }
    return count;
  }

  /// 笔记中是否含有待办（任意状态）。
  static bool hasTodoMarkers(String content) =>
      content.contains('- [ ]') ||
      content.contains('- [x]') ||
      content.contains('- [X]') ||
      content.contains('* [ ]') ||
      content.contains('* [x]');

  /// 本地时间展示：今天只显示时分，其余显示月-日 时:分，跨年带年份。
  static String formatTime(DateTime time, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final local = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(local.hour)}:${two(local.minute)}';
    final sameDay = local.year == current.year &&
        local.month == current.month &&
        local.day == current.day;
    if (sameDay) {
      return hm;
    }
    if (local.year == current.year) {
      return '${two(local.month)}-${two(local.day)} $hm';
    }
    return '${local.year}-${two(local.month)}-${two(local.day)}';
  }
}
