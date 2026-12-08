import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/utils/tag_utils.dart';
import 'package:yaml/yaml.dart';

/// Obsidian Markdown 解析器。
///
/// 只做**语法层**的事：拆 frontmatter、找语法区间、规范化路径、按整份文件索引
/// 确定性地解析链接目标、产出诊断。不做的事（都归持久化层）：
/// - 生成最终本地 ID；
/// - 把 `[[目标]]` 序列化成 NoteReference payload；
/// - 决定图片落地的正式路径并改写正文；
/// - 写库、查重、事务。
///
/// 因此输出里的 [ObsidianNoteDraft.content] 是**原文**：`[[目标]]`、
/// `![[图片.png]]` 都原样保留，只额外给出区间与解析结果。这样上层替换时不需要
/// 做任何偏移换算，也不会因为「解析器偷偷改写了一段」而错位。
///
/// 解析是纯函数：同一份输入（原文 + 身份 + 指纹 + 索引 + 选项）必然得到同一份
/// 输出，不依赖当前时间、随机数或文件系统。
class ObsidianMarkdownParserImpl implements ObsidianMarkdownParser {
  const ObsidianMarkdownParserImpl();

  /// 常见外部协议前缀。
  static final RegExp _externalScheme = RegExp(
    '^[A-Za-z][A-Za-z0-9+.-]*:',
  );

  /// Windows 盘符，必须比 [_externalScheme] 先判。
  static final RegExp _driveLetter = RegExp(r'^[A-Za-z]:[\\/]');

  /// 行首缩进代码：4 个空格或一个制表符。
  static final RegExp _indentedCode = RegExp(r'^(?: {4}|\t)');

