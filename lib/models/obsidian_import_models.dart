/// Obsidian 本地导入的共享数据契约（OBS-01 / OBS-02 / OBS-03 三方共用）。
///
/// 这个文件刻意保持纯 Dart：不 import Flutter，也不碰数据库、文件系统和网络。
/// 解析器（A）只负责把一份 Markdown 变成 [ObsidianNoteDraft]；持久化服务（B）
/// 负责查重、附件、事务落库；页面（C）负责目录授权、快照复制和结果展示。三者
/// 之间只通过这里的类型通信，避免各自再定义一套同名但语义不同的结构。
///
/// 契约里几处**不能改**的口径，改动会直接破坏下游：
/// - 来源身份 [ObsidianImportSource.sourceId] 由用户确认一次后固定，显示名不参与
///   身份；重新授权到另一目录或复制 vault 后，用户明确选「同一来源」仍复用同一个
///   sourceId。
/// - 记录身份 [ObsidianNoteIdentity] = sourceId + 规范化相对路径。它**不含正文、
///   不含时间、不含导入选项**：改选项、改导入时间、重新复制快照都不会改变身份，
///   这是「重导不产生副本」和「失败重试只补失败集合」的基础。
/// - 快照根目录变化只换根，不动身份与指纹，见 [ObsidianVaultSnapshot.rebound] 与
///   [ObsidianImportPlan.rebound]。
/// - 提交摘要 [ObsidianImportSummary.failedSourceKeys] 是失败范围的唯一来源，
///   禁止从诊断文案或计数推导失败身份。
library;

import 'dart:convert';

/// 快照里一个文件的类型。
///
/// 首版只导入 [markdown] 与 [image]；[attachment]（PDF、音频、视频、Canvas）
/// 与 [other] 只做识别与降级提示，不复制、不改写。
enum ObsidianFileKind {
  /// `.md` / `.markdown`，一条笔记的来源。
  markdown,

  /// 首版支持复制的图片格式。
  image,

  /// 首版不复制、只提示的附件（PDF、音视频、Canvas 等）。
  attachment,

  /// 其它扩展名，同样不复制。
  other,
}

/// 语法区间属于哪一类。
///
/// 区间是**半开区间** `[start, end)`，偏移量按 Dart 的 UTF-16 码元计，与
/// `String.substring` 一致。
enum ObsidianSpanKind {
  /// `[[目标]]`、`[[目标|别名]]`。
  wikilink,

  /// `![[目标]]`、`![[图片.png|300]]`。
  embed,

  /// `[文字](目标)`。
  markdownLink,

  /// `![替代文字](目标)`。
  markdownImage,

  /// 正文里的 `#标签`。
  tag,

  /// 围栏代码块（含围栏行本身）。
  fencedCode,

  /// 缩进代码块。
  indentedCode,

  /// 行内代码。
  inlineCode,

  /// 反斜杠转义（转义符与被转义字符一起）。
  escape,
}

/// 链接/嵌入的种类。
enum ObsidianLinkKind {
  /// `[[目标]]`、`[[目标|别名]]`，指向笔记。
  wikilink,

  /// `![[目标]]`，嵌入一篇笔记（首版降级为普通笔记引用）。
  noteEmbed,

  /// `![[图片.png|宽度]]`，嵌入一张图片。
  imageEmbed,

  /// `[文字](目标)`，指向笔记或外部地址。
  markdownLink,

  /// `![替代文字](目标)`，Markdown 图片。
  markdownImage,
}

/// 目标解析结果。
///
/// 解析必须**确定性**：要么命中唯一目标，要么明确失败，不允许按正文前缀或
/// 模糊匹配猜目标。
enum ObsidianLinkResolution {
  /// 命中唯一目标，[ObsidianLinkTarget.resolvedRelativePath] 有效。
  resolved,

  /// 有多个候选（同名文件分布在多个目录），不猜。
  ambiguous,

  /// 索引里找不到目标。
  missing,

  /// 目标存在但首版不支持（PDF、音视频、Canvas 等）。
  unsupported,

  /// 外部地址（http/https/mailto 等），原样保留、不下载。
  external,

  /// `[[#标题]]` 这种只指向本页锚点的写法，保持原文。
  selfAnchor,
}

/// 重复的判定口径。
///
/// B 在 prepare 阶段填充。首版不做覆盖：只要目标记录已经存在，默认都跳过，
/// 区别只在预览里怎么提示用户。
enum ObsidianDuplicateKind {
  /// 同一来源同一路径，且源文件指纹与已导入时一致。
  exact,

  /// 同一来源同一路径，但源文件内容变了；首版不自动覆盖，预览明确提示。
  contentChanged,

  /// 同一来源同一路径，但本地笔记已被编辑过；不覆盖用户改动。
  localEdited,
}

/// 诊断的严重程度。
enum ObsidianDiagnosticSeverity {
  /// 仅说明，例如时间回退到导入时间。
  info,

  /// 降级或有内容未导入，但不影响其它记录。
  warning,

  /// 该条记录无法导入。
  error,
}

/// 诊断代码。
///
/// 用代码而不是文案表达语义：页面（C）按代码分组展示，B 按代码决定是否阻断，
/// 都不应该去匹配中文提示。新增代码属于契约变更，需要先报告。
enum ObsidianDiagnosticCode {
  /// frontmatter 存在但 YAML 非法；原块保留，正文不受影响。
  frontmatterInvalid,

  /// frontmatter 不是 YAML 映射（例如整块是一个列表或标量）。
  frontmatterNotMapping,

  /// 没有可靠的时间字段，导入层将使用本次导入时间。
  timeMissing,

  /// 时间字段存在但值无法解析，导入层将使用本次导入时间。
  timeInvalid,

  /// 相对路径非法（空、绝对路径、越根、含非法字符）。
  pathInvalid,

  /// 路径解析后落到 vault 之外。
  pathOutsideVault,

  /// 源文件读不出来（权限、编码、IO 失败）。
  fileUnreadable,

  /// 同一来源的清单里出现重复路径，不静默覆盖。
  duplicatePath,

  /// 笔记已提交，但来源映射保存失败。
  bindingWriteFailed,

  /// 链接目标有多个候选，不猜。
  linkAmbiguous,

  /// 链接目标不存在。
  linkMissing,

  /// 只在大小写上有差异，不折叠合并。
  linkCaseMismatch,

  /// 链接是文件系统绝对路径或越根路径，不读取。
  linkOutsideVault,

  /// `[[目标#标题]]` 的段落/块定位首版不支持，仅定位到笔记。
  linkUnsupportedAnchor,

  /// `![[另一笔记]]` 降级为普通引用。
  noteEmbedDegraded,

  /// 引用的图片缺失。
  imageMissing,

  /// 引用了首版不支持的附件或嵌入。
  unsupportedAttachment,

  /// 不支持的语法（Dataview、插件查询、数学块等），保留原文。
  unsupportedSyntax,

  /// 去掉 frontmatter 后正文为空且没有可用图片。
  emptyNote,
}

/// 一次提交的整体结果。
enum ObsidianImportOutcome {
  /// 全部成功。
  completed,

  /// 部分成功。
  partial,

  /// 一条都没写入（全部失败）。
  failed,

  /// 没有可导入的新记录（全部重复或全部被跳过）。
  allDuplicates,
}

/// 导入选项。
///
/// 选项只影响「产出什么」与「提交时做什么」，**不影响身份**：
/// [ObsidianNoteDraft.sourceKey] 由来源与路径算出，任何选项组合下都相同。
class ObsidianImportOptions {
  const ObsidianImportOptions({
    this.importImages = true,
    this.preserveTime = true,
  });

