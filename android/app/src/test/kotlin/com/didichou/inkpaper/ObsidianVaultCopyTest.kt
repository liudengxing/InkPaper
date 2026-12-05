package com.didichou.inkpaper

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** 合成 vault：目录树与文件内容都由测试自己给，不碰真实 SAF。 */
private class FakeTree : ObsidianDocumentTree {
    val children = LinkedHashMap<String, MutableList<ObsidianDocumentEntry>>()
    val contents = LinkedHashMap<String, ByteArray>()
    var failOnDocument: String? = null

    fun dir(id: String, vararg entries: ObsidianDocumentEntry): FakeTree {
        children.getOrPut(id) { mutableListOf() }.addAll(entries)
        return this
    }

    fun file(id: String, name: String, text: String, size: Long = text.toByteArray().size.toLong()):
        ObsidianDocumentEntry {
        contents[id] = text.toByteArray()
        return ObsidianDocumentEntry(id, name, isDirectory = false, sizeBytes = size)
    }

    override fun listChildren(documentId: String): List<ObsidianDocumentEntry> =
        children[documentId] ?: emptyList()

    override fun openInput(documentId: String): InputStream {
        if (failOnDocument == documentId) {
            throw IOException("输入流中断：$documentId")
        }
        val bytes = contents[documentId] ?: throw IOException("缺少内容：$documentId")
        return ByteArrayInputStream(bytes)
    }
}

class ObsidianVaultCopyTest {
    private fun tempDir(): File = Files.createTempDirectory("obs-copy").toFile()

    @Test
    fun `nested vault keeps relative layout and counts by kind`() {
        val tree = FakeTree()
        val note = tree.file("n1", "日记.md", "# 日记\n正文")
        val image = tree.file("i1", "图 1.png", "png-bytes")
        tree.dir(
            "root",
            ObsidianDocumentEntry("d1", "日记", true),
            ObsidianDocumentEntry("d2", "assets", true),
        )
        tree.dir("d1", note)
        tree.dir("d2", image)

        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")
        val report = ObsidianVaultCopier.copy(tree, index, target, ObsidianCopyPolicy())

        assertEquals(1, report.noteCount)
        assertEquals(1, report.imageCount)
        assertEquals(0, report.skippedFiles)
        assertEquals(File(target, "日记/日记.md").readText(), "# 日记\n正文")
        assertEquals("png-bytes", File(target, "assets/图 1.png").readText())
    }

    @Test
    fun `chinese spaces percent hash and emoji names survive copying`() {
        val tree = FakeTree()
        val names = listOf(
            "中文 笔记.md",
            "100% 进度.md",
            "第1#章节.md",
            "表情 🙂.md",
        )
        tree.dir("root", *names.mapIndexed { i, n -> tree.file("n$i", n, "body-$i") }.toTypedArray())

        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")
        val report = ObsidianVaultCopier.copy(tree, index, target, ObsidianCopyPolicy())

        assertEquals(4, report.noteCount)
        names.forEachIndexed { i, name ->
            assertEquals("body-$i", File(target, name).readText())
        }
    }

    @Test
    fun `config trash git and plugin directories are skipped entirely`() {
        val tree = FakeTree()
        tree.dir(
            "root",
            ObsidianDocumentEntry("cfg", ".obsidian", true),
            ObsidianDocumentEntry("trash", ".trash", true),
            ObsidianDocumentEntry("git", ".git", true),
            ObsidianDocumentEntry("mods", "node_modules", true),
            ObsidianDocumentEntry("ok", "笔记", true),
        )
        tree.dir("cfg", tree.file("plugin", "main.js", "evil()"))
        tree.dir("trash", tree.file("t1", "旧笔记.md", "old"))
        tree.dir("git", tree.file("g1", "config", "[core]"))
        tree.dir("mods", tree.file("m1", "dep.js", "x"))
        tree.dir("ok", tree.file("n1", "正常.md", "keep"))

        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")
        val report = ObsidianVaultCopier.copy(tree, index, target, ObsidianCopyPolicy())

        assertEquals(1, report.noteCount)
        assertTrue(File(target, "笔记/正常.md").exists())
        assertFalse(File(target, ".obsidian").exists())
        assertFalse(File(target, ".trash").exists())
        assertFalse(File(target, ".git").exists())
        assertFalse(File(target, "node_modules").exists())
    }

    @Test
    fun `unsupported formats are counted not copied`() {
        val tree = FakeTree()
        tree.dir(
            "root",
            tree.file("n1", "笔记.md", "keep"),
            tree.file("c1", "画布.canvas", "{}"),
            tree.file("p1", "附件.pdf", "%PDF"),
            tree.file("a1", "录音.m4a", "audio"),
            ObsidianDocumentEntry("x", "无扩展名", false, 3),
            ObsidianDocumentEntry("h", ".DS_Store", false, 2),
        )

        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")
        val report = ObsidianVaultCopier.copy(tree, index, target, ObsidianCopyPolicy())

        assertEquals(1, report.noteCount)
        assertEquals(5, report.skippedFiles)
        assertEquals(listOf("笔记.md"), target.listFiles()!!.map { it.name })
    }

