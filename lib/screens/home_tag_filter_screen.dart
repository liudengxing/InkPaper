import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/utils/home_tag_filter.dart';
import 'package:inkpaper/utils/tag_input_helper.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 首页标签屏蔽的选择页。
///
/// 交互对齐随机回顾那套：**选择即保存**，没有「完成」按钮。屏蔽是个反复
/// 微调的动作，让人先勾一堆再点保存，中途退出还会怀疑到底存没存。
class HomeTagFilterScreen extends StatefulWidget {
  const HomeTagFilterScreen({super.key});

  @override
  State<HomeTagFilterScreen> createState() => _HomeTagFilterScreenState();
}

/// 一个标签在列表里的样子：名字、用了多少条笔记。
typedef _TagEntry = ({String tag, int count});

class _HomeTagFilterScreenState extends State<HomeTagFilterScreen> {
  final TextEditingController _searchController = TextEditingController();
  bool _loading = true;
  List<_TagEntry> _tags = const <_TagEntry>[];
  String _query = '';

  @override
  void initState() {
    super.initState();
    _loadTags();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  /// 标签清单必须查全库。
  ///
  /// 首页的 `appProvider.notes` 只是 50 条一页的缓存，用它统计出来的标签
  /// 只覆盖最近那批，用户想屏蔽一个去年的标签会发现列表里根本没有。
  Future<void> _loadTags() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    var notes = const <Note>[];
    try {
      notes = await provider.databaseService.getNotes();
    } on Object catch (error) {
      debugPrint('HomeTagFilterScreen: 读取笔记失败: $error');
    }

    final counts = <String, int>{};
    final usage = <TagUsageEntry>[];
    for (final note in notes) {
      final tags = collectNoteTags(note);
      if (tags.isEmpty) {
        continue;
      }
      usage.add((tags: tags.toList(), updatedAt: note.updatedAt));
      for (final tag in tags) {
        counts[tag] = (counts[tag] ?? 0) + 1;
      }
    }

    final ranked = <_TagEntry>[
      for (final tag in rankTagsByUsage(notes: usage))
        (tag: tag, count: counts[tag] ?? 0),
    ];

    if (!mounted) {
      return;
    }
    setState(() {
      _tags = ranked;
      _loading = false;
    });
  }

  String? _blockingParent(String tag, Set<String> hidden) =>
      hidden.where((blocked) => tag.startsWith('$blocked/')).firstOrNull;

  Future<void> _toggleTag(String tag) async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    if (_blockingParent(tag, provider.hiddenHomeTags) != null) {
      return;
    }
    final next = Set<String>.from(provider.hiddenHomeTags);
    if (!next.remove(tag)) {
      next.add(tag);
    }
    await provider.setHomeHiddenTags(next);
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _clearAll() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    if (!provider.hasHiddenHomeTags) {
      return;
    }
    await provider.setHomeHiddenTags(const <String>[]);
    if (mounted) {
      setState(() {});
    }
  }

  String _inheritedMessage(String blockingParent) {
    final l10n = AppLocalizationsSimple.of(context) ??
        AppLocalizationsSimple(Localizations.localeOf(context));
    return l10n.homeTagFilterInherited(blockingParent);
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);

    // 已屏蔽但库里已经删干净的标签也要留在列表里，否则用户永远取消不掉。
    final hidden = provider.hiddenHomeTags;
    final hiddenNotListed = hidden
        .where((tag) => !_tags.any((entry) => entry.tag == tag))
        .toList()
      ..sort();
    final all = <_TagEntry>[
      ..._tags,
      for (final tag in hiddenNotListed) (tag: tag, count: 0),
    ];
    final query = _query.trim().toLowerCase();
    final visible = query.isEmpty
        ? all
        : all
            .where((entry) => entry.tag.toLowerCase().contains(query))
            .toList();

    return SettingsScaffold(
      title: '首页标签屏蔽',
      children: [
        const SettingsInfo(
          '被屏蔽标签的笔记不会出现在首页信息流。搜索、标签页、AI 洞察和随机回顾不受影响。',
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SettingsField(
            label: '搜索标签',
            controller: _searchController,
            hint: '输入标签名，筛选下面的列表',
            prefixGlyph: SettingsGlyph.filter,
            suffix: _query.isEmpty
                ? null
                : IconButton(
                    icon: SettingsIcon(
                      SettingsGlyph.close,
                      size: 18,
                      color: SettingsPalette.icon(context),
                    ),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  ),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        SettingsSection(
          children: [
            SettingsRow(
              glyph: SettingsGlyph.filter,
              title: hidden.isEmpty ? '未屏蔽任何标签' : '已屏蔽 ${hidden.length} 个标签',
              trailing: hidden.isEmpty
                  ? null
                  : TextButton(
                      onPressed: _clearAll,
                      style: TextButton.styleFrom(
                        minimumSize: Size.zero,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        '全部取消',
                        style: TextStyle(
                          fontSize: 13,
                          color: SettingsPalette.accent(context),
                        ),
                      ),
                    ),
            ),
          ],
        ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.only(top: 120),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (visible.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 96),
            child: _buildEmptyState(),
          )
        else
          SettingsSection(
            children: [
              for (final entry in visible)
                _buildTagRow(
                  entry: entry,
                  selected: hidden.contains(entry.tag),
                  blockingParent: _blockingParent(entry.tag, hidden),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildTagRow({
    required _TagEntry entry,
    required bool selected,
    required String? blockingParent,
  }) {
    return SettingsRow(
      glyph: blockingParent != null ? SettingsGlyph.lock : SettingsGlyph.tag,
      title: '#${entry.tag}',
      subtitle:
          blockingParent == null ? null : _inheritedMessage(blockingParent),
      showChevron: false,
      onTap: blockingParent == null ? () => _toggleTag(entry.tag) : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${entry.count} 条',
            style: TextStyle(
              fontSize: 12.5,
              color: SettingsPalette.value(context),
            ),
          ),
          if (blockingParent == null) ...[
            const SizedBox(width: 4),
            SettingsSwitch(
              value: selected,
              onChanged: (_) => _toggleTag(entry.tag),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final searching = _query.trim().isNotEmpty;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsIcon(
            SettingsGlyph.tag,
            size: 44,
            color: SettingsPalette.chevron(context),
          ),
          const SizedBox(height: 14),
          Text(
            searching ? '没有匹配的标签' : '还没有任何标签',
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w500,
              color: SettingsPalette.subtitle(context),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            searching ? '换个关键词试试' : '笔记里带上 #标签 之后会出现在这里',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: SettingsPalette.chevron(context),
            ),
          ),
        ],
      ),
    );
  }
}
