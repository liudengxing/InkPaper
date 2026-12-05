# 项目结构与构建指南

这份文档用于维护 InkPaper 项目。重点回答三个问题：

- 仓库里的主要文件和文件夹分别负责什么。
- Flutter 业务代码、平台代码、脚本和 CI 的边界在哪里。
- 后续怎样在本地构建，怎样通过 GitHub Actions 云端构建和发布。

本文只描述工程结构和构建流程，不记录任何密码、Token、证书口令或服务器口令。

> **最后同步（2026-11-24）**：`lib/services`（50 个）与 `lib/utils`（44 个）速查表已按当前文件逐条对齐，版本 `1.1.143+10243`；新增的本机备份、更新安装、微信读书与缩略图缓存相关文件都已登记。

## 仓库总览

InkPaper 是只面向 Android 的 Flutter 应用。核心业务代码在 `lib/`，原生外壳只有 `android/`，自动化入口集中在 `tool/inkpaper.dart` 和 `.github/workflows/`。

常用维护入口：

- `pubspec.yaml`：应用版本、依赖、资源入口。版本号以这里为准。
- `lib/main.dart`：Flutter 应用启动入口。
- `lib/config/`：应用级配置、品牌、资源路径、服务器和公开 URL。
- `lib/providers/app_provider.dart`：核心状态管理入口。
- `lib/routes/app_router.dart`：页面路由入口。
- `tool/inkpaper.dart`：项目 CLI，负责检查、测试、构建和打 tag 发布。
- `.github/workflows/ci.yml`：主分支和 PR 的持续集成。
- `.github/workflows/release.yml`：正式 tag 的云端发布构建。

## 顶层文件说明

- `.gitignore`：排除本地生成物、构建产物、签名文件、密钥和临时目录。
- `.gitleaks.toml`：密钥扫描配置，CI 会用它阻止 Token、密码、私钥进入仓库。
- `.metadata`：Flutter 项目元数据，通常不手动修改。
- `README.md`：中文项目首页，面向用户和维护者的简要说明。
- `README.en.md`：英文项目首页。
- `CHANGELOG.md`：中文更新日志，发布时用于生成 Release Notes。
- `CHANGELOG.en.md`：英文更新日志。
- `CODE_OF_CONDUCT.md`：社区行为准则。
- `CONTRIBUTING.md`：贡献指南。
- `LICENSE`：开源许可证。
- `SECURITY.md`：安全政策和漏洞反馈方式。
- `analysis_options.yaml`：当前 Dart/Flutter 静态分析规则。
- `analysis_options_strict.yaml`：更严格的分析规则备用文件。
- `flutter_native_splash.yaml`：Flutter 启动屏生成配置。
- `l10n.yaml`：Flutter 国际化生成配置。
- `pubspec.yaml`：项目名称、描述、版本、依赖、资源和 Flutter 配置。
- `pubspec.lock`：依赖锁定文件，用于保证本地和 CI 依赖版本一致。

## 顶层目录说明

- `.github/`：GitHub 相关配置，包括 Issue 模板、PR 模板、Dependabot 和 Actions。
- `android/`：Android 原生工程，包含 Gradle 配置、包名、权限、图标、启动页、通知图标、Kotlin 原生代码和签名读取逻辑。
- `assets/`：应用资源，当前主要放图片和字体文件。
- `docs/`：项目文档、维护说明、商店合规说明、用户指南、API 说明和官网静态协议页。
- `lib/`：Flutter/Dart 业务代码。
- `scripts/`：辅助脚本，例如 CI 入口、CI 日志注解、Gitee 镜像发布和 release notes。
- `test/`：单元测试和 widget 测试。
- `tool/`：项目级 Dart CLI。
- `release/`：历史发布产物目录。正式新版本以 GitHub Releases 为准。
- `key/`：本地签名材料目录，必须只保存在本机，不提交到 Git。
- `build/`、`.dart_tool/`、`coverage/`：构建、依赖和测试覆盖率生成物。

## lib 代码架构

`lib/` 是应用主体，建议按下面的职责边界维护。

- `lib/main.dart`
  - 应用启动入口。
  - 初始化 Flutter、Provider、主题、路由和基础服务。

- `lib/config/`
  - `app_config.dart`：全局配置、服务地址、公开 URL、云端校验 AppID/AppKey 默认值等。
  - `app_identity.dart`：应用名称、品牌标识等身份信息。
  - `asset_config.dart`：图片、Logo 等资源路径统一入口。

- `lib/l10n/`
  - `app_zh.arb`、`app_en.arb`：中文和英文文案源文件。
  - `app_localizations*.dart`：Flutter 国际化生成或兼容文件。
  - `translations.dart`：部分旧文案兼容入口。
  - 新增用户可见文案时，优先放进 ARB，不要散落在业务页面里。

- `lib/models/`
  - 纯数据模型和枚举。
  - 例如笔记、用户、公告、提醒、WebDAV 配置、侧边栏配置、标签颜色、排序状态、云校验响应等。
  - 这一层不应该直接写 UI。

- `lib/providers/`
  - Provider 状态管理。
  - `app_provider.dart` 管理应用主状态、笔记列表、同步、筛选、刷新、配置加载等。
  - `app_provider_sync.part.dart` 是同步相关逻辑的 part 文件，用于拆分主 Provider 体积。

