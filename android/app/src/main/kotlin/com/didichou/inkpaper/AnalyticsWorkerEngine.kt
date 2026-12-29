package com.didichou.inkpaper

import android.content.Context
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.StringCodec

/**
 * [HeadlessAnalyticsEngine] 的真实实现：真正去碰 FlutterLoader / FlutterEngine / 通道。
 *
 * 这里所有方法都由 [AnalyticsWorkerRunner] 在主线程上调用，所以内部直接调用嵌入层即可，
 * 不再自行切换线程。构造 [FlutterEngine] 时关闭自动全量插件注册，仅按需注册统计上报
 * 所需的极简插件集合（sqflite / shared_preferences / path_provider / jni / package_info /
 * device_info），避免每次后台唤醒初始化全部 23 个音频/视频/相机/生物识别插件。
 */
internal class AndroidHeadlessAnalyticsEngine(
    private val appContext: Context,
    private val resultChannelName: String,
    private val entrypointLibrary: String,
) : HeadlessAnalyticsEngine {

    companion object {
        private val MINIMAL_ANALYTICS_PLUGINS = listOf(
            "com.tekartik.sqflite.SqflitePlugin",
            "io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin",
            "io.flutter.plugins.pathprovider.PathProviderPlugin",
            "com.github.dart_lang.jni.JniPlugin",
            "com.github.dart_lang.jni_flutter.JniFlutterPlugin",
            "dev.fluttercommunity.plus.packageinfo.PackageInfoPlugin",
            "dev.fluttercommunity.plus.device_info.DeviceInfoPlusPlugin",
        )
    }

    private var engine: FlutterEngine? = null

    private var channel: BasicMessageChannel<String>? = null

    override fun start(entrypoint: String, onResult: (String) -> Unit) {
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)

        val engine = FlutterEngine(
            appContext,
            emptyArray(),
            /* automaticallyRegisterPlugins = */ false,
        )
        registerMinimalPlugins(engine)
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

    private fun registerMinimalPlugins(engine: FlutterEngine) {
        for (className in MINIMAL_ANALYTICS_PLUGINS) {
            try {
                val clazz = Class.forName(className)
                val plugin = clazz.getDeclaredConstructor().newInstance() as? FlutterPlugin
                if (plugin != null) {
                    engine.plugins.add(plugin)
                }
            } catch (_: Throwable) {
                // 个别版本/平台未打包该插件类时跳过即可。
            }
        }
    }

    override fun close() {
        // 先摘掉通道回调，避免销毁过程中仍有 Dart 回包进来。
        channel?.setMessageHandler(null)
        channel = null
        engine?.destroy()
        engine = null
    }
}
