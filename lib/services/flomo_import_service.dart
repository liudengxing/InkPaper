import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/flomo_import_models.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/flomo_html_parser.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

/// 解析回调：把 HTML 文本变成 [FlomoParseResult]。
///
/// 默认走 [FlomoHtmlParser.parse]；测试注入假回调，让持久化逻辑不必依赖真实
/// HTML 结构。
typedef FlomoHtmlParseCallback = FutureOr<FlomoParseResult> Function(
  String html,
  FlomoImportOptions options,
);

/// 附件复制回调：把源文件内容写到目标文件。
typedef FlomoAttachmentCopy = Future<void> Function(File source, File target);

/// flomo 导入的持久化服务（FLOMO-02）。
///
/// 分工：解析归 A，页面归 C，这里只做三件事——
/// 1. [prepare]：解析 + **全库**查重，产出一份确定的 [FlomoImportPlan]；
/// 2. [commit]：按用户的跳过决定复制附件、事务落库、按实际结果给 summary；
/// 3. 数据一致性：附件先落地再进事务，事务失败整批回滚并清掉本次新建的文件。
///
/// 刻意不复用旧页面里那套逻辑，因为它的三个根因都在这里：
/// - 查重只看 `appProvider.notes`（首页已加载的一屏 + 可见笔记），首屏之外、
///   归档的笔记根本不在比较范围内；
/// - 旧版把图片以 `![图片](images/flomo_…)` 追加到正文末尾，重导时正文已经
///   变了，按正文哈希永远比不上；
/// - 逐条 `saveNote` 失败只 `debugPrint`，界面照样报成功。
class FlomoImportService {
  FlomoImportService({
    DatabaseService? database,
    FlomoHtmlParseCallback? parseHtml,
    Future<Directory> Function()? imagesDirectoryProvider,
    FlomoAttachmentCopy? copyAttachment,
    DateTime Function()? now,
  })  : _database = database ?? DatabaseService(),
        _parseHtml = parseHtml ?? _defaultParse,
        _imagesDirectory = imagesDirectoryProvider ?? _defaultImagesDirectory,
        _copyAttachment = copyAttachment ?? _defaultCopyAttachment,
        _now = now ?? DateTime.now;

  final DatabaseService _database;

  final FlomoHtmlParseCallback _parseHtml;

  final Future<Directory> Function() _imagesDirectory;
  final FlomoAttachmentCopy _copyAttachment;
  final DateTime Function() _now;

  /// 稳定 ID 前缀。旧路由 `note/:id` 只要求不含 `/`，这里用固定前缀便于
  /// 人工辨识「这条是 flomo 导入进来的」。
  static const String stableIdPrefix = 'flomo_';

  /// 稳定 ID 取 sha256 的前 32 个十六进制字符（128 位），碰撞概率可忽略。
  static const int _stableIdLength = 32;

  static FlomoParseResult _defaultParse(
    String html,
    FlomoImportOptions options,
  ) =>
      FlomoHtmlParser.parse(html, options: options);

  static Future<Directory> _defaultImagesDirectory() async {
    final docs = await getAppDataDirectory();
    return Directory('${docs.path}/images');
  }

  static Future<void> _defaultCopyAttachment(File source, File target) async {
    await source.copy(target.path);
  }

  /// 由源指纹推出稳定本地 ID。
  ///
  /// 同一个源记录（正文、原始时间、附件引用都一样）无论导入多少次、换什么
  /// 选项，算出来的 ID 都相同——这是「重导不产生副本」的基础。二次哈希是为了
  /// 把 64 位的 sourceKey 压到一个更像本地 ID 的长度。
  static String stableNoteId(String sourceKey) {
    final digest = sha256.convert(utf8.encode(sourceKey)).toString();
    return '$stableIdPrefix${digest.substring(0, _stableIdLength)}';
  }

  /// 导入时自动追加的附件引用：`![图片](images/flomo_…)`。
  ///
  /// 只在**比较**时剥掉，不参与写入。旧版把图片追加在正文末尾，重导时正文
  /// 与「原始导出正文」不再相等，不剥就永远判不成重复。
  ///
  /// 判定必须靠 `flomo_` 这个托管命名（旧版 `flomo_<毫秒>_<计数><扩展名>`，
  /// 本服务 `flomo_<源指纹前 12 位>_<序号><扩展名>`），不能写成 `images/`。
  /// `images/` 里还可能是用户自己插入的图（`images/manual.jpg`），那些引用是
  /// 正文的一部分，剥掉会把两条本来不同的笔记判成重复。
  static final RegExp _legacyImageMarkdown = RegExp(
    r'!\[[^\]]*\]\(images/flomo_[^\s)]+_\d+(\.[0-9A-Za-z]+)?\)',
  );

