package com.didichou.inkpaper

import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 目录会话的时序回归：执行队列与主线程投递都由测试控制，可以精确摆出
 * 「复制结束 → 结果排队 → 释放/销毁 → 放行交付」这种真机上很难稳定触发的窗口。
 */
class ObsidianVaultSessionFlowTest {
    private class Harness {
        val staging: File = Files.createTempDirectory("obs-flow").toFile()
        private val tasks = ArrayDeque<() -> Unit>()
        private val posted = ArrayDeque<() -> Unit>()
        val releasedTrees = mutableListOf<String>()
        var acceptsTasks = true

        val flow = ObsidianVaultSessionFlow(
            stagingRoot = staging,
            execute = { task ->
                if (acceptsTasks) {
                    tasks.addLast(task)
                    true
                } else {
                    false
                }
            },
            post = { task -> posted.addLast(task) },
            releaseTreePermission = { uri -> releasedTrees.add(uri) },
        )

        fun runBackground() {
            while (tasks.isNotEmpty()) {
                tasks.removeFirst().invoke()
            }
        }

        fun runMain() {
            while (posted.isNotEmpty()) {
                posted.removeFirst().invoke()
            }
        }

        fun pendingMainCount(): Int = posted.size
    }

    private fun noteProducer(root: File): ObsidianCopyReport {
        File(root, "笔记.md").writeText("# 笔记")
        return ObsidianCopyReport(
            noteCount = 1,
            imageCount = 0,
            skippedFiles = 0,
            copiedBytes = 8,
        )
    }

    private fun failingProducer(root: File): ObsidianCopyReport {
        File(root, "半份.md").writeText("partial")
        root.deleteRecursively()
        throw IOException("读取来源目录失败")
    }

    @Test
    fun `pick delivers snapshot and counts once`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.flow.pick("content://vault", true, ::noteProducer) { outcomes.add(it) }
        assertNotNull(id)
        harness.runBackground()
        assertEquals("交付要等主线程", 0, outcomes.size)
        harness.runMain()

        val success = outcomes.single() as ObsidianVaultOutcome.Success
        assertEquals(id, success.sessionId)
        assertTrue(success.persisted)
        assertEquals(1, success.report.noteCount)
        assertTrue(File(success.root, "笔记.md").exists())

        harness.flow.release(id)
        assertFalse("释放后快照必须删掉", success.root.exists())
        assertEquals(listOf("content://vault"), harness.releasedTrees)
    }

    @Test
    fun `release during copy defers cleanup and reports released`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        var root: File? = null

        val id = harness.flow.pick("content://vault", true, { target ->
            root = target
            noteProducer(target)
        }) { outcomes.add(it) }

        // 复制还没跑，页面先退出：只登记，不能当场删掉任务要写的目录。
        harness.flow.release(id)
        assertTrue("复制未结束时不得清理", harness.releasedTrees.isEmpty())
        assertEquals(0, outcomes.size)

        harness.runBackground()
        assertTrue("任务收尾才清理", harness.releasedTrees.size == 1)
        assertEquals("清理后仍要回一个终态", 0, outcomes.size)

        harness.runMain()
        assertTrue(outcomes.single() is ObsidianVaultOutcome.Released)
        assertFalse("任务结束后才清理", root!!.exists())
    }

    @Test
    fun `late delivery after release reports session instead of a deleted path`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        var root: File? = null

        val id = harness.flow.pick("content://vault", true, { target ->
            root = target
            noteProducer(target)
        }) { outcomes.add(it) }

        // 复制结束、结果已排进主线程队列，但还没执行。
        harness.runBackground()
        assertEquals(1, harness.pendingMainCount())
        assertTrue(root!!.exists())

        // 主线程先处理释放：空闲会话立刻被清掉。
        harness.flow.release(id)
        assertFalse(root!!.exists())

        harness.runMain()
        val outcome = outcomes.single()
        assertTrue("不能交付已删除的快照", outcome is ObsidianVaultOutcome.Released)
        assertFalse(root!!.exists())
    }

    @Test
    fun `activity close during copy also defers cleanup`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        var root: File? = null

        harness.flow.pick("content://vault", true, { target ->
            root = target
            noteProducer(target)
        }) { outcomes.add(it) }

        harness.flow.close()
        assertTrue(harness.flow.isClosed)

        harness.runBackground()
        harness.runMain()

        assertTrue(outcomes.single() is ObsidianVaultOutcome.Released)
        assertFalse(root!!.exists())
    }

    @Test
    fun `refresh failure keeps the previous snapshot readable`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.flow.pick("content://vault", true, ::noteProducer) { outcomes.add(it) }
        harness.runBackground()
        harness.runMain()
        val first = outcomes.single() as ObsidianVaultOutcome.Success
        outcomes.clear()

        val queued = harness.flow.refresh(id, true, { _, target -> failingProducer(target) }) {
            outcomes.add(it)
        }
        assertTrue(queued)
        harness.runBackground()
        harness.runMain()

        val failure = outcomes.single() as ObsidianVaultOutcome.Failure
        assertEquals(ObsidianImportErrors.CODE_READ, failure.code)
        assertTrue("刷新失败要保留旧快照", first.root.exists())
        assertTrue(File(first.root, "笔记.md").exists())
        assertTrue(harness.releasedTrees.isEmpty())

        // 旧来源仍可用：再刷新一次可以成功替换。
        outcomes.clear()
        harness.flow.refresh(id, true, { _, target -> noteProducer(target) }) {
            outcomes.add(it)
        }
        harness.runBackground()
        harness.runMain()
        val second = outcomes.single() as ObsidianVaultOutcome.Success
        assertTrue(second.root.exists())
        assertFalse("新快照完整后才删旧目录", first.root.exists())
    }

    @Test
    fun `refresh after release reports session and queues nothing`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.flow.pick("content://vault", true, ::noteProducer) { outcomes.add(it) }
        harness.runBackground()
        harness.runMain()
        outcomes.clear()
        harness.flow.release(id)

        val queued = harness.flow.refresh(id, true, { _, target -> noteProducer(target) }) {
            outcomes.add(it)
        }

        assertFalse(queued)
        val failure = outcomes.single() as ObsidianVaultOutcome.Failure
        assertEquals(ObsidianImportErrors.CODE_SESSION, failure.code)
    }

    @Test
    fun `permission loss during copy maps to permission code`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        harness.flow.pick("content://vault", true, { _ ->
            throw SecurityException("permission revoked")
        }) { outcomes.add(it) }
        harness.runBackground()
        harness.runMain()

        val failure = outcomes.single() as ObsidianVaultOutcome.Failure
        assertEquals(ObsidianImportErrors.CODE_PERMISSION, failure.code)
        assertEquals(1, harness.releasedTrees.size)
    }

    @Test
    fun `rejected background task releases the session without delivering a path`() {
        val harness = Harness()
        harness.acceptsTasks = false
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.flow.pick("content://vault", true, ::noteProducer) { outcomes.add(it) }

        assertNull("任务没排上就不该返回会话", id)
        assertTrue(outcomes.single() is ObsidianVaultOutcome.Released)
        assertEquals(1, harness.releasedTrees.size)
    }

    @Test
    fun `closed flow rejects new picks`() {
        val harness = Harness()
        harness.flow.close()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.flow.pick("content://vault", true, ::noteProducer) { outcomes.add(it) }

        assertNull(id)
        val failure = outcomes.single() as ObsidianVaultOutcome.Failure
        assertEquals(ObsidianImportErrors.CODE_SESSION, failure.code)
    }
}
