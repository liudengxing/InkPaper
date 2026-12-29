package com.didichou.inkpaper

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * 匿名统计的后台补报任务。
 *
 * 只负责「什么时候跑」和「跑完怎么汇报结果」，真正的上传逻辑全部在 Dart 侧的
 * `AnalyticsUploader` 里（协议、限流、部分成功只有一份实现）。执行方式是在一个
 * **独立的 headless FlutterEngine** 里调用 Dart 入口 `inkpaperAnalyticsUpload`，
 * 跑完立即释放引擎：
 * - 不启动 UI isolate，不影响前台；
 * - 主进程被杀后 WorkManager 仍能唤醒它（这正是「离线攒着、联网补报」需要的能力）。
 *
 * 失败策略：Dart 侧通过通道回报 `ok`，这里据此决定 `success()` 还是 `retry()`。
 * 队列数据始终留在 SQLite 里，重试不会丢事件。
 */
class AnalyticsUploadWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    companion object {
        private const val TAG = "AnalyticsWorker"

        /** 唯一任务名：重复登记用 KEEP 策略，不会堆任务。 */
        const val PERIODIC_WORK_NAME = "inkpaper_analytics_upload_periodic"
        const val ONE_SHOT_WORK_NAME = "inkpaper_analytics_upload_oneshot"

        /** 周期任务间隔（60 分钟，降低后台无谓唤醒频率）。 */
        private const val PERIODIC_MINUTES = 60L

        /** 进程级互斥锁：防止周期任务与一次性补报同时拉起两个 headless FlutterEngine。 */
        private val runMutex = Mutex()

        /** 等 Dart 回调的最长时间；超时按失败处理，下次再试。 */
        private const val RESULT_TIMEOUT_SECONDS = 90L

        /** 通道名，必须与 Dart 侧 `AnalyticsUploadWorker.channelName` 一致。 */
        const val RESULT_CHANNEL = "com.didichou.inkpaper/analytics_result"

        /** 网络就绪才跑：离线时让系统等，而不是白白消耗一次唤醒。 */
        private fun constraints(): Constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

        /**
         * 把 Dart 入口名写进任务的 inputData。
         *
         * Dart 侧 `invokeMethod` 时会带上 `entrypoint`，原生侧必须原样转交：否则入口名
         * 一旦改动，Worker 仍用旧的默认值去起 headless 引擎，结果是一个静默的
         * `NoSuchMethodError`——统计彻底不动，而任何编译期检查都发现不了。
         */
        private fun dataBuilder(entrypoint: String?): Data =
            Data.Builder()
                .putString("entrypoint", entrypoint ?: DEFAULT_ENTRYPOINT)
                .build()

        /** 登记周期任务（幂等）。 */
        fun schedulePeriodic(context: Context, entrypoint: String? = null) {
            val request = PeriodicWorkRequestBuilder<AnalyticsUploadWorker>(
                PERIODIC_MINUTES,
                TimeUnit.MINUTES,
            )
                .setConstraints(constraints())
                .setInputData(dataBuilder(entrypoint))
                .build()
            WorkManager.getInstance(context).enqueueUniquePeriodicWork(
                PERIODIC_WORK_NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request,
            )
        }

        /** 立即跑一次（网络恢复 / 退到后台时调用）。 */
        fun enqueueNow(context: Context, entrypoint: String? = null) {
            val request = OneTimeWorkRequestBuilder<AnalyticsUploadWorker>()
                .setConstraints(constraints())
                .setInputData(dataBuilder(entrypoint))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                ONE_SHOT_WORK_NAME,
                ExistingWorkPolicy.KEEP,
                request,
            )
        }

        fun cancelAll(context: Context) {
            val wm = WorkManager.getInstance(context)
            wm.cancelUniqueWork(PERIODIC_WORK_NAME)
            wm.cancelUniqueWork(ONE_SHOT_WORK_NAME)
        }

        /** 默认 Dart 入口名，与 `analytics_worker_entry.dart` 里的函数名一致。 */
        const val DEFAULT_ENTRYPOINT = "inkpaperAnalyticsUpload"

        /**
         * Dart 入口所在的库 URI。
         *
         * headless 引擎用 `runBundleAndSnapshotFromLibrary` 按「库 + 函数名」定位入口：
         * 库为空时会退回 root library（main.dart），而 `inkpaperAnalyticsUpload` 定义在
         * 单独的库里、不在 main 命名空间，因此必须显式给出 package URI，否则运行期会在
         * root library 里 `Dart_GetField` 失败、报找不到入口。
         * 必须与 `lib/services/analytics/analytics_worker_entry.dart` 的实际路径一致。
         */
        const val ENTRYPOINT_LIBRARY = "package:inkpaper/services/analytics/analytics_worker_entry.dart"
    }

    /** 主线程 Handler，用于把 Flutter 生命周期操作派发回主 Looper。 */
    private val mainHandler = Handler(Looper.getMainLooper())

    /** 由主 Looper 支撑的协程调度器，只用来执行必须在主线程完成的 Flutter 调用。 */
    private val mainDispatcher: CoroutineDispatcher =
        Executor { command -> mainHandler.post(command) }.asCoroutineDispatcher()

    override suspend fun doWork(): Result = runMutex.withLock {
        // Dart 入口名由 Dart 侧通过 inputData 传入，方便以后改名而不必重发 APK。
        val entrypoint = inputData.getString("entrypoint") ?: DEFAULT_ENTRYPOINT
        val engine =
            AndroidHeadlessAnalyticsEngine(applicationContext, RESULT_CHANNEL, ENTRYPOINT_LIBRARY)
        val runner = AnalyticsWorkerRunner(
            mainDispatcher = mainDispatcher,
            resultTimeoutMillis = TimeUnit.SECONDS.toMillis(RESULT_TIMEOUT_SECONDS),
            engine = engine,
        )
        return@withLock try {
            if (runner.run(entrypoint)) Result.success() else Result.retry()
        } catch (e: CancellationException) {
            // WorkManager 主动取消时不要把 CancellationException 当成失败去 retry。
            throw e
        } catch (t: Throwable) {
            Log.w(TAG, "analytics upload worker failed: ${t.javaClass.simpleName}")
            // 统计失败绝不能连累主流程；重试交给 WorkManager 的退避。
            Result.retry()
        }
    }
}
