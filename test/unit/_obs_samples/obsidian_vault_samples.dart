// ============================================================
// OBS-02 · 合成 Obsidian vault 测试夹具
//
// 全部在系统临时目录里现造，不读用户真实 vault，不联网。
// 用来覆盖验收重点：同源重导零新增、两来源同名、本地编辑与软删保护、
// 共享图片、不同目录同名图片、缺图、规范化路径边界。
//
// 这类夹具只负责「造目录与文件」，不碰数据库；数据库用
// sqflite_common_ffi 的内存库（见各测试文件的 _openMemoryDb）。
// ============================================================

import 'dart:io';
import 'dart:typed_data';

/// 一个可丢弃的合成 vault：临时根目录 + 便捷写文件方法。
class SyntheticVault {
  SyntheticVault._(this.root);

  /// 在系统临时目录下新建一个空 vault 并返回句柄。
  static Future<SyntheticVault> create({String prefix = 'obs_vault_'}) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    return SyntheticVault._(dir);
  }

  /// vault 根目录。
  final Directory root;

  String get path => root.path;

  /// 写一个 Markdown 文件（自动建父目录），返回绝对路径。
  ///
  /// [relativePath] 用 `/` 分隔（Obsidian 的写法），落盘时转成平台分隔符。
  Future<File> writeMarkdown(String relativePath, String content) =>
      _write(relativePath, content);

  /// 写一个二进制附件（图片等），返回绝对路径。
  ///
  /// [bytes] 省略时按 [size] 造一段可预测内容——同一 (relativePath) 默认
  /// 字节相同，方便断言「同名即同内容」；要造不同字节显式传 [bytes]。
  Future<File> writeBinary(
    String relativePath, {
    List<int>? bytes,
    int size = 16,
    int seed = 0,
  }) {
    final data = bytes ??
        Uint8List.fromList(
          List<int>.generate(size, (i) => (i + seed) & 0xFF),
        );
    return _write(relativePath, data);
  }

  /// `.obsidian`、`.trash`、`.git` 等应被跳过的目录里的文件。
  Future<File> writeSkipped(String relativePath, String content) =>
      _write(relativePath, content);

  Future<File> _write(String relativePath, Object content) async {
    final normalized = relativePath.replaceAll(r'\', '/');
    final file = File('${root.path}/$normalized');
    await file.parent.create(recursive: true);
    if (content is String) {
      await file.writeAsString(content);
    } else if (content is List<int>) {
      await file.writeAsBytes(content);
    } else {
      throw ArgumentError('unsupported content type: ${content.runtimeType}');
    }
    return file;
  }

  /// 逐级删除合成 vault（测试收尾调用，忽略失败）。
  Future<void> dispose() async {
    try {
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    } on Object catch (_) {
      // 临时目录清理失败不影响断言结果，交给系统兜底。
    }
  }
}

/// 一份最小可导入的 vault：两篇笔记 + 一张共享图片 + 一个 wiki 链接。
///
/// 结构（全部 `/` 分隔，与 Obsidian 一致）：
/// ```
/// 首页.md                  -> 含 ![[笔记A]] 与 ![图](assets/pic.png)
/// 笔记A.md                 -> 被首页引用
/// assets/pic.png           -> 首页正文引用的图片
/// .obsidian/workspace.json -> 应被跳过
/// ```
Future<SyntheticVault> buildMinimalVault() async {
  final vault = await SyntheticVault.create(prefix: 'obs_min_');
  await vault.writeMarkdown('首页.md', '''
# 首页

欢迎。参见 [[笔记A]]。

![图](assets/pic.png)
''');
  await vault.writeMarkdown('笔记A.md', '''
# 笔记A

正文。
''');
  await vault.writeBinary('assets/pic.png', size: 24, seed: 1);
  await vault.writeSkipped('.obsidian/workspace.json', '{"ignored":true}');
  return vault;
}

/// 两份 vault 同路径同名笔记：用于验「两来源不误合并」。
///
/// 返回 `(vaultA, vaultB)`，都有 `日记/2026-01-01.md`，但内容不同。
Future<(SyntheticVault, SyntheticVault)> buildTwoSamePathVaults() async {
  final a = await SyntheticVault.create(prefix: 'obs_a_');
  final b = await SyntheticVault.create(prefix: 'obs_b_');
  await a.writeMarkdown('日记/2026-01-01.md', '# 元旦\n\n来自 vault A 的内容。\n');
  await b.writeMarkdown('日记/2026-01-01.md', '# 元旦\n\n来自 vault B 的内容。\n');
  return (a, b);
}
