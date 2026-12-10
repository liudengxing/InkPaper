import 'dart:convert';

import 'obsidian_vault_samples.dart';

const realisticVaultMarkdownTotal = 33;
const realisticVaultScannedMarkdownTotal = 31;
const realisticVaultRejectedMarkdownTotal = 3;
const realisticVaultFileTotal = 42;
const realisticVaultSnapshotFileTotal = 37;

final _sharedPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgWOUGAAGeAPFZzf6KAAAAAElFTkSuQmCC',
);

/// Builds a deterministic, read-only Obsidian vault for the end-to-end import
/// regression. All files live under a disposable `SyntheticVault`.
Future<SyntheticVault> buildRealisticObsidianVault() async {
  final vault = await SyntheticVault.create(prefix: 'obs_realistic_');
  try {
    await _writeFrontmatterCases(vault);
    await _writeLinkCases(vault);
    await _writeImageCases(vault);
    await _writeUnsupportedCases(vault);
    await _writePathAndSizeCases(vault);
    await _writeRejectedAndHiddenCases(vault);

    await vault.writeBinary('assets/shared.png', bytes: _sharedPngBytes);
    await vault.writeBinary('assets/Deep/Nested.png', bytes: _sharedPngBytes);
    await vault.writeBinary('assets/red.png', size: 70, seed: 12);

    await vault.writeBinary(
      '08-non-md/data.json',
      bytes: const <int>[123, 125],
    );
    await vault.writeBinary(
      '08-non-md/script.py',
      bytes: const <int>[35, 32, 112, 121],
    );
    await vault.writeBinary(
      '08-non-md/notes.txt',
      bytes: const <int>[116, 101, 120, 116],
    );
    return vault;
  } on Object {
    await vault.dispose();
    rethrow;
  }
}

Future<void> _writeFrontmatterCases(SyntheticVault vault) async {
  await vault.writeMarkdown('01-frontmatter/01-valid-with-tags.md', '''
---
title: 合法属性
tags:
  - 导入测试
  - 双链
created: 2025-01-02T03:04:05+08:00
---
# 合法属性

正文、#行内标签 与 [[01-frontmatter/04-no-frontmatter]]。
''');
  await vault.writeMarkdown('01-frontmatter/02-invalid-yaml.md', '''
---
title: 非法 YAML
created: [unterminated
---
# 非法 YAML

属性坏了，但正文仍然必须可导入。
''');
  await vault.writeMarkdown('01-frontmatter/03-not-mapping.md', '''
---
- 这不是
- 键值映射
---
# 非映射属性

原始 frontmatter 应保留成可读的 YAML 代码块。
''');
  await vault.writeMarkdown('01-frontmatter/04-no-frontmatter.md', '''
# 没有 frontmatter

这是一篇普通 Markdown，用作双链和重复路径注入的稳定目标。
''');
  await vault.writeMarkdown('01-frontmatter/05-time-missing.md', '''
---
tags: [没有时间]
---
# 缺少时间

映射存在，但没有可用的创建时间。
''');
  await vault.writeMarkdown('01-frontmatter/06-time-invalid.md', '''
---
created: definitely-not-a-time
---
# 非法时间

时间字段存在，但值无法识别。
''');
}

Future<void> _writeLinkCases(SyntheticVault vault) async {
  await vault.writeMarkdown('02-links/01-wikilink-and-anchor.md', '''
# 双链与定位

带定位的链接：[[02-links/05-anchor-target#标题]]。

嵌入另一篇笔记：![[02-links/06-note-embed-target]]。
''');
  await vault.writeMarkdown('02-links/02-ambiguous-source.md', '''
# 重名歧义

这里只写文件名，不猜目录：[[重名]]。
''');
  await vault.writeMarkdown('02-links/03-missing-and-case.md', '''
# 缺失与大小写

目标不存在：[[这一篇不存在]]。

只差大小写：[[07-WrongCase]]。
''');
  await vault.writeMarkdown('02-links/04-outside-vault.md', '''
# 越界链接

[vault 外目标](../../outside.md)
''');
  await vault.writeMarkdown('02-links/05-anchor-target.md', '''
# 定位目标

反向双链：[[02-links/01-wikilink-and-anchor]]。
''');
  await vault.writeMarkdown('02-links/06-note-embed-target.md', '''
# 嵌入目标

回链：[[02-links/01-wikilink-and-anchor]]。
''');
  await vault.writeMarkdown('02-links/07-wrongcase.md', '''
# 小写目标

文件名只有小写形式。
''');
  await vault.writeMarkdown('02-links/left/重名.md', '''
# 重名（一）

第一个同名候选。
''');
  await vault.writeMarkdown('02-links/right/重名.md', '''
# 重名（二）

第二个同名候选。
''');
}

