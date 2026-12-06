// OBS-02 · 本地 ID 派生
//
// 契约（`ObsidianLocalIdResolver`）只要求「同一身份恒定同 ID，且只用路由安全
// 字符」。这里沿用 `MemosImportSource` 的既有做法：来源身份的 sha1 短指纹做
// 命名空间，相对路径做无补位 base64Url 段。
//
// 不在这里定义来源身份类型：身份是 A 契约里的 `ObsidianImportSource` /
// `ObsidianNoteIdentity`，B 只消费，避免同一概念出现两份实现。
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';

/// 稳定本地 ID 的派生规则。
///
/// 两条不变式，UI 与持久化都依赖它们：
/// * 同一 [ObsidianNoteIdentity] 永远得到同一个 ID（重导零新增、重试不串位）；
/// * ID 只含 `A-Za-z0-9-_`，可以原样拼进 `/note/$id`：GoRouter 解 `%XX` 时不会
///   改动它，`=`、`+`、`/` 一个都不会出现。
class ObsidianLocalIdScheme {
  const ObsidianLocalIdScheme();

  /// 本地笔记 ID 前缀。`local_` 与 `Note.isLocalId` 兼容，`obsidian` 段便于
  /// 日志里一眼认出是哪个导入器写的行。
  static const String localIdPrefix = 'local_obsidian_';

  /// 来源身份的命名空间片段：sha1 十六进制前 10 位。
  ///
  /// 不把 sourceId 直接拼进 ID：它可能含路径分隔符、空格、非 ASCII，塞进路由
  /// 既要转义又容易在解码后变样。短哈希固定长度，且不同来源撞车概率可忽略。
  static String fingerprintOf(String sourceId) =>
      sha1.convert(utf8.encode(sourceId)).toString().substring(0, 10);

  /// 按记录身份派生本地 ID。
  ///
  /// [ObsidianNoteIdentity.relativePath] 必须是 A 已规范化的结果（真实文件名
  /// 入口，不解码百分号）。这里只做编码，不重新解析路径——二次解码会让
  /// `a%20b.md` 在两轮之间换身份。
  static String resolve(ObsidianNoteIdentity identity) {
    final segment = _encodeSegment(identity.relativePath.value);
    return '$localIdPrefix${fingerprintOf(identity.sourceId)}_$segment';
  }

  /// 供 `ObsidianImportService` 注入的回调形态，与 [resolve] 完全等价。
  static ObsidianLocalIdResolver get resolver => resolve;

  /// 无补位 base64Url：只产出 `A-Za-z0-9-_`，不含 `=`。
  ///
  /// 无补位仍保持单射（不同输入必得不同输出），只是不能反解回原文——这里
  /// 本就不需要反解。
  static String _encodeSegment(String raw) =>
      base64Url.encode(utf8.encode(raw)).replaceAll('=', '');
}