- `lib/routes/`
  - `app_router.dart` 定义页面路由、错误页和特殊入口。
  - 新页面应该在这里注册路由，并确认返回路径是否符合实际使用场景。

- `lib/screens/`
  - 页面级 UI，每个文件通常对应一个完整页面。
  - 核心页面包括首页、详情页、标签页、设置页、登录注册、帮助、关于、WebDAV、AI 设置、导入导出、随机回顾、通知、账号删除等。
  - 页面内只保留页面组织逻辑，复杂业务尽量下沉到 `services/`、`utils/` 或 `widgets/`。

- `lib/services/`
  - 业务服务层。
  - 包括 API、数据库、Memos 同步、WebDAV、AI、相关笔记、标签统计、语音、权限、通知、监控、性能、导入解析等。
  - 涉及网络、数据库、文件、平台能力、第三方服务的代码优先放这里。

- `lib/themes/`
  - 应用主题、字体排版和文字样式入口。
  - 修改全局字号、颜色、组件样式时先看这里，避免页面里重复硬编码。

- `lib/utils/`
  - 无状态工具函数和辅助类。
  - 包括 Markdown/Memos 内容转换、标签解析、待办解析、时间处理、图片工具、响应式工具、日志、错误处理、分享图片等。

- `lib/widgets/`
  - 可复用 UI 组件。
  - 包括笔记卡片、编辑器、Markdown 渲染器、图片查看器、侧边栏、标签树、热力图、相关笔记面板、权限弹窗、更新弹窗等。
  - 多个页面共享的 UI 不要复制到 `screens/`。

## 关键业务文件

- `lib/widgets/note_editor.dart`：笔记编辑器，负责输入、工具栏、链接、富文本式 Markdown 操作等。
- `lib/widgets/memo_editing_controller.dart`：编辑器文本控制逻辑。
- `lib/widgets/memos_markdown_renderer.dart`：主页和详情页 Markdown 渲染核心。
- `lib/widgets/simple_memo_content.dart`：简化笔记内容展示。
- `lib/widgets/note_card.dart`：首页笔记卡片、展开收起、图片和交互入口。
- `lib/screens/image_viewer_screen.dart`：图片预览、多图浏览和退出交互（`c75fa13` 从 `widgets/` 移入）。
- `lib/widgets/sidebar.dart`：侧边栏、标签入口和导航。
- `lib/widgets/tag_tree_item.dart`：层级标签树 UI。
- `lib/screens/home_screen.dart`：首页整体页面。
- `lib/screens/note_detail_screen.dart`：笔记详情页。
- `lib/screens/tag_notes_screen.dart`：标签下笔记列表。
- `lib/screens/settings_screen.dart`：设置页入口。
- `lib/screens/about_screen.dart`：关于页。
- `lib/screens/help_screen.dart`：帮助页。
- `lib/screens/ai_settings_screen.dart`：AI 配置页。
- `lib/screens/webdav_settings_screen.dart`：WebDAV 设置和测试入口。
- `lib/services/database_service.dart`：本地数据库和迁移。
- `lib/services/api_service_factory.dart`：本地模式、官方服务器、自托管服务器之间的服务创建。
- `lib/services/memos_api_service_fixed.dart`：Memos API 对接。
- `lib/services/memos_resource_service.dart`：Memos 图片和资源处理。
- `lib/utils/sync_merge_helper.dart`：同步合并策略，涉及创建时间、更新时间和冲突处理（`c75fa13` 从 `services/` 移入）。
- `lib/services/webdav_service.dart`：WebDAV 基础访问。
- `lib/services/webdav_sync_engine.dart`：WebDAV 备份和恢复流程。
- `lib/services/backup_archive_service.dart`：本机备份 ZIP 的打包与解包（资源还原、路径重写、失败回滚）。
- `lib/services/backup_encryption_service.dart`：加密备份信封（AES-256-CBC + HMAC-SHA256 + PBKDF2），兼容 v1 老包。
- `lib/services/ai_insight_engine.dart`：AI 洞察。
- `lib/services/ai_enhanced_service.dart`：摘要、续写、标签推荐等增强能力。
- `lib/services/random_walk_index.dart`：相关笔记与随机漫步共用的本地索引。
- `lib/services/local_note_analysis_service.dart`：本地笔记分析。
- `lib/services/sentry_monitoring_service.dart`：Sentry 监控（Dart 侧错误上报，可选）。
- `lib/utils/thumb_cache.dart`：图片缩略图的持久化缓存（分档解码、磁盘索引、采样解码大图）。
- `lib/utils/startup_essentials.dart`：冷启动首帧前必须就绪的数据，一次 `Future.wait` 并行加载。

## lib 文件速查表

这一节按源码目录列出主要 Dart 文件的职责，后续定位问题时可以先按这里找入口。

### lib/config

- `app_config.dart`：应用全局配置中心，包括服务器、公开链接、功能开关默认值、告警阈值、云端校验默认配置和构建环境读取。
- `app_identity.dart`：应用身份信息，例如产品名、品牌标识和对外展示名称。
- `asset_config.dart`：统一管理应用内图片、Logo 等资源路径。