  /// 是否复制并改写图片引用。
  ///
  /// 关闭时图片嵌入保持原文，并在预览里计为未处理项；纯图片记录会变成
  /// 「没有可导入内容」，由诊断说明，而不是悄悄写一条空笔记。
  final bool importImages;

  /// 是否沿用 frontmatter 里的时间字段。
  ///
  /// 关闭时草稿的 [ObsidianNoteDraft.createdAt] 为空，导入层统一使用本次导入
  /// 时间。无论开关如何，都不会用快照文件的修改时间冒充原创建时间。
  final bool preserveTime;

  ObsidianImportOptions copyWith({
    bool? importImages,
    bool? preserveTime,
  }) {
    return ObsidianImportOptions(
      importImages: importImages ?? this.importImages,
      preserveTime: preserveTime ?? this.preserveTime,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is ObsidianImportOptions &&
        other.importImages == importImages &&
        other.preserveTime == preserveTime;
  }

  @override
  int get hashCode => Object.hash(importImages, preserveTime);

  @override
  String toString() => 'ObsidianImportOptions(importImages: $importImages, '
      'preserveTime: $preserveTime)';
}

/// 一次导入的「来源身份」。
///
/// [sourceId] 是唯一身份，由用户在首次选择目录时确认后固定下来（B 负责持久化
/// 注册表）。显示名只是给用户看的标签，改名、重命名文件夹、复制 vault 都不改变
/// 身份；反过来，同一个文件夹复制成两份后要不要合并，必须由用户明确选择
/// 「同一来源」，不能因为目录名相同就自动合并。
///
/// 记录身份由 sourceId + 规范化相对路径派生，见 [ObsidianNoteIdentity]。
class ObsidianImportSource {
  /// 校验并构造来源身份。
  ///
  /// [sourceId] 不能为空，也不能包含分隔符 `|`（记录身份的拼接符）或控制字符；
  /// [displayName] 只用于展示，可以为空，为空时调用方回退到目录名。
  factory ObsidianImportSource({
    required String sourceId,
    String displayName = '',
  }) {
    final id = sourceId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(sourceId, 'sourceId', '来源 ID 不能为空');
    }
    if (id.contains('|') || id.contains('\u0000') || id.contains('\n')) {
      throw ArgumentError.value(
        sourceId,
        'sourceId',
        '来源 ID 不能包含 | 或控制字符：它会拼进记录身份',
      );
    }
    return ObsidianImportSource._(id, displayName.trim());
  }

  const ObsidianImportSource._(this.sourceId, this.displayName);

  /// 稳定来源 ID，不随显示名、目录路径或授权 URI 变化。
  final String sourceId;

  /// 展示用名称，不参与身份。
  final String displayName;

  /// 展示名，为空时返回 sourceId 的前 8 个字符，避免界面出现空白标题。
  String get label {
    if (displayName.isNotEmpty) {
      return displayName;
    }
    return sourceId.length <= 8 ? sourceId : sourceId.substring(0, 8);
  }

  ObsidianImportSource copyWith({String? displayName}) =>
      ObsidianImportSource._(
        sourceId,
        (displayName ?? this.displayName).trim(),
      );

  @override
  bool operator ==(Object other) =>
      other is ObsidianImportSource &&
      other.sourceId == sourceId &&
      other.displayName == displayName;

  @override
  int get hashCode => Object.hash(sourceId, displayName);

  @override
  String toString() => 'ObsidianImportSource($sourceId, $displayName)';
}

/// vault 内的规范化相对路径。
///
/// 规范化规则（解析器、快照服务、持久化层必须共用这一套，否则同一条记录会算出
/// 两个身份）：
/// - 分隔符统一成 `/`，反斜杠当分隔符处理；
/// - 去掉空段与 `.` 段；
/// - `..` 允许在 vault 内部归一化，**越根直接判非法**；
/// - 不做大小写折叠：Android 上 `A.md` 与 `a.md` 是两个文件，静默合并会丢笔记；
/// - 不以 `/` 开头，不接受盘符与协议前缀。
///
/// ## 两个入口，不要混用
///
/// 百分号转义**只在链接语法边界解码一次**，所以构造路径有两条互不等价的入口：
///
/// - [ObsidianRelativePath]（及 [ObsidianRelativePath.tryParse]、
///   [ObsidianRelativePath.fromScannedPath]、[ObsidianRelativePath.tryParseScanned]）：
///   **真实文件名 / 已规范化路径**，一个字都不解码。文件系统里 `a%20b.md` 就是
///   `a%20b.md`，它与空格版本 `a b.md` 是两条不同的记录。B 的快照扫描必须走这个
///   入口，否则两个文件会撞成同一个身份，导入时静默漏掉一条。
/// - [ObsidianRelativePath.fromLinkTarget]（及 [ObsidianRelativePath.tryParseLinkTarget]、
///   [ObsidianRelativePath.fromVaultLink]、[ObsidianRelativePath.resolveRelative]）：
///   **Markdown / Wikilink 里的目标文本**，按链接语义解码一次：`a%20b.md` → `a b.md`，
///   `a%2520b.md` → `a%20b.md`。
///
/// 两条入口的输出都是「已规范化路径」，同一个值可以被反复传递、比较、拼库，**不得
/// 再次解码**——重复解码会让 `a%20b.md` 在两轮之间改变身份。解码后出现 `/` 或 `\`
/// 视为非法（防止 `%2F` 被当成目录分隔符）；裸百分号保留原样，不抛异常。
class ObsidianRelativePath implements Comparable<ObsidianRelativePath> {
  /// 按**真实文件名**规范化并构造；非法路径抛 [ArgumentError]。
  ///
  /// 不解码百分号：磁盘上的 `a%20b.md` 与 `a b.md` 是两个身份。链接目标文本请用
  /// [ObsidianRelativePath.fromLinkTarget]。
  factory ObsidianRelativePath(String raw) {
    final parsed = ObsidianRelativePath.tryParse(raw);
    if (parsed == null) {
      throw ArgumentError.value(raw, 'raw', '不是 vault 内的合法相对路径');
    }
    return parsed;
  }

  /// 按**链接目标文本**规范化并构造；非法路径抛 [ArgumentError]。
  ///
  /// 百分号只在这里解码一次。
  factory ObsidianRelativePath.fromLinkTarget(String raw) {
    final parsed = ObsidianRelativePath.tryParseLinkTarget(raw);
    if (parsed == null) {
      throw ArgumentError.value(raw, 'raw', '不是 vault 内的合法相对路径');
    }
    return parsed;
  }

  /// [ObsidianRelativePath] 的显式别名：扫描磁盘得到的真实文件名入口。
  ///
  /// 行为与默认构造器完全一致，保留这个名字是为了让 B 的调用点一眼看出「这是从
  /// 磁盘扫出来的路径，不是链接文本」。
  factory ObsidianRelativePath.fromScannedPath(String raw) =>
      ObsidianRelativePath(raw);

  const ObsidianRelativePath._(this.value);

  /// 规范化后的路径，`/` 分隔，不含前导斜杠。
  final String value;

  /// 按真实文件名规范化，非法时返回 null（不抛异常，供批量处理继续）。
  static ObsidianRelativePath? tryParse(String raw) {
    final normalized = normalize(raw);
    return normalized == null ? null : ObsidianRelativePath._(normalized);
  }

