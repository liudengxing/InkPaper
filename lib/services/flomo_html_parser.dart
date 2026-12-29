import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:inkpaper/models/flomo_import_models.dart';
import 'package:inkpaper/utils/tag_utils.dart';

/// flomo 导出 HTML 的解析器。
///
/// 旧实现（`lib/screens/flomo_import_screen.dart`）有三个结构性缺陷，这里一并
/// 修掉：
/// - F-01：先把 `p` 的纯文本收集起来，收集不到就直接 `continue`，于是「只有
///   图片、没有文字」的笔记在提取附件之前就被判成空记录丢掉。
/// - F-02：只读 `p.text`，加粗、斜体、删除线、链接地址、`<br>` 换行全部丢失；
///   正文不在 `p` 里（`div`、`li`、`blockquote`、`pre`、纯文本节点）时整条记录
///   直接漏掉。
/// - 标签用页面内自写正则，和项目统一规则漂移；图片只从 `.files` 收集，正文里
///   的图片漏收。
///
/// 现在的口径：
/// - 正文转成 Markdown（段落、换行、加粗、斜体、删除线、链接、嵌套列表、引用、
///   代码块），图片单独放 [FlomoImportDraft.imagePaths]，正文里不内联图片
///   Markdown —— 路径要等持久化层复制完文件才知道，正文保留来源引用会和实际
///   落盘路径脱节。
/// - 纯图片记录照样产出草稿（正文为空、`imagePaths` 非空）；只有关闭图片导入
///   后才变成「没有可导入内容」，并给出明确警告。
/// - [FlomoImportDraft.sourceKey] 用原始 HTML 的正文片段、原始时间文本和附件
///   引用算，不受三个导入选项影响，也不受图片复制到哪个目录影响。
class FlomoHtmlParser {
  const FlomoHtmlParser._();

  /// 解析 flomo 导出的 HTML。
  ///
  /// 不抛异常：整体无法识别、单条记录损坏都通过 [FlomoParseResult.warnings]
  /// 表达，避免把「解析出 0 条」表现成全部成功。
  static FlomoParseResult parse(
    String html, {
    FlomoImportOptions options = const FlomoImportOptions(),
  }) {
    final drafts = <FlomoImportDraft>[];
    final warnings = <FlomoImportIssue>[];

    if (html.trim().isEmpty) {
      warnings.add(
        const FlomoImportIssue('HTML 内容为空，没有可解析的笔记'),
      );
      return FlomoParseResult(drafts: drafts, warnings: warnings);
    }

    Document document;
    try {
      document = html_parser.parse(html);
    } on Object catch (error) {
      warnings.add(
        FlomoImportIssue('HTML 无法解析：$error'),
      );
      return FlomoParseResult(drafts: drafts, warnings: warnings);
    }

    final memoElements = document.querySelectorAll('.memo');
    if (memoElements.isEmpty) {
      warnings.add(
        const FlomoImportIssue(
          '没有找到 flomo 笔记记录（.memo），HTML 结构可能已变化',
        ),
      );
      return FlomoParseResult(drafts: drafts, warnings: warnings);
    }

    for (var index = 0; index < memoElements.length; index++) {
      final memo = memoElements[index];
      final position = index + 1;
      final contentElement = memo.querySelector('.content');
      final timeElement = memo.querySelector('.time');
      final rawTimeText = timeElement?.text.trim() ?? '';

      // 正文与附件都先按「原始引用」收集，后面才决定要不要保留。
      final rawContentHtml = contentElement?.innerHtml.trim() ?? '';
      final images = <String>[];
      final seenImageKeys = <String>{};
      if (contentElement != null) {
        _collectImages(contentElement, images, seenImageKeys);
      }
      final filesElement = memo.querySelector('.files');
      if (filesElement != null) {
        _collectImages(filesElement, images, seenImageKeys);
      }

      final markdown = contentElement == null
          ? ''
          : _FlomoMarkdownRenderer().render(contentElement);

      if (contentElement == null && images.isEmpty) {
        warnings.add(
          FlomoImportIssue(
            '第 $position 条记录缺少正文与附件，已跳过',
            sourceKey: FlomoImportDraft.buildSourceKey(
              rawContent: rawContentHtml,
              rawTime: rawTimeText,
            ),
          ),
        );
        continue;
      }

      final sourceKey = FlomoImportDraft.buildSourceKey(
        rawContent: rawContentHtml,
        rawTime: rawTimeText,
        attachments: images,
      );

      final createdAt = options.preserveTime
          ? _parseTime(rawTimeText, sourceKey: sourceKey, warnings: warnings)
          : null;

      final tags = options.preserveTags
          ? _extractTags(contentElement)
          : const <String>[];

      final imagePaths = options.importImages ? images : const <String>[];

      final content = markdown.trim();
      final draft = FlomoImportDraft(
        sourceKey: sourceKey,
        content: content,
        tags: tags,
        createdAt: createdAt,
        imagePaths: imagePaths,
      );

      if (!draft.hasImportableContent) {
        warnings.add(
          FlomoImportIssue(
            options.importImages
                ? '第 $position 条记录没有可导入内容，已跳过'
                : '第 $position 条记录只有图片，且未启用图片导入，已跳过',
            sourceKey: sourceKey,
          ),
        );
        continue;
      }

      drafts.add(draft);
    }

    if (drafts.isEmpty && warnings.isEmpty) {
      warnings.add(
        const FlomoImportIssue('没有解析出任何笔记'),
      );
    }

    return FlomoParseResult(drafts: drafts, warnings: warnings);
  }

