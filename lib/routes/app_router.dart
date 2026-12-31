import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/about_screen.dart';
import 'package:inkpaper/screens/ai_insight_screen.dart';
import 'package:inkpaper/screens/ai_settings_screen.dart';
import 'package:inkpaper/screens/analytics_consent_screen.dart';
import 'package:inkpaper/screens/cognitive_map_view.dart';
import 'package:inkpaper/screens/data_cleanup_screen.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_pushed_route_frame.dart';
import 'package:inkpaper/screens/donation_screen.dart';
import 'package:inkpaper/screens/draft_box_screen.dart';
import 'package:inkpaper/screens/feedback_screen.dart';
import 'package:inkpaper/screens/flomo_import_screen.dart';
import 'package:inkpaper/screens/help_screen.dart';
import 'package:inkpaper/screens/home_screen.dart';
import 'package:inkpaper/screens/home_tag_filter_screen.dart';
import 'package:inkpaper/screens/image_gallery_screen.dart';
import 'package:inkpaper/screens/import_export_main_screen.dart';
import 'package:inkpaper/screens/laboratory_screen.dart';
import 'package:inkpaper/screens/local_backup_restore_screen.dart';
import 'package:inkpaper/screens/mcp_settings_screen.dart';
import 'package:inkpaper/screens/memos_import_screen.dart';
import 'package:inkpaper/screens/note_card_split_preview_screen.dart';
import 'package:inkpaper/screens/note_card_split_source_screen.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:inkpaper/screens/note_detail_screen.dart';
import 'package:inkpaper/screens/note_edit_history_screen.dart';
import 'package:inkpaper/screens/notifications_screen.dart';
import 'package:inkpaper/screens/notion_settings_screen.dart';
import 'package:inkpaper/screens/obsidian_import_screen.dart';
import 'package:inkpaper/screens/performance_dashboard_screen.dart';
import 'package:inkpaper/screens/periodic_review_screen.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/screens/random_review_screen.dart';
import 'package:inkpaper/screens/random_walk_screen.dart';
import 'package:inkpaper/screens/recently_deleted_screen.dart';
import 'package:inkpaper/screens/security_settings_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/screens/sidebar_customization_screen.dart';
import 'package:inkpaper/screens/tag_notes_screen.dart';
// import 'package:inkpaper/screens/splash_screen.dart'; // 🚀 大厂标准：不需要自定义启动页，只用Native Splash
import 'package:inkpaper/screens/tags_screen.dart';
import 'package:inkpaper/screens/user_agreement_screen.dart';
import 'package:inkpaper/screens/voice_model_settings_screen.dart';
import 'package:inkpaper/screens/webdav_settings_screen.dart';
import 'package:inkpaper/screens/weread_sync_screen.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_card_save_service.dart';
import 'package:inkpaper/services/note_card_split_service.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';

const bool _screenshotMode = bool.fromEnvironment('INKPAPER_SCREENSHOT_MODE');
const String _screenshotInitialLocation = String.fromEnvironment(
  'INKPAPER_INITIAL_LOCATION',
  defaultValue: '/',
);

String _resolvedInitialLocation() {
  final location = _screenshotInitialLocation.trim();
  if (location.isEmpty || !location.startsWith('/')) {
    return '/';
  }
  return location;
}

// 自定义路由，用于实现从上往下的返回动画

