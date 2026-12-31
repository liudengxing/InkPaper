import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'package:inkpaper/config/app_config.dart' as Config;
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/database_platform.dart';
import 'package:inkpaper/platform/desktop_autostart_service.dart';
import 'package:inkpaper/platform/desktop_backdrop_service.dart';
import 'package:inkpaper/platform/desktop_hotkey_service.dart';
import 'package:inkpaper/platform/desktop_notification_service.dart';
import 'package:inkpaper/platform/desktop_tray_service.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/routes/app_router.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_worker_entry.dart';
import 'package:inkpaper/services/app_info_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/cold_start_probes.dart';
import 'package:inkpaper/services/deep_link_entrypoints.dart';
import 'package:inkpaper/services/feature_flag_service.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/mcp/mcp_controller.dart';
import 'package:inkpaper/services/notification_service.dart';
import 'package:inkpaper/services/observability_service.dart';
import 'package:inkpaper/services/performance_monitor_service.dart';
import 'package:inkpaper/services/reminder_save_entrypoints.dart';
import 'package:inkpaper/services/reminder_tap_entrypoints.dart';
import 'package:inkpaper/services/reminder_tap_payload.dart';
import 'package:inkpaper/services/startup_update_service.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/weread_sync_service.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/themes/app_theme.dart';
// 🚀 大厂标准：新增工具
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/error_handler.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:inkpaper/utils/note_preview_builder.dart';
import 'package:inkpaper/utils/responsive_utils.dart';
import 'package:inkpaper/utils/share_utils.dart';
import 'package:inkpaper/utils/shared_payload_utils.dart';
import 'package:inkpaper/utils/startup_essentials.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:inkpaper/widgets/app_lock_gate.dart';
import 'package:provider/provider.dart';
import 'package:timeago/timeago.dart' as timeago;

// 🔥 全局NavigatorKey，用于通知点击跳转
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// 首屏缩略图提前解码。
///
/// 只预热命中持久化缩略图的图：未命中的要读 12MP 原图，提前触发只会把内存
/// 和 CPU 抢在启动最忙的时候。整体 fire-and-forget，不拖启动时间。
void _prewarmFeedThumbnails(List<Note> notes) {
  if (notes.isEmpty) {
    return;
  }
  var budget = 12;
  for (final note in notes.take(3)) {
    for (final path in MemosContentHelper.extractNoteImagePaths(note)) {
      if (budget <= 0) {
        return;
      }
      final thumb = _thumbnailFileFor(path);
      if (thumb == null) {
        continue;
      }
      budget--;
      unawaited(_resolveImageOnce(FileImage(thumb)));
    }
  }
}

/// 与 NoteCard 里一致的缩略图查找口径（服务端附件先映射到本地副本）。
File? _thumbnailFileFor(String imagePath) {
  final cachedAttachment = AttachmentCache.instance.fileFor(imagePath);
  if (cachedAttachment != null) {
    return ThumbCache.instance.lookup(
      cachedAttachment.path,
      generateOnMiss: false,
    );
  }
  if (imagePath.startsWith('file://')) {
    return ThumbCache.instance.lookup(
      localPathFromFileUri(imagePath),
      generateOnMiss: false,
    );
  }
  return null;
}

/// 触发一次解码，结果留在 ImageCache 里供卡片复用。
Future<void> _resolveImageOnce(ImageProvider provider) {
  final completer = Completer<void>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool synchronousCall) {
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete();
      }
    },
    onError: (Object error, StackTrace? stackTrace) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete();
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

void main(List<String> args) async {
  // 需要在任何平台通道调用前初始化（package_info_plus 等）
  final widgetsBinding = WidgetsFlutterBinding.ensureInitialized();
  // flutter_native_splash 只有移动端有原生实现，尽早 preserve 避免白屏闪烁。
  final isDesktopHost =
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;
  if (!isDesktopHost) {
    FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);
  }
  final startMinimized = args.contains('--minimized');
  // 桌面端把 SQLite 切到 FFI 实现；Android/iOS 保持原生 sqflite 插件，空操作。
  await initializePlatformDatabase();
  if (Config.AppConfig.isReleaseBuild) {
    debugPrint = (String? message, {int? wrapWidth}) {};
  }

  // 🚀 大厂标准：初始化错误监控
  GlobalErrorCatcher.initialize();

  // 版本信息与桌面窗口服务并行初始化（非 Windows 窗口服务自动短路）。
  // 托盘 / 全局热键 / 系统通知 / 开机自启均在首帧后异步初始化，不阻塞窗口首帧。
  await Future.wait<void>(<Future<void>>[
    AppInfoService.init(),
    () async {
      try {
        await DesktopWindowService.instance.ensureInitialized();
      } on Object catch (error) {
        Log.custom('DesktopWindow').warning('窗口服务初始化失败: $error');
      }
    }(),
  ]);
  LicenseRegistry.addLicense(() async* {
    const bodyFontLicenses = {
      'Source Han Serif': 'SourceHanSerif-OFL.txt',
      'Source Han Sans': 'SourceHanSans-OFL.txt',
      'LXGW WenKai Lite': 'LXGWWenKaiLite-OFL.txt',
    };
    for (final entry in bodyFontLicenses.entries) {
      yield LicenseEntryWithLineBreaks(
        [entry.key],
        await rootBundle.loadString('assets/fonts/${entry.value}'),
      );
    }
  });

  // 2026-12 起不再初始化 Sentry：正式包从来没注入过 SENTRY_DSN，等于一直是关的；
  // 错误走 GlobalErrorCatcher → ErrorHandler 的本地日志。
  await _runApp(startMinimized: startMinimized);
}