### lib/l10n

- `app_zh.arb`：中文文案源。
- `app_en.arb`：英文文案源。
- `app_localizations.dart`：Flutter 国际化主入口。
- `app_localizations_zh.dart`：中文本地化实现。
- `app_localizations_en.dart`：英文本地化实现。
- `app_localizations_simple.dart`：项目内轻量本地化兼容入口。
- `translations.dart`：历史翻译映射和兼容工具。

### lib/models

- `annotation_model.dart`：批注、回复、批注类型等数据结构。
- `announcement_model.dart`：登录页或应用公告的数据结构。
- `app_config_model.dart`：应用配置数据结构。
- `cloud_verification_models.dart`：官方云校验请求和响应模型。
- `load_more_state.dart`：分页加载状态模型。
- `note_model.dart`：笔记核心模型，包含内容、标签、资源、时间、引用、批注等字段。
- `notion_field_mapping.dart`：Notion 同步时的字段映射模型。
- `reminder_notification_model.dart`：提醒通知数据模型。
- `sidebar_config.dart`：侧边栏菜单、排序、隐藏项和展示配置。
- `sort_order.dart`：排序枚举和排序状态。
- `tag_color_model.dart`：标签颜色配置模型。
- `user_model.dart`：用户账号、登录态和用户信息模型。
- `webdav_config.dart`：WebDAV 地址、账号、路径、图片备份选项等配置模型。

### lib/providers

- `app_provider.dart`：应用主状态管理，承接笔记、用户、同步、搜索、标签、设置和 UI 状态。
- `app_provider_sync.part.dart`：`app_provider.dart` 的同步逻辑拆分文件。

### lib/routes

- `app_router.dart`：全局路由表，负责页面路径、跳转、错误页和特殊入口。

### lib/screens

- `about_screen.dart`：关于页，展示品牌、版本、介绍和相关链接。
- `account_deletion_screen.dart`：账号与数据删除入口和说明。
- `account_info_screen.dart`：账号信息查看和编辑。
- `ai_settings_screen.dart`：AI 服务配置、自定义提示词和模型输入。
- `data_cleanup_screen.dart`：本地数据清理页面。
- `feedback_screen.dart`：问题反馈页面。
- `flomo_import_screen.dart`：Flomo 数据导入页面。
- `forgot_password_screen.dart`：忘记密码流程。
- `help_screen.dart`：帮助中心页面。
- `home_screen.dart`：首页笔记流、搜索、发布入口、侧边栏和主交互。
- `import_export_main_screen.dart`：导入导出功能聚合入口。
- `laboratory_screen.dart`：实验室页面，目前作为开发中占位。
- `legal_document_screen.dart`：法律文档聚合页。
- `local_backup_restore_screen.dart`：本地备份和恢复页面。
- `login_screen.dart`：登录、官方服务器和自部署服务器连接入口。
- `note_detail_screen.dart`：笔记详情、编辑、图片、AI、相关笔记和更多操作入口。
- `notifications_screen.dart`：通知和提醒列表。
- `notion_settings_screen.dart`：Notion 同步配置页。
- `onboarding_screen.dart`：首次使用引导。
- `performance_dashboard_screen.dart`：性能指标和日志调试页面。
- `preferences_screen.dart`：偏好设置页面。
- `privacy_policy_screen.dart`：隐私政策展示页。
- `random_review_screen.dart`：随机回顾页面。
- `register_screen.dart`：注册页面。
- `server_info_screen.dart`：服务器信息和连接管理。
- `settings_screen.dart`：设置首页。
- `sidebar_customization_screen.dart`：侧边栏自定义排序、隐藏和展示配置。
- `tag_notes_screen.dart`：某个标签下的笔记列表。
- `tags_screen.dart`：全部标签列表和标签管理。
- `user_agreement_screen.dart`：用户协议展示页。
- `webdav_settings_screen.dart`：WebDAV 配置、测试、备份和恢复入口。
- `weread_import_screen.dart`：微信读书数据导入页面。

### lib/services

> 50 个文件（2026-11-24 重数）。`c75fa13` 把排序/标签/分页/同步合并/同步状态等纯函数移到了 `lib/utils/`；`ARCH-LAYER` 系列清理删掉了 10 个零调用服务，本表只列当前存在的文件。