// 🎯 侧边栏专用页面切换动画 - 纯交叉溶解效果（大厂标准）
// 🔥 核心理念：微信/QQ的做法 - 几乎纯粹的交叉溶解，极小位移
// 关键发现：平级页面切换不应该有明显位移！主要靠透明度变化！
Page<void> buildDrawerTransition({
  required BuildContext context,
  required GoRouterState state,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      // 🎨 使用linear曲线（最简单最稳定）
      // 对于交叉溶解，线性变化反而最自然
      final curve = CurvedAnimation(
        parent: animation,
        curve: Curves.linear, // 线性变化，稳定平滑
        reverseCurve: Curves.linear,
      );

      // 🎨 新页面线性淡入（交叉溶解的核心）
      final newPageFade = Tween<double>(
        begin: 0,
        end: 1,
      ).animate(curve);

      // 💨 旧页面线性淡出（交叉溶解的核心）
      final oldPageFade = Tween<double>(
        begin: 1,
        end: 0,
      ).animate(
        CurvedAnimation(
          parent: secondaryAnimation,
          curve: Curves.linear,
        ),
      );

      return Stack(
        children: [
          // 旧页面（原地淡出）
          if (secondaryAnimation.status != AnimationStatus.dismissed)
            FadeTransition(
              opacity: oldPageFade,
              child: child,
            ),
          // 新页面（原地淡入）
          FadeTransition(
            opacity: newPageFade,
            child: child,
          ),
        ],
      );
    },
    // ⏱️ 400ms从容的动画时长
    transitionDuration: const Duration(milliseconds: 400),
    reverseTransitionDuration: const Duration(milliseconds: 400),
  );
}

// 🎯 定义统一的侧滑动画 - 大厂级丝滑体验（参考iOS/微信/支付宝标准）
// 📊 动画参数说明：
// - iOS标准：300-350ms，使用spring曲线
// - Material Design 3：300ms，使用emphasized曲线
// - 微信/支付宝/QQ：300-350ms，带视差和弹性效果
// 用途：普通页面跳转（非侧边栏触发）
Page<void> buildSlideTransition({
  required BuildContext context,
  required GoRouterState state,
  required Widget child,
  Offset? begin,
}) {
  // 🎯 Android使用自定义丝滑动画（参考微信/QQ的实现）
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      // 🎨 主动画曲线：使用fastOutSlowIn（Material推荐）+ 轻微弹性效果
      final primaryCurve = CurvedAnimation(
        parent: animation,
        curve: const Cubic(0.4, 0, 0.2, 1), // Material Design 3的emphasized曲线
        reverseCurve: const Cubic(0, 0, 0.2, 1), // 返回时稍快
      );

      // 🎯 新页面滑入动画（从右向左）
      // 参数说明：0.25 = 屏幕宽度的25%，微信标准
      final newPageSlide = Tween<Offset>(
        begin: Offset(begin?.dx ?? 0.25, 0), // 大厂标准：初始偏移25%
        end: Offset.zero,
      ).animate(primaryCurve);

      // 🎨 新页面淡入效果（分阶段）
      // 前70%时间完成淡入，给用户更清晰的反馈
      final newPageFade = Tween<double>(
        begin: 0,
        end: 1,
      ).animate(
        CurvedAnimation(
          parent: animation,
          curve: const Interval(0, 0.7, curve: Curves.easeOut),
        ),
      );

      // 🎯 旧页面视差效果（向左移动）
      // 参数说明：-0.12 = 屏幕宽度的12%，视差比例约50%（微信/支付宝标准）
      final oldPageSlide = Tween<Offset>(
        begin: Offset.zero,
        end: const Offset(-0.12, 0), // 大厂标准：旧页面移动距离是新页面的50%
      ).animate(
        CurvedAnimation(
          parent: secondaryAnimation,
          curve: const Cubic(0.4, 0, 0.6, 1), // 稍微缓和的曲线
        ),
      );

      // 🎨 旧页面淡出效果（轻微）
      // 不要太暗，保持层次感但不失去可见性
      final oldPageFade = Tween<double>(
        begin: 1,
        end: 0.88, // 大厂标准：保持88%亮度（微信风格）
      ).animate(
        CurvedAnimation(
          parent: secondaryAnimation,
          curve: Curves.easeOut,
        ),
      );

      // 🌟 添加微妙的缩放效果（仅旧页面）
      // 参数说明：0.98 = 缩小到98%，几乎察觉不到但增强了纵深感
      final oldPageScale = Tween<double>(
        begin: 1,
        end: 0.98, // 微妙的缩放效果，增强纵深感（iOS风格）
      ).animate(
        CurvedAnimation(
          parent: secondaryAnimation,
          curve: Curves.easeOut,
        ),
      );

      // 同一页只挂载一个子树，叠加入场动画和被下一页覆盖时的视差动画。
      return SlideTransition(
        position: newPageSlide,
        child: FadeTransition(
          opacity: newPageFade,
          child: SlideTransition(
            position: oldPageSlide,
            child: FadeTransition(
              opacity: oldPageFade,
              child: ScaleTransition(
                scale: oldPageScale,
                child: child,
              ),
            ),
          ),
        ),
      );
    },
    // ⏱️ 大厂标准动画时长
    transitionDuration: const Duration(milliseconds: 350), // iOS/微信标准：350ms
  );
}