/// 桌面外围系统集成服务（托盘 / 全局热键 / 系统通知 / 开机自启）首帧后异步初始化。
Future<void> _initDesktopBackgroundServices() async {
  await Future.wait<void>(<Future<void>>[
    () async {
      try {
        await DesktopTrayService.instance.ensureInitialized();
      } on Object catch (error) {
        Log.custom('DesktopTray').warning('托盘服务初始化失败: $error');
      }
    }(),
    () async {
      try {
        await DesktopHotkeyService.instance.ensureInitialized();
      } on Object catch (error) {
        Log.custom('DesktopHotkey').warning('热键服务初始化失败: $error');
      }
    }(),
    () async {
      try {
        await DesktopNotificationService.instance.ensureInitialized();
      } on Object catch (error) {
        Log.custom('DesktopNotification').warning('系统通知初始化失败: $error');
      }
    }(),
    () async {
      try {
        await DesktopAutostartService.instance.ensureInitialized();
      } on Object catch (error) {
        Log.custom('DesktopAutostart').warning('开机自启初始化失败: $error');
      }
    }(),
  ]);
}

// 提取应用初始化逻辑到独立函数
Future<void> _runApp({bool startMinimized = false}) async {
  // 🚀 大厂标准：初始化日志系统
  Log.database.info('App starting...');
  Log.performance.debug('Flutter binding initialized');

  // 🚀 大厂标准：性能监控服务（默认关闭，避免日志刷屏影响用户体验）
  // 如需启用性能监控，请在 AppConfig 中设置 enablePerformanceLogging = true
  if (Config.AppConfig.enablePerformanceLogging) {
    PerformanceMonitorService().init();
    Log.performance.info('Performance monitor started');
  }

  // 设置全局 Flutter 错误处理
  //
  // 这里覆盖的是 `GlobalErrorCatcher.initialize()` 装好的回调：那个版本走
  // ErrorHandler 写本地日志，这个版本额外补一条 Log.custom。两边都不联网。
  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    Log.custom('FlutterError').error(
      'Unhandled Flutter error',
      error: details.exception,
      stackTrace: details.stack,
    );

    StructuredLogger().error(
      'Flutter Error',
      category: 'system',
      error: details.exception,
      stackTrace: details.stack,
      context: {
        'library': details.library,
        'context': details.context?.toString(),
      },
    );
  };

  if (Platform.isAndroid) {
    runApp(const _StartupCover());
  }
  await _initializeApp(startMinimized: startMinimized);
}

class _StartupCover extends StatelessWidget {
  const _StartupCover();

  static const _background = Color(0xFF0E362B);

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: _background,
        ),
        child: ColoredBox(
          color: _background,
          child: Image.asset(
            'assets/images/splash_inkpaper.webp',
            fit: BoxFit.contain,
            semanticLabel: '记录是为了成为更好的自己',
            frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
              if (frame != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  FlutterNativeSplash.remove();
                });
              }
              return child;
            },
          ),
        ),
      );
}

