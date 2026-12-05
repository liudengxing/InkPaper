/// Obsidian 导入的服务层契约（OBS-01 / OBS-02 / OBS-03 三方共用）。
///
/// 这个文件只放**纯数据请求/结果**与**抽象接口**，不放任何实现、不碰数据库、
/// 文件系统与 Flutter。三个窗口按下面的边界各自实现，互不 import 对方的实现类：
///
/// | 窗口 | 负责 | 依赖本文件里的 |
/// | --- | --- | --- |
/// | A | Markdown 解析（语法区间、路径规范化、目标解析） | [ObsidianMarkdownParser]、[ObsidianParseRequest]、[ObsidianParseResult] |
/// | B | 来源注册、全库查重、附件与事务写库 | [ObsidianSourceRegistry]、[ObsidianImportService]、[ObsidianPrepareRequest]、[ObsidianCommitRequest]、[ObsidianLocalIdResolver] |
/// | C | 目录授权、快照复制、页面与结果展示 | [ObsidianVaultSnapshotProvider]、[ObsidianImportService]、[ObsidianImportPlan.rebound] |
///
/// 允许 B/C 先写假实现：只要实现这里的接口，就能独立编译与测试，不需要 A 的
/// 解析器或 B 的数据库到位。
///
/// ## 失败与重试
///
/// 失败身份只从 [ObsidianImportSummary.failedSourceKeys] 取，**禁止**从
/// [ObsidianImportSummary.diagnostics] 的文案或计数反推。重试流程：
/// 1. 刷新授权快照（`ObsidianVaultSnapshotProvider.capture`）—— 这一步会把上次
///    之后新增的文件（比如用户补上的图片）带进新快照；
/// 2. 用 [rebindPlan] 换根并核对指纹，得到 [ObsidianRebindResult]；这一步**只做
///    指纹核对，不做目标解析**，它返回的 plan 里链接解析结果还是旧的；
/// 3. 用 [retrySourceKeysAfterRebind] 算出真正要重试的 key 集合（上次失败 ∩
///    指纹没变），对这些 key 调 [ObsidianImportService.prepare] 并传入
///    [ObsidianPrepareRequest.onlySourceKeys] —— **必须重新解析**，因为新快照里
///    的图片、以及新文件造成的歧义都只有重新解析才会体现；
/// 4. [ObsidianImportService.commit] 第 3 步产出的计划。
///
/// 只做第 2 步、直接 commit [ObsidianRebindResult.plan] 是**错的**：`![[缺失图.png]]`
/// 在上次解析时是 missing，新快照里图补上了也不会自动变 resolved，重试等于白跑；
/// 反过来，新加入的文件也可能让上次唯一命中的目标变成歧义，同样必须重新解析。
///
/// 指纹变了的记录不会进入重试计划，而是回到 [ObsidianRebindResult.requiresPreview]，
/// 由页面提示用户重新预览 —— 首版不自动覆盖源端已变化的内容。
library;

import 'dart:async';

import 'package:inkpaper/models/obsidian_import_models.dart';

/// Markdown 解析入口。
///
/// A 的实现是无状态的：同一份输入（原文 + 身份 + 指纹 + 索引 + 选项）必须得到
/// 同一份输出，不允许依赖当前时间、随机数或文件系统。
// ignore: one_member_abstracts
abstract interface class ObsidianMarkdownParser {
  /// 解析一份 Markdown。返回的 [ObsidianParseResult.draft] 为 null 表示这条记录
  /// 不能导入，原因在 [ObsidianParseResult.diagnostics] 里。
  ObsidianParseResult parse(ObsidianParseRequest request);
}

/// 解析请求。
///
/// [index] 是**整份快照**的索引，不只是当前目录：Wikilink 的目标可以跨目录，
/// 只拿当前文件夹会误判成缺失。
class ObsidianParseRequest {
  const ObsidianParseRequest({
    required this.markdown,
    required this.identity,
    required this.fileFingerprint,
    required this.index,
    this.options = const ObsidianImportOptions(),
    this.importTime,
  });

  /// 完整原文，含文件开头的 YAML frontmatter。
  final String markdown;

  /// 记录身份（来源 + 规范化相对路径）。
  final ObsidianNoteIdentity identity;

  /// 快照里该文件的字节级指纹，原样写进草稿。
  final String fileFingerprint;

