import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/weread_api_service.dart';
import 'package:inkpaper/services/weread_sync_service.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// 微信读书笔记同步（实验室）
///
/// 把微信读书里的划线与想法增量拉到 InkPaper：一条划线一条笔记，id 由
/// bookmarkId 确定性生成，重复同步不会产生副本。
class WeReadSyncScreen extends StatefulWidget {
  const WeReadSyncScreen({super.key});

  @override
  State<WeReadSyncScreen> createState() => _WeReadSyncScreenState();
}

class _WeReadSyncScreenState extends State<WeReadSyncScreen> {
  static const String _apiKeyHelpUrl = 'https://weread.qq.com/r/weread-skills';

  final WeReadSyncService _service = WeReadSyncService();
  final TextEditingController _apiKeyController = TextEditingController();
  final Logger _logger = const Logger('WeReadSyncScreen');

  bool _loading = true;
  bool _keyConfigured = false;
  bool _verifying = false;
  bool _syncing = false;
  bool _autoSync = true;
  bool _syncHighlights = true;
  bool _syncReviews = true;
  bool _syncFinished = true;
  bool _periodReview = true;

  String? _keyError;
  String? _keySuccess;
  DateTime? _lastSyncAt;
  int _trackedBooks = 0;
  int _lastImported = 0;
  int _lastFinished = 0;

  WeReadSyncProgress? _progress;
  String? _syncError;