  /// 正文在比较时的口径：剥掉旧版追加的图片引用，去掉首尾空白。
  ///
  /// 刻意只做这两步，不做换行/空白归一——那会把「同一段话换了行」这种真实
  /// 差异也吞掉，正文的有效差异必须保留。
  @visibleForTesting
  static String comparisonKey(String content) =>
      content.replaceAll(_legacyImageMarkdown, '').trim();

  /// 正文里的 Markdown 图片引用（alt 与目标都可能带括号外的任意字符）。
  static final RegExp _markdownImage = RegExp(r'!\[([^\]]*)\]\(([^)]*)\)');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  /// 解析入口，并完成全库查重。
  ///
  /// 抛出的异常（文件读不出来、解析器未接线）由页面捕获并显示失败。解析结果
  /// 为空时**不抛**：那可能是 HTML 结构变了，由 [FlomoImportPlan.warnings]
  /// 表达，页面必须把警告显示出来，不能表现成「全部成功」。
  Future<FlomoImportPlan> prepare({
    required File htmlFile,
    FlomoImportOptions options = const FlomoImportOptions(),
  }) async {
    final html = await htmlFile.readAsString();
    final parsed = await _parseHtml(html, options);

    final duplicates = await _detectDuplicates(parsed.drafts);

    return FlomoImportPlan(
      planId: _planIdFor(htmlFile.path, options, parsed),
      drafts: parsed.drafts,
      duplicates: duplicates,
      warnings: parsed.warnings,
      options: options,
      htmlPath: htmlFile.path,
    );
  }

  /// 计划 ID：源文件、选项、解析结果三者任一变化都要换新 ID。
  ///
  /// 页面用它判断「这份预览还能不能提交」——改了选项或换了文件之后，旧预览
  /// 必须失效，否则会按旧结果落库。
  String _planIdFor(
    String htmlPath,
    FlomoImportOptions options,
    FlomoParseResult parsed,
  ) {
    final payload = <String>[
      htmlPath,
      options.toString(),
      ...parsed.drafts.map((draft) => draft.sourceKey),
    ].join('\u0001');
    return sha256.convert(utf8.encode(payload)).toString().substring(0, 16);
  }

  /// 全库查重。
  ///
  /// 查的是 `active_notes` 视图（`DatabaseService.getNotes()`），口径是
  /// **除回收站之外的全部笔记**：首屏之外、归档的笔记都在比较范围里，这正是
  /// 旧实现最大的漏点。回收站里的笔记不算重复——它们是用户删掉的，重导时
  /// 应该被稳定 ID 拦住（见 [commit]），而不是在预览里显示成「重复」。
  Future<List<FlomoDuplicateCandidate>> _detectDuplicates(
    List<FlomoImportDraft> drafts,
  ) async {
    if (drafts.isEmpty) {
      return const <FlomoDuplicateCandidate>[];
    }

    final db = await _database.database;
    final rows = await db.rawQuery(
      'SELECT id, content, createdAt FROM active_notes',
    );
    if (rows.isEmpty) {
      return const <FlomoDuplicateCandidate>[];
    }

    // 同一条正文可能在库里有多份（旧版重导过），取最新的一条当代表即可：
    // 用户要决定的是「这条还要不要再导一份」，不需要逐份列出。
    final byKey = <String, ({String id, DateTime createdAt})>{};
    for (final row in rows) {
      final id = row['id'] as String?;
      final content = row['content'] as String?;
      final rawCreatedAt = row['createdAt'] as String?;
      if (id == null || content == null) {
        continue;
      }
      final key = comparisonKey(content);
      if (key.isEmpty) {
        continue;
      }
      final createdAt = rawCreatedAt == null
          ? DateTime.fromMillisecondsSinceEpoch(0)
          : (DateTime.tryParse(rawCreatedAt) ??
              DateTime.fromMillisecondsSinceEpoch(0));
      final current = byKey[key];
      if (current == null || createdAt.isAfter(current.createdAt)) {
        byKey[key] = (id: id, createdAt: createdAt);
      }
    }

    final candidates = <FlomoDuplicateCandidate>[];
    for (final draft in drafts) {
      final key = comparisonKey(draft.content);
      if (key.isEmpty) {
        continue;
      }
      final match = byKey[key];
      if (match == null) {
        continue;
      }
      final draftTime = draft.createdAt;
      final sameTime = draftTime != null &&
          match.createdAt.difference(draftTime).abs().inSeconds < 60;
      candidates.add(
        FlomoDuplicateCandidate(
          sourceKey: draft.sourceKey,
          existingNoteId: match.id,
          kind: sameTime
              ? FlomoDuplicateKind.exact
              : FlomoDuplicateKind.contentOnly,
        ),
      );
    }
    return candidates;
  }