  /// 收集图片引用，按出现顺序去重（正文在前，`.files` 里的补充在后）。
  static void _collectImages(
    Element root,
    List<String> target,
    Set<String> seenKeys,
  ) {
    for (final image in root.querySelectorAll('img')) {
      final src = (image.attributes['src'] ?? '').trim();
      if (src.isEmpty || src.startsWith('data:')) {
        continue;
      }
      final key = _imageKey(src);
      if (key.isEmpty || !seenKeys.add(key)) {
        continue;
      }
      target.add(src);
    }
  }

  /// 图片去重键：去掉 `./`、统一分隔符、解 URL 转义。
  ///
  /// 同一个附件在 HTML 里可能写成 `file/a.jpg`、`./file/a.jpg` 或
  /// `file/%E4%B8%AD%E6%96%87.jpg`，三者指向同一个文件，不能重复导入。
  static String _imageKey(String raw) {
    var value = raw.trim();
    if (value.isEmpty) {
      return '';
    }
    if (value.startsWith('./')) {
      value = value.substring(2);
    }
    if (value.contains(r'\')) {
      value = value.replaceAll(r'\', '/');
    }
    try {
      value = Uri.decodeFull(value);
    } on Object catch (_) {
      // 转义不完整时保留原样，至少还能按字面去重。
    }
    return value;
  }

  /// 解析原始时间文本。
  ///
  /// flomo 导出是 `2025-10-27 11:22:09`；也兼容 `2025/10/27 11:22` 这类写法。
  /// 解析失败时给出警告并返回 null，不让整条记录失败。
  static DateTime? _parseTime(
    String rawText, {
    required String sourceKey,
    required List<FlomoImportIssue> warnings,
  }) {
    if (rawText.isEmpty) {
      warnings.add(
        FlomoImportIssue('记录缺少时间，已使用导入时间', sourceKey: sourceKey),
      );
      return null;
    }
    final direct = DateTime.tryParse(rawText);
    if (direct != null) {
      return direct;
    }
    final normalized = rawText.replaceAll('/', '-').replaceAll('T', ' ');
    final fallback = DateTime.tryParse(normalized);
    if (fallback != null) {
      return fallback;
    }
    warnings.add(
      FlomoImportIssue(
        '无法识别时间「$rawText」，已使用导入时间',
        sourceKey: sourceKey,
      ),
    );
    return null;
  }

  /// 从源 HTML 提取标签，跳过代码节点，避免依赖生成后的围栏长度。
  static List<String> _extractTags(Element? contentElement) {
    if (contentElement == null) {
      return const <String>[];
    }
    final buffer = StringBuffer();
    void visit(Node node) {
      if (node is Text) {
        buffer.write(node.text);
        return;
      }
      if (node is! Element) {
        return;
      }
      final name = node.localName ?? '';
      if (name == 'code' || name == 'pre') {
        buffer.write(' ');
        return;
      }
      final separatesText =
          name == 'br' || _FlomoMarkdownRenderer._isBlockTag(name);
      if (separatesText) {
        buffer.write(' ');
      }
      for (final child in node.nodes) {
        visit(child);
      }
      if (separatesText) {
        buffer.write(' ');
      }
    }

    visit(contentElement);
    return extractTagsFromContent(buffer.toString()).toSet().toList();
  }
}

/// 把 flomo 正文片段转成 Markdown。
///
/// 只处理 flomo 导出里真会出现的结构，不做通用 HTML 清洗：段落、`div`、`br`、
/// 标题、加粗、斜体、删除线、链接、行内代码、围栏代码、嵌套列表、引用、分隔线
/// 和表格。图片不在这里输出（由调用方单独收集）。
class _FlomoMarkdownRenderer {
  _FlomoMarkdownRenderer({_ProtectedSegments? segments})
      : _segments = segments ?? _ProtectedSegments();

  final _ProtectedSegments _segments;
  final List<String> _blocks = <String>[];
  final StringBuffer _inlineBuffer = StringBuffer();

  /// 渲染一个容器元素，返回 Markdown 文本。
  String render(Element container) {
    _walk(container);
    _flushInline();
    // 不能在这里压空行：围栏代码块内部连续空行属于代码内容，必须原样保留。
    // 普通正文的空行在 [_finishInline] 里已经按段落压过，块之间本来就只有一行空行。
    final joined = _blocks.join('\n\n').trim();
    return _segments.expand(joined);
  }

  void _walk(Node parent) {
    for (final node in parent.nodes) {
      if (node is Text) {
        _appendInline(node.text);
        continue;
      }
      if (node is! Element) {
        continue;
      }
      final name = node.localName ?? '';
      if (_isBlockTag(name)) {
        _flushInline();
        _handleBlock(node);
      } else {
        _appendInline(_inlineElement(node));
      }
    }
  }

  void _handleBlock(Element element) {
    final name = element.localName ?? '';
    switch (name) {
      case 'p':
      case 'div':
      case 'section':
      case 'article':
      case 'header':
      case 'footer':
      case 'main':
        _walk(element);
        _flushInline();
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final level = int.parse(name.substring(1));
        final text = _inlineText(element).trim();
        if (text.isNotEmpty) {
          _blocks.add('${'#' * level} $text');
        }
      case 'hr':
        _blocks.add('---');
      case 'pre':
        final code = _codeText(element);
        if (code.trim().isNotEmpty) {
          final language = _codeLanguage(element);
          final fence = _fence(code);
          _blocks.add('$fence$language\n${code.trimRight()}\n$fence');
        }
      case 'blockquote':
        final inner = _FlomoMarkdownRenderer().render(element);
        if (inner.trim().isNotEmpty) {
          final quoted = inner
              .split('\n')
              .map((line) => line.isEmpty ? '>' : '> $line')
              .join('\n');
          _blocks.add(quoted);
        }
      case 'ul':
        final lines = _renderList(element, depth: 0);
        if (lines.isNotEmpty) {
          _blocks.add(lines.join('\n'));
        }
      case 'ol':
        final lines = _renderList(element, depth: 0);
        if (lines.isNotEmpty) {
          _blocks.add(lines.join('\n'));
        }
      case 'li':
        // 游离的 li（不在列表里）按普通段落处理，不要整条丢掉。
        _walk(element);
        _flushInline();
      case 'table':
        final rows = _renderTable(element);
        if (rows.isNotEmpty) {
          _blocks.add(rows.join('\n'));
        }
      default:
        _walk(element);
        _flushInline();
    }
  }

  /// 取元素的行内文本。
  ///
  /// 与 [_flushInline] 的区别是**不 trim**：调用方要拿它去包 `**`/`*`/`~~`，
  /// 首尾空白是词间分隔（`alpha<strong> beta </strong>gamma`），先 trim 就会
  /// 把 `alpha **beta** gamma` 变成 `alpha**beta**gamma`。需要干净文本的调用
  /// 方自己 trim（标题、链接文字、表格单元格）。
  String _inlineText(Element element) {
    // 子渲染器共享占位段：行内代码的占位符必须由最外层统一展开。
    final renderer = _FlomoMarkdownRenderer(segments: _segments);
    renderer._walk(element);
    renderer._flushInlineKeepingEdges();
    return renderer._blocks.join('\n\n');
  }

  String _inlineElement(Element element) {
    final name = element.localName ?? '';
    switch (name) {
      case 'br':
        return '\u0001';
      case 'img':
        // 图片单独收集，正文不内联来源路径。
        return '';
      case 'strong':
      case 'b':
        return _wrap(_inlineText(element), '**');
      case 'em':
      case 'i':
        return _wrap(_inlineText(element), '*');
      case 's':
      case 'del':
      case 'strike':
        return _wrap(_inlineText(element), '~~');
      case 'u':
        // flutter_markdown 没有下划线语义，保留 HTML 标记并记录限制。
        return _wrap(_inlineText(element), '<u>', '</u>');
      case 'code':
        return _inlineCode(_codeText(element));
      case 'a':
        final href = (element.attributes['href'] ?? '').trim();
        final text = _inlineText(element).trim();
        if (href.isEmpty || href.startsWith('javascript:')) {
          return text;
        }
        final label = text.isEmpty ? href : text;
        return '[$label]($href)';
      case 'span':
        return _styledInline(element);
      default:
        return _inlineText(element);
    }
  }

  /// `span` 上可能带内联样式（flomo 编辑器用 `style` 表达加粗等）。
  String _styledInline(Element element) {
    var result = _inlineText(element);
    if (result.trim().isEmpty) {
      return result;
    }
    final style = (element.attributes['style'] ?? '').toLowerCase();
    final bold = style.contains('font-weight:bold') ||
        style.contains('font-weight: bold') ||
        style.contains('font-weight:700') ||
        style.contains('font-weight: 700') ||
        style.contains('font-weight:600') ||
        style.contains('font-weight: 600');
    final italic = style.contains('font-style:italic') ||
        style.contains('font-style: italic');
    final strike = style.contains('line-through');
    final underline = style.contains('text-decoration:underline') ||
        style.contains('text-decoration: underline');
    // 顺序从内到外：删除线 → 下划线 → 斜体 → 加粗。
    // 用 [_wrap] 而不是手拼 trim，边界空格要留在标记外侧。
    if (strike) {
      result = _wrap(result, '~~');
    }
    if (underline) {
      result = _wrap(result, '<u>', '</u>');
    }
    if (italic) {
      result = _wrap(result, '*');
    }
    if (bold) {
      result = _wrap(result, '**');
    }
    return result;
  }

  /// 用标记包裹 [inner]，但把首尾空白留在标记外侧。
  ///
  /// `alpha<strong> beta </strong>gamma` 必须渲染成 `alpha **beta** gamma`：
  /// 空格属于词间分隔，塞进 `**` 里会变成 `alpha**beta**gamma`，丢掉分隔。
  String _wrap(String inner, String open, [String? close]) {
    final core = inner.trim();
    if (core.isEmpty) {
      return inner;
    }
    final start = inner.indexOf(core);
    final leading = inner.substring(0, start);
    final trailing = inner.substring(start + core.length);
    return '$leading$open$core${close ?? open}$trailing';
  }

  /// 行内代码：内容原样保留（含连续空格），按内容选足够长的分隔符。
  String _inlineCode(String raw) {
    // 行内代码不允许换行，CommonMark 把换行当空格处理；其余空白一律保留。
    final text = raw.replaceAll('\r\n', '\n').replaceAll('\n', ' ');
    if (text.isEmpty) {
      return '';
    }
    final fence = _fence(text, minimum: 1);
    var body = text;
    // 首尾是反引号或空格时补一个空格，避免和分隔符粘在一起。
    final needsPadding = body.startsWith('`') ||
        body.endsWith('`') ||
        (body.startsWith(' ') && body.endsWith(' ') && body.trim().isNotEmpty);
    if (needsPadding) {
      body = ' $body ';
    }
    // 交给占位段：行内代码里的连续空格不能被后续空白折叠吃掉。
    return _segments.add('$fence$body$fence');
  }

  /// 生成比内容里最长反引号串还长一截的围栏。
  String _fence(String content, {int minimum = 3}) {
    final needed = _longestBacktickRun(content) + 1;
    final length = needed < minimum ? minimum : needed;
    return '`' * length;
  }

  static int _longestBacktickRun(String content) {
    var longest = 0;
    var current = 0;
    for (final unit in content.codeUnits) {
      if (unit == 0x60) {
        current++;
        if (current > longest) {
          longest = current;
        }
      } else {
        current = 0;
      }
    }
    return longest;
  }

  /// 代码文本：保留原始换行与空格，不做空白折叠。
  String _codeText(Element element) {
    final buffer = StringBuffer();
    void visit(Node node) {
      if (node is Text) {
        buffer.write(node.text);
        return;
      }
      if (node is! Element) {
        return;
      }
      if (node.localName == 'br') {
        buffer.write('\n');
        return;
      }
      for (final child in node.nodes) {
        visit(child);
      }
    }

    visit(element);
    return buffer.toString().replaceAll('\r\n', '\n');
  }

  static final RegExp _codeLanguageRegex = RegExp('language-([A-Za-z0-9_+-]+)');
  static final RegExp _excessNewlinesRegex = RegExp('\n{3,}');
  static final RegExp _whitespaceCollapseRegex = RegExp('[ \t\r\n]+');
  static final RegExp _brSpaceRegex = RegExp(' ?\u0001 ?');

  String _codeLanguage(Element pre) {
    final code = pre.querySelector('code');
    final className = code?.attributes['class'] ?? '';
    final match = _codeLanguageRegex.firstMatch(className);
    return match?.group(1) ?? '';
  }

  List<String> _renderList(Element list, {required int depth}) {
    final ordered = list.localName == 'ol';
    final lines = <String>[];
    var index = 1;
    for (final item in list.children) {
      if (item.localName != 'li') {
        continue;
      }
      final inlineParts = <String>[];
      final nested = <String>[];
      for (final node in item.nodes) {
        if (node is Element &&
            (node.localName == 'ul' || node.localName == 'ol')) {
          nested.addAll(_renderList(node, depth: depth + 1));
        } else if (node is Text) {
          inlineParts.add(node.text);
        } else if (node is Element) {
          inlineParts.add(_inlineElement(node));
        }
      }
      final marker = ordered ? '$index.' : '-';
      final indent = '  ' * depth;
      final text = _finishInline(inlineParts.join());
      lines.add('$indent$marker${text.isEmpty ? '' : ' $text'}');
      lines.addAll(nested);
      index++;
    }
    return lines;
  }

  List<String> _renderTable(Element table) {
    final rows = <String>[];
    for (final row in table.querySelectorAll('tr')) {
      final cells = <String>[
        for (final cell in row.children)
          if (cell.localName == 'td' || cell.localName == 'th')
            _segments
                .expand(_finishInline(_inlineText(cell)))
                .replaceAll('|', r'\|'),
      ];
      if (cells.isEmpty) {
        continue;
      }
      rows.add('| ${cells.join(' | ')} |');
      if (rows.length == 1) {
        rows.add('| ${List<String>.filled(cells.length, '---').join(' | ')} |');
      }
    }
    return rows;
  }

  void _appendInline(String value) {
    if (value.isEmpty) {
      return;
    }
    _inlineBuffer.write(value);
  }

  void _flushInline() {
    final raw = _inlineBuffer.toString();
    _inlineBuffer.clear();
    if (raw.trim().isEmpty) {
      return;
    }
    final text = _finishInline(raw);
    if (text.isNotEmpty) {
      _blocks.add(text);
    }
  }

  /// 与 [_flushInline] 相同，但保留首尾空白，供 [_inlineText] 包标记使用。
  void _flushInlineKeepingEdges() {
    final raw = _inlineBuffer.toString();
    _inlineBuffer.clear();
    if (raw.trim().isEmpty) {
      return;
    }
    _blocks.add(_collapse(raw));
  }

  /// 收尾一段行内内容：折叠空白、压空行、去掉首尾空白。
  ///
  /// 只处理普通文本；受保护片段（行内代码）此时还是占位符，不含空白，所以
  /// 折叠不会碰到它们，最后由 [render] 统一还原。
  String _finishInline(String raw) {
    final collapsed = _collapse(raw);
    return collapsed.replaceAll(_excessNewlinesRegex, '\n\n').trim();
  }

  /// 折叠空白，并把 `<br>` 标记换成 Markdown 硬换行（行尾两个空格）。
  String _collapse(String value) {
    var text = value.replaceAll(_whitespaceCollapseRegex, ' ');
    text = text.replaceAll(_brSpaceRegex, '\u0001');
    text = text.replaceAll('\u0001', '  \n');
    return text;
  }

  static bool _isBlockTag(String name) {
    switch (name) {
      case 'p':
      case 'div':
      case 'section':
      case 'article':
      case 'header':
      case 'footer':
      case 'main':
      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
      case 'hr':
      case 'pre':
      case 'blockquote':
      case 'ul':
      case 'ol':
      case 'li':
      case 'table':
        return true;
      default:
        return false;
    }
  }
}

/// 受保护片段的占位符仓库。
///
/// 行内代码的内容必须逐字保留（连续空格、反引号），但普通正文要折叠空白。
/// 做法是先把行内代码换成不含空白的占位符，等空白折叠完成后再还原。
class _ProtectedSegments {
  final List<String> _values = <String>[];

  String add(String value) {
    _values.add(value);
    return '\u0002${_values.length - 1}\u0003';
  }

  String expand(String text) {
    if (_values.isEmpty) {
      return text;
    }
    var result = text;
    for (var index = 0; index < _values.length; index++) {
      result = result.replaceAll('\u0002$index\u0003', _values[index]);
    }
    return result;
  }
}
