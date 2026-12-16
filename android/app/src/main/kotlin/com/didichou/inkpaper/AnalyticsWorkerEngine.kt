package com.didichou.inkpaper

import android.content.Context
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.StringCodec

/**
 * [HeadlessAnalyticsEngine] 的真实实现：真正去碰 FlutterLoader / FlutterEngine / 通道。
 *
 * 这里所有方法都由 [AnalyticsWorkerRunner] 在主线程上调用，所以内部直接调用嵌入层即可，
 * 不再自行切换线程。初始化顺序与 Flutter 官方的 `FlutterEngineGroup` 一致：
 * `startInitialization` -> `ensureInitializationComplete` -> `new FlutterEngine` ->
 * `executeDartEntrypoint`，这几步都要求主线程。
 *
 * 入口用三参数 `DartEntrypoint(path, libraryUri, name)`：Dart 入口函数不在 root library
 * （main.dart）里，二参数版本会把库置空、在 root library 里查不到而失败。
 */
internal class AndroidHeadlessAnalyticsEngine(
    private val appContext: Context,
    private val resultChannelName: String,
    private val entrypointLibrary: String,
) : HeadlessAnalyticsEngine {

    private var engine: FlutterEngine? = null

    private var channel: BasicMessageChannel<String>? = null

    override fun start(entrypoint: String, onResult: (String) -> Unit) {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)

        val engine = FlutterEngine(appContext)
        this.engine = engine

        val channel = BasicMessageChannel(
            engine.dartExecutor.binaryMessenger,
            resultChannelName,
            StringCodec.INSTANCE,
        )
        channel.setMessageHandler { message, reply ->
            // 约定：Dart 回 "ok" 或 "retry"；空消息按 retry 处理。
            onResult(message ?: "retry")
            reply.reply(null)
        }
        this.channel = channel

        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                loader.findAppBundlePath(),
                entrypointLibrary,
                entrypoint,
            ),
        )
    }

    override fun close() {
        // 先摘掉通道回调，避免销毁过程中仍有 Dart 回包进来。
        channel?.setMessageHandler(null)
        channel = null
        engine?.destroy()
        engine = null
    }
}