  /// 按用户决定提交。
  ///
  /// [skippedSourceKeys] 是用户勾选跳过的记录（按 sourceKey，不按正文——
  /// 两条不同记录可能正文相同）。[importAll] 为真时明确允许副本，每条都用新
  /// ID；否则用稳定 ID，已存在的同 ID 记录原样保留（本地编辑、软删都不动）。
  ///
  /// 抛出的异常只在「连计划都用不了」时出现；导入过程中的失败一律折进
  /// [FlomoImportSummary]，页面按 outcome 显示完成 / 部分完成 / 失败。
  Future<FlomoImportSummary> commit({
    required FlomoImportPlan plan,
    required Set<String> skippedSourceKeys,
    bool importAll = false,
  }) async {
    final selected = plan.drafts
        .where((draft) => !skippedSourceKeys.contains(draft.sourceKey))
        .toList();
    final skipped = plan.drafts.length - selected.length;

    if (selected.isEmpty) {
      // 全被跳过：不写库、不进事务、不动语料修订号。空写入会让随机漫步之类的
      // 派生索引白重建一遍。
      return FlomoImportSummary(
        outcome: FlomoImportOutcome.completed,
        skippedDuplicates: skipped,
      );
    }

    final warnings = <FlomoImportIssue>[];
    final prepared = <_PreparedNote>[];
    final createdFiles = <File>[];
    var missingImages = 0;
    var failedNotes = 0;

    final htmlDir = plan.htmlPath == null ? null : path.dirname(plan.htmlPath!);
    final imagesDir =
        plan.options.importImages ? await _imagesDirectory() : null;
    if (imagesDir != null && !await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }

    for (final draft in selected) {
      final localId =
          importAll ? const Uuid().v4() : stableNoteId(draft.sourceKey);

      // 附件先落地：复制失败只影响这一条，不能连累整批。
      var content = draft.content;
      var noteFailed = false;
      final localNames = <String, String>{};
      // 这一条自己的附件计数。整条失败时它复制成功的图会被清理掉，不能算进
      // 「本次成功保存」——否则重试时用户会看到一批评分对不上的数字。
      var noteSavedImages = 0;

      if (plan.options.importImages && draft.imagePaths.isNotEmpty) {
        if (imagesDir == null || htmlDir == null) {
          // 没有可读的来源目录（比如只拿到了缓存副本），附件无从解析。
          noteFailed = true;
          warnings.add(
            FlomoImportIssue('缺少可读取的来源目录，附件无法导入', sourceKey: draft.sourceKey),
          );
          missingImages += draft.imagePaths.length;
        } else {
          for (var index = 0; index < draft.imagePaths.length; index++) {
            final relative = draft.imagePaths[index];
            final candidates = _attachmentCandidates(htmlDir, relative);
            if (candidates.isEmpty) {
              // 远端地址（http/https）不在导出包里，没法离线导入。
              noteFailed = true;
              missingImages++;
              warnings.add(
                FlomoImportIssue(
                  '附件不在本地导出包内：$relative',
                  sourceKey: draft.sourceKey,
                ),
              );
              continue;
            }
            File? sourceFile;
            for (final candidate in candidates) {
              final file = File(candidate);
              if (await file.exists()) {
                sourceFile = file;
                break;
              }
            }
            if (sourceFile == null) {
              noteFailed = true;
              missingImages++;
              warnings.add(
                FlomoImportIssue('附件不存在：$relative', sourceKey: draft.sourceKey),
              );
              continue;
            }
            final fileName = _attachmentFileName(
              draft.sourceKey,
              index,
              relative,
            );
            final target = File(path.join(imagesDir.path, fileName));
            localNames[relative] = fileName;
            // 正文里的写法可能与 imagePaths 不同（URL 转义 vs 原文），把解码后
            // 的形态也登记一份，替换时两条路都能命中。
            final decoded = _safeDecode(relative);
            if (decoded != null) {
              localNames.putIfAbsent(decoded, () => fileName);
            }
            try {
              if (await target.exists()) {
                // 早先批次已经复制过：只复用，不重写，也不算本次新建。
                // 这份文件属于先前那条笔记，删了会把它的图弄丢。
                noteSavedImages++;
              } else {
                // imagesDir 已在循环前确保存在，target 直接落在其下无需重复 mkdir。
                // 先登记再写。复制写到一半抛错会留下半截文件，登记晚了它就被
                // 漏在清单外：既清不掉，下次又会被上面的 `exists()` 当成完整
                // 附件直接复用，正文里那张图就永久是坏的。
                createdFiles.add(target);
                await _copyAttachment(sourceFile, target);
                noteSavedImages++;
              }
            } on Object catch (e) {
              // 半截文件当场删掉，让重试真的重写一次。
              await _deleteQuietly(target);
              createdFiles.remove(target);
              noteFailed = true;
              missingImages++;
              warnings.add(
                FlomoImportIssue(
                  '附件复制失败：$relative（$e）',
                  sourceKey: draft.sourceKey,
                ),
              );
            }
          }
        }
      }

      if (!noteFailed) {
        content = _rewriteImageRefs(content, localNames, draft.imagePaths);
      }

      if (noteFailed) {
        failedNotes++;
        continue;
      }

      prepared.add(
        _PreparedNote(
          localId: localId,
          content: content,
          tags: draft.tags,
          createdAt: draft.createdAt ?? _now(),
          sourceKey: draft.sourceKey,
          savedImageCount: noteSavedImages,
        ),
      );
    }

    if (prepared.isEmpty) {
      await _discardFiles(createdFiles, const <String>{});
      return FlomoImportSummary(
        outcome: FlomoImportOutcome.failed,
        skippedDuplicates: skipped,
        failedNotes: failedNotes,
        missingImages: missingImages,
        warnings: warnings,
      );
    }

    var skippedExisting = 0;
    final insertedIds = <String>{};
    try {
      final inserted = await _database.runNoteWriteTransaction(
        (txn) async {
          final ids = <String>{};
          // 事务内复核：prepare 到 commit 之间库可能变了（同一导入被点了两次、
          // 别的窗口刚写完）。批量查一次，软删也算存在。
          final existing = await _existingIdsIn(
            txn,
            prepared.map((p) => p.localId),
          );
          final seen = <String>{};
          final batch = txn.batch();
          for (final note in prepared) {
            if (existing.contains(note.localId) || !seen.add(note.localId)) {
              // 已存在（本地编辑/软删都保留原样）或同批重复：跳过，不算失败。
              skippedExisting++;
              continue;
            }
            batch.insert('notes', note.toNote().toMap());
            ids.add(note.localId);
          }
          if (ids.isNotEmpty) {
            await batch.commit(noResult: true);
          }
          return ids;
        },
        // 一行都没插入时语料其实没变，别推进修订号。
        shouldBumpRevision: (ids) => ids.isNotEmpty,
      );
      insertedIds.addAll(inserted);
    } on Object catch (e) {
      // 事务已回滚。本次新建的附件没人引用，必须清掉，否则下次重导会「复用」
      // 一份内容对不上的图。
      await _discardFiles(createdFiles, const <String>{});
      return FlomoImportSummary(
        outcome: FlomoImportOutcome.failed,
        skippedDuplicates: skipped + skippedExisting,
        // 整批回滚：事务前就失败的那几条，加上事务里一条都没写进去的。
        failedNotes: failedNotes + prepared.length,
        missingImages: missingImages,
        warnings: <FlomoImportIssue>[
          ...warnings,
          FlomoImportIssue('写入数据库失败，已回滚：$e'),
        ],
      );
    }

    // 写库成功。清掉「本次新建、但没有任何笔记引用」的附件——典型来源是
    // 复制成功后这条笔记被事务判成已存在而跳过。
    final referenced = <String>{
      for (final note in prepared)
        if (insertedIds.contains(note.localId))
          ..._referencedImagePaths(note.content),
    };
    await _discardFiles(createdFiles, referenced);

    final imported = insertedIds.length;
    final skippedDuplicates = skipped + skippedExisting;
    // 只结算真正落库的那几条。事务内被跳过（已存在 / 批内重复）的笔记没有
    // 引用本次的附件，把它们的图算进来，「已保存图片」就会比磁盘上实际多。
    final savedImageCounts = <String, int>{};
    for (final note in prepared) {
      if (insertedIds.contains(note.localId)) {
        // 同批相同 ID 只有第一条实际插入，附件也只结算那一条。
        savedImageCounts.putIfAbsent(note.localId, () => note.savedImageCount);
      }
    }
    final savedImages =
        savedImageCounts.values.fold<int>(0, (sum, count) => sum + count);
    // 跳过不算失败：库里已经有这条，本来就不该再写一份。结论只看真正失败的
    // 条数——「一条跳过 + 一条失败」必须报失败，不能因为 imported 为 0 就说完成。
    final FlomoImportOutcome outcome;
    if (failedNotes == 0) {
      outcome = FlomoImportOutcome.completed;
    } else {
      // 有条目真失败：一条都没写进去就是整批失败，写进去一部分是部分完成。
      outcome = imported == 0
          ? FlomoImportOutcome.failed
          : FlomoImportOutcome.partial;
    }

    return FlomoImportSummary(
      outcome: outcome,
      importedNotes: imported,
      skippedDuplicates: skippedDuplicates,
      failedNotes: failedNotes,
      savedImages: savedImages,
      missingImages: missingImages,
      warnings: warnings,
    );
  }