- `ai_enhanced_service.dart`：AI 摘要、续写、标签推荐等增强能力。
- `ai_insight_engine.dart`：六视角 AI 洞察的提示词编排与报告生成。
- `ai_insight_service.dart`：一次洞察的模型调用、流式输出与结果解析。
- `api_service_factory.dart`：按本地模式 / 官方服务器 / 自部署服务器创建 Memos 服务。
- `apk_install_service.dart`：拉起系统安装器安装新版本 APK。
- `app_info_service.dart`：应用版本号与构建号的单一真源。
- `attachment_maintenance_service.dart`：服务端附件的离线缓存维护（补齐与清理）。
- `backup_archive_service.dart`：本机备份 ZIP 的打包与解包（资源还原、路径重写、失败回滚）。
- `backup_encryption_service.dart`：加密备份信封（AES-256-CBC + HMAC-SHA256 + PBKDF2），兼容 v1 老包。
- `cloud_verification_service.dart`：官方服务器校验、AppID/AppKey 验证和登录前置检查。
- `database_service.dart`：SQLite 本地数据库、表结构、迁移、分页查询与写入。
- `deepseek_api_service.dart`：DeepSeek / OpenAI 兼容接口调用。
- `draft_service.dart`：编辑器草稿的存取与清理。
- `feature_flag_service.dart`：功能开关（首帧前读本地，首帧后刷远程）。
- `feed_snapshot_service.dart`：首页首屏快照，供桌面小组件与冷启动秒开。
- `iflytek_speech_service.dart`：讯飞语音识别（唯一的语音链路，默认关闭）。
- `insight_history_service.dart`：AI 洞察报告的历史存取。
- `local_note_analysis_service.dart`：本地笔记内容分析（词频、标签、相似度）。
- `local_reference_service.dart`：本地引用关系处理（离线可用）。
- `memos_api_service_fixed.dart`：Memos API 对接实现（兼容 v0.21 → v0.27+）。
- `memos_resource_service.dart`：Memos 图片资源上传、下载和解析。
- `note_actions_service.dart`：把 `AppProvider` 的写操作包成无 UI 依赖的服务。
- `note_edit_history_service.dart`：笔记编辑历史版本。
- `notes_qa_service.dart`：「问笔记」的一轮对话编排。
- `notification_service.dart`：本地通知（Android AlarmManager）。
- `notion_api_service.dart`：Notion API 调用。
- `notion_sync_service.dart`：Notion 双向同步流程。
- `observability_service.dart`：日志级别、结构化日志与追踪。
- `performance_monitor_service.dart`：性能计时、指标采集和报告。
- `periodic_review_service.dart`：周/月回顾的数据准备与总结缓存。
- `preferences_service.dart`：SharedPreferences 配置读写。
- `random_review_selector_service.dart`：随机回顾的取样区间与候选筛选。
- `random_walk_index.dart`：随机漫步与相关笔记共用的局部索引。
- `reminder_notification_service.dart`：提醒通知的数据库存储与调度。
- `sentry_monitoring_service.dart`：Sentry 错误上报。
- `speech_service.dart`：语音输入统一入口（只转发给讯飞）。
- `startup_update_service.dart`：开屏自动检查更新。
- `tag_stats_service.dart`：侧边栏与标签页的标签统计。
- `unified_reference_manager.dart`：双向引用关系管理。
- `update_check_diagnostics.dart`：上一次更新检查的结论，供「关于」页展示。
- `update_check_service.dart`：更新检查的多个数据源与汇总。
- `update_download_service.dart`：安装包下载与进度。
- `update_installer.dart`：应用内更新的「下载 → 安装」链路。
- `webdav_service.dart`：WebDAV 基础请求、目录、上传下载。
- `webdav_sync_engine.dart`：WebDAV 备份、恢复、图片附件处理。
- `weread_api_service.dart`：微信读书 Agent 网关接口。
- `weread_note_builder.dart`：把划线 / 想法翻译成 InkPaper 笔记。
- `weread_sync_service.dart`：微信读书同步的阶段编排与读完档案整理。
- `widget_snapshot_service.dart`：桌面小组件快照的构建与写入。

### lib/themes

- `app_theme.dart`：应用颜色、组件基础主题和明暗模式样式。
- `app_typography.dart`：应用排版体系。
- `typography.dart`：文字样式兼容或补充定义。

### lib/utils

> 44 个文件（2026-11-24 重数）。这里放无状态工具与纯计算；同步合并、排序、分页、缩略图缓存等原在 `services/` 或页面里的逻辑都已收在这里。

