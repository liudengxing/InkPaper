import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/utils/logger.dart';

/// 后台补报的 Dart 入口。
///
/// 由 Android 的 `AnalyticsUploadWorker`（WorkManager）在一个**独立 headless
/// FlutterEngine** 里调用：`DartExecutor` 以本函数为入口，跑完一次上传循环后
/// 再 `dispose` 引擎。它不装配 UI，也不读 `main()` 里的任何东西，所以可以在
/// 主进程已死、只有 WorkManager 被唤醒的情况下单独跑起来。
///
/// **授权检查在这里是第二道防线**（任务书 V1.1 §5）：用户退出计划时协调器会
/// 取消任务，但 WorkManager 可能已经在取消前把 Worker 拉起来了。因此
/// [AnalyticsCoordinator.runBackgroundUpload] 会重新读一次授权状态，未授权时
/// 直接返回空报告——不建身份、不建库、不发请求。
///
/// `@pragma('vm:entry-point')` 是必需的：release 构建下 AOT 会把没有被引用的
/// 顶层函数裁掉，而这里的「引用」只存在于原生字符串里。`main.dart` 里的
/// `unawaited(inkpaperAnalyticsUpload())` 只是让编译器看到真实引用。
@pragma('vm:entry-point')
Future<void> inkpaperAnalyticsUpload() async {
  WidgetsFlutterBinding.ensureInitialized();
  const log = Log.analytics;

  // 与原生 `AnalyticsUploadWorker.RESULT_CHANNEL` 一致。headless 引擎里这个通道
  // 由 Kotlin 侧建立，收到 "ok" 记为 success，收到 "retry" 记为 retry。
  const resultChannel = BasicMessageChannel<String>(
    'com.didichou.inkpaper/analytics_result',
    StringCodec(),
  );

  var ok = false;
  try {
    // 不调用 `runApp`：headless 引擎没有 UI 需求，避免创建无意义的视图树。
    final report = await AnalyticsCoordinator.instance.runBackgroundUpload();
    // 只有「没有任何事件需要重试」才算这一轮成功；被限流而停下的事件留在队列里，
    // 交给下一次唤醒（WorkManager 的退避 + 前台补报）。
    ok = report.retried == 0 && report.lastError == null;
    log.info(
      'Background analytics upload finished',
      data: {'report': '$report'},
    );
  } on Object catch (error) {
    // Worker 侧不需要知道失败细节：队列里的数据仍在，下次会再试。
    log.warning(
      'Background analytics upload failed',
      data: {'error': '$error'},
    );
  }

  try {
    await resultChannel.send(ok ? 'ok' : 'retry');
  } on Object catch (error) {
    // 通道不存在（前台正常启动路径也会调用本函数）：忽略即可。
    log.debug(
      'Analytics result channel unavailable',
      data: {'error': '$error'},
    );
  }
}
