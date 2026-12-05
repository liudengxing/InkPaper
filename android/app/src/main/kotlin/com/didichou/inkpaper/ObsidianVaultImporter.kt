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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Obsidian vault 的 Android 目录会话。
 *
 * 系统选择器给的是 SAF 文档树；把它转成普通路径再 `Directory.list` 在真机上读
 * 不到内容。这里用 [DocumentsContract] 逐层查询，把 Markdown 与本地图片流式
 * 复制到应用私有的 Obsidian 暂存根，Dart 侧拿到的就是一份普通目录。
 *
 * 通道 `com.didichou.inkpaper/obsidian_import` 独立于 flomo：
 * `pickVault` / `refreshVault` / `releaseVault`，错误码是 `OBS_*`。
 *
 * 职责边界：本类只管 Android 这一侧——选择器、持久授权、后台线程、主线程投递
 * 与暂存根位置；会话记账和交付时序在 [ObsidianVaultSessionFlow]，扫描与复制
 * 规则在 [ObsidianVaultIndexer] / [ObsidianVaultCopier]。
 */
class ObsidianVaultImporter(
    private val context: Context,
    private val mainHandler: Handler,
) {
    companion object {
        /** 选择 vault 目录的请求码，独立于备份保存（0x4950）与 flomo（0x4644）。 */
        const val REQUEST_PICK_VAULT = 0x4F42

        const val CHANNEL_NAME = "com.didichou.inkpaper/obsidian_import"

        /** 暂存根目录，位于应用私有 filesDir 下，不受系统清缓存影响。 */
        private const val STAGING_DIR = "obsidian_vault"
    }

    private val stagingRoot = File(context.filesDir, STAGING_DIR)

    private val policy = ObsidianCopyPolicy()

    private val copyExecutor: ExecutorService = Executors.newSingleThreadExecutor()

    /** 已成功取得持久授权的树，释放时只归还真正拿到的。 */
    private val persistedTrees = mutableSetOf<String>()

    private val flow = ObsidianVaultSessionFlow(
        stagingRoot = stagingRoot,
        execute = { task -> submitCopy(task) },
        post = { task -> mainHandler.post { task() } },
        releaseTreePermission = { treeUri -> releaseTreePermission(treeUri) },
    )

    private var pendingPick: MethodChannel.Result? = null

    init {
        // 进程启动时清掉上一次运行留下的 Obsidian 暂存目录：只作用于本功能
        // 自己的 obsidian_vault 根目录，不碰正式附件和用户 vault。
        try {
            stagingRoot.listFiles()?.forEach { it.deleteRecursively() }
        } catch (_: Exception) {
            // 清理失败不影响本次导入，残留目录在下次启动再清。
        }
    }

    /** 选择 vault 目录并生成快照。用户取消返回 null。 */
    fun pickVault(activity: Activity, result: MethodChannel.Result) {
        if (flow.isClosed) {
            result.error(
                ObsidianImportErrors.CODE_SESSION,
                "导入页已关闭，请重新进入",
                null,
            )
            return
        }
        if (pendingPick != null) {
            result.error(
                ObsidianImportErrors.CODE_BUSY,
                "目录选择尚未结束",
                null,
            )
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
            activity.startActivityForResult(treeSelected, REQUEST_PICK_VAULT)
        } catch (e: Exception) {
            pendingPick = null
            result.error(
                ObsidianImportErrors.CODE_PICK,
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
        val persisted = takePersistablePermission(treeUri, data.flags)
        val sessionId = flow.pick(
            treeUri = treeUri.toString(),
            persisted = persisted,
            produce = { target -> copyVault(treeUri, target) },
        ) { outcome -> deliver(pending, outcome) }
        if (sessionId == null) {
            // Activity 已销毁或任务排不上：不留授权，也不留会话。
            releasePermission(treeUri)
        }
    }

    /** 从同一个已授权树重新生成快照，成功后替换旧快照。 */
    fun refreshVault(sessionId: String?, result: MethodChannel.Result) {
        flow.refresh(
            sessionId = sessionId,
            persisted = persistedTrees.isNotEmpty(),
            produce = { treeUri, target -> copyVault(Uri.parse(treeUri), target) },
        ) { outcome -> deliver(result, outcome) }
    }

    /** 释放会话暂存目录与持久授权。重复释放安全。 */
    fun releaseVault(sessionId: String?, result: MethodChannel.Result) {
        flow.release(sessionId)
        result.success(true)
    }

    /**
     * Activity 真正销毁（`isFinishing`）时调用。
     *
     * 规则和页面释放一致：复制或刷新还在跑就只登记，等任务结束再删；空闲会话
     * 立即清理。关闭之后不再接受新会话与新刷新请求。
     */
    fun dispose() {
        pendingPick?.let { pending ->
            pendingPick = null
            mainHandler.post {
                pending.error(
                    ObsidianImportErrors.CODE_PICK,
                    "页面已关闭，目录选择被取消",
                    null,
                )
            }
        }
        flow.close()
        copyExecutor.shutdown()
    }

    /** 扫描并复制一棵文档树；失败由调用方按错误码分类。 */
    private fun copyVault(treeUri: Uri, target: File): ObsidianCopyReport {
        val tree = ObsidianResolverTree(context, treeUri)
        val rootDocumentId = DocumentsContract.getTreeDocumentId(treeUri)
        val index = ObsidianVaultIndexer.index(tree, rootDocumentId, policy)
        return ObsidianVaultCopier.copy(
            tree = tree,
            index = index,
            target = target,
            policy = policy,
            freeSpace = { stagingRoot.usableSpace },
        )
    }

    private fun deliver(result: MethodChannel.Result, outcome: ObsidianVaultOutcome) {
        when (outcome) {
            is ObsidianVaultOutcome.Success -> result.success(
                mapOf(
                    "sessionId" to outcome.sessionId,
                    "localRootPath" to outcome.root.absolutePath,
                    "persisted" to outcome.persisted,
                    "scannedNotes" to outcome.report.noteCount,
                    "scannedImages" to outcome.report.imageCount,
                    "skippedFiles" to outcome.report.skippedFiles,
                    "copiedBytes" to outcome.report.copiedBytes,
                ),
            )

            is ObsidianVaultOutcome.Failure -> result.error(
                outcome.code,
                outcome.message ?: "读取 Obsidian 目录失败",
                null,
            )

            is ObsidianVaultOutcome.Released -> result.error(
                ObsidianImportErrors.CODE_SESSION,
                "来源会话已释放，请重新选择目录",
                null,
            )
        }
    }

    private fun submitCopy(task: () -> Unit): Boolean {
        if (flow.isClosed) {
            return false
        }
        return try {
            copyExecutor.execute(task)
            true
        } catch (_: RejectedExecutionException) {
            // 销毁后 executor 已 shutdown：任务排不上，按关闭处理。
            false
        }
    }

    /**
     * 取得持久授权。
     *
     * 个别提供方（例如部分第三方网盘或临时授权）不允许持久授权，此时本次复制
     * 仍然可用，只是刷新或重新进入页面后需要重新选择目录，所以不走错误分支。
     */
    private fun takePersistablePermission(treeUri: Uri, flags: Int): Boolean {
        val readFlag = flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
        if (readFlag == 0) {
            return false
        }
        return try {
            context.contentResolver.takePersistableUriPermission(treeUri, readFlag)
            persistedTrees.add(treeUri.toString())
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun releaseTreePermission(treeUri: String) {
        if (!persistedTrees.remove(treeUri)) {
            return
        }
        releasePermission(Uri.parse(treeUri))
    }

    private fun releasePermission(treeUri: Uri) {
        try {
            context.contentResolver.releasePersistableUriPermission(
                treeUri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 授权已被系统回收或提供方不支持持久授权，忽略。
        }
    }
}

/** 用 ContentResolver 读取一份已授权的文档树。 */
private class ObsidianResolverTree(
    private val context: Context,
    private val treeUri: Uri,
) : ObsidianDocumentTree {
    override fun listChildren(documentId: String): List<ObsidianDocumentEntry> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            documentId,
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )
        val entries = mutableListOf<ObsidianDocumentEntry>()
        val cursor = context.contentResolver.query(childrenUri, projection, null, null, null)
            ?: throw IOException("无法读取 Obsidian 文档目录")
        cursor.use {
            val idIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val sizeIndex = it.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            if (idIndex < 0 || nameIndex < 0) {
                throw IOException("Obsidian 文档目录结构异常")
            }
            while (it.moveToNext()) {
                val childId = it.getString(idIndex) ?: continue
                val name = it.getString(nameIndex) ?: continue
                val mime = if (mimeIndex >= 0) it.getString(mimeIndex) else null
                val size = if (sizeIndex >= 0 && !it.isNull(sizeIndex)) {
                    it.getLong(sizeIndex)
                } else {
                    0L
                }
                entries.add(
                    ObsidianDocumentEntry(
                        documentId = childId,
                        displayName = name,
                        isDirectory = mime == DocumentsContract.Document.MIME_TYPE_DIR,
                        sizeBytes = size.coerceAtLeast(0L),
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
