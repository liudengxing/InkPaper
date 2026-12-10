// OBS-03 · 「从 Obsidian 导入」页面
//
// 页面只做「选择 → 确认来源 → 预览 → 提交 → 结果/重试」，解析、查重、落库都由
// 注入的 `ObsidianImportService` 承担。三条硬约束写在代码里：
//
// 1. 失败身份不过滤：读取失败的空占位草稿、缺图草稿都留在 `plan.drafts` 里，页面
//    按计划与结构化诊断展示，不按 `content` 是否为空或 `hasImportableContent` 再
//    筛一遍——否则重试范围会静默缩小。
// 2. 重试只走公开流程：刷新快照 → `rebindPlan` 指纹核对 → 失败子集 → 以子集
//    `prepare` 后 commit。失败集合为空就是零范围，绝不扩成全库；源文变了要求
//    重新预览。
// 3. 生命周期与并发：迟到响应按 epoch 丢弃；导入中拦返回与重复提交；快照读者
//    归零才释放会话，页面销毁不删正在预览或提交用的暂存。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart'
    hide ObsidianVaultSnapshot;
import 'package:inkpaper/themes/app_theme.dart';
import 'package:provider/provider.dart';

/// 提交成功后的一次性回调；默认刷新已浏览窗口。
///
/// 调用方可覆盖默认的首页窗口刷新。
typedef ObsidianImportAfterCommit = Future<void> Function(
  ObsidianImportSummary summary,
);

/// 页面持有的目录会话视图（与 SAF 的 `ObsidianVaultSnapshot` 分开，避免和契约
/// 里同名的暂存快照混淆）。
class _VaultSession {
  const _VaultSession({
    required this.sessionId,
    required this.rootPath,
    required this.persisted,
    required this.scannedNotes,
    required this.scannedImages,
    required this.skippedFiles,
    required this.copiedBytes,
  });

  final String sessionId;
  final String rootPath;
  final bool persisted;
  final int scannedNotes;
  final int scannedImages;
  final int skippedFiles;
  final int copiedBytes;

  _VaultSession copyWithRoot(String root) => _VaultSession(
        sessionId: sessionId,
        rootPath: root,
        persisted: persisted,
        scannedNotes: scannedNotes,
        scannedImages: scannedImages,
        skippedFiles: skippedFiles,
        copiedBytes: copiedBytes,
      );
}

class ObsidianImportScreen extends StatefulWidget {
  const ObsidianImportScreen({
    super.key,
    this.importService,
    this.sourceRegistry,
    this.sessionService,
    this.snapshotReader,
    this.options = const ObsidianImportOptions(),
    this.onImported,
  });

  /// B 的服务；为空时页面明确显示「尚未接入」，不做假成功。
  final ObsidianImportService? importService;

  /// 来源注册表；为空时无法确认来源身份，同样显示未接入。
  final ObsidianSourceRegistry? sourceRegistry;

  /// 目录会话；默认走 Android SAF 通道。
  final ObsidianVaultSessionService? sessionService;

  /// 暂存根 → 契约快照；默认读真实目录。
  final ObsidianStagingSnapshotReader? snapshotReader;

  final ObsidianImportOptions options;

  /// 确有新增时回调一次（默认刷新已浏览窗口）。
  final ObsidianImportAfterCommit? onImported;

  @override
  State<ObsidianImportScreen> createState() => _ObsidianImportScreenState();
}

class _ObsidianImportScreenState extends State<ObsidianImportScreen> {
  late final ObsidianVaultSessionService _sessionService =
      widget.sessionService ?? ObsidianVaultDirectoryService();
  late final ObsidianStagingSnapshotReader _readSnapshot =
      widget.snapshotReader ?? _defaultReadSnapshot;

  final TextEditingController _displayNameController = TextEditingController();

  _VaultSession? _session;
  ObsidianImportSource? _source;
  List<ObsidianImportSource> _knownSources = const <ObsidianImportSource>[];
  String? _existingSourceId;
  ObsidianImportPlan? _plan;
  ObsidianImportSummary? _summary;

  bool _busy = false;
  bool _choosingSource = false;
  bool _useExistingSource = false;

  /// 来源列表读取失败：不能按「没有已有来源」展示，要提示可重试。
  bool _sourcesUnavailable = false;
  String? _error;
  String? _retryNotice;

  /// 提交成功但后处理（刷新已浏览窗口等）失败时的独立提示。
  ///
  /// 这条与 [_error] 分开：数据已经写好，不能因为刷新失败就报「导入失败」。
  String? _postProcessWarning;

  /// 需要重新预览才能重试的记录：sourceKey → 展示路径。
  ///
  /// 混合重试里稳定项提交成功后，[_plan] 会被失败子集替换；指纹变化的记录不在
  /// 子集里，必须单独留在这里，否则会从界面上彻底消失。重新预览成功后清空。
  final Map<String, String> _needsPreview = <String, String>{};

  /// 已经交给会话服务释放的 sessionId，保证至多释放一次。
  final Set<String> _releasedSessions = <String>{};

  /// 换源 / 换会话 / 销毁时推进；迟到结果按它丢弃。
  int _epoch = 0;

  /// 仍在读暂存快照的操作数（预览、提交、刷新快照）。
  int _readers = 0;

  /// 读者走完但当时还有操作在读，延后释放的会话。
  final Set<String> _pendingReleases = <String>{};

  bool get _servicesReady =>
      widget.importService != null && widget.sourceRegistry != null;

  bool get _canPick => !_busy && _servicesReady;

  bool get _canPreview =>
      !_busy && _session != null && _source != null && _servicesReady;

  /// 提交按钮按 `pendingNoteCount`（未扣阻断项）判断可点。
  ///
  /// **这是有意的**：全部记录都被缺图/读取失败挡住时，按钮仍要能点，让用户走
  /// 一遍提交拿到失败摘要，进而通过「重试失败项」补图重导。若按可导入条数算，
  /// 全阻断时按钮会变灰，用户连失败原因和重试入口都拿不到。因此「将导入 0」
  /// 与「按钮可点」并存是正确行为，不是口径不一致。
  bool get _canCommit => !_busy && _plan != null && _plan!.pendingNoteCount > 0;