/// 初始化应用
Future<void> _initializeApp({bool startMinimized = false}) async {
  // 🚀 大厂标准：记录应用启动开始
  PerformanceMonitorService().trackAppLaunch('init_start');

  // 🚀 大厂标准：启用功能开关 + 首帧必需准备 + 启动锁全部并行发起，总耗时等于最慢的一项。
  final featureFlagsReady = FeatureFlagService().loadLocal();
  final essentialsFuture = loadStartupEssentials();
  final appLockController = AppLockController(service: AppLockService());
  final appLockReady = appLockController.initialize();

  // 🚀 大厂标准：设置结构化日志上下文
  StructuredLogger().setContext(
    extras: {
      'app_version': Config.AppConfig.appVersion,
      'platform': Platform.operatingSystem,
      'platform_version': Platform.version,
    },
  );
  Log.service.info('Observability service initialized');

  // 记录应用启动日志
  StructuredLogger().info(
    'InkPaper application starting',
    category: 'startup',
    context: {
      'version': Config.AppConfig.appVersion,
      'platform': Platform.operatingSystem,
    },
  );

  // 初始化timeago库，添加中文支持
  timeago.setLocaleMessages('zh', timeago.ZhCnMessages());
  timeago.setDefaultLocale('zh');

  // 图片纹理缓存上限：桌面端保留 300MB/300 张；移动端已有 480/1080 两档
  // ThumbCache，收敛到 128MB/200 张避免与语音模型叠加后被系统 LMK 强杀。
  PaintingBinding.instance.imageCache
    ..maximumSize = PlatformCapabilities.isMobile ? 200 : 300
    ..maximumSizeBytes = (PlatformCapabilities.isMobile ? 128 : 300) << 20;

  // 并行等待首帧所需的全部本地异步初始化。
  await featureFlagsReady;
  Log.service.info('Feature flag service initialized');
  final essentials = await essentialsFuture;
  final cachedFeed = essentials.feedSnapshot;
  final initialConfig = essentials.appConfig;
  await appLockReady;

  // Windows 外围集成（托盘 / 热键 / 通知 / 开机自启）后台并行就绪，不卡首帧。
  if (PlatformCapabilities.isDesktop) {
    unawaited(_initDesktopBackgroundServices());
  }

  // 🚀 大厂标准：记录初始化完成
  PerformanceMonitorService().trackAppLaunch('init_completed');

  // 🔥 权限按需请求策略（模仿微信/支付宝）
  // ✅ 麦克风权限：用户点击语音识别按钮时请求
  // ✅ 通知权限：用户设置提醒时请求
  // ✅ 相机权限：用户点击拍照按钮时请求
  // ✅ 相册权限：用户选择图片时请求
  // ❌ 不在启动时请求任何权限！

  // 设置全局的页面转换配置，使所有动画更平滑
  // 🔥 提前设置状态栏样式，避免启动时闪烁（仅移动端有状态栏）
  if (PlatformCapabilities.isMobile) {
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark, // 默认深色图标（浅色背景）
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
    );
  }

  // 首屏缩略图提前起解码（不 await）：卡片要到自己 build 时才发起请求，而
  // 「runApp → 首帧」之间这几百毫秒布局时间是白流的。提前 resolve 一次，
  // 解码与首帧并行，卡片随后请求同一个 provider（同一个 ImageCache key），
  // 首帧就能直接拿到位图，不再先白一块。
  _prewarmFeedThumbnails(cachedFeed);

  // 创建主应用提供器
  final appProvider = AppProvider(
    initialFeed: cachedFeed,
    initialConfig: initialConfig,
  );

  // 创建路由器（需要在通知服务和 MethodChannel 回调中使用）
  final appRouter = await AppRouter.forStartup(appProvider);

  // 🔥 关键：设置全局Router和AppProvider供NotificationService使用
  NotificationService.setGlobalRouter(appRouter.router);
  NotificationService.setGlobalAppProvider(appProvider);

  // 🚀 完全延迟初始化通知服务（只在用户设置提醒时才初始化）
  // 微信/支付宝的做法：按需请求权限，启动时不做任何权限相关操作
  // 通知服务将在用户第一次设置提醒时自动初始化

  // 🔥 监听来自原生的通知点击和分享事件
  const platform = MethodChannel(Config.AppConfig.channelNativeAlarm);

  // 深链的两个交付入口（热启动推送 / 冷启动待取）共用这一个落地回调。
  final deepLinks = DeepLinkEntrypoints(
    channel: platform,
    onDeepLink: (rawUrl) => _handleInkPaperDeepLink(appRouter, rawUrl),
  );

  // 通知点击的统一入口：冷启动缓存补投与热启动直推都走这里，
  // 靠点击令牌兜底去重，保证同一次点击只导航一次；等待时间由调用方按
  // 冷启动 / 热启动分别指定，导航与提醒清理都在 coordinator 里完成。
  final reminderTapCoordinator = ReminderTapCoordinator(
    navigate: (noteIdString) {
      appRouter.router.go('/note/$noteIdString');
    },
    onReminderConsumed: (noteIdString) async {
      // 点开的笔记可能不在首页分页窗口里，cancelNoteReminder 会回库按 ID 清理。
      await appProvider.cancelNoteReminder(noteIdString);
    },
    legacyNoteIdLookup: (noteId) => NotificationService.noteIdMapping[noteId],
  );

  // 两条原生通道（热启动 openNote / 冷启动 getInitialPayload）共用这一个入口。
  final reminderTapEntrypoints = ReminderTapEntrypoints(
    coordinator: reminderTapCoordinator,
    channel: platform,
  );

  // 提醒记录保存的两个入口：热启动直推与冷启动待取都收敛到这里，按触发令牌
  // 去重。返回 false 表示这条事件没能落库——可能是旧格式且内存映射已空，也可
  // 能是写库本身失败。两种情况都按「未交付」处理，令牌会释放以便重投。
  final reminderSaves = ReminderSaveEntrypoints(
    channel: platform,
    onSave: (save) async {
      final noteIdString =
          save.noteIdString ?? NotificationService.noteIdMapping[save.noteId];
      if (noteIdString == null) {
        Log.service.debug(
          'Reminder save dropped: note id unknown',
          data: {'noteId': save.noteId, 'saveToken': save.saveToken},
        );
        return false;
      }
      // 把真实写库结果交回去：写库失败时入口会释放令牌，同一次触发还能重投。
      return appProvider.saveReminderNotificationToDatabase(
        noteIdString: noteIdString,
        title: save.title,
        body: save.body,
        triggerTime: save.triggerTime,
        notificationId: save.saveToken,
      );
    },
  );

  platform.setMethodCallHandler((call) async {
    // 🔥🔥🔥 市场主流做法：通知触发时立即保存到数据库
    if (call.method == 'saveReminderNotification') {
      // 新格式自带字符串笔记 ID 与触发令牌，不再依赖重启后会清空的内存映射；
      // 老格式载荷仍靠映射兜底，映射也没有就安全结束。
      try {
        await reminderSaves.handlePushed(call.arguments);
      } on Object catch (_) {
        // Best-effort native callback handling; never break app startup.
      }
    }
    // 🔥 处理通知点击（用户查看通知）
    else if (call.method == 'openNote') {
      // 新格式带字符串 ID 与点击令牌；老格式是裸 int/String，靠内存映射兜底。
      // 解析不出来（老格式且映射已空）就安全回退，不导航到错误的笔记。
      // 等待、导航、提醒清理全部由 coordinator 统一处理，与冷启动入口同一条路径。
      try {
        await reminderTapEntrypoints.handleOpenNote(call.arguments);
      } on Object catch (_) {
        // Native notification routing is best-effort.
      }
    }
    // 🔥 处理分享的文本
    else if (call.method == 'onSharedText') {
      final sharedText = call.arguments as String;

      // 等待应用完全启动
      await Future.delayed(const Duration(milliseconds: 500));

      // 跳转到主页并打开笔记编辑器（内容预填充）
      appRouter.router.go('/', extra: {'sharedContent': sharedText});
    }
    // 🔥 统一处理Android分享载荷，覆盖冷启动/后台/选中文本菜单
    else if (call.method == 'onSharedPayload') {
      final content = sharedPayloadToContent(call.arguments);
      if (content == null || content.trim().isEmpty) {
        return;
      }

      await Future.delayed(const Duration(milliseconds: 500));
      appRouter.router.go('/', extra: {'sharedContent': content});
    }
    // 🔥 处理分享的单张图片
    else if (call.method == 'onSharedImage') {
      final imagePath = call.arguments as String;

      await Future.delayed(const Duration(milliseconds: 500));

      // 跳转到主页并打开编辑器
      final content = '来自分享的图片:\n\n![图片](file://$imagePath)';
      appRouter.router.go('/', extra: {'sharedContent': content});
    }
    // 🔥 处理分享的多张图片
    else if (call.method == 'onSharedImages') {
      final imagePaths = (call.arguments as List).cast<String>();

      await Future.delayed(const Duration(milliseconds: 500));

      // 跳转到主页并打开编辑器
      // 图片之间空一行，末尾不留换行 —— 原来每张图后面写两个换行，
      // 建出来的笔记尾部就会挂着一串空行。
      final images =
          imagePaths.map<String>((path) => '![图片](file://$path)').join('\n\n');
      final content = '来自分享的图片 (${imagePaths.length}张):\n\n$images';
      appRouter.router.go('/', extra: {'sharedContent': content});
    }
    // 🔥 处理分享的文件
    else if (call.method == 'onSharedFile') {
      final filePath = call.arguments as String;

      await Future.delayed(const Duration(milliseconds: 500));

      // 跳转到主页并打开编辑器
      final fileName = filePath.split('/').last;
      final content = '分享的文件:\n\n📎 $fileName\n\n路径: $filePath';
      appRouter.router.go('/', extra: {'sharedContent': content});
    } else if (call.method == 'openDeepLink') {
      await deepLinks.handlePushed(call.arguments);
    }
  });

  // 🔥 关键：检查应用是否从通知点击冷启动（模仿Android的getInitialNoteId）
  // ⚡ 三个冷启动载荷探测挪到首帧之后：它们只是延迟导航，晚几百毫秒
  // 完全无感，却能在首帧前省下三次 MethodChannel 往返。
  Future<void> checkColdStartPayloads() async {
    await ColdStartProbes(
      reminderTaps: reminderTapEntrypoints,
      reminderSaves: reminderSaves,
      channel: platform,
      onSharedContent: (content) {
        appRouter.router.go('/', extra: {'sharedContent': content});
      },
      // 深链的冷启动取用交给 DeepLinkEntrypoints：它还要处理缓存列表、
      // 取用窗口内推送进来的点击，以及单条失败隔离，这里不能替它取载荷。
      onColdStartDeepLink: deepLinks.handleColdStartPayload,
    ).run();
  }

  // 🚀 大厂标准：记录主应用创建
  PerformanceMonitorService().trackAppLaunch('app_created');

  // 运行应用
  runApp(
    MyApp(
      appProvider: appProvider,
      appRouter: appRouter,
      appLockController: appLockController,
    ),
  );

  // WP-03：首帧拉起后恢复上次窗口几何（越界自动居中 1360×860）并显示窗口。
  // 关闭防丢回调由 DesktopShell 挂载时注入；这里失败只记日志，不影响使用。
  unawaited(() async {
    try {
      await DesktopWindowService.instance
          .applyRestoredGeometry(showOnReady: !startMinimized);
      // setTitleBarStyle(hidden) 会重置 DWM 边距，这里立即补同步一次 Win11 透视底景。
      await DesktopBackdropService.instance.reapply();
    } on Object catch (error) {
      Log.custom('DesktopWindow').warning('恢复窗口几何失败: $error');
    }
  }());

  // 🚀 大厂标准：记录应用运行
  PerformanceMonitorService().trackAppLaunch('app_running');

  // ⚡ 首帧之后才探测冷启动载荷
  unawaited(checkColdStartPayloads());

  // 功能开关的远程刷新同样挪到首帧之后：本地缓存已经在 init 时读过，
  // 这里只是尽量升级到最新配置，失败静默。
  unawaited(FeatureFlagService().refreshRemote());

  // MCP 本地服务（仅在 Windows 桌面端且用户开启自动启动时拉起，不阻塞冷启动）。
  unawaited(
    McpController.instance.initialize(
      appProvider: appProvider,
      appLockController: appLockController,
      serverVersion: AppInfoService.version,
    ),
  );

  // 语音模型云端清单（catalog）：首帧后恢复本地缓存（有缓存秒开、没有则静默
  // 拉一次云端，超时/无网回退编译期兜底清单），让全应用都能拿到云端模型列表与参数。
  unawaited(() async {
    final catalog = VoiceModelCatalogService();
    try {
      await catalog.resolve(preferRemote: false);
    } on Object catch (_) {
      // 清单加载失败不阻塞任何功能：识别层会在真正用到时再兜底处理。
    } finally {
      catalog.dispose();
    }
  }());

  // 存量图片的缩略图后台补齐。延迟 3 秒再开跑：首屏这会儿正在解码图片，
  // 补缩略图不但帮不上忙，还会跟它抢 CPU 和内存带宽。
  //
  // 开跑后一直补到追平为止（旧实现只跑 8 秒，几百张老图要熬过很多次启动）。
  // 不打扰前台靠两点：低优先级编码槽（正在看的图会插到补齐前面）+ 张间
  // 让路；退到后台则暂停，避免锁屏后空耗电。
  Future<void>.delayed(
    const Duration(seconds: 3),
    () => unawaited(ThumbCache.instance.startBackfill()),
  );
  // 退到后台就暂停补齐，回前台接着补（避免锁屏后空耗电）。监听器构造时
  // 会把自己注册进 WidgetsBinding 的观察者列表，引擎那边持有引用，所以
  // 这里不需要再存变量。
  //
  // 匿名统计（安装量 / DAU）也挂在同一个监听器上：它不自己注册
  // WidgetsBindingObserver，避免出现两套前后台判定；统计故障全部在模块内部
  // 吞掉，不影响这里原有的缩略图补齐。
  AppLifecycleListener(
    onHide: PlatformCapabilities.isDesktop
        ? () {
            ThumbCache.instance.pauseBackfill();
            AnalyticsCoordinator.instance.onAppPaused();
            unawaited(appLockController.onAppPaused());
          }
        : null,
    onPause: () {
      ThumbCache.instance.pauseBackfill();
      AnalyticsCoordinator.instance.onAppPaused();
      unawaited(appLockController.onAppPaused());
      if (PlatformCapabilities.isMobile) {
        ShareUtils.clearImageCache();
        LocalVoiceInputService.releaseIdleShared();
        unawaited(appProvider.databaseService.shrinkMemory());
      }
    },
    onResume: () {
      ThumbCache.instance.resumeBackfill();
      AnalyticsCoordinator.instance.onAppResumed();
      unawaited(appLockController.onAppResumed());
    },
  );

  // 系统发出内存紧张信号（Android onTrimMemory / iOS memoryWarning）时主动释放
  // 图片纹理、分享图缓存、空闲语音引擎、Markdown 预览与派生索引，降低后台被杀率。
  WidgetsBinding.instance.addObserver(_MemoryPressureObserver(appProvider));

  // 匿名统计启动（V1.1：先看授权）。
  //
  // `start()` 内部第一件事是读授权状态：**用户没同意就什么都不做**——不建身份、
  // 不建库、不排后台任务、不发请求，直接返回。只有「构建开放统计 + 用户明确
  // 同意」两个条件同时满足，才会生成/读取安装标识、补 install 事件、开始前台
  // 10 秒计时、排期后台补报并尝试上报一次。
  //
  // 放在首帧之后且不 await —— 统计再慢也不能拖慢首屏，更不能影响离线使用。
  unawaited(AnalyticsCoordinator.instance.start());

  // 后台补报入口的引用（不执行上传）：WorkManager 会在独立 headless 引擎里按
  // 字符串调用它，编译器看不到那个调用方，这里显式引用一次，保证 release 的
  // AOT 不会把它裁掉。函数自身是幂等且轻量的，主进程调用会立刻因为「已由前台
  // 负责」或「未授权」而返回。
  unawaited(inkpaperAnalyticsUpload());

  // 微信读书笔记同步（实验室）。延迟 8 秒再跑：开屏这几秒正在读库、解码
  // 图片、拉更新，同步再压上来会让首屏明显变慢。6 小时节流与「没配 Key /
  // 开关关掉直接跳过」都在服务内部判断，失败一律静默。
  Future<void>.delayed(
    const Duration(seconds: 8),
    () => unawaited(() async {
      final service = WeReadSyncService();
      try {
        await service.autoSyncIfDue(
          persist: appProvider.createImportedNotes,
        );
      } finally {
        service.dispose();
      }
    }()),
  );

  // 开屏检查更新：首帧之后自动拉一次 Release，有新版本直接在弹窗里下载安装。
  // 内部自己做了 6 小时节流与「稍后再说」记忆，失败一律静默。
  // 老用户第一次看到体验计划邀请时，也避免更新弹窗覆盖欢迎页。
  if (!appRouter.startsWithWelcome) {
    unawaited(
      StartupUpdateService.checkOnLaunch(
        navigatorState: () =>
            appRouter.router.routerDelegate.navigatorKey.currentState,
      ),
    );
  }
}

