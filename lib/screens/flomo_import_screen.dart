import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/flomo_import_models.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/flomo_import_directory_service.dart';
import 'package:inkpaper/services/flomo_import_service.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// 重复处理模式。
///
/// 只决定「提交时把哪些 sourceKey 交给服务跳过」，不参与解析和查重本身：
/// 查重结果由 prepare 阶段一次性给出，页面不重复判断内容。
enum DuplicateHandleMode {
  /// 自动跳过全部重复。
  autoSkip,

  /// 逐条询问，用户勾选的才导入。
  askMe,

  /// 忽略重复，全部作为副本导入。
  importAll,
}

/// 生成导入计划：解析 HTML 并查询全库重复。
///
/// 与 FLOMO-02 的 `FlomoImportService.prepare` 对齐，集成时接成
/// `(file, options) => FlomoImportService().prepare(htmlFile: file, options: options)`。
/// 页面不读 HTML、不做查重，避免和解析器/服务各维护一套口径。
typedef FlomoPrepareCallback = Future<FlomoImportPlan> Function(
  File htmlFile,
  FlomoImportOptions options,
);

/// 按用户的重复决策提交计划：处理附件、写库并返回实际计数。
///
/// 与 FLOMO-02 的 `FlomoImportService.commit` 对齐。运行期错误由服务优先用
/// [FlomoImportSummary] 表达；抛出的异常由页面兜底显示为失败。
typedef FlomoCommitCallback = Future<FlomoImportSummary> Function(
  FlomoImportPlan plan, {
  required Set<String> skippedSourceKeys,
  required bool importAll,
});

/// 返回用户选中的 HTML 文件绝对路径；取消时返回 null。
typedef FlomoFilePickerCallback = Future<String?> Function();

/// 返回用户选中的目录绝对路径；取消时返回 null。
typedef FlomoDirectoryPickerCallback = Future<String?> Function();

/// 保存一条导入历史（来源文件名、实际提交数、格式名）。
typedef FlomoImportHistoryWriter = Future<void> Function(
  String source,
  int count,
  String format,
);

/// 返回应用缓存根目录，用于识别 Android 文件选择器给出的缓存副本。
typedef FlomoCacheRootResolver = Future<String?> Function();

/// Flomo 笔记导入页面。
///
/// 页面只负责：选择来源（文件/文件夹）、收集选项、预览计划、处理三类重复决策、
/// 展示实际提交结果。解析、查重、附件复制与写库都在注入的服务回调里完成。
///
/// 默认连接本地导入服务，也可注入回调用于页面测试。
class FlomoImportScreen extends StatefulWidget {
  const FlomoImportScreen({
    super.key,
    this.service,
    this.prepare,
    this.commit,
    this.pickHtmlFile,
    this.pickExportDirectory,
    this.saveImportHistory,
    this.resolveCacheRoot,
    this.directoryService,
  });

  /// 默认使用本地服务，测试可提供独立数据库和附件目录。
  final FlomoImportService? service;

  /// 解析 + 全库查重。未注入回调时走本地服务。
  final FlomoPrepareCallback? prepare;

  /// 按 sourceKey 提交决策、附件与写库。未注入回调时走本地服务。
  final FlomoCommitCallback? commit;

  /// 选择单个 HTML 文件。默认走 FilePicker。
  final FlomoFilePickerCallback? pickHtmlFile;

  /// 选择导出目录。默认走 FilePicker 的目录选择。
  final FlomoDirectoryPickerCallback? pickExportDirectory;

  /// 保存导入历史。默认走 PreferencesService。
  final FlomoImportHistoryWriter? saveImportHistory;

  /// 缓存根目录解析。默认走 path_provider，测试可注入。
  final FlomoCacheRootResolver? resolveCacheRoot;

  /// 目录会话服务。Android 默认用系统文档树授权与会话，测试可注入假实现。
  ///
  /// 注入后即使跑在桌面也会走会话流程，页面回归因此不依赖平台判断。
  final FlomoDirectorySessionService? directoryService;

  @override
  State<FlomoImportScreen> createState() => _FlomoImportScreenState();
}

class _FlomoImportScreenState extends State<FlomoImportScreen> {
  final PreferencesService _preferencesService = PreferencesService();
  late final FlomoImportService _service =
      widget.service ?? FlomoImportService();
  late final FlomoDirectorySessionService _directoryService =
      widget.directoryService ?? FlomoImportDirectoryService();

  bool get _usesDirectorySessions =>
      widget.directoryService != null || Platform.isAndroid;

  Future<FlomoImportPlan> _prepareFile(
    File file,
    FlomoImportOptions options,
  ) =>
      _service.prepare(htmlFile: file, options: options);

  bool _isPreparing = false;
  bool _isImporting = false;

  /// 正在从系统授权目录复制暂存副本（含重试前的刷新）。
  bool _isStagingSource = false;

  String? _sourcePath;
  String? _sourceFileName;
  bool _isCacheCopy = false;

  /// 目录会话：会话 ID、暂存根目录、所选 HTML 相对根目录的位置。
  ///
  /// 非会话来源（单文件选择）这三个都为空。刷新后 root 会换成新快照，
  /// 相对路径不变，重试按它重新定位同一份 HTML。
  String? _sessionId;
  String? _sessionRootPath;
  String? _sourceRelativePath;

  /// 首次预览时所选 HTML 的内容摘要，刷新后据此确认源没有变。
  String? _sourceHtmlDigest;

  /// 仍在读取来源快照的操作数（预览、提交、刷新、摘要）。
  ///
  /// 页面退出、换源或清空来源时不一定没有人在读文件：commit 可能还在复制附件。
  /// 归零之前只记下待释放的会话，等最后一个使用者结束再真正删除。
  int _sourceUsers = 0;

  /// 使用者已经走完、但当时仍有操作在读快照，延后释放的会话。
  final Set<String> _pendingSessionReleases = <String>{};

  /// 换源/清空时推进，迟到的目录选择结果据此丢弃。
  int _sourceEpoch = 0;

  FlomoImportPlan? _plan;
  FlomoImportSummary? _summary;
  String? _prepareError;

  // 每次换源、改选项或销毁都会推进 token；旧请求返回时 token 已过期，直接丢弃，
  // 避免慢预览覆盖新选择。
  int _previewToken = 0;

  // 导入选项（只影响产出，不影响 sourceKey）
  bool _preserveTags = true;
  bool _preserveTime = true;
  bool _importImages = true;

  DuplicateHandleMode _duplicateMode = DuplicateHandleMode.askMe;

  // 下一次重试允许提交的范围。
  //
  // 部分成功后不能再把整批交给服务：服务会为已写入的记录重新生成 UUID，产生
  // 重复笔记。失败范围能逐条确认时只提交这些 sourceKey；确认不了就禁止重试。
  _RetryTarget? _retryTarget;

  // 有笔记已写入、但失败范围无法逐条确认：不提供重试，改为明确提示。
  bool _retryBlocked = false;