  bool get _canRetry =>
      !_busy &&
      _summary != null &&
      _summary!.hasFailures &&
      _plan != null &&
      _session != null &&
      _source != null;

  AppLocalizationsSimple get _l10n =>
      AppLocalizationsSimple.of(context) ??
      AppLocalizationsSimple(const Locale('zh'));

  static Future<ObsidianVaultSnapshot> _defaultReadSnapshot({
    required String sourceId,
    required String rootPath,
  }) =>
      readObsidianStagingSnapshot(sourceId: sourceId, rootPath: rootPath);

  @override
  void dispose() {
    // 让仍在等待的目录/预览/提交结果失效；会话延后到读者归零再释放。
    _epoch += 1;
    final sessionId = _session?.sessionId;
    _session = null;
    if (sessionId != null) {
      unawaited(_releaseSession(sessionId));
    }
    _displayNameController.dispose();
    super.dispose();
  }

  // ── 会话 ──────────────────────────────────────────────────────────────

  Future<void> _pickVault() async {
    if (!_canPick) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _retryNotice = null;
      _postProcessWarning = null;
    });
    // 这是「发起这次选择」时的世代。换会话会推进世代，不能用它判断本次结果；
    // 接管成功后改用新世代，否则会把本轮自己的来源列表读取当成过期响应。
    final requestEpoch = _epoch;
    int? adoptedEpoch;
    try {
      final picked = await _sessionService.pickVault();
      if (picked == null) {
        return;
      }
      if (!mounted || requestEpoch != _epoch) {
        // 页面已销毁或已被别的操作取代：这个会话没有人接管，必须还回去。
        await _releaseOrphanSession(picked.sessionId);
        return;
      }
      // 选新目录等于换来源：旧会话先还回去，旧计划与结果全部作废。
      adoptedEpoch = await _replaceSession(
        _VaultSession(
          sessionId: picked.sessionId,
          rootPath: picked.localRootPath,
          persisted: picked.persisted,
          scannedNotes: picked.scannedNotes,
          scannedImages: picked.scannedImages,
          skippedFiles: picked.skippedFiles,
          copiedBytes: picked.copiedBytes,
        ),
      );
      if (adoptedEpoch == null) {
        // 会话刚被接管页面就销毁了：dispose 看不见它，这里负责归还。
        await _releaseOrphanSession(picked.sessionId);
        return;
      }
      final List<ObsidianImportSource> sources;
      try {
        sources = await widget.sourceRegistry!.list();
      } on Object catch (error) {
        if (mounted && adoptedEpoch == _epoch) {
          // 来源读取失败不是「没有已有来源」：保留会话，明确报错并允许重试，
          // 用户可以重试列表，也可以直接新建来源。
          setState(() {
            _knownSources = const [];
            _existingSourceId = null;
            _sourcesUnavailable = true;
            _choosingSource = true;
            _error = _l10n.obsidianSourceListFailed('$error');
          });
        }
        return;
      }
      if (!mounted || adoptedEpoch != _epoch) {
        // 重新选择了目录：旧目录的来源列表不能覆盖新目录。
        return;
      }
      final guess = _guessName();
      setState(() {
        _knownSources = sources;
        _sourcesUnavailable = false;
        _choosingSource = true;
        _existingSourceId = sources.isEmpty ? null : sources.first.sourceId;
        _useExistingSource = sources.isNotEmpty;
        if (guess.isNotEmpty) {
          _displayNameController.text = guess;
        }
      });
    } on ObsidianVaultException catch (error) {
      if (mounted && (adoptedEpoch ?? requestEpoch) == _epoch) {
        setState(() => _error = _vaultErrorText(error));
      }
    } on Object catch (error) {
      if (mounted && (adoptedEpoch ?? requestEpoch) == _epoch) {
        setState(() => _error = _l10n.obsidianPickFailed('$error'));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 只重试读取已有来源列表：不重新选目录，也不换会话。
  ///
  /// 读取失败时保留当前会话，明确提示失败并让用户能再试或直接新建来源，不能
  /// 把异常当成「没有已有来源」。
  Future<void> _loadSources() async {
    final registry = widget.sourceRegistry;
    if (_busy || registry == null || _session == null) {
      return;
    }
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _error = null;
      _sourcesUnavailable = false;
    });
    try {
      final sources = await registry.list();
      if (!mounted || epoch != _epoch) {
        return;
      }
      setState(() {
        _knownSources = sources;
        _sourcesUnavailable = false;
        _choosingSource = true;
        final current = _existingSourceId;
        _existingSourceId = sources.isEmpty
            ? null
            : sources.any((source) => source.sourceId == current)
                ? current
                : sources.first.sourceId;
        _useExistingSource = sources.isNotEmpty;
      });
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _knownSources = const [];
          _sourcesUnavailable = true;
          _error = _l10n.obsidianSourceListFailed('$error');
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 换源：释放旧会话、清空计划与结果。
  ///
  /// 返回接管后的世代号；页面已销毁时返回 null。调用方必须用这个新世代判断
  /// 后续响应，而不是用发起前的世代——否则每次换目录都会把自己的结果判成过期。
  Future<int?> _replaceSession(_VaultSession next) async {
    final previous = _session;
    _epoch += 1;
    final adoptedEpoch = _epoch;
    if (!mounted) {
      return null;
    }
    setState(() {
      _session = next;
      _source = null;
      _plan = null;
      _summary = null;
      _error = null;
      _retryNotice = null;
      _postProcessWarning = null;
      _needsPreview.clear();
      _sourcesUnavailable = false;
      _choosingSource = true;
    });
    if (previous != null) {
      await _releaseSession(previous.sessionId);
    }
    return mounted ? adoptedEpoch : null;
  }

  String _guessName() {
    final root = _session?.rootPath;
    if (root == null || root.isEmpty) {
      return '';
    }
    final segments = root
        .replaceAll(r'\', '/')
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList();
    return segments.isEmpty ? '' : segments.last;
  }

  Future<void> _confirmSource() async {
    if (_busy || _session == null) {
      return;
    }
    final registry = widget.sourceRegistry;
    if (registry == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final epoch = _epoch;
    try {
      final ObsidianImportSource source;
      if (_useExistingSource) {
        final selected = _selectedExisting;
        if (selected == null) {
          setState(() {
            _error = _l10n.obsidianChooseSourceRequired;
            _busy = false;
          });
          return;
        }
        source = await registry.register(
          sourceId: selected.sourceId,
          displayName: selected.displayName,
        );
      } else {
        // 来源身份由用户「新建来源」这个动作确认，不是目录同名自动合并。
        final name = _displayNameController.text.trim();
        final sourceId = 'obsidian-${DateTime.now().microsecondsSinceEpoch}';
        source = await registry.register(sourceId: sourceId, displayName: name);
      }
      if (!mounted || epoch != _epoch) {
        return;
      }
      // 确认了另一个来源：旧计划属于旧来源，连同在途结果一起作废。
      final changed = _source?.sourceId != source.sourceId;
      if (changed) {
        _epoch += 1;
      }
      setState(() {
        _source = source;
        _choosingSource = false;
        _sourcesUnavailable = false;
        if (changed) {
          _plan = null;
          _summary = null;
          // 明确换到另一个来源：旧来源的待预览身份随旧计划一起作废。
          _needsPreview.clear();
          _retryNotice = null;
        }
      });
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() => _error = _l10n.obsidianRegisterFailed('$error'));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  ObsidianImportSource? get _selectedExisting {
    for (final source in _knownSources) {
      if (source.sourceId == _existingSourceId) {
        return source;
      }
    }
    return _knownSources.isEmpty ? null : _knownSources.first;
  }

  // ── 预览 ──────────────────────────────────────────────────────────────

  Future<void> _preview() async {
    if (!_canPreview) {
      return;
    }
    final session = _session!;
    final source = _source!;
    final epoch = _epoch;
    // 预览失败时把上一轮的待预览集合与结果原样放回：新操作刚开始不能没收
    // 尚未处理的记录身份，否则用户失去重试入口。
    final previousSummary = _summary;
    final previousNeedsPreview = Map<String, String>.of(_needsPreview);
    final previousPostProcess = _postProcessWarning;
    setState(() {
      _busy = true;
      _error = null;
      _retryNotice = null;
      _postProcessWarning = null;
      _summary = null;
      // 重新预览会对当前快照重算整份计划，待预览集合随之失效；成功前先清空，
      // 失败时在 catch 里恢复。
      _needsPreview.clear();
    });
    _readers += 1;
    try {
      final snapshot = await _readSnapshot(
        sourceId: source.sourceId,
        rootPath: session.rootPath,
      );
      final plan = await widget.importService!.prepare(
        ObsidianPrepareRequest(
          source: source,
          snapshot: snapshot,
          options: widget.options,
        ),
      );
      if (!mounted || epoch != _epoch) {
        return;
      }
      setState(() {
        _plan = plan;
        _summary = null;
      });
    } on ObsidianVaultException catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _error = _vaultErrorText(error);
          _summary = previousSummary;
          _needsPreview
            ..clear()
            ..addAll(previousNeedsPreview);
          _postProcessWarning = previousPostProcess;
        });
      }
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _error = _l10n.obsidianPreviewFailed('$error');
          _summary = previousSummary;
          _needsPreview
            ..clear()
            ..addAll(previousNeedsPreview);
          _postProcessWarning = previousPostProcess;
        });
      }
    } finally {
      _readers -= 1;
      _drainReleases();
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  // ── 提交 ──────────────────────────────────────────────────────────────

  Future<void> _commit({ObsidianImportPlan? planOverride}) async {
    final plan = planOverride ?? _plan;
    if (_busy || plan == null || !_servicesReady) {
      return;
    }
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _error = null;
      _retryNotice = null;
    });
    _readers += 1;
    try {
      final summary = await widget.importService!.commit(
        ObsidianCommitRequest(plan: plan),
      );
      // 提交结果先落地：后面的刷新失败不能把「已经写入」说成导入失败。
      if (mounted && epoch == _epoch) {
        setState(() {
          _plan = plan;
          _summary = summary;
          _needsPreview.clear();
          _retryNotice = null;
        });
      }
      if (summary.importedNotes > 0) {
        // 实际有新增才刷新已浏览窗口，零新增不记成功历史。
        await _refreshAfterImport(summary, epoch: epoch);
      }
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() => _error = _l10n.obsidianCommitFailed('$error'));
      }
    } finally {
      _readers -= 1;
      _drainReleases();
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  // ── 重试：刷新 → 指纹核对 → 失败子集 → 重新 prepare ──────────────────

  Future<void> _retryFailed() async {
    final plan = _plan;
    final summary = _summary;
    final session = _session;
    final source = _source;
    if (plan == null ||
        summary == null ||
        session == null ||
        source == null ||
        !_canRetry) {
      return;
    }
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _error = null;
      _retryNotice = null;
    });
    _readers += 1;
    try {
      // 1. 刷新授权快照：补进来的图片只有新快照里才有。
      final refreshed = await _sessionService.refreshVault(session.sessionId);
      if (!mounted || epoch != _epoch) {
        return;
      }
      final refreshedSession = session.copyWithRoot(refreshed.localRootPath);
      setState(() => _session = refreshedSession);

      // 2. 换根 + 指纹核对：只比较，不拿旧解析结果提交。
      final snapshot = await _readSnapshot(
        sourceId: source.sourceId,
        rootPath: refreshed.localRootPath,
      );
      final rebind = rebindPlan(plan: plan, snapshot: snapshot);

      // 3. 失败子集：上次失败 ∩ 指纹未变 ∩ 仍在计划里。
      final retryKeys = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: rebind,
        failedSourceKeys: summary.failedSourceKeys,
      );
      // 指纹变化的记录不参与本轮提交，但必须留下身份与路径：
      // 子集计划会替换 _plan，不单独保存就从界面上消失了。
      final needsPreviewNow = <String, String>{
        for (final key in rebind.requiresPreview)
          key: _displayPathFor(key, plan),
      };
      if (retryKeys.isEmpty) {
        // 空集合是零范围：不能放宽成全量，否则会把已经成功的记录再交一遍。
        // 本轮不能提交的记录并入「此前尚未处理」的集合；只有成功处理、明确
        // 换来源或成功重新预览才移除，不能因为这一轮没有可提交项就清掉旧的。
        final merged = <String, String>{..._needsPreview, ...needsPreviewNow};
        if (mounted && epoch == _epoch) {
          setState(() {
            _needsPreview
              ..clear()
              ..addAll(merged);
            _retryNotice = rebind.requiresPreview.isEmpty
                ? _l10n.obsidianRetryNothingToDo
                : null;
          });
        }
        return;
      }

      // 4. 对新快照重新 prepare，只处理失败子集。
      final retriedPlan = await widget.importService!.prepare(
        ObsidianPrepareRequest(
          source: source,
          snapshot: snapshot,
          options: plan.options,
          onlySourceKeys: retryKeys,
        ),
      );
      if (!mounted || epoch != _epoch) {
        return;
      }
      // 5. commit 重新解析后的计划。
      final retriedSummary = await widget.importService!.commit(
        ObsidianCommitRequest(plan: retriedPlan),
      );
      if (mounted && epoch == _epoch) {
        // 先落地提交结果，再刷新：刷新失败不能把已写入的记录说成失败。
        final handled = retryKeys.difference(
          retriedSummary.failedSourceKeys.toSet(),
        );
        final merged = <String, String>{..._needsPreview, ...needsPreviewNow};
        merged.removeWhere((key, _) => handled.contains(key));
        for (final key in retriedSummary.requiresPreviewSourceKeys) {
          merged[key] = _displayPathFor(key, retriedPlan);
        }
        setState(() {
          _plan = retriedPlan;
          _summary = retriedSummary;
          _needsPreview
            ..clear()
            ..addAll(merged);
          _retryNotice = null;
        });
      }
      if (retriedSummary.importedNotes > 0) {
        await _refreshAfterImport(retriedSummary, epoch: epoch);
      }
    } on ObsidianVaultException catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() => _error = _vaultErrorText(error));
      }
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() => _error = _l10n.obsidianRetryFailedMessage('$error'));
      }
    } finally {
      _readers -= 1;
      _drainReleases();
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  /// 后处理：刷新已浏览窗口/记历史。
  ///
  /// 与提交结果分开：失败只提示「已写入但刷新失败」，不进入导入失败分支，也不
  /// 影响 summary 的展示；同一批记录不会被再次提交。
  Future<void> _refreshAfterImport(
    ObsidianImportSummary summary, {
    required int epoch,
  }) async {
    try {
      await _afterImport(summary);
    } on Object catch (error) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _postProcessWarning = _l10n.obsidianPostProcessFailed('$error');
        });
      }
    }
  }

  Future<void> _afterImport(ObsidianImportSummary summary) async {
    final callback = widget.onImported;
    if (callback != null) {
      await callback(summary);
      return;
    }
    if (!mounted) {
      return;
    }
    await context.read<AppProvider>().refreshLoadedNotesWindow();
  }

  // ── 会话释放 ──────────────────────────────────────────────────────────

  Future<void> _releaseSession(String sessionId) async {
    if (_readers > 0) {
      // 还有操作在读暂存（例如 commit 正在复制附件）：等最后一个读者结束。
      _pendingReleases.add(sessionId);
      return;
    }
    await _releaseOrphanSession(sessionId);
  }

  /// 真正把会话还给平台，至多一次。
  ///
  /// 既不经过读者计数，也不要求页面还活着：迟到的目录选择结果也必须走这里，
  /// 否则那个会话的暂存目录和树授权都没人收。
  Future<void> _releaseOrphanSession(String sessionId) async {
    if (!_releasedSessions.add(sessionId)) {
      return;
    }
    try {
      await _sessionService.releaseVault(sessionId);
    } on Object {
      // 释放失败由下次启动的清理兜底，不能因此让页面报错。
    }
  }

  void _drainReleases() {
    if (_readers > 0 || _pendingReleases.isEmpty) {
      return;
    }
    for (final sessionId in _pendingReleases.toList()) {
      _pendingReleases.remove(sessionId);
      unawaited(_releaseSession(sessionId));
    }
  }

  /// 记录身份键的展示路径；键里找不到时退回 `sourceId|path` 的路径部分。
  String _displayPathFor(String sourceKey, ObsidianImportPlan plan) {
    final draft = plan.draftFor(sourceKey);
    if (draft != null) {
      return draft.relativePath.value;
    }
    return _sourceKeyPath(sourceKey);
  }

  String _vaultErrorText(ObsidianVaultException error) {
    switch (error.failure) {
      case ObsidianVaultFailure.permission:
        return _l10n.obsidianVaultPermission;
      case ObsidianVaultFailure.busy:
        return _l10n.obsidianVaultBusy;
      case ObsidianVaultFailure.session:
        return _l10n.obsidianVaultSession;
      case ObsidianVaultFailure.limit:
        return _l10n.obsidianVaultLimit;
      case ObsidianVaultFailure.disk:
        return _l10n.obsidianVaultDisk;
      case ObsidianVaultFailure.unavailable:
        return _l10n.obsidianVaultUnavailable;
      case ObsidianVaultFailure.read:
        return _l10n.obsidianVaultRead;
    }
  }

  // ── 构建 ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final background =
        isDark ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;
    final cardColor = isDark ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDark ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;

    return PopScope(
      // 导入中拦住返回：中途离开会让用户误以为已经写完。
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _busy) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(_l10n.obsidianBusyLeaveBlocked)),
          );
        }
      },
      child: Scaffold(
        backgroundColor: background,
        appBar: AppBar(
          title: Text(_l10n.obsidianImportTitle),
          backgroundColor: background,
          centerTitle: true,
          elevation: 0,
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!_servicesReady) _buildUnavailableBanner(cardColor),
            _buildIntroCard(cardColor, textColor),
            const SizedBox(height: 12),
            _buildSessionCard(cardColor, textColor),
            if (_session != null) ...[
              const SizedBox(height: 12),
              _buildSourceCard(cardColor, textColor),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              _buildErrorCard(cardColor),
            ],
            if (_retryNotice != null) ...[
              const SizedBox(height: 12),
              _buildNoticeCard(cardColor, _retryNotice!),
            ],
            if (_plan != null) ...[
              const SizedBox(height: 12),
              _buildPreviewCard(cardColor, textColor),
            ],
            if (_summary != null) ...[
              const SizedBox(height: 12),
              _buildResultCard(cardColor, textColor),
            ],
            if (_postProcessWarning != null) ...[
              const SizedBox(height: 12),
              _buildNoticeCard(cardColor, _postProcessWarning!, warning: true),
            ],
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  Widget _buildUnavailableBanner(Color card) => Card(
        color: card,
        child: ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(_l10n.obsidianServiceUnavailable),
          subtitle: Text(_l10n.obsidianServiceUnavailableHint),
        ),
      );

  Widget _buildIntroCard(Color card, Color text) => Card(
        color: card,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _l10n.obsidianImportTitle,
                style: TextStyle(
                  color: text,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianImportIntro,
                style: TextStyle(
                  color: text.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _buildSessionCard(Color card, Color text) {
    final session = _session;
    return Card(
      color: card,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.folder_open_rounded,
                  color: text.withValues(alpha: 0.7),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    session == null
                        ? _l10n.obsidianNoVault
                        : _l10n.obsidianVaultSelected,
                    style: TextStyle(
                      color: text,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (session == null)
                  FilledButton(
                    onPressed: _canPick ? _pickVault : null,
                    child: Text(_l10n.obsidianChooseVault),
                  )
                else
                  TextButton(
                    onPressed: _canPick ? _pickVault : null,
                    child: Text(_l10n.obsidianChangeVault),
                  ),
              ],
            ),
            if (session != null) ...[
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianVaultCounts(
                  session.scannedNotes,
                  session.scannedImages,
                  session.skippedFiles,
                ),
                style: TextStyle(
                  color: text.withValues(alpha: 0.7),
                  fontSize: 13,
                ),
              ),
              if (!session.persisted) ...[
                const SizedBox(height: 6),
                Text(
                  _l10n.obsidianTemporaryGrant,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSourceCard(Color card, Color text) {
    if (_choosingSource) {
      return Card(
        color: card,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _l10n.obsidianChooseSource,
                style: TextStyle(
                  color: text,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _l10n.obsidianChooseSourceHint,
                style: TextStyle(
                  color: text.withValues(alpha: 0.7),
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 8),
              // 新建/选择来源是互斥的二选一，用 RadioGroup 统一组状态。
              RadioGroup<bool>(
                groupValue: _useExistingSource,
                onChanged: (value) {
                  if (_busy || value == null) {
                    return;
                  }
                  setState(() => _useExistingSource = value);
                },
                child: Column(
                  children: [
                    RadioListTile<bool>(
                      value: false,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        _l10n.obsidianNewSource,
                        style: TextStyle(color: text),
                      ),
                    ),
                    RadioListTile<bool>(
                      value: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        _l10n.obsidianExistingSource,
                        style: TextStyle(color: text),
                      ),
                    ),
                  ],
                ),
              ),
              if (!_useExistingSource)
                TextField(
                  controller: _displayNameController,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: _l10n.obsidianSourceName,
                    hintText: _l10n.obsidianSourceNameHint,
                  ),
                ),
              if (_useExistingSource && _knownSources.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue:
                      _existingSourceId ?? _knownSources.first.sourceId,
                  decoration:
                      InputDecoration(labelText: _l10n.obsidianSourceName),
                  items: [
                    for (final source in _knownSources)
                      DropdownMenuItem<String>(
                        value: source.sourceId,
                        child: Text(
                          source.displayName.isEmpty
                              ? source.sourceId
                              : source.displayName,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _existingSourceId = value),
                ),
              if (_sourcesUnavailable) ...[
                // 读取失败不是「没有已有来源」：明确报错，并允许原地重试列表。
                Text(
                  _l10n.obsidianSourceListUnavailable,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _busy ? null : _loadSources,
                    child: Text(_l10n.obsidianRetryLoadSources),
                  ),
                ),
              ],
              if (_useExistingSource &&
                  _knownSources.isEmpty &&
                  !_sourcesUnavailable)
                Text(
                  _l10n.obsidianNoExistingSources,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed:
                      _busy || _knownSources.isEmpty && _useExistingSource
                          ? null
                          : _confirmSource,
                  child: Text(_l10n.obsidianConfirmSource),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final source = _source;
    return Card(
      color: card,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.bookmark_added_outlined),
            title: Text(
              source == null || source.displayName.isEmpty
                  ? (source?.sourceId ?? '')
                  : source.displayName,
              style: TextStyle(color: text),
            ),
            subtitle: Text(
              _l10n.obsidianCurrentSource,
              style:
                  TextStyle(color: text.withValues(alpha: 0.7), fontSize: 12),
            ),
            trailing: _plan == null && !_busy
                ? TextButton(
                    onPressed: () => setState(() => _choosingSource = true),
                    child: Text(_l10n.obsidianChangeSource),
                  )
                : null,
          ),
          if (_plan == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _canPreview ? _preview : null,
                  child: Text(
                    _busy
                        ? _l10n.obsidianPreparing
                        : _l10n.obsidianPreviewStart,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildErrorCard(Color card) => Card(
        color: card,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.error_outline,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _buildNoticeCard(Color card, String message, {bool warning = false}) =>
      Card(
        color: card,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              Icon(
                Icons.info_outline,
                color: warning ? Theme.of(context).colorScheme.error : null,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: warning
                      ? TextStyle(color: Theme.of(context).colorScheme.error)
                      : null,
                ),
              ),
            ],
          ),
        ),
      );

  /// 真正会写进库的条数：待导入草稿去掉被 error 诊断挡住的那些。
  ///
  /// 预览卡的「将导入」用它。注意**不要**拿它当提交按钮的可点条件——全阻断时
  /// 按钮必须仍可点，理由见 [_canCommit]。
  int _importableCount(ObsidianImportPlan plan) {
    final duplicateKeys = plan.duplicateSourceKeys;
    final blockingKeys = <String>{
      for (final failure in _failureDiagnostics(plan))
        if (!duplicateKeys.contains(failure.sourceKey) &&
            failure.sourceKey != null)
          failure.sourceKey!,
    };
    return plan.pendingDrafts
        .where((draft) => !blockingKeys.contains(draft.sourceKey))
        .length;
  }

  Widget _buildPreviewCard(Color card, Color text) {
    final plan = _plan!;
    final duplicateKeys = plan.duplicateSourceKeys;
    final failures = [
      for (final failure in _failureDiagnostics(plan))
        if (!duplicateKeys.contains(failure.sourceKey)) failure,
    ];
    final importableCount = _importableCount(plan);
    final warnings = _previewWarnings(plan);
    final duplicateKinds = <ObsidianDuplicateKind, int>{};
    for (final duplicate in plan.duplicates) {
      duplicateKinds[duplicate.kind] =
          (duplicateKinds[duplicate.kind] ?? 0) + 1;
    }
    return Card(
      color: card,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _l10n.obsidianPreviewTitle,
              style: TextStyle(
                color: text,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            _statRow(text, _l10n.obsidianStatNotes, plan.noteCount),
            _statRow(text, _l10n.obsidianStatPending, importableCount),
            _statRow(
              text,
              _l10n.obsidianStatDuplicates,
              plan.duplicates.length,
            ),
            for (final entry in duplicateKinds.entries)
              _statRow(text, _duplicateKindLabel(entry.key), entry.value),
            _statRow(text, _l10n.obsidianStatImages, plan.imageCount),
            _statRow(
              text,
              _l10n.obsidianStatUnresolvedLinks,
              plan.unresolvedLinkCount,
            ),
            _statRow(
              text,
              _l10n.obsidianStatUnsupported,
              plan.unsupportedCount,
            ),
            _statRowValue(text, _l10n.obsidianStatTime, _timeRangeLabel(plan)),
            if (plan.pendingNoteCount == 0 && plan.duplicates.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                _l10n.obsidianNothingPending,
                style: TextStyle(color: text.withValues(alpha: 0.7)),
              ),
            ],
            if (failures.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianPreviewFailures(failures.length),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              for (final diagnostic in failures.take(5))
                _failureRow(plan, diagnostic, text),
              if (failures.length > 5)
                Text(
                  _l10n.obsidianMoreItems(failures.length - 5),
                  style: TextStyle(
                    color: text.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
              const SizedBox(height: 4),
              Text(
                _l10n.obsidianFailuresNotCommitted,
                style: TextStyle(
                  color: text.withValues(alpha: 0.6),
                  fontSize: 12,
                ),
              ),
            ],
            if (_summary == null) _warningsSection(text, warnings),
            const SizedBox(height: 12),
            Row(
              children: [
                OutlinedButton(
                  onPressed:
                      _busy ? null : () => _showSampleDialog(plan.drafts),
                  child: Text(_l10n.obsidianViewSample),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: _canCommit ? _commit : null,
                  child: Text(
                    _busy ? _l10n.obsidianImporting : _l10n.obsidianStartImport,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 失败身份来自**结构化诊断**，不按正文是否为空再过滤一遍。
  ///
  /// 读取失败是空占位草稿 + `fileUnreadable`，缺图是原草稿 + `imageMissing`；
  /// 它们都在 `plan.drafts` 里，重试范围靠这些身份算。诊断既可能在计划级，
  /// 也可能挂在草稿上，两处都要收。
  ///
  /// **按身份归并，一条笔记只列一行**。prepare 会把解析器返回的诊断汇总到计划层
  /// （见 `LocalObsidianImportService.prepare`），同一条笔记于是可能同时有
  /// `imageMissing`（缺图）与别的错误；按「码 + 身份」去重会把它列成两行，
  /// 用户以为有两条不同的失败记录。这里保留该身份下最严重的一条，同为 error
  /// 时取先出现的（解析器按正文顺序产出，更贴近用户看到的第一个问题）。
  List<ObsidianImportDiagnostic> _failureDiagnostics(ObsidianImportPlan plan) {
    final byKey = <String, ObsidianImportDiagnostic>{};
    void add(ObsidianImportDiagnostic diagnostic) {
      if (diagnostic.severity != ObsidianDiagnosticSeverity.error ||
          diagnostic.sourceKey == null) {
        return;
      }
      byKey.putIfAbsent(diagnostic.sourceKey!, () => diagnostic);
    }

    plan.diagnostics.forEach(add);
    for (final draft in plan.drafts) {
      draft.diagnostics.forEach(add);
    }
    return List<ObsidianImportDiagnostic>.unmodifiable(byKey.values);
  }

  Widget _failureRow(
    ObsidianImportPlan plan,
    ObsidianImportDiagnostic diagnostic,
    Color text,
  ) {
    final key = diagnostic.sourceKey;
    final draft = key == null ? null : plan.draftFor(key);
    // 占位草稿（读取失败）正文为空，页面照样列出来：它是重试的身份。
    final placeholder =
        draft != null && draft.content.trim().isEmpty && !draft.hasBodyText;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            diagnostic.relativePath?.value ?? key ?? '',
            style: TextStyle(color: text, fontSize: 13),
          ),
          Text(
            '${_diagnosticLabel(diagnostic)}：${diagnostic.message}'
            '${placeholder ? _l10n.obsidianPlaceholderNote : ''}',
            style: TextStyle(
              color: text.withValues(alpha: 0.65),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statRow(Color text, String label, int value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(color: text.withValues(alpha: 0.75))),
            Text(
              '$value',
              style: TextStyle(color: text, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );

  Widget _statRowValue(Color text, String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(color: text.withValues(alpha: 0.75))),
            Text(
              value,
              style: TextStyle(color: text, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );

  /// 预览里的时间取值：笔记实际采用的创建时间范围，没有时间就说明用导入时间。
  ///
  /// 时间来自解析结果（frontmatter / 文件名），页面不重新推断。
  String _timeRangeLabel(ObsidianImportPlan plan) {
    final times = <DateTime>[
      for (final draft in plan.drafts)
        if (draft.createdAt != null) draft.createdAt!,
      for (final draft in plan.drafts)
        if (draft.createdAt == null && draft.updatedAt != null)
          draft.updatedAt!,
    ]..sort();
    if (times.isEmpty) {
      return _l10n.obsidianTimeImportTime;
    }
    final first = _dateText(times.first);
    final last = _dateText(times.last);
    return first == last ? first : '$first – $last';
  }

  String _dateText(DateTime value) {
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '${value.year}-$month-$day';
  }

  Widget _buildResultCard(Color card, Color text) {
    final summary = _summary!;
    final bindingFailures = summary.diagnostics
        .where((item) => item.code == ObsidianDiagnosticCode.bindingWriteFailed)
        .length;
    final warnings = _resultWarnings(summary);
    // 待预览集合 = 本摘要报告的 + 之前重试后保留的。两者都来自结构化 key，
    // 不从提示文案反推。
    final pendingPreview = <String, String>{
      for (final key in summary.requiresPreviewSourceKeys)
        key: _displayPathFor(key, _plan!),
      ..._needsPreview,
    };
    return Card(
      color: card,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              pendingPreview.isEmpty
                  ? _outcomeTitle(summary.outcome)
                  : _l10n.obsidianOutcomePendingPreview,
              style: TextStyle(
                color: text,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            _statRow(text, _l10n.obsidianResultImported, summary.importedNotes),
            _statRow(
              text,
              _l10n.obsidianResultSkipped,
              summary.skippedDuplicates,
            ),
            _statRow(text, _l10n.obsidianResultFailed, summary.failedNotes),
            _statRow(
              text,
              _l10n.obsidianResultMissingImages,
              summary.missingImages,
            ),
            _statRow(
              text,
              _l10n.obsidianStatUnresolvedLinks,
              summary.unresolvedLinks,
            ),
            _statRow(
              text,
              _l10n.obsidianStatUnsupported,
              summary.unsupportedItems,
            ),
            if (bindingFailures > 0) ...[
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianBindingWriteFailed(bindingFailures),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (summary.failedSourceKeys.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianFailedKeys(summary.failedSourceKeys.length),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 13,
                ),
              ),
              for (final key in summary.failedSourceKeys.take(5))
                Text(
                  _sourceKeyPath(key),
                  style: TextStyle(
                    color: text.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
            ],
            if (pendingPreview.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _l10n.obsidianRetryRequiresPreview(pendingPreview.length),
                style: TextStyle(
                  color: text.withValues(alpha: 0.8),
                  fontSize: 12,
                ),
              ),
              for (final path in pendingPreview.values.take(5))
                Text(
                  path,
                  style: TextStyle(
                    color: text.withValues(alpha: 0.6),
                    fontSize: 12,
                  ),
                ),
            ],
            _warningsSection(text, warnings),
            const SizedBox(height: 12),
            Row(
              children: [
                if (_canRetry)
                  OutlinedButton.icon(
                    onPressed: _retryFailed,
                    icon: const Icon(Icons.refresh),
                    label: Text(_l10n.obsidianRetryButton),
                  ),
                const Spacer(),
                TextButton(
                  onPressed: _busy ? null : _preview,
                  child: Text(_l10n.obsidianPreviewAgain),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _sourceKeyPath(String sourceKey) {
    final index = sourceKey.indexOf('|');
    return index < 0 ? sourceKey : sourceKey.substring(index + 1);
  }

  String _outcomeTitle(ObsidianImportOutcome outcome) {
    switch (outcome) {
      case ObsidianImportOutcome.completed:
        return _l10n.obsidianOutcomeCompleted;
      case ObsidianImportOutcome.partial:
        return _l10n.obsidianOutcomePartial;
      case ObsidianImportOutcome.allDuplicates:
        return _l10n.obsidianOutcomeAllDuplicates;
      case ObsidianImportOutcome.failed:
        return _l10n.obsidianOutcomeFailed;
    }
  }

  String _duplicateKindLabel(ObsidianDuplicateKind kind) {
    switch (kind) {
      case ObsidianDuplicateKind.exact:
        return _l10n.obsidianDuplicateExact;
      case ObsidianDuplicateKind.contentChanged:
        return _l10n.obsidianDuplicateContentChanged;
      case ObsidianDuplicateKind.localEdited:
        return _l10n.obsidianDuplicateLocalEdited;
    }
  }

  String _diagnosticLabel(ObsidianImportDiagnostic diagnostic) {
    switch (diagnostic.code) {
      case ObsidianDiagnosticCode.bindingWriteFailed:
        return _l10n.obsidianBindingWriteFailed(1);
      case ObsidianDiagnosticCode.fileUnreadable:
        return _l10n.obsidianDiagnosticFileUnreadable;
      case ObsidianDiagnosticCode.imageMissing:
        return _l10n.obsidianDiagnosticImageMissing;
      case ObsidianDiagnosticCode.emptyNote:
        return _l10n.obsidianDiagnosticEmptyNote;
      case ObsidianDiagnosticCode.linkMissing:
        return _l10n.obsidianDiagnosticLinkMissing;
      case ObsidianDiagnosticCode.linkAmbiguous:
        return _l10n.obsidianDiagnosticLinkAmbiguous;
      case ObsidianDiagnosticCode.unsupportedAttachment:
      case ObsidianDiagnosticCode.unsupportedSyntax:
        return _l10n.obsidianDiagnosticUnsupported;
      case ObsidianDiagnosticCode.timeMissing:
      case ObsidianDiagnosticCode.timeInvalid:
        return _l10n.obsidianDiagnosticTime;
      case ObsidianDiagnosticCode.frontmatterInvalid:
      case ObsidianDiagnosticCode.frontmatterNotMapping:
        return _l10n.obsidianDiagnosticFrontmatter;
      case ObsidianDiagnosticCode.pathInvalid:
      case ObsidianDiagnosticCode.pathOutsideVault:
      case ObsidianDiagnosticCode.duplicatePath:
        return _l10n.obsidianDiagnosticPath;
      case ObsidianDiagnosticCode.linkCaseMismatch:
      case ObsidianDiagnosticCode.linkOutsideVault:
      case ObsidianDiagnosticCode.linkUnsupportedAnchor:
      case ObsidianDiagnosticCode.noteEmbedDegraded:
        return _l10n.obsidianDiagnosticLink;
    }
  }

  /// 预览里的非阻断警告（severity == warning）。
  ///
  /// 与 [_failureDiagnostics] 分开：失败只收 error，这里只收 warning。不因同一
  /// 身份已有 error 就丢弃警告——缺少图片的笔记若同时带非法属性，也应能在失败
  /// 之外看到属性警告。只按模型值去重（`plan` 与 `draft` 两处常是同一解析器诊断
  /// 的相等副本），`bindingWriteFailed` 因单独展示而从通用警告里排除。
  List<ObsidianImportDiagnostic> _previewWarnings(ObsidianImportPlan plan) {
    final seen = <ObsidianImportDiagnostic>{};
    final warnings = <ObsidianImportDiagnostic>[];
    void add(ObsidianImportDiagnostic diagnostic) {
      if (diagnostic.severity != ObsidianDiagnosticSeverity.warning) {
        return;
      }
      // 来源映射失败单独展示，不混进通用警告。
      if (diagnostic.code == ObsidianDiagnosticCode.bindingWriteFailed) {
        return;
      }
      if (seen.add(diagnostic)) {
        warnings.add(diagnostic);
      }
    }

    plan.diagnostics.forEach(add);
    for (final draft in plan.drafts) {
      draft.diagnostics.forEach(add);
    }
    return List<ObsidianImportDiagnostic>.unmodifiable(warnings);
  }

  /// 结果里的非阻断警告。`summary.diagnostics` 已从 `plan.diagnostics` 继承解析期
  /// 警告；这里同样只收 warning、按模型值去重，并排除单独展示的
  /// [ObsidianDiagnosticCode.bindingWriteFailed]，不因身份有 error 就丢警告。
  List<ObsidianImportDiagnostic> _resultWarnings(
    ObsidianImportSummary summary,
  ) {
    final seen = <ObsidianImportDiagnostic>{};
    final warnings = <ObsidianImportDiagnostic>[];
    for (final diagnostic in summary.diagnostics) {
      if (diagnostic.severity != ObsidianDiagnosticSeverity.warning) {
        continue;
      }
      if (diagnostic.code == ObsidianDiagnosticCode.bindingWriteFailed) {
        continue;
      }
      if (seen.add(diagnostic)) {
        warnings.add(diagnostic);
      }
    }
    return List<ObsidianImportDiagnostic>.unmodifiable(warnings);
  }

  /// 一条警告的可读原因：沿用既有诊断 label，再拼上解析器给出的说明。
  ///
  /// label 覆盖全部已知代码；未知或降级代码仍会带上原始 message，不会隐藏。
  String _warningReason(ObsidianImportDiagnostic diagnostic) {
    final label = _diagnosticLabel(diagnostic);
    final message = diagnostic.message.trim();
    return message.isEmpty ? label : '$label：$message';
  }

  /// 预览与结果共用的警告数量 + 详情入口。
  ///
  /// 无警告时返回空占位；有警告时显示本地化数量，并用一个 [TextButton]「查看
  /// 警告」打开可滚动的详情（长列表也能完整查看）。
  Widget _warningsSection(
    Color text,
    List<ObsidianImportDiagnostic> warnings,
  ) {
    if (warnings.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _l10n.obsidianWarningsCount(warnings.length),
            style: TextStyle(
              color: text.withValues(alpha: 0.85),
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy ? null : () => _showWarningsDialog(warnings),
              child: Text(_l10n.obsidianWarningsView),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showWarningsDialog(
    List<ObsidianImportDiagnostic> warnings,
  ) async {
    if (warnings.isEmpty) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final onSurface = Theme.of(dialogContext).colorScheme.onSurface;
        return AlertDialog(
          title: Text(_l10n.obsidianWarningsTitle),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _l10n.obsidianWarningsHint,
                  style: TextStyle(
                    color: onSurface.withValues(alpha: 0.7),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: warnings.length,
                    itemBuilder: (itemContext, index) {
                      final diagnostic = warnings[index];
                      final path = diagnostic.relativePath?.value ??
                          diagnostic.sourceKey ??
                          '';
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              path,
                              style: TextStyle(
                                color: onSurface,
                                fontSize: 13,
                              ),
                            ),
                            Text(
                              _warningReason(diagnostic),
                              style: TextStyle(
                                color: onSurface.withValues(alpha: 0.65),
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(_l10n.obsidianClose),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showSampleDialog(List<ObsidianNoteDraft> drafts) async {
    if (drafts.isEmpty) {
      return;
    }
    final plan = _plan;
    // 优先展示一条真正会提交的草稿；都重复时退回第一条，让用户还能核对转换。
    final draft = plan != null && plan.pendingDrafts.isNotEmpty
        ? plan.pendingDrafts.first
        : drafts.first;
    final preview = StringBuffer();
    if (draft.needsTitleHeading) {
      preview
        ..write('# ')
        ..write(draft.title)
        ..write('\n\n');
    }
    preview.write(draft.content);
    final preserved = draft.frontmatter.rawBlock;
    if (draft.frontmatter.needsRawBlockInBody && preserved.isNotEmpty) {
      preview
        ..write('\n\n```yaml\n')
        ..write(preserved)
        ..write('\n```\n');
    }
    final text = preview.toString();
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(draft.relativePath.value),
        content: SizedBox(
          width: double.maxFinite,
          height: 360,
          child: SingleChildScrollView(
            child: SelectableText(
              text.length > 4000 ? '${text.substring(0, 4000)}\n…' : text,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(_l10n.obsidianClose),
          ),
        ],
      ),
    );
  }
}