class _MemoryPressureObserver with WidgetsBindingObserver {
  _MemoryPressureObserver(this._appProvider);

  final AppProvider _appProvider;

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache.clear();
    ShareUtils.clearImageCache();
    LocalVoiceInputService.releaseIdleShared();
    NotePreviewCache.clear();
    _appProvider.releaseMemoryCaches();
    unawaited(_appProvider.databaseService.shrinkMemory());
  }
}

void _handleInkPaperDeepLink(AppRouter appRouter, String rawUrl) {
  final uri = Uri.tryParse(rawUrl);
  if (uri == null) {
    return;
  }

  final action = uri.host.isNotEmpty
      ? uri.host
      : uri.pathSegments.isNotEmpty
          ? uri.pathSegments.first
          : '';

  switch (action) {
    case 'share':
      return;
    case 'quick-note':
      final quickNoteTag =
          normalizeIncomingTagPath(uri.queryParameters['tag'] ?? '');
      appRouter.router.go(
        Uri(
          path: '/',
          queryParameters: <String, String>{
            'quickNote': '1',
            'quickNoteAction': DateTime.now().millisecondsSinceEpoch.toString(),
            // 桌面组件「快速记录 · 语音」会带 voice=1，进编辑态直接开始录音
            if (uri.queryParameters['voice'] == '1') 'quickNoteVoice': '1',
            if (quickNoteTag != null) 'tag': quickNoteTag,
          },
        ).toString(),
      );
      return;
    case 'random-review':
      appRouter.router.go('/random-review');
      return;
    case 'note':
      final noteId = uri.pathSegments.isNotEmpty
          ? uri.pathSegments.last
          : uri.queryParameters['id'];
      if (noteId != null && noteId.trim().isNotEmpty) {
        appRouter.router.go('/note/${Uri.encodeComponent(noteId.trim())}');
      }
      return;
    case 'tag':
      final tag = uri.pathSegments.length > 1
          ? uri.pathSegments.last
          : uri.queryParameters['name'];
      final tagPath = tag == null ? null : normalizeIncomingTagPath(tag);
      if (tagPath != null) {
        appRouter.router.go(
          Uri(
            path: '/tags/detail',
            queryParameters: {'tag': tagPath},
          ).toString(),
        );
      }
      return;
  }
}