- `attachment_cache.dart`：服务端附件的本地只读缓存索引。
- `attachment_maintenance.dart`：附件缓存与缩略图的磁盘记账、补齐与清理。
- `error_handler.dart`：统一错误处理，集成 Sentry 上报。
- `home_tag_filter.dart`：首页标签屏蔽的纯计算。
- `image_cache_manager.dart`：图片缓存管理。
- `image_decode_width.dart`：缩略图解码宽度分桶。
- `image_utils.dart`：图片压缩、保存、格式和路径处理。
- `insight_text_spans.dart`：「[12]」这类角标的点击回调容器。
- `live_photo_utils.dart`：Motion Photo / Live 图的动态片段解析与配对。
- `logger.dart`：结构化日志（级别、格式化、性能）。
- `media_paths.dart`：笔记媒体的类型判定（图片 / 视频 Markdown 口径）。
- `memos_content_helper.dart`：Memos 内容格式处理与媒体路径提取。
- `memos_markdown_converter.dart`：Memos Markdown 与标准 Markdown 互转。
- `native_thumb_decoder.dart`：HEIC / HEIF 缩略图的原生解码通道。
- `network_utils.dart`：网络状态和请求辅助。
- `note_dedupe.dart`：附件资源 uid 解析与同内容笔记判重。
- `note_image_anchor.dart`：编辑器里「图片锚点」偏移的纯计算。
- `note_preview_builder.dart`：卡片预览的轻量行内样式构建。
- `note_sorting_helper.dart`：首页排序子句，供 SQLite 分页查询使用。
- `note_tags_helper.dart`：笔记标签的轻量提取。
- `note_timestamp_format.dart`：flomo 风格的缩减时间格式。
- `notes_context_builder.dart`：「问笔记」的上下文编号与 token 预算。
- `notes_pagination_helper.dart`：分页加载状态与去重辅助。
- `performance_tracker.dart`：轻量性能追踪（仅本地日志，不上报）。
- `pull_refresh_physics.dart`：放大下拉位移，缩短触发刷新所需的行程。
- `release_notes_formatter.dart`：把 Release 说明精简成弹窗文案。
- `responsive_utils.dart`：响应式布局换算。
- `revisioned_future_cache.dart`：按语料版本号缓存一次昂贵构建的结果。
- `share_image_widget.dart`：分享图片 / 长图的版式与渲染。
- `share_utils.dart`：分享图片生成与系统分享。
- `shared_payload_utils.dart`：分享来源包名 → 来源标签。
- `snackbar_utils.dart`：统一提示条与撤销条样式。
- `startup_essentials.dart`：冷启动首帧前必须就绪的数据，一次 `Future.wait` 并行加载。
- `sync_merge_helper.dart`：同步合并、去重与时间字段保护。
- `sync_status_helper.dart`：同步状态展示辅助。
- `tag_input_helper.dart`：编辑器「#标签」补全的纯计算。
- `tag_path_utils.dart`：层级标签路径处理。
- `tag_utils.dart`：标签解析、格式化和正则。
- `text_analysis_utils.dart`：文本分析辅助。
- `text_style_helper.dart`：文字样式的静态辅助。
- `thumb_cache.dart`：图片缩略图的持久化缓存（分档解码、磁盘索引、大图采样解码）。
- `time_utils.dart`：时间格式化与时间戳转换。
- `todo_parser.dart`：Markdown 待办解析与切换。
- `typewriter_text.dart`：打字机式重排（只重排正在输入的那一段）。

### lib/widgets

- `animated_checkbox.dart`：自定义动画复选框。
- `annotations_sidebar.dart`：批注侧边栏。
- `cached_avatar.dart`：头像缓存显示组件。
- `heatmap.dart`：笔记热力图。
- `image_viewer_screen.dart`：图片预览和多图浏览。
- `intelligent_related_notes_sheet.dart`：智能相关笔记面板。
- `interactive_markdown.dart`：可交互 Markdown，支持待办点击。
- `ios_datetime_picker.dart`：Cupertino 风格日期时间选择器，用于提醒时间设置。
- `memo_editing_controller.dart`：编辑器控制器。
- `memos_markdown_renderer.dart`：Memos Markdown 渲染器。
- `note_card.dart`：首页笔记卡片。
- `note_editor.dart`：笔记编辑器。
- `note_more_options_menu.dart`：笔记更多操作菜单。
- `permission_dialog.dart`：权限请求弹窗。
- `permission_guide_dialog.dart`：权限引导弹窗。
- `privacy_policy_dialog.dart`：首次启动隐私协议弹窗。
- `progress_overlay.dart`：全局进度遮罩。
- `references_sidebar.dart`：引用关系侧边栏。
- `related_notes_bottom_sheet.dart`：相关笔记底部弹层。
- `saveable_image.dart`：可保存图片组件。
- `share_image_preview_screen.dart`：分享图片预览页。
- `sidebar.dart`：应用侧边栏。
- `simple_memo_content.dart`：简化笔记内容展示。
- `tag_color_picker.dart`：标签颜色选择器。
- `tag_tree_item.dart`：层级标签树节点。
- `update_dialog.dart`：更新提示弹窗。

## docs 目录

- `docs/README.md`：文档索引。
- `docs/MAINTENANCE.md`：版本、检查、构建和发布维护流程。
- `docs/STORE_COMPLIANCE.md`：Google Play 提交前检查。
- `docs/PROJECT_STRUCTURE_AND_BUILD.md`：当前这份结构和构建指南。
- `docs/api/README.md`：API 说明英文入口。
- `docs/api/README.zh.md`：API 说明中文入口。
- `docs/architecture/README.md`：架构概览。
- `docs/architecture/adr/`：架构决策记录。
- `docs/development/debugging.md`：调试说明。
- `docs/development/troubleshooting.md`：常见问题排查。
- `docs/user-guide/`：用户使用指南。
- `docs/site/privacy.html`：官网隐私政策静态页。
- `docs/site/agreement.html`：官网用户协议静态页。
- `docs/site/account-deletion.html`：官网账号与数据删除说明页。

官网协议页更新后，需要同步部署到 `inkpaper.cn`，同时确认应用内法律文档和公开网页内容一致。

## 平台目录（只有 Android）

### Android

主要文件：