  /// 重试被主动叫停的原因（刷新后 HTML 变了/不见了）。显示后不再提供重试。
  String? _retryBlockMessage;

  AppLocalizationsSimple get _l10n =>
      AppLocalizationsSimple.of(context) ??
      AppLocalizationsSimple(const Locale('zh'));

  FlomoImportOptions get _options => FlomoImportOptions(
        preserveTags: _preserveTags,
        preserveTime: _preserveTime,
        importImages: _importImages,
      );

  String? get _attachmentDirectory =>
      _sourcePath == null ? null : path.dirname(_sourcePath!);

  @override
  void dispose() {
    // 让仍在等待的预览结果失效。
    _previewToken += 1;
    _sourceEpoch += 1;
    // 离开页面就交还来源。若还有操作在读快照（例如 commit 正在复制附件），
    // 释放会延后到最后一个使用者结束，避免删除仍被打开的文件。
    unawaited(_releaseSession(_sessionId));
    _sessionId = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 导入（含重试提交）期间不允许返回：commit 还在读来源快照，提前销毁页面
      // 会让服务读到已被释放的文件。空闲时照常返回与清理。
      canPop: !_isImporting,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          return;
        }
        SnackBarUtils.showInfo(context, _l10n.flomoImportLeaveBlocked);
      },
      child: SettingsScaffold(
        title: _l10n.flomoNoteImport,
        children: <Widget>[
          _buildInfo(),
          _buildSource(),
          if (_isCacheCopy) _buildCacheCopy(),
          if (_isStagingSource) _buildStaging(),
          if (_sourcePath != null) _buildOptions(),
          if (_sourcePath != null && _isPreparing) _buildPreparing(),
          if (_prepareError != null) _buildPreviewError(),
          if (_plan != null && !_isPreparing) _buildPreview(),
          if (_summary != null) _buildResult(),
          if (_sourcePath != null && _summary == null) ...[
            const SizedBox(height: SettingsMetrics.sectionGap),
            _buildImportButton(),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _buildInfo() => SettingsSection(
        title: _l10n.importInstructions,
        divided: false,
        children: <Widget>[
          SettingsInfo(
            '${_l10n.flomoImportStep1}\n'
            '${_l10n.flomoImportStep2}\n'
            '${_l10n.flomoImportStep3}\n'
            '${_l10n.flomoImportStep4}\n'
            '${_l10n.flomoImportStep5}',
          ),
          SettingsInfo(_l10n.flomoExportWarning, danger: true),
        ],
      );

  Widget _buildSource() {
    final l10n = _l10n;

    return SettingsSection(
      title: l10n.selectFile,
      children: <Widget>[
        if (_sourcePath == null) ...[
          SettingsRow(
            glyph: SettingsGlyph.folder,
            title: l10n.selectFlomoExportFolder,
            onTap: _isImporting ? null : _selectExportFolder,
          ),
          _buildHtmlFileButton(),
        ] else ...[
          _buildSourceInfo(),
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 2),
            child: Wrap(
              spacing: 4,
              children: <Widget>[
                TextButton(
                  onPressed: _isImporting ? null : _selectHtmlFile,
                  style: _linkButtonStyle(context),
                  child: Text(l10n.flomoChangeFile),
                ),
                TextButton(
                  onPressed: _isImporting ? null : _selectExportFolder,
                  style: _linkButtonStyle(context),
                  child: Text(l10n.flomoChangeFolder),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  ButtonStyle _linkButtonStyle(BuildContext context) => TextButton.styleFrom(
        foregroundColor: SettingsPalette.accent(context),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      );

  /// 选择 HTML 文件：保留为普通 TextButton（测试与既有手感都依赖这个按钮）。
  Widget _buildHtmlFileButton() {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Row(
        children: <Widget>[
          SettingsIcon(
            SettingsGlyph.draft,
            color: SettingsPalette.icon(context),
          ),
          const SizedBox(width: SettingsMetrics.iconGap),
          TextButton(
            onPressed: _isImporting ? null : _selectHtmlFile,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onSurface,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minimumSize: const Size(0, SettingsMetrics.singleRowHeight),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            child: Text(_l10n.selectHtmlFile),
          ),
        ],
      ),
    );
  }

  Widget _buildSourceInfo() {
    final l10n = _l10n;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final warningColor =
        isDark ? const Color(0xFFE0B36A) : const Color(0xFFB07A2A);
    final diagnostic = _sessionRootPath != null
        ? _format(
            l10n.flomoStagedPathDiagnostic,
            <String, String>{'path': _sessionRootPath!},
          )
        : _format(
            _isCacheCopy
                ? l10n.flomoAttachmentSourceUnreliable
                : l10n.flomoAttachmentSource,
            <String, String>{'path': _attachmentDirectory ?? ''},
          );

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsMetrics.rowHorizontalPadding,
        vertical: 11,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SettingsIcon(
              SettingsGlyph.draft,
              color: SettingsPalette.icon(context),
            ),
          ),
          const SizedBox(width: SettingsMetrics.iconGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  _sourceFileName ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                if (_sessionId != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      l10n.flomoSourceStagedCopy,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: SettingsPalette.accent(context),
                      ),
                    ),
                  ),
                if (_plan != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      _format(
                        l10n.flomoSourceDraftCount,
                        <String, String>{'count': '${_plan!.drafts.length}'},
                      ),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: SettingsPalette.subtitle(context),
                      ),
                    ),
                  ),
                const SizedBox(height: 5),
                Text(
                  diagnostic,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: _isCacheCopy && _sessionRootPath == null
                        ? warningColor
                        : SettingsPalette.subtitle(context),
                  ),
                ),
                if (_sourceRelativePath != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      _sourceRelativePath!,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        color: SettingsPalette.value(context),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            onPressed: _isImporting ? null : _clearSource,
            icon: Icon(
              Icons.close,
              size: 20,
              color: SettingsPalette.icon(context),
            ),
            tooltip: l10n.close,
          ),
        ],
      ),
    );
  }

  Widget _buildCacheCopy() => SettingsSection(
        children: <Widget>[
          SettingsRow(
            glyph: SettingsGlyph.warning,
            title: _l10n.flomoCachedCopyTitle,
            subtitle: _l10n.flomoCachedCopyMessage,
            showChevron: false,
          ),
          SettingsRow(
            glyph: SettingsGlyph.folder,
            title: _l10n.flomoChooseSourceFolder,
            onTap: _isImporting ? null : _selectExportFolder,
          ),
        ],
      );

  /// 目录复制期间的最后状态：暂存完成之前不提供预览，也不允许再次选目录。
  Widget _buildStaging() => SettingsSection(
        children: <Widget>[
          SettingsRow(
            glyph: SettingsGlyph.refresh,
            title: _l10n.flomoStagingSource,
            subtitle: _l10n.flomoStagingHint,
            showChevron: false,
            trailing: const SettingsRowSpinner(),
          ),
        ],
      );

  Widget _buildOptions() {
    final l10n = _l10n;

    return SettingsSection(
      title: l10n.importOptions,
      children: <Widget>[
        SettingsSwitchRow(
          glyph: SettingsGlyph.tag,
          title: l10n.preserveTags,
          subtitle: l10n.preserveTagsDesc,
          value: _preserveTags,
          onChanged: _isImporting
              ? null
              : (value) => _updateOptions(preserveTags: value),
        ),
        SettingsSwitchRow(
          glyph: SettingsGlyph.clock,
          title: l10n.preserveTime,
          subtitle: l10n.preserveTimeDesc,
          value: _preserveTime,
          onChanged: _isImporting
              ? null
              : (value) => _updateOptions(preserveTime: value),
        ),
        SettingsSwitchRow(
          glyph: SettingsGlyph.image,
          title: l10n.importImages,
          subtitle: l10n.importImagesDesc,
          value: _importImages,
          onChanged: _isImporting
              ? null
              : (value) => _updateOptions(importImages: value),
        ),
        SettingsRow(
          glyph: SettingsGlyph.filter,
          title: l10n.smartDeduplication,
          subtitle: l10n.whenDuplicatesFound,
          showChevron: false,
        ),
        RadioGroup<DuplicateHandleMode>(
          groupValue: _duplicateMode,
          onChanged: (selected) {
            if (selected != null) {
              _updateDuplicateMode(selected);
            }
          },
          child: Column(
            children: <Widget>[
              _buildRadioOption(
                glyph: SettingsGlyph.split,
                title: l10n.autoSkip,
                subtitle: l10n.autoSkipDesc,
                value: DuplicateHandleMode.autoSkip,
              ),
              _buildOptionDivider(),
              _buildRadioOption(
                glyph: SettingsGlyph.help,
                title: l10n.askMe,
                subtitle: l10n.askMeDesc,
                value: DuplicateHandleMode.askMe,
              ),
              _buildOptionDivider(),
              _buildRadioOption(
                glyph: SettingsGlyph.plus,
                title: l10n.importAll,
                subtitle: l10n.importAllDesc,
                value: DuplicateHandleMode.importAll,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOptionDivider() => Padding(
        padding: const EdgeInsets.only(left: SettingsMetrics.dividerIndent),
        child: Container(height: 1, color: SettingsPalette.divider(context)),
      );

  Widget _buildRadioOption({
    required SettingsGlyph glyph,
    required String title,
    required String subtitle,
    required DuplicateHandleMode value,
  }) {
    return SettingsRow(
      glyph: glyph,
      title: title,
      subtitle: subtitle,
      showChevron: false,
      onTap: _isImporting ? null : () => _updateDuplicateMode(value),
      trailing: Radio<DuplicateHandleMode>(
        value: value,
        activeColor: SettingsPalette.accent(context),
      ),
    );
  }

  Widget _buildPreparing() => SettingsSection(
        children: <Widget>[
          SettingsRow(
            glyph: SettingsGlyph.activity,
            title: _l10n.flomoPreparing,
            showChevron: false,
            trailing: const SettingsRowSpinner(),
          ),
        ],
      );

  Widget _buildPreviewError() => SettingsSection(
        children: <Widget>[
          SettingsRow(
            glyph: SettingsGlyph.warning,
            title: _l10n.previewFileFailed,
            subtitle: _prepareError ?? '',
            showChevron: false,
          ),
          SettingsRow(
            glyph: SettingsGlyph.refresh,
            title: _l10n.flomoRetryPreview,
            onTap: _runPreview,
          ),
        ],
      );

  Widget _buildPreview() {
    final plan = _plan!;
    final l10n = _l10n;
    final previewDrafts = plan.drafts.take(5).toList();

    return SettingsSection(
      title: l10n.notePreview,
      children: <Widget>[
        SettingsRow(
          glyph: SettingsGlyph.book,
          title: _format(l10n.flomoPreviewSummary, <String, String>{
            'count': '${plan.drafts.length}',
          }),
          subtitle: plan.duplicates.isNotEmpty
              ? _format(l10n.flomoDuplicateSummary, <String, String>{
                  'count': '${plan.duplicates.length}',
                })
              : null,
          showChevron: false,
        ),
        if (plan.drafts.isEmpty) SettingsInfo(l10n.noValidNotesInFile),
        if (plan.warnings.isNotEmpty) ...[
          SettingsRow(
            glyph: SettingsGlyph.warning,
            title: _format(l10n.flomoParseWarnings, <String, String>{
              'count': '${plan.warnings.length}',
            }),
            showChevron: false,
          ),
          _buildIssueList(plan.warnings),
        ],
        ...previewDrafts.map(_buildDraftPreview),
      ],
    );
  }

  Widget _buildDraftPreview(FlomoImportDraft draft) {
    final content = draft.content.trim();
    final preview = content.isEmpty
        ? _l10n.flomoImageOnlyDraft
        : content.length > 100
            ? '${content.substring(0, 100)}...'
            : content;
    final meta = <String>[
      if (draft.createdAt != null)
        DateFormat('yyyy-MM-dd HH:mm').format(draft.createdAt!),
      if (draft.imagePaths.isNotEmpty)
        _format(_l10n.flomoDraftImages, <String, String>{
          'count': '${draft.imagePaths.length}',
        }),
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsMetrics.rowHorizontalPadding,
        vertical: 11,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: SettingsIcon(
              SettingsGlyph.editNote,
              color: SettingsPalette.icon(context),
            ),
          ),
          const SizedBox(width: SettingsMetrics.iconGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  preview,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w500,
                    height: 1.45,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                if (draft.tags.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 10,
                    runSpacing: 2,
                    children: <Widget>[
                      for (final tag in draft.tags)
                        Text(
                          '#$tag',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.5,
                            fontWeight: FontWeight.w500,
                            color: SettingsPalette.accent(context),
                          ),
                        ),
                    ],
                  ),
                ],
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    meta,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: SettingsPalette.subtitle(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResult() {
    final summary = _summary!;
    final l10n = _l10n;
    final failed = summary.outcome == FlomoImportOutcome.failed ||
        (summary.importedNotes == 0 && summary.failedNotes > 0);
    final allDuplicates = !failed && _isAllDuplicates(summary);
    final partial = !failed &&
        !allDuplicates &&
        (summary.outcome == FlomoImportOutcome.partial ||
            summary.failedNotes > 0);

    final String title;
    if (failed) {
      title = l10n.flomoResultFailed;
    } else if (allDuplicates) {
      title = l10n.flomoResultAllDuplicates;
    } else if (partial) {
      title = l10n.flomoResultPartial;
    } else {
      title = l10n.flomoResultCompleted;
    }

    final retryTarget = _retryTarget;

    return SettingsSection(
      title: title,
      children: <Widget>[
        if (allDuplicates)
          SettingsInfo(
            _format(l10n.flomoResultAllDuplicatesBody, <String, String>{
              'count': '${summary.skippedDuplicates}',
            }),
          )
        else ...[
          if (summary.importedNotes > 0)
            SettingsRow(
              glyph: SettingsGlyph.draft,
              title: _format(l10n.flomoImportedNotes, <String, String>{
                'count': '${summary.importedNotes}',
              }),
              showChevron: false,
            ),
          if (summary.skippedDuplicates > 0)
            SettingsRow(
              glyph: SettingsGlyph.filter,
              title: _format(l10n.flomoSkippedNotes, <String, String>{
                'count': '${summary.skippedDuplicates}',
              }),
              showChevron: false,
            ),
          if (summary.failedNotes > 0)
            SettingsRow(
              glyph: SettingsGlyph.warning,
              title: _format(l10n.flomoFailedNotes, <String, String>{
                'count': '${summary.failedNotes}',
              }),
              showChevron: false,
            ),
          if (summary.savedImages > 0)
            SettingsRow(
              glyph: SettingsGlyph.image,
              title: _format(l10n.flomoSavedImages, <String, String>{
                'count': '${summary.savedImages}',
              }),
              showChevron: false,
            ),
          if (summary.missingImages > 0) ...[
            SettingsRow(
              glyph: SettingsGlyph.image,
              title: _format(l10n.flomoMissingImages, <String, String>{
                'count': '${summary.missingImages}',
              }),
              showChevron: false,
            ),
            SettingsInfo(l10n.flomoMissingImagesHint),
          ],
        ],
        if (summary.warnings.isNotEmpty) ...[
          SettingsRow(
            glyph: SettingsGlyph.warning,
            title: l10n.flomoFailureDetails,
            showChevron: false,
          ),
          _buildIssueList(summary.warnings),
        ],
        if (retryTarget != null) ...[
          SettingsInfo(
            _format(l10n.flomoRetryScope, <String, String>{
              'count': '${retryTarget.sourceKeys.length}',
            }),
          ),
          SettingsRow(
            glyph: SettingsGlyph.refresh,
            title: l10n.flomoRetryImport,
            enabled: !_isImporting,
            onTap: _isImporting ? null : _retryImport,
          ),
        ] else if (_retryBlockMessage != null || _retryBlocked)
          SettingsInfo(
            _retryBlockMessage ?? l10n.flomoRetryUnknownScope,
            danger: true,
          ),
      ],
    );
  }

  Widget _buildIssueList(List<FlomoImportIssue> issues) {
    final visible = issues.take(10).toList();
    final lines = <String>[
      for (final issue in visible) '• ${issue.message}',
      if (issues.length > visible.length)
        _format(_l10n.flomoMoreIssues, <String, String>{
          'count': '${issues.length - visible.length}',
        }),
    ];
    return SettingsInfo(lines.join('\n'));
  }

  Widget _buildImportButton() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final accent = SettingsPalette.accent(context);
    final onAccent = isDark ? const Color(0xFF0E1512) : Colors.white;
    final enabled = !(_isImporting || _isPreparing || _plan == null);

    return ElevatedButton(
      onPressed: enabled ? _startImport : null,
      style: ElevatedButton.styleFrom(
        backgroundColor: accent,
        foregroundColor: onAccent,
        disabledBackgroundColor: accent.withValues(alpha: 0.32),
        disabledForegroundColor: onAccent.withValues(alpha: 0.9),
        elevation: 0,
        shadowColor: Colors.transparent,
        minimumSize: const Size.fromHeight(48),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
      ),
      child: _isImporting
          ? Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    color: onAccent,
                    strokeWidth: 2,
                  ),
                ),
                const SizedBox(width: 10),
                Text(_l10n.importing),
              ],
            )
          : Text(_l10n.startImport),
    );
  }

  void _updateOptions({
    bool? preserveTags,
    bool? preserveTime,
    bool? importImages,
  }) {
    if (_isImporting) {
      return;
    }
    setState(() {
      _preserveTags = preserveTags ?? _preserveTags;
      _preserveTime = preserveTime ?? _preserveTime;
      _importImages = importImages ?? _importImages;
    });
    // 选项只影响解析产出，改完必须重新生成计划，不能沿用旧 planId 提交。
    if (_sourcePath != null) {
      unawaited(_runPreview());
    }
  }

  void _updateDuplicateMode(DuplicateHandleMode mode) {
    if (_isImporting || _duplicateMode == mode) {
      return;
    }
    setState(() {
      _duplicateMode = mode;
    });
  }

  void _clearSource() {
    if (_isImporting) {
      return;
    }
    _previewToken += 1;
    _sourceEpoch += 1;
    final session = _sessionId;
    setState(() {
      _sourcePath = null;
      _sourceFileName = null;
      _isCacheCopy = false;
      _sessionId = null;
      _sessionRootPath = null;
      _sourceRelativePath = null;
      _sourceHtmlDigest = null;
      _plan = null;
      _summary = null;
      _prepareError = null;
      _isPreparing = false;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });
    unawaited(_releaseSession(session));
  }

  Future<void> _applySource(String htmlPath, {bool cacheCopy = false}) async {
    // 换源立即让在途预览失效，再清掉旧计划，避免等待期间提交上一份内容。
    _previewToken += 1;
    _sourceEpoch += 1;
    final previousSession = _sessionId;
    setState(() {
      _sourcePath = htmlPath;
      _sourceFileName = path.basename(htmlPath);
      _isCacheCopy = cacheCopy;
      _sessionId = null;
      _sessionRootPath = null;
      _sourceRelativePath = null;
      _sourceHtmlDigest = null;
      _plan = null;
      _summary = null;
      _prepareError = null;
      _isPreparing = false;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });
    unawaited(_releaseSession(previousSession));
    await _runPreview();
  }

  Future<void> _runPreview() async {
    final sourcePath = _sourcePath;
    if (sourcePath == null) {
      return;
    }

    _previewToken += 1;
    final token = _previewToken;
    final prepare = widget.prepare ?? _prepareFile;

    setState(() {
      _isPreparing = true;
      _plan = null;
      _summary = null;
      _prepareError = null;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });

    try {
      // 预览要读来源里的 HTML：读到之前快照不能删。
      _beginSourceUse();
      final plan = await prepare(File(sourcePath), _options);
      if (!mounted || token != _previewToken) {
        return;
      }
      setState(() {
        _plan = plan;
        _isPreparing = false;
      });
      if (plan.drafts.isEmpty) {
        SnackBarUtils.showWarning(context, _l10n.noValidNotesInFile);
      }
    } on Object catch (error) {
      if (!mounted || token != _previewToken) {
        return;
      }
      setState(() {
        _plan = null;
        _isPreparing = false;
        _prepareError = _describeError(error);
      });
    } finally {
      _endSourceUse();
    }
  }

  Future<void> _selectExportFolder() async {
    if (_isImporting || _isPreparing || _isStagingSource) {
      return;
    }
    if (_usesDirectorySessions) {
      await _pickDirectorySession();
      return;
    }
    // 文件选择器本身可能抛错（权限、SAF 断开、平台通道异常）。这一步必须在
    // try 内，否则会成为未处理异常，页面停在半途。
    String? picked;
    try {
      picked = await _pickDirectoryPath();
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.selectFolderFailed}: ${_describeError(error)}',
      );
      return;
    }
    if (picked == null || !mounted) {
      return;
    }
    final directory = Directory(picked);
    if (!directory.existsSync()) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(context, _l10n.dirNotExist);
      return;
    }

    List<File> htmlFiles;
    try {
      htmlFiles = _scanHtmlFiles(directory);
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.selectFolderFailed}: ${_describeError(error)}',
      );
      return;
    }
    if (!mounted) {
      return;
    }
    if (htmlFiles.isEmpty) {
      await _showHtmlNotFoundDialog();
      return;
    }

    final chosen = await _chooseHtmlFile(htmlFiles, root: picked);
    if (chosen == null || !mounted) {
      return;
    }
    await _applySource(chosen.path);
  }

  /// 走系统文档树授权：选目录 → 后台复制整棵树 → 在快照里找 HTML → 预览。
  ///
  /// 复制期间页面只显示准备状态，不把半成品当来源；重复点击在入口就被挡住，
  /// 迟到的结果按 [_sourceEpoch] 丢弃并释放，离开页面时也会释放。
  Future<void> _pickDirectorySession() async {
    final service = _directoryService;
    final epoch = ++_sourceEpoch;
    setState(() {
      _isStagingSource = true;
      _prepareError = null;
    });

    FlomoDirectoryPick? pick;
    List<File> htmlFiles;
    try {
      pick = await service.pickDirectory();
      if (pick == null) {
        return;
      }
      htmlFiles = await service.findHtmlFiles(pick.localRootPath);
    } on FlomoDirectoryException catch (error) {
      if (pick != null) {
        unawaited(service.releaseDirectory(pick.sessionId));
      }
      if (!mounted || epoch != _sourceEpoch) {
        return;
      }
      await _handleDirectoryFailure(error);
      return;
    } on Object catch (error) {
      if (pick != null) {
        unawaited(service.releaseDirectory(pick.sessionId));
      }
      if (!mounted || epoch != _sourceEpoch) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.flomoDirectoryReadFailed}: ${_describeError(error)}',
      );
      return;
    } finally {
      if (mounted) {
        setState(() {
          _isStagingSource = false;
        });
      }
    }

    if (!mounted || epoch != _sourceEpoch) {
      unawaited(service.releaseDirectory(pick.sessionId));
      return;
    }

    final chosen = await _chooseHtmlFile(htmlFiles, root: pick.localRootPath);
    if (chosen == null || !mounted || epoch != _sourceEpoch) {
      unawaited(service.releaseDirectory(pick.sessionId));
      return;
    }
    await _applySessionSource(pick, chosen);
  }

  /// 把会话快照作为来源：记录相对位置与 HTML 摘要，再预览。
  Future<void> _applySessionSource(
    FlomoDirectoryPick pick,
    File htmlFile,
  ) async {
    String digest;
    // 摘要要读暂存里的 HTML：读完之前这个新会话不能被释放。
    _beginSourceUse();
    try {
      digest = await _digestFile(htmlFile.path);
    } on Object catch (error) {
      unawaited(_releaseSession(pick.sessionId));
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.flomoDirectoryReadFailed}: ${_describeError(error)}',
      );
      return;
    } finally {
      _endSourceUse();
    }
    if (!mounted) {
      unawaited(_releaseSession(pick.sessionId));
      return;
    }

    final previousSession = _sessionId;
    _previewToken += 1;
    setState(() {
      _sessionId = pick.sessionId;
      _sessionRootPath = pick.localRootPath;
      _sourceRelativePath = path.relative(
        htmlFile.path,
        from: pick.localRootPath,
      );
      _sourceHtmlDigest = digest;
      _sourcePath = htmlFile.path;
      _sourceFileName = path.basename(htmlFile.path);
      _isCacheCopy = false;
      _plan = null;
      _summary = null;
      _prepareError = null;
      _isPreparing = false;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });
    if (previousSession != null && previousSession != pick.sessionId) {
      unawaited(_releaseSession(previousSession));
    }
    await _runPreview();
  }

  /// 目录类失败按类别给反馈：取消不提示，其余说清楚下一步。
  Future<void> _handleDirectoryFailure(FlomoDirectoryException error) async {
    switch (error.failure) {
      case FlomoDirectoryFailure.notFoundHtml:
        await _showHtmlNotFoundDialog();
        return;
      case FlomoDirectoryFailure.permission:
        SnackBarUtils.showError(context, _l10n.flomoDirectoryPermissionLost);
        return;
      case FlomoDirectoryFailure.busy:
        SnackBarUtils.showInfo(context, _l10n.flomoDirectoryBusy);
        return;
      case FlomoDirectoryFailure.unavailable:
        SnackBarUtils.showError(context, _l10n.flomoDirectoryUnavailable);
        return;
      case FlomoDirectoryFailure.session:
      case FlomoDirectoryFailure.read:
        SnackBarUtils.showError(
          context,
          '${_l10n.flomoDirectoryReadFailed}: ${error.message}',
        );
        return;
    }
  }

  /// 标记一个操作开始读取来源快照。
  void _beginSourceUse() {
    _sourceUsers += 1;
  }

  /// 操作结束。最后一个使用者退出时才真正删除延后释放的会话。
  void _endSourceUse() {
    if (_sourceUsers > 0) {
      _sourceUsers -= 1;
    }
    if (_sourceUsers == 0) {
      _drainPendingSessionReleases();
    }
  }

  /// 释放一个会话；失败不打扰用户，原生端下次启动会清理残留。
  ///
  /// 还有操作在读快照时只登记，等最后一个使用者结束再删：换源、清空来源和
  /// 页面销毁都可能发生在预览或提交途中，提前删除会让在途操作读到空文件。
  Future<void> _releaseSession(String? sessionId) async {
    if (sessionId == null) {
      return;
    }
    if (_sourceUsers > 0) {
      _pendingSessionReleases.add(sessionId);
      return;
    }
    await _releaseSessionNow(sessionId);
  }

  void _drainPendingSessionReleases() {
    if (_sourceUsers > 0 || _pendingSessionReleases.isEmpty) {
      return;
    }
    final pending = List<String>.of(_pendingSessionReleases);
    _pendingSessionReleases.clear();
    for (final sessionId in pending) {
      // 当前来源仍在使用，不能因为别的操作结束就把它删掉。
      if (sessionId == _sessionId) {
        continue;
      }
      unawaited(_releaseSessionNow(sessionId));
    }
  }

  Future<void> _releaseSessionNow(String sessionId) async {
    try {
      await _directoryService.releaseDirectory(sessionId);
    } on Object catch (error) {
      debugPrint('释放 flomo 来源会话失败: $error');
    }
  }

  static Future<String> _digestFile(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    return sha256.convert(bytes).toString();
  }

  Future<void> _selectHtmlFile() async {
    if (_isImporting || _isStagingSource) {
      return;
    }
    String? picked;
    try {
      picked = await _pickHtmlPath();
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.selectFileFailed}: ${_describeError(error)}',
      );
      return;
    }
    if (picked == null || !mounted) {
      return;
    }
    final file = File(picked);
    if (!file.existsSync()) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(context, _l10n.fileNotExist);
      return;
    }
    final cacheCopy = await _looksLikeCacheCopy(picked);
    if (!mounted) {
      return;
    }
    await _applySource(picked, cacheCopy: cacheCopy);
  }

  Future<String?> _pickHtmlPath() async {
    final picker = widget.pickHtmlFile;
    if (picker != null) {
      return picker();
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: <String>['html', 'htm'],
    );
    if (result == null || result.files.isEmpty) {
      return null;
    }
    return result.files.first.path;
  }

  Future<String?> _pickDirectoryPath() async {
    final picker = widget.pickExportDirectory;
    if (picker != null) {
      return picker();
    }
    return FilePicker.platform.getDirectoryPath();
  }

  /// 递归收集目录里的 HTML。
  ///
  /// 用同步遍历：导出目录通常只有几百个文件，同步列目录能把「选完目录立刻
  /// 预览」的状态收敛在一帧内，避免异步链被打断后留下过期的准备态。
  List<File> _scanHtmlFiles(Directory directory) {
    final entities = directory.listSync(recursive: true, followLinks: false);
    final htmlFiles = entities
        .whereType<File>()
        .where((file) => _isHtmlPath(file.path))
        .toList();
    htmlFiles.sort(
      (a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()),
    );
    return htmlFiles;
  }

  Future<File?> _chooseHtmlFile(List<File> htmlFiles, {required String root}) {
    if (htmlFiles.length == 1) {
      return Future<File?>.value(htmlFiles.first);
    }
    final l10n = _l10n;
    return showDialog<File>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.flomoChooseHtmlTitle),
        content: SizedBox(
          width: double.maxFinite,
          height: (htmlFiles.length * 56.0).clamp(112.0, 360.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                _format(l10n.flomoChooseHtmlMessage, <String, String>{
                  'count': '${htmlFiles.length}',
                }),
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView.builder(
                  itemCount: htmlFiles.length,
                  itemBuilder: (context, index) {
                    final file = htmlFiles[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.insert_drive_file, size: 20),
                      title: Text(
                        path.relative(file.path, from: root),
                        style: const TextStyle(fontSize: 14),
                      ),
                      onTap: () => Navigator.of(dialogContext).pop(file),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }

  Future<void> _showHtmlNotFoundDialog() async {
    final l10n = _l10n;
    final selectFile = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.htmlFileNotFoundTitle),
        content: Text(l10n.htmlFileNotFoundMessage),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.selectHtmlFile),
          ),
        ],
      ),
    );
    if (mounted && (selectFile ?? false)) {
      await _selectHtmlFile();
    }
  }

  Future<bool> _looksLikeCacheCopy(String filePath) async {
    final resolver = widget.resolveCacheRoot;
    String? cacheRoot;
    if (resolver != null) {
      cacheRoot = await resolver();
    } else {
      try {
        cacheRoot = (await getTemporaryDirectory()).path;
      } on Object {
        cacheRoot = null;
      }
    }
    if (cacheRoot == null || cacheRoot.isEmpty) {
      return false;
    }
    return path.isWithin(cacheRoot, filePath);
  }

  Future<void> _startImport() async {
    if (_isImporting || _isPreparing || _isStagingSource) {
      return;
    }
    final plan = _plan;
    if (plan == null) {
      SnackBarUtils.showError(context, _l10n.flomoPreviewFirst);
      return;
    }

    setState(() {
      _isImporting = true;
      _summary = null;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });
    try {
      var skipped = <String>{};
      var importAll = false;
      switch (_duplicateMode) {
        case DuplicateHandleMode.autoSkip:
          skipped = plan.duplicates.map((item) => item.sourceKey).toSet();
          break;
        case DuplicateHandleMode.importAll:
          importAll = true;
          break;
        case DuplicateHandleMode.askMe:
          if (plan.duplicates.isNotEmpty) {
            final decision = await _askDuplicates(plan);
            if (!mounted) {
              return;
            }
            if (decision == null) {
              SnackBarUtils.showInfo(context, _l10n.flomoImportCancelled);
              return;
            }
            skipped = decision;
          }
          break;
      }
      await _commitPlan(
        _SubmitScope(
          plan: plan,
          skippedSourceKeys: skipped,
          importAll: importAll,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  Future<void> _retryImport() async {
    if (_isImporting || _isStagingSource) {
      return;
    }
    final target = _retryTarget;
    final plan = _plan;
    if (target == null || plan == null) {
      return;
    }
    // 会话来源：先从原授权树刷新快照。原目录可能刚补了图，但用户也可能改过
    // HTML——内容变了就不再自动重试，避免把新内容混进旧计划的失败记录里。
    var htmlPath = plan.htmlPath;
    if (_sessionId != null && _sourceRelativePath != null) {
      final refreshed = await _refreshSnapshotForRetry();
      if (refreshed == null) {
        return;
      }
      htmlPath = refreshed;
    }
    // 只把仍可确认失败的记录交给服务：已写入的记录不进计划，服务就不会为它们
    // 再生成 UUID。来源、选项、导入范围沿用上一次。
    final narrowed = _narrowPlan(
      plan,
      target.sourceKeys,
      htmlPath: htmlPath,
    );
    if (narrowed.drafts.isEmpty) {
      return;
    }
    setState(() {
      _isImporting = true;
      _summary = null;
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = null;
    });
    try {
      await _commitPlan(
        _SubmitScope(
          plan: narrowed,
          skippedSourceKeys: const <String>{},
          importAll: target.importAll,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  /// 从原授权树刷新快照，并把来源切到新根目录。
  ///
  /// 返回刷新后同一份 HTML 的路径；返回 null 表示已给出提示、本次不能提交。
  /// 内容摘要与首次预览不同时停在这里：同一份计划的 sourceKey 是按旧正文算的，
  /// 继续提交只会写进用户没确认过的内容。
  Future<String?> _refreshSnapshotForRetry() async {
    final sessionId = _sessionId;
    final relative = _sourceRelativePath;
    if (sessionId == null || relative == null) {
      return null;
    }
    setState(() {
      _isStagingSource = true;
      _retryBlockMessage = null;
    });
    // 刷新会重建快照并重读 HTML：这期间不能让别人把会话删掉。
    _beginSourceUse();
    try {
      final refreshed = await _directoryService.refreshDirectory(sessionId);
      final htmlFile = File(path.join(refreshed.localRootPath, relative));
      if (!await htmlFile.exists()) {
        if (!mounted) {
          return null;
        }
        _stopRetryWith(_l10n.flomoRetryHtmlMissing);
        unawaited(_releaseSession(refreshed.sessionId));
        return null;
      }
      final digest = await _digestFile(htmlFile.path);
      if (digest != _sourceHtmlDigest) {
        if (!mounted) {
          return null;
        }
        _stopRetryWith(_l10n.flomoRetryHtmlChanged);
        return null;
      }
      if (!mounted) {
        return null;
      }
      final previousRoot = _sessionRootPath;
      setState(() {
        _sessionRootPath = refreshed.localRootPath;
        _sourcePath = htmlFile.path;
      });
      // 原生端刷新成功后会删旧快照；同路径替换（测试替身）时不需要额外动作。
      if (previousRoot != null && previousRoot != refreshed.localRootPath) {
        debugPrint('来源快照已刷新: $previousRoot -> ${refreshed.localRootPath}');
      }
      return htmlFile.path;
    } on FlomoDirectoryException catch (error) {
      if (!mounted) {
        return null;
      }
      switch (error.failure) {
        case FlomoDirectoryFailure.permission:
        case FlomoDirectoryFailure.session:
          _stopRetryWith(_l10n.flomoDirectoryPermissionLost);
          return null;
        default:
          SnackBarUtils.showError(
            context,
            '${_l10n.flomoRetryRefreshFailed}: ${error.message}',
          );
          return null;
      }
    } on Object catch (error) {
      if (!mounted) {
        return null;
      }
      SnackBarUtils.showError(
        context,
        '${_l10n.flomoRetryRefreshFailed}: ${_describeError(error)}',
      );
      return null;
    } finally {
      if (mounted) {
        setState(() {
          _isStagingSource = false;
        });
      }
      _endSourceUse();
    }
  }

  /// 停止自动重试：隐藏重试入口并留下原因，用户需要重新预览。
  void _stopRetryWith(String message) {
    setState(() {
      _retryTarget = null;
      _retryBlocked = false;
      _retryBlockMessage = message;
    });
  }

  /// 按 [keys] 收窄计划，保留来源、选项与同一份解析结果。
  ///
  /// [htmlPath] 用于把重试计划指向刷新后的快照，草稿仍只取失败记录。
  FlomoImportPlan _narrowPlan(
    FlomoImportPlan plan,
    Set<String> keys, {
    String? htmlPath,
  }) {
    return FlomoImportPlan(
      planId: plan.planId,
      drafts:
          plan.drafts.where((draft) => keys.contains(draft.sourceKey)).toList(),
      duplicates: plan.duplicates
          .where((duplicate) => keys.contains(duplicate.sourceKey))
          .toList(),
      warnings: plan.warnings,
      options: plan.options,
      htmlPath: htmlPath ?? plan.htmlPath,
    );
  }

  Future<void> _commitPlan(_SubmitScope scope) async {
    final commit = widget.commit ??
        (
          FlomoImportPlan plan, {
          required Set<String> skippedSourceKeys,
          required bool importAll,
        }) =>
            _service.commit(
              plan: plan,
              skippedSourceKeys: skippedSourceKeys,
              importAll: importAll,
            );

    try {
      // commit 要读来源附件：这段时间快照必须保持可读，页面销毁也不例外。
      _beginSourceUse();
      final summary = await commit(
        scope.plan,
        skippedSourceKeys: scope.skippedSourceKeys,
        importAll: scope.importAll,
      );
      if (!mounted) {
        return;
      }
      final target = _resolveRetryTarget(summary, scope);
      setState(() {
        _summary = summary;
        _retryTarget = target;
        _retryBlocked = _isRetryBlocked(summary, target);
        _retryBlockMessage = null;
      });
      // 只有真正写入了笔记才刷新首页与记历史：全部重复时不动列表、不产生记录。
      // 重试计划已排除上轮成功的记录，这里记的是本次实际写入数。
      if (summary.importedNotes > 0) {
        await _recordCommittedNotes(summary.importedNotes);
      }
    } on Object catch (error) {
      if (!mounted) {
        return;
      }
      // 整批抛错说明一条都没落地：允许重试本次尝试的全部记录。
      setState(() {
        _summary = FlomoImportSummary.failed(
          warnings: <FlomoImportIssue>[FlomoImportIssue(_describeError(error))],
        );
        _retryTarget = scope.attemptedKeys.isEmpty
            ? null
            : _RetryTarget(
                sourceKeys: scope.attemptedKeys,
                importAll: scope.importAll,
              );
        _retryBlocked = false;
        _retryBlockMessage = null;
      });
    } finally {
      _endSourceUse();
    }
  }

  /// 从一次提交结果里算出下一次能安全重试的范围。
  ///
  /// 逐条失败靠 [FlomoImportSummary.warnings] 里的 sourceKey 确认：只有失败条数
  /// 与带 key 的失败记录一一对应时，才算范围明确。范围明确就只重试这些记录；
  /// 一条都没写入（整体回滚）时重试本次全部尝试；已经写入了笔记却对不上号，
  /// 就不再提供重试，避免整批重交产生重复。
  _RetryTarget? _resolveRetryTarget(
    FlomoImportSummary summary,
    _SubmitScope scope,
  ) {
    if (summary.failedNotes <= 0 &&
        summary.outcome != FlomoImportOutcome.failed) {
      return null;
    }
    final attempted = scope.attemptedKeys;
    if (attempted.isEmpty) {
      return null;
    }
    final failedKeys = <String>{
      for (final issue in summary.warnings)
        if (issue.sourceKey != null && attempted.contains(issue.sourceKey))
          issue.sourceKey!,
    };
    if (failedKeys.isNotEmpty && failedKeys.length == summary.failedNotes) {
      return _RetryTarget(
        sourceKeys: failedKeys,
        importAll: scope.importAll,
      );
    }
    if (summary.importedNotes == 0) {
      return _RetryTarget(sourceKeys: attempted, importAll: scope.importAll);
    }
    return null;
  }

  /// 已经部分写入、又无法确认失败范围：不能整批重交。
  bool _isRetryBlocked(FlomoImportSummary summary, _RetryTarget? target) =>
      target == null &&
      summary.importedNotes > 0 &&
      (summary.failedNotes > 0 || summary.outcome == FlomoImportOutcome.failed);

  Future<void> _recordCommittedNotes(int importedNotes) async {
    try {
      await _writeImportHistory(importedNotes);
    } on Object catch (error) {
      debugPrint('保存 flomo 导入历史失败: $error');
    }
    if (!mounted) {
      return;
    }
    try {
      final provider = Provider.of<AppProvider>(context, listen: false);
      await provider.refreshLoadedNotesWindow();
    } on Object catch (error) {
      debugPrint('刷新 flomo 导入结果失败: $error');
    }
  }

  Future<void> _writeImportHistory(int importedNotes) {
    final writer = widget.saveImportHistory;
    if (writer != null) {
      return writer(
        _sourceFileName ?? 'flomo_export.html',
        importedNotes,
        'Flomo HTML',
      );
    }
    return _preferencesService.saveImportHistory(
      _sourceFileName ?? 'flomo_export.html',
      importedNotes,
      'Flomo HTML',
    );
  }

  Future<Set<String>?> _askDuplicates(FlomoImportPlan plan) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    return showDialog<Set<String>>(
      context: context,
      builder: (dialogContext) =>
          _DuplicateConfirmDialog(plan: plan, isDarkMode: isDarkMode),
    );
  }

  bool _isAllDuplicates(FlomoImportSummary summary) =>
      summary.importedNotes == 0 &&
      summary.failedNotes == 0 &&
      summary.skippedDuplicates > 0;
}

/// 一次实际提交的范围：计划 + 重复决策。
///
/// 重试时计划会被收窄，[skippedSourceKeys] 与 [importAll] 仍表达用户的原始决定，
/// [attemptedKeys] 因此始终等于「这一轮真的交给服务的记录」。
class _SubmitScope {
  const _SubmitScope({
    required this.plan,
    required this.skippedSourceKeys,
    required this.importAll,
  });

  final FlomoImportPlan plan;
  final Set<String> skippedSourceKeys;
  final bool importAll;

  Set<String> get attemptedKeys => <String>{
        for (final draft in plan.drafts)
          if (!skippedSourceKeys.contains(draft.sourceKey)) draft.sourceKey,
      };
}

/// 下一次允许重试的记录范围。
class _RetryTarget {
  const _RetryTarget({required this.sourceKeys, required this.importAll});

  final Set<String> sourceKeys;

  /// 沿用上一次的「全部导入」决定，避免把已选择导入的重复记录降级为跳过。
  final bool importAll;
}

/// 重复笔记确认对话框。
///
/// 默认全部勾选为「导入」，取消勾选的按 [FlomoDuplicateCandidate.sourceKey]
/// 组成跳过集合返回；直接关闭对话框返回 null，表示本次不导入。
class _DuplicateConfirmDialog extends StatefulWidget {
  const _DuplicateConfirmDialog({required this.plan, required this.isDarkMode});

  final FlomoImportPlan plan;
  final bool isDarkMode;

  @override
  State<_DuplicateConfirmDialog> createState() =>
      _DuplicateConfirmDialogState();
}

class _DuplicateConfirmDialogState extends State<_DuplicateConfirmDialog> {
  final Set<String> _selected = <String>{};
  late final Map<String, FlomoImportDraft> _draftsByKey;

  @override
  void initState() {
    super.initState();
    _draftsByKey = <String, FlomoImportDraft>{
      for (final draft in widget.plan.drafts) draft.sourceKey: draft,
    };
    for (final candidate in widget.plan.duplicates) {
      _selected.add(candidate.sourceKey);
    }
  }

  AppLocalizationsSimple get _l10n =>
      AppLocalizationsSimple.of(context) ??
      AppLocalizationsSimple(const Locale('zh'));

  Set<String> get _skippedKeys => widget.plan.duplicates
      .map((candidate) => candidate.sourceKey)
      .where((key) => !_selected.contains(key))
      .toSet();

  @override
  Widget build(BuildContext context) {
    final duplicates = widget.plan.duplicates;
    final exactCount = duplicates
        .where((item) => item.kind == FlomoDuplicateKind.exact)
        .length;
    final contentOnlyCount = duplicates.length - exactCount;
    final allSelected = _selected.length == duplicates.length;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 40),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: widget.isDarkMode
                  ? AppTheme.primaryColor.withValues(alpha: 0.1)
                  : Colors.orange.shade50,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.orange.shade700,
                  size: 28,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _l10n.flomoDuplicatesTitle,
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _format(_l10n.flomoDuplicatesCount, <String, String>{
                          'count': '${duplicates.length}',
                          'exact': '$exactCount',
                          'same': '$contentOnlyCount',
                        }),
                        style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Row(
              children: <Widget>[
                Icon(Icons.info_outline, size: 16, color: Colors.blue[700]),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _l10n.flomoDuplicateHint,
                    style: TextStyle(fontSize: 13, color: Colors.grey[600]),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: CheckboxListTile(
              value: allSelected,
              onChanged: (value) {
                setState(() {
                  _selected.clear();
                  if (value ?? false) {
                    for (final candidate in duplicates) {
                      _selected.add(candidate.sourceKey);
                    }
                  }
                });
              },
              title: Text(
                allSelected ? _l10n.flomoDeselectAll : _l10n.flomoSelectAll,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              controlAffinity: ListTileControlAffinity.leading,
              activeColor: AppTheme.primaryColor,
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: duplicates.length,
              separatorBuilder: (context, index) =>
                  const Divider(height: 1, indent: 60),
              itemBuilder: (context, index) {
                final candidate = duplicates[index];
                final draft = _draftsByKey[candidate.sourceKey];
                final createdAt = draft?.createdAt;
                final content = draft?.content.trim() ?? '';
                final preview = content.isEmpty
                    ? _l10n.flomoImageOnlyDraft
                    : content.length > 30
                        ? '${content.substring(0, 30)}...'
                        : content;
                final isExact = candidate.kind == FlomoDuplicateKind.exact;

                return CheckboxListTile(
                  value: _selected.contains(candidate.sourceKey),
                  onChanged: (value) {
                    setState(() {
                      if (value ?? false) {
                        _selected.add(candidate.sourceKey);
                      } else {
                        _selected.remove(candidate.sourceKey);
                      }
                    });
                  },
                  controlAffinity: ListTileControlAffinity.leading,
                  activeColor: AppTheme.primaryColor,
                  title: Row(
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: isExact
                              ? Colors.red.shade100
                              : Colors.orange.shade100,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          isExact ? _l10n.exactMatch : _l10n.contentOnly,
                          style: TextStyle(
                            fontSize: 11,
                            color: isExact
                                ? Colors.red.shade700
                                : Colors.orange.shade700,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          preview,
                          style: const TextStyle(fontSize: 14),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  subtitle: createdAt == null
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${_l10n.toImport}: '
                            '${DateFormat('yyyy-MM-dd HH:mm').format(createdAt)}',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[600],
                            ),
                          ),
                        ),
                );
              },
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      Navigator.of(context).pop(
                        Set<String>.of(
                          duplicates.map((item) => item.sourceKey),
                        ),
                      );
                    },
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    child: Text(_l10n.skipAll),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(context).pop(_skippedKeys),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryColor,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    child: Text(
                      _selected.isEmpty
                          ? _l10n.confirm
                          : _format(_l10n.flomoImportSelected, <String, String>{
                              'count': '${_selected.length}',
                            }),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

bool _isHtmlPath(String filePath) {
  final lower = filePath.toLowerCase();
  return lower.endsWith('.html') || lower.endsWith('.htm');
}

String _format(String template, Map<String, String> values) {
  var result = template;
  values.forEach((key, value) {
    result = result.replaceAll('{$key}', value);
  });
  return result;
}

String _describeError(Object error) {
  final text = error.toString();
  const prefix = 'Exception: ';
  if (text.startsWith(prefix)) {
    return text.substring(prefix.length);
  }
  return text;
}
