package com.didichou.inkpaper

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * 「起一个 headless 引擎跑一次，等 Dart 回报结果」的可测试协作层。
 *
 * `CoroutineWorker.doWork()` 默认在线程池的后台线程执行，而 Flutter 嵌入层要求在
 * **主线程**上做引擎初始化、通道收发、启动入口和销毁（见 `FlutterJNI` 的
 * `ensureRunningOnMainThread()`、`FlutterLoader` 的 main-thread 校验）。这里把生命周期
 * 操作统一 dispatch 到 [mainDispatcher]，而等待 Dart 结果改成挂起完成：既不锁死 Worker
 * 的后台线程，也不阻塞主 Looper。
 *
 * 真正的平台操作由 [HeadlessAnalyticsEngine] 提供，便于用假实现做纯 JVM 回归。
 */
internal interface HeadlessAnalyticsEngine {
    /**
     * 在主线程上初始化引擎、注册结果通道并启动 Dart 入口。
     *
     * [onResult] 收到 Dart 回包时被调用一次，参数是 Dart 侧发出的字符串（约定 "ok"/"retry"）。
     */
    fun start(entrypoint: String, onResult: (String) -> Unit)

    /** 在主线程上摘除通道并销毁引擎；即便 [start] 只走到一半也可安全调用。 */
    fun close()
}

internal class AnalyticsWorkerRunner(
    private val mainDispatcher: CoroutineDispatcher,
    private val resultTimeoutMillis: Long,
    private val engine: HeadlessAnalyticsEngine,
) {

    /**
     * 返回 true 表示这一轮无需重试（Dart 回了 "ok"）；false 表示应重试（回了 "retry"、
     * 等结果超时，或引擎在启动阶段抛错）。
     *
     * 取消（[kotlinx.coroutines.CancellationException]）不会被吞掉：它照常向外抛，
     * 同时 `finally` 用 [NonCancellable] 先回到主线程把通道和引擎释放掉。
     */
    suspend fun run(entrypoint: String): Boolean {
        val result = CompletableDeferred<Boolean>()
        try {
            withContext(mainDispatcher) {
                engine.start(entrypoint) { message ->
                    result.complete(message == "ok")
                }
            }
            return withTimeoutOrNull(resultTimeoutMillis) { result.await() } ?: false
        } finally {
            withContext(NonCancellable + mainDispatcher) {
                engine.close()
            }
        }
    }
}