  @override
  ObsidianParseResult parse(ObsidianParseRequest request) {
    final diagnostics = <ObsidianImportDiagnostic>[];
    final split = _splitFrontmatter(request.markdown);
    final frontmatter = _parseFrontmatter(split, request, diagnostics);
    final content = request.markdown.substring(split.bodyStart);

    final protectedSpans = _collectProtectedSpans(content);
    final links = _collectLinks(
      content: content,
      protectedSpans: protectedSpans,
      request: request,
      diagnostics: diagnostics,
    );
    final tagHits = _collectTags(content, protectedSpans, links);
    _collectUnsupportedSyntax(
      content: content,
      protectedSpans: protectedSpans,
      diagnostics: diagnostics,
      sourceKey: request.identity.sourceKey,
      relativePath: request.identity.relativePath,
    );

    final tags = <String>[...frontmatter.tags];
    for (final hit in tagHits) {
      if (!tags.contains(hit.tag)) {
        tags.add(hit.tag);
      }
    }

    final resolvedMedia = links
        .where((link) => link.isMedia && link.isResolved)
        .toList(growable: false);
    // 关闭图片导入时，图片不构成「可导入内容」：纯图片记录要明确判为跳过并提示，
    // 而不是悄悄写一条只有图片路径的空笔记。
    final importableMedia = request.options.importImages
        ? resolvedMedia
        : const <ObsidianLinkTarget>[];
    final hasBodyText =
        ObsidianNoteDraft.visibleText(content, links).trim().isNotEmpty;
    if (!hasBodyText && importableMedia.isEmpty) {
      final hasMediaOnly = resolvedMedia.isNotEmpty;
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.emptyNote,
          message:
              hasMediaOnly ? '这条笔记只有图片，且未启用图片导入，已跳过' : '这条笔记没有正文，也没有可用的图片，已跳过',
          severity: ObsidianDiagnosticSeverity.error,
          sourceKey: request.identity.sourceKey,
          relativePath: request.identity.relativePath,
        ),
      );
      return ObsidianParseResult(diagnostics: diagnostics);
    }

    final draft = ObsidianNoteDraft(
      identity: request.identity,
      title: request.identity.relativePath.stem,
      content: content,
      rawMarkdown: request.markdown,
      frontmatter: frontmatter,
      fileFingerprint: request.fileFingerprint,
      tags: tags,
      tagHits: tagHits,
      links: links,
      protectedSpans: protectedSpans,
      diagnostics: diagnostics,
      leadingHeading: _leadingHeading(content),
      createdAt:
          request.options.preserveTime ? frontmatter.created?.value : null,
      updatedAt: frontmatter.updated?.value,
    );

    return ObsidianParseResult(draft: draft, diagnostics: diagnostics);
  }

  // ---------------------------------------------------------------- frontmatter

  /// 拆出文件开头的 YAML 块。
  _FrontmatterSplit _splitFrontmatter(String markdown) {
    var offset = 0;
    if (markdown.startsWith('\uFEFF')) {
      offset = 1;
    }
    final rest = markdown.substring(offset);
    if (!rest.startsWith('---')) {
      return _FrontmatterSplit(offset: offset, bodyStart: offset);
    }
    final firstLineEnd = rest.indexOf('\n');
    if (firstLineEnd < 0) {
      return _FrontmatterSplit(offset: offset, bodyStart: offset);
    }
    if (rest.substring(0, firstLineEnd).trimRight() != '---') {
      return _FrontmatterSplit(offset: offset, bodyStart: offset);
    }

    var cursor = firstLineEnd + 1;
    while (cursor <= rest.length) {
      final lineEnd = rest.indexOf('\n', cursor);
      final end = lineEnd < 0 ? rest.length : lineEnd;
      final line = rest.substring(cursor, end).trimRight();
      if (line == '---' || line == '...') {
        final next = lineEnd < 0 ? rest.length : lineEnd + 1;
        return _FrontmatterSplit(
          offset: offset,
          rawBlock: rest.substring(0, end),
          yamlText: rest.substring(firstLineEnd + 1, cursor),
          bodyStart: offset + next,
        );
      }
      if (lineEnd < 0) {
        break;
      }
      cursor = lineEnd + 1;
    }

    // 只有开头的 `---` 没有闭合行：这不是 frontmatter，按正文处理（可能是分隔线）。
    return _FrontmatterSplit(offset: offset, bodyStart: offset);
  }

  ObsidianFrontmatter _parseFrontmatter(
    _FrontmatterSplit split,
    ObsidianParseRequest request,
    List<ObsidianImportDiagnostic> diagnostics,
  ) {
    final rawBlock = split.rawBlock;
    if (rawBlock == null) {
      return const ObsidianFrontmatter.absent();
    }

    final sourceKey = request.identity.sourceKey;
    final relativePath = request.identity.relativePath;

    Object? loaded;
    String? error;
    try {
      loaded = loadYaml(split.yamlText ?? '');
    } on FormatException catch (exception) {
      error = exception.message;
    }

    if (error != null) {
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.frontmatterInvalid,
          message: 'YAML 属性无法解析（$error），原文已保留在正文中',
          sourceKey: sourceKey,
          relativePath: relativePath,
        ),
      );
      return ObsidianFrontmatter(
        present: true,
        rawBlock: rawBlock,
        isValid: false,
        error: error,
      );
    }

    if (loaded == null) {
      return ObsidianFrontmatter(present: true, rawBlock: rawBlock);
    }
    if (loaded is! YamlMap) {
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.frontmatterNotMapping,
          message: 'YAML 属性不是键值映射，原文已保留在正文中',
          sourceKey: sourceKey,
          relativePath: relativePath,
        ),
      );
      return ObsidianFrontmatter(
        present: true,
        rawBlock: rawBlock,
        isValid: false,
        error: 'not a mapping',
      );
    }

    final properties = _plainMap(loaded);
    final tags = _extractTagValues(properties);
    final aliases = _extractAliasValues(properties);
    final created = _pickTime(
      properties,
      ObsidianFrontmatter.createdTimeKeys,
      request: request,
      diagnostics: diagnostics,
      kind: _TimeKind.created,
    );
    final updated = _pickTime(
      properties,
      ObsidianFrontmatter.updatedTimeKeys,
      request: request,
      diagnostics: diagnostics,
      kind: _TimeKind.updated,
    );
    final unknownKeys = _unknownKeys(properties);

    if (request.options.preserveTime && created == null) {
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.timeMissing,
          message: '没有可用的创建时间字段，将使用本次导入时间',
          severity: ObsidianDiagnosticSeverity.info,
          sourceKey: sourceKey,
          relativePath: relativePath,
        ),
      );
    }

    return ObsidianFrontmatter(
      present: true,
      rawBlock: rawBlock,
      properties: properties,
      tags: tags,
      aliases: aliases,
      created: created,
      updated: updated,
      unknownKeys: unknownKeys,
    );
  }

  Map<String, Object?> _plainMap(YamlMap map) {
    final result = <String, Object?>{};
    for (final entry in map.nodes.entries) {
      // `nodes` 的键是 YamlScalar 而不是 String，直接 `is String` 判断会把所有
      // 属性都跳过，导致 frontmatter 看起来恒为空。
      final key = (entry.key as YamlNode).value;
      if (key is! String || key.isEmpty) {
        continue;
      }
      result[key] = _plainValue(entry.value);
    }
    return result;
  }

  Object? _plainValue(YamlNode node) {
    if (node is YamlScalar) {
      return node.value;
    }
    if (node is YamlList) {
      return <Object?>[
        for (final child in node.nodes) _plainValue(child),
      ];
    }
    if (node is YamlMap) {
      return _plainMap(node);
    }
    return node.value;
  }

  /// 大小写不敏感地取属性值。
  Object? _lookup(Map<String, Object?> properties, String key) {
    final direct = properties[key];
    if (direct != null) {
      return direct;
    }
    final lower = key.toLowerCase();
    for (final entry in properties.entries) {
      if (entry.key.toLowerCase() == lower) {
        return entry.value;
      }
    }
    return null;
  }

  List<String> _extractTagValues(Map<String, Object?> properties) {
    final tags = <String>[];
    for (final key in ObsidianFrontmatter.tagKeys) {
      final value = _lookup(properties, key);
      if (value == null) {
        continue;
      }
      for (final raw in _toStringList(value)) {
        final tag = _cleanTag(raw);
        if (tag.isNotEmpty && !tags.contains(tag)) {
          tags.add(tag);
        }
      }
    }
    return tags;
  }

  List<String> _extractAliasValues(Map<String, Object?> properties) {
    final aliases = <String>[];
    for (final key in ObsidianFrontmatter.aliasKeys) {
      final value = _lookup(properties, key);
      if (value == null) {
        continue;
      }
      for (final raw in _toStringList(value)) {
        final alias = raw.trim();
        if (alias.isNotEmpty && !aliases.contains(alias)) {
          aliases.add(alias);
        }
      }
    }
    return aliases;
  }

  /// 字符串按逗号或空白切分；列表逐项取值。只保留非空字符串。
  List<String> _toStringList(Object? value) {
    if (value is String) {
      return value
          .split(RegExp(r'[,\n]'))
          .expand((part) => part.split(RegExp(r'\s+')))
          .toList(growable: false);
    }
    if (value is List<Object?>) {
      return <String>[
        for (final item in value)
          if (item is String) item,
      ];
    }
    return const <String>[];
  }

  String _cleanTag(String raw) {
    var tag = raw.trim();
    while (tag.startsWith('#')) {
      tag = tag.substring(1).trimLeft();
    }
    if (tag.length >= 2) {
      final first = tag[0];
      final last = tag[tag.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        tag = tag.substring(1, tag.length - 1).trim();
      }
    }
    return tag;
  }

  ObsidianTimeValue? _pickTime(
    Map<String, Object?> properties,
    List<String> keys, {
    required ObsidianParseRequest request,
    required List<ObsidianImportDiagnostic> diagnostics,
    required _TimeKind kind,
  }) {
    for (final key in keys) {
      final value = _lookup(properties, key);
      if (value == null) {
        continue;
      }
      final parsed = _parseTimeValue(value);
      if (parsed != null) {
        return ObsidianTimeValue(
          key: key,
          rawValue: value.toString(),
          value: parsed,
        );
      }
      if (kind == _TimeKind.created && request.options.preserveTime) {
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.timeInvalid,
            message: '时间字段 $key 的值「$value」无法识别，将使用本次导入时间',
            sourceKey: request.identity.sourceKey,
            relativePath: request.identity.relativePath,
          ),
        );
      }
      // 只认第一个存在的字段：后面的候选不再回退，避免同一条笔记的时间
      // 因为字段顺序不同而在不同版本间漂移。
      return null;
    }
    return null;
  }

  DateTime? _parseTimeValue(Object? value) {
    if (value is DateTime) {
      return value;
    }
    if (value is! String) {
      return null;
    }
    final text = value.trim();
    if (text.isEmpty) {
      return null;
    }
    final direct = DateTime.tryParse(text);
    if (direct != null) {
      return direct;
    }
    final normalized = text
        .replaceAll('/', '-')
        .replaceAll('T', ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    return DateTime.tryParse(normalized);
  }

  List<String> _unknownKeys(Map<String, Object?> properties) {
    final known = <String>{
      ...ObsidianFrontmatter.tagKeys,
      ...ObsidianFrontmatter.aliasKeys,
      ...ObsidianFrontmatter.createdTimeKeys,
      ...ObsidianFrontmatter.updatedTimeKeys,
    }.map((key) => key.toLowerCase()).toSet();
    return <String>[
      for (final key in properties.keys)
        if (!known.contains(key.toLowerCase())) key,
    ];
  }

  // ------------------------------------------------------------ 保护区间

  /// 找出不能被当作语法的区间：围栏代码、缩进代码、行内代码、转义。
  ///
  /// 这些区间里的 `[[...]]` 与 `#tag` 只是文本。区间按**半开区间**返回并保证互不
  /// 重叠（行内代码会跳过已被围栏/缩进代码占用的位置）。
  List<ObsidianSyntaxSpan> _collectProtectedSpans(String content) {
    final spans = <ObsidianSyntaxSpan>[];
    final masked = List<bool>.filled(content.length, false);
    final lines = _lines(content);

    String? fenceChar;
    var fenceLength = 0;
    var fenceStart = 0;
    var indentedStart = -1;
    var indentedEnd = -1;
    var previousBlank = true;

    void closeIndented() {
      if (indentedStart >= 0) {
        spans.add(
          ObsidianSyntaxSpan(
            start: indentedStart,
            end: indentedEnd,
            kind: ObsidianSpanKind.indentedCode,
          ),
        );
        indentedStart = -1;
      }
    }

    for (final line in lines) {
      final text = line.text;
      if (fenceChar != null) {
        final match = RegExp(
          '^ {0,3}(${RegExp.escape(fenceChar)}{$fenceLength,})\\s*\$',
        ).firstMatch(text);
        if (match != null) {
          spans.add(
            ObsidianSyntaxSpan(
              start: fenceStart,
              end: line.end,
              kind: ObsidianSpanKind.fencedCode,
            ),
          );
          fenceChar = null;
          fenceLength = 0;
        }
        previousBlank = text.trim().isEmpty;
        continue;
      }

      final fenceMatch = RegExp('^ {0,3}(`{3,}|~{3,})').firstMatch(text);
      if (fenceMatch != null) {
        closeIndented();
        fenceChar = fenceMatch.group(1)!.substring(0, 1);
        fenceLength = fenceMatch.group(1)!.length;
        fenceStart = line.start;
        previousBlank = false;
        continue;
      }

      if (_indentedCode.hasMatch(text) && text.trim().isNotEmpty) {
        if (indentedStart < 0) {
          indentedStart = line.start;
        }
        indentedEnd = line.end;
        previousBlank = false;
        continue;
      }

      if (text.trim().isEmpty && indentedStart >= 0) {
        // 缩进代码块内部的空行属于代码，继续延伸；若后面不再是缩进行会在下一轮关闭。
        indentedEnd = line.end;
        previousBlank = true;
        continue;
      }

      closeIndented();
      previousBlank =
          text.trim().isEmpty || previousBlank && text.trim().isEmpty;
    }
    closeIndented();

    // 未闭合的围栏按 CommonMark 语义一直延伸到文档末尾：它后面的所有内容都
    // 是代码，`[[target]]`、`#tag` 都不该被当成链接或标签。
    if (fenceChar != null) {
      spans.add(
        ObsidianSyntaxSpan(
          start: fenceStart,
          end: content.length,
          kind: ObsidianSpanKind.fencedCode,
        ),
      );
      fenceChar = null;
      fenceLength = 0;
    }

    for (final span in spans) {
      for (var index = span.start;
          index < span.end && index < masked.length;
          index++) {
        masked[index] = true;
      }
    }

    // 行内代码：等长反引号配对（CommonMark 规则：闭合串长度必须完全相同）。
    var cursor = 0;
    while (cursor < content.length) {
      if (masked[cursor] || content.codeUnitAt(cursor) != 0x60) {
        cursor++;
        continue;
      }
      final runStart = cursor;
      while (cursor < content.length &&
          !masked[cursor] &&
          content.codeUnitAt(cursor) == 0x60) {
        cursor++;
      }
      final runLength = cursor - runStart;
      var probe = cursor;
      var closeAt = -1;
      while (probe < content.length) {
        if (masked[probe] || content.codeUnitAt(probe) != 0x60) {
          probe++;
          continue;
        }
        final closeStart = probe;
        while (probe < content.length &&
            !masked[probe] &&
            content.codeUnitAt(probe) == 0x60) {
          probe++;
        }
        if (probe - closeStart == runLength) {
          closeAt = closeStart;
          break;
        }
      }
      if (closeAt < 0) {
        continue;
      }
      final end = closeAt + runLength;
      spans.add(
        ObsidianSyntaxSpan(
          start: runStart,
          end: end,
          kind: ObsidianSpanKind.inlineCode,
        ),
      );
      for (var index = runStart; index < end; index++) {
        masked[index] = true;
      }
      cursor = end;
    }

    // 反斜杠转义：`\[`、`\#` 这类都不再是语法起点。
    for (var index = 0; index + 1 < content.length; index++) {
      if (masked[index] || content.codeUnitAt(index) != 0x5C) {
        continue;
      }
      if (!_isAsciiPunctuation(content.codeUnitAt(index + 1))) {
        continue;
      }
      spans.add(
        ObsidianSyntaxSpan(
          start: index,
          end: index + 2,
          kind: ObsidianSpanKind.escape,
        ),
      );
      masked[index] = true;
      masked[index + 1] = true;
      index++;
    }

    spans.sort((a, b) => a.start.compareTo(b.start));
    return spans;
  }

  List<_Line> _lines(String content) {
    final lines = <_Line>[];
    var start = 0;
    while (start <= content.length) {
      final newline = content.indexOf('\n', start);
      final end = newline < 0 ? content.length : newline;
      lines.add(
        _Line(
          start: start,
          end: end,
          text: content.substring(start, end),
        ),
      );
      if (newline < 0) {
        break;
      }
      start = newline + 1;
    }
    return lines;
  }

  bool _isAsciiPunctuation(int codeUnit) {
    if (codeUnit >= 0x21 && codeUnit <= 0x2F) {
      return true;
    }
    if (codeUnit >= 0x3A && codeUnit <= 0x40) {
      return true;
    }
    if (codeUnit >= 0x5B && codeUnit <= 0x60) {
      return true;
    }
    return codeUnit >= 0x7B && codeUnit <= 0x7E;
  }

  bool _overlaps(List<ObsidianSyntaxSpan> spans, int start, int end) {
    for (final span in spans) {
      if (span.start < end && start < span.end) {
        return true;
      }
    }
    return false;
  }

  // ------------------------------------------------------------------ 链接

  List<ObsidianLinkTarget> _collectLinks({
    required String content,
    required List<ObsidianSyntaxSpan> protectedSpans,
    required ObsidianParseRequest request,
    required List<ObsidianImportDiagnostic> diagnostics,
  }) {
    final links = <ObsidianLinkTarget>[];
    final notePath = request.identity.relativePath;
    final index = request.index;

    var cursor = 0;
    while (cursor < content.length) {
      if (_overlaps(protectedSpans, cursor, cursor + 1)) {
        cursor++;
        continue;
      }

      final char = content[cursor];

      // ![[嵌入]] 与 ![图片](目标)
      if (char == '!' && cursor + 1 < content.length) {
        final next = content[cursor + 1];
        if (next == '[' && content.startsWith('![[', cursor)) {
          final close = content.indexOf(']]', cursor + 3);
          if (close > 0 && !_overlaps(protectedSpans, cursor, close + 2)) {
            final raw = content.substring(cursor, close + 2);
            final inner = content.substring(cursor + 3, close);
            final parts = _splitWikiInner(inner);
            final target = _resolve(
              target: parts.target,
              notePath: notePath,
              index: index,
              vaultStyle: true,
            );
            final link = _buildWikiTarget(
              kind: ObsidianLinkKind.imageEmbed,
              span: ObsidianSyntaxSpan(
                start: cursor,
                end: close + 2,
                kind: ObsidianSpanKind.embed,
              ),
              rawText: raw,
              targetText: parts.target,
              alias: parts.alias,
              anchor: parts.anchor,
              resolution: target,
              diagnostics: diagnostics,
              sourceKey: request.identity.sourceKey,
              relativePath: notePath,
            );
            links.add(link);
            cursor = close + 2;
            continue;
          }
        }
        if (next == '[') {
          final parsed =
              _parseMarkdownLink(content, cursor + 1, rawStart: cursor);
          if (parsed != null &&
              !_overlaps(protectedSpans, cursor, parsed.end)) {
            final target = _resolve(
              target: parsed.target,
              notePath: notePath,
              index: index,
              vaultStyle: false,
            );
            links.add(
              _buildMarkdownTarget(
                kind: ObsidianLinkKind.markdownImage,
                start: cursor,
                parsed: parsed,
                resolution: target,
                diagnostics: diagnostics,
                sourceKey: request.identity.sourceKey,
                relativePath: notePath,
              ),
            );
            cursor = parsed.end;
            continue;
          }
        }
      }

      // [[双链]]
      if (char == '[' && content.startsWith('[[', cursor)) {
        final close = content.indexOf(']]', cursor + 2);
        if (close > 0 && !_overlaps(protectedSpans, cursor, close + 2)) {
          final raw = content.substring(cursor, close + 2);
          final inner = content.substring(cursor + 2, close);
          final parts = _splitWikiInner(inner);
          final resolution = _resolve(
            target: parts.target,
            notePath: notePath,
            index: index,
            vaultStyle: true,
          );
          links.add(
            _buildWikiTarget(
              kind: ObsidianLinkKind.wikilink,
              span: ObsidianSyntaxSpan(
                start: cursor,
                end: close + 2,
                kind: ObsidianSpanKind.wikilink,
              ),
              rawText: raw,
              targetText: parts.target,
              alias: parts.alias,
              anchor: parts.anchor,
              resolution: resolution,
              diagnostics: diagnostics,
              sourceKey: request.identity.sourceKey,
              relativePath: notePath,
            ),
          );
          cursor = close + 2;
          continue;
        }
      }

      // [文字](目标)
      if (char == '[') {
        final parsed = _parseMarkdownLink(content, cursor);
        if (parsed != null && !_overlaps(protectedSpans, cursor, parsed.end)) {
          final resolution = _resolve(
            target: parsed.target,
            notePath: notePath,
            index: index,
            vaultStyle: false,
          );
          links.add(
            _buildMarkdownTarget(
              kind: ObsidianLinkKind.markdownLink,
              start: cursor,
              parsed: parsed,
              resolution: resolution,
              diagnostics: diagnostics,
              sourceKey: request.identity.sourceKey,
              relativePath: notePath,
            ),
          );
          cursor = parsed.end;
          continue;
        }
      }

      cursor++;
    }

    return links;
  }

  _WikiParts _splitWikiInner(String inner) {
    var body = inner;
    var alias = '';
    final pipe = body.indexOf('|');
    if (pipe >= 0) {
      alias = body.substring(pipe + 1).trim();
      body = body.substring(0, pipe);
    }
    var anchor = '';
    final hash = body.indexOf('#');
    if (hash >= 0) {
      anchor = body.substring(hash + 1).trim();
      body = body.substring(0, hash);
    }
    return _WikiParts(
      target: body.trim(),
      alias: alias,
      anchor: anchor,
    );
  }

  _ParsedMarkdownLink? _parseMarkdownLink(
    String content,
    int start, {
    int? rawStart,
  }) {
    if (start >= content.length || content[start] != '[') {
      return null;
    }
    var depth = 0;
    var cursor = start;
    var labelEnd = -1;
    while (cursor < content.length) {
      final char = content[cursor];
      if (char == r'\') {
        cursor += 2;
        continue;
      }
      if (char == '[') {
        depth++;
      } else if (char == ']') {
        depth--;
        if (depth == 0) {
          labelEnd = cursor;
          break;
        }
      } else if (char == '\n' && depth == 0) {
        return null;
      }
      cursor++;
    }
    if (labelEnd < 0 || labelEnd + 1 >= content.length) {
      return null;
    }
    if (content[labelEnd + 1] != '(') {
      return null;
    }

    var parenDepth = 0;
    var probe = labelEnd + 1;
    var closeAt = -1;
    while (probe < content.length) {
      final char = content[probe];
      if (char == r'\') {
        probe += 2;
        continue;
      }
      if (char == '(') {
        parenDepth++;
      } else if (char == ')') {
        parenDepth--;
        if (parenDepth == 0) {
          closeAt = probe;
          break;
        }
      } else if (char == '\n') {
        return null;
      }
      probe++;
    }
    if (closeAt < 0) {
      return null;
    }

    final label = content.substring(start + 1, labelEnd);
    final rawTarget = content.substring(labelEnd + 2, closeAt);
    final cleaned = _cleanMarkdownTarget(rawTarget);
    return _ParsedMarkdownLink(
      label: label,
      target: cleaned.target,
      anchor: cleaned.anchor,
      end: closeAt + 1,
      raw: content.substring(rawStart ?? start, closeAt + 1),
    );
  }

  /// 去掉 `<...>` 包裹与 `"标题"` 尾巴，并把 `#锚点` 从文件目标里拆出来。
  ///
  /// 只按**字面** `#` 拆分：`%23` 是文件名里的井号，解码发生在路径规范化阶段，
  /// 不能在这里提前当成锚点分隔符。
  _CleanedMarkdownTarget _cleanMarkdownTarget(String raw) {
    var target = raw.trim();
    if (target.startsWith('<')) {
      final close = target.indexOf('>');
      if (close > 0) {
        target = target.substring(1, close).trim();
      }
    } else {
      final space = target.indexOf(RegExp(r'\s'));
      if (space > 0) {
        target = target.substring(0, space);
      }
    }
    target = target.trim();
    final hash = target.indexOf('#');
    if (hash < 0) {
      return _CleanedMarkdownTarget(target: target, anchor: '');
    }
    return _CleanedMarkdownTarget(
      target: target.substring(0, hash).trim(),
      anchor: target.substring(hash + 1).trim(),
    );
  }

  _ResolvedTarget _resolve({
    required String target,
    required ObsidianRelativePath notePath,
    required ObsidianVaultIndex index,
    required bool vaultStyle,
  }) {
    final text = target.trim();
    if (text.isEmpty) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.selfAnchor,
      );
    }
    if (text.startsWith('#')) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.selfAnchor,
      );
    }
    if (_driveLetter.hasMatch(text)) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.missing,
        outsideVault: true,
      );
    }
    if (_externalScheme.hasMatch(text)) {
      return const _ResolvedTarget(resolution: ObsidianLinkResolution.external);
    }

    final path = vaultStyle
        ? ObsidianRelativePath.fromVaultLink(text)
        : ObsidianRelativePath.resolveRelative(notePath, text);
    if (path == null) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.missing,
        outsideVault: true,
      );
    }

    final direct = index.exact(path.value);
    if (direct != null) {
      return _ResolvedTarget(
        resolution: ObsidianLinkResolution.resolved,
        path: path,
        file: direct,
      );
    }
    if (path.extension.isEmpty) {
      final withExtension = index.exact('${path.value}.md');
      if (withExtension != null) {
        return _ResolvedTarget(
          resolution: ObsidianLinkResolution.resolved,
          path: withExtension.relativePath,
          file: withExtension,
        );
      }
    }

    var candidates = _stemCandidates(
      index: index,
      path: path,
      directory: _explicitDirectoryOf(text, path),
      vaultStyle: vaultStyle,
    );
    if (candidates.length > 1) {
      // 链接里往往不带目录（`[[重名]]`），能用来消歧的只有当前笔记所在目录：
      // Obsidian 也是先在同一目录里找。不能拿 `path.directory` 判断，那时它
      // 是空串，等于没做消歧。
      final scoped = candidates
          .where((file) => file.relativePath.directory == notePath.directory)
          .toList(growable: false);
      if (scoped.isNotEmpty) {
        candidates = scoped;
      }
    }
    if (candidates.length == 1) {
      final file = candidates.single;
      return _ResolvedTarget(
        resolution: ObsidianLinkResolution.resolved,
        path: file.relativePath,
        file: file,
      );
    }
    if (candidates.length > 1) {
      final paths = candidates
          .map((file) => file.relativePath.value)
          .toList(growable: false)
        ..sort();
      return _ResolvedTarget(
        resolution: ObsidianLinkResolution.ambiguous,
        candidates: paths,
      );
    }

    final loose = _stemCandidates(
      index: index,
      path: path,
      directory: _explicitDirectoryOf(text, path),
      vaultStyle: vaultStyle,
      ignoreCase: true,
    );
    if (loose.isNotEmpty) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.missing,
        caseMismatch: true,
      );
    }
    // 目标是首版不支持的附件类型（PDF、音频、视频、Canvas）且文件不在快照里：
    // 这是「格式不支持」，不是「图片缺失」。按 imageMissing 报会让用户去补一张
    // 永远补不上的图；按 unsupportedAttachment 报才是可执行的结论。
    if (ObsidianVaultFile.kindForExtension(path.extension) ==
        ObsidianFileKind.attachment) {
      return const _ResolvedTarget(
        resolution: ObsidianLinkResolution.unsupported,
      );
    }
    return const _ResolvedTarget(resolution: ObsidianLinkResolution.missing);
  }

  /// 精确路径没命中时，按文件名主干找候选。
  ///
  /// 这里有三条硬约束，缺一条就会把链接错连到别的文件上：
  ///
  /// 1. **用户写了目录的链接只在那个目录里找**。`[[missing/target.md]]` 找不到
  ///    `missing/target.md` 时，绝不能退化成「全库找 `target.md`」——用户写明了
  ///    目录，说明目标就在那儿，退成全库搜索会把 `other/target.md` 错连上去。
  ///    只有链接里**没写目录**（`[[重名]]`、`[目标](目标.md)`）时才允许全库按名
  ///    字找，此时由调用方再用当前笔记所在目录消歧。
  /// 2. **扩展名必须一致**（链接没写扩展名时按 Markdown 处理）。`![[photo.png]]`
  ///    不能连到 `images/photo.jpg`：类型不同，导入时要么变成坏图，要么把 jpg
  ///    当成 png 复制。
  /// 3. **媒体链接的候选类型必须匹配**，交给调用方（[_buildWikiTarget] /
  ///    [_buildMarkdownTarget]）按 `kind` 再收敛一次。
  ///
  /// [directory] 是**链接文本里显式写出的目录**，不是解析后的目录：相对链接的
  /// 解析结果天然带着笔记所在目录，拿它当约束会让 `[目标](目标.md)` 这种同目录
  /// 简写永远找不到根目录下的目标。
  ///
  /// [directory] 为 null 表示**没有目录约束**（链接里没写目录，允许全库按名字
  /// 找，再由调用方用当前笔记目录消歧）；空串表示**显式指定 vault 根目录**
  /// （`[x](../target.md)`、`[[/target.md]]` 解析后落在根目录，就只在根目录里
  /// 找）。这两者必须分开：早先用空串同时表示两种含义，导致显式根目录的链接
  /// 找不到时退化成全库搜索，把 `other/target.md` 错连上去。
  List<ObsidianVaultFile> _stemCandidates({
    required ObsidianVaultIndex index,
    required ObsidianRelativePath path,
    required String? directory,
    required bool vaultStyle,
    bool ignoreCase = false,
  }) {
    final extension = path.extension.isEmpty ? 'md' : path.extension;
    final stem = path.stem;
    final matches =
        ignoreCase ? index.byStemIgnoringCase(stem) : index.byStem(stem);
    return matches
        .where((file) => file.relativePath.extension == extension)
        .where((file) {
      if (directory == null) {
        return true;
      }
      return file.relativePath.directory == directory;
    }).toList(growable: false);
  }

  /// 链接文本里显式写出的目录；没写目录时返回 null。
  ///
  /// 判据是「原始目标文本里有没有路径分隔符」：`[[missing/target.md]]`、
  /// `[[missing\target.md]]` 写了目录，`[[target]]` 没写。分隔符按契约里冻结的
  /// 规则统一处理 —— 反斜杠在 Obsidian 里同样表示目录层级，只认 `/` 会让
  /// `[[missing\target.md]]` 被当成无目录链接，退化成全库搜索。
  ///
  /// `..` 这类只表示上跳的段也算写了路径，此时用解析后的目录
  /// （`[x](../target.md)` 从 `笔记/a.md` 出发解析到根目录，就该在根目录找）。
  String? _explicitDirectoryOf(String target, ObsidianRelativePath path) {
    if (!target.contains('/') && !target.contains(r'\')) {
      return null;
    }
    return path.directory;
  }

  ObsidianLinkTarget _buildWikiTarget({
    required ObsidianLinkKind kind,
    required ObsidianSyntaxSpan span,
    required String rawText,
    required String targetText,
    required String alias,
    required String anchor,
    required _ResolvedTarget resolution,
    required List<ObsidianImportDiagnostic> diagnostics,
    required String sourceKey,
    required ObsidianRelativePath relativePath,
  }) {
    var finalKind = kind;
    var finalResolution = resolution;
    var degraded = false;

    if (kind == ObsidianLinkKind.imageEmbed && resolution.file != null) {
      final fileKind = resolution.file!.kind;
      if (fileKind == ObsidianFileKind.markdown) {
        // ![[另一篇笔记]]：首版降级成普通引用。
        finalKind = ObsidianLinkKind.noteEmbed;
        degraded = true;
      } else if (fileKind != ObsidianFileKind.image) {
        finalResolution = const _ResolvedTarget(
          resolution: ObsidianLinkResolution.unsupported,
        );
      }
    }

    _emitLinkDiagnostics(
      resolution: finalResolution,
      kind: finalKind,
      anchor: anchor,
      degraded: degraded,
      targetText: targetText,
      span: span,
      diagnostics: diagnostics,
      sourceKey: sourceKey,
      relativePath: relativePath,
    );

    return ObsidianLinkTarget(
      kind: finalKind,
      span: span,
      rawText: rawText,
      target: targetText,
      resolution: finalResolution.resolution,
      alias: alias,
      anchor: anchor,
      resolvedRelativePath: finalResolution.path,
      candidates: finalResolution.candidates,
      degraded: degraded,
    );
  }

  ObsidianLinkTarget _buildMarkdownTarget({
    required ObsidianLinkKind kind,
    required int start,
    required _ParsedMarkdownLink parsed,
    required _ResolvedTarget resolution,
    required List<ObsidianImportDiagnostic> diagnostics,
    required String sourceKey,
    required ObsidianRelativePath relativePath,
  }) {
    var finalResolution = resolution;
    const degraded = false;

    if (kind == ObsidianLinkKind.markdownImage && resolution.file != null) {
      if (resolution.file!.kind != ObsidianFileKind.image) {
        finalResolution = const _ResolvedTarget(
          resolution: ObsidianLinkResolution.unsupported,
        );
      }
    }

    final span = ObsidianSyntaxSpan(
      start: start,
      end: parsed.end,
      kind: kind == ObsidianLinkKind.markdownImage
          ? ObsidianSpanKind.markdownImage
          : ObsidianSpanKind.markdownLink,
    );

    _emitLinkDiagnostics(
      resolution: finalResolution,
      kind: kind,
      anchor: parsed.anchor,
      degraded: degraded,
      targetText: parsed.target,
      span: span,
      diagnostics: diagnostics,
      sourceKey: sourceKey,
      relativePath: relativePath,
    );

    return ObsidianLinkTarget(
      kind: kind,
      span: span,
      rawText: parsed.raw,
      target: parsed.target,
      resolution: finalResolution.resolution,
      alias: parsed.label,
      anchor: parsed.anchor,
      resolvedRelativePath: finalResolution.path,
      candidates: finalResolution.candidates,
    );
  }

  void _emitLinkDiagnostics({
    required _ResolvedTarget resolution,
    required ObsidianLinkKind kind,
    required String anchor,
    required bool degraded,
    required String targetText,
    required ObsidianSyntaxSpan span,
    required List<ObsidianImportDiagnostic> diagnostics,
    required String sourceKey,
    required ObsidianRelativePath relativePath,
  }) {
    final isMedia = kind == ObsidianLinkKind.imageEmbed ||
        kind == ObsidianLinkKind.markdownImage;

    switch (resolution.resolution) {
      case ObsidianLinkResolution.ambiguous:
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.linkAmbiguous,
            message: '目标「$targetText」有多个候选文件，保留原文未转换',
            sourceKey: sourceKey,
            relativePath: relativePath,
            span: span,
          ),
        );
      case ObsidianLinkResolution.missing:
        if (resolution.outsideVault) {
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.linkOutsideVault,
              message: '目标「$targetText」指向 vault 之外，未读取',
              sourceKey: sourceKey,
              relativePath: relativePath,
              span: span,
            ),
          );
        } else if (resolution.caseMismatch) {
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.linkCaseMismatch,
              message: '目标「$targetText」只存在大小写不同的文件，未自动合并',
              sourceKey: sourceKey,
              relativePath: relativePath,
              span: span,
            ),
          );
        } else {
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: isMedia
                  ? ObsidianDiagnosticCode.imageMissing
                  : ObsidianDiagnosticCode.linkMissing,
              message: isMedia
                  ? '图片「$targetText」在 vault 中找不到，保留原文'
                  : '目标笔记「$targetText」找不到，保留原文',
              sourceKey: sourceKey,
              relativePath: relativePath,
              span: span,
            ),
          );
        }
      case ObsidianLinkResolution.unsupported:
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.unsupportedAttachment,
            message: '「$targetText」是首版不支持的附件格式，保留原文',
            sourceKey: sourceKey,
            relativePath: relativePath,
            span: span,
          ),
        );
      case ObsidianLinkResolution.resolved:
      case ObsidianLinkResolution.external:
      case ObsidianLinkResolution.selfAnchor:
        break;
    }

    if (degraded) {
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.noteEmbedDegraded,
          message: '嵌入的笔记「$targetText」已降级为普通引用',
          severity: ObsidianDiagnosticSeverity.info,
          sourceKey: sourceKey,
          relativePath: relativePath,
          span: span,
        ),
      );
    }

    if (anchor.isNotEmpty &&
        resolution.resolution == ObsidianLinkResolution.resolved &&
        !isMedia) {
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.linkUnsupportedAnchor,
          message: '段落定位「#$anchor」首版不支持，只定位到笔记',
          severity: ObsidianDiagnosticSeverity.info,
          sourceKey: sourceKey,
          relativePath: relativePath,
          span: span,
        ),
      );
    }
  }

  // -------------------------------------------------------------------- 标签

  List<ObsidianTagHit> _collectTags(
    String content,
    List<ObsidianSyntaxSpan> protectedSpans,
    List<ObsidianLinkTarget> links,
  ) {
    final linkSpans = <ObsidianSyntaxSpan>[
      for (final link in links) link.span,
    ];
    final hits = <ObsidianTagHit>[];
    final seen = <String>{};
    for (final match in tagMatchesOutsideUrls(content)) {
      if (_overlaps(protectedSpans, match.start, match.end)) {
        continue;
      }
      if (_overlaps(linkSpans, match.start, match.end)) {
        continue;
      }
      final tag = match.group(1);
      if (tag == null || tag.isEmpty || seen.contains(tag)) {
        continue;
      }
      seen.add(tag);
      hits.add(
        ObsidianTagHit(
          tag: tag,
          span: ObsidianSyntaxSpan(
            start: match.start,
            end: match.end,
            kind: ObsidianSpanKind.tag,
          ),
        ),
      );
    }
    return hits;
  }

  // ---------------------------------------------------------------- 不支持语法

  /// 首版不支持的插件查询块语言。
  static const Set<String> _pluginFenceLanguages = <String>{
    'dataview',
    'dataviewjs',
    'query',
    'tasks',
    'calendar',
    'chart',
    'kanban',
    'excalidraw',
  };

  /// 找出首版不支持的 Obsidian 专有语法，只发诊断、不改正文。
  ///
  /// 这些内容都**原样保留**：插件查询块、数学公式、`%%` 注释在 InkPaper 里既不会
  /// 执行也不会渲染成想要的样子，但删掉等于丢用户数据。诊断的唯一用途是让预览能
  /// 如实列出「不支持项」——不报的话 `ObsidianImportPlan.unsupportedCount` 恒为 0，
  /// 预览会声称这是一次完整迁移。
  void _collectUnsupportedSyntax({
    required String content,
    required List<ObsidianSyntaxSpan> protectedSpans,
    required List<ObsidianImportDiagnostic> diagnostics,
    required String sourceKey,
    required ObsidianRelativePath relativePath,
  }) {
    for (final span in protectedSpans) {
      if (span.kind != ObsidianSpanKind.fencedCode) {
        continue;
      }
      final language = _fenceLanguage(span.slice(content));
      if (!_pluginFenceLanguages.contains(language)) {
        continue;
      }
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.unsupportedSyntax,
          message: '插件查询块「$language」首版不执行，保留原文',
          sourceKey: sourceKey,
          relativePath: relativePath,
          span: span,
        ),
      );
    }

    final masked = List<bool>.filled(content.length, false);
    for (final span in protectedSpans) {
      final end = span.end < content.length ? span.end : content.length;
      for (var index = span.start; index < end; index++) {
        masked[index] = true;
      }
    }

    _collectDelimitedUnsupported(
      content: content,
      masked: masked,
      delimiter: r'$$',
      message: '数学公式首版不渲染，保留原文',
      sourceKey: sourceKey,
      relativePath: relativePath,
      diagnostics: diagnostics,
    );
    _collectDelimitedUnsupported(
      content: content,
      masked: masked,
      delimiter: '%%',
      message: 'Obsidian 注释首版不识别，保留原文',
      sourceKey: sourceKey,
      relativePath: relativePath,
      diagnostics: diagnostics,
    );
  }

  /// 扫一对定界符之间的内容（数学块、注释），跳过代码区间。
  void _collectDelimitedUnsupported({
    required String content,
    required List<bool> masked,
    required String delimiter,
    required String message,
    required String sourceKey,
    required ObsidianRelativePath relativePath,
    required List<ObsidianImportDiagnostic> diagnostics,
  }) {
    var cursor = 0;
    while (cursor < content.length) {
      final open = content.indexOf(delimiter, cursor);
      if (open < 0) {
        return;
      }
      if (masked[open]) {
        cursor = open + 1;
        continue;
      }
      final close = content.indexOf(delimiter, open + delimiter.length);
      if (close < 0 || masked[close]) {
        cursor = open + 1;
        continue;
      }
      // 这里不给 span：数学块和注释既不是围栏代码也不是行内代码，硬塞一个现有的
      // 区间类型会让预览把位置标错。诊断只负责「有一条不支持项」，定位留给后续
      // 需要时再补专门的区间类型。
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.unsupportedSyntax,
          message: message,
          sourceKey: sourceKey,
          relativePath: relativePath,
        ),
      );
      cursor = close + delimiter.length;
    }
  }

  /// 取围栏块的信息串（``` 后面的语言名），没有则返回空串。
  String _fenceLanguage(String block) {
    final firstBreak = block.indexOf('\n');
    final firstLine = firstBreak < 0 ? block : block.substring(0, firstBreak);
    final trimmed = firstLine.trimLeft();
    var index = 0;
    while (index < trimmed.length &&
        (trimmed[index] == '`' || trimmed[index] == '~')) {
      index++;
    }
    final info = trimmed.substring(index).trim();
    if (info.isEmpty) {
      return '';
    }
    final space = info.indexOf(RegExp(r'\s'));
    return (space < 0 ? info : info.substring(0, space)).toLowerCase();
  }

  // -------------------------------------------------------------------- 标题

  /// 正文第一个非空行是 H1 时返回它的文字。
  String? _leadingHeading(String content) {
    for (final line in _lines(content)) {
      final text = line.text.trim();
      if (text.isEmpty) {
        continue;
      }
      if (!text.startsWith('# ')) {
        return null;
      }
      return text.substring(2).trim();
    }
    return null;
  }
}

