package com.didichou.inkpaper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 统计后台补报的跨语言契约测试。
 *
 * Dart 侧与 Kotlin 侧靠**字符串常量**约定（通道名、Dart 入口名），编译器看不到
 * 这种对应关系，任何一方改名都会静默失效：通道对不上时 Dart 侧只看到
 * `NotFound`，入口对不上时 headless 引擎报 `NoSuchMethodError`。这类 bug 不会在
 * 编译期暴露，只能在真机上以「统计完全不动」的形式出现，所以在这里做一次静态校验。
 *
 * 纯 JVM 测试：只读源码与资源文件，不依赖 Android 框架，跑得快且不污染任何统计。
 */
class AnalyticsUploadWorkerContractTest {

    /** 项目根目录：从当前工作目录向上找到含 `pubspec.yaml` 的那一层。 */
    private val projectRoot: File
        get() {
            var dir: File? = File("").absoluteFile
            // Gradle 单测的工作目录是模块目录（android/app），按固定层数向上推
            // 会越界，所以以 pubspec.yaml 为锚点，稳定且不依赖调用位置。
            repeat(10) {
                dir?.let { if (File(it, "pubspec.yaml").isFile) return it }
                dir = dir?.parentFile
            }
            throw AssertionError("cannot locate project root containing pubspec.yaml")
        }

    private fun file(relative: String): String =
        File(projectRoot, relative).readText()

    @Test
    fun `worker channel name matches Dart side`() {
        val expected = "com.didichou.inkpaper/analytics"

        // 调度通道由 MainActivity 注册。
        val activity = file(
            "android/app/src/main/kotlin/com/didichou/inkpaper/MainActivity.kt",
        )
        assertTrue(
            "MainActivity 必须注册 Dart 侧声明的调度通道",
            activity.contains("ANALYTICS_CHANNEL = \"$expected\""),
        )

        val dart = file("lib/services/analytics/analytics_upload_worker.dart")
        assertTrue(
            "Dart 侧必须声明同一个通道名",
            dart.contains("static const String channelName = '$expected'"),
        )
    }

    @Test
    fun `result channel name matches Dart side`() {
        val expected = "com.didichou.inkpaper/analytics_result"
        assertEquals(expected, AnalyticsUploadWorker.RESULT_CHANNEL)

        val dart = file("lib/services/analytics/analytics_worker_entry.dart")
        assertTrue(
            "Dart 侧回传结果必须用同一个通道",
            dart.contains("$expected"),
        )
    }

    @Test
    fun `dart entrypoint name matches worker default`() {
        val expected = AnalyticsUploadWorker.DEFAULT_ENTRYPOINT
        assertEquals("inkpaperAnalyticsUpload", expected)

        val dart = file("lib/services/analytics/analytics_worker_entry.dart")
        assertTrue(
            "Dart 入口名必须与原生默认值一致",
            dart.contains("Future<void> $expected()"),
        )
        // AOT 裁剪保护：入口必须有 vm:entry-point 标记，否则 release 里函数会被裁掉。
        assertTrue(
            "Dart 入口必须带 @pragma('vm:entry-point') 防止 AOT 裁剪",
            dart.contains("@pragma('vm:entry-point')"),
        )
    }

    @Test
    fun `worker forwards the entrypoint name to the engine`() {
        val worker = file(
            "android/app/src/main/kotlin/com/didichou/inkpaper/AnalyticsUploadWorker.kt",
        )
        // Worker 必须从 inputData 读入口名（缺失时回落到默认值）。
        assertTrue(
            "Worker 必须从 inputData 读取 Dart 入口名",
            worker.contains("inputData.getString(\"entrypoint\")"),
        )
        assertTrue(
            "Worker 必须有默认入口名兜底",
            worker.contains("DEFAULT_ENTRYPOINT"),
        )
    }

    @Test
    fun `main activity forwards the entrypoint to the worker`() {
        val activity = file(
            "android/app/src/main/kotlin/com/didichou/inkpaper/MainActivity.kt",
        )
        // Dart 侧在 invokeMethod 里传了 entrypoint，原生侧必须把它转给调度函数，
        // 否则入口名改了而原生还用旧默认值，通道会静默失联。
        assertTrue(
            "MainActivity 必须把 Dart 传入的 entrypoint 转给调度函数",
            activity.contains("call.argument<String>(\"entrypoint\")"),
        )
        assertTrue(
            "MainActivity 必须处理 ensureUploadWorker",
            activity.contains("ensureUploadWorker"),
        )
    }

    @Test
    fun `backup rules exclude only analytics artifacts`() {
        // 规则文件必须排除统计库与身份文件，但**不能**排除笔记库。
        val rules = file("android/app/src/main/res/xml/backup_rules.xml")
        assertTrue(rules.contains("analytics.db"))
        assertTrue(rules.contains("analytics_install_identity.json"))

        // 只看真正生效的 <exclude path="..."> 属性，不看注释——注释里为了解释取舍
        // 会提到 notes.db，直接做全文 contains 会误报。
        val excludedPaths = Regex("<exclude\\b[^>]*\\bpath=\"([^\"]+)\"")
            .findAll(rules)
            .map { it.groupValues[1] }
            .toSet()

        assertTrue(
            "统计库与身份文件必须被排除，实际排除项：$excludedPaths",
            excludedPaths.any { it.startsWith("analytics.db") } &&
                excludedPaths.any { it.startsWith("analytics_install_identity.json") },
        )
        assertTrue(
            "笔记库 notes.db 必须继续参与备份，不能被统计规则连带排除，实际排除项：$excludedPaths",
            excludedPaths.none { it.contains("notes.db") },
        )
    }

    @Test
    fun `work manager dependency is declared`() {
        val build = file("android/app/build.gradle")
        assertTrue(
            "必须声明 androidx.work，否则后台补报无法编译",
            build.contains("androidx.work:work-runtime-ktx"),
        )
    }
}