- `android/app/build.gradle`：Android 应用配置。包名为 `com.didichou.inkpaper`，版本来自 `pubspec.yaml`，Release 构建强制要求签名配置。
- `android/app/src/main/AndroidManifest.xml`：权限、Activity、Provider、应用入口配置。
- `android/app/src/debug/AndroidManifest.xml`：Debug 专用配置。
- `android/app/src/profile/AndroidManifest.xml`：Profile 专用配置。
- `android/app/src/main/kotlin/com/didichou/InkPaper/MainActivity.kt`：Android 主 Activity。
- `android/app/src/main/kotlin/com/didichou/InkPaper/AlarmReceiver.kt`：提醒通知相关广播接收。
- `android/app/src/main/kotlin/com/didichou/InkPaper/ReleaseLog.kt`：原生日志辅助。
- `android/app/src/main/res/`：Android 图标、启动页、通知图标、主题和文件共享路径。
- `android/gradle.properties`、`android/settings.gradle`、`android/build.gradle`：Gradle 工程配置。
- `android/inkpaper-new-cert.der`：用于校验正式签名证书的公开证书材料，不是私钥。

不要提交：

- `android/key.properties`
- `android/inkpaper-new-release.keystore`
- 任何 `.keystore`、`.jks`、`.p12`、`.pem` 私密文件

## assets 目录

- `assets/images/logo.png`：主 Logo。
- `assets/images/black2logo.png`：黑色或深色场景 Logo。
- `assets/fonts/`：字体文件。当前 `pubspec.yaml` 没有启用这些字体作为 Flutter font family，应用主要使用系统字体和 Google Fonts 能力。

新增资源后需要同时检查：

- 是否已在 `pubspec.yaml` 的 `flutter.assets` 或字体配置中声明。
- 是否有版权或商用授权问题。
- 是否影响包体积。

## scripts 和 tool

优先使用 `tool/inkpaper.dart`，它是统一维护入口。

`tool/inkpaper.dart` 支持：

- `doctor`：运行 `flutter doctor -v`。
- `deps`：运行 `flutter pub get`。
- `analyze`：运行 `flutter analyze`。
- `test`：运行 `flutter test`。
- `test --coverage`：运行测试并生成覆盖率。
- `verify`：依次执行依赖安装、分析和测试。
- `verify --coverage`：执行完整检查并生成覆盖率。
- `store-check`：检查版本、包名、签名约束、权限、隐私清单、公开 URL、云校验配置和 Release 工作流关键项。
- `build android-debug`：构建 Android Debug APK。
- `build android-release`：构建 Android Release APK，需要本地签名文件。
- `build android-aab`：构建 Android Release AAB，需要本地签名文件。
- `all`：等价于 `build android-release`。
- `run`：运行到当前连接的 Android 设备。
- `run <deviceId>`：运行到指定 Flutter 设备。
- `release vX.Y.Z`：校验版本和工作区干净后创建并推送 tag，触发云端 Release。
- `clean`：运行 `flutter clean`。

辅助脚本：

- `scripts/ci.sh`：旧 CI 入口，保留兼容，只接受 Android 目标。
- `scripts/ci_annotate.sh`：把失败 job 的日志转成 GitHub Checks 注解。
- `scripts/publish_gitee.sh`：把 main 分支与 tag 同步到 Gitee 镜像仓。
- `scripts/release_notes.py`：从更新日志提取指定版本 Release Notes。

## test 目录

- `test/unit/`：单元测试，覆盖模型、数据库、Memos API、同步、标签、AI、本地分析、WebDAV、待办解析等。
- `test/widget_tests/`：组件测试，覆盖编辑器、Markdown 渲染、笔记卡片展开、表单校验、UI 组件等。
- `test/widget_test.dart`：Flutter 默认入口改造后的基础 widget 测试。
- `test/widget_test.dart.bak`：历史备份文件，后续清理测试结构时可评估是否删除。

常用测试命令：

```bash
dart tool/inkpaper.dart test
dart tool/inkpaper.dart test --coverage
dart tool/inkpaper.dart verify
dart tool/inkpaper.dart verify --coverage
```

## 本地开发准备

基础要求：

- Flutter stable。
- Dart SDK 随 Flutter 安装。
- Git。
- Android Studio 或 Android SDK（compileSdk 34 / build-tools 34.0.0）+ JDK 17。
- Android 真机或模拟器（`adb devices` 能看到设备）。

首次拉取后：

```bash
git clone https://github.com/liudengxing/InkPaper.git
cd InkPaper
dart tool/inkpaper.dart doctor
dart tool/inkpaper.dart deps
dart tool/inkpaper.dart verify
```

如果只想快速运行到当前连接设备：

```bash
dart tool/inkpaper.dart run
```

## 本地构建

Android Debug：

```bash
dart tool/inkpaper.dart build android-debug
```

Android Release APK：

```bash
dart tool/inkpaper.dart build android-release
```

Android Release AAB：

```bash
dart tool/inkpaper.dart build android-aab
```

Android 按 ABI 拆包（测包体和分渠道安装用）：

```bash
dart tool/inkpaper.dart build android-release-split
```

构建只需要 JDK 17 + Android SDK，云端构建在 `ubuntu-latest` runner 上完成，本地与 CI 走同一条命令。

## Android 本地签名

Release APK/AAB 需要本地签名文件。工程会读取：

- `android/key.properties`
- `android/inkpaper-new-release.keystore`

`android/key.properties` 需要包含：

```properties
storeFile=../inkpaper-new-release.keystore
storePassword=你的本地密码
keyAlias=你的 alias
keyPassword=你的本地密码
```