    @Test
    fun `file count limit fails instead of truncating the plan`() {
        val tree = FakeTree()
        tree.dir("root", *arrayOf("a", "b", "c").map { tree.file(it, "$it.md", "x") }.toTypedArray())

        val error = runCatching {
            ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy(maxFiles = 2))
        }.exceptionOrNull()

        assertTrue(error is ObsidianLimitException)
        assertEquals(ObsidianCopyLimit.files, (error as ObsidianLimitException).limit)
        assertEquals(ObsidianImportErrors.CODE_LIMIT, ObsidianImportErrors.codeFor(error))
    }

    @Test
    fun `total bytes limit and single file limit are enforced before writing`() {
        val tree = FakeTree()
        tree.dir(
            "root",
            tree.file("a", "a.md", "0123456789"),
            tree.file("b", "b.png", "0123456789"),
        )

        val totalError = runCatching {
            ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy(maxTotalBytes = 15))
        }.exceptionOrNull()
        assertTrue(totalError is ObsidianLimitException)
        assertEquals(ObsidianCopyLimit.bytes, (totalError as ObsidianLimitException).limit)

        val fileError = runCatching {
            ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy(maxFileBytes = 5))
        }.exceptionOrNull()
        assertTrue(fileError is ObsidianLimitException)
        assertEquals(ObsidianCopyLimit.fileBytes, (fileError as ObsidianLimitException).limit)
    }

    @Test
    fun `depth limit stops runaway nesting`() {
        val tree = FakeTree()
        tree.dir("root", ObsidianDocumentEntry("d1", "l1", true))
        tree.dir("d1", ObsidianDocumentEntry("d2", "l2", true))
        tree.dir("d2", ObsidianDocumentEntry("d3", "l3", true))
        tree.dir("d3", tree.file("n", "deep.md", "x"))

        val error = runCatching {
            ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy(maxDepth = 2))
        }.exceptionOrNull()

        assertTrue(error is ObsidianLimitException)
        assertEquals(ObsidianCopyLimit.depth, (error as ObsidianLimitException).limit)
    }

    @Test
    fun `duplicate sanitized paths are rejected instead of overwritten`() {
        val tree = FakeTree()
        tree.dir(
            "root",
            tree.file("a", "a/b.md", "one"),
            tree.file("b", "a_b.md", "two"),
        )

        val error = runCatching {
            ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        }.exceptionOrNull()

        // "a/b.md" 里的分隔符会被替换，与第二份文件落到同一路径，必须报错。
        assertTrue(error is ObsidianDuplicatePathException)
    }

    @Test
    fun `read failure leaves no partial snapshot`() {
        val tree = FakeTree()
        tree.dir(
            "root",
            tree.file("a", "a.md", "first"),
            tree.file("b", "b.md", "second"),
        )
        tree.failOnDocument = "b"
        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")

        val error = runCatching {
            ObsidianVaultCopier.copy(tree, index, target, ObsidianCopyPolicy())
        }.exceptionOrNull()

        assertTrue(error is IOException)
        assertFalse("失败后不能留下半份快照", target.exists())
        assertEquals(ObsidianImportErrors.CODE_READ, ObsidianImportErrors.codeFor(error!!))
    }

    @Test
    fun `disk space shortage is reported before writing beyond the reserve`() {
        val tree = FakeTree()
        tree.dir("root", tree.file("a", "a.md", "0123456789"))
        val index = ObsidianVaultIndexer.index(tree, "root", ObsidianCopyPolicy())
        val target = File(tempDir(), "snapshot")

        val error = runCatching {
            ObsidianVaultCopier.copy(
                tree = tree,
                index = index,
                target = target,
                policy = ObsidianCopyPolicy(reserveBytes = 32L * 1024 * 1024),
                freeSpace = { 10L * 1024 * 1024 },
            )
        }.exceptionOrNull()

        assertTrue(error is ObsidianDiskFullException)
        assertEquals(ObsidianImportErrors.CODE_DISK, ObsidianImportErrors.codeFor(error!!))
        assertFalse(target.exists())
    }

    @Test
    fun `security failure is classified as permission loss even when wrapped`() {
        val wrapped = IOException("读取失败", SecurityException("revoked"))

        assertEquals(ObsidianImportErrors.CODE_PERMISSION, ObsidianImportErrors.codeFor(wrapped))
        assertEquals(
            ObsidianImportErrors.CODE_READ,
            ObsidianImportErrors.codeFor(IOException("输入流中断")),
        )
        assertEquals(
            ObsidianImportErrors.CODE_DISK,
            ObsidianImportErrors.codeFor(IOException("write failed: ENOSPC")),
        )
    }

    @Test
    fun `sanitize only rewrites path separators and dot dot`() {
        assertEquals("a_b.md", sanitizeName("a/b.md"))
        assertEquals("_", sanitizeName(".."))
        assertEquals("unnamed", sanitizeName("   "))
        assertEquals("100% 完成#1.md", sanitizeName("100% 完成#1.md"))
    }
}