/// 只影响 `MaterialApp` 外壳的主题 / 语言配置。
///
/// 用值相等语义把 `AppProvider` 的变更面收窄：笔记增删、同步进度、登录
/// 状态变化都不再触发整个 `MaterialApp` 树重建。
class _AppChrome {
  const _AppChrome({
    required this.isDark,
    required this.themeSelection,
    required this.themeMode,
    required this.fontScale,
    required this.fontFamily,
    required this.locale,
  });

  final bool isDark;
  final String themeSelection;
  final String themeMode;
  final double fontScale;
  final String fontFamily;
  final String? locale;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _AppChrome &&
          other.isDark == isDark &&
          other.themeSelection == themeSelection &&
          other.themeMode == themeMode &&
          other.fontScale == fontScale &&
          other.fontFamily == fontFamily &&
          other.locale == locale;

  @override
  int get hashCode => Object.hash(
        isDark,
        themeSelection,
        themeMode,
        fontScale,
        fontFamily,
        locale,
      );
}

// 创建自定义页面切换动画
class FadeTransitionPageRoute<T> extends PageRouteBuilder<T> {
  FadeTransitionPageRoute({required this.page})
      : super(
          pageBuilder: (context, animation, secondaryAnimation) => page,
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            const begin = 0.0;
            const end = 1.0;
            final tween = Tween(begin: begin, end: end);
            final fadeAnimation = animation.drive(tween);

            return FadeTransition(
              opacity: fadeAnimation,
              child: child,
            );
          },
          transitionDuration: const Duration(milliseconds: 220),
          reverseTransitionDuration: const Duration(milliseconds: 200),
        );
  final Widget page;
}