  /// 整份快照的查找索引。
  final ObsidianVaultIndex index;

  final ObsidianImportOptions options;

  /// 本次导入时间，只用于诊断文案与「没有可靠时间」的说明。
  ///
  /// 它**不**写进 [ObsidianNoteDraft.createdAt]：草稿的时间只能来自 frontmatter
  /// 的可靠字段，没有就留空，由导入层统一填本次导入时间。
  final DateTime? importTime;

  ObsidianParseRequest copyWith({
    String? markdown,
    ObsidianNoteIdentity? identity,
    String? fileFingerprint,
    ObsidianVaultIndex? index,
    ObsidianImportOptions? options,
    DateTime? importTime,
  }) {
    return ObsidianParseRequest(
      markdown: markdown ?? this.markdown,
      identity: identity ?? this.identity,
      fileFingerprint: fileFingerprint ?? this.fileFingerprint,
      index: index ?? this.index,
      options: options ?? this.options,
      importTime: importTime ?? this.importTime,
    );
  }
}

/// 解析结果。
class ObsidianParseResult {
  ObsidianParseResult({
    this.draft,
    Iterable<ObsidianImportDiagnostic> diagnostics =
        const <ObsidianImportDiagnostic>[],
  }) : diagnostics = List<ObsidianImportDiagnostic>.unmodifiable(diagnostics);

  /// 可导入的草稿；为 null 表示这条记录不能导入。
  final ObsidianNoteDraft? draft;

  /// 诊断。草稿里也会带一份，这里是「连同失败原因一起返回」的便捷集合。
  final List<ObsidianImportDiagnostic> diagnostics;

  /// 是否可导入。
  bool get isImportable => draft != null;

  /// 是否失败（有 error 级诊断或没有草稿）。
  bool get isBlocked => draft == null;

  @override
  String toString() => 'ObsidianParseResult(${draft?.sourceKey ?? 'no draft'}, '
      'diagnostics: ${diagnostics.length})';
}

/// 解析回调，供服务层注入（测试里用假实现，集成时换成真实解析器）。
typedef ObsidianMarkdownParseCallback = FutureOr<ObsidianParseResult> Function(
  ObsidianParseRequest request,
);

/// 本地 ID 生成器。
///
/// 由 B 实现并保证：同一 [ObsidianNoteIdentity] 永远得到同一个 ID，且 ID 只用
/// 路由安全字符（它会原样拼进 `/note/$id`，`%XX` 会被路由解码导致查不到库）。
/// A 不实现、不约束具体算法，避免把持久化决策写进解析器。
typedef ObsidianLocalIdResolver = String Function(
  ObsidianNoteIdentity identity,
);

/// 来源注册表。
///
/// 负责「来源身份」的持久化：用户确认的 sourceId、显示名、以及已导入记录与本地
/// 笔记 ID 的映射（[ObsidianImportBinding]）。显示名可改，sourceId 不可改。
abstract interface class ObsidianSourceRegistry {
  /// 登记或更新一个来源；已存在时只更新显示名。
  Future<ObsidianImportSource> register({
    required String sourceId,
    String displayName = '',
  });

  /// 按 sourceId 查找。
  Future<ObsidianImportSource?> find(String sourceId);

  /// 列出全部来源。
  Future<List<ObsidianImportSource>> list();

  /// 移除来源注册（不动已导入的笔记）。
  Future<void> remove(String sourceId);

  /// 按记录身份键取已导入映射。
  Future<ObsidianImportBinding?> bindingFor(String sourceKey);

  /// 取某个来源下的全部映射，用于 prepare 的查重。
  Future<List<ObsidianImportBinding>> bindingsForSource(String sourceId);

  /// 保存一条映射。**必须在笔记事务成功之后调用**，否则失败会留下「已导入」
  /// 的假记录，重导被误判成重复。
  Future<void> saveBinding(ObsidianImportBinding binding);
}

/// 快照提供者（C 实现）。
///
/// 负责目录授权、扫描与复制，产出一份 [ObsidianVaultSnapshot]：只含 `.md` 与
/// 首版支持的图片，跳过 `.obsidian`、`.trash`、`.git` 等配置/回收站目录。
// ignore: one_member_abstracts
abstract interface class ObsidianVaultSnapshotProvider {
  /// 采集快照。失败时抛异常，由页面显示；不允许静默截断清单。
  Future<ObsidianVaultSnapshot> capture({
    required ObsidianImportSource source,
    ObsidianImportOptions options = const ObsidianImportOptions(),
  });
}