/// 解析结果里的时间字段来源。
enum _TimeKind { created, updated }

/// frontmatter 的拆分结果。
class _FrontmatterSplit {
  const _FrontmatterSplit({
    required this.offset,
    required this.bodyStart,
    this.rawBlock,
    this.yamlText,
  });

  /// BOM 占用的字节数（0 或 1）。
  final int offset;

  /// 正文起始偏移（跳过 frontmatter 与闭合行）。
  final int bodyStart;

  /// 原始 frontmatter 块（含首尾 `---`），没有则为 null。
  final String? rawBlock;

  /// 首尾分隔行之间的 YAML 文本。
  final String? yamlText;
}

class _Line {
  const _Line({required this.start, required this.end, required this.text});

  final int start;

  final int end;

  final String text;
}

class _WikiParts {
  const _WikiParts({
    required this.target,
    required this.alias,
    required this.anchor,
  });

  final String target;

  final String alias;

  final String anchor;
}

class _ParsedMarkdownLink {
  const _ParsedMarkdownLink({
    required this.label,
    required this.target,
    required this.anchor,
    required this.end,
    required this.raw,
  });

  final String label;

  final String target;

  final String anchor;

  final int end;

  final String raw;
}

/// `(...)` 里拆出来的文件目标与锚点。
class _CleanedMarkdownTarget {
  const _CleanedMarkdownTarget({required this.target, required this.anchor});

  final String target;

  final String anchor;
}

class _ResolvedTarget {
  const _ResolvedTarget({
    required this.resolution,
    this.path,
    this.file,
    this.candidates = const <String>[],
    this.outsideVault = false,
    this.caseMismatch = false,
  });

  final ObsidianLinkResolution resolution;

  final ObsidianRelativePath? path;

  final ObsidianVaultFile? file;

  final List<String> candidates;

  final bool outsideVault;

  final bool caseMismatch;
}
