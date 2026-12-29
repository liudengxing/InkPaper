package com.didichou.inkpaper

import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.atomic.AtomicReference

/**
 * 一次 Obsidian 目录选择的结果。
 *
 * 三种终态互斥，且每个平台回调只会收到其中一个：成功带新快照与计数；失败带
 * 错误码；会话在交付前被释放或 Activity 被销毁则走 [Released]。
 */
internal sealed class ObsidianVaultOutcome {
    class Success(
        val sessionId: String,
        val root: File,
        val report: ObsidianCopyReport,
        val persisted: Boolean,
    ) : ObsidianVaultOutcome()

    class Failure(val code: String, val message: String?) : ObsidianVaultOutcome()

    class Released(val sessionId: String) : ObsidianVaultOutcome()
}

/**
 * 一个会话持有的树句柄：URI 与它是否代表持久授权。
 *
 * `persisted = false` 的临时授权只在本次会话内有效，释放会话时不能去归还
 * 一个从未取得的持久授权。
 */
internal data class ObsidianTreeHandle(
    val uri: String,
    val persisted: Boolean,
)

/**
 * Obsidian 目录会话：选树、生成快照、刷新与释放。
 *
 * 不依赖 Android，只做三件事：记账、把复制放进后台、把结果回主线程。复制与
 * 交付的时序复用已验证的 [FlomoSessionRegistry] / [FlomoImportCopyDelivery]
 * （只调用、不修改它们的公开行为），因此下面这些已经踩过的坑同样被覆盖：
 * - 复制还在跑时页面释放或 Activity 销毁，只登记、等任务结束再删；
 * - 后台算完「未释放」到主线程真正交付之间又被释放，回调里再确认一次会话；
 * - 每个结果至多完成一次。
 *
 * 刷新比首次选择多一条约束：新快照完整生成后才替换旧快照，失败时保留旧来源，
 * 所以刷新走 `releaseOnFailure = false`。
 *
 * 同一棵文档树可以被多个会话同时使用（重复选同一个文件夹），持久授权按 URI
 * 计数：最后一个使用者清理时才归还，避免第一个会话释放后把仍在用的树抽走。
 */