class AppRouter {
  AppRouter(this.appProvider) : _offerProgram = null;
  AppRouter._welcome(this.appProvider, this._offerProgram);

  // null 表示正常启动，false 表示只欢迎，不征求统计授权。
  final bool? _offerProgram;
  bool get startsWithWelcome => _offerProgram != null;

  /// 首帧前确定入口，避免首页、缺失字体弹窗与欢迎页争抢导航。
  static Future<AppRouter> forStartup(
    AppProvider provider, {
    AnalyticsCoordinator? coordinator,
    bool? firstLaunch,
  }) async {
    if (_screenshotMode || _resolvedInitialLocation() != '/') {
      return AppRouter(provider);
    }
    // 桌面端直接进入三栏桌面壳：欢迎/统计授权页属于移动端的统计体验计划，
    // 桌面版不弹出该流程，也不改写用户的授权状态。
    if (PlatformCapabilities.isDesktop) {
      return AppRouter(provider);
    }
    try {
      final gate = coordinator ?? AnalyticsCoordinator.instance;
      // 无论新老用户、也无论是否开放统计，每个人都只在该版本第一次启动时看一次欢迎页。
      if (gate.buildEnabled) {
        final consent = await gate.consentState();
        if (!consent.welcomeSeen) {
          return AppRouter._welcome(provider, true);
        }
      } else if (firstLaunch ?? await PreferencesService().isFirstLaunch()) {
        return AppRouter._welcome(provider, false);
      }
    } on Object {
      // 无法确认已有选择时不弹出邀请，也不改写授权。
    }
    return AppRouter(provider);
  }

  final AppProvider appProvider;

  static final _obsidianDatabase = DatabaseService();
  static final _obsidianRegistry =
      SqliteObsidianSourceRegistry(database: _obsidianDatabase);
  // 页面重建或重新打开时继续使用同一个实例及其提交队列。
  static final _obsidianImportService = LocalObsidianImportService(
    database: _obsidianDatabase,
    registry: _obsidianRegistry,
    parseMarkdown: const ObsidianMarkdownParserImpl().parse,
  );

