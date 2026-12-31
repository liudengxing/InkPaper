/// 集中管理的翻译数据类（仅支持中英文）
/// 使用映射结构存储所有翻译文本
class Translations {
  // 私有构造函数，防止实例化
  Translations._();

  /// 所有翻译数据的映射表
  /// 格式: {'key': {'zh': '中文', 'en': 'English'}}
  static final Map<String, Map<String, String>> _translations = {
    // ===== 基础UI =====
    'home': {'zh': '首页', 'en': 'Home'},
    'notes': {'zh': '笔记', 'en': 'Notes'},
    'tags': {'zh': '标签', 'en': 'Tags'},
    'delete': {'zh': '删除', 'en': 'Delete'},
    'confirm': {'zh': '确认', 'en': 'Confirm'},
    'save': {'zh': '保存', 'en': 'Save'},

    // ===== 侧边栏 =====
    'allNotes': {'zh': '全部笔记', 'en': 'All Notes'},
    'randomReview': {'zh': '随机回顾', 'en': 'Random Review'},
    'randomWalk': {'zh': '随机漫步', 'en': 'Random Walk'},
    'randomWalkEmpty': {
      'zh': '记下一条笔记，就能开始漫步',
      'en': 'Write a note to start exploring',
    },
    'randomWalkError': {
      'zh': '笔记加载失败，请重试',
      'en': 'Could not load notes. Try again.',
    },
    'randomWalkMissing': {
      'zh': '这条笔记已不可用',
      'en': 'This note is no longer available',
    },
    'randomWalkBack': {'zh': '上一步', 'en': 'Previous step'},
    'randomWalkCenter': {'zh': '回到焦点', 'en': 'Center on current note'},
    'randomWalkZoomIn': {'zh': '放大', 'en': 'Zoom in'},
    'randomWalkZoomOut': {'zh': '缩小', 'en': 'Zoom out'},
    'randomWalkJump': {'zh': '随机跳一条', 'en': 'Jump to a random note'},
    'randomWalkEnd': {'zh': '这条路走到头了', 'en': 'No new paths from this note'},
    'randomWalkAttachment': {'zh': '附件笔记', 'en': 'Note with attachments'},
    'randomWalkReference': {'zh': '引用', 'en': 'Reference'},
    'randomWalkBacklink': {'zh': '反向引用', 'en': 'Backlink'},
    'randomWalkTag': {'zh': '共同标签', 'en': 'Shared tag'},
    'randomWalkText': {'zh': '正文相似', 'en': 'Similar text'},
    'randomWalkRecap': {'zh': '漫步小结', 'en': 'Walk recap'},
    'randomWalkRecapRange': {
      'zh': '笔记时间跨度',
      'en': 'Time spanned by these notes',
    },
    'randomWalkRecapDays': {'zh': '{days} 天', 'en': '{days} days'},
    'randomWalkRecapDay': {'zh': '1 天', 'en': '1 day'},
    'randomWalkRecapFrom': {'zh': '起点', 'en': 'Started at'},
    'randomWalkRecapTo': {'zh': '走到这里', 'en': 'Reached'},
    'randomWalkRecapNotes': {'zh': '走过的笔记', 'en': 'Notes visited'},
    'randomWalkRecapChars': {'zh': '回顾的字数', 'en': 'Characters revisited'},
    'randomWalkRecapFarthest': {
      'zh': '时间跨度最大的一跳',
      'en': 'Longest jump in time',
    },
    'randomWalkRecapStep': {'zh': '第 {step} 步', 'en': 'Step {step}'},
    'randomWalkContinue': {'zh': '继续漫步', 'en': 'Keep walking'},
    'randomWalkExit': {'zh': '退出漫步', 'en': 'End walk'},
    'cognitiveMap': {'zh': '认知地图', 'en': 'Cognitive map'},
    'cognitiveMapDescription': {
      'zh': '在本机按主题整理笔记，查看笔记之间的联系',
      'en': 'Explore connections between your notes by topic, offline',
    },
    'cognitiveMapRefresh': {'zh': '重新整理', 'en': 'Rebuild map'},
    'cognitiveMapThemes': {'zh': '主题列表', 'en': 'Themes'},
    'cognitiveMapSemantics': {
      'zh': '认知地图，{themes} 个主题，{notes} 条笔记',
      'en': 'Cognitive map, {themes} themes, {notes} notes',
    },
    'cognitiveMapRefreshFailed': {
      'zh': '这次没整理成，先看上一张图',
      'en': 'Rebuild failed. Showing the previous map.',
    },
    'cognitiveMapRetry': {'zh': '重试', 'en': 'Retry'},
    'cognitiveMapZoomIn': {'zh': '放大', 'en': 'Zoom in'},
    'cognitiveMapZoomOut': {'zh': '缩小', 'en': 'Zoom out'},
    'cognitiveMapOverview': {'zh': '回到全览', 'en': 'Fit to screen'},
    'cognitiveMapAllTime': {'zh': '全部时间', 'en': 'All time'},
    'cognitiveMapTagFilter': {'zh': '标签', 'en': 'Tag'},
    'cognitiveMapAllTags': {'zh': '全部标签', 'en': 'All tags'},
    'cognitiveMapNoteCount': {'zh': '{count} 条笔记', 'en': '{count} notes'},
    'cognitiveMapEmptyMonth': {
      'zh': '这个月还没有笔记',
      'en': 'No notes in this month',
    },
    'cognitiveMapClearFilter': {'zh': '看全部', 'en': 'Show all'},
    'cognitiveMapBuilding': {
      'zh': '正在整理你的笔记',
      'en': 'Organizing your notes',
    },
    'cognitiveMapStageCollecting': {'zh': '收集笔记', 'en': 'Collecting notes'},
    'cognitiveMapStageComparing': {'zh': '比较相似度', 'en': 'Comparing notes'},
    'cognitiveMapStageGrouping': {'zh': '归纳主题', 'en': 'Grouping themes'},
    'cognitiveMapStageLayout': {'zh': '排列地图', 'en': 'Laying out the map'},
    'cognitiveMapEmptyLibrary': {
      'zh': '还没有可以整理的笔记',
      'en': 'Nothing to map yet',
    },
    'cognitiveMapEmptyLibraryHint': {
      'zh': '写下几条笔记，它们会自己聚成主题',
      'en': 'Write a few notes and they will gather into themes.',
    },
    'cognitiveMapFailed': {'zh': '地图没能生成', 'en': 'The map was not built'},
    'cognitiveMapNoteMissing': {
      'zh': '这条笔记已不可用',
      'en': 'This note is no longer available',
    },
    'cognitiveMapUngrouped': {'zh': '未归组', 'en': 'Ungrouped'},
    'cognitiveMapUngroupedHint': {
      'zh': '还没找到合适主题的笔记',
      'en': 'Notes that have not found a theme yet',
    },
    'cognitiveMapNoNotesInRange': {
      'zh': '这个范围内还没有笔记',
      'en': 'No notes in this range',
    },
    'cognitiveMapThemeRange': {'zh': '{count} 条笔记', 'en': '{count} notes'},
    'cognitiveMapRepresentative': {'zh': '代表笔记', 'en': 'Representative'},
    'cognitiveMapBrowseByTime': {'zh': '按时间浏览', 'en': 'By time'},
    'cognitiveMapLoadFailed': {
      'zh': '这一批没读出来',
      'en': "Couldn't load these notes",
    },
    'cognitiveMapNotesUnavailable': {
      'zh': '{count} 条笔记已不可用',
      'en': '{count} notes are no longer available',
    },
    'cognitiveMapEmptyNote': {'zh': '（没有正文）', 'en': '(No text)'},
    'imageGallery': {'zh': '有图片', 'en': 'With Images'},
    'videoGallery': {'zh': '有视频', 'en': 'With Videos'},
    'mediaFilter': {'zh': '筛选', 'en': 'Filter'},
    'noImageNotes': {'zh': '还没有带图片的笔记', 'en': 'No notes with images yet'},
    'noVideoNotes': {'zh': '还没有带视频的笔记', 'en': 'No notes with videos yet'},
    'allTags': {'zh': '全部标签', 'en': 'All Tags'},
    'account': {'zh': '账户', 'en': 'Account'},
    'dataSync': {'zh': '数据与备份', 'en': 'Data & Backup'},
    'notifications': {'zh': '通知', 'en': 'Notifications'},
    'help': {'zh': '帮助', 'en': 'Help'},
    'about': {'zh': '关于', 'en': 'About'},
    'logout': {'zh': '退出登录', 'en': 'Logout'},
    'dataCleanup': {'zh': '数据清理', 'en': 'Data Cleanup'},
    'laboratory': {'zh': '实验室', 'en': 'Laboratory'},
    'wereadSync': {'zh': '微信读书笔记同步', 'en': 'WeRead Highlights Sync'},
    'wereadSyncDescription': {
      'zh': '把微信读书的划线与想法增量导入本地，一条划线一条笔记',
      'en':
          'Import WeRead highlights and thoughts incrementally, one note per highlight',
    },
    'aiInsightScope': {'zh': '分析范围', 'en': 'Scope'},
    'aiInsightSummarySetting': {
      'zh': 'AI 洞察分析摘要',
      'en': 'AI insight summary',
    },
    'aiInsightSummarySettingDescription': {
      'zh': '在新生成的洞察报告前显示分析要点',
      'en': 'Show key findings before newly generated insight reports.',
    },
    'aiInsightScopeAll': {'zh': '全部笔记', 'en': 'All notes'},
    'aiInsightScope30': {'zh': '最近 30 天', 'en': 'Last 30 days'},
    'aiInsightScope90': {'zh': '最近 90 天', 'en': 'Last 90 days'},
    'aiInsightScopeYear': {'zh': '最近一年', 'en': 'Last year'},
    'aiInsightPickLens': {
      'zh': '选择一个视角，开始洞察',
      'en': 'Pick a lens to start',
    },
    'aiInsightNewLens': {'zh': '新建视角', 'en': 'New lens'},
    'aiInsightGenerating': {
      'zh': '正在通读你的笔记…',
      'en': 'Reading through your notes…',
    },
    'aiInsightThinking': {'zh': '正在思考…', 'en': 'Thinking…'},
    'aiInsightWriting': {'zh': '正在写报告…', 'en': 'Writing the report…'},
    'aiInsightReasoningHeading': {'zh': '思考过程', 'en': 'Reasoning'},
    'aiInsightReportHeading': {'zh': '洞察报告', 'en': 'Insight report'},
    'aiInsightLatest': {'zh': '回到最新', 'en': 'Jump to latest'},
    'aiInsightRegenerate': {'zh': '重新生成', 'en': 'Regenerate'},
    'aiInsightSwitchLens': {'zh': '换个视角', 'en': 'Switch lens'},
    'aiInsightCopy': {'zh': '复制全文', 'en': 'Copy all'},
    'aiInsightViewPrompt': {'zh': '查看提示词', 'en': 'View prompt'},
    'aiInsightEditPrompt': {'zh': '编辑提示词', 'en': 'Edit prompt'},
    'activityLog': {'zh': '活动记录', 'en': 'Activity Log'},
    'notificationCenter': {'zh': '通知中心', 'en': 'Notification Center'},
    'totalWords': {'zh': '总字数', 'en': 'Total Words'},
    'totalNotes': {'zh': '笔记数', 'en': 'Notes Count'},
    'totalDays': {'zh': '记录天数', 'en': 'Days Recorded'},
    'todayWords': {'zh': '今日字数', 'en': 'Today Words'},
    'todayNewNotes': {'zh': '新增笔记', 'en': 'New Notes'},
    'todayNewTags': {'zh': '新增标签', 'en': 'New Tags'},
    'functionMenu': {'zh': '功能菜单', 'en': 'Function Menu'},

    // ===== 笔记相关 =====
    'noteContent': {'zh': '笔记内容', 'en': 'Note Content'},
    'searchResultsCount': {
      'zh': '找到 {count} 条结果',
      'en': '{count} results',
    },
    'searchLoadedCount': {
      'zh': '已显示 {count} 条结果',
      'en': '{count} results shown',
    },
    'noSearchResults': {
      'zh': '没有找到相关笔记',
      'en': 'No matching notes',
    },
    'searchEmptyTitle': {
      'zh': '搜索你的笔记',
      'en': 'Search your notes',
    },
    'searchEmptyHint': {
      'zh': '输入关键词或标签，找回写下过的想法',
      'en': 'Enter a keyword or tag to find what you wrote',
    },
    'searchFailedToLoad': {
      'zh': '加载搜索结果失败',
      'en': 'Failed to load search results',
    },

    // ===== 拆成卡片（CARD-01） =====
    'noteCardSplit': {'zh': '拆成卡片', 'en': 'Split into Cards'},
    'noteCardSplitDescription': {
      'zh': '将一条笔记整理成可编辑的卡片，保存后可回到原笔记',
      'en': 'Turn a note into editable cards and link back to the original',
    },
    'noteCardSplitPickTitle': {
      'zh': '选一条笔记',
      'en': 'Pick a note',
    },
    'noteCardSplitPickHint': {
      'zh': '选中的笔记会被拆成几张卡片，原笔记不会改动',
      'en':
          'The note you pick gets split into cards; the note itself stays as is',
    },
    'noteCardSplitSearchHint': {
      'zh': '搜索笔记，可以找到很早以前的',
      'en': 'Search your notes, older ones included',
    },
    'noteCardSplitEmptyLibrary': {
      'zh': '还没有笔记可拆',
      'en': 'No notes to split yet',
    },
    'noteCardSplitEmptyLibraryHint': {
      'zh': '先写一条带正文的笔记，再回来拆成卡片',
      'en': 'Write a note with some text first, then come back',
    },
    'noteCardSplitNoMatch': {
      'zh': '没有找到可拆的笔记',
      'en': 'No notes match',
    },
    'noteCardSplitNoMatchHint': {
      'zh': '换个关键词试试；只有附件的笔记不能拆成卡片',
      'en': 'Try another keyword. Notes with only attachments cannot be split',
    },
    'noteCardSplitAttachmentOnly': {
      'zh': '仅附件',
      'en': 'Attachments only',
    },
    'noteCardSplitAttachmentOnlyHint': {
      'zh': '这条笔记只有附件，没有可以拆成卡片的正文',
      'en': 'This note only has attachments, so there is no text to split',
    },
    'noteCardSplitSelectedContent': {
      'zh': '所选笔记正文',
      'en': 'Selected note',
    },
    'noteCardSplitUseNote': {
      'zh': '用这条笔记拆卡',
      'en': 'Split this note',
    },
    'noteCardSplitLoadFailed': {
      'zh': '加载笔记失败',
      'en': 'Failed to load notes',
    },
    'noteCardSplitLoadedCount': {
      'zh': '已显示 {count} 条',
      'en': '{count} shown',
    },

    // ===== 设置 =====
    'settings': {'zh': '设置', 'en': 'Settings'},
    'settingsAccountAndConnection': {
      'zh': '账户与连接',
      'en': 'Account & Connection',
    },
    'settingsGeneral': {'zh': '通用', 'en': 'General'},
    'settingsDataManagement': {'zh': '数据管理', 'en': 'Data Management'},
    'settingsSupport': {'zh': '支持', 'en': 'Support'},
    'accountInfo': {'zh': '账户信息', 'en': 'Account Info'},
    'preferences': {'zh': '偏好设置', 'en': 'Preferences'},
    'appearance': {'zh': '外观', 'en': 'Appearance'},
    'theme': {'zh': '主题', 'en': 'Theme'},
    'fontSize': {'zh': '字体大小', 'en': 'Font Size'},
    'selectFontSize': {'zh': '选择字体大小', 'en': 'Select Font Size'},
    'selectTheme': {'zh': '选择主题', 'en': 'Select Theme'},
    'selectFont': {'zh': '选择字体', 'en': 'Select Font'},
    'selectNoteVisibility': {'zh': '选择笔记状态', 'en': 'Select Note Status'},
    'language': {'zh': '语言', 'en': 'Language'},
    'sync': {'zh': '同步', 'en': 'Sync'},
    'privacy': {'zh': '隐私', 'en': 'Privacy'},
    'aiSettings': {'zh': 'AI设置', 'en': 'AI Settings'},
    'feedback': {'zh': '反馈', 'en': 'Feedback'},
    'lastSync': {'zh': '上次同步', 'en': 'Last Sync'},

    // ===== 时间 =====
    'today': {'zh': '今天', 'en': 'Today'},
    'success': {'zh': '成功', 'en': 'Success'},
    'failed': {'zh': '失败', 'en': 'Failed'},

    // ===== 删除确认 =====

    // ===== 登录注册 =====
    'login': {'zh': '登录', 'en': 'Login'},
    'register': {'zh': '注册', 'en': 'Register'},
    'username': {'zh': '用户名', 'en': 'Username'},
    'password': {'zh': '密码', 'en': 'Password'},
    'email': {'zh': '邮箱', 'en': 'Email'},
    'serverUrl': {'zh': '服务器地址', 'en': 'Server URL'},
    'logoutButton': {'zh': '退出登录', 'en': 'Logout'},
    'localMode': {'zh': '本地运行', 'en': 'Local Mode'},
    'logoutConfirm': {'zh': '确认退出', 'en': 'Confirm Logout'},
    'logoutMessage': {'zh': '确定要退出登录吗？', 'en': 'Are you sure to logout?'},
    'confirmLogout': {'zh': '确认退出', 'en': 'Confirm'},
    'logoutFailed': {'zh': '退出失败', 'en': 'Logout Failed'},

    // ===== 语言名称 =====
    'languageSystem': {'zh': '跟随系统', 'en': 'Follow System'},
    'languageChineseSimplified': {'zh': '简体中文', 'en': 'Simplified Chinese'},
    'languageEnglish': {'zh': '英语', 'en': 'English'},
    'connectionStatus': {'zh': '连接状态', 'en': 'Connection Status'},
    'diagnosing': {'zh': '诊断中...', 'en': 'Diagnosing...'},
    'connectionDiagnosis': {'zh': '连接诊断', 'en': 'Connection Diagnosis'},

    // ===== 账户信息 =====
    'nickname': {'zh': '昵称', 'en': 'Nickname'},
    'newPassword': {'zh': '新密码', 'en': 'New Password'},

    // ===== 导入导出 =====
    'lastBackup': {'zh': '最后备份', 'en': 'Last Backup'},
    'exportFormat': {'zh': '导出格式', 'en': 'Export Format'},
    'includeImages': {'zh': '包含图片', 'en': 'Include Images'},
    'export': {'zh': '导出', 'en': 'Export'},
    'import': {'zh': '导入', 'en': 'Import'},

    // ===== 实验室 =====
    'inDevelopment': {'zh': '开发中', 'en': 'In Development'},

    // ===== 反馈 =====

    // ===== 其他通知 =====
    'updatingFailed': {'zh': '更新失败', 'en': 'Update Failed'},
    'cannotOpenLink': {'zh': '无法打开链接', 'en': 'Cannot Open Link'},
    'copiedToClipboard': {'zh': '已复制到剪贴板', 'en': 'Copied to Clipboard'},
    'noteRestored': {'zh': '笔记已恢复', 'en': 'Note Restored'},
    'undo': {'zh': '撤销', 'en': 'Undo'},
    'showAll': {'zh': '显示全部', 'en': 'Show All'},

    // ===== AI设置 =====
    'aiFeatures': {'zh': 'AI功能', 'en': 'AI Features'},
    'apiConfiguration': {'zh': 'API配置', 'en': 'API Configuration'},
    'aiModel': {'zh': 'AI模型', 'en': 'AI Model'},
    'modelSelection': {'zh': '模型名称', 'en': 'Model Name'},
    'selectModel': {'zh': '常用模型示例', 'en': 'Common Model Examples'},
    'apiKey': {'zh': 'API密钥', 'en': 'API Key'},
    'saveConfiguration': {'zh': 'AI配置已保存', 'en': 'AI Config Saved'},

    // ===== 关于和帮助 =====
    'aboutUs': {'zh': '关于 InkPaper', 'en': 'About InkPaper'},
    'version': {'zh': '版本', 'en': 'Version'},
    'helpCenter': {'zh': '帮助中心', 'en': 'Help Center'},
    'gettingStarted': {'zh': '开始使用', 'en': 'Getting Started'},
    'noteFeatures': {'zh': '笔记功能', 'en': 'Note Features'},
    'tagFeatures': {'zh': '标签功能', 'en': 'Tag Features'},
    'formatEditing': {'zh': '格式编辑', 'en': 'Formatting'},
    'commonQuestions': {'zh': '常见问题', 'en': 'Common Questions'},

    // ===== 标签相关 =====
    'searchTags': {'zh': '搜索标签...', 'en': 'Search tags...'},

    // ===== 数据清理 =====
    'cleanupConfirm': {'zh': '确认清理', 'en': 'Confirm Cleanup'},
    'cleanupAllDataMessage': {
      'zh': '此操作将删除所有笔记数据。是否继续？',
      'en': 'This will delete all note data. Continue?',
    },
    'cleanupImagesMessage': {
      'zh': '此操作将删除所有未使用的图片文件。是否继续？',
      'en': 'This will delete all unused images. Continue?',
    },
    'cleanupHistoryMessage': {
      'zh': '此操作将删除所有导入导出历史记录。是否继续？',
      'en': 'This will delete all import/export history. Continue?',
    },
    'cleanupFailed': {'zh': '清理失败', 'en': 'Cleanup Failed'},
    'deleteAllHistorySubtitle': {
      'zh': '删除所有导入导出的历史记录',
      'en': 'Delete all import/export history',
    },
    'dangerOperationSubtitle': {
      'zh': '危险操作：删除所有本地笔记数据，此操作不可恢复',
      'en': 'Danger: Delete all local note data, cannot be undone',
    },
    'notesItem': {'zh': '条笔记', 'en': 'notes'},
    'imagesItem': {'zh': '张图片', 'en': 'images'},
    'notesCount': {'zh': '笔记数量', 'en': 'Notes Count'},
    'databaseSize': {'zh': '数据库大小', 'en': 'Database Size'},
    'cacheSize': {'zh': '缓存大小', 'en': 'Cache Size'},
    'imagesCount': {'zh': '图片数量', 'en': 'Images Count'},
    'refreshData': {'zh': '刷新数据', 'en': 'Refresh Data'},
    'allNotesCleanedSuccess': {'zh': '所有笔记已清理', 'en': 'All Notes Cleaned'},

    // ===== 主页空状态 =====
    'noNotesYet': {'zh': '还没有笔记', 'en': 'No notes yet'},
    'clickToCreate': {
      'zh': '点击右下角的按钮开始创建',
      'en': 'Click the button below to start creating',
    },

    // ===== 引导页 =====
    'onboardingTitle1': {'zh': '随手记录', 'en': 'Capture Notes'},
    'onboardingDesc1': {
      'zh': '打开就写，文字、图片、待办和链接都能放在一条笔记里',
      'en': 'Open and write. Keep text, images, todos, and links in one note.',
    },
    'onboardingTitle2': {'zh': '用标签整理', 'en': 'Organize with Tags'},
    'onboardingDesc2': {
      'zh': '支持层级标签、搜索和回顾，记录多了也能找回来',
      'en': 'Use nested tags, search, and review to find notes later.',
    },
    'onboardingTitle3': {'zh': '数据留在本机', 'en': 'Your Data Stays Here'},
    'onboardingDesc3': {
      'zh': '笔记存在本机，不联网也能用；要带走就导出加密 ZIP 或同步到 WebDAV',
      'en':
          'Notes live on this device and work offline. To take them along, export an encrypted ZIP or sync to WebDAV.',
    },
    'onboardingTitle4': {'zh': '多平台支持', 'en': 'Multi-Platform Support'},
    'onboardingDesc4': {
      'zh': '支持手机、平板、电脑多端协作\n让你的创作思路在任何设备上延续',
      'en':
          'Support for phone, tablet, and computer collaboration\nContinue your creative flow on any device',
    },
    'skip': {'zh': '跳过', 'en': 'Skip'},
    'next': {'zh': '下一步', 'en': 'Next'},

    // ===== 其他设置 =====
    'fontSelection': {'zh': '界面字体', 'en': 'Interface font'},
    'noteVisibility': {'zh': '笔记状态', 'en': 'Note Visibility'},
    'private': {'zh': '私密', 'en': 'Private'},
    'public': {'zh': '公开', 'en': 'Public'},
    'privateDesc': {'zh': '仅自己可见', 'en': 'Visible only to you'},
    'publicDesc': {'zh': '所有人可见', 'en': 'Visible to everyone'},
    'noteBodyFont': {'zh': '笔记正文字体', 'en': 'Note body font'},
    'noteBodyFontFollowInterface': {'zh': '跟随界面', 'en': 'Match interface'},
    'noteBodyFontSerif': {'zh': '思源宋体 · 书页', 'en': 'Source Han Serif SC'},
    'noteBodyFontSans': {'zh': '思源黑体', 'en': 'Source Han Sans SC'},
    'noteBodyFontWenKai': {'zh': '霞鹜文楷（轻便版）', 'en': 'LXGW WenKai Lite'},
    'noteBodyFontSample': {
      'zh': '把今天的想法写下来。\n',
      'en': 'Write down what you noticed today.\n',
    },
    'noteBodyFontSampleBold': {
      'zh': '这是加粗后的文字。',
      'en': 'This is what bold looks like.',
    },
    'fontFamilyDefaultDesc': {
      'zh': '系统默认，清晰现代',
      'en': 'System default, clear and modern',
    },
    'fontFamilyDefault': {'zh': '系统默认', 'en': 'System default'},
    'importInterfaceFont': {
      'zh': '导入字体（TTF / OTF）',
      'en': 'Import font (TTF / OTF)',
    },
    'fontSource': {'zh': '下载来源', 'en': 'Download source'},
    'fontPacks': {'zh': '字体包', 'en': 'Font packs'},
    'fontPackDownload': {'zh': '下载', 'en': 'Download'},
    'fontPackReady': {
      'zh': '已下载，可离线使用',
      'en': 'Downloaded and available offline',
    },
    'fontDownloadInProgress': {'zh': '正在下载', 'en': 'Downloading'},
    'fontDownloadFailed': {
      'zh': '下载未完成。请检查网络，或切换下载来源后重试。',
      'en':
          'Download did not finish. Check your connection or switch the source and try again.',
    },
    'importInterfaceFontFailed': {
      'zh': '无法导入字体。请选择小于 48 MiB 的有效 TTF 或 OTF 文件。',
      'en':
          'Could not import the font. Choose a valid TTF or OTF file under 48 MiB.',
    },
    'interfaceFontUnavailable': {
      'zh': '无法打开这个字体文件。',
      'en': 'Could not open this font file.',
    },
    'fontFamilyNotoSans': {'zh': '系统黑体', 'en': 'System Sans'},
    'fontFamilyNotoSansDesc': {
      'zh': '使用系统无衬线字体',
      'en': 'Uses the system sans-serif font',
    },
    'fontFamilyNotoSerif': {'zh': '系统宋体', 'en': 'System Serif'},
    'fontFamilyNotoSerifDesc': {
      'zh': '使用系统衬线字体',
      'en': 'Uses the system serif font',
    },

    // ===== Markdown相关 =====

    // ===== 活跃度 =====
    'activityLevel': {'zh': '活跃度', 'en': 'Activity'},
    'unreadNotificationsCount': {
      'zh': '{count}条未读信息',
      'en': '{count} unread messages',
    },

    // ===== 通用对话框 =====
    'featureInDevelopment': {
      'zh': '该功能正在开发中，敬请期待！\n我们会尽快为您带来更多精彩功能。',
      'en':
          'This feature is under development, stay tuned!\nWe will bring you more exciting features soon.',
    },
    'ok': {'zh': '好的', 'en': 'OK'},

    // ===== 账户信息页面 =====
    'createdTimeLabel': {'zh': '创建时间：', 'en': 'Created: '},
    'emailNotSet': {'zh': '未设置邮箱', 'en': 'Email not set'},
    'basicInfo': {'zh': '基本信息', 'en': 'Basic Info'},
    'modifyPassword': {'zh': '修改密码', 'en': 'Change Password'},
    'syncPersonalInfo': {'zh': '立即同步', 'en': 'Sync Personal Info Now'},
    'syncPersonalInfoDesc': {
      'zh': '从服务器同步最新的个人资料',
      'en': 'Sync latest profile from server',
    },
    'logoutDesc': {
      'zh': '退出当前账号并返回登录页',
      'en': 'Logout and return to login page',
    },
    'welcomeToInkPaperShort': {
      'zh': '欢迎使用 InkPaper',
      'en': 'Welcome to InkPaper',
    },
    'loginToUnlockFeatures': {
      'zh': '登录后解锁更多精彩功能',
      'en': 'Login to unlock more features',
    },
    'cloudSyncFeature': {'zh': '云端同步', 'en': 'Cloud Sync'},
    'cloudSyncDesc': {
      'zh': '笔记实时同步，随时随地访问',
      'en': 'Real-time sync, access anywhere',
    },
    'aiAssistantFeature': {'zh': 'AI 助手', 'en': 'AI Assistant'},
    'aiAssistantDesc': {
      'zh': '智能总结、扩展、改进笔记内容',
      'en': 'Smart summarize, expand, and improve notes',
    },
    'remindersFeature': {'zh': '定时提醒', 'en': 'Reminders'},
    'remindersDesc': {
      'zh': '重要事项不错过，高效管理时间',
      'en': 'Never miss important tasks',
    },
    'connectionNormal': {
      'zh': '服务器连接正常，数据同步正常',
      'en': 'Server connection is normal',
    },
    'pleaseCheckServerSettings': {
      'zh': '请检查服务器设置',
      'en': 'Please check server settings',
    },
    'host': {'zh': '主机地址', 'en': 'Host'},
    'port': {'zh': '端口', 'en': 'Port'},
    'latency': {'zh': '延迟', 'en': 'Latency'},
    'lastSyncTime': {'zh': '上次同步', 'en': 'Last Sync'},
    'syncNowButton': {'zh': '立即同步', 'en': 'Sync Now'},
    'syncing': {'zh': '同步中...', 'en': 'Syncing...'},
    'portNumber': {'zh': '端口号', 'en': 'Port Number'},
    'enterAPIKey': {'zh': '请输入API密钥', 'en': 'Enter API key'},

    // ===== 意见反馈页面 =====
    'yourOpinionMatters': {'zh': '您的意见很重要', 'en': 'Your Opinion Matters'},
    'quickFeedback': {'zh': '快速反馈', 'en': 'Quick Feedback'},
    'uiBeautiful': {
      'zh': '界面很漂亮，体验很棒！',
      'en': 'Beautiful UI, great experience!',
    },
    'moreTemplates': {
      'zh': '希望增加更多笔记模板',
      'en': 'Hope to add more note templates',
    },
    'fasterSync': {'zh': '备份速度可以更快一些', 'en': 'Backup speed can be faster'},
    'moreFormats': {
      'zh': '希望支持更多文件格式',
      'en': 'Hope to support more file formats',
    },
    'featureSuggestion': {'zh': '功能建议', 'en': 'Feature Suggestion'},
    'problemReport': {'zh': '问题反馈', 'en': 'Problem Report'},
    'uiOptimization': {'zh': '界面优化', 'en': 'UI Optimization'},
    'performanceIssue': {'zh': '性能问题', 'en': 'Performance Issue'},
    'other': {'zh': '其他', 'en': 'Other'},
    'feedbackTypeRequired': {'zh': '反馈类型', 'en': 'Feedback Type'},
    'contactMethod': {'zh': '联系方式', 'en': 'Contact Method'},
    'feedbackContentRequired': {'zh': '反馈内容', 'en': 'Feedback Content'},
    'feedbackContentPlaceholder': {
      'zh': '请详细描述您遇到的问题或建议...\n\n我们会认真对待每一条反馈，并尽快回复您。',
      'en':
          'Please describe your issue or suggestion...\n\nWe take every feedback seriously and will respond soon.',
    },
    'sendFeedback': {'zh': '发送反馈', 'en': 'Send Feedback'},
    'copyEmail': {'zh': '复制邮箱', 'en': 'Copy Email'},
    'feedbackSuccess': {'zh': '反馈发送成功！', 'en': 'Feedback sent successfully!'},
    'feedbackSuccessMessage': {
      'zh': '感谢您的反馈！我们会认真阅读并尽快回复您。',
      'en':
          'Thank you for your feedback! We will read it carefully and reply soon.',
    },
    'feedbackFailed': {
      'zh': '发送失败，已为您复制反馈内容到剪贴板',
      'en': 'Send failed, feedback content copied to clipboard',
    },
    'feedbackCopied': {
      'zh': '反馈内容已复制到剪贴板\n您可以直接发送到：',
      'en': 'Feedback content copied to clipboard\nYou can send directly to: ',
    },

    // ===== 导入导出页面 =====
    'importExport': {'zh': '备份与导入', 'en': 'Backup & Import'},
    'localBackupRestore': {'zh': '本地备份与恢复', 'en': 'Local Backup & Restore'},
    'localBackupDescription': {
      'zh': '备份数据到本地文件，或从本地文件恢复数据',
      'en': 'Backup data to local files or restore from local files',
    },
    'flomoImport': {'zh': 'Flomo 笔记导入', 'en': 'Flomo Note Import'},
    'flomoImportDescription': {
      'zh': '从 Flomo 导出的 HTML 文件导入笔记',
      'en': 'Import notes from Flomo exported HTML files',
    },
    'backupTip': {
      'zh': '💡 提示：建议定期备份数据，以防数据丢失。导入数据前请仔细检查文件格式。',
      'en':
          '💡 Tip: Regular backups recommended. Please verify file format before importing.',
    },

    // ===== Obsidian 导入 =====
    'obsidianImport': {'zh': '从 Obsidian 导入', 'en': 'Import from Obsidian'},
    'obsidianImportDescription': {
      'zh': '读取 Obsidian vault 里的 Markdown 和图片，导入为本地笔记',
      'en': 'Read Markdown and images from an Obsidian vault into local notes',
    },
    'obsidianImportTitle': {
      'zh': '从 Obsidian 导入',
      'en': 'Import from Obsidian',
    },
    'obsidianImportIntro': {
      'zh':
          '导入是只读的：只读取授权文件夹里的 Markdown 和图片，不会修改或删除 vault 里的任何内容。配置、Git 与回收站目录会被跳过。',
      'en':
          'Import is read-only: only Markdown and images in the folder you grant are read. Nothing in the vault is modified or deleted. Config, Git and trash folders are skipped.',
    },
    'obsidianServiceUnavailable': {
      'zh': '导入服务尚未接入',
      'en': 'Import service not connected yet',
    },
    'obsidianServiceUnavailableHint': {
      'zh': '当前版本只能查看界面，不会真的写入笔记。',
      'en': 'This build can only show the screen; nothing will be written.',
    },
    'obsidianNoVault': {
      'zh': '尚未选择 Obsidian 文件夹',
      'en': 'No Obsidian folder selected',
    },
    'obsidianVaultSelected': {'zh': '已选择文件夹', 'en': 'Folder selected'},
    'obsidianChooseVault': {'zh': '选择文件夹', 'en': 'Choose folder'},
    'obsidianChangeVault': {'zh': '重新授权', 'en': 'Re-authorize'},
    'obsidianVaultCounts': {
      'zh': '已暂存 {notes} 篇 Markdown、{images} 张图片，跳过 {skipped} 个文件',
      'en':
          'Staged {notes} Markdown files and {images} images, skipped {skipped} files',
    },
    'obsidianTemporaryGrant': {
      'zh': '本次是临时授权，重新进入或刷新快照时需要再次选择文件夹。',
      'en':
          'This is a temporary grant. You will need to pick the folder again after re-entering or refreshing.',
    },
    'obsidianChooseSource': {'zh': '确认导入来源', 'en': 'Confirm import source'},
    'obsidianChooseSourceHint': {
      'zh': '新建来源只登记当前文件夹；同名文件夹不会自动合并，要沿用历史请显式选择已有来源。',
      'en':
          'A new source only registers the current folder. Same-named folders are never merged automatically; to continue an earlier import, pick an existing source.',
    },
    'obsidianNewSource': {'zh': '新建来源', 'en': 'Create a new source'},
    'obsidianExistingSource': {'zh': '使用已有来源', 'en': 'Use an existing source'},
    'obsidianSourceName': {'zh': '来源名称', 'en': 'Source name'},
    'obsidianSourceNameHint': {'zh': '例如「个人知识库」', 'en': 'e.g. Personal vault'},
    'obsidianConfirmSource': {'zh': '确认来源', 'en': 'Confirm source'},
    'obsidianCurrentSource': {'zh': '当前导入来源', 'en': 'Current import source'},
    'obsidianChangeSource': {'zh': '更换来源', 'en': 'Change source'},
    'obsidianChooseSourceRequired': {
      'zh': '请选择一个已有来源',
      'en': 'Choose an existing source',
    },
    'obsidianPickFailed': {
      'zh': '选择文件夹失败：{error}',
      'en': 'Could not pick the folder: {error}',
    },
    'obsidianRegisterFailed': {
      'zh': '登记来源失败：{error}',
      'en': 'Could not register the source: {error}',
    },
    'obsidianPreviewFailed': {
      'zh': '生成预览失败：{error}',
      'en': 'Could not build the preview: {error}',
    },
    'obsidianCommitFailed': {
      'zh': '导入失败：{error}',
      'en': 'Import failed: {error}',
    },
    'obsidianRetryFailedMessage': {
      'zh': '重试失败：{error}',
      'en': 'Retry failed: {error}',
    },
    'obsidianVaultPermission': {
      'zh': '文件夹授权已失效，请重新选择文件夹',
      'en': 'Folder permission was revoked. Pick the folder again.',
    },
    'obsidianVaultBusy': {
      'zh': '上一次目录选择还没结束，请稍候',
      'en': 'The previous folder pick is still running. Please wait.',
    },
    'obsidianVaultSession': {
      'zh': '目录会话已失效，请重新选择文件夹',
      'en': 'The folder session expired. Pick the folder again.',
    },
    'obsidianVaultLimit': {
      'zh': '文件夹内容超过扫描或复制上限，未生成完整快照',
      'en':
          'The folder exceeds the scan or copy limit, so no complete snapshot was made',
    },
    'obsidianVaultDisk': {
      'zh': '设备可用空间不足，无法复制快照',
      'en': 'Not enough free space to copy the snapshot',
    },
    'obsidianVaultUnavailable': {
      'zh': '当前环境不支持文件夹授权（仅 Android 可用）',
      'en': 'Folder authorization is only available on Android',
    },
    'obsidianVaultRead': {
      'zh': '读取文件夹失败，请重试或重新授权',
      'en': 'Could not read the folder. Try again or re-authorize.',
    },
    'obsidianBusyLeaveBlocked': {
      'zh': '导入进行中，完成前不能离开',
      'en': 'Import in progress. Please wait before leaving.',
    },
    'obsidianPreviewTitle': {'zh': '预览', 'en': 'Preview'},
    'obsidianStatNotes': {'zh': '识别笔记', 'en': 'Notes found'},
    'obsidianStatPending': {'zh': '将导入', 'en': 'To import'},
    'obsidianStatDuplicates': {
      'zh': '重复（默认跳过）',
      'en': 'Duplicates (skipped by default)',
    },
    'obsidianStatImages': {'zh': '图片', 'en': 'Images'},
    'obsidianStatUnresolvedLinks': {
      'zh': '未解析链接',
      'en': 'Unresolved links',
    },
    'obsidianStatUnsupported': {
      'zh': '不支持的内容',
      'en': 'Unsupported items',
    },
    'obsidianStatTime': {'zh': '时间取值', 'en': 'Note time'},
    'obsidianTimeImportTime': {
      'zh': '使用导入时间',
      'en': 'Import time',
    },
    'obsidianPreviewFailures': {
      'zh': '{count} 条记录无法导入',
      'en': '{count} records cannot be imported',
    },
    'obsidianMoreItems': {'zh': '还有 {count} 项', 'en': '{count} more'},
    'obsidianFailuresNotCommitted': {
      'zh': '这些记录仍保留在计划里，提交时会跳过；补图后可以只重试它们。',
      'en':
          'These records stay in the plan and are skipped on commit; after adding images you can retry just them.',
    },
    'obsidianPlaceholderNote': {
      'zh': '（正文读取失败，仅保留身份用于重试）',
      'en': ' (body could not be read; kept only for retry)',
    },
    'obsidianViewSample': {'zh': '查看抽样', 'en': 'View sample'},
    'obsidianStartImport': {'zh': '开始导入', 'en': 'Start import'},
    'obsidianPreviewStart': {'zh': '预览导入', 'en': 'Preview import'},
    'obsidianPreparing': {'zh': '正在生成预览…', 'en': 'Preparing preview…'},
    'obsidianImporting': {'zh': '导入中…', 'en': 'Importing…'},
    'obsidianNothingPending': {
      'zh': '计划里没有可新增的记录，提交不会写入任何内容。',
      'en': 'Nothing new to import; committing will not write anything.',
    },
    'obsidianOutcomeCompleted': {'zh': '导入完成', 'en': 'Import complete'},
    'obsidianOutcomePartial': {'zh': '部分成功', 'en': 'Partially imported'},
    'obsidianOutcomeAllDuplicates': {
      'zh': '全部重复，未新增',
      'en': 'All duplicates, nothing added',
    },
    'obsidianOutcomeFailed': {'zh': '导入失败', 'en': 'Import failed'},
    'obsidianOutcomePendingPreview': {
      'zh': '部分完成，仍有记录待重新预览',
      'en': 'Partially imported, some records need preview',
    },
    'obsidianPostProcessFailed': {
      'zh': '笔记已写入，但刷新笔记列表失败：{error}',
      'en': 'Notes were imported, but refreshing the note list failed: {error}',
    },
    'obsidianBindingWriteFailed': {
      'zh': '笔记已写入，{count} 条来源映射未保存。',
      'en': 'Notes were imported. {count} source mappings could not be saved.',
    },
    'obsidianNoExistingSources': {
      'zh': '还没有已有来源，可先新建一个',
      'en': 'No existing source yet; create one first',
    },
    'obsidianSourceListFailed': {
      'zh': '读取已有来源失败：{error}。可重试或直接新建来源',
      'en':
          'Failed to load existing sources: {error}. Retry or create a new source',
    },
    'obsidianSourceListUnavailable': {
      'zh': '来源列表读取失败，可重试或新建来源',
      'en': 'Source list unavailable; retry or create a new one',
    },
    'obsidianRetryLoadSources': {'zh': '重试读取来源', 'en': 'Retry loading sources'},
    'obsidianResultImported': {'zh': '新增笔记', 'en': 'Notes added'},
    'obsidianResultSkipped': {'zh': '跳过重复', 'en': 'Duplicates skipped'},
    'obsidianResultFailed': {'zh': '失败', 'en': 'Failed'},
    'obsidianResultMissingImages': {'zh': '缺图', 'en': 'Missing images'},
    'obsidianFailedKeys': {
      'zh': '{count} 条记录失败，可补图后重试',
      'en': '{count} records failed; retry after adding images',
    },
    'obsidianRetryButton': {'zh': '重试失败项', 'en': 'Retry failed items'},
    'obsidianPreviewAgain': {'zh': '重新预览', 'en': 'Preview again'},
    'obsidianRetryNothingToDo': {
      'zh': '没有可自动重试的记录，已成功的不会重复提交。',
      'en':
          'Nothing can be retried automatically; successful records are not resubmitted.',
    },
    'obsidianRetryRequiresPreview': {
      'zh': '{count} 条记录的源文已变化，请重新预览后再导入。',
      'en':
          '{count} records changed in the vault. Preview again before importing.',
    },
    'obsidianDuplicateExact': {'zh': '完全重复', 'en': 'Identical'},
    'obsidianDuplicateContentChanged': {
      'zh': '内容已变化',
      'en': 'Content changed',
    },
    'obsidianDuplicateLocalEdited': {
      'zh': '本地已编辑',
      'en': 'Edited locally',
    },
    'obsidianDiagnosticFileUnreadable': {
      'zh': '文件读取失败',
      'en': 'File unreadable',
    },
    'obsidianDiagnosticImageMissing': {'zh': '图片缺失', 'en': 'Image missing'},
    'obsidianDiagnosticEmptyNote': {'zh': '空笔记', 'en': 'Empty note'},
    'obsidianDiagnosticLinkMissing': {
      'zh': '链接目标缺失',
      'en': 'Link target missing',
    },
    'obsidianDiagnosticLinkAmbiguous': {
      'zh': '链接目标不唯一',
      'en': 'Ambiguous link target',
    },
    'obsidianDiagnosticUnsupported': {
      'zh': '不支持的内容',
      'en': 'Unsupported content',
    },
    'obsidianDiagnosticTime': {'zh': '时间无法解析', 'en': 'Invalid time'},
    'obsidianDiagnosticFrontmatter': {
      'zh': '属性无法解析',
      'en': 'Invalid frontmatter',
    },
    'obsidianDiagnosticPath': {'zh': '路径无效', 'en': 'Invalid path'},
    'obsidianDiagnosticLink': {'zh': '链接降级', 'en': 'Link degraded'},
    'obsidianWarningsTitle': {'zh': '导入警告', 'en': 'Import warnings'},
    'obsidianWarningsView': {'zh': '查看警告', 'en': 'View warnings'},
    'obsidianWarningsCount': {
      'zh': '{count} 条警告',
      'en': '{count} warnings',
    },
    'obsidianWarningsHint': {
      'zh': '请核对以下属性、链接等内容的处理结果。',
      'en':
          'Review how the following properties, links, and other content were handled.',
    },
    'obsidianClose': {'zh': '关闭', 'en': 'Close'},
    'memosImport': {'zh': '从 Memos 导入', 'en': 'Import from Memos'},
    'memosImportDescription': {
      'zh': '填写服务器地址和访问令牌，把 Memos 里的笔记读到本机',
      'en': 'Enter the server address and access token to read Memos notes',
    },
    'memosImportIntro': {
      'zh': '导入是只读的：只会读取笔记，不会修改服务器上的任何内容。访问令牌只用于这一次导入，不会被保存。',
      'en':
          'Import is read-only: notes are read, nothing on the server is modified. The access token is used for this import only and is never saved.',
    },
    'memosServerAddress': {'zh': '服务器地址', 'en': 'Server address'},
    'memosAccessToken': {'zh': '访问令牌', 'en': 'Access token'},
    'memosAccessTokenHint': {
      'zh': '在 Memos 的「设置 → 访问令牌」里生成',
      'en': 'Create one in Memos under Settings → Access tokens',
    },
    'memosReadScope': {'zh': '读取上限', 'en': 'Read limit'},
    'memosReadScopeHint': {
      'zh': '这是本次要读取的完整清单上限。清单没读全就整次不写库，可以调大上限后重试。',
      'en':
          'This is the limit for the complete note list. If the list does not fit, nothing is written and you can raise the limit and retry.',
    },
    'memosScopeRecent': {'zh': '最多 100 条', 'en': 'Up to 100'},
    'memosScopeExtended': {'zh': '最多 500 条', 'en': 'Up to 500'},
    'memosScopeEverything': {
      'zh': '最多 2 万条',
      'en': 'Up to 20,000',
    },
    'memosImportStart': {'zh': '开始导入', 'en': 'Start import'},
    'memosImportRunning': {'zh': '正在导入…', 'en': 'Importing…'},
    'memosImportFinished': {'zh': '导入完成', 'en': 'Import finished'},
    'memosImportNoop': {
      'zh': '没有需要导入的新笔记',
      'en': 'No new notes to import',
    },
    'memosImportFailed': {
      'zh': '导入失败，可稍后重试',
      'en': 'Import failed, you can retry later',
    },
    'memosImportResultTitle': {'zh': '导入结果', 'en': 'Import result'},
    'memosImportFailedTitle': {'zh': '导入未完成', 'en': 'Import not completed'},
    'memosServerRequired': {
      'zh': '请填写服务器地址',
      'en': 'Please enter the server address',
    },
    'memosTokenRequired': {
      'zh': '请填写访问令牌',
      'en': 'Please enter the access token',
    },
    'memosStatInserted': {'zh': '新增', 'en': 'Added'},
    'memosStatSkipped': {
      'zh': '跳过（已导入或已在回收站）',
      'en': 'Skipped (already imported or trashed)',
    },
    'memosStatRepairedAttachments': {
      'zh': '已补回附件的笔记',
      'en': 'Notes with repaired attachments',
    },
    'memosStatAttachments': {
      'zh': '已保存附件',
      'en': 'Attachments saved',
    },
    'memosStatReferences': {
      'zh': '已改写引用',
      'en': 'References rewritten',
    },
    'memosStatUnresolvedRefs': {
      'zh': '未找到目标的引用',
      'en': 'References without a target',
    },
    'memosStatFailedAttachments': {
      'zh': '附件不齐而整条跳过',
      'en': 'Notes skipped for incomplete attachments',
    },
    'memosHeadlineNoop': {
      'zh': '服务器上没有需要导入的新笔记。',
      'en': 'The server has no new notes to import.',
    },
    'memosHeadlineCompleted': {
      'zh': '已从 {server} 读取并导入。',
      'en': 'Read and imported from {server}.',
    },
    'memosHeadlineIncomplete': {
      'zh': '笔记清单没有读完（{scope}），为避免导入残缺数据，这次一条都没有写入。',
      'en':
          'The note list was not fully read ({scope}). Nothing was written, to avoid importing an incomplete set.',
    },
    'memosHeadlineFailedList': {
      'zh': '读取笔记清单失败，这次一条都没有写入。',
      'en': 'Reading the note list failed. Nothing was written.',
    },
    'memosHeadlineWriteFailed': {
      'zh': '写入本地数据库失败，改动已回滚，可以直接重试。',
      'en':
          'Writing to the local database failed. Changes were rolled back; you can retry directly.',
    },
    'memosHeadlineConnectFailed': {
      'zh': '无法连接到服务器，请检查地址与访问令牌。',
      'en': 'Could not reach the server. Check the address and access token.',
    },
    'exportTab': {'zh': '导出备份', 'en': 'Export'},
    'importTab': {'zh': '导入历史', 'en': 'Import'},
    'backupInfoTitle': {'zh': '备份信息', 'en': 'Backup Info'},
    'lastBackupTime': {'zh': '上次备份', 'en': 'Last Backup'},
    'neverBackedUp': {'zh': '从未备份', 'en': 'Never Backed Up'},
    'backupSizeLabel': {'zh': '备份大小', 'en': 'Backup Size'},
    'exportOptionsTitle': {'zh': '导出选项', 'en': 'Export Options'},
    'exportFormatLabel': {'zh': '导出格式', 'en': 'Export Format'},
    'includeImagesLabel': {'zh': '包含图片', 'en': 'Include Images'},
    'includeImagesDescription': {
      'zh': '所有格式都会打包为 ZIP，图片文件一并放进去',
      'en': 'All formats are packed as ZIP with images included',
    },
    'includeVideosLabel': {'zh': '包含视频', 'en': 'Include Videos'},
    'includeVideosDescription': {
      'zh': '视频也一并打包；备份包会明显变大，单段超过 150MB 会跳过',
      'en':
          'Pack videos too; the archive grows a lot and clips over 150MB are skipped',
    },
    'includeRecordingsLabel': {'zh': '包含录音', 'en': 'Include Recordings'},
    'includeRecordingsDescription': {
      'zh': '把笔记里的录音一并打包进备份 ZIP；关闭后备份只含文字，不含录音',
      'en':
          'Pack note recordings into the backup ZIP; turn off to back up text only',
    },
    'includeTagsLabel': {'zh': '包含标签', 'en': 'Include Tags'},
    'includeTagsDescription': {'zh': '保留笔记的标签信息', 'en': 'Keep tag information'},
    'encryptionOptionsTitle': {'zh': '加密选项', 'en': 'Encryption Options'},
    'encryptBackupLabel': {'zh': '加密备份', 'en': 'Encrypt Backup'},
    'encryptBackupDescription': {
      'zh': '使用密码加密您的备份文件',
      'en': 'Encrypt your backup with password',
    },
    'encryptVideosWarning': {
      'zh': '加密会把整个备份包再转一次 Base64，视频较大时容易失败；大视频建议改用 WebDAV 备份',
      'en':
          'Encryption re-encodes the archive as Base64; large videos may fail. Prefer WebDAV for big videos.',
    },
    'startExportButton': {'zh': '导出备份', 'en': 'Export Backup'},

    // ===== AI设置页面 =====
    'enableAIAssistant': {'zh': '启用AI助手', 'en': 'Enable AI Assistant'},
    'aiAssistantDescription': {
      'zh': '开启后可使用AI辅助功能',
      'en': 'Enable AI-powered features',
    },
    'apiAddressLabel': {'zh': 'API地址', 'en': 'API Address'},
    'apiKeyLabel': {'zh': 'API密钥', 'en': 'API Key'},

    // ===== 随机回顾页面 =====
    'randomReviewTitle': {'zh': '随机回顾', 'en': 'Random Review'},
    'noNotesToReview': {'zh': '没有可回顾的笔记', 'en': 'No notes to review'},
    'reviewSettings': {'zh': '回顾设置', 'en': 'Review Settings'},
    'reviewTimeRange': {'zh': '回顾时间范围：', 'en': 'Review Time Range:'},
    'reviewNotesCount': {'zh': '每批条数：', 'en': 'Notes per Batch:'},
    'all': {'zh': '全部', 'en': 'All'},
    'days': {'zh': '天', 'en': 'days'},
    'items': {'zh': '条', 'en': ''},
    'lastEdited': {'zh': '最后编辑', 'en': 'Last Edited'},
    'itemsNote': {'zh': '条笔记', 'en': 'notes'},

    // ===== 反馈页面补充 =====
    'feedbackTitle': {'zh': '意见反馈', 'en': 'Feedback'},
    'feedbackWelcome': {
      'zh': '我们致力于为您提供最好的体验。您的每一个建议和反馈，都是我们前进的动力！',
      'en':
          'We are committed to providing you with the best experience. Every suggestion and feedback is our driving force!',
    },
    'enterEmailOrWechat': {
      'zh': '请输入您的邮箱或微信号（选填）',
      'en': 'Enter your email or WeChat (optional)',
    },
    'enterFeedbackContent': {'zh': '请输入您的反馈内容', 'en': 'Enter your feedback'},
    'sending': {'zh': '发送中...', 'en': 'Sending...'},
    'developerEmail': {'zh': '开发团队邮箱：', 'en': 'Developer Email: '},
    'feedbackResponseTime': {
      'zh': '我们会在 1-3 个工作日内回复您的反馈',
      'en': 'We will respond to your feedback within 1-3 business days',
    },
    'complete': {'zh': '完成', 'en': 'Complete'},

    // ===== 通用计量单位 =====
    'dayUnit': {'zh': '天', 'en': 'day(s)'},
    'noteUnit': {'zh': '条', 'en': ''},

    // ===== 导出导入补充 =====
    'importSuccess': {'zh': '导入成功', 'en': 'Import Success'},
    'importing': {'zh': '导入中...', 'en': 'Importing...'},
    'dataImported': {'zh': '数据已成功导入', 'en': 'Data imported successfully'},

    // ===== 服务器信息页面 =====
    'enabled': {
      'zh': '已启用',
      'en': 'Enabled',
    },
    'disabled': {
      'zh': '未启用',
      'en': 'Disabled',
    },

    // ===== 通知页面 =====
    'clear': {'zh': '清除', 'en': 'Clear'},
    'markAllRead': {'zh': '全部已读', 'en': 'Mark All Read'},
    'noNotifications': {'zh': '暂无通知', 'en': 'No notifications'},
    'earlier': {'zh': '更早', 'en': 'Earlier'},
    'notificationDeleted': {'zh': '已删除通知', 'en': 'Notification deleted'},
    'refreshNotificationsFailed': {
      'zh': '刷新通知失败，请检查网络连接',
      'en': 'Failed to refresh notifications, please check network',
    },
    'noReadNotificationsToDelete': {
      'zh': '没有已读通知可清除',
      'en': 'No read notifications to delete',
    },
    'clearReadNotifications': {
      'zh': '清除已读通知',
      'en': 'Clear Read Notifications',
    },
    'confirmClearReadNotifications': {
      'zh': '确定要清除 {count} 条已读通知吗？此操作不可恢复。',
      'en': 'Clear {count} read notifications? This cannot be undone.',
    },
    'notificationsCleared': {
      'zh': '已清除 {count} 条通知',
      'en': 'Cleared {count} notifications',
    },
    'clearFailed': {'zh': '清除失败', 'en': 'Clear failed'},
    'syncWarning': {
      'zh': '同步警告: 距离上次同步已超过{hours}小时',
      'en': 'Sync warning: {hours} hours since last sync',
    },
    'syncFailedMessage': {'zh': '同步失败', 'en': 'Sync failed'},
    'protocol': {'zh': '协议', 'en': 'Protocol'},
    'dnsResolutionSuccess': {
      'zh': 'DNS解析成功，耗时: {ms}ms',
      'en': 'DNS resolution successful, {ms}ms',
    },
    'testingAPIConnection': {
      'zh': '测试API连接...',
      'en': 'Testing API connection...',
    },
    'apiConnectionSuccess': {
      'zh': 'API连接成功，响应时间: {ms}ms',
      'en': 'API connection successful, {ms}ms',
    },

    // ===== 导入导出页面补充 =====
    'fileName': {'zh': '文件名', 'en': 'File name'},
    'shareBackupFile': {'zh': '分享备份文件', 'en': 'Share backup file'},
    'saveToDevice': {'zh': '保存到设备', 'en': 'Save to device'},
    'shareFailed': {'zh': '分享失败: 文件不存在', 'en': 'Share failed: File not found'},
    'selectExportMethod': {'zh': '选择导出方式', 'en': 'Select Export Method'},
    'selectHowToSaveExportedFile': {
      'zh': '请选择要如何保存导出的文件：',
      'en': 'Please select how to save the exported file:',
    },

    // ===== 时间分组 =====

    // ===== 帮助中心 =====
    'serverConnection': {'zh': '服务器连接', 'en': 'Server Connection'},

    // ===== 关于页面 =====
    'aboutInkPaper': {'zh': '关于InkPaper', 'en': 'About InkPaper'},
    'appTagline': {
      'zh': '记录是为了成为更好的自己',
      'en': 'Write to become a better you',
    },
    'appIntroduction': {
      'zh':
          'InkPaper 是一款本地优先的跨平台笔记应用，支持 Android 与 Windows 桌面端。笔记、标签和附件都保存在你自己的设备上，不需要账号，也不会自己联网；需要备份或换设备时，可以导出加密 ZIP 或同步到 WebDAV。',
      'en':
          'InkPaper is a local-first note app for Android and Windows desktop. Notes, tags, and attachments live on your own device, with no account and no background syncing. To back up or move to a new device, export an encrypted ZIP or sync to WebDAV.',
    },
    'appTechDescription': {
      'zh': '这些是当前版本已经开放的主要能力。全部数据都在本机数据库里，备份与恢复通过本地 ZIP 或 WebDAV 完成。',
      'en':
          'These are the main capabilities available in this version. All data lives in the local database, and backup or restore runs through a local ZIP or WebDAV.',
    },
    'technicalDetails': {
      'zh':
          '应用提供实时 Markdown 编辑、图片与附件、层级标签、全文搜索、提醒、随机回顾、WebDAV 同步、导入导出和可选 AI 功能。',
      'en':
          'It includes live Markdown editing, images and attachments, hierarchical tags, full-text search, reminders, random review, WebDAV sync, import/export, and optional AI features.',
    },
    'securityCommitment': {
      'zh':
          '笔记、标签和附件都保存在当前设备上，卸载或清除数据会一并删除；WebDAV 备份与 AI 相关配置由你主动设置，只有你自己打开的联网功能才会发请求。',
      'en':
          'Notes, tags, and attachments are stored on this device only and are deleted when the app is uninstalled or its data cleared. WebDAV backup and AI settings are configured by you, and only the network features you enable make requests.',
    },
    'coreFeaturesTitle': {'zh': '核心功能', 'en': 'Core Features'},
    'contactUs': {'zh': '联系我们', 'en': 'Contact Us'},
    'contactMessage': {
      'zh': '我们非常重视用户的反馈和建议。如果您有任何问题、意见或合作意向，请随时与我们联系。',
      'en':
          'We value your feedback and suggestions. If you have any questions, comments, or collaboration proposals, please feel free to contact us.',
    },
    'officialWebsite': {'zh': '官方网站', 'en': 'Official Website'},

    // ===== 功能标签 =====
    'markdownSupport': {'zh': 'Markdown支持', 'en': 'Markdown Support'},
    'intelligentTagSystem': {'zh': '层级标签', 'en': 'Nested Tags'},
    'fullTextSearch': {'zh': '全文搜索', 'en': 'Full-Text Search'},
    'randomReviewFeature': {'zh': '随机回顾', 'en': 'Random Review'},
    'dataStatistics': {'zh': '数据统计', 'en': 'Data Statistics'},
    'realtimeSync': {'zh': '本地优先', 'en': 'Local-first'},
    'localEncryption': {'zh': '本地加密', 'en': 'Local Encryption'},
    'multiTheme': {'zh': '多主题切换', 'en': 'Multi-Theme'},
    'offlineUse': {'zh': '离线使用', 'en': 'Offline Use'},
    'dataExport': {'zh': '数据导出', 'en': 'Data Export'},
    'imageManagement': {'zh': '图片管理', 'en': 'Image Management'},
    'privateDeployment': {'zh': '私有化部署', 'en': 'Private Deployment'},

    // ===== P3 清理批次：补全直写中文的 UI 文案 =====
    'addTag': {'zh': '添加标签', 'en': 'Add tag'},
    'tagNameHint': {'zh': '输入标签名称...', 'en': 'Enter tag name...'},
    'expandOptions': {'zh': '展开选项', 'en': 'More options'},
    'notionTokenHint': {
      'zh': '输入 Notion Integration Token',
      'en': 'Enter Notion Integration Token',
    },
    'aiInsight': {'zh': 'AI 洞察', 'en': 'AI Insights'},
    'zoomIn': {'zh': '放大', 'en': 'Zoom in'},
    'zoomOut': {'zh': '缩小', 'en': 'Zoom out'},
    'reviewWidgetRefreshTitle': {
      'zh': '随机回顾刷新',
      'en': 'Random Review Refresh',
    },
    'reviewWidgetRefreshSubtitle': {
      'zh': '控制随机回顾小组件多久换一条内容',
      'en': 'How often the random review widget shows a new note',
    },
    'reviewWidgetRangeTitle': {'zh': '随机回顾范围', 'en': 'Random Review Range'},
    'reviewWidgetRangeSubtitle': {
      'zh': '控制小组件优先从多久以前的笔记里抽取',
      'en': 'How far back the widget picks notes from',
    },
    'more': {'zh': '更多', 'en': 'More'},
    'refreshBatch': {'zh': '换一批', 'en': 'Shuffle'},
    'openSourceRepo': {'zh': '开源仓库', 'en': 'Source Repository'},
    'connectServer': {'zh': '接入服务器', 'en': 'Connect Server'},
    'enterBackupPassword': {'zh': '输入备份密码', 'en': 'Enter backup password'},
    'backupPassword': {'zh': '备份密码', 'en': 'Backup password'},
    'importFromLocalFile': {
      'zh': '从本地文件导入',
      'en': 'Import from local file',
    },
    'selectBackupFile': {
      'zh': '选择设备上的备份文件',
      'en': 'Pick a backup file on this device',
    },
    'syncFromCloud': {'zh': '从云端同步', 'en': 'Sync from cloud'},
    'syncWithCloudData': {'zh': '与云端数据同步', 'en': 'Sync with cloud data'},

    // ===== 导入导出页面补充 =====
    'importDescription': {'zh': '导入说明', 'en': 'Import Description'},
    'supportedFormatsDescription': {
      'zh': '支持导入以下格式的备份文件：',
      'en': 'Supported import formats:',
    },
    'markdownBatchImport': {
      'zh': '支持批量导入Markdown文件',
      'en': 'Batch import Markdown files supported',
    },
    'txtImportDescription': {
      'zh': '纯文本文件将作为单独笔记导入',
      'en': 'Text files will be imported as separate notes',
    },
    'jsonBackupDescription': {
      'zh': '标准备份格式，笔记 ID 与时间一并保留',
      'en': 'Standard backup, keeps note IDs and timestamps',
    },
    'zipBackupDescription': {
      'zh': '四种格式的导出都是 ZIP 包，正文和图片在一起',
      'en': 'All four formats export a ZIP with notes and images',
    },
    'importWarning': {
      'zh': '导入操作可能会影响现有数据，建议先备份当前数据',
      'en': 'Import may affect existing data, backup recommended',
    },
    'overwriteExistingNotes': {
      'zh': '覆盖现有笔记',
      'en': 'Overwrite Existing Notes',
    },
    'overwriteDescription': {
      'zh': '如果导入的笔记与现有笔记ID相同，则覆盖现有笔记',
      'en': 'Overwrite notes if IDs match',
    },
    'importAsNewNotes': {'zh': '作为新笔记导入', 'en': 'Import as New Notes'},
    'importAsNewDescription': {
      'zh': '所有导入的笔记将作为新笔记添加，不会影响现有笔记',
      'en': 'All imported notes will be added as new notes',
    },
    'importHistory': {'zh': '导入历史', 'en': 'Import History'},
    'refreshImportHistory': {'zh': '刷新导入历史', 'en': 'Refresh Import History'},
    'noImportHistory': {'zh': '暂无导入历史记录', 'en': 'No import history'},
    'setPassword': {'zh': '设置密码', 'en': 'Set Password'},
    'rememberPasswordWarning': {
      'zh': '请记住您的密码，如果忘记将无法恢复备份数据',
      'en': 'Remember your password, lost passwords cannot be recovered',
    },
    'exporting': {'zh': '导出中...', 'en': 'Exporting...'},

    // ===== 数据清理页面补充 =====
    'cleanCacheConfirm': {
      'zh': '此操作将清除应用缓存，可能会影响短期使用体验。是否继续？',
      'en':
          'This will clear app cache and may affect short-term user experience. Continue?',
    },
    'cacheCleanedSuccess': {'zh': '缓存已清理', 'en': 'Cache cleared'},
    'cleanCacheFailed': {'zh': '清理缓存失败', 'en': 'Failed to clear cache'},
    'imagesCleanedSuccess': {'zh': '图片已清理', 'en': 'Images cleared'},
    'cleanImagesFailed': {'zh': '清理图片失败', 'en': 'Failed to clear images'},
    'confirmReset': {'zh': '确认重置', 'en': 'Confirm Reset'},
    'resetSettingsConfirm': {
      'zh': '此操作将重置所有应用设置到默认状态，但不会删除笔记数据。是否继续？',
      'en':
          "This will reset all app settings to default, but won't delete notes. Continue?",
    },
    'settingsResetSuccess': {'zh': '应用设置已重置', 'en': 'App settings reset'},
    'resetSettingsFailed': {'zh': '重置设置失败', 'en': 'Failed to reset settings'},
    'historyCleanedSuccess': {
      'zh': '导入导出历史已清理',
      'en': 'Import/export history cleared',
    },
    'cleanHistoryFailed': {'zh': '清理历史失败', 'en': 'Failed to clear history'},
    'cleanupOperations': {'zh': '清理操作', 'en': 'Cleanup Operations'},
    'advancedOperations': {'zh': '高级操作', 'en': 'Advanced Operations'},
    'cleanCache': {'zh': '清除缓存', 'en': 'Clean Cache'},
    'cleanCacheDescription': {
      'zh': '删除临时文件和缓存，不会影响笔记数据',
      'en': 'Delete temporary files and cache, will not affect note data',
    },
    'cleanUnusedImages': {'zh': '清理未使用图片', 'en': 'Clean Unused Images'},
    'cleanUnusedImagesDescription': {
      'zh': '卸载被删除笔记引用的图片文件',
      'en': 'Remove images from deleted notes',
    },
    'cleanImportExportHistory': {
      'zh': '清理导入导出历史',
      'en': 'Clean Import/Export History',
    },
    'resetAppSettings': {'zh': '重置应用设置', 'en': 'Reset App Settings'},
    'deleteAllNotes': {'zh': '清理所有笔记', 'en': 'Delete All Notes'},

    // ===== 服务器信息页面 =====
    'notSynced': {'zh': '未同步', 'en': 'Not Synced'},
    'connected': {'zh': '已连接', 'en': 'Connected'},
    'connectionAbnormal': {'zh': '连接异常', 'en': 'Connection Abnormal'},
    'timeout': {'zh': '超时', 'en': 'Timeout'},
    'initializingServerConnection': {
      'zh': '初始化服务器连接页面...',
      'en': 'Initializing server connection page...',
    },
    'loggedInStatusDetected': {
      'zh': '检测到已登录状态',
      'en': 'Logged-in status detected',
    },
    'currentServer': {'zh': '当前服务器', 'en': 'Current server'},
    'usingProtocol': {'zh': '使用协议', 'en': 'Protocol'},
    'parseServerUrlFailed': {
      'zh': '解析服务器 URL 失败',
      'en': 'Failed to parse server URL',
    },

    // ===== 登录页面 =====
    'loginFailedCheckCredentials': {
      'zh': '登录失败，请检查账号密码和服务器地址',
      'en': 'Login failed, please check your credentials and server address',
    },
    'loginSuccessful': {'zh': '登录成功！', 'en': 'Login Successful!'},
    'welcomeBackPreparingSpace': {
      'zh': '欢迎回来！正在为您准备个人笔记空间...',
      'en': 'Welcome back! Preparing your personal note space...',
    },
    'intelligentNoteManagement': {
      'zh': '记录是为了成为更好的自己',
      'en': 'Write to become a better you',
    },
    'welcomeBack': {'zh': '欢迎回来', 'en': 'Welcome Back'},
    'continueCreativeJourney': {
      'zh': '继续您的创作之旅',
      'en': 'Continue your creative journey',
    },
    'createAccount': {'zh': '创建账户', 'en': 'Create Account'},
    'startYourCreativeJourney': {
      'zh': '开启您的创作之旅',
      'en': 'Start your creative journey',
    },
    'pleaseEnterUsername': {'zh': '请输入用户名', 'en': 'Please enter username'},
    'usernameNoSpaces': {
      'zh': '用户名不能包含空格',
      'en': 'Username cannot contain spaces',
    },
    'pleaseEnterPassword': {'zh': '请输入密码', 'en': 'Please enter password'},
    'passwordMinLength': {
      'zh': '密码至少需要6个字符',
      'en': 'Password must be at least 6 characters',
    },
    'server': {'zh': '服务器', 'en': 'Server'},
    'change': {'zh': '更改', 'en': 'Change'},
    'customize': {'zh': '自定义', 'en': 'Customize'},
    'saveAccountLocally': {
      'zh': '保存账号和密码到本地',
      'en': 'Save account and password locally',
    },
    'versionCompatibility': {
      'zh': '版本兼容性说明',
      'en': 'Version Compatibility Notes',
    },
    'serverAddress': {'zh': '服务器地址', 'en': 'Server Address'},
    'faq': {'zh': '常见问题', 'en': 'FAQ'},
    'answerYourQuestions': {'zh': '为您解答使用中的疑问', 'en': 'Answer your questions'},
    'whatIsServer': {'zh': '什么是服务器？', 'en': 'What is a server?'},
    'whatIsServerAnswer': {
      'zh': '服务器用于存储和同步您的笔记数据。请填写你自己部署的 Memos 服务器地址。',
      'en':
          'The server stores and syncs your notes. Enter the address of your own self-hosted Memos server.',
    },
    'howToSyncData': {'zh': '如何同步数据？', 'en': 'How to sync data?'},
    'howToSyncDataAnswer': {
      'zh': '登录后，您的笔记将自动同步到服务器。支持多端同步，在任何设备登录都能查看您的笔记。',
      'en':
          'After login, your notes will be automatically synced to the server. Multi-device sync is supported, you can view your notes on any device.',
    },

    // ===== 注册页面 =====
    'registrationSuccessful': {
      'zh': '注册成功！正在为您登录...',
      'en': 'Registration successful! Logging you in...',
    },
    'registrationFailed': {
      'zh': '注册失败，请检查信息后重试',
      'en': 'Registration failed, please check your information and try again',
    },
    'joinInkPaper': {'zh': '加入 InkPaper', 'en': 'Join InkPaper'},
    'startIntelligentNoteJourney': {
      'zh': '创建你的笔记空间',
      'en': 'Create your note space',
    },
    'startCreativeJourney': {
      'zh': '开启您的\n创作之旅',
      'en': 'Start Your\nCreative Journey',
    },
    'recordEachMoment': {
      'zh': '加入 InkPaper，记录每一个值得珍藏的时刻',
      'en': 'Join InkPaper, record every moment worth treasuring',
    },
    'usernameMinLength3': {
      'zh': '用户名至少需要3个字符',
      'en': 'Username must be at least 3 characters',
    },
    'usernameInvalidChars': {
      'zh': '用户名只能包含字母、数字、下划线和中文',
      'en':
          'Username can only contain letters, numbers, underscores and Chinese characters',
    },
    'passwordHint': {
      'zh': '至少8位，包含字母或数字',
      'en': 'At least 8 characters, containing letters or numbers',
    },
    'confirmPassword': {'zh': '确认密码', 'en': 'Confirm Password'},
    'pleaseConfirmPassword': {'zh': '请再次输入密码', 'en': 'Please confirm password'},
    'passwordMismatch': {'zh': '两次输入的密码不一致', 'en': 'Passwords do not match'},
    'autoLoginAfterRegistration': {
      'zh': '注册后自动登录',
      'en': 'Auto login after registration',
    },
    'betterExperience': {
      'zh': '为您提供更便捷的使用体验',
      'en': 'Provide you with a more convenient experience',
    },
    'startCreating': {'zh': '开始创作', 'en': 'Start Creating'},
    'alreadyHaveAccount': {
      'zh': '已有账号？立即登录',
      'en': 'Already have an account? Login now',
    },
    'howToRegister': {'zh': '如何注册账号？', 'en': 'How to register?'},
    'howToRegisterAnswer': {
      'zh': '填写用户名和密码（至少8位），勾选同意协议后点击"开始创作"即可注册。注册成功后将自动登录。',
      'en':
          'Fill in username and password (at least 8 characters), check the agreement box and click "Start Creating" to register. You will be automatically logged in after successful registration.',
    },
    'whatFeaturesSupported': {
      'zh': '笔记支持哪些功能？',
      'en': 'What features are supported?',
    },
    'whatFeaturesAnswer': {
      'zh': '支持富文本式编辑、Markdown 渲染、图片、标签、提醒、搜索、随机回顾和可选 AI 功能。',
      'en':
          'Supports rich-text-style editing, Markdown rendering, images, tags, reminders, search, random review, and optional AI features.',
    },
    'isDataSafe': {'zh': '数据安全吗？', 'en': 'Is data safe?'},
    'isDataSafeAnswer': {
      'zh': '我们使用加密传输保护您的数据安全。本地数据也经过安全存储。建议定期备份重要笔记。',
      'en':
          'We use encrypted transmission to protect your data security. Local data is also stored securely. Regular backups of important notes are recommended.',
    },
    'whatIfForgotPassword': {
      'zh': '忘记密码怎么办？',
      'en': 'What if I forget my password?',
    },
    'whatIfForgotPasswordAnswer': {
      'zh': '请联系你的服务器管理员重置密码。',
      'en': 'Please contact your server administrator to reset your password.',
    },
    'anyOtherQuestions': {'zh': '还有其他问题？', 'en': 'Any other questions?'},
    'viewHelpCenter': {'zh': '查看帮助中心', 'en': 'View Help Center'},

    // ===== Home页面 =====
    'createNoteFailed': {'zh': '创建笔记失败', 'en': 'Failed to create note'},
    'syncSuccess': {'zh': '同步成功', 'en': 'Sync successful'},
    'refreshSuccess': {'zh': '刷新成功', 'en': 'Refresh successful'},
    'refreshFailed': {'zh': '刷新失败', 'en': 'Refresh failed'},
    'periodicReview': {'zh': '周期回顾', 'en': 'Periodic Review'},
    'askNotes': {'zh': '问笔记', 'en': 'Ask notes'},
    'askNotesHint': {'zh': '问问你的笔记…', 'en': 'Ask your notes…'},
    'reviewGenerating': {'zh': '正在生成回顾…', 'en': 'Generating review…'},
    'reviewRegenerate': {'zh': '重新生成', 'en': 'Regenerate'},
    'reviewCopy': {'zh': '复制', 'en': 'Copy'},
    'periodicReviewCopied': {'zh': '已复制', 'en': 'Copied'},
    'reviewNoNotes': {'zh': '这个周期还没有笔记', 'en': 'No notes in this period'},
    'periodicReviewPrompt': {'zh': '回顾提示词', 'en': 'Review prompt'},
    'periodicReviewPromptHint': {
      'zh': '用于侧边栏「回顾」里的周回顾 / 月回顾，留空使用默认提示词',
      'en':
          'Used by the weekly/monthly review in the sidebar. Leave empty for default.',
    },
    'relatedNotes': {'zh': '相关笔记', 'en': 'Related'},
    'relatedNotesSameSource': {'zh': '共同来源', 'en': 'Shared source'},
    'findingRelatedNotes': {'zh': '正在查找相关笔记…', 'en': 'Finding related notes…'},
    'newestFirst': {'zh': '创建时间：从新到旧', 'en': 'Created: newest first'},
    'oldestFirst': {'zh': '创建时间：从旧到新', 'en': 'Created: oldest first'},
    'updatedTime': {'zh': '编辑时间：从新到旧', 'en': 'Edited: newest first'},
    'oldestEdited': {'zh': '编辑时间：从旧到新', 'en': 'Edited: oldest first'},
    'createFailed': {'zh': '创建失败', 'en': 'Create failed'},
    'addedFromShare': {'zh': '已添加来自分享的笔记', 'en': 'Added note from share'},
    'updateFailed': {'zh': '更新失败', 'en': 'Update failed'},
    'noteDeleted': {'zh': '笔记已删除', 'en': 'Note deleted'},
    'deleteFailed': {'zh': '删除失败', 'en': 'Delete failed'},
    'deleteNoteConfirmTitle': {'zh': '删除笔记', 'en': 'Delete note'},
    'deleteNoteConfirmBody': {
      'zh': '是否确认删除，删除笔记会移至回收站，30 天内可以前往回收站恢复',
      'en': 'Delete this note? It will be moved to Trash, where it can be '
          'restored within 30 days.',
    },
    'loadedAllNotes': {
      'zh': '已加载全部 {count} 条笔记',
      'en': 'Loaded all {count} notes',
    },

    // ===== 笔记详情页面 =====
    'unableToOpenLink': {'zh': '无法打开链接', 'en': 'Unable to open link'},
    'linkError': {'zh': '链接错误', 'en': 'Link error'},
    'noteUpdated': {'zh': '笔记已更新', 'en': 'Note updated'},
    'edit': {'zh': '编辑', 'en': 'Edit'},
    'copyContent': {'zh': '复制内容', 'en': 'Copy Content'},
    'notLoggedInOrAPINotInitialized': {
      'zh': '未登录或API服务未初始化',
      'en': 'Not logged in or API service not initialized',
    },
    'currentUserInfoEmpty': {
      'zh': '当前用户信息为空',
      'en': 'Current user information is empty',
    },
    'userInfoSyncSuccess': {
      'zh': '用户信息同步成功',
      'en': 'User information synchronized successfully',
    },
    'allAPIVersionsUpdateFailed': {
      'zh': '所有API版本更新失败',
      'en': 'All API versions failed to update',
    },
    'allPasswordUpdateFailed': {
      'zh': '所有API版本密码更新失败',
      'en': 'All API versions failed to update password',
    },

    // ===== 实验室页面 =====

    // AI 智能助手

    'testing': {'zh': '测试中', 'en': 'Testing'},

    'iKnow': {'zh': '我知道了', 'en': 'I Know'},

    // ===== AI设置页面 =====

    // ===== 设置页面 =====
    // 设置页标语：拆成「引导句 + 高亮句」两段排版，
    // key 名沿用历史命名，值已替换为当前标语。
    'waitPatiently': {'zh': '记录是为了', 'en': 'Write to become'},
    'poiseToResound': {'zh': '成为更好的自己', 'en': 'a better you'},

    // ===== NoteEditor Widget =====
    'editorPlaceholder': {'zh': '现在的想法是...', 'en': "What's on your mind..."},
    'saveFailed': {'zh': '保存失败', 'en': 'Save failed'},
    'selectImageFailed': {'zh': '选择图片失败', 'en': 'Failed to select image'},
    'noteNotFound': {'zh': '找不到要引用的笔记', 'en': 'Referenced note not found'},
    'pinned': {'zh': '置顶', 'en': 'Pinned'},
    'unpinned': {'zh': '取消置顶', 'en': 'Unpinned'},
    'later': {'zh': '稍后', 'en': 'Later'},

    // ===== 权限引导对话框 =====
    'permissionsReady': {'zh': '✅ 权限已就绪', 'en': '✅ Permissions Ready'},
    'permissionsRequired': {'zh': '需要权限', 'en': 'Permissions Required'},
    'allPermissionsGrantedMessage': {
      'zh': '所有权限已开启，可以正常使用提醒功能',
      'en': 'All permissions granted, reminders are ready to use',
    },
    'pleaseEnablePermissionsMessage': {
      'zh': '为了准时收到笔记提醒，请开启以下权限',
      'en':
          'To receive timely note reminders, please enable the following permissions',
    },
    'notificationPermission': {'zh': '通知权限', 'en': 'Notification Permission'},
    'allowAppNotifications': {
      'zh': '允许应用显示通知',
      'en': 'Allow app to show notifications',
    },
    'exactAlarm': {'zh': '精确闹钟', 'en': 'Exact Alarm'},
    'allowExactAlarmDescription': {
      'zh': '允许在特定时间触发提醒',
      'en': 'Allow reminders at specific times',
    },
    'backgroundRunning': {'zh': '后台运行', 'en': 'Background Running'},
    'allowBackgroundDescription': {
      'zh': '允许应用在后台保持活跃',
      'en': 'Allow app to stay active in background',
    },
    'openSettingsInstructions': {
      'zh': '点击下方"打开设置"按钮，在应用设置中开启权限后，点击"重新检查"',
      'en':
          'Click "Open Settings" below, enable permissions in app settings, then click "Recheck"',
    },
    'openSettings': {'zh': '打开设置', 'en': 'Open Settings'},
    'recheck': {'zh': '重新检查', 'en': 'Recheck'},
    'postponeSettings': {'zh': '稍后设置', 'en': 'Postpone'},

    // ===== NoteCard侧滑按钮 =====
    'noteCreatedSuccess': {'zh': '笔记已创建', 'en': 'Note created'},
    'sharePermissionConfirmation': {
      'zh': '分享权限确认',
      'en': 'Share Permission Confirmation',
    },
    'sharePermissionMessage': {
      'zh': '要分享此笔记，需要将其设置为公开状态。\n任何拥有链接的人都可以查看该笔记的内容。',
      'en':
          'To share this note, it needs to be set to public.\nAnyone with the link can view the note content.',
    },
    'confirmAndShare': {'zh': '确定并分享', 'en': 'Confirm and Share'},
    'savingImage': {'zh': '正在保存图片...', 'en': 'Saving image...'},
    'changeTime': {'zh': '修改时间', 'en': 'Change Time'},
    'selectDate': {'zh': '选择日期', 'en': 'Select Date'},
    'selectTime': {'zh': '选择时间', 'en': 'Select Time'},
    'timeUpdated': {'zh': '时间已更新', 'en': 'Time Updated'},
    'viewOriginalImage': {'zh': '查看原图', 'en': 'View Original'},
    'saveImage': {'zh': '保存图片', 'en': 'Save Image'},
    'loadingHDImage': {'zh': '正在加载高清原图...', 'en': 'Loading HD image...'},
    'imageLoadError': {'zh': '无法加载图片', 'en': 'Failed to load image'},
    'liveUnavailable': {'zh': '无法播放', 'en': "Can't play"},
    'cannotDisplayImage': {'zh': '无法显示图片', 'en': 'Cannot display image'},
    'timeUpdateFailed': {'zh': '时间更新失败', 'en': 'Time Update Failed'},
    'share': {'zh': '分享', 'en': 'Share'},
    'cancel': {'zh': '取消', 'en': 'Cancel'},
    'generatingShareLink': {
      'zh': '正在生成分享链接...',
      'en': 'Generating share link...',
    },
    'reviewCopiedShort': {'zh': '✨ 点评已复制', 'en': '✨ Review copied'},
    'aiReadingNote': {'zh': 'AI正在阅读笔记...', 'en': 'AI is reading...'},
    'startInsightWithCount': {
      'zh': '开始洞察 ({count} 条笔记)',
      'en': 'Start Insight ({count} notes)',
    },
    'loadFailed': {'zh': '加载失败', 'en': 'Load Failed'},
    'noteUnavailable': {
      'zh': '笔记不存在或已删除',
      'en': 'This note is missing or has been deleted',
    },
    'referenceTitle': {'zh': '引用标题', 'en': 'Reference title'},
    'retry': {'zh': '重试', 'en': 'Retry'},
    'homeTagFilterInherited': {
      'zh': '由 #{tag} 屏蔽',
      'en': 'Hidden by #{tag}',
    },

    // ===== 版本更新 =====
    'latestVersion': {
      'zh': '最新版本：{version}',
      'en': 'Latest version: {version}',
    },

    // ===== 分享相关 =====
    'sharedText': {'zh': '收到分享的文本', 'en': 'Received shared text'},
    'sharedImagesCount': {
      'zh': '来自分享的图片 ({count}张)',
      'en': 'Shared images ({count})',
    },

    // ===== 排序和筛选 =====

    // ===== 登录状态 =====
    'online': {'zh': '在线', 'en': 'Online'},
    'offline': {'zh': '离线', 'en': 'Offline'},
    'clearLocalData': {'zh': '清空本地数据', 'en': 'Clear Local Data'},
    'keepLocalData': {'zh': '保留本地数据', 'en': 'Keep Local Data'},

    // ===== 功能菜单 =====

    // ===== AI洞察相关 =====
    'keywords': {'zh': '关键词', 'en': 'Keywords'},

    // ===== 权限和设置提示 =====
    'permissionRequired': {
      'zh': '需要通知权限',
      'en': 'Notification Permission Required',
    },
    'view': {'zh': '查看', 'en': 'View'},

    // ===== 通知相关 =====

    // ===== 时间相关 =====
    'last7Days': {'zh': '近7天', 'en': 'Last 7 Days'},
    'last30Days': {'zh': '近30天', 'en': 'Last 30 Days'},

    // ===== 笔记详情页 =====
    'noteDetail': {'zh': '笔记详情', 'en': 'Note Details'},
    'linkNote': {'zh': '链接', 'en': 'Link'},
    'referenceDetails': {'zh': '引用详情', 'en': 'Reference Details'},
    'detailedInfo': {'zh': '详细信息', 'en': 'Detailed Info'},
    'noteHistory': {'zh': '历史版本', 'en': 'Version History'},
    'noHistory': {'zh': '暂无历史版本', 'en': 'No version history'},
    'noHistoryHint': {
      'zh': '每次保存和编辑过程都会自动留档，\n最多保留 20 份、30 天内的版本',
      'en':
          'Snapshots are taken on save and while editing.\nUp to 20 versions within 30 days are kept.',
    },
    'restoreVersion': {'zh': '恢复此版本', 'en': 'Restore This Version'},
    'versionRestored': {'zh': '已恢复该版本', 'en': 'Version restored'},
    'createdTime': {'zh': '创建时间', 'en': 'Created Time'},
    'characterCount': {'zh': '字符数量', 'en': 'Character Count'},
    'characters': {'zh': '字符', 'en': 'characters'},
    'tagCount': {'zh': '标签数量', 'en': 'Tag Count'},
    'shareImage': {'zh': '分享图片', 'en': 'Share Image'},

    // ===== AI提示词 =====

    // ===== 笔记编辑器 =====
    'image': {'zh': '图片', 'en': 'Image'},
    'addNoteReference': {'zh': '添加笔记引用', 'en': 'Add Note Reference'},
    'selectNoteToReference': {
      'zh': '选择要引用的笔记，建立笔记间的关联关系',
      'en': 'Select a note to reference and create connections',
    },
    'noNotesToReference': {'zh': '暂无笔记可引用', 'en': 'No notes to reference'},
    'noMatchingNotes': {'zh': '没有找到相关笔记', 'en': 'No matching notes found'},

    // ===== NoteCard相关 =====
    'expand': {'zh': '展开', 'en': 'Expand'},
    'collapse': {'zh': '收起', 'en': 'Collapse'},
    'fullText': {'zh': '展开', 'en': 'Expand'},

    // ===== Preferences相关 =====
    'unknown': {'zh': '未知', 'en': 'Unknown'},
    'syncInterval': {'zh': '同步间隔', 'en': 'Sync Interval'},
    'rememberPasswordEnabled': {
      'zh': '已同时开启记住密码功能',
      'en': 'Remember password enabled',
    },

    // ===== AccountInfo相关 =====
    'avatarUpdated': {'zh': '头像已更新', 'en': 'Avatar updated'},
    'modifyNickname': {'zh': '修改昵称', 'en': 'Modify Nickname'},
    'pleaseEnterNewNickname': {
      'zh': '请输入新的昵称',
      'en': 'Please enter new nickname',
    },
    'nicknameUpdateSuccess': {
      'zh': '昵称更新成功',
      'en': 'Nickname updated successfully',
    },
    'nicknameUpdateFailed': {'zh': '昵称更新失败', 'en': 'Failed to update nickname'},
    'modifyEmail': {'zh': '修改邮箱', 'en': 'Modify Email'},
    'pleaseEnterNewEmail': {
      'zh': '请输入新的邮箱地址',
      'en': 'Please enter new email address',
    },
    'userInfoSyncFailed': {'zh': '同步失败', 'en': 'Sync failed'},
    'resourceServiceNotInitialized': {
      'zh': '资源服务未初始化',
      'en': 'Resource service is not initialized',
    },
    'uploadedAvatarUrlMissing': {
      'zh': '无法获取上传的头像URL',
      'en': 'Unable to get uploaded avatar URL',
    },
    'uploadAvatarFailed': {
      'zh': '上传头像失败',
      'en': 'Failed to upload avatar',
    },
    'emailUpdateSuccess': {
      'zh': '邮箱更新成功',
      'en': 'Email updated successfully',
    },
    'emailUpdateFailed': {
      'zh': '邮箱更新失败',
      'en': 'Failed to update email',
    },
    'currentPasswordLabel': {'zh': '当前密码', 'en': 'Current password'},
    'enterCurrentPassword': {
      'zh': '请输入当前密码',
      'en': 'Please enter current password',
    },
    'enterNewPassword': {
      'zh': '请输入新密码',
      'en': 'Please enter new password',
    },
    'enterNewPasswordWithMin': {
      'zh': '请输入新密码（至少3位）',
      'en': 'Please enter new password (at least 3 characters)',
    },
    'confirmNewPassword': {'zh': '确认新密码', 'en': 'Confirm new password'},
    'enterNewPasswordAgain': {
      'zh': '请再次输入新密码',
      'en': 'Please enter new password again',
    },
    'newPasswordTooShort': {
      'zh': '新密码至少需要3位',
      'en': 'New password must be at least 3 characters',
    },
    'newPasswordMismatch': {
      'zh': '两次输入的新密码不一致',
      'en': 'The new passwords do not match',
    },
    'newPasswordSameAsCurrent': {
      'zh': '新密码不能与当前密码相同',
      'en': 'New password cannot be the same as current password',
    },
    'passwordUpdateSuccessRelogin': {
      'zh': '密码修改成功，请重新登录',
      'en': 'Password updated. Please log in again.',
    },
    'passwordUpdateFailedCheckCurrent': {
      'zh': '密码修改失败，请检查当前密码是否正确',
      'en': 'Failed to update password. Please check the current password.',
    },
    'passwordUpdateFailed': {
      'zh': '密码修改失败',
      'en': 'Failed to update password',
    },
    'routeErrorTitle': {'zh': '错误', 'en': 'Error'},
    'invalidTagName': {'zh': '标签名称无效', 'en': 'Invalid tag name'},
    'pageLoadFailed': {'zh': '页面加载失败', 'en': 'Failed to load page'},
    'pageNotFound': {'zh': '页面未找到', 'en': 'Page not found'},
    'pageLost': {'zh': '哎呀，页面走丢了!', 'en': 'This page is missing.'},
    'requestPath': {'zh': '请求路径: {path}', 'en': 'Request path: {path}'},
    'saveImageToGallery': {
      'zh': '保存图片到相册',
      'en': 'Save image to Photos',
    },
    'storagePermissionRequiredForImage': {
      'zh': '需要存储权限才能保存图片',
      'en': 'Storage permission is required to save images',
    },
    'imageSavedToGallery': {
      'zh': '图片已保存到相册',
      'en': 'Image saved to Photos',
    },
    'saveImageFailed': {'zh': '保存图片失败', 'en': 'Failed to save image'},
    'downloadImageFailed': {
      'zh': '下载图片失败',
      'en': 'Failed to download image',
    },
    'imageDataEmpty': {'zh': '图片数据为空', 'en': 'Image data is empty'},
    'imagePathInvalid': {
      'zh': '图片路径已失效',
      'en': 'Image path is no longer valid',
    },
    'imageNotFound': {'zh': '图片不存在', 'en': 'Image not found'},
    'referenceNoteMissing': {
      'zh': '引用的笔记不存在或已被删除 (ID: {id})',
      'en': 'The referenced note does not exist or was deleted (ID: {id})',
    },
    'addLink': {'zh': '添加链接', 'en': 'Add link'},
    'displayText': {'zh': '显示文字', 'en': 'Display text'},
    'linkAddress': {'zh': '链接地址', 'en': 'Link URL'},

    // ===== SnackBarUtils相关 =====
    'connectionTimeout': {
      'zh': '连接超时，请检查网络或稍后重试',
      'en': 'Connection timeout, please check network or try again later',
    },

    // ===== DatabaseService相关 =====

    // ===== 引用关系相关 =====
    'referenceRelations': {'zh': '引用关系', 'en': 'Reference Relations'},
    'referenceCreated': {'zh': '引用关系已创建', 'en': 'Reference created'},
    'referenceFailed': {'zh': '引用失败', 'en': 'Reference failed'},
    'references': {'zh': '引用关系', 'en': 'References'},

    // ===== 侧滑操作 =====
    'reminder': {'zh': '提醒', 'en': 'Remind'},

    // ===== 关于我们 =====
    'emailAddress': {'zh': '电子邮件', 'en': 'Email Address'},
    'wechat': {'zh': '微信', 'en': 'WeChat'},

    // ===== 导入导出 =====
    'selectImportMethod': {'zh': '选择导入方式', 'en': 'Select Import Method'},

    // ===== 笔记详情页-提醒相关 =====
    'reminderSet': {'zh': '提醒已设置', 'en': 'Reminder Set'},
    'setReminder': {'zh': '设置提醒', 'en': 'Set Reminder'},
    'currentReminderTime': {'zh': '当前提醒时间', 'en': 'Current Reminder Time'},
    'enableNotificationFirst': {
      'zh': '请先开启通知权限才能设置提醒',
      'en': 'Please enable notification permission first',
    },
    'reminderTimeMustBeFuture': {
      'zh': '提醒时间必须在未来',
      'en': 'Reminder time must be in the future',
    },

    // ===== 笔记详情页-详细信息 =====

    // ===== 笔记详情页-分享相关 =====
    'linkCopied': {'zh': '链接已复制', 'en': 'Link copied'},
    'generateShareLinkFailed': {
      'zh': '生成分享链接失败，请稍后再试',
      'en': 'Failed to generate share link, please try again later',
    },
    'serverUrlEmpty': {'zh': '服务器地址为空', 'en': 'Server URL is empty'},

    // ===== 数据清理页面 =====
    'resetSettingsDescription': {
      'zh': '将所有应用设置恢复到默认状态，不会删除笔记数据',
      'en': 'Reset all app settings to default, note data will not be deleted',
    },

    // ===== AI设置页面 =====

    // ===== 首页其他 =====

    // ===== Flomo导入页面 =====
    'flomoNoteImport': {'zh': 'Flomo 笔记导入', 'en': 'Flomo Note Import'},
    'importInstructions': {'zh': '导入说明', 'en': 'Import Instructions'},
    'flomoImportStep1': {
      'zh': '1. 在 Flomo 应用中，进入"设置 > 账号详情 > 导出所有数据"',
      'en': '1. In Flomo app, go to "Settings > Account > Export All Data"',
    },
    'flomoImportStep2': {
      'zh': '2. 导出后会得到一个包含 HTML 文件和 file 目录的文件夹',
      'en':
          '2. You will get a folder containing HTML files and a file directory',
    },
    'flomoImportStep3': {
      'zh': '3. 📁 把整个导出文件夹解压到手机的下载目录或存储根目录',
      'en':
          '3. 📁 Unzip the entire export folder into the Downloads folder or storage root',
    },
    'flomoImportStep4': {
      'zh': '4. 点击下方"选择Flomo导出文件夹"按钮',
      'en': '4. Tap "Select Flomo Export Folder" button below',
    },
    'flomoImportStep5': {
      'zh': '5. 标签会自动识别（以 # 开头的文本）',
      'en': '5. Tags will be auto-detected (text starting with #)',
    },
    'flomoExportWarning': {
      'zh': 'Flomo 每 7 天只能导出一次，请妥善保管导出的文件',
      'en':
          'Flomo can only export once every 7 days, please keep the exported files safe',
    },
    'selectFile': {'zh': '选择文件', 'en': 'Select File'},
    'selectFlomoExportFolder': {
      'zh': '选择 Flomo 导出文件夹',
      'en': 'Select Flomo Export Folder',
    },
    'imageFileMissing': {'zh': '图片文件缺失', 'en': 'Image Files Missing'},
    'possibleReasons': {'zh': '可能原因：', 'en': 'Possible reasons:'},
    'htmlAndFileSeparated': {
      'zh': '• HTML文件和file目录不在同一位置',
      'en': '• HTML file and file directory are separated',
    },
    'fileFolderMoved': {
      'zh': '• file目录被移动或删除',
      'en': '• file directory was moved or deleted',
    },
    'exportDataIncomplete': {
      'zh': '• 导出数据不完整',
      'en': '• Export data is incomplete',
    },
    'solutionTip': {'zh': '💡 解决方法：', 'en': '💡 Solution:'},
    'ensureHtmlAndFile': {
      'zh': '1. 确保Flomo导出的HTML文件和file目录在同一文件夹中',
      'en': '1. Ensure HTML file and file directory are in the same folder',
    },
    'reselectFolder': {
      'zh': '2. 重新点击"选择Flomo导出文件夹"，选择包含HTML和file目录的整个文件夹',
      'en': '2. Re-select the folder containing both HTML and file directory',
    },
    'doNotMoveFiles': {
      'zh': '3. 不要单独移动HTML文件或file目录',
      'en': '3. Do not move HTML file or file directory separately',
    },
    'importOptions': {'zh': '导入选项', 'en': 'Import Options'},
    'preserveTags': {'zh': '保留标签', 'en': 'Preserve Tags'},
    'preserveTagsDesc': {
      'zh': '将 Flomo 中的 # 标签导入为笔记标签',
      'en': 'Import # tags from Flomo as note tags',
    },
    'preserveTime': {'zh': '保留时间', 'en': 'Preserve Time'},
    'preserveTimeDesc': {
      'zh': '尽可能保留笔记的创建时间',
      'en': 'Preserve note creation time if possible',
    },
    'importAsNew': {'zh': '作为新笔记导入', 'en': 'Import as New Notes'},
    'importAsNewDesc': {
      'zh': '所有导入的笔记将作为新笔记添加',
      'en': 'All imported notes will be added as new notes',
    },
    'importImages': {'zh': '导入图片', 'en': 'Import Images'},
    'importImagesDesc': {
      'zh': '导入笔记中的图片附件（图片会被复制到本地存储）',
      'en': 'Import image attachments (images will be copied to local storage)',
    },
    'smartDeduplication': {'zh': '智能去重', 'en': 'Smart Deduplication'},
    'detectDuplicates': {'zh': '检测重复笔记', 'en': 'Detect Duplicates'},
    'detectDuplicatesDesc': {
      'zh': '基于内容和时间智能识别重复笔记',
      'en': 'Intelligently detect duplicates based on content and time',
    },
    'whenDuplicatesFound': {'zh': '发现重复笔记时：', 'en': 'When duplicates found:'},
    'autoSkip': {'zh': '自动跳过', 'en': 'Auto Skip'},
    'autoSkipDesc': {
      'zh': '静默跳过所有重复笔记',
      'en': 'Silently skip all duplicates',
    },
    'askMe': {'zh': '询问我', 'en': 'Ask Me'},
    'askMeDesc': {
      'zh': '让我选择要导入哪些重复笔记（推荐）',
      'en': 'Let me choose which duplicates to import (recommended)',
    },
    'importAll': {'zh': '全部导入', 'en': 'Import All'},
    'importAllDesc': {
      'zh': '忽略重复检测，全部作为新笔记导入',
      'en': 'Ignore duplicates, import all as new notes',
    },
    'notePreview': {'zh': '笔记预览（前5条）', 'en': 'Note Preview (First 5)'},
    'startImport': {'zh': '开始导入', 'en': 'Start Import'},
    'dirNotExist': {'zh': '目录不存在', 'en': 'Directory does not exist'},
    'selectFolderFailed': {
      'zh': '选择文件夹失败',
      'en': 'Failed to select folder',
    },
    'fileNotExist': {'zh': '文件不存在', 'en': 'File does not exist'},
    'selectFileFailed': {
      'zh': '选择文件失败',
      'en': 'Failed to select file',
    },
    'previewFileFailed': {
      'zh': '预览文件失败',
      'en': 'Failed to preview file',
    },
    'noValidNotesInFile': {
      'zh': '文件中没有找到有效的笔记内容',
      'en': 'No valid notes found in file',
    },
    'pleaseSelectFileFirst': {
      'zh': '请先选择文件',
      'en': 'Please select a file first',
    },
    'userCancelledImport': {
      'zh': '用户取消导入',
      'en': 'Import cancelled by user',
    },
    'importFailed': {'zh': '导入失败', 'en': 'Import Failed'},
    'importSuccessful': {'zh': '导入成功', 'en': 'Import Successful'},
    'importedFromFlomo': {
      'zh': '成功从 Flomo 导入：',
      'en': 'Successfully imported from Flomo:',
    },
    'viewSkippedDuplicates': {
      'zh': '查看跳过的重复笔记',
      'en': 'View Skipped Duplicates',
    },
    'skippedDuplicates': {
      'zh': '跳过的重复笔记',
      'en': 'Skipped Duplicates',
    },
    'contentOnly': {'zh': '内容相同', 'en': 'Content Only'},
    'time': {'zh': '时间', 'en': 'Time'},
    'skipAll': {'zh': '全部跳过', 'en': 'Skip All'},
    'toImport': {'zh': '待导入', 'en': 'To Import'},
    'existing': {'zh': '已存在', 'en': 'Existing'},
    'close': {'zh': '关闭', 'en': 'Close'},

    // ===== Flomo 导入（FLOMO-03 页面改造） =====
    'flomoChooseHtmlTitle': {
      'zh': '选择要导入的 HTML 文件',
      'en': 'Choose the HTML file to import',
    },
    'flomoChooseHtmlMessage': {
      'zh': '导出目录里有 {count} 个 HTML 文件，请选择要导入的那一个。',
      'en':
          'The export folder contains {count} HTML files. Choose the one to import.',
    },
    'flomoPreparing': {
      'zh': '正在解析并检查重复…',
      'en': 'Parsing and checking duplicates…',
    },
    'flomoPreviewFirst': {
      'zh': '请先完成预览再导入',
      'en': 'Preview the file before importing',
    },
    'flomoPreviewSummary': {
      'zh': '共 {count} 条可导入笔记',
      'en': '{count} notes ready to import',
    },
    'flomoSourceDraftCount': {
      'zh': '预计导入 {count} 条笔记',
      'en': '{count} notes to import',
    },
    'flomoDuplicateSummary': {
      'zh': '其中 {count} 条与已有笔记重复',
      'en': '{count} of them duplicate existing notes',
    },
    'flomoAttachmentSource': {
      'zh': '附件目录：{path}',
      'en': 'Attachment folder: {path}',
    },
    'flomoAttachmentSourceUnreliable': {
      'zh': '附件目录（缓存副本，可能不可用）：{path}',
      'en': 'Attachment folder (cached copy, may be unavailable): {path}',
    },
    'flomoCachedCopyTitle': {
      'zh': '只取得 HTML 缓存副本',
      'en': 'Only the cached HTML copy was picked',
    },
    'flomoCachedCopyMessage': {
      'zh':
          '文件选择器只返回了 HTML 的缓存副本，旁边的 file 目录不会被一起带过来，图片可能无法导入。请补选解压后的来源目录，按原始 HTML 及其同级 file 目录读取附件。',
      'en':
          'The file picker returned only a cached copy of the HTML. The neighbouring file folder is not included, so images may be missing. Choose the unzipped source folder so attachments are read from the original HTML and its sibling file folder.',
    },
    'flomoChooseSourceFolder': {
      'zh': '补选来源目录',
      'en': 'Choose source folder',
    },
    'flomoChangeFile': {'zh': '更换文件', 'en': 'Change file'},
    'flomoChangeFolder': {
      'zh': '更换导出目录',
      'en': 'Change export folder',
    },
    'flomoParseWarnings': {
      'zh': '解析提示（{count} 条）',
      'en': 'Parser notes ({count})',
    },
    'flomoRetryPreview': {'zh': '重新预览', 'en': 'Preview again'},
    'flomoImageOnlyDraft': {
      'zh': '（纯图片笔记）',
      'en': '(image-only note)',
    },
    'flomoDraftImages': {
      'zh': '{count} 张图片',
      'en': '{count} image(s)',
    },
    'flomoMoreIssues': {
      'zh': '还有 {count} 条未显示',
      'en': '{count} more not shown',
    },
    'flomoResultCompleted': {'zh': '导入完成', 'en': 'Import completed'},
    'flomoResultPartial': {'zh': '部分完成', 'en': 'Partially completed'},
    'flomoResultFailed': {'zh': '导入失败', 'en': 'Import failed'},
    'flomoResultAllDuplicates': {'zh': '没有新增笔记', 'en': 'No new notes'},
    'flomoResultAllDuplicatesBody': {
      'zh': '本次全部为重复笔记，已跳过 {count} 条，没有写入任何内容。',
      'en':
          'Every note was a duplicate. {count} skipped and nothing was written.',
    },
    'flomoImportedNotes': {'zh': '新增 {count} 条', 'en': '{count} added'},
    'flomoSkippedNotes': {
      'zh': '跳过重复 {count} 条',
      'en': '{count} skipped as duplicates',
    },
    'flomoFailedNotes': {'zh': '失败 {count} 条', 'en': '{count} failed'},
    'flomoSavedImages': {
      'zh': '保存图片 {count} 张',
      'en': '{count} images saved',
    },
    'flomoMissingImages': {
      'zh': '缺图 {count} 张',
      'en': '{count} images missing',
    },
    'flomoMissingImagesHint': {
      'zh': '缺图只统计本次实际导入的笔记；被跳过的重复笔记不计入。',
      'en':
          'Missing images only count notes imported in this run; skipped duplicates are excluded.',
    },
    'flomoFailureDetails': {'zh': '失败详情', 'en': 'Failure details'},
    'flomoRetryImport': {
      'zh': '重试失败的笔记',
      'en': 'Retry failed notes',
    },
    'flomoRetryHint': {
      'zh': '选项与来源保持不变，重试只提交尚未成功的笔记。',
      'en':
          'Options and source stay as they are; retry submits only what has not succeeded.',
    },
    'flomoRetryScope': {
      'zh': '本次只提交 {count} 条未成功的笔记',
      'en': 'This retry submits only the {count} failed note(s)',
    },
    'flomoRetryUnknownScope': {
      'zh': '已有笔记写入成功，但失败的是哪几条无法确认。为避免重复导入，请重新预览后再导入。',
      'en':
          'Some notes were written but the failed ones cannot be identified. Preview again before importing to avoid duplicates.',
    },
    'flomoStagingSource': {
      'zh': '正在准备导入副本…',
      'en': 'Preparing an import copy…',
    },
    'flomoStagingHint': {
      'zh': '正在从系统授权的目录复制 HTML 与附件，复制完成后才开始预览。',
      'en':
          'Copying HTML and attachments from the authorized folder. Preview starts once the copy finishes.',
    },
    'flomoSourceStagedCopy': {
      'zh': '已准备的导入副本',
      'en': 'Prepared import copy',
    },
    'flomoStagedPathDiagnostic': {
      'zh': '暂存位置：{path}（仅本次会话可见）',
      'en': 'Staged at: {path} (this session only)',
    },
    'flomoDirectoryPermissionLost': {
      'zh': '来源目录授权已失效，请重新选择并授权导出目录。',
      'en':
          'Access to the source folder has expired. Choose the export folder again and grant access.',
    },
    'flomoDirectoryReadFailed': {
      'zh': '读取来源目录失败',
      'en': 'Failed to read the source folder',
    },
    'flomoDirectoryUnavailable': {
      'zh': '当前环境不支持目录授权读取，请改用选择单个 HTML 文件。',
      'en':
          'This device cannot read an authorized folder. Choose a single HTML file instead.',
    },
    'flomoDirectoryBusy': {
      'zh': '上一次目录选择还没结束，请稍候。',
      'en': 'The previous folder selection is still running.',
    },
    'flomoRetryRefreshFailed': {
      'zh': '刷新来源快照失败，本次没有提交任何笔记',
      'en': 'Refreshing the source snapshot failed; nothing was imported',
    },
    'flomoRetryHtmlChanged': {
      'zh': '源 HTML 内容已变化，已停止自动重试。请重新预览后再导入。',
      'en':
          'The source HTML changed, so the automatic retry stopped. Preview again before importing.',
    },
    'flomoRetryHtmlMissing': {
      'zh': '刷新后的快照里找不到原来选择的 HTML，请重新选择来源。',
      'en':
          'The selected HTML is missing after refreshing. Choose the source again.',
    },
    'flomoImportCancelled': {'zh': '已取消导入', 'en': 'Import cancelled'},
    'flomoImportLeaveBlocked': {
      'zh': '导入进行中，完成后才能离开页面。',
      'en': 'Import in progress. You can leave once it finishes.',
    },
    'flomoServiceUnavailable': {
      'zh': '导入服务尚未接入，暂时无法解析或写入笔记。',
      'en':
          'The import service is not connected yet, so notes cannot be parsed or written.',
    },
    'flomoDuplicatesTitle': {'zh': '发现重复笔记', 'en': 'Duplicates found'},
    'flomoDuplicatesCount': {
      'zh': '共 {count} 条（精确：{exact}，内容相同：{same}）',
      'en': '{count} in total (exact: {exact}, same content: {same})',
    },
    'flomoDuplicateHint': {
      'zh': '默认全部导入，取消勾选的笔记将跳过；关闭对话框表示本次不导入。',
      'en':
          'All are selected to import by default. Unchecked notes are skipped; closing the dialog cancels this import.',
    },
    'flomoSelectAll': {'zh': '全选', 'en': 'Select all'},
    'flomoDeselectAll': {'zh': '取消全选', 'en': 'Clear selection'},
    'exactMatch': {'zh': '精确匹配', 'en': 'Exact match'},
    'flomoImportSelected': {
      'zh': '导入选中（{count}）',
      'en': 'Import selected ({count})',
    },
    'tryOtherKeywords': {
      'zh': '尝试使用其他关键词搜索',
      'en': 'Try other keywords',
    },

    // ===== 标签页面 =====
    'noTagsYet': {'zh': '还没有任何标签', 'en': 'No tags yet'},
    'noMatchingTags': {'zh': '未找到匹配的标签', 'en': 'No matching tags'},
    'tagsHelp': {
      'zh': '标签可以帮助你更好地组织和查找笔记',
      'en': 'Tags help you organize and find notes better',
    },
    'howToUseTags': {'zh': '如何使用标签', 'en': 'How to Use Tags'},
    'expandAll': {'zh': '展开所有', 'en': 'Expand All'},
    'collapseAll': {'zh': '收起所有', 'en': 'Collapse All'},
    'expandAllTagsWithCount': {
      'zh': '展开全部 ({count}个标签)',
      'en': 'Expand All ({count} tags)',
    },
    'startWriting': {'zh': '开始写笔记', 'en': 'Start Writing'},

    // ===== 标签页面使用提示 =====
    'createTagByTyping': {
      'zh': '在笔记中输入 #标签名 创建标签',
      'en': 'Type #tagname in notes to create tags',
    },
    'hierarchicalTags': {
      'zh': '使用 / 创建层级标签，如 #工作/项目A',
      'en': 'Use / for hierarchical tags, e.g. #work/projectA',
    },
    'hierarchicalTagsShort': {
      'zh': '使用 / 创建层级标签（如 #工作/项目A）',
      'en': 'Use / for nested tags (e.g. #work/projectA)',
    },
    'clickTagToView': {
      'zh': '点击标签查看所有相关笔记',
      'en': 'Click tags to view related notes',
    },

    // ===== WebDAV设置页面 =====
    'custom': {'zh': '自定义', 'en': 'Custom'},
    'passwordAppSpecific': {
      'zh': '密码（应用专用密码）',
      'en': 'Password (App-Specific)',
    },
    'notLoginPassword': {
      'zh': '不是登录密码，需在服务商处生成',
      'en': 'Not the login password. Generate it from your service provider.',
    },
    'clickHelpIcon': {
      'zh': '点击右上角 ? 查看如何获取',
      'en': 'Tap ? for instructions',
    },

    // ===== 偏好设置页面 =====
    'sidebarCustomization': {'zh': '侧边栏', 'en': 'Sidebar'},
    'adjustMenuDisplay': {
      'zh': '调整菜单显示与排序',
      'en': 'Adjust menu display and sorting',
    },

    // ===== 侧边栏自定义页面 =====
    'customizeSidebar': {'zh': '自定义侧边栏', 'en': 'Customize Sidebar'},
    'headerComponents': {'zh': '头部组件', 'en': 'Header Components'},
    'showProfileCenter': {'zh': '显示个人中心', 'en': 'Show Profile Center'},
    'avatarUsernameLogin': {
      'zh': '头像、用户名和登录按钮',
      'en': 'Avatar, username and login button',
    },
    'showActivityLog': {'zh': '显示活动记录', 'en': 'Show Activity Log'},
    'showNoteCreationCalendar': {
      'zh': '展示笔记创建活动日历',
      'en': 'Show note creation activity calendar',
    },
    'menuItems': {'zh': '菜单项', 'en': 'Menu Items'},
    'longPressDragToReorder': {
      'zh': '长按拖动可调整顺序',
      'en': 'Long press and drag to reorder',
    },
    'confirmResetSidebar': {
      'zh': '确定要恢复侧边栏的默认设置吗？\n\n这将重置所有菜单项的显示状态和排序。',
      'en':
          'Reset sidebar to default settings?\n\nThis will reset all menu item visibility and sorting.',
    },
    'defaultHome': {'zh': '默认首页', 'en': 'Default Home'},
    'allNotesIsDefaultHome': {
      'zh': '💡 "全部笔记"是默认首页，无法隐藏或移动',
      'en': '💡 "All Notes" is the default home, cannot be hidden or moved',
    },
    'restoreDefaultSettings': {
      'zh': '恢复默认设置',
      'en': 'Restore Default Settings',
    },
    'profileOrSettingsRequired': {
      'zh': '设置菜单需要保留，否则无法再进入设置页',
      'en':
          'Keep the Settings menu visible, or you cannot reach settings again.',
    },
    'defaultSettingsRestored': {
      'zh': '已恢复默认设置',
      'en': 'Default settings restored',
    },
    'sidebarConfigSaved': {
      'zh': '侧边栏配置已保存',
      'en': 'Sidebar config saved',
    },

    // ===== 通用弹窗与操作 =====
    'reset': {'zh': '重置', 'en': 'Reset'},

    // ===== 图片操作 =====
    'imageActionsTitle': {'zh': '图片操作', 'en': 'Image Actions'},
    'saveAction': {'zh': '保存', 'en': 'Save'},
    'preparingShareImage': {
      'zh': '准备分享图片...',
      'en': 'Preparing image...',
    },
    'imageShareText': {
      'zh': '来自 InkPaper 的图片分享',
      'en': 'Image shared from InkPaper',
    },
    'cannotGetImageFile': {
      'zh': '无法获取图片文件',
      'en': 'Cannot get image file',
    },
    'shareImageFailed': {
      'zh': '分享图片失败',
      'en': 'Failed to share image',
    },
    'savingFailed': {'zh': '保存失败', 'en': 'Save failed'},

    // ===== 分享图 =====
    'shareImageTitle': {'zh': '生成分享图', 'en': 'Generate Share Image'},
    'shareImageGeneratingPreview': {
      'zh': '正在生成预览（加载图片中...）',
      'en': 'Generating preview (loading images...)',
    },
    'shareImageLoadingImages': {
      'zh': '图片加载中，请稍候...',
      'en': 'Loading images, please wait...',
    },
    'shareImageGenerationFailed': {
      'zh': '预览生成失败',
      'en': 'Preview generation failed',
    },
    'shareImageChangeTemplate': {
      'zh': '更换模板',
      'en': 'Change Template',
    },
    'shareImageSave': {'zh': '保存图片', 'en': 'Save Image'},
    'shareImageShare': {'zh': '分享', 'en': 'Share'},
    'shareImageSaving': {'zh': '正在保存图片...', 'en': 'Saving image...'},
    'shareImageSaveFailed': {
      'zh': '保存失败，请检查权限或保存位置',
      'en': 'Save failed. Please check permissions or save location',
    },
    'shareImageShareFailed': {'zh': '分享失败', 'en': 'Share failed'},
    'shareImageWaitForPreview': {
      'zh': '请等待预览生成完成',
      'en': 'Please wait for preview to complete',
    },
    'shareImageFontSizeTitle': {'zh': '字体大小', 'en': 'Font Size'},
    'shareImageFontSizeDesc': {
      'zh': '拖动滑块实时预览效果',
      'en': 'Drag slider for live preview',
    },
    'shareImageFontSizeReset': {'zh': '重置 (17px)', 'en': 'Reset (17px)'},
    'shareImageFontSizeDone': {'zh': '完成', 'en': 'Done'},
    'shareImageFontSettings': {'zh': '字体设置', 'en': 'Font Settings'},
    'shareTemplateSimple': {'zh': '简约风格', 'en': 'Simple'},
    'shareTemplateCard': {'zh': '卡片风格', 'en': 'Card'},
    'shareTemplateGradient': {'zh': '渐变风格', 'en': 'Gradient'},
    'shareTemplateMinimal': {'zh': '极简风格', 'en': 'Minimal'},
    'shareTemplateMagazine': {'zh': '杂志风格', 'en': 'Magazine'},

    // ===== 标签配色 =====
    'presetColors': {'zh': '预设配色', 'en': 'Presets'},
    'backgroundColor': {'zh': '背景色', 'en': 'Background'},
    'textColor': {'zh': '文字色', 'en': 'Text'},

    // ===== 性能看板 =====
    'performanceMonitoring': {'zh': '性能监控', 'en': 'Performance'},
    'performanceMetrics': {'zh': '性能指标', 'en': 'Metrics'},
    'currentFps': {'zh': '当前FPS', 'en': 'Current FPS'},
    'logStats': {'zh': '日志统计', 'en': 'Logs'},
    'errorCount': {'zh': '错误', 'en': 'Errors'},
    'warningCount': {'zh': '警告', 'en': 'Warnings'},
    'totalCount': {'zh': '总计', 'en': 'Total'},
    'recentErrors': {'zh': '最近错误:', 'en': 'Recent errors:'},
    'tracing': {'zh': '链路追踪', 'en': 'Tracing'},
    'recentOperationCount': {
      'zh': '最近操作: {count}个',
      'en': 'Recent operations: {count}',
    },
    'metricAppLaunch': {'zh': '应用启动', 'en': 'App Launch'},
    'metricPageLoad': {'zh': '页面加载', 'en': 'Page Load'},
    'metricNetworkRequest': {'zh': '网络请求', 'en': 'Network Request'},
    'metricDatabaseQuery': {'zh': '数据库查询', 'en': 'Database Query'},
    'metricImageLoad': {'zh': '图片加载', 'en': 'Image Load'},

    // ===== 语音识别 =====
    'suggestion': {'zh': '💡 建议', 'en': '💡 Suggestion'},

    // ===== Flomo 导入 =====
    'htmlFileNotFoundTitle': {
      'zh': '未找到HTML文件',
      'en': 'HTML file not found',
    },
    'htmlFileNotFoundMessage': {
      'zh':
          '在选择的文件夹中未找到HTML文件。\n\n这可能是Android文件访问权限问题。\n\n建议：请直接选择HTML文件而不是文件夹。',
      'en':
          'No HTML file was found in the selected folder.\n\nThis may be caused by Android file access permissions.\n\nSuggestion: Select the HTML file directly instead of a folder.',
    },
    'selectHtmlFile': {'zh': '选择HTML文件', 'en': 'Select HTML File'},

    // ===== 本地备份保存 =====
    'errorTitle': {'zh': '错误', 'en': 'Error'},
    'chooseSaveLocation': {'zh': '选择保存位置', 'en': 'Choose Save Location'},
    'userCancelledSave': {'zh': '用户取消保存', 'en': 'Save cancelled'},
    'fileSaveFailed': {'zh': '文件保存失败', 'en': 'Failed to save file'},
    'saveToAppDirectoryFailed': {
      'zh': '保存到应用目录失败',
      'en': 'Failed to save to app directory',
    },
    'backupShareSubject': {'zh': 'InkPaper 备份', 'en': 'InkPaper Backup'},
    'backupShareText': {
      'zh': 'InkPaper 导出备份：{fileName}',
      'en': 'InkPaper backup export: {fileName}',
    },
    'fileSharedToSave': {
      'zh': '文件已通过分享发送，您可以选择保存到文件管理器',
      'en': 'File shared. You can save it to a file manager.',
    },
    'localSaveSuccessTitle': {'zh': '保存成功', 'en': 'Saved'},
    'fileSavedTo': {'zh': '文件已成功保存到：', 'en': 'File saved to:'},
    'findFileInManager': {
      'zh': '您可以在文件管理器中找到该文件。',
      'en': 'You can find this file in your file manager.',
    },
    'fileSavedTitle': {'zh': '文件已保存', 'en': 'File Saved'},
    'fileSavedToPrivateDirectory': {
      'zh': '文件已保存到应用私有目录：{fileName}',
      'en': 'File saved to the app private directory: {fileName}',
    },
    'androidSaveLimitHint': {
      'zh': '由于Android系统限制，建议您通过分享将文件保存到可访问的位置。',
      'en':
          'Due to Android system restrictions, use Share to save the file to an accessible location.',
    },
    'shareNow': {'zh': '立即分享', 'en': 'Share Now'},
    'localSaveFailedTitle': {
      'zh': '本地保存失败',
      'en': 'Local Save Failed',
    },
    'localSaveFailedMessage': {
      'zh': '无法将文件保存到本地存储。是否改用分享方式，您可以通过分享选择保存位置？',
      'en':
          'Unable to save the file locally. Use Share instead so you can choose a save location?',
    },
    'shareSave': {'zh': '分享保存', 'en': 'Share to Save'},

    // ===== WebDAV 操作反馈 =====
    'invalidServerAddress': {
      'zh': '服务器地址格式不正确',
      'en': 'Invalid server address',
    },
    'webdavHttpsRequired': {
      'zh': '请使用 https://。仅 localhost、127.0.0.1 和内网地址允许 http://',
      'en':
          'Use https://. http:// is allowed only for localhost and private LAN addresses.',
    },
    'syncPathMustStartWithSlash': {
      'zh': '同步路径必须以 / 开头',
      'en': 'Sync path must start with /',
    },
    'connectionTestSuccess': {
      'zh': '连接测试成功',
      'en': 'Connection test succeeded',
    },
    'connectionTestFailed': {
      'zh': '连接测试失败，请检查配置',
      'en': 'Connection test failed. Check your settings.',
    },
    'testFailed': {'zh': '测试失败', 'en': 'Test failed'},
    'backupCompleted': {'zh': '备份完成', 'en': 'Backup completed'},
    'restoreCompleted': {'zh': '恢复完成', 'en': 'Restore completed'},
    'backupFailed': {'zh': '备份失败', 'en': 'Backup failed'},
    'restoreFailed': {'zh': '恢复失败', 'en': 'Restore failed'},
    'backupServiceUnavailable': {
      'zh': '备份服务未初始化',
      'en': 'Backup service is not ready',
    },
    'restoreServiceUnavailable': {
      'zh': '恢复服务未初始化',
      'en': 'Restore service is not ready',
    },
    'webdavResourcesUploaded': {
      'zh': '资源：{count} 个',
      'en': 'Resources: {count}',
    },
    'webdavVideosUploaded': {'zh': '视频：{count} 个', 'en': 'Videos: {count}'},
    'webdavVideosRestored': {'zh': '视频：{count} 个', 'en': 'Videos: {count}'},
    'webdavVideosDeferred': {
      'zh': '按选择跳过视频：{count} 个',
      'en': 'Videos skipped: {count}',
    },
    'webdavRecordingsUploaded': {
      'zh': '录音：{count} 个',
      'en': 'Recordings: {count}',
    },
    'webdavRecordingsRestored': {
      'zh': '恢复录音：{count} 个',
      'en': 'Recordings restored: {count}',
    },
    'webdavBackupNotesCount': {
      'zh': '笔记：{count} 条',
      'en': 'Notes: {count}',
    },
    'restoredNotesCount': {
      'zh': '已恢复：{count} 条笔记',
      'en': 'Restored: {count} notes',
    },
    'errorsCount': {'zh': '错误：{count}', 'en': 'Errors: {count}'},

    // ===== 最近删除（回收站） =====
    'recentlyDeleted': {'zh': '最近删除', 'en': 'Recently Deleted'},
    'recentlyDeletedEmpty': {
      'zh': '最近删除是空的',
      'en': 'Nothing in Recently Deleted',
    },
    'recentlyDeletedRetention': {
      'zh': '删除的笔记会在这里保留 {days} 天',
      'en': 'Deleted notes are kept here for {days} days',
    },
    'purgeForever': {
      'zh': '彻底删除',
      'en': 'Delete Permanently',
    },
    'purgeForeverMessage': {
      'zh': '这条笔记将被永久删除，无法恢复。',
      'en': "This note will be permanently deleted. This can't be undone.",
    },
    'purgeAllTitle': {
      'zh': '清空最近删除',
      'en': 'Empty Recently Deleted',
    },
    'purgeAllMessage': {
      'zh': '最近删除中的 {count} 条笔记将被永久删除，无法恢复。',
      'en':
          "{count} notes in Recently Deleted will be permanently deleted. This can't be undone.",
    },
    'purgeAllAction': {'zh': '全部删除', 'en': 'Delete All'},
    'purgeAllSuccess': {
      'zh': '已彻底删除 {count} 条笔记',
      'en': 'Permanently deleted {count} notes',
    },
    'notePurged': {'zh': '已彻底删除', 'en': 'Permanently deleted'},
    'restoreAction': {'zh': '恢复', 'en': 'Restore'},
    'restoreFailedRetry': {
      'zh': '恢复失败，请重试',
      'en': 'Restore failed, please try again',
    },
    'deleteFailedRetry': {
      'zh': '删除失败，请重试',
      'en': 'Delete failed, please try again',
    },
    'deletedAtLabel': {'zh': '删除于 {time}', 'en': 'Deleted {time}'},
    'deletedAtUnknown': {
      'zh': '删除时间未知',
      'en': 'Deletion time unknown',
    },
    'noteCharCount': {'zh': '共 {count} 字', 'en': '{count} characters'},
    'untitledNote': {'zh': '无标题笔记', 'en': 'Untitled note'},
    'emptyTrashAction': {'zh': '清空', 'en': 'Empty'},
    'recentlyDeletedNoDeleted': {
      'zh': '没有已删除的笔记',
      'en': 'No deleted notes',
    },
    // ===== 首页欢迎笔记 =====
    'welcomeNoteContent': {
      'zh': '小纸是一款本地优先的 Android 笔记应用。'
          '笔记、标签和附件都存在这台手机上，不需要账号，也不会自己联网。'
          '应用提供 Markdown 编辑、图片与视频、层级标签、提醒、搜索、WebDAV 备份、'
          '导入导出、系统分享、小组件和可选 AI 辅助等能力。'
          '（本条笔记在您正式使用后会自动删除）',
      'en': 'InkPaper is a local-first Android note app. '
          'Notes, tags, and attachments live on this phone, with no account and '
          'no background syncing. '
          'It supports Markdown editing, images and videos, nested tags, '
          'reminders, search, WebDAV backup, import/export, system share, '
          'widgets, and optional AI assistance. '
          '(This note disappears once you start using the app.)',
    },
    'welcomeNoteHint': {
      'zh': '这是示例笔记，创建第一条笔记后会自动消失',
      'en':
          'This is a sample note. It disappears after you create your first note.',
    },
    'noteComposerHint': {'zh': '记点什么…', 'en': 'Write something…'},
    // ===== 登录页校验与提示 =====
    'usernameRequired': {
      'zh': '请填写用户名，不能为空',
      'en': 'Please enter a username',
    },
    'usernameTooShort': {
      'zh': '用户名太短了，至少需要 2 个字符',
      'en': 'Username must be at least 2 characters',
    },
    'passwordRequired': {
      'zh': '请填写密码，不能为空',
      'en': 'Please enter a password',
    },
    'passwordTooShort': {
      'zh': '密码太短了，至少需要 6 位',
      'en': 'Password must be at least 6 characters',
    },
    'serverUrlRequired': {
      'zh': '请填写服务器地址，例如：https://demo.memos.app',
      'en': 'Please enter the server address, e.g. https://demo.memos.app',
    },
    'serverUrlInvalid': {
      'zh': '地址格式不对，需要以 https:// 开头\n示例：https://demo.memos.app',
      'en':
          'Invalid address, it must start with https://\ne.g. https://demo.memos.app',
    },
    'loginServerTips': {
      'zh': '✅ 支持常见 Memos 版本，并按检测结果选择接口\n'
          '🔒 建议使用 HTTPS，登录凭证会保存在系统安全存储中\n'
          '📱 登录并同步成功后，可在多个设备查看笔记',
      'en': '✅ Works with common Memos versions, picking the API automatically\n'
          '🔒 HTTPS is recommended; credentials are stored in secure storage\n'
          '📱 After signing in and syncing, your notes are available on all devices',
    },
    'loginHelpHint': {
      'zh': '遇到问题？点右上角 ? 查看常见问题解答',
      'en': 'Having trouble? Tap ? in the top-right corner for FAQ',
    },
    'loginMoreQuestions': {'zh': '还有其他问题？', 'en': 'More questions?'},
    'loginViewHelpCenter': {'zh': '查看帮助中心', 'en': 'Visit help center'},
    // ===== 笔记操作服务提示 =====
    'shareFailedDetail': {'zh': '分享失败: {error}', 'en': 'Share failed: {error}'},
    'serverConfigMissing': {
      'zh': '未登录或服务器配置错误',
      'en': 'Not signed in, or the server is misconfigured',
    },
    'localReviewUsed': {
      'zh': 'AI暂不可用，已使用本地点评',
      'en': 'AI is unavailable, showing the local review instead',
    },
    'localReview': {'zh': '本地点评', 'en': 'Local review'},
    // ===== 相对时间 =====
    'relativeJustNow': {'zh': '刚刚', 'en': 'just now'},
    'relativeMinutesAgo': {'zh': '{count} 分钟前', 'en': '{count} min ago'},
    'relativeHoursAgo': {'zh': '{count} 小时前', 'en': '{count} h ago'},
    'relativeDaysAgo': {'zh': '{count} 天前', 'en': '{count} d ago'},
    'relativeMonthsAgo': {'zh': '{count} 个月前', 'en': '{count} mo ago'},
    'relativeYearsAgo': {'zh': '{count} 年前', 'en': '{count} y ago'},
    'relativeTimeInParens': {'zh': '（{value}）', 'en': ' ({value})'},

    // ===== 拆成卡片（CARD-03）=====
    'noteCardSplitTitle': {'zh': '拆成卡片', 'en': 'Split into cards'},
    'noteCardSplitSourceLabel': {'zh': '来源笔记', 'en': 'Source note'},
    'noteCardSplitSourceHint': {'zh': '要拆成卡片的正文', 'en': 'Text to split'},
    'noteCardSplitSendRange': {
      'zh': '将发送 {count} 字',
      'en': 'Sending {count} chars',
    },
    'noteCardSplitKeepSource': {
      'zh': '原笔记不会被改动，卡片里会写上回链',
      'en': 'The source note stays untouched; each card links back to it',
    },
    'noteCardSplitTooLong': {
      'zh': '正文超过 {count} 字，请先选一段再生成',
      'en': 'Over {count} characters — pick a section first',
    },
    'noteCardSplitPickRange': {'zh': '选片段', 'en': 'Pick a section'},
    'noteCardSplitRangeHint': {
      'zh': '只把这一段发出去，最多 {count} 字',
      'en': 'Only this section is sent, up to {count} characters',
    },
    'noteCardSplitTakeStart': {'zh': '取开头', 'en': 'From start'},
    'noteCardSplitTakeEnd': {'zh': '取结尾', 'en': 'From end'},
    'noteCardSplitUseRange': {'zh': '用这一段', 'en': 'Use this'},
    'noteCardSplitCancel': {'zh': '取消', 'en': 'Cancel'},
    'noteCardSplitGenerate': {'zh': '生成卡片草稿', 'en': 'Generate drafts'},
    'noteCardSplitGenerating': {'zh': '正在生成…', 'en': 'Generating…'},
    'noteCardSplitSendNotice': {
      'zh': '点击后会把上面这段正文（或你选的那一段）发给已配置的 AI 服务',
      'en':
          'This sends the text above (or the section you picked) to your AI service',
    },
    'noteCardSplitDraftsTitle': {
      'zh': '卡片草稿（勾选要保存的）',
      'en': 'Drafts — tick the ones to keep',
    },
    'noteCardSplitDraftIndex': {'zh': '卡片 {count}', 'en': 'Card {count}'},
    'noteCardSplitTitleHint': {'zh': '标题', 'en': 'Title'},
    'noteCardSplitBodyHint': {'zh': '正文', 'en': 'Body'},
    'noteCardSplitExcerptLabel': {'zh': '原文摘录', 'en': 'From the source'},
    'noteCardSplitSave': {
      'zh': '保存选中的 {count} 张',
      'en': 'Save {count} selected',
    },
    'noteCardSplitSavedCount': {
      'zh': '已保存 {count} 张卡片',
      'en': 'Saved {count} cards',
    },
    'noteCardSplitInvalidSkipped': {
      'zh': '{count} 张空白卡片没有保存',
      'en': '{count} empty cards were skipped',
    },
    'noteCardSplitNothingSelected': {
      'zh': '还没有勾选要保存的卡片',
      'en': 'No cards selected yet',
    },
    'noteCardSplitSourceMissing': {
      'zh': '来源笔记已经不在了，没有写入任何卡片',
      'en': 'The source note is gone — nothing was written',
    },
    'noteCardSplitWriteFailed': {
      'zh': '保存失败，已写入 {count} 张',
      'en': 'Save failed, {count} cards were written',
    },
    'noteCardSplitReferenceFailed': {
      'zh': '{count} 张卡片的回链还没建好',
      'en': 'Back-links are missing on {count} cards',
    },
    'noteCardSplitRetryReferences': {'zh': '补建回链', 'en': 'Fix links'},
    'noteCardSplitReferencesRepaired': {
      'zh': '已补好 {count} 张卡片的回链',
      'en': 'Fixed back-links on {count} cards',
    },
    'noteCardSplitReferenceRepairFailed': {
      'zh': '回链还没补上，可以再试一次',
      'en': 'Back-links are still missing — try again',
    },
    'noteCardSplitRetry': {'zh': '重试', 'en': 'Retry'},
    'noteCardSplitGoSettings': {'zh': '去设置', 'en': 'Open settings'},
    'noteCardSplitErrorAiNotConfigured': {
      'zh': '还没有配置 AI 服务，去设置里填好之后再回来',
      'en': 'AI is not configured yet — set it up first',
    },
    'noteCardSplitErrorEmptySource': {
      'zh': '先写点内容再生成',
      'en': 'Write something first',
    },
    'noteCardSplitErrorSourceTooLong': {
      'zh': '正文太长了，请先选一段再生成',
      'en': 'That text is too long — pick a section first',
    },
    'noteCardSplitErrorNetwork': {
      'zh': '网络不通，稍后重试',
      'en': 'Network unavailable — try again later',
    },
    'noteCardSplitErrorInvalidOutput': {
      'zh': 'AI 返回的内容读不出来，可以重试一次',
      'en': 'The AI reply could not be read — try again',
    },
    // ===== 启动锁 =====
    'appLock': {'zh': '启动锁', 'en': 'App lock'},
    'appLockEntrySubtitle': {
      'zh': '密码、图案或指纹',
      'en': 'PIN, pattern, or fingerprint',
    },
    'appLockDescription': {
      'zh': '打开小纸前先验证密码、图案或指纹',
      'en': 'Ask for a PIN, pattern, or fingerprint before opening InkPaper',
    },
    'appLockOn': {'zh': '已开启', 'en': 'On'},
    'appLockOff': {'zh': '未开启', 'en': 'Off'},
    'appLockUnlockMethod': {'zh': '解锁方式', 'en': 'Unlock method'},
    'appLockMethodPin': {'zh': '6 位数字密码', 'en': '6-digit PIN'},
    'appLockMethodPattern': {'zh': '九点图案', 'en': '9-dot pattern'},
    'appLockChangeCredential': {
      'zh': '修改密码或图案',
      'en': 'Change PIN or pattern',
    },
    'appLockBiometric': {'zh': '指纹解锁', 'en': 'Fingerprint unlock'},
    'appLockBiometricUnavailable': {
      'zh': '这台设备不支持指纹，或还没有录入',
      'en': "Fingerprint isn't available on this device",
    },
    'appLockBiometricHint': {
      'zh': '指纹失败时仍可用密码或图案',
      'en': 'Your PIN or pattern still works if the fingerprint fails',
    },
    'appLockImmediate': {'zh': '立即锁定', 'en': 'Lock immediately'},
    'appLockImmediateHint': {
      'zh': '每次离开小纸，回来都要重新解锁',
      'en': 'Lock again whenever you leave InkPaper',
    },
    'appLockSecurityNote': {
      'zh': '启动锁挡的是 App 入口，不会加密本地笔记库。设备被 root、或存储文件被直接拿走，仍可能读到内容。',
      'en':
          'App lock guards the entrance, not the database. Rooted devices or copied storage files can still expose your notes.',
    },
    'appLockSetTitle': {'zh': '设置启动锁', 'en': 'Set up app lock'},
    'appLockChangeTitle': {'zh': '修改解锁方式', 'en': 'Change unlock method'},
    'appLockSetupSubtitle': {
      'zh': '设置后每次打开小纸都需要解锁',
      'en': "You'll unlock every time you open InkPaper",
    },
    'appLockEnterPin': {'zh': '输入 6 位数字密码', 'en': 'Enter a 6-digit PIN'},
    'appLockConfirmPin': {'zh': '再输入一次', 'en': 'Enter it again'},
    'appLockEnterPattern': {'zh': '绘制解锁图案', 'en': 'Draw your unlock pattern'},
    'appLockConfirmPattern': {'zh': '再绘制一次', 'en': 'Draw it again'},
    'appLockPatternHint': {
      'zh': '至少连接 4 个点',
      'en': 'Connect at least 4 dots',
    },
    'appLockPinMismatch': {
      'zh': '两次密码不一致，请重新输入',
      'en': "PINs don't match. Try again",
    },
    'appLockPatternMismatch': {
      'zh': '两次图案不一致，请重新绘制',
      'en': "Patterns don't match. Try again",
    },
    'appLockWrongPin': {'zh': '密码不正确', 'en': 'Incorrect PIN'},
    'appLockWrongPattern': {'zh': '图案不正确', 'en': 'Incorrect pattern'},
    'appLockWrongCurrent': {
      'zh': '当前密码或图案不正确',
      'en': 'Current PIN or pattern is incorrect',
    },
    'appLockTooManyAttempts': {
      'zh': '尝试次数过多，请 %s 后再试',
      'en': 'Too many attempts. Try again in %s',
    },
    'appLockAttemptsLeft': {
      'zh': '还可以尝试 %d 次',
      'en': '%d attempts left',
    },
    'appLockPinProgress': {
      'zh': '密码已输入 %d / %s 位',
      'en': 'PIN: %d of %s digits entered',
    },
    'appLockBiometricReason': {
      'zh': '验证指纹以解锁小纸',
      'en': 'Verify your fingerprint to unlock InkPaper',
    },
    'appLockBiometricFailed': {
      'zh': '指纹没有通过，请重试',
      'en': 'Fingerprint not recognized. Try again',
    },
    'appLockBiometricFallback': {
      'zh': '指纹连续失败，请使用密码或图案',
      'en': 'Fingerprint failed. Enter your PIN or pattern',
    },
    'appLockBiometricEnrollmentChanged': {
      'zh': '设备的指纹或人脸信息已变更，请用密码或图案解锁',
      'en':
          "Your device's fingerprint or face data changed. Enter your PIN or pattern",
    },
    'appLockUseBiometric': {'zh': '使用指纹', 'en': 'Use fingerprint'},
    'appLockEnterToContinue': {
      'zh': '输入密码继续',
      'en': 'Enter your PIN to continue',
    },
    'appLockDrawToContinue': {
      'zh': '绘制图案继续',
      'en': 'Draw your pattern to continue',
    },
    'appLockForgot': {'zh': '忘记密码？', 'en': 'Forgot your PIN?'},
    'appLockForgotTitle': {
      'zh': '启动锁无法找回',
      'en': "This lock can't be recovered",
    },
    'appLockForgotBody': {
      'zh': '密码和图案只保存在这台设备上，没有服务器可以帮你找回。如果确实想不起来，只能卸载重装并用备份恢复笔记；在此之前，本机笔记打不开。',
      'en':
          'Your PIN and pattern exist only on this device — no server can recover them. If you truly cannot remember it, reinstalling the app and restoring a backup is the only way back in.',
    },
    'appLockTurnOff': {'zh': '关闭启动锁', 'en': 'Turn off app lock'},
    'appLockEnableBiometricTitle': {
      'zh': '开启指纹解锁？',
      'en': 'Enable fingerprint unlock?',
    },
    'appLockEnableBiometricBody': {
      'zh': '设置完成后可以用指纹快速解锁；指纹失败 3 次会回到密码或图案。',
      'en':
          'Fingerprint gives you a fast way in. After 3 failed tries you fall back to your PIN or pattern.',
    },
    'appLockLater': {'zh': '以后再说', 'en': 'Not now'},
    'appLockEnable': {'zh': '开启', 'en': 'Enable'},
    'appLockDone': {'zh': '完成', 'en': 'Done'},
    'appLockLockedTitle': {'zh': '小纸已上锁', 'en': 'InkPaper is locked'},
    'appLockLockedSubtitle': {
      'zh': '你的笔记只有你能打开',
      'en': 'Only you can open your notes',
    },
    'appLockSaveFailed': {'zh': '保存失败，请重试', 'en': "Couldn't save. Try again"},
    'appLockLoadFailed': {
      'zh': '启动锁记录读取失败，已保持锁定',
      'en': "Couldn't read the app lock record. Still locked.",
    },
    'appLockRetry': {'zh': '重试', 'en': 'Retry'},
    'appLockVerifyFailed': {
      'zh': '验证失败，请重试',
      'en': 'Verification failed. Try again.',
    },
    'appLockBiometricReenable': {
      'zh': '密码已更换，指纹解锁已关闭，可在安全设置里重新开启。',
      'en':
          'PIN changed, so fingerprint unlock was turned off. You can enable it again in security settings.',
    },
    'appLockVerifyTitle': {'zh': '验证身份', 'en': "Verify it's you"},
    'appLockBack': {'zh': '返回', 'en': 'Back'},
    'appLockDelete': {'zh': '删除', 'en': 'Delete'},
    'appLockPatternTooShort': {
      'zh': '至少连接 4 个点',
      'en': 'Connect at least 4 dots',
    },
    'appLockSettingUp': {'zh': '正在保存…', 'en': 'Saving…'},
    'appLockVerifying': {'zh': '正在验证…', 'en': 'Verifying…'},
    'appLockBetaWarning': {
      'zh': '当前功能还在测试阶段，开启此功能请启用数据备份。',
      'en':
          'This feature is still in beta — please enable data backup before turning it on.',
    },
    // ===== 年终来信 =====
    'annualLetterEntryLabel': {
      'zh': '{year} 年终来信',
      'en': '{year} Year-End Letter',
    },
    'annualLetterHeadline': {
      'zh': '这一年，你的笔记能告诉你什么？',
      'en': 'What can your notes tell you about this year?',
    },
    'annualLetterTitle': {
      'zh': '{year} 的一封信',
      'en': 'A Letter for {year}',
    },
    'annualLetterFullYear': {
      'zh': '{year} 全年',
      'en': 'All of {year}',
    },
    'annualLetterSwitchAllTime': {
      'zh': '切换为「全部时间」',
      'en': 'Switch to All Time',
    },
    'annualLetterOpenButton': {
      'zh': '拆开 {year} 年的一封信',
      'en': 'Open your {year} letter',
    },
    'annualLetterCopyExternal': {
      'zh': '复制提示词 + 笔记，发给外部 AI',
      'en': 'Copy prompt + notes for external AI',
    },
    'annualLetterCopyExternalPrimary': {
      'zh': '复制提示词 + 笔记，发给常用 AI',
      'en': 'Copy prompt + notes for your AI',
    },
    'annualLetterOpenAiSettings': {
      'zh': '或配置内置 AI 直接在 App 内生成',
      'en': 'Or configure built-in AI to generate here',
    },
    'annualLetterQuotePreview': {
      'zh':
          '「{year}年快要结束了，请给我写一封信吧。我们已经认识了很久，这一年里，你也见过许多不同状态下的我……请不要局限于我们最近的聊天，尽可能回顾这一年来你所认识的我。至于写什么、怎么写、写多长，都由你决定。」',
      'en':
          '"{year} is coming to an end. Please write me a letter. We have known each other for a long time, and this year you have seen many sides of me... Please don\'t limit yourself to our recent chats—look back over the whole year. What you write, how you write it, and how long it is are all up to you."',
    },
    'annualLetterSubtitleLoading': {
      'zh': '准备重读你 {range} 的笔记（不含图片），为你写一封真正属于 {year} 年的信。',
      'en':
          'Getting ready to reread your notes from {range} (text only) and write a letter for {year}.',
    },
    'annualLetterSubtitleReady': {
      'zh': '已准备好本机 {range} 的 {count} 条笔记（不含图片），跨时段回顾后，为你写一封真正属于 {year} 年的信。',
      'en':
          'Ready with {count} local notes from {range} (text only) to write a letter for {year}.',
    },
    'annualLetterSubtitleReadyCapped': {
      'zh':
          '已准备好本机 {range} 的 {selected} 条笔记（共 {total} 条，上限 {selected} 条，不含图片），跨时段回顾后，为你写一封真正属于 {year} 年的信。',
      'en':
          'Ready with {selected} of {total} local notes from {range} (limit {selected}, text only) to write a letter for {year}.',
    },
    'annualLetterSubtitleEmpty': {
      'zh': '本机 {range} 还没有笔记，可以先切换为「全部时间」再拆开这封信。',
      'en':
          'No notes found in {range} yet. Switch to All Time to open this letter.',
    },
    'annualLetterSubtitleEmptyAll': {
      'zh': '本机还没有可用笔记，先随手写下几条记录，再来拆开这封信吧。',
      'en':
          'No local notes yet. Write a few notes first, then come back to open this letter.',
    },
    'annualLetterWriting': {
      'zh': '正在重读你 {year} 年的笔记，为你写信…',
      'en': 'Rereading your {year} notes and writing your letter…',
    },
    'annualLetterFollowUpHint': {
      'zh': '读完信后，想接着聊点什么…',
      'en': 'Ask a follow-up about this letter…',
    },
    'annualLetterSaveAsNote': {
      'zh': '存为笔记',
      'en': 'Save as note',
    },
    'annualLetterSavedAsNote': {
      'zh': '已存为笔记',
      'en': 'Saved',
    },
    'annualLetterSaveSuccess': {
      'zh': '已存为笔记，并打上 #{year}年终来信',
      'en': 'Saved as a note with #{year}年终来信',
    },
    'annualLetterSaveFailed': {
      'zh': '保存笔记失败，请稍后重试',
      'en': 'Failed to save note. Please try again.',
    },
    'annualLetterCopyEmptyWarning': {
      'zh': '当前范围内还没有可用的文字笔记，可先在右上角切换时间范围。',
      'en': 'No text notes in the current range. Try changing the range first.',
    },
    'annualLetterCopySuccess': {
      'zh': '已复制写信提示词与 {count} 条笔记，去粘贴给常用 AI 吧',
      'en': 'Copied prompt and {count} notes. Paste them into your AI app.',
    },
    'annualLetterHideDialogTitle': {
      'zh': '隐藏「{year} 年终来信」入口？',
      'en': 'Hide "{year} Year-End Letter"?',
    },
    'annualLetterHideDialogMessage': {
      'zh': '隐藏后，可随时在「设置 → 实验室」中重新开启。',
      'en': 'You can re-enable it anytime in Settings → Laboratory.',
    },
    'annualLetterHideConfirm': {
      'zh': '隐藏',
      'en': 'Hide',
    },
    'annualLetterHiddenNotice': {
      'zh': '已隐藏入口，可在「设置 → 实验室」重新打开',
      'en': 'Entry hidden. Re-enable it in Settings → Laboratory.',
    },
    'annualLetterLabSubtitle': {
      'zh': '每年 12 月 15 日至次年 1 月 15 日自动展示，手动开关后不受日期限制（长按首页礼盒可隐藏）',
      'en':
          'Auto-shown Dec 15–Jan 15 each year; toggling here overrides the date window (long-press Home icon to hide)',
    },
    'annualLetterExportExternal': {
      'zh': '导出提示词 + 笔记文件，发给外部 AI',
      'en': 'Export prompt + notes file for external AI',
    },
    'annualLetterExportExternalPrimary': {
      'zh': '导出提示词 + 笔记文件，发给常用 AI',
      'en': 'Export prompt + notes file for your AI',
    },
    'annualLetterExportSuccess': {
      'zh': '已导出提示词与 {count} 条笔记，可发给常用 AI',
      'en': 'Exported prompt and {count} notes for your AI',
    },
    'annualLetterExportFailed': {
      'zh': '导出文件失败，请稍后重试',
      'en': 'Failed to export file. Please try again.',
    },
    'annualLetterExcludeWeReadTitle': {
      'zh': '排除微信读书同步笔记',
      'en': 'Exclude WeRead synced notes',
    },
    'annualLetterExcludeWeReadSubtitle': {
      'zh': '默认不纳入从实验室「微信读书同步」导入的划线、想法与档案',
      'en':
          'Excludes highlights, thoughts, and archives imported via WeRead sync',
    },

    // ===== MCP 服务 =====
    'mcpService': {'zh': 'MCP 服务', 'en': 'MCP Service'},
    'mcpServiceSubtitle': {
      'zh': '在本机提供 MCP 接口，让外部 AI 检索笔记、认知地图与六视角洞察',
      'en':
          'Expose a local MCP interface so external AI tools can search notes, cognitive maps, and insights',
    },
    'mcpDesktopIntro': {
      'zh':
          '在本机 127.0.0.1 启动 MCP 服务，供 Cursor、Claude Desktop、Antigravity 等外部 AI 客户端安全访问你的笔记与认知地图。',
      'en':
          'Start an MCP server on local 127.0.0.1 so Cursor, Claude Desktop, Antigravity, and other AI clients can securely access your notes and cognitive map.',
    },
    'mcpDesktopOnlyNotice': {
      'zh': 'MCP 本地服务仅支持 Windows 桌面端；手机端通过 WebDAV 同步与桌面端共享笔记',
      'en':
          'The local MCP server is only supported on Windows desktop; mobile devices share notes with desktop via WebDAV sync.',
    },
    'mcpSectionService': {'zh': '服务', 'en': 'Service'},
    'mcpEnableService': {'zh': '启用 MCP 服务', 'en': 'Enable MCP Service'},
    'mcpEnableServiceSubtitle': {
      'zh': '仅监听本机回环地址，不会向局域网或公网开放',
      'en':
          'Listens only on localhost and is never exposed to LAN or the public internet',
    },
    'mcpUnsupportedPlatform': {
      'zh': '当前平台不支持启动本地 MCP 服务',
      'en': 'Local MCP service is not supported on this platform',
    },
    'mcpCurrentStatus': {'zh': '当前状态', 'en': 'Status'},
    'mcpStatusRunning': {'zh': '运行中', 'en': 'Running'},
    'mcpStatusStopped': {'zh': '已停止', 'en': 'Stopped'},
    'mcpStatusNotStarted': {'zh': '未启动', 'en': 'Not started'},
    'mcpStatusEndpointTapToCopy': {
      'zh': '{url}（点击复制）',
      'en': '{url} (tap to copy)',
    },
    'mcpCopiedEndpoint': {'zh': '已复制服务地址', 'en': 'Endpoint URL copied'},
    'mcpAutoStart': {'zh': '随桌面端自动启动', 'en': 'Auto-start with desktop app'},
    'mcpAutoStartSubtitle': {
      'zh': '启动 Windows 桌面端时自动拉起已启用的 MCP 服务',
      'en':
          'Automatically launch the enabled MCP server when Windows desktop starts',
    },
    'mcpListenPort': {'zh': '本地监听端口', 'en': 'Local listening port'},
    'mcpListenPortRunningSubtitle': {
      'zh': '修改端口后将自动重启服务',
      'en': 'Changing the port will automatically restart the server',
    },
    'mcpListenPortStoppedSubtitle': {
      'zh': '默认 {defaultPort}，范围 {minPort}–{maxPort}',
      'en': 'Default {defaultPort}, range {minPort}–{maxPort}',
    },
    'mcpSectionSecurity': {'zh': '安全与隐私', 'en': 'Security & Privacy'},
    'mcpAllowWrite': {'zh': '允许 AI 写入', 'en': 'Allow AI write access'},
    'mcpAllowWriteSubtitle': {
      'zh': '默认只读；开启后支持新建/追加/局部替换/待办勾选与保存洞察报告，修改前自动保存编辑历史快照，不开放删除',
      'en':
          'Read-only by default. When enabled, allows create, append, partial edit, todo toggle, and saving insight reports. Snapshots are saved before edits; delete is never allowed.',
    },
    'mcpNotifyOnWrite': {
      'zh': 'AI 写入时发送桌面通知',
      'en': 'Notify on AI writes',
    },
    'mcpNotifyOnWriteSubtitle': {
      'zh': '外部 AI 新建、修改笔记或保存洞察报告时弹出桌面通知',
      'en':
          'Show a desktop notification when an external AI creates or modifies notes or saves an insight report',
    },
    'mcpRequireUnlocked': {
      'zh': '启动锁锁定时拒绝访问',
      'en': 'Deny access when app is locked',
    },
    'mcpRequireUnlockedSubtitle': {
      'zh': '当应用处于锁定状态时，拒绝所有 MCP 请求',
      'en': 'Reject all MCP requests while the app lock is engaged',
    },
    'mcpMaskSensitiveData': {
      'zh': '敏感凭据自动脱敏',
      'en': 'Mask sensitive credentials',
    },
    'mcpMaskSensitiveDataSubtitle': {
      'zh': '返回内容前自动隐藏疑似 API Key、密码与令牌',
      'en':
          'Automatically redact suspected API keys, passwords, and tokens before returning content',
    },
    'mcpExcludedTags': {'zh': '排除隐私标签', 'en': 'Excluded privacy tags'},
    'mcpExcludedTagsSubtitle': {
      'zh': '带有这些标签的笔记不会暴露给外部 AI 客户端',
      'en': 'Notes with these tags are never exposed to external AI clients',
    },
    'mcpExcludedTagsNone': {'zh': '无', 'en': 'None'},
    'mcpExcludedTagsMore': {
      'zh': '{preview} 等 {count} 个',
      'en': '{preview} ({count} total)',
    },
    'mcpBearerToken': {
      'zh': '访问令牌（Bearer Token）',
      'en': 'Access Token (Bearer Token)',
    },
    'mcpBearerTokenSubtitle': {
      'zh': '点击可复制或重新生成令牌',
      'en': 'Tap to copy or regenerate the token',
    },
    'mcpTokenNotGenerated': {'zh': '未生成', 'en': 'Not generated'},
    'mcpSectionClients': {
      'zh': '接入外部 AI 客户端',
      'en': 'Connect External AI Clients',
    },
    'mcpCopyHttpConfig': {
      'zh': '复制 Streamable HTTP 配置 JSON',
      'en': 'Copy Streamable HTTP Config JSON',
    },
    'mcpCopyHttpConfigSubtitle': {
      'zh': '适用于 Cursor、Antigravity 等原生支持 HTTP MCP 的客户端',
      'en':
          'For clients with native HTTP MCP support such as Cursor and Antigravity',
    },
    'mcpCopiedHttpConfig': {
      'zh': '已复制 Streamable HTTP 配置 JSON',
      'en': 'Streamable HTTP config JSON copied',
    },
    'mcpCopyStdioConfig': {
      'zh': '复制 stdio 桥接配置 JSON',
      'en': 'Copy stdio Bridge Config JSON',
    },
    'mcpCopyStdioConfigSubtitle': {
      'zh': '适用于 Claude Desktop 等仅支持 stdio 的客户端',
      'en': 'For stdio-only clients such as Claude Desktop',
    },
    'mcpCopiedStdioConfig': {
      'zh': '已复制 stdio 桥接配置 JSON',
      'en': 'stdio bridge config JSON copied',
    },
    'mcpCopySkill': {
      'zh': '一键复制配套 SKILL.md',
      'en': 'Copy SKILL.md',
    },
    'mcpCopySkillSubtitle': {
      'zh': '复制配套技能说明，方便导入 Claude Code / Cursor / Antigravity',
      'en':
          'Copy the companion skill guide for Claude Code, Cursor, or Antigravity',
    },
    'mcpCopiedSkill': {
      'zh': '已复制 SKILL.md',
      'en': 'SKILL.md copied',
    },
    'mcpCopiedSkillWithPath': {
      'zh': '已复制 SKILL.md（文件位置：{path}）',
      'en': 'SKILL.md copied (file: {path})',
    },
    'mcpSectionAuditLog': {'zh': '最近调用记录', 'en': 'Recent Calls'},
    'mcpAuditLogCount': {'zh': '最近 {count} 条', 'en': 'Latest {count}'},
    'mcpAuditLogEmpty': {'zh': '暂无调用记录', 'en': 'No call records yet'},
    'mcpAuditLogEmptySubtitle': {
      'zh': '外部客户端访问 MCP 工具后，最近的调用日志会显示在这里',
      'en':
          'Recent call logs will appear here after external clients invoke MCP tools',
    },
    'mcpClearAuditLog': {'zh': '清空日志', 'en': 'Clear logs'},
    'mcpAuditLogCleared': {'zh': '已清空 MCP 调用日志', 'en': 'MCP call logs cleared'},
    'mcpOperationFailed': {
      'zh': '操作失败：{error}',
      'en': 'Operation failed: {error}',
    },
    'mcpPortFieldLabel': {
      'zh': '端口号（{minPort}–{maxPort}）',
      'en': 'Port ({minPort}–{maxPort})',
    },
    'mcpPortInvalid': {
      'zh': '请输入 {minPort} 到 {maxPort} 之间的整数',
      'en': 'Enter an integer between {minPort} and {maxPort}',
    },
    'mcpPortUpdated': {
      'zh': '监听端口已更新为 {port}',
      'en': 'Listening port updated to {port}',
    },
    'mcpExcludedTagsHint': {
      'zh': '使用逗号或换行分隔标签名，可不带 # 号',
      'en': 'Separate tag names with commas or newlines; # is optional',
    },
    'mcpExcludedTagsPlaceholder': {
      'zh': '例如：私密, 密码, 账单',
      'en': 'e.g., private, passwords, billing',
    },
    'mcpExcludedTagsCleared': {
      'zh': '已清空排除标签',
      'en': 'Excluded tags cleared',
    },
    'mcpExcludedTagsUpdated': {
      'zh': '已更新排除标签（{count} 个）',
      'en': 'Excluded tags updated ({count})',
    },
    'mcpTokenShow': {'zh': '显示令牌', 'en': 'Show token'},
    'mcpTokenHide': {'zh': '隐藏令牌', 'en': 'Hide token'},
    'mcpTokenCopy': {'zh': '复制 Token', 'en': 'Copy Token'},
    'mcpTokenCopied': {'zh': '已复制 Bearer Token', 'en': 'Bearer Token copied'},
    'mcpTokenRegenerate': {'zh': '重新生成 Token', 'en': 'Regenerate Token'},
    'mcpTokenRegenerateTitle': {
      'zh': '重新生成访问令牌',
      'en': 'Regenerate Access Token',
    },
    'mcpTokenRegenerateMessage': {
      'zh': '重新生成后，旧令牌将立即失效，已连接的外部 AI 客户端需要更新配置才能继续访问。确定继续吗？',
      'en':
          'The current token will be invalidated immediately, and connected AI clients will need to update their configuration. Continue?',
    },
    'mcpTokenRegenerated': {
      'zh': '已重新生成 Bearer Token',
      'en': 'Bearer Token regenerated',
    },
    'mcpTokenRegenerateFailed': {
      'zh': '重新生成失败：{error}',
      'en': 'Failed to regenerate token: {error}',
    },
    'mcpTestConnection': {'zh': '测试连接', 'en': 'Test Connection'},
    'mcpTestConnectionSubtitle': {
      'zh': '检查本地 /health 与 tools/list 接口连通性',
      'en': 'Check local /health and tools/list endpoint connectivity',
    },
    'mcpIncludedTags': {
      'zh': '仅允许指定标签（白名单）',
      'en': 'Allowlisted tags only',
    },
    'mcpIncludedTagsEmpty': {
      'zh': '未启用（允许全部非排除标签）',
      'en': 'Disabled (all non-excluded tags allowed)',
    },
    'mcpIncludedTagsHint': {
      'zh': '使用逗号或换行分隔标签名，留空表示不启用白名单',
      'en':
          'Separate tag names with commas or newlines; leave empty to disable',
    },
    'mcpAutoWriteClaude': {
      'zh': '一键写入 Claude Desktop 配置',
      'en': 'Write Claude Desktop config',
    },
    'mcpAutoWriteCursor': {
      'zh': '一键写入 Cursor 配置',
      'en': 'Write Cursor config',
    },
    'mcpClientConfigured': {
      'zh': '已配置 · {path}',
      'en': 'Configured · {path}',
    },
    'mcpClientNotConfigured': {
      'zh': '未配置 · {path}',
      'en': 'Not configured · {path}',
    },
    'mcpClientPreviewTitle': {
      'zh': '预览 {client} 配置',
      'en': 'Preview {client} config',
    },
    'mcpClientConfirmWrite': {'zh': '写入配置', 'en': 'Write Config'},
  };

  /// 获取翻译文本
  /// [key] - 翻译键
  /// [languageCode] - 语言代码 (zh, en)
  /// [fallback] - 备用文本（可选）
  static String get(String key, String languageCode, {String? fallback}) {
    final translations = _translations[key];
    if (translations == null) {
      return fallback ?? key;
    }

    return translations[languageCode] ??
        translations['en'] ?? // 英文作为备选
        translations['zh'] ?? // 中文作为备选
        fallback ??
        key;
  }

  /// 检查是否支持某个语言
  static bool isLanguageSupported(String languageCode) =>
      languageCode == 'zh' || languageCode == 'en';

  /// 获取所有支持的语言代码
  static List<String> getSupportedLanguages() => ['zh', 'en'];
}
