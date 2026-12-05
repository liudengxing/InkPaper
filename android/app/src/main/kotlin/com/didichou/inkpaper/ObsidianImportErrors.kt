package com.didichou.inkpaper

/**
 * Obsidian 目录导入的错误码与分类。
 *
 * 与 flomo 的 `SAF_*` 分开：Obsidian 有自己的通道、暂存根和错误语义，页面不该
 * 因为复用同一套会话组件就把 flomo 的文案和「未找到 HTML」之类的旧错误带过来。
 *
 * Dart 侧 `ObsidianVaultDirectoryService` 按这些码决定反馈：
 * - `OBS_PERMISSION`：授权被回收，必须重新选择目录并授权，不再自动重试；
 * - `OBS_LIMIT` / `OBS_DISK`：预算与磁盘问题，给出具体原因后由用户决定；
 * - `OBS_READ`：本次读取失败，可以原地重试；
 * - `OBS_BUSY` / `OBS_SESSION`：上一次选择未结束 / 会话已释放；
 * - `OBS_PICK`：系统选择器没打开成功。
 */
internal object ObsidianImportErrors {
    const val CODE_PICK = "OBS_PICK"
    const val CODE_PERMISSION = "OBS_PERMISSION"
    const val CODE_READ = "OBS_READ"
    const val CODE_BUSY = "OBS_BUSY"
    const val CODE_SESSION = "OBS_SESSION"
    const val CODE_LIMIT = "OBS_LIMIT"
    const val CODE_DISK = "OBS_DISK"

    /** 把复制/刷新抛出的异常归到页面能处理的类别。 */
    fun codeFor(error: Throwable): String = when {
        isPermissionDenied(error) -> CODE_PERMISSION
        error is ObsidianLimitException -> CODE_LIMIT
        isDiskFull(error) -> CODE_DISK
        else -> CODE_READ
    }

    /** 授权失效：`SecurityException` 有时被别的异常包了一层，按 cause 链判断。 */
    fun isPermissionDenied(error: Throwable): Boolean =
        matches(error) { it is SecurityException }

    /** 磁盘写满：显式异常，或底层 I/O 报 ENOSPC。 */
    fun isDiskFull(error: Throwable): Boolean = matches(error) {
        it is ObsidianDiskFullException ||
            (it is java.io.IOException && isNoSpaceMessage(it.message))
    }

    private fun isNoSpaceMessage(message: String?): Boolean {
        val text = message ?: return false
        return text.contains("ENOSPC", ignoreCase = true) ||
            text.contains("No space left", ignoreCase = true)
    }

    private fun matches(error: Throwable, predicate: (Throwable) -> Boolean): Boolean {
        var current: Throwable? = error
        var depth = 0
        while (current != null && depth < 8) {
            if (predicate(current)) {
                return true
            }
            val next = current.cause
            if (next === current) {
                break
            }
            current = next
            depth += 1
        }
        return false
    }
}