  /// 把导出包里的附件引用解析成本机候选路径；远端地址返回空列表。
  ///
  /// `path.fromUri` 只接受 `file:` 或相对 URI，遇到 `https://…` 会抛
  /// [ArgumentError]；而带裸 `%` 或未转义中文的路径连 `Uri` 都不合法。两种
  /// 情况都不该让整批导入失败，所以这里兜住：远端当作无法离线导入，非法
  /// 写法退回按普通相对路径处理。
  ///
  /// 返回**候选**而不是单个路径：`a #1.jpg` 这种名字，`path.fromUri` 会把
  /// `#` 之后当成锚点截掉，转出来的路径不存在，但原样拼的路径是真实存在的
  /// 文件。调用方按顺序取第一个存在的，用户导出包里有什么就导入什么。
  static List<String> _attachmentCandidates(String htmlDir, String relative) {
    final trimmed = relative.trim();
    if (trimmed.isEmpty) {
      return const <String>[];
    }
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('data:')) {
      return const <String>[];
    }
    final converted = path.join(htmlDir, _safeUriToPath(trimmed));
    final raw = path.join(htmlDir, trimmed);
    return converted == raw ? <String>[converted] : <String>[converted, raw];
  }

  /// 把 URI 形态的路径转成本机路径；写法本身不合法时原样返回，不抛。
  ///
  /// `path.fromUri` 只接受 `file:` 或相对 URI：`C:/x.jpg` 这种带冒号的写法会
  /// 抛 [ArgumentError]，`a #1.jpg` 会被当成带锚点的 URI 而在 `#` 处截断。
  /// 解析附件路径和生成目标文件名都必须走这里，否则同一条记录在「找源文件」
  /// 这一步兜住了，到「起名字」那一步又会炸。
  static String _safeUriToPath(String value) {
    final trimmed = value.trim();
    try {
      return path.fromUri(trimmed);
    } on Object {
      return trimmed;
    }
  }

  /// 解码 URI 转义；写法本身不合法时返回 null，不抛。
  static String? _safeDecode(String value) {
    try {
      return Uri.decodeComponent(value);
    } on Object {
      return null;
    }
  }

  /// 附件本地文件名：`flomo_<源指纹前 12 位>_<序号><扩展名>`。
  ///
  /// 确定性命名有两个好处：重试落到同一个文件上，不会越导越多；文件名里带着
  /// 源指纹，不同记录的附件不会互相覆盖。
  String _attachmentFileName(String sourceKey, int index, String relative) {
    // 扩展名也从安全转换里取：`path.fromUri('C:/x.jpg')` 会抛，而
    // `path.fromUri('a #1.jpg')` 会在 `#` 处截断成没有扩展名的 `a `。
    var extension = path.extension(_safeUriToPath(relative));
    if (extension.isEmpty) {
      extension = path.extension(relative);
    }
    return 'flomo_${sourceKey.substring(0, 12)}_$index$extension';
  }

  /// 把替换成结果的图片引用写成 `images/<本地文件名>`。
  ///
  /// 现在的解析器遵守「正文不含图片 Markdown」的契约：图片只走 [imagePaths]，
  /// 复制成功后按顺序追加到正文末尾。正文里的旧式 `![图片](来源路径)` 只在两种
  /// 情况下出现——用户手写的引用，或者旧版本导入留下的历史数据——仍然按复制
  /// 结果替换掉，不让它指向导出包里已经不存在的路径。
  String _rewriteImageRefs(
    String content,
    Map<String, String> localNames,
    List<String> imagePaths,
  ) {
    if (localNames.isEmpty) {
      return content;
    }
    final used = <String>{};
    final rewritten = content.replaceAllMapped(_markdownImage, (match) {
      final alt = match.group(1) ?? '图片';
      final rawTarget = (match.group(2) ?? '').trim();
      // Markdown 允许 `(路径 "标题")`，只取路径部分。
      final target = rawTarget.split(_whitespaceRegex).first;
      final decoded = _safeDecode(target);
      final localName = localNames[target] ??
          localNames[Uri.encodeComponent(target)] ??
          (decoded == null ? null : localNames[decoded]);
      if (localName == null) {
        return match.group(0)!;
      }
      used.add(localName);
      return '![$alt](images/$localName)';
    });

    final missing = <String>[];
    for (final entry in localNames.entries) {
      if (used.contains(entry.value)) {
        continue;
      }
      if (!imagePaths.contains(entry.key)) {
        continue;
      }
      missing.add('![图片](images/${entry.value})');
    }
    if (missing.isEmpty) {
      return rewritten;
    }
    final head = rewritten.trimRight();
    return head.isEmpty ? missing.join('\n') : '$head\n\n${missing.join('\n')}';
  }

  /// 正文里引用到的附件文件名（只认本服务的 `images/flomo_…` 写法）。
  Set<String> _referencedImagePaths(String content) {
    final result = <String>{};
    for (final match in _markdownImage.allMatches(content)) {
      final target = (match.group(2) ?? '').trim();
      if (target.startsWith('images/')) {
        result.add(target.substring('images/'.length));
      }
    }
    return result;
  }

  /// 事务内批量查「这些 id 里哪些已经存在」。
  ///
  /// 刻意查 `notes` 表而不是 `active_notes`：软删行也算存在，用户删掉的记录
  /// 不能被重导复活。SQLite 变量上限 999，分批查。
  Future<Set<String>> _existingIdsIn(
    DatabaseExecutor txn,
    Iterable<String> ids,
  ) async {
    final all = ids.toSet().toList();
    final found = <String>{};
    const batchSize = 900;
    for (var start = 0; start < all.length; start += batchSize) {
      final slice = all.sublist(
        start,
        (start + batchSize).clamp(0, all.length),
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await txn.rawQuery(
        'SELECT id FROM notes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        final id = row['id'];
        if (id is String) {
          found.add(id);
        }
      }
    }
    return found;
  }

  /// 删掉本次新建、且没有被任何已提交笔记引用的附件。
  ///
  /// 只碰 [createdFiles]：早先批次留下的同名文件算复用，删了会把先前笔记
  /// 正在用的图弄丢。
  Future<void> _discardFiles(
    List<File> createdFiles,
    Set<String> referenced,
  ) async {
    for (final file in createdFiles) {
      if (referenced.contains(path.basename(file.path))) {
        continue;
      }
      await _deleteQuietly(file);
    }
  }

  /// 删掉一个可能只写了一半、甚至还不存在的文件；删不掉也不抛。
  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object catch (e) {
      debugPrint('清理附件失败: ${file.path} $e');
    }
  }
}

/// 一条已经准备好落库的笔记。
class _PreparedNote {
  const _PreparedNote({
    required this.localId,
    required this.content,
    required this.tags,
    required this.createdAt,
    required this.sourceKey,
    required this.savedImageCount,
  });

  final String localId;
  final String content;
  final List<String> tags;
  final DateTime createdAt;
  final String sourceKey;

  /// 这一条自己复制/复用成功的附件数。只有真正落库时才计入 summary。
  final int savedImageCount;

  Note toNote() => Note(
        id: localId,
        content: content,
        createdAt: createdAt,
        // 沿用旧导入的口径：更新时间取创建时间，保持时间线一致。
        updatedAt: createdAt,
        tags: tags,
      );
}