  late final GoRouter router = GoRouter(
    initialLocation:
        startsWithWelcome ? '/welcome' : _resolvedInitialLocation(),
    routes: [
      // 🚀 大厂标准：移除自定义启动页，只使用系统Native Splash
      // GoRoute(
      //   path: '/splash',
      //   name: 'splash',
      //   pageBuilder: (context, state) => MaterialPage<void>(
      //     key: state.pageKey,
      //     child: const SplashScreen(),
      //   ),
      // ),

      GoRoute(
        path: '/onboarding',
        name: 'onboarding',
        redirect: (context, state) => state.uri.replace(path: '/').toString(),
      ),

      // 旧邀请链接不再单独展示授权页。
      GoRoute(
        path: '/experience-program',
        name: 'experienceProgram',
        redirect: (context, state) => '/',
      ),

      GoRoute(
        path: '/welcome',
        name: 'welcome',
        redirect: (context, state) => _offerProgram == null ? '/' : null,
        pageBuilder: (context, state) => NoTransitionPage<void>(
          key: state.pageKey,
          child: AnalyticsConsentScreen(offerProgram: _offerProgram ?? false),
        ),
      ),

      // 🎯 主功能页面 - 全部笔记（Tab式主页之一）
      GoRoute(
        path: '/',
        name: 'home',
        pageBuilder: (context, state) {
          // 🔥 接收分享的内容
          final extra = state.extra as Map<String, dynamic>?;
          final sharedContent = extra?['sharedContent'] as String?;
          final shouldOpenQuickNote =
              state.uri.queryParameters['quickNote'] == '1';
          final quickNoteTag = state.uri.queryParameters['tag'];
          final quickNoteActionToken =
              state.uri.queryParameters['quickNoteAction'];
          // 桌面组件「快速记录 · 语音」：进编辑态后直接开始录音
          final quickNoteVoice =
              state.uri.queryParameters['quickNoteVoice'] == '1';

          // 桌面平台（Windows / macOS / Linux）使用三栏桌面壳，移动端保持原首页。
          if (PlatformCapabilities.isDesktop) {
            return NoTransitionPage<void>(
              key: state.pageKey,
              child: DesktopShell(
                sharedContent: sharedContent,
                openQuickNote: shouldOpenQuickNote,
                quickNoteTag: quickNoteTag,
                quickNoteActionToken: quickNoteActionToken,
                quickNoteVoice: quickNoteVoice,
              ),
            );
          }

          // 桌面端使用NoTransitionPage，移动端使用动画
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: HomeScreen(
              sharedContent: sharedContent,
              openQuickNote: shouldOpenQuickNote,
              quickNoteTag: quickNoteTag,
              quickNoteActionToken: quickNoteActionToken,
              quickNoteVoice: quickNoteVoice,
            ),
          );
        },
        routes: [
          // 🔥 子功能页面（需要返回的）
          GoRoute(
            path: 'data-cleanup',
            name: 'dataCleanup',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const DataCleanupScreen(),
            ),
          ),

          GoRoute(
            path: 'draft-box',
            name: 'draftBox',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const DraftBoxScreen(),
            ),
          ),

          GoRoute(
            path: 'recently-deleted',
            name: 'recentlyDeleted',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const RecentlyDeletedScreen(),
            ),
          ),