class MyApp extends StatefulWidget {
  const MyApp({
    required this.appProvider,
    required this.appRouter,
    required this.appLockController,
    super.key,
  });
  final AppProvider appProvider;
  final AppRouter appRouter;
  final AppLockController appLockController;

  @override
  State<MyApp> createState() => _MyAppState();
}

/// 🚀 缓存主题对象，避免每次build都重新创建（大厂优化技巧）
class _ThemeCache {
  static final Map<String, ThemeData> _cache = {};

  static ThemeData getTheme(String mode, bool isDark, String fontFamily) {
    final desktop = PlatformCapabilities.isWindows;
    final key = '${mode}_${isDark}_${fontFamily}_desktop_$desktop';
    if (!_cache.containsKey(key)) {
      final base = AppTheme.getTheme(mode, isDark, fontFamily: fontFamily);
      // WP-14：Windows 桌面端应用 ClearType 中英混排回退栈 + 6px 细纸本滚动条；
      // 移动端 / 默认测试平台保持原主题零回归。
      if (desktop) {
        final resolvedFont = resolveDesktopFontConfig(fontFamily);
        _cache[key] = applyDesktopTypography(
          base,
          fontFamily: resolvedFont.fontFamily,
          fallback: resolvedFont.fallback,
        );
      } else {
        _cache[key] = base;
      }
    }
    return _cache[key]!;
  }
}