这些文件必须留在本机，不要提交。`.gitignore` 已经排除它们。构建时如果缺少签名配置，`android/app/build.gradle` 会主动失败，避免产出无法覆盖安装或签名错误的正式包。

正式签名必须保持一致，否则用户无法覆盖安装旧版本。每次发版前至少检查：

```bash
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart build android-release
dart tool/inkpaper.dart build android-aab
```

## 版本号规则

版本号统一在 `pubspec.yaml`：

```yaml
version: 1.1.13+10113
```

含义：

- `1.1.13`：用户看到的版本名。
- `10113`：构建号，Android versionCode 会从这里派生。

发布 tag 必须匹配版本名。比如：

```yaml
version: 1.1.13+10113
```

对应 tag：

```bash
v1.1.13
```

不要在 `android/` 里的平台文件手动重复改版本号，版本统一由 `pubspec.yaml` 下发。

## 云端 CI

`.github/workflows/ci.yml` 会在 PR、主分支 push 和手动触发时运行。

默认检查：

- `dart tool/inkpaper.dart store-check`
- `dart tool/inkpaper.dart verify --coverage`
- gitleaks 密钥扫描
- Android Debug APK

手动触发 CI 时如果启用 `release_build`，Android 会恢复签名 secrets 并构建 Release APK/AAB。

## 云端正式发布

正式发布由 `.github/workflows/release.yml` 处理。触发方式是推送 `vX.Y.Z` tag。

发布前本地流程：

```bash
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart verify
git status --short
git add pubspec.yaml CHANGELOG.md CHANGELOG.en.md docs README.md
git commit -m "chore: prepare vX.Y.Z"
git push origin main
dart tool/inkpaper.dart release vX.Y.Z
```

`release` 命令会检查：

- tag 格式正确。
- tag 和 `pubspec.yaml` 的版本名一致。
- 工作区没有未提交改动。
- 本地和远端都没有同名 tag。

tag 推送后，GitHub Actions 会执行：

- 版本和 tag 匹配检查。
- Release Notes 提取。
- Store 检查、Analyze、Test。
- gitleaks 密钥扫描。
- Android 签名 secrets 检查。
- Android Release APK 和 AAB 构建。
- Android 签名证书指纹校验。
- 同步代码与 tag 到 Gitee 镜像仓。
- 创建 GitHub Release 并上传产物，再补传到 Gitee Release。

当前 Release 产物只有两个：

- `InkPaper-vX.Y.Z-android.apk`
- `InkPaper-vX.Y.Z-android.aab`

## GitHub Actions Secrets

Release 工作流至少需要这些 Secrets：

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

可选构建参数：

- `SENTRY_DSN`

这些值只放在 GitHub Repository Secrets 或本机环境变量里，不写入仓库文档，不写入源码注释，不写入 issue，不写入 commit。

本地临时构建可以用环境变量传入可选参数：

```bash
SENTRY_DSN=xxx dart tool/inkpaper.dart build android-release
```

## 不要提交的内容

不要提交：

- Android keystore、JKS、P12、P8、mobileprovision、私钥、证书密码。
- `android/key.properties`。
- `.env`、服务器密码、GitHub Token、云服务 Token。
- 用户导出的笔记、数据库、备份包、WebDAV 备份。
- `build/`、`.dart_tool/`、Gradle 缓存。
- 手动下载的临时压缩包和安装包。

提交前建议执行：

```bash
git status --short
git diff --check
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart verify
```

## 常见维护任务

新增页面：

- 在 `lib/screens/` 新建页面。
- 在 `lib/routes/app_router.dart` 注册路由。
- 页面文案进入 `lib/l10n/*.arb`。
- 共享组件放到 `lib/widgets/`。
- 业务逻辑尽量放到 `lib/services/` 或 `lib/providers/`。

新增接口或同步能力：

- 网络/API 逻辑放到 `lib/services/`。
- 数据结构放到 `lib/models/`。
- 本地存储改动需要更新 `lib/services/database_service.dart` 并补迁移测试。
- 涉及 Memos 内容格式时同步检查 `memos_content_helper.dart`、`memos_markdown_converter.dart` 和渲染器。

新增用户可见文案：

- 修改 `lib/l10n/app_zh.arb` 和 `lib/l10n/app_en.arb`。
- 运行 `dart tool/inkpaper.dart deps` 或 Flutter 生成流程。
- 检查长文本、英文、动态字体下是否溢出。

新增图片或图标：

- 放入 `assets/images/` 或 `android/app/src/main/res/`。
- 更新 `pubspec.yaml` 或 Android 资源配置。
- 检查浅色、深色、不同屏幕尺寸下的显示效果。

修改版本并发布：

- 改 `pubspec.yaml`。
- 更新 `CHANGELOG.md` 和 `CHANGELOG.en.md`。
- 跑 `store-check` 和 `verify`。
- 提交并推送 main。
- 执行 `dart tool/inkpaper.dart release vX.Y.Z`。
- 等待 GitHub Actions Release 全部成功。

修改签名：

- 谨慎处理。正式签名变化会影响 Android 覆盖安装和商店升级链路。
- 修改前备份旧签名材料。
- 修改后必须验证证书指纹、APK、AAB 和覆盖安装。
- 不要把签名密码写进仓库。

