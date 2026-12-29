/// 桌面端标签管理的正文改写（纯函数，便于单元测试）。
///
/// InkPaper 的标签唯一真源是正文里的 `#标签` 记号（`note.tags` 只是从正文解析
/// 出来的索引）。所以「重命名标签 / 删除标签」必须改写正文，下一次保存时
/// `tags` 字段会随 `AppProvider.updateNote` 自动重新抽取，不会出现「标签列表
/// 改了、正文没改」的不一致。
abstract final class DesktopTagActions {
  const DesktopTagActions._();

  /// 标签记号允许的边界：行尾 / 空白 / 常见中英文标点 / 括号。
  static const String _boundaries = r'\s，。；、,.!?！？：:）)\]】>';

  /// 子标签路径里不允许出现的字符（遇到即视为标签结束）。
  static const String _subPathStop = r'\s#，。；、,.!?！？：:）)\]】>';

  static final RegExp _multiHorizontalSpace = RegExp(r'[ \t]{2,}');

  /// 把 [content] 里的 `#oldTag`（含子标签 `#oldTag/...`）改写为 `#newTag`。
  ///
  /// 只匹配完整标签记号：`#oldTag2`、`#oldTag_x` 不会被误伤。
  static String renameTagInContent(
    String content,
    String oldTag,
    String newTag,
  ) {
    final from = oldTag.trim();
    final to = newTag.trim();
    if (from.isEmpty || to.isEmpty || from == to) {
      return content;
    }
    final pattern = RegExp(
      '#${RegExp.escape(from)}(?=/|[$_boundaries]|\$)',
      multiLine: true,
    );
    return content.replaceAll(pattern, '#$to');
  }

  /// 从 [content] 中删除 `#tag` 及其所有子标签记号（`#tag/子路径`）。
  static String removeTagFromContent(String content, String tag) {
    final target = tag.trim();
    if (target.isEmpty) {
      return content;
    }
    final pattern = RegExp(
      '#${RegExp.escape(target)}(?:/[^$_subPathStop]*)?'
      '(?=\$|[$_boundaries])',
      multiLine: true,
    );
    if (!pattern.hasMatch(content)) {
      return content;
    }
    var updated = content.replaceAll(pattern, '');
    // 删除后可能留下「文字  #另一个」式的双空格：折叠为单空格，不动换行。
    updated = updated.replaceAll(_multiHorizontalSpace, ' ');
    return updated;
  }

  /// 标签路径的父路径（`工作/项目A` → `工作`）；顶级标签返回 null。
  static String? parentTagPath(String tag) {
    final index = tag.lastIndexOf('/');
    if (index <= 0) {
      return null;
    }
    return tag.substring(0, index);
  }
}
