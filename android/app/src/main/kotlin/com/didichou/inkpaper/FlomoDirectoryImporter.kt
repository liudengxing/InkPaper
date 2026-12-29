package com.didichou.inkpaper

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.provider.DocumentsContract
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * flomo 导入的 Android 目录会话。
 *
 * 系统选择器给的是 SAF 文档树，转成普通路径就再也读不到内容了（Xiaomi 14 上
 * `Directory.listSync` 找不到实际存在的 HTML 就是这个原因）。这里用
 * [DocumentsContract] 逐层查询，把整棵树流式复制到应用私有暂存区，Dart 侧只拿
 * 到一份普通目录，原有解析与持久化不用区分来源。
 *
 * 生命周期按会话管理：
 * - `pickDirectory` 选树并生成第一份完整快照，取消返回 null；
 * - `refreshDirectory` 从同一个已授权树重新生成快照，用于「原目录补图后重试」，
 *   旧快照在替换成功后才删除，失败时保留；
 * - `releaseDirectory` 只删本会话的暂存目录，不碰正式附件与用户原目录。
 *
 * 复制在单线程后台执行，所有 [MethodChannel.Result] 都回主线程且至多完成一次。
 * 会话的占用与清理由 [FlomoSessionRegistry] 记账：复制或刷新没结束时请求释放
 * （页面退出、Activity 销毁）只会登记，等任务收尾再删，不会边写边删；被释放的
 * 会话也不会再把快照路径交回去。
 */