  /// 按链接目标文本规范化，非法时返回 null。百分号在这里解码一次。
  static ObsidianRelativePath? tryParseLinkTarget(String raw) {
    final normalized = normalizeLinkTarget(raw);
    return normalized == null ? null : ObsidianRelativePath._(normalized);
  }

  /// [tryParse] 的显式别名：真实文件名入口。
  static ObsidianRelativePath? tryParseScanned(String raw) => tryParse(raw);

  static final RegExp _drivePattern = RegExp('^[A-Za-z]:');
  static final RegExp _schemePattern = RegExp('^[A-Za-z][A-Za-z0-9+.-]*://');

  /// 规范化真实文件名 / 已规范化路径，非法时返回 null。**不解码百分号。**
  static String? normalize(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    final unified = text.replaceAll(r'\', '/');
    if (_schemePattern.hasMatch(unified) || _drivePattern.hasMatch(unified)) {
      return null;
    }
    if (unified.startsWith('/')) {
      return null;
    }
    return _joinSegments(unified.split('/'), decode: false);
  }

  /// 规范化**链接目标文本**，非法时返回 null。百分号只在这里解码一次。
  static String? normalizeLinkTarget(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    final unified = text.replaceAll(r'\', '/');
    if (_schemePattern.hasMatch(unified) || _drivePattern.hasMatch(unified)) {
      return null;
    }
    if (unified.startsWith('/')) {
      return null;
    }
    return _joinSegments(unified.split('/'));
  }

  /// 把 `[base]` 所在目录与 [raw] 拼起来再规范化。
  ///
  /// 用于 Markdown 相对链接：`![](../assets/a.png)` 相对的是**当前笔记所在目录**，
  /// 不是 vault 根目录。越根返回 null。
  static ObsidianRelativePath? resolveRelative(
    ObsidianRelativePath base,
    String raw,
  ) {
    final text = raw.trim();
    if (text.isEmpty) {
      return null;
    }
    final unified = text.replaceAll(r'\', '/');
    if (unified.startsWith('/') ||
        _schemePattern.hasMatch(unified) ||
        _drivePattern.hasMatch(unified)) {
      return null;
    }
    // 只解码链接这一侧的段：`base` 已经是规范化值，再解一次会把扫描得到的
    // `a%20b/` 目录名改成 `a b/`，身份当场漂移。
    final segments = <String>[
      if (base.directory.isNotEmpty) ...base.directory.split('/'),
    ];
    for (final part in unified.split('/')) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      final decoded = _decodeSegment(part);
      if (decoded == null) {
        return null;
      }
      if (decoded == '..') {
        if (segments.isEmpty) {
          return null;
        }
        segments.removeLast();
        continue;
      }
      segments.add(decoded);
    }
    if (segments.isEmpty) {
      return null;
    }
    return ObsidianRelativePath._(segments.join('/'));
  }

  /// 解析 Wikilink 里的路径。
  ///
  /// Wikilink 以 `/` 开头表示「vault 根相对」（Obsidian 的写法），与文件系统绝对
  /// 路径无关，所以这里去掉前导斜杠后按相对路径处理；盘符与协议前缀仍然拒绝。
  ///
  /// 这是**链接目标文本**，百分号按链接语义解码一次。
  static ObsidianRelativePath? fromVaultLink(String raw) {
    var text = raw.trim().replaceAll(r'\', '/');
    if (text.isEmpty) {
      return null;
    }
    while (text.startsWith('/')) {
      text = text.substring(1);
    }
    return tryParseLinkTarget(text);
  }

  /// 拼装并归一化各段。
  ///
  /// [decode] 为 true 时按链接语义解码每段的百分号转义（Markdown / Wikilink 目标
  /// 用）；为 false 时原样保留（扫描得到的真实文件名用），只做分隔符检查。
  static String? _joinSegments(List<String> parts, {bool decode = true}) {
    final segments = <String>[];
    for (final part in parts) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      if (!decode &&
          (part.contains('/') ||
              part.contains(r'\') ||
              part.contains('\u0000'))) {
        return null;
      }
      final decoded = decode ? _decodeSegment(part) : part;
      if (decoded == null) {
        return null;
      }
      if (decoded == '..') {
        if (segments.isEmpty) {
          return null;
        }
        segments.removeLast();
        continue;
      }
      segments.add(decoded);
    }
    if (segments.isEmpty) {
      return null;
    }
    return segments.join('/');
  }

  /// 单段解码：只解码一次，解码后出现分隔符或 NUL 判非法。
  ///
  /// 裸百分号（例如 `100%完成.md`）与不完整转义（`a%2.md`）一律保留原文：这不是
  /// 错误路径，只是文件名里恰好有 `%`。这里自己按 `%XX` 收集字节再解码，而不是
  /// 调 `Uri.decodeComponent` —— 后者遇到 `%` 后跟非十六进制字符会抛
  /// [ArgumentError]，那是 Error 不是 Exception，`catch` 兜不住也不该兜，一条
  /// 文件名带裸 `%` 的笔记就能让整批导入崩掉。
  static String? _decodeSegment(String segment) {
    if (!segment.contains('%')) {
      return _rejectSeparators(segment);
    }
    final result = StringBuffer();
    final pending = <int>[];
    void flushBytes() {
      if (pending.isEmpty) {
        return;
      }
      result.write(utf8.decode(pending, allowMalformed: true));
      pending.clear();
    }

    var index = 0;
    while (index < segment.length) {
      final codeUnit = segment.codeUnitAt(index);
      if (codeUnit == 0x25 &&
          index + 2 < segment.length &&
          _isHexDigit(segment.codeUnitAt(index + 1)) &&
          _isHexDigit(segment.codeUnitAt(index + 2))) {
        pending.add(
          _hexValue(segment.codeUnitAt(index + 1)) * 16 +
              _hexValue(segment.codeUnitAt(index + 2)),
        );
        index += 3;
        continue;
      }
      // 裸 `%` 或半截转义：原样保留这个字符，不做任何替换。
      flushBytes();
      result.writeCharCode(codeUnit);
      index += 1;
    }
    flushBytes();
    return _rejectSeparators(result.toString());
  }

  /// 解码后的单段不允许再出现分隔符或 NUL，否则就是越界路径。
  static String? _rejectSeparators(String decoded) {
    if (decoded.contains('/') ||
        decoded.contains(r'\') ||
        decoded.contains('\u0000')) {
      return null;
    }
    return decoded;
  }

  static bool _isHexDigit(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) {
      return true;
    }
    if (codeUnit >= 0x41 && codeUnit <= 0x46) {
      return true;
    }
    return codeUnit >= 0x61 && codeUnit <= 0x66;
  }

  static int _hexValue(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) {
      return codeUnit - 0x30;
    }
    if (codeUnit >= 0x41 && codeUnit <= 0x46) {
      return codeUnit - 0x41 + 10;
    }
    return codeUnit - 0x61 + 10;
  }

  /// 文件名（含扩展名）。
  String get fileName {
    final index = value.lastIndexOf('/');
    return index < 0 ? value : value.substring(index + 1);
  }

  /// 所在目录，根目录下返回空串。
  String get directory {
    final index = value.lastIndexOf('/');
    return index < 0 ? '' : value.substring(0, index);
  }

  /// 小写扩展名，不含点；没有扩展名返回空串。
  String get extension {
    final name = fileName;
    final index = name.lastIndexOf('.');
    if (index <= 0 || index == name.length - 1) {
      return '';
    }
    return name.substring(index + 1).toLowerCase();
  }

  /// 去掉扩展名的文件名，保留原大小写。
  String get stem {
    final name = fileName;
    final index = name.lastIndexOf('.');
    if (index <= 0) {
      return name;
    }
    return name.substring(0, index);
  }

  /// 是否 Markdown 文件。
  bool get isMarkdown => extension == 'md' || extension == 'markdown';

  @override
  int compareTo(ObsidianRelativePath other) => value.compareTo(other.value);

  @override
  bool operator ==(Object other) =>
      other is ObsidianRelativePath && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

/// 快照里的一个文件。
///
/// [fingerprint] 是**字节级**内容指纹（由复制/扫描阶段算好），只用于「源文变没
/// 变」的比较，不参与身份。路径变化（改名/移动）按新记录处理，这是首版明确的
/// 边界。
class ObsidianVaultFile {
  const ObsidianVaultFile({
    required this.relativePath,
    required this.fingerprint,
    required this.kind,
    this.sizeInBytes = 0,
  });

  /// 按扩展名推断类型并构造。
  factory ObsidianVaultFile.infer({
    required ObsidianRelativePath relativePath,
    required String fingerprint,
    int sizeInBytes = 0,
  }) {
    return ObsidianVaultFile(
      relativePath: relativePath,
      fingerprint: fingerprint,
      sizeInBytes: sizeInBytes,
      kind: kindForExtension(relativePath.extension),
    );
  }

  final ObsidianRelativePath relativePath;

  /// 字节级内容指纹（十六进制），空串表示未知。
  final String fingerprint;

  final int sizeInBytes;

  final ObsidianFileKind kind;

  /// 扩展名 → 类型。首版支持的图片格式在这里集中定义，避免各处各写一份。
  ///
  /// 自己先转小写再匹配：调用方可能直接传 `PNG`、`JPG` 这类原始大小写扩展名，
  /// 而路径规范化后的 [ObsidianRelativePath.extension] 已是小写。
  static ObsidianFileKind kindForExtension(String extension) {
    switch (extension.toLowerCase()) {
      case 'md':
      case 'markdown':
        return ObsidianFileKind.markdown;
      case 'png':
      case 'jpg':
      case 'jpeg':
      case 'gif':
      case 'webp':
      case 'bmp':
      case 'heic':
      case 'heif':
      case 'svg':
        return ObsidianFileKind.image;
      case 'pdf':
      case 'mp3':
      case 'm4a':
      case 'wav':
      case 'ogg':
      case 'flac':
      case 'aac':
      case 'mp4':
      case 'mov':
      case 'webm':
      case 'canvas':
        return ObsidianFileKind.attachment;
      default:
        return ObsidianFileKind.other;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ObsidianVaultFile &&
      other.relativePath == relativePath &&
      other.fingerprint == fingerprint &&
      other.sizeInBytes == sizeInBytes &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(relativePath, fingerprint, sizeInBytes, kind);

  @override
  String toString() => 'ObsidianVaultFile($relativePath, $kind)';
}

/// 一次目录快照。
///
/// [rootPath] 是**本次授权会话**里的暂存根（应用私有目录）。会话结束后根目录可能
/// 被回收，但记录身份、指纹、计划里的相对路径都不受影响 —— 需要时用
/// [rebound] 换根即可。
class ObsidianVaultSnapshot {
  ObsidianVaultSnapshot({
    required this.sourceId,
    required this.rootPath,
    required Iterable<ObsidianVaultFile> files,
    required this.capturedAt,
  }) : files = List<ObsidianVaultFile>.unmodifiable(files);

  final String sourceId;

  /// 暂存根目录的绝对路径。
  final String rootPath;

  /// 快照内全部文件，按相对路径去重后的顺序。
  final List<ObsidianVaultFile> files;

  /// 快照生成时间。
  final DateTime capturedAt;

  /// 换一个暂存根，身份、文件集合与指纹都不变。
  ///
  /// 只用于「同一批文件重新落到了另一个目录」；文件集合或指纹变了必须重新扫描
  /// 并重新 prepare，不能靠换根掩盖内容变化。
  ObsidianVaultSnapshot rebound({required String rootPath}) {
    return ObsidianVaultSnapshot(
      sourceId: sourceId,
      rootPath: rootPath,
      files: files,
      capturedAt: capturedAt,
    );
  }

  ObsidianVaultFile? fileFor(ObsidianRelativePath relativePath) {
    for (final file in files) {
      if (file.relativePath == relativePath) {
        return file;
      }
    }
    return null;
  }

  /// 只含 Markdown 文件的相对路径集合。
  Set<String> get markdownPaths => {
        for (final file in files)
          if (file.kind == ObsidianFileKind.markdown) file.relativePath.value,
      };

  ObsidianVaultIndex get index => ObsidianVaultIndex(files);

  @override
  String toString() =>
      'ObsidianVaultSnapshot($sourceId, ${files.length} files, $rootPath)';
}

/// 快照的查找索引。
///
/// 解析器只通过它解析目标，不自己扫目录：这样「同名文件唯一才匹配」「大小写不同
/// 不合并」这些规则只有一份实现。
class ObsidianVaultIndex {
  ObsidianVaultIndex(Iterable<ObsidianVaultFile> files)
      : _files = List<ObsidianVaultFile>.unmodifiable(files) {
    for (final file in _files) {
      final path = file.relativePath.value;
      _byPath[path] = file;
      final stem = file.relativePath.stem;
      _byStem.putIfAbsent(stem, () => <ObsidianVaultFile>[]).add(file);
      final lower = stem.toLowerCase();
      _byStemIgnoringCase
          .putIfAbsent(lower, () => <ObsidianVaultFile>[])
          .add(file);
    }
  }

  factory ObsidianVaultIndex.fromSnapshot(ObsidianVaultSnapshot snapshot) =>
      ObsidianVaultIndex(snapshot.files);

  final List<ObsidianVaultFile> _files;
  final Map<String, ObsidianVaultFile> _byPath = <String, ObsidianVaultFile>{};
  final Map<String, List<ObsidianVaultFile>> _byStem =
      <String, List<ObsidianVaultFile>>{};
  final Map<String, List<ObsidianVaultFile>> _byStemIgnoringCase =
      <String, List<ObsidianVaultFile>>{};

  Iterable<ObsidianVaultFile> get files => _files;

  int get length => _files.length;

  bool get isEmpty => _files.isEmpty;

  /// 精确路径查找（大小写敏感）。
  ObsidianVaultFile? exact(String relativePath) => _byPath[relativePath];

  /// 按文件名主干查找，大小写敏感，结果可能为空或多条。
  List<ObsidianVaultFile> byStem(String stem) =>
      _byStem[stem] ?? const <ObsidianVaultFile>[];

  /// 忽略大小写按主干查找，只用于判断「是不是只有大小写不同」。
  ///
  /// 命中不代表可以合并：解析器据此给 [ObsidianDiagnosticCode.linkCaseMismatch]
  /// 诊断，而不是悄悄选一个。
  List<ObsidianVaultFile> byStemIgnoringCase(String stem) =>
      _byStemIgnoringCase[stem.toLowerCase()] ?? const <ObsidianVaultFile>[];

  @override
  String toString() => 'ObsidianVaultIndex(${_files.length} files)';
}

/// 一个时间字段的取值。
class ObsidianTimeValue {
  const ObsidianTimeValue({
    required this.key,
    required this.rawValue,
    required this.value,
  });

  /// frontmatter 里的原始键名（保留大小写，便于预览说明取值来源）。
  final String key;

  /// 原始文本值。
  final String rawValue;

  /// 解析后的时间。
  final DateTime value;

  @override
  bool operator ==(Object other) =>
      other is ObsidianTimeValue &&
      other.key == key &&
      other.rawValue == rawValue &&
      other.value == value;

  @override
  int get hashCode => Object.hash(key, rawValue, value);

  @override
  String toString() => 'ObsidianTimeValue($key: $rawValue)';
}

/// 文件开头 YAML frontmatter 的解析结果。
///
/// 无论解析成功与否，[rawBlock] 都保留原文（含 `---` 行）。非法 YAML 不吞正文：
/// 正文照常解析，诊断里给出 [ObsidianDiagnosticCode.frontmatterInvalid]，
/// 原始块由调用方按 [preservedBlock] 决定是否原样附回。
class ObsidianFrontmatter {
  ObsidianFrontmatter({
    required this.present,
    this.rawBlock = '',
    this.isValid = true,
    this.error,
    Map<String, Object?> properties = const <String, Object?>{},
    List<String> tags = const <String>[],
    List<String> aliases = const <String>[],
    this.created,
    this.updated,
    List<String> unknownKeys = const <String>[],
  })  : properties = Map<String, Object?>.unmodifiable(properties),
        tags = List<String>.unmodifiable(tags),
        aliases = List<String>.unmodifiable(aliases),
        unknownKeys = List<String>.unmodifiable(unknownKeys);

  /// 没有 frontmatter。
  const ObsidianFrontmatter.absent()
      : present = false,
        rawBlock = '',
        isValid = true,
        error = null,
        properties = const <String, Object?>{},
        tags = const <String>[],
        aliases = const <String>[],
        created = null,
        updated = null,
        unknownKeys = const <String>[];

  /// 文件开头是否存在 frontmatter 块。
  final bool present;

  /// 原始块原文，含首尾 `---` 行；不存在时为空串。
  final String rawBlock;

  /// YAML 是否解析成功且是映射。
  final bool isValid;

  /// 解析失败的原因，成功时为 null。
  final String? error;

  /// 解析后的属性，键保留原文大小写。
  final Map<String, Object?> properties;

  /// `tags` / `tag` 合并去重后的标签（不含 `#`）。
  final List<String> tags;

  /// `aliases` / `alias` 合并去重后的别名，只用于辅助显示。
  final List<String> aliases;

  /// 采用的时间字段，按契约里冻结的优先级选出。
  final ObsidianTimeValue? created;

  /// 更新时间字段，仅作参考，不参与身份。
  final ObsidianTimeValue? updated;

  /// 不认识的属性键，原文保留在 [rawBlock] 里。
  final List<String> unknownKeys;

  /// 是否需要在正文里附回原始 YAML 块。
  ///
  /// 规则：**只要有原始块就附回**，不管键名认不认识。
  ///
  /// 反例（首版踩过的坑）：只写 `aliases` 且 `created` 非法时，`aliases` 只是
  /// 辅助显示信息、`created` 又没解析出来，剥离 frontmatter 之后这段原文就再
  /// 也没有可靠出口了 —— 用户手写的属性被静默丢弃。宁可每条笔记末尾多一段
  /// 可读的 YAML 代码块，也不能丢数据；B 负责把它作为正文末尾的 ```yaml 代码
  /// 块写入，属性本身另有正式字段时也一样保留原文。
  bool get needsRawBlockInBody => present && rawBlock.isNotEmpty;

  /// 需要附回正文的原始块，不需要时为 null。
  String? get preservedBlock =>
      needsRawBlockInBody && rawBlock.isNotEmpty ? rawBlock : null;

  /// 冻结的创建时间字段名单，**按优先级从高到低**。
  ///
  /// 只认这些键（大小写不敏感）。值可以是 `2024-05-01`、`2024-05-01 12:30`、
  /// `2024-05-01T12:30:00+08:00` 这类可被 `DateTime.tryParse` 识别的写法。
  /// 都不存在或都非法时，草稿不给时间，由导入层使用本次导入时间。
  static const List<String> createdTimeKeys = <String>[
    'created',
    'created_at',
    'createdat',
    'date',
    'ctime',
  ];

  /// 冻结的更新时间字段名单，按优先级从高到低。只作展示参考。
  static const List<String> updatedTimeKeys = <String>[
    'updated',
    'updated_at',
    'updatedat',
    'modified',
    'last_modified',
    'lastmod',
    'mtime',
  ];

  /// 标签属性名。
  static const List<String> tagKeys = <String>['tags', 'tag'];

  /// 别名属性名。
  static const List<String> aliasKeys = <String>['aliases', 'alias'];

  @override
  String toString() => 'ObsidianFrontmatter(present: $present, '
      'valid: $isValid, tags: ${tags.length}, unknown: ${unknownKeys.length})';
}

/// 一个语法区间，半开区间 `[start, end)`。
class ObsidianSyntaxSpan {
  const ObsidianSyntaxSpan({
    required this.start,
    required this.end,
    required this.kind,
  })  : assert(start >= 0, '区间起点不能为负'),
        assert(end >= start, '区间终点不能小于起点');

  final int start;

  final int end;

  final ObsidianSpanKind kind;

  int get length => end - start;

  bool contains(int offset) => offset >= start && offset < end;

  /// 取出原文里对应的片段。
  String slice(String text) => text.substring(start, end);

  @override
  bool operator ==(Object other) =>
      other is ObsidianSyntaxSpan &&
      other.start == start &&
      other.end == end &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(start, end, kind);

  @override
  String toString() => 'ObsidianSyntaxSpan($kind, $start..$end)';
}

/// 正文里提取到的一个标签。
class ObsidianTagHit {
  const ObsidianTagHit({required this.tag, required this.span});

  /// 标签内容，不含 `#`，保留层级（例如 `读书/技术`）。
  final String tag;

  final ObsidianSyntaxSpan span;

  @override
  bool operator ==(Object other) =>
      other is ObsidianTagHit && other.tag == tag && other.span == span;

  @override
  int get hashCode => Object.hash(tag, span);

  @override
  String toString() => 'ObsidianTagHit(#$tag)';
}

/// 一个链接或嵌入目标。
///
/// [span] 是**相对 [ObsidianNoteDraft.content] 的偏移**，B 用它做原地替换；
/// [rawText] 是原文片段，便于校验替换位置没有错位。
class ObsidianLinkTarget {
  const ObsidianLinkTarget({
    required this.kind,
    required this.span,
    required this.rawText,
    required this.target,
    required this.resolution,
    this.alias = '',
    this.anchor = '',
    this.resolvedRelativePath,
    this.candidates = const <String>[],
    this.degraded = false,
  });

  final ObsidianLinkKind kind;

  final ObsidianSyntaxSpan span;

  /// 原文片段，例如 `![[图片.png|300]]`。
  final String rawText;

  /// 原始目标文本（未规范化、未解码），例如 `笔记/目标`。
  final String target;

  /// 可见别名；`[[目标|别名]]` 里是 `别名`，`[文字](x)` 里是 `文字`。
  final String alias;

  /// 锚点部分（`#` 之后），没有则为空串。
  final String anchor;

  final ObsidianLinkResolution resolution;

  /// 解析成功时的目标相对路径。
  final ObsidianRelativePath? resolvedRelativePath;

  /// 歧义时的候选路径，按路径排序，便于预览稳定展示。
  final List<String> candidates;

  /// 是否已按首版规则降级（例如笔记嵌入转普通引用）。
  final bool degraded;

  /// 是否图片/媒体。
  bool get isMedia =>
      kind == ObsidianLinkKind.imageEmbed ||
      kind == ObsidianLinkKind.markdownImage;

  /// 是否指向笔记。
  bool get isNoteLink =>
      kind == ObsidianLinkKind.wikilink ||
      kind == ObsidianLinkKind.noteEmbed ||
      kind == ObsidianLinkKind.markdownLink;

  /// 是否解析成功。
  bool get isResolved => resolution == ObsidianLinkResolution.resolved;

  /// 是否外部地址。
  bool get isExternal => resolution == ObsidianLinkResolution.external;

  @override
  bool operator ==(Object other) =>
      other is ObsidianLinkTarget &&
      other.kind == kind &&
      other.span == span &&
      other.rawText == rawText &&
      other.target == target &&
      other.alias == alias &&
      other.anchor == anchor &&
      other.resolution == resolution &&
      other.resolvedRelativePath == resolvedRelativePath &&
      _sameStrings(other.candidates, candidates) &&
      other.degraded == degraded;

  @override
  int get hashCode => Object.hash(
        kind,
        span,
        rawText,
        target,
        alias,
        anchor,
        resolution,
        resolvedRelativePath,
        Object.hashAll(candidates),
        degraded,
      );

  @override
  String toString() => 'ObsidianLinkTarget($kind, $target -> $resolution)';
}

/// 一条记录的身份：来源 + 规范化相对路径。
///
/// 刻意不含正文、时间、导入选项与快照根目录：这些都会变，身份不能变。
class ObsidianNoteIdentity {
  const ObsidianNoteIdentity({
    required this.sourceId,
    required this.relativePath,
  });

  final String sourceId;

  final ObsidianRelativePath relativePath;

  /// 记录身份键，`<sourceId>|<相对路径>`。
  ///
  /// 同时用作 [ObsidianImportSummary.failedSourceKeys] 的取值和失败重试的范围。
  /// sourceId 里不允许出现 `|`（见 [ObsidianImportSource]），所以拼接无歧义。
  String get sourceKey => '$sourceId|${relativePath.value}';

  @override
  bool operator ==(Object other) =>
      other is ObsidianNoteIdentity &&
      other.sourceId == sourceId &&
      other.relativePath == relativePath;

  @override
  int get hashCode => Object.hash(sourceId, relativePath);

  @override
  String toString() => 'ObsidianNoteIdentity($sourceKey)';
}

/// 一条解析出来的待导入笔记。
///
/// 分工边界（很重要）：
/// - [content] 是**去掉 frontmatter 的原文**，A 不改写任何需要本地 ID 的语法。
///   `[[目标]]`、`![[图片.png]]` 都原样保留，B 按 [links] 里的区间替换成
///   NoteReference payload 或正式图片路径。
/// - 文件名标题、原始 YAML 块也不在 [content] 里：前者由调用方在写入/渲染时
///   用 `# ${title}` 前置（见 [needsTitleHeading]），后者见
///   [ObsidianFrontmatter.preservedBlock]。这样 [links] 的区间永远与 [content]
///   对齐，B 不需要做偏移换算。
class ObsidianNoteDraft {
  ObsidianNoteDraft({
    required this.identity,
    required this.title,
    required this.content,
    required this.rawMarkdown,
    required this.frontmatter,
    required this.fileFingerprint,
    Iterable<String> tags = const <String>[],
    Iterable<ObsidianTagHit> tagHits = const <ObsidianTagHit>[],
    Iterable<ObsidianLinkTarget> links = const <ObsidianLinkTarget>[],
    Iterable<ObsidianSyntaxSpan> protectedSpans = const <ObsidianSyntaxSpan>[],
    Iterable<ObsidianImportDiagnostic> diagnostics =
        const <ObsidianImportDiagnostic>[],
    this.leadingHeading,
    this.createdAt,
    this.updatedAt,
  })  : tags = List<String>.unmodifiable(tags),
        tagHits = List<ObsidianTagHit>.unmodifiable(tagHits),
        links = List<ObsidianLinkTarget>.unmodifiable(links),
        protectedSpans = List<ObsidianSyntaxSpan>.unmodifiable(protectedSpans),
        diagnostics = List<ObsidianImportDiagnostic>.unmodifiable(diagnostics);

  final ObsidianNoteIdentity identity;

  /// 文件名标题：去掉 `.md` 的主干，保留原大小写。
  final String title;

  /// 去掉 frontmatter 后的原文 Markdown，[links] 与 [tagHits] 的区间以它为基准。
  final String content;

  /// 完整原文（含 frontmatter），供预览「查看原文」使用。
  final String rawMarkdown;

  final ObsidianFrontmatter frontmatter;

  /// 快照里该文件的字节级指纹，用于「源文变没变」的比较。
  final String fileFingerprint;

  /// frontmatter 与正文标签合并去重后的标签，不含 `#`。
  final List<String> tags;

  /// 正文标签的位置，供预览高亮或 B 做引用改写。
  final List<ObsidianTagHit> tagHits;

  /// 全部链接与嵌入，按出现顺序。
  final List<ObsidianLinkTarget> links;

  /// 代码块、行内代码与转义区间；这些位置里的 `[[...]]`、`#tag` 不是语法。
  final List<ObsidianSyntaxSpan> protectedSpans;

  final List<ObsidianImportDiagnostic> diagnostics;

  /// 正文开头第一个 H1 的文本；没有则为 null。
  ///
  /// 用于判断「文件名标题是否需要额外插入」：源文已经以同名 H1 开头时不重复插。
  final String? leadingHeading;

  /// 采用的时间；为 null 时由导入层使用本次导入时间。
  final DateTime? createdAt;

  /// 更新时间，仅作参考。
  final DateTime? updatedAt;

  /// 记录身份键。
  String get sourceKey => identity.sourceKey;

  /// 来源 ID。
  String get sourceId => identity.sourceId;

  /// 规范化相对路径。
  ObsidianRelativePath get relativePath => identity.relativePath;

  /// 是否需要在正文前插入 `# 文件名`。
  bool get needsTitleHeading {
    final heading = leadingHeading?.trim();
    return heading == null || heading != title;
  }

  /// 是否有可导入内容：有正文，或者有解析成功的图片。
  bool get hasImportableContent {
    if (hasBodyText) {
      return true;
    }
    return media.any((link) => link.isResolved);
  }

  /// 去掉媒体嵌入之后是否还剩正文。
  ///
  /// 只写了一个 `![[图.png]]` 的笔记，[content] 里仍然留着这段嵌入语法（原文必须
  /// 保留），但它没有任何可见文字。判断「纯图片」和「有没有正文」都得看剥掉媒体
  /// 之后的部分，否则纯图片笔记会被当成有正文，跳过提示永远不会出现。
  bool get hasBodyText => visibleText(content, links).trim().isNotEmpty;

  /// 是否纯图片记录（除图片嵌入外没有正文）。
  bool get isImageOnly => !hasBodyText && media.isNotEmpty;

  /// 把「会被换成真正图片」的嵌入区间从 [content] 中摘掉，得到可见文字。
  ///
  /// 只摘解析成功的媒体嵌入，另外两种情况要保留：
  /// - `[[另一篇]]` 是可见文字，用户能看到它；
  /// - `![[手册.pdf]]`、`![[没有的图.png]]` 这类没解析成功的嵌入，导入时原样留在
  ///   正文里，同样是用户看得到的文字。把它们也摘掉，会让一条只有 PDF 嵌入的笔记
  ///   被误判成空笔记直接跳过。
  static String visibleText(
    String content,
    Iterable<ObsidianLinkTarget> links,
  ) {
    final spans = links
        .where((link) => link.isMedia && link.isResolved)
        .map((link) => link.span)
        .toList(growable: false)
      ..sort((left, right) => left.start.compareTo(right.start));
    if (spans.isEmpty) {
      return content;
    }
    final buffer = StringBuffer();
    var cursor = 0;
    for (final span in spans) {
      if (span.start > cursor) {
        buffer.write(content.substring(cursor, span.start));
      }
      if (span.end > cursor) {
        cursor = span.end;
      }
    }
    if (cursor < content.length) {
      buffer.write(content.substring(cursor));
    }
    return buffer.toString();
  }

  /// 图片与媒体嵌入。
  List<ObsidianLinkTarget> get media =>
      links.where((link) => link.isMedia).toList(growable: false);

  /// 指向笔记的链接。
  List<ObsidianLinkTarget> get noteLinks =>
      links.where((link) => link.isNoteLink).toList(growable: false);

  /// 没解析成功的链接（歧义、缺失、不支持、越根）。
  List<ObsidianLinkTarget> get unresolvedLinks => links
      .where(
        (link) =>
            !link.isResolved &&
            !link.isExternal &&
            link.resolution != ObsidianLinkResolution.selfAnchor,
      )
      .toList(growable: false);

  @override
  String toString() => 'ObsidianNoteDraft($sourceKey, links: ${links.length}, '
      'tags: ${tags.length})';
}

/// 一条重复判定。
class ObsidianDuplicateCandidate {
  const ObsidianDuplicateCandidate({
    required this.sourceKey,
    required this.existingNoteId,
    required this.kind,
  });

  final String sourceKey;

  /// 已存在的本地笔记 ID。
  final String existingNoteId;

  final ObsidianDuplicateKind kind;

  @override
  bool operator ==(Object other) =>
      other is ObsidianDuplicateCandidate &&
      other.sourceKey == sourceKey &&
      other.existingNoteId == existingNoteId &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(sourceKey, existingNoteId, kind);

  @override
  String toString() =>
      'ObsidianDuplicateCandidate($sourceKey, $existingNoteId, $kind)';
}

/// 一条诊断。
class ObsidianImportDiagnostic {
  const ObsidianImportDiagnostic({
    required this.code,
    required this.message,
    this.severity = ObsidianDiagnosticSeverity.warning,
    this.sourceKey,
    this.relativePath,
    this.span,
  });

  final ObsidianDiagnosticCode code;

  /// 面向用户的说明文案；程序逻辑不要匹配这段文字。
  final String message;

  final ObsidianDiagnosticSeverity severity;

  /// 关联的记录身份键；整批级诊断（例如目录不可读）为 null。
  final String? sourceKey;

  /// 关联的相对路径。
  final ObsidianRelativePath? relativePath;

  /// 关联的语法区间。
  final ObsidianSyntaxSpan? span;

  /// 是否影响导入。
  bool get isBlocking => severity == ObsidianDiagnosticSeverity.error;

  @override
  bool operator ==(Object other) =>
      other is ObsidianImportDiagnostic &&
      other.code == code &&
      other.message == message &&
      other.severity == severity &&
      other.sourceKey == sourceKey &&
      other.relativePath == relativePath &&
      other.span == span;

  @override
  int get hashCode =>
      Object.hash(code, message, severity, sourceKey, relativePath, span);

  @override
  String toString() => 'ObsidianImportDiagnostic($code, $message)';
}

/// 一次预览产出的导入计划。
///
/// prepare 阶段只解析与查重，不写库。用户确认后才交给 commit。
class ObsidianImportPlan {
  ObsidianImportPlan({
    required this.planId,
    required this.source,
    required this.snapshotRoot,
    required Iterable<ObsidianNoteDraft> drafts,
    Iterable<ObsidianDuplicateCandidate> duplicates =
        const <ObsidianDuplicateCandidate>[],
    Iterable<ObsidianImportDiagnostic> diagnostics =
        const <ObsidianImportDiagnostic>[],
    this.options = const ObsidianImportOptions(),
  })  : drafts = List<ObsidianNoteDraft>.unmodifiable(drafts),
        duplicates = List<ObsidianDuplicateCandidate>.unmodifiable(duplicates),
        diagnostics = List<ObsidianImportDiagnostic>.unmodifiable(diagnostics);

  /// 计划 ID，由 B 生成，用于日志与幂等。
  final String planId;

  final ObsidianImportSource source;

  /// 生成本计划时的暂存根；换根用 [rebound]，身份与指纹不变。
  final String snapshotRoot;

  final List<ObsidianNoteDraft> drafts;

  final List<ObsidianDuplicateCandidate> duplicates;

  /// 整批级诊断 + 每条笔记的诊断汇总。
  ///
  /// 包含 prepare 自己产生的（空笔记、缺图、读取失败）与解析器返回的
  /// （frontmatter 非法、链接歧义、大小写不匹配、锚点降级、不支持语法等）。
  /// 解析成功的草稿也会汇总进来，所以这里**不只有错误**：warning 与 info
  /// 级诊断同样存在，判断「是否失败」要看 [ObsidianImportSummary.failedSourceKeys]
  /// 或诊断的 severity，不要拿这个列表是否为空来推断成败。
  final List<ObsidianImportDiagnostic> diagnostics;

  final ObsidianImportOptions options;

  /// 识别到的笔记条数。
  int get noteCount => drafts.length;

  /// 其中默认会提交的条数（排除重复）。
  int get pendingNoteCount => pendingDrafts.length;

  /// 重复的记录身份集合。
  Set<String> get duplicateSourceKeys =>
      {for (final duplicate in duplicates) duplicate.sourceKey};

  /// 默认会提交的草稿（排除重复）。
  List<ObsidianNoteDraft> get pendingDrafts {
    final duplicated = duplicateSourceKeys;
    return drafts
        .where((draft) => !duplicated.contains(draft.sourceKey))
        .toList(growable: false);
  }

  /// 图片与媒体引用总数。
  int get imageCount =>
      drafts.fold<int>(0, (sum, draft) => sum + draft.media.length);

  /// 解析成功、提交时会复制的图片数。
  int get resolvedImageCount => drafts.fold<int>(
        0,
        (sum, draft) =>
            sum + draft.media.where((link) => link.isResolved).length,
      );

  /// 未解析成功的链接数。
  int get unresolvedLinkCount =>
      drafts.fold<int>(0, (sum, draft) => sum + draft.unresolvedLinks.length);

  /// 不支持语法/附件的诊断条数。
  int get unsupportedCount => drafts.fold<int>(
        0,
        (sum, draft) =>
            sum +
            draft.diagnostics
                .where(
                  (diagnostic) =>
                      diagnostic.code ==
                          ObsidianDiagnosticCode.unsupportedSyntax ||
                      diagnostic.code ==
                          ObsidianDiagnosticCode.unsupportedAttachment,
                )
                .length,
      );

  /// 是否没有任何记录。
  bool get isEmpty => drafts.isEmpty;

  late final Map<String, ObsidianNoteDraft> _draftsBySourceKey = () {
    final map = <String, ObsidianNoteDraft>{};
    for (final draft in drafts) {
      map.putIfAbsent(draft.sourceKey, () => draft);
    }
    return map;
  }();

  /// 按身份键取草稿。
  ObsidianNoteDraft? draftFor(String sourceKey) =>
      _draftsBySourceKey[sourceKey];

  /// 只保留这批身份键，其余从计划中摘掉。
  ///
  /// 用于「补图后只重试失败集合」：范围按 key 而不是按条数或按下标，因此源文件
  /// 顺序变化、用户改了跳过选择都不会串位。传 null 表示不裁剪。
  ObsidianImportPlan restrictTo(Set<String>? sourceKeys) {
    if (sourceKeys == null) {
      return this;
    }
    final kept = drafts
        .where((draft) => sourceKeys.contains(draft.sourceKey))
        .toList(growable: false);
    final keptKeys = {for (final draft in kept) draft.sourceKey};
    return ObsidianImportPlan(
      planId: planId,
      source: source,
      snapshotRoot: snapshotRoot,
      drafts: kept,
      duplicates: duplicates
          .where((duplicate) => keptKeys.contains(duplicate.sourceKey))
          .toList(growable: false),
      diagnostics: diagnostics,
      options: options,
    );
  }

  /// 换一个暂存根，其余全部保持原样。
  ///
  /// 只适用于「同一批文件换了个目录」：计划里的身份、相对路径、指纹、诊断与重复
  /// 判定都不变，所以失败重试的范围也不会变。文件集合或指纹变了必须重新 prepare。
  ObsidianImportPlan rebound({required String snapshotRoot}) {
    return ObsidianImportPlan(
      planId: planId,
      source: source,
      snapshotRoot: snapshotRoot,
      drafts: drafts,
      duplicates: duplicates,
      diagnostics: diagnostics,
      options: options,
    );
  }

  @override
  String toString() => 'ObsidianImportPlan($planId, notes: $noteCount, '
      'duplicates: ${duplicates.length}, pending: $pendingNoteCount)';
}

/// 一次提交的结果汇总。
///
/// 计数按**实际提交结果**算：跳过的重复不计入导入也不计入失败；缺失图片只统计
/// 本次实际尝试导入的记录。
class ObsidianImportSummary {
  ObsidianImportSummary({
    required this.outcome,
    this.importedNotes = 0,
    this.skippedDuplicates = 0,
    this.failedNotes = 0,
    this.savedImages = 0,
    this.missingImages = 0,
    this.unresolvedLinks = 0,
    this.unsupportedItems = 0,
    Iterable<String> failedSourceKeys = const <String>[],
    Iterable<String> requiresPreviewSourceKeys = const <String>[],
    Iterable<ObsidianImportDiagnostic> diagnostics =
        const <ObsidianImportDiagnostic>[],
  })  : failedSourceKeys = List<String>.unmodifiable(failedSourceKeys),
        requiresPreviewSourceKeys =
            List<String>.unmodifiable(requiresPreviewSourceKeys),
        diagnostics = List<ObsidianImportDiagnostic>.unmodifiable(diagnostics);

  /// 全部失败、没有写入任何笔记的结果。
  ObsidianImportSummary.failed({
    Iterable<String> failedSourceKeys = const <String>[],
    Iterable<ObsidianImportDiagnostic> diagnostics =
        const <ObsidianImportDiagnostic>[],
  }) : this(
          outcome: ObsidianImportOutcome.failed,
          failedNotes: failedSourceKeys.length,
          failedSourceKeys: failedSourceKeys,
          diagnostics: diagnostics,
        );

  final ObsidianImportOutcome outcome;

  final int importedNotes;

  final int skippedDuplicates;

  final int failedNotes;

  final int savedImages;

  final int missingImages;

  final int unresolvedLinks;

  final int unsupportedItems;

  /// 本次失败（含缺图未提交）的记录身份集合。
  ///
  /// 这是失败范围的**唯一来源**：重试只交这批 key，页面不要从 [diagnostics]
  /// 的文案或计数反推。
  final List<String> failedSourceKeys;

  /// 需要重新预览才能重试的记录：刷新快照后源文件指纹变了。
  ///
  /// 这些 key 不在 [failedSourceKeys] 里重复出现，也不在本次提交范围内。
  final List<String> requiresPreviewSourceKeys;

  /// 诊断明细，用于展示原因；不用于推导失败身份。
  final List<ObsidianImportDiagnostic> diagnostics;

  /// 失败身份集合。
  Set<String> get failedSourceKeySet => failedSourceKeys.toSet();

  /// 是否需要重新预览的身份集合。
  Set<String> get requiresPreviewSourceKeySet =>
      requiresPreviewSourceKeys.toSet();

  /// 是否什么都没做（全部被跳过或全部重复）。
  bool get hasNoChanges => importedNotes == 0 && failedNotes == 0;

  /// 是否有失败。
  bool get hasFailures => failedSourceKeys.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ObsidianImportSummary &&
      other.outcome == outcome &&
      other.importedNotes == importedNotes &&
      other.skippedDuplicates == skippedDuplicates &&
      other.failedNotes == failedNotes &&
      other.savedImages == savedImages &&
      other.missingImages == missingImages &&
      other.unresolvedLinks == unresolvedLinks &&
      other.unsupportedItems == unsupportedItems &&
      _sameStrings(other.failedSourceKeys, failedSourceKeys) &&
      _sameStrings(
        other.requiresPreviewSourceKeys,
        requiresPreviewSourceKeys,
      ) &&
      _sameItems(other.diagnostics, diagnostics);

  @override
  int get hashCode => Object.hash(
        outcome,
        importedNotes,
        skippedDuplicates,
        failedNotes,
        savedImages,
        missingImages,
        unresolvedLinks,
        unsupportedItems,
        Object.hashAll(failedSourceKeys),
        Object.hashAll(requiresPreviewSourceKeys),
        Object.hashAll(diagnostics),
      );

  @override
  String toString() => 'ObsidianImportSummary($outcome, '
      'imported: $importedNotes, skipped: $skippedDuplicates, '
      'failed: $failedNotes, missingImages: $missingImages, '
      'failedKeys: ${failedSourceKeys.length})';
}

/// 已导入记录的映射。
///
/// B 在事务成功后才登记。它让「同一来源同一路径」可以判成重复，也让源文件变化
/// 能与「本地被编辑过」区分开：本地正文与 [contentFingerprint] 不一致就说明用户
/// 改过，重导不能覆盖。
class ObsidianImportBinding {
  const ObsidianImportBinding({
    required this.sourceId,
    required this.relativePath,
    required this.localNoteId,
    required this.fileFingerprint,
    required this.importedAt,
    this.contentFingerprint = '',
  });

  final String sourceId;

  final ObsidianRelativePath relativePath;

  /// 已写入的本地笔记 ID。
  final String localNoteId;

  /// 导入时源文件的字节级指纹。
  final String fileFingerprint;

  /// 导入时写进库的正文指纹，用于识别「本地被编辑过」。
  final String contentFingerprint;

  final DateTime importedAt;

  /// 记录身份键，与 [ObsidianNoteIdentity.sourceKey] 同口径。
  String get sourceKey => '$sourceId|${relativePath.value}';

  @override
  bool operator ==(Object other) =>
      other is ObsidianImportBinding &&
      other.sourceId == sourceId &&
      other.relativePath == relativePath &&
      other.localNoteId == localNoteId &&
      other.fileFingerprint == fileFingerprint &&
      other.contentFingerprint == contentFingerprint &&
      other.importedAt == importedAt;

  @override
  int get hashCode => Object.hash(
        sourceId,
        relativePath,
        localNoteId,
        fileFingerprint,
        contentFingerprint,
        importedAt,
      );

  @override
  String toString() => 'ObsidianImportBinding($sourceKey -> $localNoteId)';
}

bool _sameStrings(List<String> a, List<String> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

bool _sameItems<T>(List<T> a, List<T> b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}
