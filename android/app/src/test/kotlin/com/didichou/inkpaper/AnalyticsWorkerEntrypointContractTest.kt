package com.didichou.inkpaper

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Headless 统计 Worker 的 Dart 入口契约。
 *
 * 二参数 `DartEntrypoint(path, name)` 会把 library 置空，引擎随后在 root library
 * （main.dart）里 `Dart_GetField` 找入口；而 `inkpaperAnalyticsUpload` 定义在
 * `lib/services/analytics/analytics_worker_entry.dart`，不在 main 命名空间里，所以必须用
 * 三参数 `DartEntrypoint(path, libraryUri, name)` 显式指出库 URI。
 *
 * 纯 JVM：只读源码文件，不依赖 Android / Flutter，不访问统计接口。
 */
class AnalyticsWorkerEntrypointContractTest {

    private val projectRoot: File
        get() {
            var dir: File? = File("").absoluteFile
            repeat(10) {
                dir?.let { if (File(it, "pubspec.yaml").isFile) return it }
                dir = dir?.parentFile
            }
            throw AssertionError("cannot locate project root containing pubspec.yaml")
        }

    private fun file(relative: String): String = File(projectRoot, relative).readText()

    @Test
    fun `entrypoint library uri points at the file that declares the entrypoint`() {
        val libraryUri = AnalyticsUploadWorker.ENTRYPOINT_LIBRARY
        val prefix = "package:inkpaper/"
        assertTrue(
            "入口库必须是 inkpaper 的 package URI，实际：$libraryUri",
            libraryUri.startsWith(prefix),
        )

        val relativePath = "lib/" + libraryUri.removePrefix(prefix)
        // 文件必须真实存在：路径写错时这里会抛异常，等于断言 URI 与源码路径一致。
        val source = file(relativePath)

        val function = AnalyticsUploadWorker.DEFAULT_ENTRYPOINT
        assertTrue(
            "入口库必须声明入口函数 `$function`",
            source.contains("Future<void> $function()"),
        )
        assertTrue(
            "入口函数必须带 @pragma('vm:entry-point') 防止 AOT 裁剪",
            source.contains("@pragma('vm:entry-point')"),
        )
    }

    @Test
    fun `engine passes the explicit entrypoint library to DartEntrypoint`() {
        val engine = file(
            "android/app/src/main/kotlin/com/didichou/inkpaper/AnalyticsWorkerEngine.kt",
        ).replace(Regex("\\s+"), " ")

        assertTrue(
            "引擎必须把显式库 URI 传给三参数 DartEntrypoint（顺序：path, library, name）",
            engine.contains("findAppBundlePath(), entrypointLibrary, entrypoint"),
        )
        assertEquals(
            "worker 传入的入口库 URI 必须与该契约一致",
            "package:inkpaper/services/analytics/analytics_worker_entry.dart",
            AnalyticsUploadWorker.ENTRYPOINT_LIBRARY,
        )
    }
}