/// prepare 请求。
class ObsidianPrepareRequest {
  const ObsidianPrepareRequest({
    required this.source,
    required this.snapshot,
    this.options = const ObsidianImportOptions(),
    this.onlySourceKeys,
    this.planId,
  });

  final ObsidianImportSource source;

  final ObsidianVaultSnapshot snapshot;

  final ObsidianImportOptions options;

  /// 只处理这批记录身份键。
  ///
  /// 范围语义（契约，不得自行放宽）：
  /// - `null` 表示**整份快照**，即不限制范围；
  /// - **空集合表示零范围**，即一条都不处理，返回的计划没有草稿。
  ///
  /// 两者不能混为一谈：补图重试时若上次没有失败记录，
  /// [retrySourceKeysAfterRebind] 返回空集合，此时必须什么都不做；
  /// 把它当成「没限制」会把已经提交成功的记录再提交一遍。
  ///
  /// 用于「补图后只重试失败集合」，范围按 key 而不是按条数。
  final Set<String>? onlySourceKeys;

  /// 计划 ID；为空时由实现生成。
  final String? planId;

  @override
  String toString() => 'ObsidianPrepareRequest(${source.sourceId}, '
      'files: ${snapshot.files.length}, only: ${onlySourceKeys?.length})';
}

/// commit 请求。
class ObsidianCommitRequest {
  const ObsidianCommitRequest({
    required this.plan,
    this.skippedSourceKeys = const <String>{},
    this.importAll = false,
  });

  /// 要提交的计划。必须来自针对**当前快照**的 [ObsidianImportService.prepare]：
  /// 重试场景下即使指纹没变也要重新 prepare（见 [retrySourceKeysAfterRebind]），
  /// 不能直接把 [rebindPlan] 的结果拿来提交 —— 那份计划的链接解析结果属于旧快照。
  /// commit 本身不再解析源 Markdown。
  final ObsidianImportPlan plan;

  /// 用户在预览里选择跳过的记录。
  final Set<String> skippedSourceKeys;

  /// 是否导入全部（首版默认跳过重复，这个开关不覆盖已有笔记）。
  final bool importAll;

  @override
  String toString() => 'ObsidianCommitRequest(${plan.planId}, '
      'skipped: ${skippedSourceKeys.length})';
}

/// 导入服务（B 实现）。
///
/// prepare 只解析与查重、不写库；commit 才复制附件并写库。两者都必须是
/// 「要么明确成功、要么明确失败」的语义，不允许吞异常后报成功。
abstract interface class ObsidianImportService {
  /// 解析快照并查重，产出确定的计划。
  Future<ObsidianImportPlan> prepare(ObsidianPrepareRequest request);

  /// 按计划提交。返回的 summary 必须如实反映实际写入结果。
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request);
}

/// 换根结果。
class ObsidianRebindResult {
  ObsidianRebindResult({
    required this.plan,
    Iterable<String> requiresPreview = const <String>[],
  }) : requiresPreview = List<String>.unmodifiable(requiresPreview);

  /// 换根后的计划；身份、相对路径、指纹、诊断与重复判定全部保持原样。
  final ObsidianImportPlan plan;

  /// 指纹变了或文件消失的记录身份键：不能重试，必须重新预览。
  final List<String> requiresPreview;

  @override
  String toString() =>
      'ObsidianRebindResult(${plan.planId}, needsPreview: ${requiresPreview.length})';
}

