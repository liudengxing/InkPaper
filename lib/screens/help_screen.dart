import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/utils/responsive_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

class HelpScreen extends StatefulWidget {
  const HelpScreen({super.key, this.showBackButton = false});

  final bool showBackButton;

  @override
  State<HelpScreen> createState() => _HelpScreenState();
}

class _HelpScreenState extends State<HelpScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _categoryScrollController = ScrollController();
  final ScrollController _contentScrollController = ScrollController();
  final List<GlobalKey> _topicKeys =
      List<GlobalKey>.generate(6, (_) => GlobalKey());
  int _selectedIndex = 0;
  bool _isProgrammaticScroll = false;

  List<String> _getCategories(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    return [
      l10n?.gettingStarted ?? '开始使用',
      l10n?.noteFeatures ?? '笔记功能',
      l10n?.tagFeatures ?? '标签功能',
      l10n?.dataSync ?? '数据与备份',
      l10n?.formatEditing ?? '格式编辑',
      l10n?.commonQuestions ?? '常见问题',
    ];
  }

  @override
  void dispose() {
    _contentScrollController.removeListener(_handleContentScroll);
    _categoryScrollController.dispose();
    _contentScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final categories = _getCategories(context);
    final isDesktop = ResponsiveUtils.isDesktop(context);

    String? currentPath;
    try {
      currentPath = GoRouterState.of(context).uri.path;
    } on Object {
      currentPath = '/settings/help';
    }
    final isSubPage = isDesktop && currentPath.contains('/settings/');

    return Scaffold(
      key: _scaffoldKey,
      // 抽屉是 SettingsScaffold 没有的能力：只留一层壳给侧栏，其余版式仍走
      // 纸本目录的 SettingsScaffold。
      drawer: isSubPage ? null : const Sidebar(),
      drawerEdgeDragWidth:
          isSubPage ? null : MediaQuery.of(context).size.width * 0.2,
      body: SettingsScaffold(
        title: AppLocalizationsSimple.of(context)?.helpCenter ?? '帮助中心',
        // 设置里的帮助页保留返回键；顶层 /help 路由过去用汉堡菜单，这里不再显示返回。
        showBack: widget.showBackButton && !isDesktop ? null : false,
        scrollable: false,
        padding: EdgeInsets.zero,
        children: [
          _buildCategoryBar(categories),
          Expanded(child: _buildScrollableHelpContent(categories.length)),
        ],
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _contentScrollController.addListener(_handleContentScroll);
  }

  void _selectCategory(int index) {
    if (_selectedIndex == index) {
      _scrollToTopic(index);
      return;
    }

    setState(() => _selectedIndex = index);
    _scrollSelectedCategoryIntoView(index);
    _scrollToTopic(index);
  }

  void _scrollToTopic(int index) {
    final context = _topicKeys[index].currentContext;
    if (context == null) {
      return;
    }

    _isProgrammaticScroll = true;
    Scrollable.ensureVisible(
      context,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      alignment: 0.02,
    ).whenComplete(() {
      _isProgrammaticScroll = false;
    });
  }

  void _handleContentScroll() {
    if (_isProgrammaticScroll || !_contentScrollController.hasClients) {
      return;
    }

    var activeIndex = _selectedIndex;
    var nearestTop = double.negativeInfinity;
    final activationY =
        MediaQuery.of(context).padding.top + kToolbarHeight + 96;

    for (var i = 0; i < _topicKeys.length; i++) {
      final keyContext = _topicKeys[i].currentContext;
      final renderBox = keyContext?.findRenderObject() as RenderBox?;
      if (renderBox == null) {
        continue;
      }

      final top = renderBox.localToGlobal(Offset.zero).dy;
      if (top <= activationY && top > nearestTop) {
        nearestTop = top;
        activeIndex = i;
      }
    }

    if (activeIndex != _selectedIndex) {
      setState(() => _selectedIndex = activeIndex);
      _scrollSelectedCategoryIntoView(activeIndex);
    }
  }

  void _scrollSelectedCategoryIntoView(int index) {
    if (!_categoryScrollController.hasClients) {
      return;
    }
    final targetOffset = (index * 112.0) - 32;
    _categoryScrollController.animateTo(
      targetOffset.clamp(0, _categoryScrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildCategoryBar(List<String> categories) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      height: 52,
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: colors.onSurface.withValues(alpha: 0.085)),
        ),
      ),
      child: ListView.builder(
        controller: _categoryScrollController,
        scrollDirection: Axis.horizontal,
        itemCount: categories.length,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        itemBuilder: (context, index) => _buildCategoryTab(
          categories[index],
          index,
        ),
      ),
    );
  }

  Widget _buildCategoryTab(String label, int index) {
    final isSelected = _selectedIndex == index;
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      onTap: () => _selectCategory(index),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: isSelected
            ? BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: SettingsPalette.accent(context),
                    width: 2,
                  ),
                ),
              )
            : null,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            color: colors.onSurface.withValues(alpha: isSelected ? 0.92 : 0.55),
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _buildScrollableHelpContent(int categoryCount) =>
      SingleChildScrollView(
        controller: _contentScrollController,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: List.generate(
            categoryCount,
            (index) => KeyedSubtree(
              key: _topicKeys[index],
              child: _buildContent(index),
            ),
          ),
        ),
      );

  Widget _buildContent(int index) {
    switch (index) {
      case 0:
        return _buildHelpTopic(
          glyph: SettingsGlyph.sparkle,
          header: _helpText(
            zh: '开始使用',
            en: 'Getting Started',
          ),
          description: _helpText(
            zh: '快速了解当前版本的真实功能和使用方式',
            en: 'Learn the real capabilities and recommended workflow.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: 'InkPaper 是什么', en: 'What InkPaper Is'),
              content: _gettingStartedOverview(),
            ),
            _HelpSection(
              title: _helpText(zh: '第一次使用', en: 'First-Time Setup'),
              content: _firstTimeUseGuide(),
            ),
          ],
        );
      case 1:
        return _buildHelpTopic(
          glyph: SettingsGlyph.editNote,
          header: _helpText(zh: '笔记功能', en: 'Note Features'),
          description: _helpText(
            zh: '创建、编辑、渲染和查看笔记的实际能力',
            en: 'Create, edit, render, and review notes.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: '创建与编辑', en: 'Create and Edit'),
              content: _noteCreateEditGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '内容展示', en: 'Content Display'),
              content: _noteDisplayGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '搜索与回顾', en: 'Search and Review'),
              content: _searchReviewGuide(),
            ),
          ],
        );
      case 2:
        return _buildHelpTopic(
          glyph: SettingsGlyph.tag,
          header: _helpText(zh: '标签功能', en: 'Tag Features'),
          description: _helpText(
            zh: '用标签组织和筛选笔记',
            en: 'Organize and filter notes with tags.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: '标签格式', en: 'Tag Format'),
              content: _tagFormatGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '标签识别', en: 'Tag Recognition'),
              content: _tagRecognitionGuide(),
            ),
          ],
        );
      case 3:
        return _buildHelpTopic(
          glyph: SettingsGlyph.backup,
          header: _helpText(zh: '数据与备份', en: 'Data and Backup'),
          description: _helpText(
            zh: '笔记存在哪里、怎么备份、怎么换设备',
            en: 'Where notes live, how to back them up, and how to move devices.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: '本机存储', en: 'Local Storage'),
              content: _localStorageGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: 'WebDAV 备份', en: 'WebDAV Backup'),
              content: _webdavBackupGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '导入导出', en: 'Import and Export'),
              content: _importExportGuide(),
            ),
          ],
        );
      case 4:
        return _buildHelpTopic(
          glyph: SettingsGlyph.typeface,
          header: _helpText(zh: '格式编辑', en: 'Formatting'),
          description: _helpText(
            zh: '普通用户用按钮编辑，底层是通用 Markdown',
            en: 'Edit visually while staying compatible with plain Markdown.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: '现在怎么编辑', en: 'How Editing Works'),
              content: _formatEditingGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '常用语法兼容', en: 'Supported Syntax'),
              content: _formatSyntaxGuide(),
            ),
          ],
        );
      case 5:
        return _buildHelpTopic(
          glyph: SettingsGlyph.help,
          header: _helpText(zh: '常见问题', en: 'FAQ'),
          description: _helpText(
            zh: '常见异常和边界说明',
            en: 'Common issues and behavior boundaries.',
          ),
          sections: [
            _HelpSection(
              title: _helpText(zh: '备份与迁移', en: 'Backup and Migration'),
              content: _backupMigrationFaq(),
            ),
            _HelpSection(
              title: _helpText(zh: 'AI 设置', en: 'AI Settings'),
              content: _aiSettingsFaq(),
            ),
            _HelpSection(
              title: _helpText(zh: '检查更新与安装', en: 'Updates and Installation'),
              content: _updateGuide(),
            ),
            _HelpSection(
              title: _helpText(zh: '问题反馈', en: 'Feedback'),
              content: _feedbackFaq(),
            ),
          ],
        );
      default:
        return _buildContent(0);
    }
  }

  bool get _isZh => Localizations.localeOf(context).languageCode == 'zh';

  String _helpText({required String zh, required String en}) => _isZh ? zh : en;

  Widget _buildHelpTopic({
    required SettingsGlyph glyph,
    required String header,
    required String description,
    required List<_HelpSection> sections,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildContentHeader(
            title: header,
            glyph: glyph,
            description: description,
          ),
          for (final section in sections)
            _buildSection(title: section.title, content: section.content),
        ],
      );

  String _gettingStartedOverview() => _helpText(
        zh: '''
InkPaper 是一款本地优先的 Android 笔记应用。笔记、标签、引用都存在你自己的手机上，不依赖任何笔记服务器，日常记笔记不需要联网；需要带走时再导出本地备份或备份到 WebDAV。

### 当前核心能力
- **快速记录**：主页直接创建、编辑、删除和搜索笔记
- **富文本化编辑**：常用样式通过按钮写入，用户不需要记 Markdown 语法
- **本地优先**：笔记保存在本机，日常记录、搜索和整理可以离线
- **图片体验**：支持多图浏览、原图查看、保存图片和单击退出预览
- **标签整理**：支持普通标签和多级标签，侧边栏和标签页可快速筛选
- **数据备份**：支持本地备份与 WebDAV 备份/恢复，图片与视频附件均可选备份
- **回顾和发现**：首页下拉可打开随机漫步和随机回顾，卡片左滑可查看相关笔记
- **AI 辅助**：可配置兼容 OpenAI 格式的服务，用于六视角 AI 洞察和辅助写作
        ''',
        en: '''
InkPaper is a local-first Android note app. Notes, tags, and references live on your own phone without a notes server, and daily note-taking needs no network; when you want to move them, export a local backup or back up to WebDAV.

### Core capabilities
- **Fast capture**: create, edit, delete, and search notes from the home screen
- **Visual formatting**: apply common styles from the toolbar without memorizing Markdown
- **Local-first**: notes live on your device. Write, search, and organize them offline
- **Image experience**: browse multiple images, view originals, save images, and tap once to exit preview
- **Tag organization**: supports normal and nested tags for fast filtering
- **Data backup**: supports local backup and WebDAV backup/restore, with optional image and video attachments
- **Review and discovery**: pull down on Home for Random Walk and Random Review, or swipe left on a card for related notes
- **AI assistance**: use an OpenAI-compatible service for six-lens AI Insight and writing tools
        ''',
      );

  String _firstTimeUseGuide() => _helpText(
        zh: '''
### 推荐流程
1. **创建工作区**：首次启动直接进入主页，没有账号也没有服务器要填
2. **创建笔记**：点击主页“+”或启用“启动进入编辑”快速记录
3. **添加标签**：直接输入 `#标签` 或 `#父标签/子标签`
4. **整理回顾**：标签页、热力图、那年今日和随机回顾都在本地计算
5. **备份数据**：重要资料建议开启 WebDAV 或定期导出本地备份

### 注意
- 数据只在这台手机上：卸载应用、清除数据都会删掉笔记，请先备份
- 媒体文件保存在本机，WebDAV 附件备份范围见「数据与备份」
- 记笔记可以离线使用。从 Memos 导入、WebDAV 备份和在线服务需要网络
        ''',
        en: '''
### Recommended flow
1. **Start a workspace**: the first launch drops you straight on the home screen, with no account or server to configure
2. **Create notes**: tap “+” on the home screen or enable “open editor on launch”
3. **Add tags**: type `#tag` or `#parent/child`
4. **Review**: the tag page, heatmap, on-this-day, and random review are all computed locally
5. **Back up data**: enable WebDAV or export local backups for important notes

### Notes
- Your data lives on this phone only: uninstalling the app or clearing data deletes it, so back up first
- Media files are stored on this device. See Data and Backup for WebDAV attachment options
- You can take notes offline. Memos import, WebDAV backup, and online services require a connection
        ''',
      );

  String _noteCreateEditGuide() => _helpText(
        zh: '''
### 创建新笔记
- 主页右下角“+”按钮快速创建
- 支持工具栏格式化，不要求用户手写 Markdown
- 支持图片、链接、列表、待办、引用等常用格式
- 笔记保存在本机，保存即生效，不需要联网

### 编辑现有笔记
- 点击笔记卡片进入详情页
- 点击编辑按钮进入编辑模式
- 修改完成后点击「完成」
- 编辑时尽量保留用户原有换行、段落和空行

### 删除笔记
- 删除前会弹出确认
- 删除后可在提示里撤销，也可到「设置 → 数据清理 → 最近删除」恢复
        ''',
        en: '''
### Create a note
- Tap “+” on the home screen
- Use toolbar formatting instead of writing Markdown by hand
- Supports images, links, lists, todos, quotes, and common formats
- Notes are saved on this device and take effect immediately; no network needed

### Edit a note
- Tap a note card to open the detail page
- Tap edit to enter editing mode
- Tap Done after making changes
- Existing line breaks, paragraphs, and blank lines are preserved as much as possible

### Delete a note
- A confirmation appears before deletion
- Undo from the deletion message, or restore the note in Settings → Data Cleanup → Recently Deleted
        ''',
      );

  String _noteDisplayGuide() => _helpText(
        zh: '''
### 主页渲染
- 主页按可见内容排版，链接、标签、图片会按渲染结果展示
- 长笔记点「展开」可在卡片内查看全文，也可以点进详情页阅读
- 不会为了排版主动合并用户换行

### 图片查看
- 打开图片后单击背景退出
- 多图可左右滑动切换
- 优先显示原图或可访问的远程资源
- 移动端保存到相册
        ''',
        en: '''
### Home rendering
- The home screen lays out rendered visible content, including links, tags, and images
- Tap Expand on a long note to read the full text in its card, or open the note detail
- User-authored line breaks are not merged for layout convenience

### Image viewer
- Tap the background once to exit
- Swipe horizontally to switch between multiple images
- Original images or accessible remote resources are preferred
- Saved images go to the system photo album
        ''',
      );

  String _searchReviewGuide() => _helpText(
        zh: '''
### 搜索
- 支持按正文关键词搜索
- 支持按标签内容搜索
- 搜索全库，先显示首批结果，向下滚动可加载更多

### 随机漫步与相关笔记
- 在首页顶部下拉，点「随机漫步」，沿笔记关联向前探索，随时可回到上一步
- 可以查看跳转原因、展开卡片正文和查看本次漫步小结
- 在首页卡片上左滑可查看本机相关笔记及推荐理由

### 随机回顾
- 从已有笔记中抽取历史内容
- 适合重新发现旧想法
- 结果优先基于本地数据，不依赖网络
        ''',
        en: '''
### Search
- Search by note text
- Search by tag text
- Search the whole local library, then scroll to load more results

### Random Walk and related notes
- Pull down at the top of Home to open Random Walk. Follow note connections and go back a step anytime
- See why a note was suggested, expand its text, and view a recap of your path
- Swipe left on a home card to see related notes and why they match

### Random review
- Samples historical notes from your library
- Useful for rediscovering old ideas
- Works primarily from local data without relying on the network
        ''',
      );

  String _tagFormatGuide() => _helpText(
        zh: '''
### 基础标签
- 标准格式为：`#标签名`
- 一条笔记可以添加多个标签
- 例如：`#工作`、`#读书笔记`、`#2026目标`

### 多级标签
- 多级标签使用：`#父标签/子标签`
- 例如：`#工作/会议`、`#读书/医学`
- 侧边栏会按层级展示，子标签归属在父标签下
        ''',
        en: '''
### Basic tags
- Standard format: `#tag`
- One note can contain multiple tags
- Examples: `#work`, `#reading`, `#2026Goals`

### Nested tags
- Use `#parent/child` for nested tags
- Examples: `#work/meeting`, `#reading/medicine`
- The sidebar shows nested tags under their parent tags
        ''',
      );

  String _tagRecognitionGuide() => _helpText(
        zh: '''
### 识别规则
- URL 里的 `#` 不会被当作标签
- Markdown 标题里的 `##` 不会被当作标签
- 标签名中不要包含空格

### 使用建议
- 命名保持稳定，避免同义标签过多
- 高频分类用一级标签，细分场景用二级标签
- 定期清理不再使用的标签
        ''',
        en: '''
### Recognition rules
- `#` inside URLs is not treated as a tag
- Markdown heading markers like `##` are not treated as tags
- Avoid spaces inside tag names

### Recommendations
- Keep names stable and avoid too many synonyms
- Use top-level tags for frequent categories and nested tags for specific contexts
- Clean unused tags periodically
        ''',
      );

  String _localStorageGuide() => _helpText(
        zh: '''
### 笔记存在哪里
- 笔记、标签、引用关系都在本机数据库里，卸载应用会一起删掉，请定期备份
- 媒体文件保存在本机，WebDAV 可选备份本地图片和视频
- 删除先进「最近删除」，30 天内可以恢复

### 不需要服务器
- 新建、编辑和删除都会写入本机，日常记录无需连接服务器
- 「从 Memos 导入」使用一次性只读会话，迁移后笔记留在本机
- WebDAV、Notion、微信读书和 AI 等在线功能按各自设置联网，正文里的远程资源也需要网络
        ''',
        en: '''
### Where notes live
- Notes, tags, and references live in the local database; uninstalling the app deletes them, so back up regularly
- Media files are stored on this device. WebDAV can optionally back up local images and videos
- Deleted notes can be restored from Recently Deleted within 30 days

### No server required
- Creating, editing, and deleting notes works on this device without a server
- Import from Memos uses a one-time, read-only session. Imported notes stay on your device
- WebDAV, Notion, WeRead, and AI connect according to their settings. Remote resources in notes also need a connection
        ''',
      );

  String _webdavBackupGuide() => _helpText(
        zh: '''
### 能做什么
- **立即备份**：单向上传本地笔记到 WebDAV
- **从 WebDAV 恢复**：下载云端备份并合并到本地
- **附件**：可选备份本地图片和视频，包括已有本地副本的旧版附件
- **自动备份**：可选择每次启动或定时备份

### 注意
- WebDAV 是备份/恢复，不是实时双向协作
- 恢复是合并而不是替换：本地独有的笔记保留，两边都有的笔记取较新版本；恢复前应用会先在 WebDAV emergency 目录保存一份本地应急快照
- 开启附件备份后，已有可用本地副本且成功打包的附件，恢复后可离线使用。正文里的普通外链仍需联网
        ''',
        en: '''
### What it does
- **Backup now**: one-way upload of local notes to WebDAV
- **Restore from WebDAV**: downloads the cloud backup and merges it into local notes
- **Attachments**: optionally backs up local images and videos, including legacy attachments with a local copy
- **Automatic backup**: run on app launch or at scheduled intervals

### Notes
- WebDAV is backup/restore, not real-time two-way collaboration
- Restore merges into local notes instead of replacing them: local-only notes are kept and notes on both sides keep the newer version; the app first saves a local emergency snapshot under the WebDAV emergency folder
- When attachment backup is enabled, attachments with a usable local copy that were included in the backup work offline after restore. Ordinary external links still require a connection
        ''',
      );

  String _importExportGuide() => _helpText(
        zh: '''
### 当前入口
- 本地备份与恢复
- Flomo 数据导入
- 微信读书笔记同步，可将划线和想法增量导入本机
- 从 Memos 导入（一次性迁移旧笔记）
- WebDAV 备份与恢复

### 从 Memos 导入
- 需要服务器地址和访问令牌，令牌只用于这次导入，不会保存
- 先读完整清单再写库：清单超出所选上限就整次不写，可以调大上限后重试
- 导入时下载的附件保存在本机，可以离线使用
- 正文里的普通外链仍需联网
- 已经在库里的笔记会跳过，重复导入不会覆盖本地修改

### 加密备份
- 本地备份可选密码加密
- 新导出的加密备份使用 AES 加密和完整性校验
- 旧版加密备份仍可导入

### 换设备
- 导出加密 zip，在新设备上用「本地备份与恢复」导入
- 或者配置 WebDAV：先备份，再在新设备恢复
        ''',
        en: '''
### Current entry points
- Local backup and restore
- Flomo data import
- WeRead Highlights Sync brings new highlights and thoughts into the local library
- Import from Memos (one-time migration of old notes)
- WebDAV backup and restore

### Import from Memos
- Needs a server address and an access token; the token is used only for this import and is not stored
- The whole list is read before anything is written: if it does not fit the limit you choose, nothing is written and you can raise the limit and retry
- Attachments downloaded during the import are saved on this device and work offline
- Ordinary external links in note content still need a network connection
- Notes already in the app are skipped, so a repeated import does not overwrite local edits

### Encrypted backups
- Local backups can be password encrypted
- Newly exported encrypted backups use AES encryption with integrity checks
- Legacy encrypted backups can still be imported

### Moving to a new device
- Export an encrypted zip and import it on the new device via Local Backup and Restore
- Or configure WebDAV: back up first, then restore on the new device
        ''',
      );

  String _formatEditingGuide() => _helpText(
        zh: '''
### 面向普通用户
- 使用工具栏按钮加粗、插入链接、创建列表和待办
- 编辑区尽量显示最终效果，而不是让用户面对一堆符号
- 保存时会转换为通用 Markdown

### 为什么底层还是 Markdown
- Markdown 是纯文本，任何编辑器、脚本都能读
- 用 Markdown 存储可以兼容网页端、导入导出和 AI 处理
- 应用负责把常用语法包装成更像 WPS / Office 的编辑体验
        ''',
        en: '''
### For regular users
- Use toolbar buttons for bold text, links, lists, and todos
- The editor aims to show the final visual result instead of raw symbols
- On save, content is converted into plain Markdown

### Why Markdown still exists underneath
- Markdown is plain text that any editor or script can read
- Storing Markdown keeps compatibility with web clients, import/export, and AI processing
- The app wraps common syntax in an editing experience closer to WPS or Office
        ''',
      );

  String _formatSyntaxGuide() => _helpText(
        zh: '''
### 文本格式
```
**粗体文本**
*斜体文本*
~~删除线文本~~
<u>下划线文本</u>
`行内代码`
```

### 列表和待办
```
- 无序列表
1. 有序列表
- [ ] 待办
- [x] 已完成
```

### 链接和图片
```
[链接文字](https://example.com)
![图片描述](图片URL)
```
        ''',
        en: '''
### Text formatting
```
**Bold text**
*Italic text*
~~Strikethrough text~~
<u>Underlined text</u>
`Inline code`
```

### Lists and todos
```
- Unordered list
1. Ordered list
- [ ] Todo
- [x] Done
```

### Links and images
```
[Link text](https://example.com)
![Image description](image URL)
```
        ''',
      );

  String _backupMigrationFaq() => _helpText(
        zh: '''
### 换手机怎么迁移
- 用「本地备份与恢复」导出 zip（可加密），在新手机上导入
- 或者配置 WebDAV：先备份，再在新设备恢复；恢复是合并，不会覆盖本地独有笔记

### 图片为什么显示不出来
- 旧版本连接过 Memos 服务器，有些图片只存在服务器上
- 这些图片现在只按本机已有缓存显示，没有缓存的位置显示占位图
- 已经随 WebDAV 备份保存过的图片，恢复后会正常显示
        ''',
        en: '''
### Moving to a new phone
- Export a zip (optionally encrypted) from Local Backup and Restore, then import it on the new phone
- Or configure WebDAV: back up first, then restore on the new device; restore merges notes and keeps local-only ones

### Why some images do not show
- Earlier versions connected to a Memos server, so some images only exist there
- Those images now display only if a copy is cached on this device; otherwise a placeholder appears
- Images already saved in a WebDAV backup show up normally after restoring
        ''',
      );

  String _aiSettingsFaq() => _helpText(
        zh: '''
### 模型怎么填？
- 直接填写服务商文档中的模型名
- 常用模型按钮只是快速填充，不限制你输入新模型
- API 地址需要填写兼容 OpenAI 格式的接口地址

### AI 洞察
- 在首页顶部下拉打开「AI 洞察」，可从内置六个视角中选择，也可以添加自定义视角
- 可在 AI 设置中关闭洞察摘要。运行 AI 功能时，相关文本会发给配置的服务商
- 在「设置 → 实验室 → 拆成卡片」可选一条笔记生成草稿。保存的卡片带有 #拆分笔记 标签，并可回到来源笔记

### 自定义提示词
- 开启后按功能使用对应提示词
- 关闭开关会暂时停用，不会删除输入框里的内容
- 清空输入框并保存才会删除对应提示词
        ''',
        en: '''
### What should I enter for model?
- Enter the model name from your provider documentation
- Preset buttons only fill common examples; they do not limit what you can type
- The API URL should point to an OpenAI-compatible endpoint

### AI Insight
- Pull down at the top of Home to open AI Insight. Choose from six built-in lenses or add your own
- You can turn off insight summaries in AI Settings. Running an AI feature sends the relevant text to your configured provider
- Open Settings → Laboratory → Split into Cards to turn a note into drafts. Saved cards carry the #拆分笔记 tag and link back to the source note

### Custom prompts
- When enabled, each feature uses its corresponding prompt
- Turning the switch off temporarily disables it without deleting text
- Clear the field and save to remove a custom prompt
        ''',
      );

  String _updateGuide() => _helpText(
        zh: '''
- 打开「关于 → 检查更新」，发现新版本时可查看版本号和更新内容
- 默认选择「夸克网盘」，打开后下载对应版本的 APK，再从手机上手动安装
- 也可以切换到 GitHub。有 APK 直链时可在应用里下载安装
        ''',
        en: '''
- Open About → Check for updates to see the new version and release notes
- Quark Drive is selected by default. Open it, download the APK for the version shown, and install it on your phone
- You can also choose GitHub. When a direct APK is available, download and install it from the app
        ''',
      );

  String _feedbackFaq() => _helpText(
        zh: '''
### 反馈时建议提供
- 设备型号和系统版本
- InkPaper 应用版本
- 问题截图和复现步骤
- 是否用了 WebDAV 备份、AI 洞察或导入功能

### 联系方式
- 应用内反馈：设置 → 反馈建议
- 官方邮箱：${AppConfig.supportEmail}
- 官方网站：${AppConfig.officialWebsite}
- GitHub Issues：[提交问题报告](https://github.com/liudengxing/InkPaper/issues)
        ''',
        en: '''
### What to include
- Device model and system version
- InkPaper app version
- Screenshots and reproduction steps
- Whether WebDAV backup, AI insight, or import was involved

### Contact
- In-app feedback: Settings → Feedback
- Email: ${AppConfig.supportEmail}
- Website: ${AppConfig.officialWebsite}
- GitHub Issues: [Submit an issue](https://github.com/liudengxing/InkPaper/issues)
        ''',
      );

  Widget _buildContentHeader({
    required String title,
    required SettingsGlyph glyph,
    required String description,
  }) {
    return SettingsSection(
      divided: false,
      children: [
        SettingsRow(
          glyph: glyph,
          title: title,
          subtitle: description,
        ),
      ],
    );
  }

  Widget _buildSection({required String title, required String content}) {
    final colors = Theme.of(context).colorScheme;
    final bodyColor = colors.onSurface.withValues(alpha: 0.72);
    return SettingsSection(
      title: title,
      divided: false,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
          child: MarkdownBody(
            data: content,
            extensionSet: md.ExtensionSet.gitHubFlavored,
            checkboxBuilder: (value) {
              return Transform.scale(
                scale: 0.9,
                child: Checkbox(
                  value: value,
                  onChanged: null,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(
                    color: colors.onSurface.withValues(alpha: 0.35),
                    width: 1.5,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              );
            },
            styleSheet: MarkdownStyleSheet(
              h3: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: colors.onSurface.withValues(alpha: 0.92),
                height: 1.7,
              ),
              p: TextStyle(
                fontSize: 14,
                height: 1.75,
                color: bodyColor,
              ),
              strong: const TextStyle(fontWeight: FontWeight.w600),
              code: TextStyle(
                backgroundColor: colors.onSurface.withValues(alpha: 0.05),
                fontFamily: 'monospace',
                color: colors.onSurface.withValues(alpha: 0.82),
              ),
              codeblockDecoration: BoxDecoration(
                color: colors.onSurface.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: colors.onSurface.withValues(alpha: 0.09),
                ),
              ),
              listBullet: TextStyle(
                fontSize: 14,
                color: colors.onSurface.withValues(alpha: 0.55),
              ),
            ),
            onTapLink: (text, href, title) {
              if (href != null) {
                launchUrl(Uri.parse(href));
              }
            },
            selectable: true,
          ),
        ),
      ],
    );
  }
}

class _HelpSection {
  const _HelpSection({
    required this.title,
    required this.content,
  });

  final String title;
  final String content;
}
