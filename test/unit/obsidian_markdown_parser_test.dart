import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';

const ObsidianMarkdownParserImpl _parser = ObsidianMarkdownParserImpl();

ObsidianVaultFile _file(String path, {String? fingerprint}) {
  return ObsidianVaultFile.infer(
    relativePath: ObsidianRelativePath(path),
    fingerprint: fingerprint ?? 'fp:$path',
  );
}

ObsidianVaultIndex _index(List<String> paths) {
  return ObsidianVaultIndex(paths.map(_file));
}

ObsidianParseRequest _request(
  String markdown, {
  String path = '笔记/测试.md',
  List<String> vaultPaths = const <String>[],
  ObsidianImportOptions options = const ObsidianImportOptions(),
  String sourceId = 'src-1',
}) {
  final index = _index(<String>[path, ...vaultPaths]);
  return ObsidianParseRequest(
    markdown: markdown,
    identity: ObsidianNoteIdentity(
      sourceId: sourceId,
      relativePath: ObsidianRelativePath(path),
    ),
    fileFingerprint: 'fp:$path',
    index: index,
    options: options,
    importTime: DateTime(2026, 12, 5, 10),
  );
}

ObsidianParseResult _parse(
  String markdown, {
  String path = '笔记/测试.md',
  List<String> vaultPaths = const <String>[],
  ObsidianImportOptions options = const ObsidianImportOptions(),
}) {
  return _parser.parse(
    _request(
      markdown,
      path: path,
      vaultPaths: vaultPaths,
      options: options,
    ),
  );
}

ObsidianNoteDraft _draft(
  String markdown, {
  String path = '笔记/测试.md',
  List<String> vaultPaths = const <String>[],
  ObsidianImportOptions options = const ObsidianImportOptions(),
}) {
  final result = _parse(
    markdown,
    path: path,
    vaultPaths: vaultPaths,
    options: options,
  );
  final draft = result.draft;
  expect(draft, isNotNull, reason: '解析应当产出草稿：$markdown');
  return draft!;
}

List<ObsidianDiagnosticCode> _codes(ObsidianParseResult result) {
  return result.diagnostics.map((item) => item.code).toList(growable: false);
}