/// 刷新快照后重新绑定计划。
///
/// 语义（契约，不得自行放宽）：
/// - [snapshot] 的 sourceId 必须与 [plan] 一致，否则抛 [ArgumentError]：换来源
///   等于换身份，不能靠换根掩盖；
/// - 计划里的每条记录都必须在快照里找到**同一相对路径**的文件，且字节指纹相同；
/// - 指纹不同或文件消失的记录从计划中摘出，放进 [ObsidianRebindResult.requiresPreview]，
///   不进入本次提交范围，也不进入失败重试范围；
/// - 计划里的身份键、相对路径与 sourceId 一律不变，因此稳定 ID 与重试范围不变。
///
/// 这个函数是纯逻辑（不读盘）：指纹由 [ObsidianVaultSnapshot] 提供，测试可以直
/// 接构造快照。
///
/// **它只做指纹核对，不做目标解析**：返回的 plan 里 [ObsidianNoteDraft.links] 还是
/// 旧快照的解析结果。补图之后必须用新快照对失败集合重新
/// [ObsidianImportService.prepare]，见 [retrySourceKeysAfterRebind] 与文件头的
/// 「失败与重试」。
ObsidianRebindResult rebindPlan({
  required ObsidianImportPlan plan,
  required ObsidianVaultSnapshot snapshot,
}) {
  if (snapshot.sourceId != plan.source.sourceId) {
    throw ArgumentError.value(
      snapshot.sourceId,
      'snapshot',
      '快照来源与计划来源不一致：换来源必须重新 prepare',
    );
  }

  final requiresPreview = <String>[];
  final kept = <ObsidianNoteDraft>[];
  for (final draft in plan.drafts) {
    final file = snapshot.fileFor(draft.relativePath);
    if (file == null || file.fingerprint != draft.fileFingerprint) {
      requiresPreview.add(draft.sourceKey);
      continue;
    }
    kept.add(draft);
  }

  final keptKeys = {for (final draft in kept) draft.sourceKey};
  final duplicates = plan.duplicates
      .where((duplicate) => keptKeys.contains(duplicate.sourceKey))
      .toList(growable: false);

  final rebound = ObsidianImportPlan(
    planId: plan.planId,
    source: plan.source,
    snapshotRoot: snapshot.rootPath,
    drafts: kept,
    duplicates: duplicates,
    diagnostics: plan.diagnostics,
    options: plan.options,
  );

  return ObsidianRebindResult(
    plan: rebound,
    requiresPreview: requiresPreview,
  );
}

/// 换根之后，真正该拿去重新 prepare 的失败集合。
///
/// 语义（契约，不得自行放宽）：
/// - 输入 [failedSourceKeys] 是上一次 [ObsidianImportSummary.failedSourceKeys]；
/// - 结果 = 上次失败 ∩ 指纹未变（即不在 [ObsidianRebindResult.requiresPreview] 里）
///   ∩ 仍在 [ObsidianRebindResult.plan] 里；
/// - 指纹变了的记录**不重试**，交回页面让用户重新预览；
/// - 已经成功的记录不在 [failedSourceKeys] 里，天然不会被重新提交，因此重试不会
///   重复导入；
/// - 上次没有失败记录时返回**空集合**，按 [ObsidianPrepareRequest.onlySourceKeys]
///   的语义就是零范围：不要再调 `prepare`/`commit`，也不要把它当「没限制」；
/// - 身份键与相对路径一律取自计划，重试范围不会因为快照里文件顺序变化而漂移。
///
/// 用法：
/// ```dart
/// final rebind = rebindPlan(plan: previous, snapshot: fresh);
/// final retry = retrySourceKeysAfterRebind(
///   plan: previous,
///   rebind: rebind,
///   failedSourceKeys: summary.failedSourceKeys,
/// );
/// final retried = await service.prepare(
///   ObsidianPrepareRequest(
///     source: fresh.source,
///     snapshot: fresh,
///     options: previous.options,
///     onlySourceKeys: retry,
///   ),
/// );
/// await service.commit(ObsidianCommitRequest(plan: retried));
/// ```
///
/// 注意这里**没有**直接复用 [ObsidianRebindResult.plan]：那份计划的链接解析结果
/// 属于旧快照，补进来的图片不会被认出来。
Set<String> retrySourceKeysAfterRebind({
  required ObsidianImportPlan plan,
  required ObsidianRebindResult rebind,
  required Iterable<String> failedSourceKeys,
}) {
  if (rebind.plan.planId != plan.planId) {
    throw ArgumentError.value(
      rebind.plan.planId,
      'rebind',
      '换根结果与计划不是同一次 prepare 的产物',
    );
  }
  final retryable = {for (final draft in rebind.plan.drafts) draft.sourceKey};
  retryable.removeAll(rebind.requiresPreview);
  return Set<String>.unmodifiable(
    failedSourceKeys.where(retryable.contains),
  );
}
