package com.didichou.inkpaper

import java.io.File
import java.io.IOException
import java.io.InputStream

/**
 * Obsidian vault 的扫描、限额与流式复制。
 *
 * 这一层不碰 Android：文档树通过 [ObsidianDocumentTree] 注入，磁盘余量通过回调
 * 注入，所以「保留相对目录、跳过配置目录、超限报错、失败清理」都能在 JVM 单测里
 * 复现。真机上的 SAF 查询与读取在 [ObsidianVaultImporter] 里接。
 *
 * 两条硬规则贯穿全文件：
 * 1. 只复制 Markdown 与本地图片，配置、插件、回收站目录整棵跳过；
 * 2. 数量、层级、单文件字节、总字节任何一项越界都抛异常，绝不静默截断后
 *    当成完整清单交出去。
 */

/** 允许复制的文件类别。 */
internal enum class ObsidianFileKind {
    markdown,
    image,
}

/** 文档树的一层子项，字段与 `DocumentsContract.Document` 对齐。 */
internal data class ObsidianDocumentEntry(
    val documentId: String,
    val displayName: String,
    val isDirectory: Boolean,
    val sizeBytes: Long = 0L,
)

/** 读取一棵已授权文档树。抽成接口是为了让复制规则能在 JVM 单测里跑。 */
internal interface ObsidianDocumentTree {
    fun listChildren(documentId: String): List<ObsidianDocumentEntry>

    fun openInput(documentId: String): InputStream
}

/** 触发限额的类别，页面按类别解释是哪一类上限。 */
internal enum class ObsidianCopyLimit {
    files,
    depth,
    bytes,
    fileBytes,
}

/** 扫描或复制超过预算。 */
internal class ObsidianLimitException(
    val limit: ObsidianCopyLimit,
    message: String,
) : IOException(message)

/** 目标磁盘余量不足。 */
internal class ObsidianDiskFullException(message: String) : IOException(message)

/** 同一份快照里两个文件落成同一路径，不能静默覆盖。 */
internal class ObsidianDuplicatePathException(val path: String) :
    IOException("来源目录存在重复路径：$path")

/**
 * 扫描与复制预算。
 *
 * 默认值面向个人 vault：几千份笔记、几百兆图片，够用且能在手机上留出余量。
 * 具体数值由原生统一给出，页面只展示原生返回的数量，不自行估算。
 */
internal data class ObsidianCopyPolicy(
    val maxFiles: Int = 4_000,
    val maxDepth: Int = 32,
    val maxTotalBytes: Long = 256L * 1024 * 1024,
    val maxFileBytes: Long = 32L * 1024 * 1024,
    val reserveBytes: Long = 32L * 1024 * 1024,
) {
    /**
     * 目录是否整棵跳过。
     *
     * `.obsidian`、`.trash`、`.git` 这类以点开头的是配置、回收站和版本库；
     * `node_modules` 是插件依赖，都不该进快照。
     */
    fun skipsDirectory(rawName: String): Boolean {
        val name = rawName.trim()
        if (name.isEmpty()) {
            return true
        }
        if (name.startsWith(".")) {
            return true
        }
        return name.equals("node_modules", ignoreCase = true)
    }

    /** 文件类别；不支持的格式返回 null，由调用方计为忽略。 */
    fun kindOf(rawName: String): ObsidianFileKind? {
        val name = rawName.trim()
        if (name.isEmpty() || name.startsWith(".")) {
            return null
        }
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) {
            return null
        }
        return when (name.substring(dot + 1).lowercase()) {
            "md" -> ObsidianFileKind.markdown
            in IMAGE_EXTENSIONS -> ObsidianFileKind.image
            else -> null
        }
    }

    private companion object {
        val IMAGE_EXTENSIONS = setOf(
            "png",
            "jpg",
            "jpeg",
            "gif",
            "webp",
            "bmp",
            "svg",
            "avif",
            "heic",
            "heif",
            "tif",
            "tiff",
        )
    }
}

/** 索引里的一份待复制文件。 */
internal data class ObsidianIndexedFile(
    val documentId: String,
    val relativePath: String,
    val kind: ObsidianFileKind,
    val sizeBytes: Long,
)

/** 扫描结果：复制清单与忽略计数。 */
internal class ObsidianVaultIndex(
    val files: List<ObsidianIndexedFile>,
    val skippedFiles: Int,
    val skippedDirectories: Int,
    val declaredBytes: Long,
) {
    val noteCount: Int
        get() = files.count { it.kind == ObsidianFileKind.markdown }

    val imageCount: Int
        get() = files.count { it.kind == ObsidianFileKind.image }
}

/** 复制结果，回给 Dart 用于准备状态与预览计数。 */
internal class ObsidianCopyReport(
    val noteCount: Int,
    val imageCount: Int,
    val skippedFiles: Int,
    val copiedBytes: Long,
) {
    val fileCount: Int
        get() = noteCount + imageCount

    companion object {
        val EMPTY = ObsidianCopyReport(
            noteCount = 0,
            imageCount = 0,
            skippedFiles = 0,
            copiedBytes = 0,
        )
    }
}

/**
 * 递归扫描文档树，产出复制清单。
 *
 * 先扫后复制：数量与字节在真正写盘前就能报出来，超限时不会先在手机上写半份
 * 快照。扫描本身也按同一套预算约束，避免把一棵异常大的树全列进内存。
 */
