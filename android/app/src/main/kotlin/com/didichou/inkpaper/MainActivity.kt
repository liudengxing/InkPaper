package com.didichou.inkpaper

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity: FlutterFragmentActivity() {
    private val CHANNEL = "com.didichou.inkpaper/native_alarm"

    /** 启动锁的窗口防护通道，Dart 侧见 lib/services/app_lock/secure_screen.dart。 */
    private val SECURE_CHANNEL = "com.didichou.inkpaper/secure_window"

    /** HEIC/HEIF 缩略图解码通道，Dart 侧见 lib/utils/native_thumb_decoder.dart。 */
    private val THUMB_CHANNEL = "com.didichou.inkpaper/thumbnail"

    /** 统计后台补报调度通道，与 `analytics_upload_worker.dart` 的 channelName 一致。 */
    private val ANALYTICS_CHANNEL = "com.didichou.inkpaper/analytics"
    private var methodChannel: MethodChannel? = null
    private var thumbnailChannel: MethodChannel? = null
    private var secureChannel: MethodChannel? = null
    private var appLockCryptoChannel: MethodChannel? = null

    /** 匿名统计的后台补报调度通道，Dart 侧见 `lib/services/analytics/analytics_upload_worker.dart`。 */
    private var analyticsChannel: MethodChannel? = null

    /**
     * 冷启动期间缓存的提醒点击载荷，由 Dart 的 `getInitialPayload` 一次取走。
     *
     * 载荷形如 `{noteId, noteIdString?, tapToken}`；`noteIdString` 与 `tapToken`
     * 由新版本闹钟携带，老版本闹钟只有 `noteId`。
     */
    private var pendingReminderTap: Map<String, Any>? = null

    /**
     * Dart 是否已就绪接收提醒点击。
     *
     * 冷启动时 Dart 的 handler 还没注册，直接 `invokeMethod` 只会进引擎缓冲
     * （容量 1，多余的被丢弃），因此这里先缓存；Dart 调用 `getInitialPayload`
     * 时把标志置真，此后的点击直接推送。
     *
     * 置位与读取都在主线程完成：`getInitialPayload` 先置位再取缓存，
     * 期间到达的点击一定走推送分支，不会漏。
     */
    private var reminderTapReady = false

    private var pendingSharedPayload: Map<String, Any>? = null

    /**
     * 就绪之前到达的深链缓存。
     *
     * 用队列而不是单个槽位：冷启动窗口里连点两次组件（例如桌面「快速记录」）
     * 是两次独立意图，各自都要开一次编辑器，后到的不能把先到的顶掉。
     */
    private val pendingDeepLinks = mutableListOf<String>()

    /**
     * 分享通道是否已经就绪。
     *
     * 与深链分开记：两者各自有独立的冷启动取用方法（`getInitialSharedPayload`
     * 与 `getInitialDeepLink`），用同一个标志会让先完成的那一方替另一方「代
     * 就绪」。实测顺序是「旧深链已缓存 → 分享先取用 → 新深链到达」，共用一个
     * 标志时新深链会被当成已就绪直接推送，而 Dart 随后才去取深链缓存，于是
     * 两条各交付一次、顺序还可能是反的。
     */
    private var shareReady = false

    /// 深链通道是否已经就绪，规则同上。
    private var deepLinkReady = false

    /**
     * 冷启动期间缓存的「提醒已触发、记一条提醒记录」载荷，由 Dart 的
     * `getInitialReminderSave` 一次取走。
     *
     * 用队列而不是单个槽位：闹钟可能在应用被杀之后连续响几次，每条都是一次
     * 独立触发，各要留一条记录。
     */
    private val pendingReminderSaves = mutableListOf<Map<String, Any>>()

    /**
     * 提醒记录保存通道是否已经就绪。
     *
     * 与点击、分享、深链各自独立：保存事件以前是不管就绪直接推，冷启动时
     * 落进容量为 1 的引擎缓冲，很容易被紧随其后的通知点击顶掉。
     */
    private var saveReady = false
    private val shareExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val saveBackupRequest = 0x4950
    private var pendingBackupSave: Pair<File, MethodChannel.Result>? = null

    /**
     * flomo 导入的文档树会话。
     *
     * SAF 目录只有拿到授权树 URI 才读得动，这里只负责把通道和 Activity 结果接
     * 过去，复制、刷新与释放都在 [FlomoDirectoryImporter] 里。
     */
    private var flomoImportChannel: MethodChannel? = null
    private var flomoDirectoryImporter: FlomoDirectoryImporter? = null

    /**
     * Obsidian 导入的 vault 目录会话。
     *
     * 与 flomo 分开一条通道和暂存根：这里只接通道、Activity 结果与销毁回调，
     * 扫描、复制与交付在 [ObsidianVaultImporter] 里。
     */
    private var obsidianImportChannel: MethodChannel? = null
    private var obsidianVaultImporter: ObsidianVaultImporter? = null

    private data class SharedUriItem(
        val uri: Uri,
        val isImage: Boolean
    )

    private data class CopiedSharedFile(
        val path: String,
        val isImage: Boolean
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // 启动锁：锁屏期间禁止截屏、禁止出现在最近任务缩略图里。
        // 只锁定时加 FLAG_SECURE，解锁后立刻清掉，不影响用户截图笔记。
        secureChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_CHANNEL)
        secureChannel?.setMethodCallHandler { call, result ->
            if (call.method == "setSecure") {
                // Dart 侧 invokeMethod('setSecure', locked) 传的是裸 bool。
                applySecureFlag(call.arguments as? Boolean ?: false)
                result.success(true)
            } else {
                result.notImplemented()
            }
        }

        // 启动锁：PBKDF2-HMAC-SHA256 的原生派生（比纯 Dart 快一个数量级）。
        // Dart 侧见 AppLockCrypto.deriveAsync；原生不可用时 Dart 会回退到 isolate。
        appLockCryptoChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AppLockCryptoChannel.CHANNEL)
        appLockCryptoChannel?.setMethodCallHandler { call, result ->
            AppLockCryptoChannel.handle(call, result)
        }

        // HEIC/HEIF 缩略图：Dart 侧的 image 包没有 HEVC 解码器，只能借平台。
        // 解码在后台线程，result 必须回主线程回调。
        thumbnailChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, THUMB_CHANNEL)
        thumbnailChannel?.setMethodCallHandler { call, result ->
            if (call.method == "decodeThumbnail") {
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.success(null)
                } else {
                    val width = call.argument<Int>("width") ?: 480
                    ThumbnailDecoder.decode(path, width) { bytes ->
                        mainHandler.post { result.success(bytes) }
                    }
                }
            } else {
                result.notImplemented()
            }
        }

        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleAlarm" -> {
                    val noteId = call.argument<Int>("noteId") ?: 0
                    val noteIdString = call.argument<String>("noteIdString")
                    val title = call.argument<String>("title") ?: ""
                    val body = call.argument<String>("body") ?: ""
                    val triggerTime = call.argument<Long>("triggerTime") ?: 0L
                    
                    val success = scheduleAlarm(noteId, noteIdString, title, body, triggerTime)
                    result.success(success)
                }
                "cancelAlarm" -> {
                    val noteId = call.argument<Int>("noteId") ?: 0
                    cancelAlarm(noteId)
                    result.success(true)
                }
                "openAppSettings" -> {
                    openAppSettings()
                    result.success(true)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission()
                    result.success(true)
                }
                "getInitialNoteId" -> {
                    // 获取初始的noteId（从通知点击进入）
                    result.success(pendingReminderTap?.get("noteId") as? Int)
                    pendingReminderTap = null // 清空以避免重复处理
                }
                "getInitialPayload" -> {
                    // 冷启动的通知点击：先把通道标记为就绪，再取走缓存的载荷。
                    // 置位在读取之前，期间新到达的点击会走推送分支，不会漏。
                    reminderTapReady = true
                    result.success(pendingReminderTap)
                    pendingReminderTap = null
                }
                "getInitialSharedPayload" -> {
                    shareReady = true
                    result.success(pendingSharedPayload)
                    pendingSharedPayload = null
                }
                "getInitialDeepLink" -> {
                    // 取用即就绪：这次返回之后到达的深链一律直接推送，
                    // 不会再有人来取缓存，留在队列里就等于丢掉。
                    deepLinkReady = true
                    val drained = if (pendingDeepLinks.isEmpty()) {
                        null
                    } else {
                        pendingDeepLinks.toList()
                    }
                    pendingDeepLinks.clear()
                    result.success(drained)
                }
                "getInitialReminderSave" -> {
                    // 冷启动的保存事件：先置位再取缓存（合并内存队列与 AlarmPersistence 持久化队列）。
                    saveReady = true
                    val combined = mutableListOf<Map<String, Any>>()
                    combined.addAll(AlarmPersistence.drainPendingSaves(applicationContext))
                    combined.addAll(pendingReminderSaves)
                    pendingReminderSaves.clear()
                    result.success(if (combined.isEmpty()) null else combined)
                }
                "saveWidgetSnapshot" -> {
                    val key = call.argument<String>("key") ?: "inkpaper_widget_snapshot"
                    val snapshot = call.argument<String>("snapshot") ?: ""
                    saveWidgetSnapshot(key, snapshot)
                    result.success(true)
                }
                "checkPermissions" -> {
                    // 检查所有权限状态
                    val permissions = checkAllPermissions()
                    result.success(permissions)
                }
                "getApkUpdatesDir" -> {
                    // 下载目录由原生给：FileProvider 的 cache-path 授权的是
                    // 这个路径，Dart 侧自己拼的路径可能落在授权范围之外。
                    result.success(apkUpdatesDir().absolutePath)
                }
                "saveBackupFile" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("BACKUP_SOURCE", "Backup path is missing", null)
                    } else {
                        saveBackupFile(path, result)
                    }
                }
                "installApk" -> {
                    val apkPath = call.argument<String>("path") ?: ""
                    result.success(installApk(apkPath))
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
        
        // flomo 导入：惰性构造，仅在用户实际打开导入功能时创建线程池和暂存目录。
        flomoImportChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            FlomoDirectoryImporter.CHANNEL_NAME,
        )
        flomoImportChannel?.setMethodCallHandler { call, result ->
            val directoryImporter = getOrCreateFlomoImporter()
            when (call.method) {
                "pickDirectory" -> directoryImporter.pickDirectory(this, result)
                "refreshDirectory" -> directoryImporter.refreshDirectory(
                    call.argument<String>("sessionId"),
                    result,
                )
                "releaseDirectory" -> directoryImporter.releaseDirectory(
                    call.argument<String>("sessionId"),
                    result,
                )
                else -> result.notImplemented()
            }
        }

        // Obsidian 导入：同样惰性构造，避免冷启动做无谓的目录扫描与线程创建。
        obsidianImportChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ObsidianVaultImporter.CHANNEL_NAME,
        )
        obsidianImportChannel?.setMethodCallHandler { call, result ->
            val vaultImporter = getOrCreateObsidianImporter()
            when (call.method) {
                "pickVault" -> vaultImporter.pickVault(this, result)
                "refreshVault" -> vaultImporter.refreshVault(
                    call.argument<String>("sessionId"),
                    result,
                )
                "releaseVault" -> vaultImporter.releaseVault(
                    call.argument<String>("sessionId"),
                    result,
                )
                else -> result.notImplemented()
            }
        }

        // 匿名统计的后台补报调度（docs/云开发/历史归档/统计第二阶段历史.md）。
        // 只负责「什么时候唤醒」：上传协议、限流、部分成功的实现都在 Dart 侧，
        // 这里不碰任何统计业务逻辑，也不读写事件数据。
        analyticsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ANALYTICS_CHANNEL,
        )
        analyticsChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "ensureUploadWorker" -> {
                    AnalyticsUploadWorker.schedulePeriodic(
                        applicationContext,
                        entrypoint = call.argument<String>("entrypoint"),
                    )
                    result.success(true)
                }
                "expediteUploadWorker" -> {
                    AnalyticsUploadWorker.enqueueNow(
                        applicationContext,
                        entrypoint = call.argument<String>("entrypoint"),
                    )
                    result.success(true)
                }
                "cancelUploadWorker" -> {
                    AnalyticsUploadWorker.cancelAll(applicationContext)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 注册进程内提醒保存投递器：主进程存活且通道就绪时实时直推 Flutter，无需后台拉起 Activity。
        AlarmPersistence.activeSaveDeliverer = { payload ->
            if (!isFinishing && !isDestroyed && saveReady && methodChannel != null) {
                mainHandler.post {
                    if (!isFinishing && !isDestroyed && saveReady) {
                        try {
                            methodChannel?.invokeMethod("saveReminderNotification", payload)
                        } catch (e: Exception) {
                            AlarmPersistence.enqueuePendingSave(applicationContext, payload)
                            ReleaseLog.e("MainActivity", "直推提醒保存失败，已回落持久化队列: ${e.message}")
                        }
                    } else {
                        AlarmPersistence.enqueuePendingSave(applicationContext, payload)
                    }
                }
                true
            } else {
                false
            }
        }

        // 🔥 处理从通知点击进入的情况
        handleIntent(intent)

        // 🧩 仅当桌面实际添加了小组件时才后台预热壁纸玻璃背景，使用 applicationContext 避免泄漏 Activity。
        val appCtx = applicationContext
        shareExecutor.execute {
            if (hasAnyInkPaperWidget(appCtx)) {
                WallpaperGlass.warmUp(appCtx)
            }
        }
    }

    private fun getOrCreateFlomoImporter(): FlomoDirectoryImporter {
        return flomoDirectoryImporter ?: FlomoDirectoryImporter(applicationContext, mainHandler).also {
            flomoDirectoryImporter = it
        }
    }

    private fun getOrCreateObsidianImporter(): ObsidianVaultImporter {
        return obsidianVaultImporter ?: ObsidianVaultImporter(applicationContext, mainHandler).also {
            obsidianVaultImporter = it
        }
    }

    private fun saveBackupFile(path: String, result: MethodChannel.Result) {
        if (pendingBackupSave != null) {
            result.error("BACKUP_BUSY", "A backup save is already pending", null)
            return
        }
        try {
            val source = File(path).canonicalFile
            val cacheRoot = cacheDir.canonicalPath + File.separator
            require(source.path.startsWith(cacheRoot) && source.isFile)
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = if (source.extension == "zip") "application/zip" else "application/octet-stream"
                putExtra(Intent.EXTRA_TITLE, source.name)
            }
            pendingBackupSave = source to result
            startActivityForResult(intent, saveBackupRequest)
        } catch (e: Exception) {
            pendingBackupSave = null
            result.error("BACKUP_PICKER", e.message, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        // flomo 目录选择：独立请求码，不能影响下面的备份保存。
        if (requestCode == FlomoDirectoryImporter.REQUEST_PICK_DIRECTORY) {
            flomoDirectoryImporter?.handleActivityResult(resultCode, data)
            return
        }
        // Obsidian vault 选择：同样独立请求码。
        if (requestCode == ObsidianVaultImporter.REQUEST_PICK_VAULT) {
            obsidianVaultImporter?.handleActivityResult(resultCode, data)
            return
        }
        if (requestCode != saveBackupRequest) return
        val (source, result) = pendingBackupSave ?: return
        pendingBackupSave = null
        val destination = data?.data
        if (resultCode != RESULT_OK || destination == null) {
            result.success(null)
            return
        }
        shareExecutor.execute {
            try {
                source.inputStream().use { input ->
                    val output = contentResolver.openOutputStream(destination, "w")
                        ?: error("Cannot open backup destination")
                    output.use { input.copyTo(it, 64 * 1024) }
                }
                mainHandler.post { result.success(destination.toString()) }
            } catch (e: Exception) {
                mainHandler.post { result.error("BACKUP_WRITE", e.message, null) }
            }
        }
    }
    
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // 🔥 关键：更新intent（如果应用在后台，这样才能拿到新的noteId）
        setIntent(intent)
        // 🔥 处理应用在后台时点击通知
        handleIntent(intent)
    }

    override fun onDestroy() {
        // 只在 Activity 真的收尾（isFinishing）时释放导入会话：旋转重建时引擎和
        // 页面都还在，会话要留给同一个页面继续用。
        // dispose() 内部按忙碌状态延后删除，不会删掉正在复制或刷新的快照。
        if (isFinishing) {
            flomoImportChannel?.setMethodCallHandler(null)
            flomoImportChannel = null
            flomoDirectoryImporter?.dispose()
            flomoDirectoryImporter = null

            obsidianImportChannel?.setMethodCallHandler(null)
            obsidianImportChannel = null
            obsidianVaultImporter?.dispose()
            obsidianVaultImporter = null

            // 统计通道只是调度器入口，不持有任何会话状态，直接摘掉即可；
            // 后台补报任务本身由 WorkManager 持久化，不随 Activity 结束而丢失。
            analyticsChannel?.setMethodCallHandler(null)
            analyticsChannel = null

            secureChannel?.setMethodCallHandler(null)
            secureChannel = null

            methodChannel?.setMethodCallHandler(null)
            methodChannel = null
            thumbnailChannel?.setMethodCallHandler(null)
            thumbnailChannel = null
            appLockCryptoChannel?.setMethodCallHandler(null)
            appLockCryptoChannel = null

            AlarmPersistence.activeSaveDeliverer = null
            shareExecutor.shutdown()
        }
        super.onDestroy()
    }

    /**
     * 锁屏期间的窗口防护。
     *
     * FLAG_SECURE 会同时挡住截屏和最近任务缩略图；Android 13 起再显式关掉
     * 系统「最近任务里保留截图」的开关，避免解锁前在任务切换器里看到笔记内容。
     * 解锁后两条都要撤销——用户正常截图笔记的权利不该被启动锁长期拿走。
     */
    private fun applySecureFlag(secure: Boolean) {
        if (secure) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            setRecentsScreenshotEnabled(!secure)
        }
    }
    
    /** 应用内更新的下载目录：私有 cache 下，系统清理缓存时会一起回收。 */
    private fun apkUpdatesDir(): File {
        val dir = File(cacheDir, "updates")
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    /**
     * 拉起系统安装器。
     *
     * 返回值给 Dart 侧决定提示文案：started / permission_required /
     * missing_file / no_installer / failed。API 26 起「安装未知应用」是按应用
     * 授权的，没开时 startActivity 会静默失败（只打一行日志），所以先查再跳设置页。
     */
    private fun installApk(path: String): String {
        if (path.isEmpty()) {
            return "missing_file"
        }
        val file = File(path)
        if (!file.exists() || file.length() <= 0L) {
            return "missing_file"
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            try {
                startActivity(
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES)
                        .setData(Uri.parse("package:$packageName"))
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            } catch (e: Exception) {
                ReleaseLog.e("MainActivity", "打开未知来源设置失败: ${e.message}")
            }
            return "permission_required"
        }
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                // clipData 不能省：部分定制系统（小米 / OPPO 这一类）的安装器
                // 只从 clipData 里取 URI 去申请读取权限，只写在 data 里会读不到
                // 文件，表现就是「下载完了什么都没发生」。
                clipData = ClipData.newRawUri("inkpaper_update", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                startActivity(intent)
                ReleaseLog.e("MainActivity", "已拉起系统安装器: ${file.name}")
                "started"
            } catch (e: ActivityNotFoundException) {
                // 极少数机型把 PackageInstaller 禁掉了，交给上层提示改用浏览器。
                ReleaseLog.e("MainActivity", "没有可用的安装器: ${e.message}")
                "no_installer"
            }
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "拉起安装器失败: ${e.message}")
            "failed"
        }
    }

    private fun handleIntent(intent: Intent?) {
        intent?.let {
            // 🔥 处理保存提醒通知（优先处理，避免被openNote覆盖）
            val isSaveNotification = it.getBooleanExtra("isSaveNotification", false)
            if (isSaveNotification) {
                val noteId = it.getIntExtra("noteId", 0)
                val noteIdString = it.getStringExtra("noteIdString")
                val saveToken = it.getStringExtra("saveToken")
                val title = it.getStringExtra("title") ?: ""
                val body = it.getStringExtra("body") ?: ""
                val triggerTime = it.getLongExtra("triggerTime", 0L)

                ReleaseLog.e("MainActivity", "════════════════════════════════")
                ReleaseLog.e("MainActivity", "🔥 收到保存提醒通知请求！")
                ReleaseLog.e("MainActivity", "noteId=$noteId noteIdString=$noteIdString token=$saveToken")
                ReleaseLog.e("MainActivity", "saveReady=$saveReady")
                ReleaseLog.e("MainActivity", "════════════════════════════════")

                // 与点击、分享、深链同一套规则：就绪就推送，没就绪先缓存等 Dart
                // 来取。以前不管就绪直接推，冷启动时消息落进容量为 1 的引擎缓冲，
                // 很容易被紧随其后的通知点击顶掉，这次触发的记录就丢了。
                val payload = mutableMapOf<String, Any>(
                    "noteId" to noteId,
                    "title" to title,
                    "body" to body,
                    "triggerTime" to triggerTime
                )
                noteIdString?.let { payload["noteIdString"] = it }
                saveToken?.let { payload["saveToken"] = it }

                if (saveReady && methodChannel != null) {
                    // 就绪之后的推送失败只报出来，不再塞回缓存：缓存只在冷启动
                    // 取用前有效，取过之后就没人再来取了，写回去等于把事件丢进
                    // 一个再也取不到的槽里，日志却看着像已补投。
                    try {
                        methodChannel?.invokeMethod("saveReminderNotification", payload)
                        ReleaseLog.e("MainActivity", "✅ 已通知Flutter保存提醒记录")
                    } catch (e: Exception) {
                        ReleaseLog.e(
                            "MainActivity",
                            "❌ 推送保存事件失败（不再回退缓存）: ${e.message}"
                        )
                    }
                } else {
                    pendingReminderSaves.add(payload)
                    ReleaseLog.e(
                        "MainActivity",
                        "⏳ 保存通道未就绪，已缓存（队列 ${pendingReminderSaves.size} 条）"
                    )
                }

                return // 处理完就返回，不继续处理openNote
            }
            
            // 🔥 处理通知点击
            val noteId = it.getIntExtra("noteId", -1)
            if (noteId != -1) {
                // 字符串笔记 ID 随闹钟从调度端一路带到这里；老版本排下的闹钟没有它。
                val noteIdString = it.getStringExtra("noteIdString")
                // 点击令牌标识「这一次点击」：冷启动缓存补投与就绪后直推可能把
                // 同一次点击送两次，Dart 侧靠它兜底去重。老闹钟没有令牌时按
                // 本次 Intent 生成一个，保证两条交付路径拿到同一个值。
                val tapToken = it.getStringExtra("tapToken")
                    ?: "$noteId-${System.currentTimeMillis()}"

                val payload = mutableMapOf<String, Any>(
                    "noteId" to noteId,
                    "tapToken" to tapToken
                )
                // noteIdString 可能为空（老版本排下的闹钟），只在有值时放进载荷。
                noteIdString?.let { payload["noteIdString"] = it }

                ReleaseLog.e("MainActivity", "════════════════════════════════")
                ReleaseLog.e("MainActivity", "🔥 收到通知点击！")
                ReleaseLog.e("MainActivity", "noteId=$noteId")
                ReleaseLog.e("MainActivity", "noteIdString=$noteIdString")
                ReleaseLog.e("MainActivity", "reminderTapReady=$reminderTapReady")
                ReleaseLog.e("MainActivity", "════════════════════════════════")

                if (reminderTapReady && methodChannel != null) {
                    // Dart 侧 handler 已注册，直接推送。
                    try {
                        methodChannel?.invokeMethod("openNote", payload)
                        ReleaseLog.e("MainActivity", "✅ 已通过MethodChannel发送openNote消息")
                    } catch (e: Exception) {
                        ReleaseLog.e("MainActivity", "❌ MethodChannel调用失败: ${e.message}")
                    }
                } else {
                    // 冷启动：Dart 还没注册 handler，直接 invoke 只会进容量 1 的
                    // 引擎缓冲（多余的被丢弃）。先缓存，等 Dart 调
                    // getInitialPayload 时一次取走。
                    pendingReminderTap = payload
                    ReleaseLog.e("MainActivity", "pendingReminderTap已缓存: $payload")
                }
            } 
            // 🔥 处理分享内容
            else if (
                it.action == Intent.ACTION_SEND ||
                it.action == Intent.ACTION_SEND_MULTIPLE ||
                it.action == Intent.ACTION_PROCESS_TEXT
            ) {
                handleSharedContent(it)
            } 
            // scheme 由 intent-filter 归一化成小写，必须按小写比较
            // （旧代码写死 "InkPaper" 永远匹配不上，自有深链一直是死路）
            else if (it.data?.scheme?.lowercase() == "inkpaper") {
                handleDeepLink(it.data.toString())
            }
            else {
                ReleaseLog.e("MainActivity", "⚠️ 未从Intent中获取到noteId或分享内容")
            }
        }
    }

    private fun handleDeepLink(url: String) {
        // 只看深链自己的就绪状态：分享是否已取用与这里无关，共用标志会让分享
        // 替深链代就绪，新深链被直推、旧缓存又被 Dart 取走，两条各交付一次。
        if (!deepLinkReady || methodChannel == null) {
            pendingDeepLinks.add(url)
            ReleaseLog.e(
                "MainActivity",
                "⏳ 深链通道未就绪，已缓存（队列 ${pendingDeepLinks.size} 条）: $url"
            )
            return
        }
        try {
            methodChannel?.invokeMethod("openDeepLink", url)
        } catch (e: Exception) {
            // 推送失败说明 Flutter 侧此刻并不可用。这里不再写回缓存：缓存只有
            // 冷启动那一次取用，写回去没人会来取，反而让日志看着像已补投。
            // 直接记为投递失败，下次点击会重新走一遍完整流程。
            ReleaseLog.e("MainActivity", "❌ 深链推送失败，本次点击未交付: $url (${e.message})")
        }
    }

    private fun saveWidgetSnapshot(key: String, snapshot: String) {
        try {
            getSharedPreferences("inkpaper_widget", Context.MODE_PRIVATE)
                .edit()
                .putString(key, snapshot)
                .apply()

            // 之前这里只通知了快速记录与随机回顾，统计、置顶、快捷入口几个组件
            // 收不到消息，快照里的数据永远送不到桌面——月统计看起来就是一片空白。
            updateAllInkPaperWidgets(this)
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "❌ 保存小组件快照失败: ${e.message}")
        }
    }
    
    // 🔥 处理分享的内容
    private fun handleSharedContent(intent: Intent) {
        ReleaseLog.e("MainActivity", "════════════════════════════════")
        ReleaseLog.e("MainActivity", "🔥 收到分享内容！")
        ReleaseLog.e("MainActivity", "Action: ${intent.action}")
        ReleaseLog.e("MainActivity", "Type: ${intent.type}")
        ReleaseLog.e("MainActivity", "════════════════════════════════")
        
        try {
            val sharedText = extractSharedText(intent)
            val sharedUris = extractSharedUris(intent)
            val shareSource = resolveShareSource(intent)

            if (sharedUris.isEmpty()) {
                if (sharedText.isNotBlank()) {
                    ReleaseLog.e("MainActivity", "📝 收到分享的文本: ${sharedText.take(50)}... 来源: $shareSource")
                    deliverSharedPayload(
                        mapOf(
                            "type" to "text",
                            "content" to sharedText,
                            "source" to shareSource
                        )
                    )
                } else {
                    ReleaseLog.e("MainActivity", "⚠️ 分享内容为空")
                }
                return
            }

            copySharedUrisAsync(sharedUris) { copiedFiles ->
                if (copiedFiles.isEmpty()) {
                    if (sharedText.isNotBlank()) {
                        deliverSharedPayload(
                            mapOf(
                                "type" to "text",
                                "content" to sharedText,
                                "source" to shareSource
                            )
                        )
                    } else {
                        ReleaseLog.e("MainActivity", "❌ 无法读取分享附件")
                    }
                    return@copySharedUrisAsync
                }

                val imagePaths = copiedFiles
                    .filter { it.isImage }
                    .map { it.path }
                val filePaths = copiedFiles
                    .filterNot { it.isImage }
                    .map { it.path }

                ReleaseLog.e(
                    "MainActivity",
                    "✅ 分享附件已读取: 图片 ${imagePaths.size}，文件 ${filePaths.size}"
                )
                deliverCombinedSharedPayload(sharedText, imagePaths, filePaths, shareSource)
            }
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "❌ 处理分享内容失败: ${e.message}")
            ReleaseLog.printStackTrace(e)
        }
    }

    /// 识别分享来源，供 Flutter 侧打「来源标签」用。
    ///
    /// 不能写 `intent.getReferrer()` / `intent.getReferencingPackage()`：这两个在
    /// 公开 android.jar 里是 @hide（javap 验证过 android-36 的 Intent 只剩
    /// EXTRA_REFERRER / EXTRA_REFERRER_NAME 两个常量），编译期直接 Unresolved。
    /// 公开可用的入口是 Activity.getReferrer() 和 getCallingPackage()。
    /// 都拿不到就返回 unknown，由 Dart 侧决定不认的来源一律不打标签。
    private fun resolveShareSource(intent: Intent): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP_MR1) {
            return "unknown"
        }
        val candidates = listOf(
            referrer?.host,
            intent.getStringExtra(Intent.EXTRA_REFERRER_NAME),
            callingPackage
        )
        val normalized = candidates
            .asSequence()
            .mapNotNull(::normalizeSourcePackage)
            .firstOrNull { it.isNotBlank() && it != packageName }
            ?: return "unknown"

        return when {
            normalized == "com.tencent.mm" -> "wechat"
            normalized.startsWith("com.tencent.weread") -> "weread"
            else -> normalized
        }
    }

    /// referrer 可能是 `android-app://com.tencent.mm` 或纯包名，统一剥成 host。
    private fun normalizeSourcePackage(raw: String?): String? {
        val value = raw?.trim().orEmpty()
        if (value.isEmpty()) {
            return null
        }
        val withoutScheme = value.substringAfter("://", value)
        val host = withoutScheme.substringBefore('/').trim()
        return host.ifBlank { null }?.lowercase()
    }

    private fun copySharedUrisAsync(
        items: List<SharedUriItem>,
        callback: (List<CopiedSharedFile>) -> Unit
    ) {
        shareExecutor.execute {
            val files = items.mapNotNull { item ->
                getRealPathFromURI(item.uri)?.let { path ->
                    CopiedSharedFile(path, item.isImage)
                }
            }
            mainHandler.post { callback(files) }
        }
    }

    private fun extractSharedUris(intent: Intent): List<SharedUriItem> {
        val uris = mutableListOf<Uri>()

        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            val streamUris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }
            if (!streamUris.isNullOrEmpty()) {
                uris.addAll(streamUris.filter(::isAttachmentUri))
            }
        } else {
            val streamUri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            if (streamUri != null && isAttachmentUri(streamUri)) {
                uris.add(streamUri)
            }
        }

        intent.clipData?.let { clipData ->
            for (index in 0 until clipData.itemCount) {
                clipData.getItemAt(index).uri
                    ?.takeIf(::isAttachmentUri)
                    ?.let { uris.add(it) }
            }
        }

        return uris
            .distinctBy { it.toString() }
            .map { uri -> SharedUriItem(uri, isImageShare(intent, uri)) }
    }

    private fun isAttachmentUri(uri: Uri): Boolean {
        val scheme = uri.scheme?.lowercase().orEmpty()
        return scheme == "content" || scheme == "file"
    }

    private fun extractSharedText(intent: Intent): String {
        val processText = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
        val extraText = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)
        val title = intent.getStringExtra(Intent.EXTRA_TITLE)
        val clipText = extractClipText(intent)
        val dataUrl = intent.dataString
        val candidates = listOf(processText, extraText, subject, title, clipText, dataUrl)
            .mapNotNull { it?.trim() }
            .filter { it.isNotEmpty() }
            .distinct()

        if (candidates.isEmpty()) {
            return ""
        }

        return if (candidates.size == 1) {
            candidates.first()
        } else {
            candidates.joinToString("\n")
        }
    }

    private fun extractClipText(intent: Intent): String? {
        val clipData = intent.clipData ?: return null
        val parts = mutableListOf<String>()
        for (index in 0 until clipData.itemCount) {
            val item = clipData.getItemAt(index)
            item.text?.toString()?.trim()?.takeIf { it.isNotEmpty() }?.let { parts.add(it) }
            item.htmlText?.trim()?.takeIf { it.isNotEmpty() }?.let { parts.add(it) }
            item.uri
                ?.takeUnless(::isAttachmentUri)
                ?.toString()
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?.let { parts.add(it) }
        }
        return parts.distinct().joinToString("\n").takeIf { it.isNotBlank() }
    }

    private fun isImageShare(intent: Intent, uri: Uri): Boolean {
        val intentType = intent.type
        if (intentType?.startsWith("image/") == true) {
            return true
        }

        val contentType = runCatching { contentResolver.getType(uri) }.getOrNull()
        if (contentType?.startsWith("image/") == true) {
            return true
        }

        val path = uri.path?.lowercase().orEmpty()
        return path.endsWith(".jpg") ||
            path.endsWith(".jpeg") ||
            path.endsWith(".png") ||
            path.endsWith(".gif") ||
            path.endsWith(".webp") ||
            path.endsWith(".heic") ||
            path.endsWith(".heif")
    }

    private fun deliverCombinedSharedPayload(
        sharedText: String,
        imagePaths: List<String>,
        filePaths: List<String>,
        shareSource: String
    ) {
        val cleanText = sharedText.trim()
        val hasText = cleanText.isNotEmpty()
        val hasImages = imagePaths.isNotEmpty()
        val hasFiles = filePaths.isNotEmpty()

        when {
            hasText || (hasImages && hasFiles) || filePaths.size > 1 -> {
                deliverSharedPayload(
                    mapOf(
                        "type" to "text",
                        "content" to buildContentWithAttachments(
                            cleanText,
                            imagePaths,
                            filePaths
                        ),
                        "source" to shareSource
                    )
                )
            }
            imagePaths.size == 1 -> {
                deliverSharedPayload(
                    mapOf(
                        "type" to "image",
                        "path" to imagePaths.first(),
                        "source" to shareSource
                    )
                )
            }
            imagePaths.size > 1 -> {
                deliverSharedPayload(
                    mapOf(
                        "type" to "images",
                        "paths" to imagePaths,
                        "source" to shareSource
                    )
                )
            }
            filePaths.size == 1 -> {
                deliverSharedPayload(
                    mapOf(
                        "type" to "file",
                        "path" to filePaths.first(),
                        "source" to shareSource
                    )
                )
            }
        }
    }

    private fun buildContentWithAttachments(
        text: String,
        imagePaths: List<String>,
        filePaths: List<String>
    ): String {
        val lines = mutableListOf<String>()
        if (text.isNotBlank()) {
            lines.add(text)
        }
        imagePaths.forEach { path ->
            lines.add("![图片](file://$path)")
        }
        filePaths.forEach { path ->
            lines.add("📎 ${File(path).name}\n路径: $path")
        }
        return lines.joinToString("\n")
    }

    private fun deliverSharedPayload(payload: Map<String, Any>) {
        pendingSharedPayload = payload
        if (!shareReady || methodChannel == null) {
            ReleaseLog.e("MainActivity", "📦 Flutter未就绪，分享内容已缓存")
            return
        }
        try {
            methodChannel?.invokeMethod("onSharedPayload", payload)
            ReleaseLog.e("MainActivity", "✅ 已通知Flutter处理分享内容")
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "❌ 分享内容通知Flutter失败: ${e.message}")
        }
    }
    
    // 🔥 获取文件真实路径（将 content URI 的文件复制到应用目录）
    private fun getRealPathFromURI(uri: Uri): String? {
        return try {
            // 尝试从 MediaStore 获取真实路径
            val cursor = contentResolver.query(uri, null, null, null, null)
            cursor?.use {
                if (it.moveToFirst()) {
                    val index = it.getColumnIndex(android.provider.MediaStore.Images.ImageColumns.DATA)
                    if (index != -1) {
                        val path = it.getString(index)
                        if (path != null) {
                            val file = File(path)
                            if (file.exists() && file.canRead()) {
                                return path
                            }
                        }
                    }
                }
            }
            
            // 如果无法获取路径，将文件复制到应用缓存目录
            ReleaseLog.e("MainActivity", "⚠️ 无法获取真实路径，将文件复制到缓存目录")
            copyUriToCache(uri)
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "❌ 获取文件路径失败: ${e.message}")
            ReleaseLog.printStackTrace(e)
            null
        }
    }
    
    // 🔥 将 URI 的文件复制到缓存目录
    private fun copyUriToCache(uri: Uri): String? {
        return try {
            val displayName = queryDisplayName(uri)
            val mimeType = contentResolver.getType(uri)
            val extension = extensionFrom(displayName, mimeType)
            
            // 创建缓存文件
            val safeName = displayName
                ?.substringBeforeLast('.', displayName)
                ?.replace(Regex("[^A-Za-z0-9._-]"), "_")
                ?.take(32)
                ?.ifBlank { null }
                ?: "shared"
            val destFile = File(cacheDir, "${safeName}_${UUID.randomUUID()}.$extension")
            
            // 复制文件：输入流不可用时明确返回 null，不返回不存在的空路径。
            val input = contentResolver.openInputStream(uri) ?: return null
            input.use { stream ->
                destFile.outputStream().use { output ->
                    stream.copyTo(output)
                }
            }
            if (!destFile.exists()) {
                return null
            }
            
            ReleaseLog.e("MainActivity", "✅ 文件已复制到: ${destFile.absolutePath}")
            destFile.absolutePath
        } catch (e: Exception) {
            ReleaseLog.e("MainActivity", "❌ 复制文件失败: ${e.message}")
            ReleaseLog.printStackTrace(e)
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun extensionFrom(displayName: String?, mimeType: String?): String {
        val nameExtension = displayName
            ?.substringAfterLast('.', missingDelimiterValue = "")
            ?.lowercase()
            ?.takeIf { it.isNotBlank() && it.length <= 8 }
        if (nameExtension != null) {
            return nameExtension
        }

        return when {
            mimeType?.contains("jpeg") == true || mimeType?.contains("jpg") == true -> "jpg"
            mimeType?.contains("png") == true -> "png"
            mimeType?.contains("gif") == true -> "gif"
            mimeType?.contains("webp") == true -> "webp"
            mimeType?.contains("heic") == true -> "heic"
            mimeType?.contains("pdf") == true -> "pdf"
            mimeType?.contains("text") == true -> "txt"
            else -> "dat"
        }
    }
    
    // 🔥 检查所有权限状态
    private fun checkAllPermissions(): Map<String, Boolean> {
        val permissions = mutableMapOf<String, Boolean>()
        
        // 1. 检查通知权限
        val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
        permissions["notification"] = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            notificationManager.areNotificationsEnabled()
        } else {
            true
        }
        
        // 2. 检查通知渠道设置（横幅、锁屏等）
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = notificationManager.getNotificationChannel("note_reminders_v2")
            if (channel != null) {
                ReleaseLog.e("MainActivity", "通知渠道importance: ${channel.importance}")
                ReleaseLog.e("MainActivity", "通知渠道lockscreenVisibility: ${channel.lockscreenVisibility}")
                
                // 横幅通知：检查重要性级别（如果通知权限开了，就认为横幅也开了）
                permissions["banner"] = channel.importance >= android.app.NotificationManager.IMPORTANCE_DEFAULT && permissions["notification"] == true
                
                // 锁屏通知：检查可见性（如果通知权限开了，就认为锁屏也开了）
                permissions["lockscreen"] = permissions["notification"] == true
            } else {
                // 如果渠道不存在，但通知权限开了，说明还没创建渠道，先认为开启
                permissions["banner"] = permissions["notification"] == true
                permissions["lockscreen"] = permissions["notification"] == true
            }
        } else {
            permissions["banner"] = true
            permissions["lockscreen"] = true
        }
        
        // 3. 精确闹钟权限不作为必需项。未授权时使用普通系统闹钟兜底。
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as android.app.AlarmManager
            permissions["alarm"] = alarmManager.canScheduleExactAlarms()
        } else {
            permissions["alarm"] = true
        }
        
        // 4. 检查电池优化（MIUI关键）
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val powerManager = getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
            permissions["battery"] = powerManager.isIgnoringBatteryOptimizations(packageName)
            permissions["batteryOptimization"] = powerManager.isIgnoringBatteryOptimizations(packageName)
        } else {
            permissions["battery"] = true
            permissions["batteryOptimization"] = true
        }
        
        // 5. 自启动权限（小米特有，无法直接检查，假定为false）
        // 注意：Android标准API无法检查自启动权限，需要用户手动确认
        permissions["autostart"] = false
        
        return permissions
    }
    
    private fun openAppSettings() {
        try {
            val intent = Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = android.net.Uri.fromParts("package", packageName, null)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            startActivity(intent)
        } catch (e: Exception) {
            ReleaseLog.printStackTrace(e)
        }
    }
    
    // 🔥🔥🔥 请求通知权限（Android 13+）
    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1001)
        }
    }

    private fun scheduleAlarm(
        noteId: Int,
        noteIdString: String?,
        title: String,
        body: String,
        triggerTime: Long
    ): Boolean {
        val scheduled = AlarmPersistence.scheduleAlarmOnSystem(
            context = applicationContext,
            noteId = noteId,
            noteIdString = noteIdString,
            title = title,
            body = body,
            triggerTime = triggerTime,
        )
        if (scheduled) {
            AlarmPersistence.saveScheduledAlarm(
                context = applicationContext,
                noteId = noteId,
                noteIdString = noteIdString,
                title = title,
                body = body,
                triggerTime = triggerTime,
            )
        }
        return scheduled
    }

    private fun cancelAlarm(noteId: Int) {
        try {
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val intent = Intent(applicationContext, AlarmReceiver::class.java)
            val pendingIntent = PendingIntent.getBroadcast(
                applicationContext,
                noteId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            alarmManager.cancel(pendingIntent)
            pendingIntent.cancel()
            AlarmPersistence.removeScheduledAlarm(applicationContext, noteId)
        } catch (e: Exception) {
            ReleaseLog.printStackTrace(e)
        }
    }
}
