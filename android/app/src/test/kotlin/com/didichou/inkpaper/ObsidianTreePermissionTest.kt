package com.didichou.inkpaper

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 同一棵 SAF 文档树被多个会话共用时的授权所有权。
 *
 * 真机上用户可以反复选同一个文件夹，每次 `pick` 都拿到同一个 treeUri，却各自
 * 是一个会话。持久授权只能按 URI 归还：第一个会话释放时树还在被第二个用着，
 * 这时 releaseTreePermission 必须一次都不发生。
 *
 * 执行队列与主线程投递都由测试控制，可以摆出「复制结束 → 结果排队 → 释放」的
 * 窗口，而不用真机。
 */
class ObsidianTreePermissionTest {
    private class Harness {
        val staging: File = Files.createTempDirectory("obs-tree").toFile()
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

        fun pick(
            uri: String,
            persisted: Boolean = true,
            outcomes: MutableList<ObsidianVaultOutcome>,
        ): String? = flow.pick(uri, persisted, { root -> noteProducer(root) }) {
            outcomes.add(it)
        }
    }

    @Test
    fun `two sessions on the same tree release permission only after the last one`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val first = harness.pick("content://sam", outcomes = outcomes)
        val second = harness.pick("content://sam", outcomes = outcomes)
        assertNotNull(first)
        assertNotNull(second)
        harness.runBackground()
        harness.runMain()
        assertEquals(2, outcomes.size)
        assertTrue(outcomes.all { it is ObsidianVaultOutcome.Success })

        harness.flow.release(first)
        assertTrue(
            "第二个会话仍在用同一棵树，不能归还授权: ${harness.releasedTrees}",
            harness.releasedTrees.isEmpty(),
        )

        harness.flow.release(second)
        assertEquals(listOf("content://sam"), harness.releasedTrees)
    }

    @Test
    fun `releasing the older session leaves the newer one able to refresh`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        val first = harness.pick("content://sam", outcomes = outcomes)
        val second = harness.pick("content://sam", outcomes = outcomes)
        harness.runBackground()
        harness.runMain()
        val firstSnapshot = outcomes[0] as ObsidianVaultOutcome.Success
        outcomes.clear()

        harness.flow.release(first)
        assertFalse(firstSnapshot.root.exists())
        assertTrue(harness.releasedTrees.isEmpty())

        val queued = harness.flow.refresh(second, { _, target -> noteProducer(target) }) {
            outcomes.add(it)
        }
        assertTrue(queued)
        harness.runBackground()
        harness.runMain()

        val refreshed = outcomes.single() as ObsidianVaultOutcome.Success
        assertEquals(second, refreshed.sessionId)
        assertTrue("刷新成功仍应声明持久授权", refreshed.persisted)
        assertTrue(refreshed.root.exists())
        assertTrue("刷新不能顺手归还仍在用的授权", harness.releasedTrees.isEmpty())
    }

    @Test
    fun `temporary grant is never released`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.pick("content://tmp", persisted = false, outcomes = outcomes)
        harness.runBackground()
        harness.runMain()
        val success = outcomes.single() as ObsidianVaultOutcome.Success
        assertFalse(success.persisted)

        harness.flow.release(id)
        assertFalse(success.root.exists())
        assertTrue("没取得持久授权就不能归还: ${harness.releasedTrees}", harness.releasedTrees.isEmpty())
    }

    @Test
    fun `closing the flow with two sessions on one tree releases once`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        harness.pick("content://sam", outcomes = outcomes)
        harness.pick("content://sam", outcomes = outcomes)

        harness.flow.close()
        // 两个复制都还在后台，关闭只登记。
        assertTrue(harness.releasedTrees.isEmpty())

        harness.runBackground()
        harness.runMain()

        assertEquals(listOf("content://sam"), harness.releasedTrees)
    }

    @Test
    fun `rejected pick releases its grant exactly once`() {
        val harness = Harness()
        harness.acceptsTasks = false
        val outcomes = mutableListOf<ObsidianVaultOutcome>()

        val id = harness.pick("content://sam", outcomes = outcomes)

        assertNull(id)
        // 会话已经建立又收尾：Importer 看到 Released 后不得再调用 releaseUnadopted。
        assertTrue(outcomes.single() is ObsidianVaultOutcome.Released)
        assertEquals(listOf("content://sam"), harness.releasedTrees)
    }

    @Test
    fun `unadopted cleanup releases a grant no session owns`() {
        val harness = Harness()
        harness.flow.releaseUnadopted("content://sam", persisted = true)
        assertEquals(listOf("content://sam"), harness.releasedTrees)
        harness.flow.releaseUnadopted("content://tmp", persisted = false)
        assertEquals(listOf("content://sam"), harness.releasedTrees)
    }

    @Test
    fun `unadopted cleanup keeps a tree that another session is using`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        harness.pick("content://sam", outcomes = outcomes)

        // 另一棵树的授权被取得但没建立会话，可以安全归还。
        harness.flow.releaseUnadopted("content://other", persisted = true)

        assertEquals(listOf("content://other"), harness.releasedTrees)
        harness.flow.releaseUnadopted("content://sam", persisted = true)
        assertEquals("已有会话持有的树不能被无主清理归还", listOf("content://other"), harness.releasedTrees)
    }

    @Test
    fun `releasing an unknown session never touches permissions`() {
        val harness = Harness()
        harness.flow.release("missing-session")
        assertTrue(harness.releasedTrees.isEmpty())
    }

    @Test
    fun `persistedFor reports the session's own grant`() {
        val harness = Harness()
        val outcomes = mutableListOf<ObsidianVaultOutcome>()
        val persisted = harness.pick("content://sam", outcomes = outcomes)
        val temporary = harness.pick("content://tmp", persisted = false, outcomes = outcomes)

        assertTrue(harness.flow.persistedFor(persisted))
        assertFalse(harness.flow.persistedFor(temporary))
        assertFalse(harness.flow.persistedFor("missing-session"))
    }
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