internal object ObsidianVaultIndexer {
    fun index(
        tree: ObsidianDocumentTree,
        rootDocumentId: String,
        policy: ObsidianCopyPolicy,
    ): ObsidianVaultIndex {
        val files = mutableListOf<ObsidianIndexedFile>()
        val seenPaths = HashSet<String>()
        var skippedFiles = 0
        var skippedDirectories = 0
        var declaredBytes = 0L

        fun walk(documentId: String, prefix: String, depth: Int) {
            if (depth > policy.maxDepth) {
                throw ObsidianLimitException(
                    ObsidianCopyLimit.depth,
                    "来源目录层级超过上限（${policy.maxDepth} 层）",
                )
            }
            for (entry in tree.listChildren(documentId)) {
                if (entry.isDirectory) {
                    if (policy.skipsDirectory(entry.displayName)) {
                        skippedDirectories += 1
                        continue
                    }
                    val name = sanitizeName(entry.displayName)
                    val childPrefix = if (prefix.isEmpty()) name else "$prefix/$name"
                    walk(entry.documentId, childPrefix, depth + 1)
                    continue
                }
                val kind = policy.kindOf(entry.displayName)
                if (kind == null) {
                    skippedFiles += 1
                    continue
                }
                val name = sanitizeName(entry.displayName)
                val relativePath = if (prefix.isEmpty()) name else "$prefix/$name"
                if (!seenPaths.add(relativePath)) {
                    throw ObsidianDuplicatePathException(relativePath)
                }
                if (entry.sizeBytes > policy.maxFileBytes) {
                    throw ObsidianLimitException(
                        ObsidianCopyLimit.fileBytes,
                        "单个文件超过上限：$relativePath",
                    )
                }
                declaredBytes += entry.sizeBytes.coerceAtLeast(0L)
                if (declaredBytes > policy.maxTotalBytes) {
                    throw ObsidianLimitException(
                        ObsidianCopyLimit.bytes,
                        "来源目录总大小超过上限（${policy.maxTotalBytes / (1024 * 1024)} MB）",
                    )
                }
                files.add(
                    ObsidianIndexedFile(
                        documentId = entry.documentId,
                        relativePath = relativePath,
                        kind = kind,
                        sizeBytes = entry.sizeBytes.coerceAtLeast(0L),
                    ),
                )
                if (files.size > policy.maxFiles) {
                    throw ObsidianLimitException(
                        ObsidianCopyLimit.files,
                        "来源文件数量超过上限（${policy.maxFiles} 个）",
                    )
                }
            }
        }

        walk(rootDocumentId, prefix = "", depth = 0)
        return ObsidianVaultIndex(
            files = files,
            skippedFiles = skippedFiles,
            skippedDirectories = skippedDirectories,
            declaredBytes = declaredBytes,
        )
    }
}

/**
 * 只替换会破坏目录结构的字符，中文、空格、百分号、井号与 emoji 原样保留。
 *
 * 附件与双链都按原文件名解析，这里改名字就会让引用失效。
 */
internal fun sanitizeName(rawName: String): String {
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

/**
 * 把索引里的文件流式复制到私有暂存目录。
 *
 * 目标路径必须落在 [target] 之内；任何一步失败都删除整份快照，调用方不需要
 * 另外清理。复制过程中实际写入的字节数会再核一次总预算，防止文档提供方给出的
 * 大小不可信时把磁盘写满。
 */
internal object ObsidianVaultCopier {
    private const val BUFFER_SIZE = 64 * 1024

    @Throws(IOException::class)
    fun copy(
        tree: ObsidianDocumentTree,
        index: ObsidianVaultIndex,
        target: File,
        policy: ObsidianCopyPolicy,
        freeSpace: () -> Long = { target.usableSpace },
    ): ObsidianCopyReport {
        if (!target.exists() && !target.mkdirs()) {
            throw IOException("无法创建 Obsidian 暂存目录")
        }
        val canonicalRoot = target.canonicalFile
        val canonicalRootPath = canonicalRoot.canonicalPath
        val canonicalRootPrefix = if (canonicalRootPath.endsWith(File.separator)) {
            canonicalRootPath
        } else {
            canonicalRootPath + File.separator
        }
        val buffer = ByteArray(BUFFER_SIZE)
        var writtenBytes = 0L
        try {
            for (file in index.files) {
                val destination = File(canonicalRoot, file.relativePath)
                val destCanonicalPath = destination.canonicalPath
                if (destCanonicalPath != canonicalRootPath &&
                    !destCanonicalPath.startsWith(canonicalRootPrefix)
                ) {
                    throw IOException("暂存路径越界：${file.relativePath}")
                }
                if (freeSpace() - file.sizeBytes < policy.reserveBytes) {
                    throw ObsidianDiskFullException("设备存储空间不足，无法准备 Obsidian 快照")
                }
                destination.parentFile?.mkdirs()
                tree.openInput(file.documentId).use { input ->
                    destination.outputStream().use { output ->
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) {
                                break
                            }
                            output.write(buffer, 0, read)
                            writtenBytes += read
                            if (writtenBytes > policy.maxTotalBytes) {
                                throw ObsidianLimitException(
                                    ObsidianCopyLimit.bytes,
                                    "来源目录总大小超过上限（${policy.maxTotalBytes / (1024 * 1024)} MB）",
                                )
                            }
                        }
                    }
                }
            }
        } catch (e: Exception) {
            target.deleteRecursively()
            throw e
        }
        return ObsidianCopyReport(
            noteCount = index.noteCount,
            imageCount = index.imageCount,
            skippedFiles = index.skippedFiles,
            copiedBytes = writtenBytes,
        )
    }
}