void main() {
  group('frontmatter', () {
    test('OP-01 合法 YAML 提取标签别名与时间，正文不含属性块', () {
      final draft = _draft(
        '---\n'
        'title: 会议记录\n'
        'tags:\n'
        '  - 工作/项目\n'
        '  - 读书笔记\n'
        'aliases: [例会, 周会]\n'
        'created: 2026-11-20 09:30:00\n'
        'updated: 2026-11-21\n'
        '---\n'
        '正文第一段\n',
      );

      expect(draft.title, '测试');
      expect(draft.content, '正文第一段\n');
      expect(draft.rawMarkdown, startsWith('---'));
      expect(draft.frontmatter.present, isTrue);
      expect(draft.frontmatter.isValid, isTrue);
      expect(draft.frontmatter.tags, <String>['工作/项目', '读书笔记']);
      expect(draft.frontmatter.aliases, <String>['例会', '周会']);
      expect(draft.createdAt, DateTime(2026, 11, 20, 9, 30));
      expect(draft.updatedAt, DateTime(2026, 11, 21));
      expect(draft.tags, containsAll(<String>['工作/项目', '读书笔记']));
    });

    test('OP-02 非法 YAML 保留原文块且不吞正文', () {
      final result = _parse(
        '---\n'
        'tags: [未闭合\n'
        '---\n'
        '正文还在\n',
      );

      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.frontmatterInvalid),
      );
      final draft = result.draft!;
      expect(draft.content, '正文还在\n');
      expect(draft.frontmatter.isValid, isFalse);
      expect(draft.frontmatter.needsRawBlockInBody, isTrue);
      expect(draft.frontmatter.preservedBlock, contains('tags: [未闭合'));
    });

    test('OP-03 未知属性要求原文保留', () {
      final draft = _draft(
        '---\n'
        'tags: 随笔\n'
        'rating: 5\n'
        'source: 某处\n'
        '---\n'
        '正文\n',
      );

      expect(draft.frontmatter.unknownKeys, <String>['rating', 'source']);
      expect(draft.frontmatter.needsRawBlockInBody, isTrue);
      expect(draft.tags, <String>['随笔']);
    });

    test('OP-04 已知属性也原文保留属性块', () {
      final draft = _draft(
        '---\n'
        'tags: 随笔\n'
        'created: 2026-01-02\n'
        '---\n'
        '正文\n',
      );

      // 属性被识别成 tags/created 不代表信息已经无损落地：`aliases` 只是辅助
      // 信息，时间字段也可能不参与导入。原始块一律由调用方作为 YAML 代码块
      // 附在正文末尾，宁可多一段可读原文，也不静默丢字段。
      expect(draft.frontmatter.unknownKeys, isEmpty);
      expect(draft.frontmatter.needsRawBlockInBody, isTrue);
      expect(
        draft.frontmatter.preservedBlock,
        '---\ntags: 随笔\ncreated: 2026-01-02\n---',
      );
    });

    test('OP-05 非映射 YAML 视为非法但保留原文', () {
      final result = _parse('---\n- 只是列表\n- 第二项\n---\n正文\n');

      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.frontmatterNotMapping),
      );
      expect(result.draft!.content, '正文\n');
      expect(result.draft!.frontmatter.needsRawBlockInBody, isTrue);
    });

    test('OP-06 没有闭合分隔行时按正文处理', () {
      final draft = _draft('---\n这是正文而不是属性\n');

      expect(draft.frontmatter.present, isFalse);
      expect(draft.content, '---\n这是正文而不是属性\n');
    });

    test('OP-07 时间字段优先 created，不看 mtime', () {
      final draft = _draft(
        '---\n'
        'mtime: 2026-03-03\n'
        'created: 2026-01-01\n'
        '---\n'
        '正文\n',
      );

      expect(draft.createdAt, DateTime(2026));
      expect(draft.updatedAt, DateTime(2026, 3, 3));
    });

    test('OP-08 只有 mtime 时不用它充当创建时间', () {
      final result = _parse('---\nmtime: 2026-03-03\n---\n正文\n');

      expect(result.draft!.createdAt, isNull);
      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.timeMissing),
      );
    });

    test('OP-09 时间无法识别时给出警告并留空', () {
      final result = _parse('---\ncreated: 前天下午\n---\n正文\n');

      expect(result.draft!.createdAt, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.timeInvalid));
    });

    test('OP-10 preserveTime 关闭时不取属性时间', () {
      final draft = _draft(
        '---\ncreated: 2026-01-01\n---\n正文\n',
        options: const ObsidianImportOptions(preserveTime: false),
      );

      expect(draft.createdAt, isNull);
    });

    test('OP-11 BOM 不影响属性识别', () {
      final draft = _draft('\uFEFF---\ntags: 随笔\n---\n正文\n');

      expect(draft.frontmatter.present, isTrue);
      expect(draft.content, '正文\n');
      expect(draft.tags, <String>['随笔']);
    });
  });

  group('代码与转义保护', () {
    test('OP-12 围栏代码里的双链与标签不被识别', () {
      final draft = _draft(
        '```dart\n'
        'final a = [[不是链接]];\n'
        '// #不是标签\n'
        '```\n'
        '真正的 #真标签\n',
        vaultPaths: <String>['不是链接.md'],
      );

      expect(draft.links, isEmpty);
      expect(draft.tags, <String>['真标签']);
      expect(
        draft.protectedSpans.map((span) => span.kind),
        contains(ObsidianSpanKind.fencedCode),
      );
    });

    test('OP-13 波浪号围栏与更长的反引号围栏都算代码', () {
      final draft = _draft(
        '~~~\n[[甲]]\n~~~\n'
        '````\n[[乙]]\n````\n'
        '#真标签\n',
        vaultPaths: <String>['甲.md', '乙.md'],
      );

      expect(draft.links, isEmpty);
      expect(draft.tags, <String>['真标签']);
    });

    test('OP-14 行内代码里的伪语法不被识别', () {
      final draft = _draft(
        '看 `[[不是链接]]` 与 `#不是标签`，还有 #真标签\n',
        vaultPaths: <String>['不是链接.md'],
      );

      expect(draft.links, isEmpty);
      expect(draft.tags, <String>['真标签']);
      expect(
        draft.protectedSpans.map((span) => span.kind),
        contains(ObsidianSpanKind.inlineCode),
      );
    });

    test('OP-15 缩进代码块里的伪语法不被识别', () {
      final draft = _draft(
        '正文\n\n'
        '    [[不是链接]] #不是标签\n'
        '\n'
        '结尾 #真标签\n',
        vaultPaths: <String>['不是链接.md'],
      );

      expect(draft.links, isEmpty);
      expect(draft.tags, <String>['真标签']);
      expect(
        draft.protectedSpans.map((span) => span.kind),
        contains(ObsidianSpanKind.indentedCode),
      );
    });

    test('OP-16 反斜杠转义的双链与标签保持文本', () {
      final draft = _draft(
        r'\[[不是链接]] 与 \#不是标签',
        vaultPaths: <String>['不是链接.md'],
      );

      expect(draft.links, isEmpty);
      expect(draft.tags, isEmpty);
      expect(
        draft.protectedSpans.map((span) => span.kind),
        contains(ObsidianSpanKind.escape),
      );
    });

    test('OP-17 代码块内的井号标题不被当作标题', () {
      final draft = _draft('```\n# 注释\n```\n正文\n');

      expect(draft.leadingHeading, isNull);
    });
  });

  group('链接解析', () {
    test('OP-18 双链按名称唯一匹配并保留别名', () {
      final draft = _draft(
        '见 [[另一篇笔记|别名]] 与 [[另一篇笔记]]',
        vaultPaths: <String>['另一篇笔记.md'],
      );

      expect(draft.links, hasLength(2));
      final first = draft.links.first;
      expect(first.kind, ObsidianLinkKind.wikilink);
      expect(first.resolution, ObsidianLinkResolution.resolved);
      expect(first.alias, '别名');
      expect(first.target, '另一篇笔记');
      expect(first.resolvedRelativePath?.value, '另一篇笔记.md');
      expect(first.rawText, '[[另一篇笔记|别名]]');
    });

    test('OP-19 双链可用 vault 路径定位到子目录', () {
      final draft = _draft(
        '[[目录/深层/目标]]',
        vaultPaths: <String>['目录/深层/目标.md'],
      );

      expect(draft.links.single.resolution, ObsidianLinkResolution.resolved);
      expect(
        draft.links.single.resolvedRelativePath?.value,
        '目录/深层/目标.md',
      );
    });

    test('OP-20 重名目标判歧义且不猜', () {
      final result = _parse(
        '[[重名]]',
        vaultPaths: <String>['甲/重名.md', '乙/重名.md'],
      );

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.ambiguous,
      );
      expect(
        result.draft!.links.single.candidates,
        <String>['乙/重名.md', '甲/重名.md'],
      );
      expect(_codes(result), contains(ObsidianDiagnosticCode.linkAmbiguous));
    });

    test('OP-21 同目录重名时优先同目录候选', () {
      final draft = _draft(
        '[[重名]]',
        path: '甲/当前.md',
        vaultPaths: <String>['甲/重名.md', '乙/重名.md'],
      );

      expect(draft.links.single.resolution, ObsidianLinkResolution.resolved);
      expect(draft.links.single.resolvedRelativePath?.value, '甲/重名.md');
    });

    test('OP-22 缺失目标保留原文并给出诊断', () {
      final result = _parse('[[不存在的笔记]]');

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
      expect(_codes(result), contains(ObsidianDiagnosticCode.linkMissing));
      expect(result.draft!.content, contains('[[不存在的笔记]]'));
    });

    test('OP-23 仅大小写不同不静默合并', () {
      final result = _parse(
        '[[目标a]]',
        vaultPaths: <String>['目标A.md'],
      );

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
      expect(_codes(result), contains(ObsidianDiagnosticCode.linkCaseMismatch));
    });

    test('OP-24 标题与块定位只定位到笔记并提示', () {
      final result = _parse(
        '[[目标#小节]] 与 [[目标#^块]]',
        vaultPaths: <String>['目标.md'],
      );

      expect(result.draft!.links, hasLength(2));
      for (final link in result.draft!.links) {
        expect(link.resolution, ObsidianLinkResolution.resolved);
        expect(link.anchor, isNotEmpty);
      }
      expect(
        _codes(result).where(
          (code) => code == ObsidianDiagnosticCode.linkUnsupportedAnchor,
        ),
        hasLength(2),
      );
    });

    test('OP-25 纯锚点链接不指向文件', () {
      final draft = _draft('[[#本文小节]]');

      expect(draft.links.single.resolution, ObsidianLinkResolution.selfAnchor);
    });

    test('OP-26 Markdown 相对链接按笔记目录解析', () {
      final draft = _draft(
        '[兄弟](./兄弟.md) 与 [上级](../上层.md)',
        path: '目录/子/当前.md',
        vaultPaths: <String>['目录/子/兄弟.md', '目录/上层.md'],
      );

      expect(draft.links, hasLength(2));
      expect(draft.links[0].kind, ObsidianLinkKind.markdownLink);
      expect(draft.links[0].resolvedRelativePath?.value, '目录/子/兄弟.md');
      expect(draft.links[1].resolvedRelativePath?.value, '目录/上层.md');
    });

    test('OP-27 外部链接标为 external 不读取', () {
      final draft = _draft(
        '[官网](https://example.com/a) 与 [邮件](mailto:a@b.c)',
      );

      expect(draft.links, hasLength(2));
      for (final link in draft.links) {
        expect(link.resolution, ObsidianLinkResolution.external);
        expect(link.isExternal, isTrue);
      }
    });

    test('OP-28 越根相对路径不读取并诊断', () {
      final result = _parse(
        '[逃逸](../../../../etc/passwd)',
        path: '目录/当前.md',
      );

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.linkOutsideVault),
      );
    });

    test('OP-29 图片嵌入解析为本地图片', () {
      final draft = _draft(
        '![[图片/截图 1.png|300]]',
        vaultPaths: <String>['图片/截图 1.png'],
      );

      final link = draft.links.single;
      expect(link.kind, ObsidianLinkKind.imageEmbed);
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, '图片/截图 1.png');
      expect(link.isMedia, isTrue);
    });

    test('OP-30 Markdown 图片按相对路径解析', () {
      final draft = _draft(
        '![截图](../资源/图.png)',
        path: '目录/当前.md',
        vaultPaths: <String>['资源/图.png'],
      );

      final link = draft.links.single;
      expect(link.kind, ObsidianLinkKind.markdownImage);
      expect(link.resolvedRelativePath?.value, '资源/图.png');
    });

    test('OP-31 嵌入笔记降级为普通引用', () {
      final result = _parse(
        '![[另一篇]]',
        vaultPaths: <String>['另一篇.md'],
      );

      final link = result.draft!.links.single;
      expect(link.kind, ObsidianLinkKind.noteEmbed);
      expect(link.degraded, isTrue);
      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.noteEmbedDegraded),
      );
    });

    test('OP-32 不支持的附件格式保留原文', () {
      final result = _parse(
        '![[手册.pdf]]',
        vaultPaths: <String>['手册.pdf'],
      );

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.unsupported,
      );
      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.unsupportedAttachment),
      );
    });

    test('OP-33 缺失图片单独诊断', () {
      final result = _parse('![[没有的图.png]]');

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
      expect(_codes(result), contains(ObsidianDiagnosticCode.imageMissing));
    });

    test('不支持的附件即使文件不在快照里，也报不支持而不是缺图', () {
      // 回归：早先 _resolve 找不到文件就直接判 missing，`.pdf`/`.canvas` 这类
      // 首版不支持的类型被报成 imageMissing，用户会以为要补一张永远补不上的图。
      for (final target in <String>[
        '手册.pdf',
        '画布.canvas',
        '录音.m4a',
        '片段.mp4',
      ]) {
        final result = _parse('![[$target]]');
        expect(
          result.draft!.links.single.resolution,
          ObsidianLinkResolution.unsupported,
          reason: '$target 应判不支持，而不是缺失',
        );
        expect(
          _codes(result),
          contains(ObsidianDiagnosticCode.unsupportedAttachment),
          reason: '$target 应报 unsupportedAttachment',
        );
        expect(
          _codes(result),
          isNot(contains(ObsidianDiagnosticCode.imageMissing)),
          reason: '$target 不是图片，不应报缺图',
        );
      }
    });

    test('解析结果与草稿的 diagnostics 内容一致，不各存一份', () {
      // 锁住 prepare 的汇总前提：prepare 在 draft != null 时 addAll(result.diagnostics)，
      // 而页面读的是 draft.diagnostics。若解析器将来只往其中一边挂诊断，两边就会
      // 分叉——汇总有、页面没有，或反过来，测试仍绿但用户看不到原因。
      //
      // 注意不能断言 identical：ObsidianNoteDraft 构造时用
      // List.unmodifiable(diagnostics) 包了一层，实例必然不同（models:1229）。
      final result = _parse('---\ntitle: "未闭合\n---\n正文');
      expect(result.draft, isNotNull);
      expect(result.diagnostics, isNotEmpty);
      expect(
        result.draft!.diagnostics.map((d) => d.code).toList(),
        result.diagnostics.map((d) => d.code).toList(),
        reason: '结果层与草稿层的诊断必须同内容同顺序',
      );
    });

    test('真正缺失的图片仍报缺图，不被附件分支误伤', () {
      final result = _parse('![[没有的图.png]]');
      expect(_codes(result), contains(ObsidianDiagnosticCode.imageMissing));
      expect(
        _codes(result),
        isNot(contains(ObsidianDiagnosticCode.unsupportedAttachment)),
      );
    });

    test('OP-34 链接标签内的方括号与括号不影响配对', () {
      final draft = _draft(
        '[带 [嵌套] 的文字](目标.md)',
        vaultPaths: <String>['目标.md'],
      );

      final link = draft.links.single;
      expect(link.alias, '带 [嵌套] 的文字');
      expect(link.resolvedRelativePath?.value, '目标.md');
    });
  });

  group('不支持语法', () {
    test('OP-51 插件查询块保留原文并列为不支持项', () {
      final result = _parse(
        '下面是个查询：\n\n'
        '```dataview\nTABLE file.mtime\nFROM #项目\n```\n',
      );

      expect(result.draft!.content, contains('TABLE file.mtime'));
      expect(
        _codes(result),
        contains(ObsidianDiagnosticCode.unsupportedSyntax),
      );
      expect(result.draft!.diagnostics.single.message, contains('dataview'));
    });

    test('OP-52 普通代码块不算不支持项', () {
      final result = _parse('```dart\nfinal a = 1;\n```\n');

      expect(
        _codes(result),
        isNot(contains(ObsidianDiagnosticCode.unsupportedSyntax)),
      );
    });

    test('OP-53 数学块与注释保留原文并诊断', () {
      final result = _parse('公式：\n\n\$\$\na^2 + b^2\n\$\$\n\n%%这是注释%%\n');

      expect(result.draft!.content, contains('a^2 + b^2'));
      expect(result.draft!.content, contains('%%这是注释%%'));
      expect(
        _codes(
          result,
        ).where((code) => code == ObsidianDiagnosticCode.unsupportedSyntax),
        hasLength(2),
      );
    });

    test('OP-54 代码块里的数学定界符与注释不误报', () {
      final result = _parse(
        '```text\n\$\$ 不是公式 \$\$\n%%不是注释%%\n```\n',
      );

      expect(
        _codes(result),
        isNot(contains(ObsidianDiagnosticCode.unsupportedSyntax)),
      );
    });
  });

  group('标签', () {
    test('OP-35 正文标签与属性标签合并去重保留层级', () {
      final draft = _draft(
        '---\ntags: [工作, 工作/项目]\n---\n'
        '正文 #工作 #读书/技术 #生活😀\n',
      );

      expect(draft.tags, <String>['工作', '工作/项目', '读书/技术', '生活😀']);
      // tagHits 只记正文里真实出现的标签，`#工作` 与属性同名也要留下位置。
      expect(
        draft.tagHits.map((hit) => hit.tag),
        <String>['工作', '读书/技术', '生活😀'],
      );
    });

    test('OP-36 标签区间指向正文原文', () {
      final draft = _draft('前缀 #标签 后缀\n');

      final hit = draft.tagHits.single;
      expect(hit.span.slice(draft.content), '#标签');
    });

    test('OP-37 URL 里的井号不是标签', () {
      final draft = _draft('见 https://example.com/page#section 与 #真标签\n');

      expect(draft.tags, <String>['真标签']);
    });

    test('OP-38 文件夹路径不自动转成标签', () {
      final draft = _draft(
        '正文没有标签\n',
        path: '工作/项目/会议.md',
      );

      expect(draft.tags, isEmpty);
    });
  });

  group('标题与可导入性', () {
    test('OP-39 首行同名 H1 视为已有标题', () {
      final draft = _draft('# 测试\n\n正文\n');

      expect(draft.leadingHeading, '测试');
      expect(draft.needsTitleHeading, isFalse);
    });

    test('OP-40 首行 H1 与文件名不同则仍需补标题', () {
      final draft = _draft('# 另一个标题\n\n正文\n');

      expect(draft.leadingHeading, '另一个标题');
      expect(draft.needsTitleHeading, isTrue);
    });

    test('OP-41 标题取文件名且保留中文与 emoji', () {
      final draft = _draft('正文\n', path: '日记/2026-12-05 周五 🎉.md');

      expect(draft.title, '2026-12-05 周五 🎉');
    });

    test('OP-42 空正文无图片判为不可导入', () {
      final result = _parse('---\ntags: 空\n---\n');

      expect(result.draft, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.emptyNote));
    });

    test('OP-43 纯图片笔记可导入', () {
      final draft = _draft(
        '![[图.png]]',
        vaultPaths: <String>['图.png'],
      );

      expect(draft.hasImportableContent, isTrue);
      expect(draft.isImageOnly, isTrue);
    });

    test('OP-44 关闭图片导入时纯图片笔记判为跳过并提示', () {
      final result = _parse(
        '![[图.png]]',
        vaultPaths: <String>['图.png'],
        options: const ObsidianImportOptions(importImages: false),
      );

      expect(result.draft, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.emptyNote));
      expect(
        result.diagnostics.single.message,
        contains('未启用图片导入'),
      );
    });
  });

  group('路径与编码', () {
    test('OP-45 中文空格与百分号目标可解析', () {
      final draft = _draft(
        '[[资源/带 空格 的 文件.md]] 与 [[资源/百分之%20二.md]]',
        vaultPaths: <String>['资源/带 空格 的 文件.md', '资源/百分之 二.md'],
      );

      expect(draft.links, hasLength(2));
      expect(draft.links[0].resolvedRelativePath?.value, '资源/带 空格 的 文件.md');
      expect(draft.links[1].resolvedRelativePath?.value, '资源/百分之 二.md');
    });

    test('OP-46 裸百分号不会让整篇解析失败', () {
      final result = _parse('[[100%纯笔记]] 与正文\n');

      expect(result.draft, isNotNull);
      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
    });

    test('OP-47 链接里的点段在 vault 内归一化', () {
      final draft = _draft(
        '[[./目录/../目标]]',
        vaultPaths: <String>['目标.md'],
      );

      expect(draft.links.single.resolvedRelativePath?.value, '目标.md');
    });
  });

  group('稳定性', () {
    test('OP-48 同一输入多次解析结果一致', () {
      final request = _request(
        '---\ntags: [甲, 乙]\n---\n[[目标|别名]] #正文标签\n',
        vaultPaths: <String>['目标.md'],
      );

      final first = _parser.parse(request).draft!;
      final second = _parser.parse(request).draft!;

      expect(first.content, second.content);
      expect(first.tags, second.tags);
      expect(first.links.length, second.links.length);
      for (var i = 0; i < first.links.length; i++) {
        expect(first.links[i].span.start, second.links[i].span.start);
        expect(first.links[i].span.end, second.links[i].span.end);
      }
    });

    test('OP-49 选项不影响正文与 sourceKey', () {
      final base = _draft('正文 #标签\n');
      final noImages = _draft(
        '正文 #标签\n',
        options: const ObsidianImportOptions(importImages: false),
      );
      final noTime = _draft(
        '正文 #标签\n',
        options: const ObsidianImportOptions(preserveTime: false),
      );

      expect(noImages.content, base.content);
      expect(noTime.content, base.content);
      expect(noImages.identity.sourceKey, base.identity.sourceKey);
      expect(noTime.identity.sourceKey, base.identity.sourceKey);
      expect(noImages.tags, base.tags);
    });

    test('OP-50 区间按半开区间且互不重叠', () {
      final draft = _draft(
        '`代码` 与 [[目标]] 与 #标签\n',
        vaultPaths: <String>['目标.md'],
      );

      final spans = <ObsidianSyntaxSpan>[
        ...draft.protectedSpans,
        for (final link in draft.links) link.span,
        for (final hit in draft.tagHits) hit.span,
      ]..sort((a, b) => a.start.compareTo(b.start));

      for (var i = 1; i < spans.length; i++) {
        expect(
          spans[i].start,
          greaterThanOrEqualTo(spans[i - 1].end),
          reason: '区间不应重叠：${spans[i - 1]} 与 ${spans[i]}',
        );
      }
      for (final span in spans) {
        expect(span.end, lessThanOrEqualTo(draft.content.length));
      }
    });
  });

  group('首轮独立审查返修', () {
    test('OP-55 扫描路径与编码链接目标分离，真实名称并存不撞身份', () {
      // 磁盘上同时存在 `a%20b.md`（名字里真有百分号）与 `a b.md`（空格）。
      // 扫描入口必须给出两条不同身份，否则导入时静默漏掉一条。
      final scanned = ObsidianRelativePath('a%20b.md');
      final spaced = ObsidianRelativePath('a b.md');
      expect(scanned, isNot(spaced));
      expect(scanned.value, 'a%20b.md');

      // 链接里写 `%2520` 才指向那个「名字带百分号」的文件；写 `%20` 指向空格版。
      final draft = _draft(
        '[[a%2520b.md]] 与 [[a%20b.md]]',
        vaultPaths: <String>['a%20b.md', 'a b.md'],
      );

      expect(draft.links, hasLength(2));
      expect(draft.links[0].resolvedRelativePath?.value, 'a%20b.md');
      expect(draft.links[1].resolvedRelativePath?.value, 'a b.md');
    });

    test('OP-56 百分号目录按链接语义解码一次后精确命中', () {
      final draft = _draft(
        '![[资源%2520包/图.png]]',
        vaultPaths: <String>['资源%20包/图.png'],
      );

      final link = draft.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, '资源%20包/图.png');
    });

    test('OP-57 显式目录查不到时不退成全库同名猜测', () {
      // 用户写了 `missing/` 说明目标就在那个目录，退化成全库找 `target.md`
      // 会把 `other/target.md` 错连上去。
      final result = _parse(
        '[[missing/target.md]]',
        vaultPaths: <String>['other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.missing);
      expect(link.resolvedRelativePath, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.linkMissing));
    });

    test('OP-58 缺图不跨扩展名绑定', () {
      final result = _parse(
        '![[photo.png]]',
        vaultPaths: <String>['images/photo.jpg'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.missing);
      expect(link.resolvedRelativePath, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.imageMissing));
    });

    test('OP-59 同目录同名但扩展名不同也不绑定', () {
      final result = _parse(
        '![[photo.png]]',
        vaultPaths: <String>['photo.jpg'],
      );

      expect(
        result.draft!.links.single.resolution,
        ObsidianLinkResolution.missing,
      );
    });

    test('OP-60 Markdown 链接的文件目标与标题锚点分开', () {
      final draft = _draft(
        '[target](../target.md#Heading)',
        path: '笔记/当前.md',
        vaultPaths: <String>['target.md'],
      );

      final link = draft.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'target.md');
      expect(link.anchor, 'Heading');
      expect(
        draft.diagnostics.map((item) => item.code),
        contains(ObsidianDiagnosticCode.linkUnsupportedAnchor),
      );
    });

    test('OP-61 块锚点同样拆出且只定位到笔记', () {
      final draft = _draft(
        '[target](../target.md#^block-id)',
        path: '笔记/当前.md',
        vaultPaths: <String>['target.md'],
      );

      final link = draft.links.single;
      expect(link.resolvedRelativePath?.value, 'target.md');
      expect(link.anchor, '^block-id');
    });

    test('OP-62 本页锚点不带文件目标', () {
      final draft = _draft('[跳转](#小节)');

      final link = draft.links.single;
      expect(link.resolution, ObsidianLinkResolution.selfAnchor);
      expect(link.anchor, '小节');
      expect(link.resolvedRelativePath, isNull);
    });

    test('OP-63 编码井号是文件名的一部分，不当作锚点', () {
      final draft = _draft(
        '[说明](a%23b.md)',
        vaultPaths: <String>['a#b.md'],
      );

      final link = draft.links.single;
      expect(link.anchor, isEmpty);
      expect(link.resolvedRelativePath?.value, 'a#b.md');
    });

    test('OP-64 外链原文不被锚点拆分改动', () {
      final result = _parse('[文档](https://example.com/a#b)');

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.external);
      // 外链整段保留原文，`#` 属于 URL，不该被当成笔记内锚点去诊断。
      expect(link.rawText, '[文档](https://example.com/a#b)');
      expect(
        _codes(result),
        isNot(contains(ObsidianDiagnosticCode.linkUnsupportedAnchor)),
      );
      expect(
        _codes(result),
        isNot(contains(ObsidianDiagnosticCode.linkMissing)),
      );
    });

    test('OP-65 未闭合的反引号围栏保护到文件结尾', () {
      final result = _parse(
        '```txt\n[[target]] #fake',
        vaultPaths: <String>['target.md'],
      );

      expect(result.draft!.links, isEmpty);
      expect(result.draft!.tags, isEmpty);
    });

    test('OP-66 未闭合的波浪号围栏保护到文件结尾', () {
      final result = _parse(
        '~~~md\n[[target]] #fake\n还有一行',
        vaultPaths: <String>['target.md'],
      );

      expect(result.draft!.links, isEmpty);
      expect(result.draft!.tags, isEmpty);
    });

    test('OP-67 闭合围栏之后的内容仍然正常解析', () {
      final draft = _draft(
        '```txt\n[[忽略]] #忽略\n```\n[[目标]] #真标签\n',
        vaultPaths: <String>['目标.md'],
      );

      expect(draft.links.single.resolvedRelativePath?.value, '目标.md');
      expect(draft.tags, contains('真标签'));
    });

    test('OP-68 所有链接的 rawText 逐字等于 span 切片', () {
      final draft = _draft(
        '[普通](../目标.md) ![图](../资源/图.png) '
        '[[目标|别名]] ![[嵌入笔记]]',
        path: '笔记/当前.md',
        vaultPaths: <String>['目标.md', '资源/图.png', '嵌入笔记.md'],
      );

      expect(draft.links, hasLength(4));
      for (final link in draft.links) {
        expect(
          link.rawText,
          link.span.slice(draft.content),
          reason: '${link.kind} 的 rawText 必须与 span 切片一致',
        );
      }
      // Markdown 图片的 span 从 `!` 开始，rawText 必须带上它。
      final image = draft.links.firstWhere(
        (link) => link.kind == ObsidianLinkKind.markdownImage,
      );
      expect(image.rawText, startsWith('!'));
      expect(
        draft.content.substring(image.span.start, image.span.start + 1),
        '!',
      );
    });
  });

  group('第二轮独立审查返修：显式路径不跨目录回退', () {
    test('RR-01 相对链接写明上级目录时不得回退到别的目录', () {
      // 笔记在 notes/ 下，链接 `../target.md` 明确指向根目录的 target.md。
      // 根目录没有这个文件，就不能把 other/target.md 当成目标。
      final result = _parse(
        '[x](../target.md)',
        path: 'notes/source.md',
        vaultPaths: <String>['other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.missing);
      expect(link.resolvedRelativePath, isNull);
      expect(_codes(result), contains(ObsidianDiagnosticCode.linkMissing));
    });

    test('RR-02 根相对 Wikilink 缺失时不得回退到子目录同名文件', () {
      // `[[/target.md]]` 的 `/` 是 vault 根，不是「随便哪个目录」。
      final result = _parse(
        '[[/target.md]]',
        path: 'notes/source.md',
        vaultPaths: <String>['other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.missing);
      expect(link.resolvedRelativePath, isNull);
    });

    test('RR-03 反斜杠分隔的显式目录同样不允许跨目录回退', () {
      // Obsidian 在 Windows 上会把反斜杠也当分隔符，`[[missing\target.md]]`
      // 与 `[[missing/target.md]]` 是同一个意思，缺失时都不能全库按名字找。
      final result = _parse(
        r'[[missing\target.md]]',
        path: 'notes/source.md',
        vaultPaths: <String>['other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.missing);
      expect(link.resolvedRelativePath, isNull);
    });

    test('RR-04 显式目录命中时照常解析', () {
      final result = _parse(
        '[x](../target.md)',
        path: 'notes/source.md',
        vaultPaths: <String>['target.md', 'other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'target.md');
    });

    test('RR-05 根相对 Wikilink 命中时照常解析', () {
      final result = _parse(
        '[[/target.md]]',
        path: 'notes/source.md',
        vaultPaths: <String>['target.md', 'other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'target.md');
    });

    test('RR-06 反斜杠分隔的显式目录命中时照常解析', () {
      final result = _parse(
        r'[[missing\target.md]]',
        path: 'notes/source.md',
        vaultPaths: <String>['missing/target.md', 'other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'missing/target.md');
    });

    test('RR-07 未写目录的 Wikilink 仍按同目录优先消歧', () {
      final result = _parse(
        '[[target]]',
        path: 'notes/source.md',
        vaultPaths: <String>['notes/target.md', 'other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'notes/target.md');
    });

    test('RR-08 未写目录且全库唯一时仍可解析', () {
      final result = _parse(
        '[[target]]',
        path: 'notes/source.md',
        vaultPaths: <String>['other/target.md'],
      );

      final link = result.draft!.links.single;
      expect(link.resolution, ObsidianLinkResolution.resolved);
      expect(link.resolvedRelativePath?.value, 'other/target.md');
    });
  });

  group('补图重试联调（真实解析器）', () {
    ObsidianImportSource source() => ObsidianImportSource(sourceId: 'vault-1');

    ObsidianVaultSnapshot snap(List<String> paths) {
      return ObsidianVaultSnapshot(
        sourceId: 'vault-1',
        rootPath: 'C:/tmp/session-b',
        capturedAt: DateTime(2026, 12, 5, 12),
        files: [
          for (final path in paths)
            ObsidianVaultFile.infer(
              relativePath: ObsidianRelativePath(path),
              fingerprint: 'fp-$path',
            ),
        ],
      );
    }

    test('OP-69 补图重试必须用新快照重新解析，缺图才可能变成已解析', () async {
      final service = _RealParserService();
      final before = snap(<String>['notes/source.md', 'a.md']);

      // 第一次预览：vault 里还没有那张图，链接只能保持原文。
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: source(), snapshot: before),
      );
      final firstLink = plan.drafts.single.links.single;
      expect(firstLink.resolution, ObsidianLinkResolution.missing);
      expect(firstLink.rawText, '![[missing.png]]');

      final failed = (await service.commit(
        ObsidianCommitRequest(plan: plan),
      ))
          .failedSourceKeys;
      expect(failed, <String>['vault-1|a.md']);

      // 用户补完图后刷新快照：多了一张 missing.png。
      final after = snap(<String>['notes/source.md', 'a.md', 'missing.png']);
      final rebind = rebindPlan(plan: plan, snapshot: after);
      final retryKeys = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: rebind,
        failedSourceKeys: failed,
      );
      expect(retryKeys, <String>{'vault-1|a.md'});

      // 旧计划里的链接仍是 missing —— 指纹核对不解析目标，这正是必须
      // 重新 prepare 的原因。
      expect(
        rebind.plan.drafts.single.links.single.resolution,
        ObsidianLinkResolution.missing,
      );

      final retryPlan = await service.prepare(
        ObsidianPrepareRequest(
          source: source(),
          snapshot: after,
          onlySourceKeys: retryKeys,
        ),
      );
      expect(service.prepareRequests.last.onlySourceKeys, retryKeys);
      expect(retryPlan.snapshotRoot, 'C:/tmp/session-b');
      expect(
        retryPlan.drafts.map((draft) => draft.sourceKey),
        <String>['vault-1|a.md'],
      );

      // 重新解析后链接才指向新加入的快照文件。
      final retryLink = retryPlan.drafts.single.links.single;
      expect(retryLink.resolution, ObsidianLinkResolution.resolved);
      expect(retryLink.resolvedRelativePath?.value, 'missing.png');
    });

    test('OP-70 新快照新增同名文件后旧唯一目标变歧义，必须重新解析', () {
      // 笔记放在根目录：没有「同目录优先」可依赖，同名候选一变就是歧义。
      final identity = ObsidianNoteIdentity(
        sourceId: 'vault-1',
        relativePath: ObsidianRelativePath('source.md'),
      );
      ObsidianVaultIndex indexOf(List<String> paths) => ObsidianVaultIndex(
            <ObsidianVaultFile>[
              for (final path in paths)
                ObsidianVaultFile.infer(
                  relativePath: ObsidianRelativePath(path),
                  fingerprint: 'fp-$path',
                ),
            ],
          );

      final before = _parser.parse(
        ObsidianParseRequest(
          markdown: '[[target]]',
          identity: identity,
          fileFingerprint: 'fp-source.md',
          index: indexOf(<String>['source.md', 'a/target.md']),
        ),
      );
      expect(
        before.draft!.links.single.resolution,
        ObsidianLinkResolution.resolved,
      );

      // 补图时多了一张 `b/target.md`，旧计划里那条「唯一目标」现在是歧义。
      final after = _parser.parse(
        ObsidianParseRequest(
          markdown: '[[target]]',
          identity: identity,
          fileFingerprint: 'fp-source.md',
          index: indexOf(<String>['source.md', 'a/target.md', 'b/target.md']),
        ),
      );
      expect(
        after.draft!.links.single.resolution,
        ObsidianLinkResolution.ambiguous,
      );
    });
  });
}

/// 用真实解析器跑 prepare 的假服务：证明「重新 prepare 才能修好链接」。
class _RealParserService implements ObsidianImportService {
  final List<ObsidianPrepareRequest> prepareRequests =
      <ObsidianPrepareRequest>[];

  @override
  Future<ObsidianImportPlan> prepare(ObsidianPrepareRequest request) async {
    prepareRequests.add(request);
    final only = request.onlySourceKeys;
    const markdownByPath = <String, String>{
      'a.md': '正文 ![[missing.png]]',
    };
    final drafts = <ObsidianNoteDraft>[];
    for (final entry in markdownByPath.entries) {
      final path = ObsidianRelativePath(entry.key);
      final key = ObsidianNoteIdentity(
        sourceId: request.source.sourceId,
        relativePath: path,
      ).sourceKey;
      // 范围契约：null 是整份范围，空集合是零范围。
      if (only != null && !only.contains(key)) {
        continue;
      }
      final file = request.snapshot.fileFor(path);
      final result = _parser.parse(
        ObsidianParseRequest(
          markdown: entry.value,
          identity: ObsidianNoteIdentity(
            sourceId: request.source.sourceId,
            relativePath: path,
          ),
          fileFingerprint: file?.fingerprint ?? 'missing',
          index: ObsidianVaultIndex.fromSnapshot(request.snapshot),
          options: request.options,
        ),
      );
      final draft = result.draft;
      if (draft != null) {
        drafts.add(draft);
      }
    }
    return ObsidianImportPlan(
      planId: 'parsed-plan',
      source: request.source,
      snapshotRoot: request.snapshot.rootPath,
      drafts: drafts,
    );
  }

  @override
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request) async {
    return ObsidianImportSummary.failed(
      failedSourceKeys: <String>[
        for (final draft in request.plan.drafts) draft.sourceKey,
      ],
    );
  }
}