class _MyAppState extends State<MyApp> {
  /// WP-14：桌面端右下角纸本 Toast 控制器（仅 Windows 挂载）。
  final DesktopToastController _desktopToastController =
      DesktopToastController();

  @override
  void initState() {
    super.initState();
    // 首屏渲染完成后立即移除启动页，减少用户感知启动时间
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (PlatformCapabilities.isMobile) {
        FlutterNativeSplash.remove();
      }
    });
  }

  @override
  void dispose() {
    _desktopToastController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MultiProvider(
        providers: [
          ChangeNotifierProvider<AppProvider>.value(value: widget.appProvider),
          // 安全设置页要读启动锁状态，挂在 MaterialApp 外面一层即可。
          ChangeNotifierProvider<AppLockController>.value(
            value: widget.appLockController,
          ),
        ],
        child: Selector<AppProvider, _AppChrome>(
          selector: (_, provider) => _AppChrome(
            isDark: provider.isDarkMode,
            themeSelection: provider.themeSelection,
            themeMode: provider.themeMode,
            fontScale: provider.appConfig.fontScale,
            fontFamily: provider.appConfig.fontFamily,
            locale: provider.locale,
          ),
          builder: (context, chrome, child) {
            final isDarkMode = chrome.isDark;
            final themeSelection = chrome.themeSelection;
            final themeMode = chrome.themeMode;
            final fontScale = chrome.fontScale;
            final fontFamily = chrome.fontFamily;
            final locale = chrome.locale;

            // 🚀 优化：立即设置状态栏，避免延迟导致的闪烁
            final statusBarColor =
                isDarkMode ? AppTheme.darkSurfaceColor : Colors.white;

            if (PlatformCapabilities.isMobile) {
              SystemChrome.setSystemUIOverlayStyle(
                SystemUiOverlayStyle(
                  statusBarColor: Colors.transparent,
                  statusBarIconBrightness:
                      isDarkMode ? Brightness.light : Brightness.dark,
                  systemNavigationBarColor: statusBarColor,
                  systemNavigationBarIconBrightness:
                      isDarkMode ? Brightness.light : Brightness.dark,
                ),
              );
            }

            // 根据主题选择设置ThemeMode
            ThemeMode appThemeMode;
            if (themeSelection == AppConfig.THEME_SYSTEM) {
              appThemeMode = ThemeMode.system;
            } else if (themeSelection == AppConfig.THEME_LIGHT) {
              appThemeMode = ThemeMode.light;
            } else if (themeSelection == AppConfig.THEME_DARK) {
              appThemeMode = ThemeMode.dark;
            } else {
              appThemeMode = ThemeMode.system;
            }

            // 🚀 按需构建亮/暗 ThemeData，固定亮色或固定深色模式下首帧少建一整套 ThemeData
            final ThemeData theme;
            final ThemeData? darkTheme;
            if (appThemeMode == ThemeMode.light) {
              theme = _ThemeCache.getTheme(themeMode, false, fontFamily);
              darkTheme = null;
            } else if (appThemeMode == ThemeMode.dark) {
              final dark = _ThemeCache.getTheme(themeMode, true, fontFamily);
              theme = dark;
              darkTheme = dark;
            } else {
              theme = _ThemeCache.getTheme(themeMode, false, fontFamily);
              darkTheme = _ThemeCache.getTheme(themeMode, true, fontFamily);
            }

            // 解析locale字符串为Locale对象
            // 🌍 null表示跟随系统语言（大厂标准实现，支持23种语言）
            Locale? appLocale;
            if (locale == null || locale == 'system') {
              // 跟随系统：不设置locale，Flutter会自动使用系统语言
              appLocale = null;
            } else {
              // 解析语言代码 (格式: zh_CN, en_US, ja_JP等)
              final parts = locale.split('_');
              if (parts.length == 2) {
                appLocale = Locale(parts[0], parts[1]);
              } else if (parts.length == 1) {
                appLocale = Locale(parts[0]);
              } else {
                // 格式不正确，跟随系统
                appLocale = null;
              }
            }

            return MaterialApp.router(
              key: ValueKey(
                'app_$locale',
              ), // 仅语言变化需要重建；主题切换通过主题动画实时过渡，避免销毁桌面壳与编辑状态
              themeAnimationDuration: const Duration(milliseconds: 150),
              // 这个标题会成为 Android 最近任务（后台卡片）里显示的应用名，
              // 必须是纯品牌名，不要再拼任何中文别名后缀。
              title: Config.AppConfig.appName,
              themeMode: appThemeMode,
              theme: theme,
              darkTheme: darkTheme,
              debugShowCheckedModeBanner: false,
              // 配置本地化
              localizationsDelegates: const [
                AppLocalizationsSimple.delegate, // 应用自定义本地化
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: const [
                Locale('zh', 'CN'),
                Locale('en', 'US'),
              ],
              locale: appLocale, // 使用用户选择的语言
              // 🌍 添加locale解析回调，确保正确匹配系统语言
              localeResolutionCallback: (deviceLocale, supportedLocales) {
                // 如果用户明确设置了语言（locale不为null且不为'system'），使用用户设置
                if (locale != null && locale != 'system') {
                  // 用户明确选择了语言，返回用户选择的locale
                  return appLocale;
                }

                // 用户选择了"跟随系统"，根据设备语言匹配
                if (deviceLocale != null) {
                  // 优先完全匹配（语言+地区）
                  for (final supportedLocale in supportedLocales) {
                    if (supportedLocale.languageCode ==
                            deviceLocale.languageCode &&
                        supportedLocale.countryCode ==
                            deviceLocale.countryCode) {
                      return supportedLocale;
                    }
                  }

                  // 其次只匹配语言代码
                  for (final supportedLocale in supportedLocales) {
                    if (supportedLocale.languageCode ==
                        deviceLocale.languageCode) {
                      return supportedLocale;
                    }
                  }
                }

                // 如果没有匹配，使用简体中文作为默认（因为app主要面向中文用户）
                return const Locale('zh', 'CN');
              },
              routerConfig: widget.appRouter.router,
              // 添加全局页面切换配置
              builder: (context, child) {
                final clampedFontScale =
                    ResponsiveUtils.clampAppTextScale(fontScale);
                final routeChild = AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: child ?? const SizedBox.shrink(),
                );

                final lockGate = AppLockGate(
                  controller: widget.appLockController,
                  child: routeChild,
                );
                final content = MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(clampedFontScale),
                  ),
                  // 门禁放在 Navigator 之上：冷启动、深链、热启动回到前台都
                  // 先看到锁屏，下层路由的状态原样保留。
                  child: lockGate,
                );
                if (!PlatformCapabilities.isWindows) {
                  return content;
                }
                // WP-14 + 液态玻璃全局传递：桌面端在根层同步当前皮肤与 iOS 26 主题，
                // 让根 Navigator 弹窗、push 二级路由与右下角 Toast 统一呈现液态玻璃质感。
                return ValueListenableBuilder<DesktopPaperSkin>(
                  valueListenable: DesktopPaperSkinScope.activeSkin,
                  builder: (context, skin, _) {
                    final isGlass = skin == DesktopPaperSkin.liquidGlass;
                    final baseTheme = Theme.of(context);
                    final effectiveTheme = isGlass
                        ? DesktopLiquidGlassTheme.apply(baseTheme)
                        : baseTheme;
                    return DesktopPaperSkinScope(
                      skin: skin,
                      child: Theme(
                        data: effectiveTheme,
                        child: DesktopToastScope(
                          controller: _desktopToastController,
                          child: DesktopToastOverlay(
                            controller: _desktopToastController,
                            child: content,
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            );
          },
        ),
      );
}