class FlomoDirectoryImporter(
    private val context: Context,
    private val mainHandler: Handler,
) {
    companion object {
        /** 选择目录的请求码，独立于备份保存的 0x4950。 */
        const val REQUEST_PICK_DIRECTORY = 0x4644

        const val CHANNEL_NAME = "com.didichou.inkpaper/flomo_import"

        /** 暂存根目录，位于应用私有 filesDir 下，不受系统清缓存影响。 */
        private const val STAGING_DIR = "flomo_import"
    }

    private val registry = FlomoSessionRegistry<Uri> { session ->
        cleanupSession(session)
    }

    private var pendingPick: MethodChannel.Result? = null

    private val copyExecutor: ExecutorService = Executors.newSingleThreadExecutor()

    init {
        // 后台异步清理上次进程残留的暂存目录，避免在 UI 线程同步 deleteRecursively。
        copyExecutor.execute {
            try {
                stagingRoot().listFiles()?.forEach { it.deleteRecursively() }
            } catch (_: Exception) {
                // 清理失败不影响本次导入，残留目录会在下次启动再清。
            }
        }
    }

    /** 选择目录并生成快照。用户取消返回 null。 */
    fun pickDirectory(activity: Activity, result: MethodChannel.Result) {
        if (registry.isClosed) {
            result.error(FlomoImportErrors.CODE_SESSION, "导入页已关闭，请重新进入", null)
            return
        }
        if (pendingPick != null) {
            result.error(FlomoImportErrors.CODE_BUSY, "目录选择尚未结束", null)
            return
        }
        val treeSelected = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        pendingPick = result
        try {
            activity.startActivityForResult(treeSelected, REQUEST_PICK_DIRECTORY)
        } catch (e: Exception) {
            pendingPick = null
            result.error(
                FlomoImportErrors.CODE_PICK,
                e.message ?: "无法打开系统目录选择器",
                null,
            )
        }
    }

    /** Activity 返回：接管本功能的选择结果，其它请求码不处理。 */
    fun handleActivityResult(resultCode: Int, data: Intent?) {
        val pending = pendingPick ?: return
        pendingPick = null
        if (resultCode != Activity.RESULT_OK) {
            pending.success(null)
            return
        }
        val treeUri = data?.data
        if (treeUri == null) {
            pending.success(null)
            return
        }
        val readFlag = data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        var persisted = false
        try {
            if (readFlag != 0) {
                context.contentResolver.takePersistableUriPermission(treeUri, readFlag)
                persisted = true
            }
        } catch (_: SecurityException) {
            // 个别提供方不允许持久授权：本次复制仍可用，刷新时会明确报错。
        }

        val session = registry.register(UUID.randomUUID().toString(), treeUri)
        if (session == null) {
            // Activity 已销毁：不再建立会话，授权也不留。
            releasePermission(treeUri, persisted)
            pending.error(FlomoImportErrors.CODE_SESSION, "导入页已关闭，请重新进入", null)
            return
        }

        val delivery = FlomoImportCopyDelivery(
            registry = registry,
            execute = { task -> submitCopy(task) },
            post = { task -> mainHandler.post { task() } },
        )
        delivery.run(
            session = session,
            copy = {
                val root = createSnapshotDir(session.id)
                FlomoDirectoryCopier.copy(
                    ResolverTree(context, treeUri),
                    DocumentsContract.getTreeDocumentId(treeUri),
                    root,
                )
                root
            },
            publish = { root -> registry.attachSnapshot(session, root) },
            onFailure = { error ->
                pending.error(
                    FlomoImportErrors.codeFor(error),
                    error.message ?: "读取来源目录失败",
                    null,
                )
            },
            onSuccess = { root ->
                pending.success(
                    mapOf(
                        "sessionId" to session.id,
                        "localRootPath" to root.absolutePath,
                        "persisted" to persisted,
                    ),
                )
            },
            onReleased = {
                pending.error(
                    FlomoImportErrors.CODE_SESSION,
                    "来源会话已释放，请重新选择目录",
                    null,
                )
            },
        )
    }

    /** 从同一个已授权树重新生成快照，成功后替换旧快照。 */
    fun refreshDirectory(sessionId: String?, result: MethodChannel.Result) {
        val session = registry.find(sessionId)
        if (session == null) {
            result.error(FlomoImportErrors.CODE_SESSION, "来源会话已释放，请重新选择目录", null)
            return
        }
        val delivery = FlomoImportCopyDelivery(
            registry = registry,
            execute = { task -> submitCopy(task) },
            post = { task -> mainHandler.post { task() } },
        )
        delivery.run(
            session = session,
            releaseOnFailure = false,
            copy = {
                val root = createSnapshotDir(session.id)
                FlomoDirectoryCopier.copy(
                    ResolverTree(context, session.payload),
                    DocumentsContract.getTreeDocumentId(session.payload),
                    root,
                )
                root
            },
            publish = { root ->
                // 旧快照在新快照完整生成后才删，刷新失败时它仍然可读。
                registry.swapSnapshot(session, root)?.deleteRecursively()
            },
            onFailure = { error ->
                result.error(
                    FlomoImportErrors.codeFor(error),
                    error.message ?: "刷新来源目录失败",
                    null,
                )
            },
            onSuccess = { root ->
                result.success(
                    mapOf(
                        "sessionId" to session.id,
                        "localRootPath" to root.absolutePath,
                    ),
                )
            },
            onReleased = {
                result.error(
                    FlomoImportErrors.CODE_SESSION,
                    "来源会话已释放，请重新选择目录",
                    null,
                )
            },
        )
    }

    /** 释放会话暂存目录与持久授权。重复释放安全。 */
    fun releaseDirectory(sessionId: String?, result: MethodChannel.Result) {
        registry.release(sessionId)
        result.success(true)
    }

    /**
     * Activity 真正销毁（`isFinishing`）时调用。
     *
     * 规则和页面释放完全一致：复制/刷新还在跑就只登记，等任务结束再删；空闲
     * 会话立即清理。关闭之后不再接受新会话与新刷新请求。
     */
    fun dispose() {
        pendingPick?.let { pending ->
            pendingPick = null
            mainHandler.post {
                pending.error(
                    FlomoImportErrors.CODE_PICK,
                    "页面已关闭，目录选择被取消",
                    null,
                )
            }
        }
        registry.close()
        copyExecutor.shutdown()
    }

    /** 清理一个会话：快照目录、会话目录与持久授权。至多执行一次。 */
    private fun cleanupSession(session: FlomoSessionRegistry.Session<Uri>) {
        try {
            session.snapshot?.deleteRecursively()
            session.snapshot = null
            stagingRoot().resolve(session.id).deleteRecursively()
        } catch (e: Exception) {
            // 删除失败不影响页面，残留目录会在下次启动统一清理。
        }
        releasePermission(session.payload, persisted = true)
    }

    private fun submitCopy(task: () -> Unit): Boolean {
        if (registry.isClosed) {
            return false
        }
        return try {
            copyExecutor.execute(task)
            true
        } catch (_: RejectedExecutionException) {
            // 销毁后 executor 已 shutdown：任务排不上，直接按关闭处理。
            false
        }
    }

    private fun releasePermission(treeUri: Uri, persisted: Boolean) {
        if (!persisted) {
            return
        }
        try {
            context.contentResolver.releasePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 授权已被系统回收或提供方不支持持久授权，忽略。
        }
    }

    private fun stagingRoot(): File = File(context.filesDir, STAGING_DIR)

    /**
     * 新建一份快照目录。
     *
     * 每次都生成独立目录，刷新期间旧快照仍可读；目录必须落在本会话的暂存根下，
     * 越界直接报错，避免任何路径拼接把文件写到别处。
     */
    @Throws(IOException::class)
    private fun createSnapshotDir(sessionId: String): File {
        val root = stagingRoot()
        val sessionDir = File(root, sessionId)
        val snapshot = File(sessionDir, UUID.randomUUID().toString())
        if (!snapshot.mkdirs()) {
            throw IOException("无法创建暂存目录")
        }
        val canonicalRoot = root.canonicalPath
        val canonicalSnapshot = snapshot.canonicalPath
        val rootPrefix = if (canonicalRoot.endsWith(File.separator)) {
            canonicalRoot
        } else {
            canonicalRoot + File.separator
        }
        if (canonicalSnapshot != canonicalRoot && !canonicalSnapshot.startsWith(rootPrefix)) {
            throw IOException("暂存目录越界")
        }
        return snapshot
    }
}

/** 文档树的一层子项。 */
data class FlomoDocumentEntry(
    val documentId: String,
    val displayName: String,
    val isDirectory: Boolean,
)