  /// 服务端回包捎的升级提示（非阻塞）：同步照常跑完，只是提醒后续可升级。
  String? _upgradeNotice;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  @override
  void dispose() {
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadState() async {
    final apiKey = await _service.getApiKey();
    final autoSync = await _service.isAutoSyncEnabled();
    final syncHighlights = await _service.isHighlightSyncEnabled();
    final syncReviews = await _service.isReviewSyncEnabled();
    final syncFinished = await _service.isFinishedSyncEnabled();
    final periodReview = await _service.isPeriodReviewEnabled();
    final lastSyncAt = await _service.lastSyncAt();
    final tracked = await _service.trackedBookCount();
    final lastImported = await _service.lastImportedCount();
    final lastFinished = await _service.lastFinishedCount();
    if (!mounted) {
      return;
    }
    setState(() {
      _keyConfigured = apiKey != null && apiKey.trim().isNotEmpty;
      _apiKeyController.text = apiKey ?? '';
      _autoSync = autoSync;
      _syncHighlights = syncHighlights;
      _syncReviews = syncReviews;
      _syncFinished = syncFinished;
      _periodReview = periodReview;
      _lastSyncAt = lastSyncAt;
      _trackedBooks = tracked;
      _lastImported = lastImported;
      _lastFinished = lastFinished;
      _loading = false;
    });
  }

  Future<void> _saveAndVerifyKey() async {
    final key = _apiKeyController.text.trim();
    if (key.isEmpty) {
      setState(() {
        _keyError = '请先填入 API Key';
        _keySuccess = null;
      });
      return;
    }

    setState(() {
      _verifying = true;
      _keyError = null;
      _keySuccess = null;
    });

    try {
      final bookCount = await _service.verifyApiKey(key);
      await _service.saveApiKey(key);
      if (!mounted) {
        return;
      }
      setState(() {
        _keyConfigured = true;
        _keySuccess = bookCount == 0
            ? 'API Key 有效，但微信读书里还没有带笔记的书'
            : 'API Key 有效，检测到 $bookCount 本有笔记的书';
      });
    } on WeReadApiException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _keyError = error.message);
    } on Object catch (error) {
      _logger.warning('校验 API Key 失败', data: {'error': '$error'});
      if (!mounted) {
        return;
      }
      setState(() => _keyError = '校验失败：$error');
    } finally {
      if (mounted) {
        setState(() => _verifying = false);
      }
    }
  }

  Future<void> _runSync() async {
    if (_syncing) {
      return;
    }
    if (!_keyConfigured) {
      setState(() => _keyError = '请先填入并保存 API Key');
      return;
    }
    if (!_syncHighlights && !_syncReviews && !_syncFinished && !_periodReview) {
      _showMessage('所有生成项都关掉了，先在下面打开至少一项');
      return;
    }

    setState(() {
      _syncing = true;
      _syncError = null;
      _upgradeNotice = null;
      _progress = const WeReadSyncProgress(booksDone: 0, booksTotal: 0);
    });

    final provider = context.read<AppProvider>();

    try {
      final result = await _service.sync(
        persist: provider.createImportedNotes,
        onProgress: (progress) {
          if (mounted) {
            setState(() => _progress = progress);
          }
        },
      );
      await _loadState();
      if (!mounted) {
        return;
      }
      final failureHint =
          result.failures.isEmpty ? '' : '，${result.failures.length} 本失败';
      if (result.upgradeNotice != null) {
        setState(() => _upgradeNotice = result.upgradeNotice);
      }
      _showMessage('${result.summary}$failureHint');
    } on WeReadApiException catch (error) {
      if (mounted) {
        setState(() => _syncError = error.message);
      }
    } on Object catch (error) {
      _logger.error('同步失败', error: error);
      if (mounted) {
        setState(() => _syncError = '同步失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _syncing = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _resetSyncState() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重置同步记录？'),
        content: const Text(
          '只会清空「哪本书同步到哪」的进度，已经导入的笔记不会被删除。'
          '下一次同步会重新比对一遍（已存在的笔记不会重复导入）。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('重置'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await _service.resetSyncState();
    await _loadState();
    if (mounted) {
      _showMessage('同步记录已重置');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openApiKeyHelp() async {
    final uri = Uri.parse(_apiKeyHelpUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final accent = SettingsPalette.accent(context);

    return SettingsScaffold(
      title: l10n?.wereadSync ?? '微信读书笔记同步',
      children: _loading
          ? const [
              Padding(
                padding: EdgeInsets.only(top: 120),
                child: Center(child: CircularProgressIndicator()),
              ),
            ]
          : [
              const SettingsInfo(
                '把微信读书里的划线和想法增量拉进来：一条划线一条笔记，带 '
                '#微信读书 与书名标签。同步用确定性 id 去重，重复跑不会产生副本；'
                '你删掉的笔记也不会被下一次同步复活。\n\n'
                '下面每一项都能单独开关，关掉的项同步时不请求、也不生成；重新打开后'
                '会自动补上，已经导入过的不会重复。\n\n'
                '读完的书另外生成一条「读完档案」：封面、读完时间、阅读天数、'
                '累计阅读时长。阅读天数按「开始阅读 → 读完」的自然日跨度算，'
                '所以起止日期会一起写出来。\n\n'
                '实验性功能：走的是微信读书对外开放的接口，可能随时变更或失效；'
                'API Key 只存在本机安全存储，不经过任何第三方服务器。',
              ),
              SettingsSection(
                title: 'API Key',
                divided: false,
                children: [
                  SettingsField(
                    label: 'API Key',
                    controller: _apiKeyController,
                    obscure: true,
                    hint: 'wrk-xxxxxxxx',
                    prefixGlyph: SettingsGlyph.key,
                    helper: _keyConfigured ? '已保存 · 只存在本机安全存储' : '只存在本机安全存储',
                  ),
                  if (_keyError != null) SettingsInfo(_keyError!, danger: true),
                  if (_keySuccess != null) SettingsInfo(_keySuccess!),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: SettingsPrimaryButton(
                            label: '保存并验证',
                            glyph: SettingsGlyph.check,
                            busy: _verifying,
                            onPressed: _verifying ? null : _saveAndVerifyKey,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: SettingsSecondaryButton(
                            label: '如何获取',
                            glyph: SettingsGlyph.link,
                            onPressed: _openApiKeyHelp,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              SettingsSection(
                title: '同步选项',
                children: [
                  SettingsSwitchRow(
                    glyph: SettingsGlyph.clock,
                    title: '开 App 时自动同步',
                    subtitle: '6 小时内不重复请求，只新增不覆盖',
                    value: _autoSync,
                    onChanged: (value) async {
                      setState(() => _autoSync = value);
                      await _service.setAutoSyncEnabled(value);
                    },
                  ),
                  SettingsSwitchRow(
                    glyph: SettingsGlyph.paragraph,
                    title: '同步划线',
                    subtitle: '书里划过的原文，一条划线生成一条笔记',
                    value: _syncHighlights,
                    onChanged: (value) async {
                      setState(() => _syncHighlights = value);
                      await _service.setHighlightSyncEnabled(value);
                    },
                  ),
                  SettingsSwitchRow(
                    glyph: SettingsGlyph.editNote,
                    title: '同步笔记（想法 / 点评）',
                    subtitle: '对划线写的想法、整本书评和章节点评，关掉划线时单独成条',
                    value: _syncReviews,
                    onChanged: (value) async {
                      setState(() => _syncReviews = value);
                      await _service.setReviewSyncEnabled(value);
                    },
                  ),
                  SettingsSwitchRow(
                    glyph: SettingsGlyph.checkCircle,
                    title: '同步阅读完成情况',
                    subtitle: '读完的书生成一条档案笔记：封面、读完时间、阅读天数',
                    value: _syncFinished,
                    onChanged: (value) async {
                      setState(() => _syncFinished = value);
                      await _service.setFinishedSyncEnabled(value);
                    },
                  ),
                  SettingsSwitchRow(
                    glyph: SettingsGlyph.history,
                    title: '同步每周和每月回顾',
                    subtitle: '上一周 / 上个月的阅读情况各生成一条笔记，没读的那期不生成',
                    value: _periodReview,
                    onChanged: (value) async {
                      setState(() => _periodReview = value);
                      await _service.setPeriodReviewEnabled(value);
                    },
                  ),
                ],
              ),
              SettingsSection(
                title: '同步状态',
                children: [
                  SettingsRow(
                    glyph: SettingsGlyph.clock,
                    title: '上次同步',
                    value: _formatLastSync(),
                    showChevron: false,
                  ),
                  SettingsRow(
                    glyph: SettingsGlyph.book,
                    title: '覆盖范围',
                    value: _trackedBooks == 0
                        ? '还没有同步过'
                        : '$_trackedBooks 本书有变更记录',
                    showChevron: false,
                  ),
                  SettingsRow(
                    glyph: SettingsGlyph.download,
                    title: '上次新增',
                    value: _lastImported == 0 && _lastFinished == 0
                        ? '—'
                        : [
                            if (_lastImported > _lastFinished)
                              '${_lastImported - _lastFinished} 条笔记',
                            if (_lastFinished > 0) '$_lastFinished 本读完档案',
                          ].join(' · '),
                    showChevron: false,
                  ),
                  if (_syncing)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: LinearProgressIndicator(
                              value: (_progress?.booksTotal ?? 0) == 0
                                  ? null
                                  : _progress!.ratio,
                              minHeight: 4,
                              backgroundColor: accent.withValues(alpha: 0.12),
                              valueColor: AlwaysStoppedAnimation<Color>(accent),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _progressText(),
                            style: TextStyle(
                              fontSize: 12.5,
                              height: 1.4,
                              color: SettingsPalette.subtitle(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_syncError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: SettingsInfo(_syncError!, danger: true),
                    ),
                  if (_upgradeNotice != null) SettingsInfo(_upgradeNotice!),
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: SettingsPrimaryButton(
                      label: _syncing ? '同步中…' : '立即同步',
                      glyph: SettingsGlyph.download,
                      busy: _syncing,
                      onPressed: _syncing ? null : _runSync,
                    ),
                  ),
                ],
              ),
              SettingsSection(
                children: [
                  SettingsRow(
                    glyph: SettingsGlyph.refresh,
                    title: '重置同步记录',
                    subtitle: '只清空同步进度，已经导入的笔记不会被删除',
                    enabled: !_syncing,
                    onTap: _syncing ? null : _resetSyncState,
                  ),
                ],
              ),
            ],
    );
  }

  String _progressText() {
    final progress = _progress;
    final isFinishedPhase = progress?.phase == WeReadSyncPhase.finished;
    if (progress?.phase == WeReadSyncPhase.periodReview) {
      return '正在整理阅读回顾…';
    }
    if (progress == null || progress.booksTotal == 0) {
      return isFinishedPhase ? '正在读取读完书籍…' : '正在拉取笔记本列表…';
    }
    final title = progress.currentBookTitle;
    final base = '${progress.booksDone}/${progress.booksTotal}';
    final action = isFinishedPhase ? '正在整理读完档案' : '正在处理';
    return title == null || title.isEmpty
        ? '$action $base'
        : '$action $base · 《$title》';
  }

  String _formatLastSync() {
    final last = _lastSyncAt;
    if (last == null) {
      return '从未同步';
    }
    final now = DateTime.now();
    final diff = now.difference(last);
    if (diff.inMinutes < 1) {
      return '刚刚';
    }
    if (diff.inHours < 1) {
      return '${diff.inMinutes} 分钟前';
    }
    if (diff.inDays < 1) {
      return '${diff.inHours} 小时前';
    }
    if (diff.inDays < 30) {
      return '${diff.inDays} 天前';
    }
    String two(int value) => value.toString().padLeft(2, '0');
    return '${last.year}-${two(last.month)}-${two(last.day)} '
        '${two(last.hour)}:${two(last.minute)}';
  }
}