          GoRoute(
            path: 'preferences',
            name: 'preferences',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const PreferencesScreen(),
            ),
            routes: [
              // 侧边栏自定义设置
              GoRoute(
                path: 'sidebar-customization',
                name: 'sidebarCustomization',
                pageBuilder: (context, state) => buildSlideTransition(
                  context: context,
                  state: state,
                  child: const SidebarCustomizationScreen(),
                ),
              ),
              // 首页标签屏蔽
              GoRoute(
                path: 'home-tag-filter',
                name: 'homeTagFilter',
                pageBuilder: (context, state) => buildSlideTransition(
                  context: context,
                  state: state,
                  child: const HomeTagFilterScreen(),
                ),
              ),
            ],
          ),

          GoRoute(
            path: 'ai-settings',
            name: 'aiSettings',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const AiSettingsScreen(),
            ),
          ),

          GoRoute(
            path: 'voice-model-settings',
            name: 'voiceModelSettings',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const VoiceModelSettingsScreen(),
            ),
          ),

          GoRoute(
            path: 'webdav-settings',
            name: 'webdavSettings',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const WebDavSettingsScreen(),
            ),
          ),

          GoRoute(
            path: 'notifications',
            name: 'notifications',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const NotificationsScreen(),
            ),
          ),

          // 笔记详情页
          GoRoute(
            path: 'note/:id',
            name: 'noteDetail',
            pageBuilder: (context, state) {
              final noteId = state.pathParameters['id']!;
              return buildSlideTransition(
                context: context,
                state: state,
                child: PlatformCapabilities.isDesktop
                    ? DesktopPushedRouteFrame(
                        title: '笔记详情',
                        child: NoteDetailScreen(noteId: noteId),
                      )
                    : NoteDetailScreen(noteId: noteId),
              );
            },
            routes: [
              // 🎯 笔记编辑页（实际上就是详情页，详情页内部会处理编辑）
              GoRoute(
                path: 'edit',
                name: 'noteEdit',
                pageBuilder: (context, state) {
                  final noteId = state.pathParameters['id']!;
                  return buildSlideTransition(
                    context: context,
                    state: state,
                    child: PlatformCapabilities.isDesktop
                        ? DesktopPushedRouteFrame(
                            title: '笔记详情',
                            child: NoteDetailScreen(noteId: noteId),
                          )
                        : NoteDetailScreen(noteId: noteId),
                  );
                },
              ),
            ],
          ),
        ],
      ),

      // 🎯 主功能页面 - 随机回顾（Tab式主页之一）
      // 注意：提升为顶级路由，与home平级，使用侧边栏专用动画
      GoRoute(
        path: '/random-review',
        name: 'randomReview',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: const RandomReviewScreen(),
          );
        },
      ),

      GoRoute(
        path: '/random-walk',
        name: 'randomWalk',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(-0.15, 0),
          child: const RandomWalkScreen(),
        ),
      ),

      // 「拆成卡片」的源笔记选择页从实验室打开，
      // 确认后用 `context.pop<Note>(note)` 把选中的笔记交回调用方。
      GoRoute(
        path: '/note-card-split/source',
        name: 'noteCardSplitSource',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(0, 0.06),
          child: const NoteCardSplitSourceScreen(),
        ),
      ),

      GoRoute(
        path: '/note-card-split/preview',
        name: 'noteCardSplitPreview',
        redirect: (_, state) => state.extra is Note ? null : '/',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(0, 0.06),
          child: NoteCardSplitPreviewScreen(
            source: state.extra! as Note,
            generateDrafts: NoteCardSplitService().generate,
            saveService: NoteCardSaveService(
              databaseService: appProvider.databaseService,
            ),
          ),
        ),
      ),

      GoRoute(
        path: '/image-gallery',
        name: 'imageGallery',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: const ImageGalleryScreen(),
          );
        },
      ),

      // 🕘 笔记历史版本
      GoRoute(
        path: '/note-history/:noteId',
        name: 'noteHistory',
        pageBuilder: (context, state) {
          final noteId = state.pathParameters['noteId'] ?? '';
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(0, 0.06),
            child: PlatformCapabilities.isDesktop
                ? DesktopPushedRouteFrame(
                    title: '历史版本',
                    child: NoteEditHistoryScreen(noteId: noteId),
                  )
                : NoteEditHistoryScreen(noteId: noteId),
          );
        },
      ),

      // 💬 问笔记：以全库笔记为资料跟 AI 对话（支持 ?mode=annual_letter 进入 2026 年终来信）
      GoRoute(
        path: '/note-chat',
        name: 'noteChat',
        pageBuilder: (context, state) {
          final annualLetterMode =
              state.uri.queryParameters['mode'] == 'annual_letter';
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(0, 0.06),
            child: NoteChatScreen(annualLetterMode: annualLetterMode),
          );
        },
      ),

      // 🎯 主功能页面 - 回顾（周回顾 / 月回顾）
      // 与随机回顾同级，走侧边栏专用转场
      GoRoute(
        path: '/periodic-review',
        name: 'periodicReview',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: const PeriodicReviewScreen(),
          );
        },
      ),

      // 🎯 主功能页面 - AI 洞察（选一个视角，通读一批笔记做分析）
      GoRoute(
        path: '/ai-insight',
        name: 'aiInsight',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: const AiInsightScreen(),
          );
        },
      ),

      // 🎯 主功能页面 - 全部标签（Tab式主页之一）
      // 注意：提升为顶级路由，与home平级，使用侧边栏专用动画
      GoRoute(
        path: '/tags',
        name: 'tags',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            begin: const Offset(-0.15, 0),
            child: const TagsScreen(),
          );
        },
        routes: [
          // 标签详情页 - 显示某个标签下的所有笔记
          GoRoute(
            path: 'detail',
            name: 'tag-notes',
            pageBuilder: (context, state) {
              try {
                final tagName = normalizeIncomingTagPath(
                      state.uri.queryParameters['tag'] ?? '',
                    ) ??
                    '';

                // 🛡️ 防御性检查
                if (tagName.isEmpty || tagName.trim().isEmpty) {
                  return MaterialPage(
                    key: state.pageKey,
                    child: Scaffold(
                      appBar: AppBar(
                        title: Text(
                          AppLocalizationsSimple.of(context)?.routeErrorTitle ??
                              '错误',
                        ),
                      ),
                      body: Center(
                        child: Text(
                          AppLocalizationsSimple.of(context)?.invalidTagName ??
                              '标签名称无效',
                        ),
                      ),
                    ),
                  );
                }

                // 🎯 Android使用自定义滑动动画
                return CustomTransitionPage(
                  key: state.pageKey,
                  child: TagNotesScreen(tagName: tagName),
                  transitionsBuilder:
                      (context, animation, secondaryAnimation, child) =>
                          SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(1, 0),
                      end: Offset.zero,
                    ).animate(
                      CurvedAnimation(
                        parent: animation,
                        curve: Curves.easeOutCubic,
                      ),
                    ),
                    child: child,
                  ),
                );
              } on Object catch (e) {
                return MaterialPage(
                  key: state.pageKey,
                  child: Scaffold(
                    appBar: AppBar(
                      title: Text(
                        AppLocalizationsSimple.of(context)?.routeErrorTitle ??
                            '错误',
                      ),
                    ),
                    body: Center(
                      child: Text(
                        '${AppLocalizationsSimple.of(context)?.pageLoadFailed ?? '页面加载失败'}: $e',
                      ),
                    ),
                  ),
                );
              }
            },
          ),
        ],
      ),

      // 🔥 辅助功能页面 - 帮助中心（可返回）
      GoRoute(
        path: '/help',
        name: 'help',
        pageBuilder: (context, state) {
          return buildSlideTransition(
            context: context,
            state: state,
            child: const HelpScreen(),
          );
        },
      ),

      // 添加设置路由
      GoRoute(
        path: '/settings',
        name: 'settings',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(1, 0),
          child: const SettingsScreen(),
        ),
        routes: [
          GoRoute(
            path: 'help',
            name: 'settingsHelp',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(0.8, 0),
              child: const HelpScreen(showBackButton: true),
            ),
          ),
          GoRoute(
            path: 'about',
            name: 'settingsAbout',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(1, 0),
              child: const AboutScreen(),
            ),
          ),
          GoRoute(
            path: 'donate',
            name: 'settingsDonate',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(0.25, 0),
              child: const DonationScreen(),
            ),
          ),

          // 启动锁：开关、解锁方式、指纹都在这一页。
          GoRoute(
            path: 'security',
            name: 'settingsSecurity',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(1, 0),
              child: const SecuritySettingsScreen(),
            ),
          ),

          GoRoute(
            path: 'privacy',
            name: 'settingsPrivacy',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(1, 0),
              child: const PrivacyPolicyScreen(),
            ),
          ),

          // 首次启动同意页的《用户协议》链接到这里。
          GoRoute(
            path: 'agreement',
            name: 'settingsAgreement',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              begin: const Offset(1, 0),
              child: const UserAgreementScreen(),
            ),
          ),

          // 旧的独立「用户体验计划」页已并入隐私政策页顶部的开关。
          // 保留路由重定向，避免旧链接 404。
          GoRoute(
            path: 'experience-program',
            name: 'settingsExperienceProgram',
            redirect: (context, state) => '/settings/privacy',
          ),

          // 导入导出主页面
          GoRoute(
            path: 'import-export',
            name: 'importExport',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const ImportExportMainScreen(),
            ),
          ),

          // 本地备份/恢复页面
          GoRoute(
            path: 'local-backup-restore',
            name: 'localBackupRestore',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const LocalBackupRestoreScreen(),
            ),
          ),

          // Flomo 导入页面
          GoRoute(
            path: 'flomo-import',
            name: 'flomoImport',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const FlomoImportScreen(),
            ),
          ),

          // 从 Memos 导入页面
          GoRoute(
            path: 'memos-import',
            name: 'memosImport',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const MemosImportScreen(),
            ),
          ),

          // 从 Obsidian 导入页面
          GoRoute(
            path: 'obsidian-import',
            name: 'obsidianImport',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: ObsidianImportScreen(
                importService: _obsidianImportService,
                sourceRegistry: _obsidianRegistry,
              ),
            ),
          ),

          // Notion 同步设置页面
          GoRoute(
            path: 'notion-settings',
            name: 'notionSettings',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const NotionSettingsScreen(),
            ),
          ),

          // 微信读书笔记同步（实验室）
          GoRoute(
            path: 'weread-sync',
            name: 'wereadSync',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const WeReadSyncScreen(),
            ),
          ),

          // MCP 本地服务设置（实验室）
          GoRoute(
            path: 'mcp',
            name: 'mcpSettings',
            pageBuilder: (context, state) => buildSlideTransition(
              context: context,
              state: state,
              child: const McpSettingsScreen(),
            ),
          ),
        ],
      ),

      // 意见反馈（Phase 3B）：POST 到 CloudBase /api/feedback。
      // 设置 → 产品体验、关于页、隐私政策页的「意见反馈」都指向这里。
      GoRoute(
        path: '/feedback',
        name: 'feedback',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(1, 0),
          child: const FeedbackScreen(),
        ),
      ),

      // 添加实验室路由
      GoRoute(
        path: '/laboratory',
        name: 'laboratory',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(1, 0),
          child: const LaboratoryScreen(),
        ),
      ),

      GoRoute(
        path: '/cognitive-map',
        name: 'cognitiveMap',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(1, 0),
          child: const CognitiveMapView(),
        ),
      ),

      // 🚀 大厂标准：性能监控看板路由
      GoRoute(
        path: '/performance-dashboard',
        name: 'performanceDashboard',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          begin: const Offset(1, 0),
          child: const PerformanceDashboardScreen(),
        ),
      ),

      // 添加通知路由为顶级路由
      GoRoute(
        path: '/notifications',
        name: 'notificationsPage',
        pageBuilder: (context, state) => buildSlideTransition(
          context: context,
          state: state,
          child: const NotificationsScreen(),
        ),
      ),
    ],
    redirect: (context, state) {
      if (_screenshotMode) {
        return null;
      }

      // 兼容旧路由
      if (state.matchedLocation == '/daily-review') {
        return '/random-review';
      }

      return null;
    },
    errorBuilder: (context, state) {
      if (kDebugMode) {
        debugPrint('GoRouter 404: uri=${state.uri}, error=${state.error}');
      }
      final l10n = AppLocalizationsSimple.of(context);

      return MaterialApp(
        home: Scaffold(
          appBar: AppBar(
            title: Text(l10n?.pageNotFound ?? '页面未找到'),
          ),
          body: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(l10n?.pageLost ?? '哎呀，页面走丢了!'),
                const SizedBox(height: 16),
                Text(
                  l10n?.requestPath(state.uri.toString()) ??
                      '请求路径: ${state.uri}',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