## 出问题时先看哪里

构建依赖失败：

- 运行 `dart tool/inkpaper.dart doctor`。
- 运行 `flutter clean` 或 `dart tool/inkpaper.dart clean` 后重新 `deps`。
- 检查 `ANDROID_HOME`、JDK 版本（必须 17）与 Gradle 下载网络。

Android Release 失败：

- 检查 `android/key.properties` 是否存在且字段完整。
- 检查 keystore 路径是否正确。
- 检查签名 alias 和密码是否匹配。
- 检查 CI Secrets 是否完整。

页面文案不对或没有国际化：

- 搜索硬编码中文或英文。
- 把用户可见文案迁移到 ARB。
- 检查帮助页、设置页、关于页、法律页是否和实际功能一致。

笔记渲染、搜索、同步异常：

- Markdown 和 Memos 格式先看 `lib/widgets/memos_markdown_renderer.dart`、`lib/utils/memos_content_helper.dart`、`lib/utils/memos_markdown_converter.dart`。
- 搜索显示先看 `home_screen.dart`、`note_card.dart`、`simple_memo_content.dart`。
- 同步时间和热力图先看 `sync_merge_helper.dart`、`incremental_sync_service.dart`、`database_service.dart`。

## 推荐工作流

日常开发：

```bash
git pull --rebase
dart tool/inkpaper.dart deps
dart tool/inkpaper.dart verify
dart tool/inkpaper.dart run
```

提交前：

```bash
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart verify
git diff --check
git status --short
```

正式发布：

```bash
dart tool/inkpaper.dart store-check
dart tool/inkpaper.dart verify
git push origin main
dart tool/inkpaper.dart release vX.Y.Z
```

发布后：

- 打开 GitHub Actions Release 工作流，确认所有 job 成功。
- 打开 GitHub Releases，确认所有产物都已上传。
- 下载 Android APK 做覆盖安装测试。
- 如要上架 Google Play，用发布流程产出的签名 AAB 提交流程继续处理。

## 三渠道发版收尾

1.1.155 的字体下载试验已取消，下次正式版从 1.1.156 继续；字体保持
1.1.154 的内置方式，保留第三方字体导入。

1. 更新版本与中英文更新日志，执行 store-check 和 verify，检查正式签名。
2. 推送 main 与对应 tag，等待 GitHub Release 的完整 APK 和签名 AAB。
3. 用夸克官方工具把同一完整 APK 上传到应用现有分享文件夹，保留版本化文件名；
   通过原公开分享链接确认新文件和大小。首次账号授权在官方授权页完成，
   工具状态、凭据与上传日志均不进入仓库。
4. Gitee 镜像任务只同步代码、标签与发行说明，附件必须另行补传。完整 APK
   超过 Gitee 限制时，从同一发布提交构建正式签名的 ARM64 包，文件名仍为
   InkPaper-vX.Y.Z-android.apk；32 位设备使用 GitHub 或网盘的完整包。
5. 用 scripts/gitee_release.py 的 --dist 与 --assets 参数上传本地产物，
   再匿名访问发行版 APK 直链，核对实际文件大小与签名。
6. 确认三处下载可用后才记录发版完成；若某渠道授权或上传阻断，明确记录未完成。

本机私有目录、手机测试数据、账号标识和凭据不写入公开文档。

### 1.1.156 发版流程复验

- 夸克官方工具首次授权及自动上传已跑通。上传 GitHub 完整 APK 后，
  通过应用原有公开分享链接核对版本化文件名和字节数，链接保持不变。
- Gitee 除单附件限制外，还有仓库总附件配额。1.1.156 首次补传因
  1 GB 总配额被拒绝；盘点并确认 GitHub 备份后，经用户明确批准，
  仅删除 1.1.86、1.1.87 两个旧 APK，保留版本页面、标签和源码。
- 补传完成后必须匿名实际下载 APK 直链，核对 HTTP 200、完整字节数和
  SHA-256，不能只确认 API 上传成功或发行页存在。
- 本次公开更新说明只展示网盘和 GitHub，不提镜像渠道；技术验收记录单独维护。
- 2026-12-05 用户追加长期授权：后续 Gitee 默认仅保留语义版本号最新的 5 个
  正式 Release；更旧的发行页及附件可以直接清理，不再逐次询问。保留 Git 标签、
  源码与提交历史，GitHub 全部发行记录和附件、夸克文件不在清理范围内。
- 清理前完整分页盘点，记录保留的 5 个版本和待删 ID，核对旧版本在 GitHub
  的发行页与 APK 下载仍可用；正常在新版补传及匿名下载校验通过后清理。
  若配额阻止补传，可先清理保留集合以外且 GitHub 有副本的旧发行版以腾出空间。
  草稿、预发行版和无法识别的版本标签暂不自动处理。执行细则见
  [维护文档](MAINTENANCE.md#gitee-attachment-quota)。
- GitHub 作为长期归档，默认保留全部版本。根据
  [GitHub 官方说明](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases)
  （2026-12-05 核对），单个 Release 最多 1,000 个附件、每个附件小于 2 GiB，
  Release 总大小和下载带宽没有限额；与 Git 仓库、LFS、Actions 产物配额分开。