Future<void> _writeImageCases(SyntheticVault vault) async {
  await vault.writeMarkdown('03-images/01-wiki-shared.md', '''
# Wiki 共享图

![[assets/shared.png|400]]
''');
  await vault.writeMarkdown('03-images/02-markdown-shared.md', '''
# Markdown 相对图

![替代文字](../assets/shared.png)
''');
  await vault.writeMarkdown('03-images/03-nested-shared.md', '''
# 深层同字节图片

![[assets/Deep/Nested.png]]
''');
  await vault.writeMarkdown('03-images/04-missing-two.md', '''
# 有效图与两张缺图

![[assets/red.png]]

![[assets/missing-one.png]]

![[assets/missing-two.png]]
''');
  await vault.writeMarkdown('03-images/05-unsupported-attachments.md', '''
# 不支持的附件

![[docs/report.pdf]]
![[diagrams/board.canvas]]
![[audio/clip.m4a]]
![[video/demo.mp4]]
''');
}

Future<void> _writeUnsupportedCases(SyntheticVault vault) async {
  await vault.writeMarkdown('04-unsupported/01-dataview.md', '''
# Dataview

```dataview
TABLE file.name FROM "notes"
```

查询块原样保留，但预览应提示不支持执行。
''');
  await vault.writeMarkdown('04-unsupported/02-math-and-comment.md', r'''
# 数学与注释

$$x^2 + y^2$$

%% 这段是 Obsidian 注释 %%
''');
}

Future<void> _writePathAndSizeCases(SyntheticVault vault) async {
  await vault.writeMarkdown('05-paths/中文 空格 100% #完成 😀.md', '''
# 中文、空格、百分号、井号与 emoji

真实文件名扫描不得做百分号解码。
''');
  await vault.writeMarkdown('05-paths/百分号%20不是空格.md', '''
# 百分号路径

`%20` 在真实文件名里必须原样保留。
''');
  final longBody = List<String>.filled(4096, 'long paragraph line.\n').join();
  await vault.writeMarkdown('06-large/01-long.md', '# 超长笔记\n\n$longBody');
  await vault.writeMarkdown('07-html-callout.md', '''
# HTML、Callout 与普通代码

<div>原始 HTML</div>

> [!note] 提示
> Callout 正文。

```bash
echo "kept"
```
''');
}

Future<void> _writeRejectedAndHiddenCases(SyntheticVault vault) async {
  await vault.writeMarkdown('06-edge/01-empty.md', '');
  await vault.writeMarkdown('06-edge/02-whitespace.md', '  \n\n\t\n');
  await vault.writeMarkdown('06-edge/03-only-frontmatter.md', '''
---
tags: [only-frontmatter]
---
''');
  await vault.writeMarkdown('10-unreadable/02-neighbor-ok.md', '''
# 读取失败旁的正常笔记

单条非法 UTF-8 不得连坐整批。
''');
  await vault.writeBinary(
    '10-unreadable/01-not-utf8.md',
    bytes: const <int>[0xff, 0xfe, 0x00, 0x9f],
  );

  await vault.writeSkipped('.trash/deleted.md', '# deleted\n');
  await vault.writeSkipped('.hidden-dir/secret.md', '# secret\n');
  await vault.writeSkipped('.obsidian/workspace.json', '{"hidden":true}');
  await vault.writeSkipped('.git/config', '[core]\n');
  await vault.writeSkipped('.hidden-dir/cache.bin', 'hidden');
}