/**
 * 目录读取入口。
 *
 * 抽成接口是为了让复制逻辑能在 JVM 单测里用假树跑：真机上的 SAF 行为无法在
 * 桌面测试里复现，但「保留相对目录、文件名不变、流式写入、失败清理」这些规则
 * 可以脱离 Android 验证。
 */
interface FlomoDocumentTree {
    fun listChildren(documentId: String): List<FlomoDocumentEntry>

    fun openInput(documentId: String): InputStream
}

/**
 * 把一棵文档树复制到本地目录，保留相对目录与原始文件名。
 *
 * 失败时删除本次未完成的目录，调用方不需要另外清理。
 */
object FlomoDirectoryCopier {
    private const val BUFFER = 64 * 1024
    private const val MAX_FILES = 5000
    private const val MAX_TOTAL_BYTES = 1024L * 1024L * 1024L // 1 GB
    private const val MIN_FREE_SPACE_RESERVE = 100L * 1024L * 1024L // 100 MB

    private class CopyState(
        val buffer: ByteArray = ByteArray(BUFFER),
        var fileCount: Int = 0,
        var writtenBytes: Long = 0L,
    )

    @Throws(IOException::class)
    fun copy(tree: FlomoDocumentTree, rootDocumentId: String, target: File) {
        if (!target.exists() && !target.mkdirs()) {
            throw IOException("无法创建目标目录")
        }
        val state = CopyState()
        try {
            copyDocument(tree, rootDocumentId, target, depth = 0, state = state, rootTarget = target)
        } catch (e: Exception) {
            target.deleteRecursively()
            throw e
        }
    }

    private fun copyDocument(
        tree: FlomoDocumentTree,
        documentId: String,
        target: File,
        depth: Int,
        state: CopyState,
        rootTarget: File,
    ) {
        if (depth > 32) {
            throw IOException("目录层级过深")
        }
        for (entry in tree.listChildren(documentId)) {
            val child = File(target, sanitize(entry.displayName))
            if (entry.isDirectory) {
                if (!child.exists() && !child.mkdirs()) {
                    throw IOException("无法创建目录：${entry.displayName}")
                }
                copyDocument(tree, entry.documentId, child, depth + 1, state, rootTarget)
            } else {
                state.fileCount += 1
                if (state.fileCount > MAX_FILES) {
                    throw IOException("来源目录文件数量超过上限（$MAX_FILES 个）")
                }
                if (rootTarget.usableSpace < MIN_FREE_SPACE_RESERVE) {
                    throw IOException("设备存储空间不足，无法复制导入目录")
                }
                child.parentFile?.mkdirs()
                tree.openInput(entry.documentId).use { input ->
                    child.outputStream().use { output ->
                        while (true) {
                            val read = input.read(state.buffer)
                            if (read < 0) {
                                break
                            }
                            output.write(state.buffer, 0, read)
                            state.writtenBytes += read
                            if (state.writtenBytes > MAX_TOTAL_BYTES) {
                                throw IOException("来源目录总大小超过上限（1 GB）")
                            }
                        }
                    }
                }
            }
        }
    }

    /**
     * 文件名只保留不能在路径里出现的字符之外的原始写法。
     *
     * 中文、空格、百分号、井号都原样保留（附件引用按原文件名解析）；只把路径
     * 分隔符和 `..` 这类会改变目录结构的写法换成下划线。
     */
    internal fun sanitize(rawName: String): String {
        val trimmed = rawName.trim()
        val base = if (trimmed.isEmpty()) "unnamed" else trimmed
        val cleaned = base
            .replace('/', '_')
            .replace('\\', '_')
            .replace("\u0000", "_")
        if (cleaned == "." || cleaned == "..") {
            return "_"
        }
        return cleaned
    }
}

/** 用 ContentResolver 读取一份已授权的文档树。 */
private class ResolverTree(
    private val context: Context,
    private val treeUri: Uri,
) : FlomoDocumentTree {
    override fun listChildren(documentId: String): List<FlomoDocumentEntry> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            documentId,
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )
        val entries = mutableListOf<FlomoDocumentEntry>()
        val cursor = context.contentResolver.query(childrenUri, projection, null, null, null)
            ?: throw IOException("无法读取文档目录")
        cursor.use {
            val idIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            if (idIndex < 0 || nameIndex < 0) {
                throw IOException("文档目录结构异常")
            }
            while (it.moveToNext()) {
                val childId = it.getString(idIndex) ?: continue
                val name = it.getString(nameIndex) ?: continue
                val mime = if (mimeIndex >= 0) it.getString(mimeIndex) else null
                entries.add(
                    FlomoDocumentEntry(
                        documentId = childId,
                        displayName = name,
                        isDirectory = mime == DocumentsContract.Document.MIME_TYPE_DIR,
                    ),
                )
            }
        }
        return entries
    }

    override fun openInput(documentId: String): InputStream {
        val uri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)
        return context.contentResolver.openInputStream(uri)
            ?: throw IOException("无法读取文档：$documentId")
    }
}
