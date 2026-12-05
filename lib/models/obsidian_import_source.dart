// OBS-02 · 纯数据模型：来源身份 + ID 派生
//
// 只放「能独立成立、不依赖 A 的解析契约」的部分——来源身份的本地 ID
// 派生规则。它对齐 `MemosImportSource` 的既有做法（sha1 短指纹 + 无补位
// base64Url），保证拼进 /note/$id 路由安全、且「来源身份不同 / 相对路径
// 不同 => 本地 ID 不同」。
//
// 不在此定义 A 的解析结构或 prepare/commit 接口；那些等 A 的契约 SHA。
import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 一个已登记 / 待登记的 Obsidian 来源身份。
///
/// 身份只由稳定的 [key] 决定：来源注册表的主键、用户显式选择的那个值，
/// **绝不**是 vault 目录显示名或某次 SAF 快照的临时路径。因此：
/// * 用户给 vault 目录改名 → key 不变 → 全部本地 ID 不变 → 同源重导零新增；
/// * 两台设备上同名的 `日记/2026-01-01.md` → key 不同 → 指纹不同 →
///   本地 ID 不同，不会被误当成同一篇合并。
class ObsidianImportSource {
  const ObsidianImportSource({
    required this.key,
    this.displayName,
  });

  /// 稳定的来源身份（主键）。由调用方在用户确认「新来源 / 复用已有来源」
  /// 后提供，本类不自行生成、不猜测。
  final String key;

  /// 仅用于界面展示的名称，任何身份判定都不读它。
  final String? displayName;

  /// key 的 sha1 十六进制前 10 位，作为本地 ID 的命名空间片段。
  ///
  /// 用 sha1 而非直接把 key 拼进 ID：key 可能含路径分隔符、空格等，
  /// 不宜出现在路由里；短哈希足够区分不同来源，且长度固定便于阅读。
  String get fingerprint =>
      sha1.convert(utf8.encode(key)).toString().substring(0, 10);

  /// 本地笔记 ID 前缀。`local_` 与 `Note.isLocalId` 兼容，
  /// 额外一段 `obsidian` 便于日志里一眼认出是哪个导入器。
  static const String localIdPrefix = 'local_obsidian_';

  /// 由「规范化相对 Markdown 路径」派生本地笔记 ID。
  ///
  /// [normalizedRelativePath] 必须已由 A 规范化（`/` 分隔、去 `./`、
  /// vault 内 `../` 归一、UTF-8/百分号只解码一次、**不做大小写折叠**）。
  /// 本方法只做编码，不重新解析路径。
  String localIdFor(String normalizedRelativePath) {
    final segment = _encodeSegment(normalizedRelativePath);
    return '$localIdPrefix${fingerprint}_$segment';
  }

  /// 无补位 base64Url：输出只含 `A-Za-z0-9-_`，不含 `=`、`+`、`/`，
  /// 因此整段 ID 是 URL 安全字符，GoRouter 解码 `%XX` 时不会改变它。
  ///
  /// 无补位仍保持单射（不同输入必得不同输出），只是不再能直接解码回原文——
  /// 这里本就不需要反解。
  static String _encodeSegment(String raw) =>
      base64Url.encode(utf8.encode(raw)).replaceAll('=', '');
}
