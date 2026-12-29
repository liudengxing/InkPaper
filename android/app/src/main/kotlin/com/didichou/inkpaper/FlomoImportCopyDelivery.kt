package com.didichou.inkpaper

import java.io.File

/**
 * 一次复制任务的结果交付。
 *
 * 复制在后台线程完成，而通道结果必须回主线程。这两段之间可能夹进页面释放或
 * Activity 销毁：后台算好的「是否已释放」到主线程真正执行时可能已经过期——
 * 会话已被删除，排队的回调却还拿着当时的判断，于是把已删除的快照路径交回去。
 *
 * 因此所有交付判断都放在主线程回调里做：回调与 `releaseDirectory` / `dispose`
 * 同属主线程串行队列，进入回调后再确认一次会话是否仍在账本里，就不会有「检查
 * 完又被释放」的窗口。已失效时只回 [FlomoImportErrors.CODE_SESSION]。
 *
 * [execute] 是后台执行入口（生产环境是单线程 executor），[post] 是主线程投递；
 * 两者注入是为了在 JVM 单测里能暂停结果交付、插入释放动作再放行。
 */
internal class FlomoImportCopyDelivery<T>(
    private val registry: FlomoSessionRegistry<T>,
    private val execute: (() -> Unit) -> Boolean,
    private val post: (() -> Unit) -> Unit,
) {
    /**
     * 执行复制并交付结果，返回任务是否排上了后台执行。
     *
     * [copy] 在后台生成快照，[publish] 在复制成功后（仍是后台线程）把快照登记到
     * 会话；任一步抛错都按失败交付。新选择失败时释放会话；刷新失败时保留旧快照，
     * 由复制器清理未完成的新快照。
     */
    fun run(
        session: FlomoSessionRegistry.Session<T>,
        copy: () -> File,
        publish: (File) -> Unit,
        onFailure: (Throwable) -> Unit,
        onSuccess: (File) -> Unit,
        onReleased: () -> Unit,
        releaseOnFailure: Boolean = true,
    ): Boolean {
        registry.beginOp(session)
        val queued = execute {
            var failure: Throwable? = null
            var root: File? = null
            try {
                val created = copy()
                publish(created)
                root = created
            } catch (e: Throwable) {
                failure = e
            }

            val error = failure
            if (error != null && releaseOnFailure) {
                // 失败不留半份快照：当场登记释放，endOp 收尾时统一删除。
                registry.release(session.id)
            }
            val cleaned = registry.endOp(session)
            val delivered = root
            post {
                when {
                    error != null -> onFailure(error)
                    cleaned || delivered == null -> onReleased()
                    // 排队的这段时间里可能已经释放或销毁：回调与 release/close
                    // 同在主线程序列，进入回调后再确认一次就没有「检查完又被
                    // 释放」的窗口，此时交付的快照一定还活着。
                    !registry.isLive(session) -> onReleased()
                    else -> onSuccess(delivered)
                }
            }
        }
        if (!queued) {
            registry.endOp(session)
            registry.release(session.id)
            onReleased()
        }
        return queued
    }
}