internal class ObsidianVaultSessionFlow(
    private val stagingRoot: File,
    private val execute: (() -> Unit) -> Boolean,
    private val post: (() -> Unit) -> Unit,
    private val releaseTreePermission: (String) -> Unit = {},
) {
    private val registry = FlomoSessionRegistry<ObsidianTreeHandle> { session ->
        cleanup(session)
    }

    /** 每个 treeUri 当前的会话使用者数量，只在主线程与清理回调里读写。 */
    private val treeOwners = mutableMapOf<String, Int>()
    private val treeLock = Any()

    val isClosed: Boolean
        get() = registry.isClosed

    /**
     * 首次选择：注册会话并生成第一份快照。
     *
     * 返回会话 ID（已排上后台复制）或 null（Activity 已销毁、没建立会话）。
     */
    fun pick(
        treeUri: String,
        persisted: Boolean,
        produce: (File) -> ObsidianCopyReport,
        onOutcome: (ObsidianVaultOutcome) -> Unit,
    ): String? {
        if (registry.isClosed) {
            onOutcome(
                ObsidianVaultOutcome.Failure(
                    ObsidianImportErrors.CODE_SESSION,
                    "导入页已关闭，请重新进入",
                ),
            )
            return null
        }
        val session = registry.register(
            UUID.randomUUID().toString(),
            ObsidianTreeHandle(treeUri, persisted),
        )
        if (session == null) {
            onOutcome(
                ObsidianVaultOutcome.Failure(
                    ObsidianImportErrors.CODE_SESSION,
                    "导入页已关闭，请重新进入",
                ),
            )
            return null
        }
        acquireTree(treeUri, persisted)
        val queued = start(
            session = session,
            produce = produce,
            onOutcome = onOutcome,
            releaseOnFailure = true,
            persisted = persisted,
        )
        return if (queued) session.id else null
    }

    /**
     * 从同一个已授权树重新生成快照，成功后替换旧快照。
     *
     * 找不到会话（已释放或 Activity 已销毁）直接回会话失效，不新建目录顶替。
     */
    fun refresh(
        sessionId: String?,
        produce: (String, File) -> ObsidianCopyReport,
        onOutcome: (ObsidianVaultOutcome) -> Unit,
    ): Boolean {
        val session = registry.find(sessionId)
        if (session == null) {
            onOutcome(
                ObsidianVaultOutcome.Failure(
                    ObsidianImportErrors.CODE_SESSION,
                    "来源会话已释放，请重新选择目录",
                ),
            )
            return false
        }
        val queued = start(
            session = session,
            produce = { root -> produce(session.payload.uri, root) },
            onOutcome = onOutcome,
            releaseOnFailure = false,
            persisted = session.payload.persisted,
            onPublish = { root ->
                // 旧快照在新快照完整生成后才删，刷新失败时它仍然可读。
                registry.swapSnapshot(session, root)?.deleteRecursively()
            },
        )
        return queued
    }

    /** 页面释放：忙碌时只登记，等复制结束再删；重复释放安全。 */
    fun release(sessionId: String?): Boolean = registry.release(sessionId)

    /** Activity 真正销毁：不再接受新会话，在途任务结束后统一清理。 */
    fun close() {
        registry.close()
    }

    /** 该会话是否持有持久授权；刷新时用它决定新的回执里 persisted。 */
    fun persistedFor(sessionId: String?): Boolean =
        registry.find(sessionId)?.payload?.persisted == true

    /**
     * 选树后没能建立会话时的收尾：没有任何会话持有这棵树才归还持久授权。
     *
     * 临时授权（[persisted] = false）从未取得持久权限，直接跳过。
     */
    fun releaseUnadopted(treeUri: String, persisted: Boolean) {
        if (!persisted) {
            return
        }
        synchronized(treeLock) {
            if ((treeOwners[treeUri] ?: 0) > 0) {
                return
            }
        }
        releaseQuietly(treeUri)
    }

    private fun start(
        session: FlomoSessionRegistry.Session<ObsidianTreeHandle>,
        produce: (File) -> ObsidianCopyReport,
        onOutcome: (ObsidianVaultOutcome) -> Unit,
        releaseOnFailure: Boolean,
        persisted: Boolean,
        onPublish: (File) -> Unit = { root -> registry.attachSnapshot(session, root) },
    ): Boolean {
        // 复制在后台线程，结果在主线程读：用原子引用传递，避免只靠时序碰运气。
        val report = AtomicReference<ObsidianCopyReport>()
        val delivery = FlomoImportCopyDelivery(
            registry = registry,
            execute = execute,
            post = post,
        )
        return delivery.run(
            session = session,
            copy = {
                val root = createSnapshotDir(session.id)
                report.set(produce(root))
                root
            },
            publish = onPublish,
            onFailure = { error ->
                onOutcome(
                    ObsidianVaultOutcome.Failure(
                        ObsidianImportErrors.codeFor(error),
                        error.message,
                    ),
                )
            },
            onSuccess = { root ->
                onOutcome(
                    ObsidianVaultOutcome.Success(
                        sessionId = session.id,
                        root = root,
                        report = report.get() ?: ObsidianCopyReport.EMPTY,
                        persisted = persisted,
                    ),
                )
            },
            onReleased = { onOutcome(ObsidianVaultOutcome.Released(session.id)) },
            releaseOnFailure = releaseOnFailure,
        )
    }

    /** 清理一个会话：快照目录、会话目录与树授权，至多执行一次。 */
    private fun cleanup(session: FlomoSessionRegistry.Session<ObsidianTreeHandle>) {
        try {
            session.snapshot?.deleteRecursively()
            session.snapshot = null
            File(stagingRoot, session.id).deleteRecursively()
        } catch (_: Exception) {
            // 删除失败不影响页面，残留目录在下次启动统一清理。
        }
        if (releaseTreeOwner(session.payload.uri, session.payload.persisted)) {
            releaseQuietly(session.payload.uri)
        }
    }

    /** 只有持久授权才计入使用者数量，临时授权释放时不需要归还。 */
    private fun acquireTree(treeUri: String, persisted: Boolean) {
        if (!persisted) {
            return
        }
        synchronized(treeLock) {
            treeOwners[treeUri] = (treeOwners[treeUri] ?: 0) + 1
        }
    }

    /**
     * 一个会话结束使用这棵树；返回是否已经没有使用者。
     *
     * 临时授权没有计数，直接返回 false——即使另一个持久会话用着同一个 URI，
     * 也不该由它触发归还。
     */
    private fun releaseTreeOwner(treeUri: String, persisted: Boolean): Boolean {
        if (!persisted) {
            return false
        }
        return synchronized(treeLock) {
            val remaining = (treeOwners[treeUri] ?: 0) - 1
            if (remaining <= 0) {
                treeOwners.remove(treeUri)
                true
            } else {
                treeOwners[treeUri] = remaining
                false
            }
        }
    }

    private fun releaseQuietly(treeUri: String) {
        try {
            releaseTreePermission(treeUri)
        } catch (_: Exception) {
            // 授权已被系统回收或提供方不支持持久授权，忽略。
        }
    }

    /**
     * 新建一份快照目录。
     *
     * 每次刷新都用独立目录，旧快照在新快照完整生成前仍可读。目录必须落在本
     * 会话的暂存根下，越界直接报错。
     */
    @Throws(IOException::class)
    private fun createSnapshotDir(sessionId: String): File {
        val sessionDir = File(stagingRoot, sessionId)
        val snapshot = File(sessionDir, UUID.randomUUID().toString())
        if (!snapshot.mkdirs()) {
            throw IOException("无法创建 Obsidian 暂存目录")
        }
        val canonicalRoot = stagingRoot.canonicalPath
        val canonicalSnapshot = snapshot.canonicalPath
        val rootPrefix = if (canonicalRoot.endsWith(File.separator)) {
            canonicalRoot
        } else {
            canonicalRoot + File.separator
        }
        if (canonicalSnapshot != canonicalRoot && !canonicalSnapshot.startsWith(rootPrefix)) {
            throw IOException("Obsidian 暂存目录越界")
        }
        return snapshot
    }
}
