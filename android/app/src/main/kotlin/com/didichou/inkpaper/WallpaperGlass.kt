package com.didichou.inkpaper

import android.app.WallpaperManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import kotlin.math.max

/// 小部件的真玻璃背景。
///
/// Android 的 RemoteViews 渲染在 launcher 进程里，拿不到窗口级实时模糊
/// （Android 12+ 的 window blur 只对 Activity/Dialog 生效），所以各家 APP
/// 实现 iOS 式玻璃小部件的通用做法是：把系统壁纸读出来 → 压小再放大做
/// 高斯感模糊 → 叠上底色、斜向高光、暗边 → 裁出圆角交给 ImageView 显示。
///
/// 内存 + 磁盘双层缓存均以 `(wallpaperId, isNightMode)` 为键，切换系统明暗
/// 模式时自动重新烘焙；中间位图统一在 finally 回收，磁盘缓存走临时文件原子改名。
object WallpaperGlass {
    private const val PREFS_NAME = "inkpaper_widget"
    private const val KEY_WALLPAPER_ID = "inkpaper_widget_glass_wallpaper_id"
    private const val KEY_NIGHT_MODE = "inkpaper_widget_glass_night_mode"
    private const val CACHE_FILE = "inkpaper_widget_glass.png"

    /// 输出位图尺寸：远小于真实壁纸，模糊后视觉效果一致且省内存/IPC 体积。
    private const val OUTPUT_WIDTH = 512
    private const val OUTPUT_HEIGHT = 320

    /// 与布局圆角一致（inkpaper_widget_background 的 22dp）。
    private const val CORNER_RADIUS_DP = 22f

    private const val BASE_WIDTH_DP = 320f

    private const val TAG = "WidgetGlass"

    private val cacheLock = Any()

    @Volatile
    private var memoryCacheKey: Pair<Int, Boolean>? = null

    @Volatile
    private var memoryCacheBitmap: Bitmap? = null

    fun warmUp(context: Context): String {
        val appContext = context.applicationContext
        return try {
            val bitmap = glassBitmap(appContext)
            if (bitmap != null) {
                "ok ${bitmap.width}x${bitmap.height}"
            } else {
                "null: drawable unavailable"
            }
        } catch (e: Exception) {
            "threw: ${e.javaClass.simpleName}: ${e.message}"
        }
    }

    fun glassBitmap(context: Context): Bitmap? {
        val appContext = context.applicationContext
        val wallpaperManager = WallpaperManager.getInstance(appContext)
        val wallpaperId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            try {
                wallpaperManager.getWallpaperId(WallpaperManager.FLAG_SYSTEM)
            } catch (_: Exception) {
                Int.MIN_VALUE
            }
        } else {
            Int.MIN_VALUE
        }
        val systemNight = isSystemNightMode()
        val cacheKey = Pair(wallpaperId, systemNight)

        synchronized(cacheLock) {
            val cached = memoryCacheBitmap
            if (cached != null && !cached.isRecycled &&
                (memoryCacheKey == cacheKey || (wallpaperId == Int.MIN_VALUE && memoryCacheKey?.second == systemNight))
            ) {
                return cached
            }
        }

        val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val cacheFile = File(appContext.cacheDir, CACHE_FILE)
        val cachedId = prefs.getInt(KEY_WALLPAPER_ID, Int.MIN_VALUE)
        val cachedNightKnown = prefs.contains(KEY_NIGHT_MODE)
        val cachedNight = prefs.getBoolean(KEY_NIGHT_MODE, false)
        val diskMatchesNight = !cachedNightKnown || cachedNight == systemNight

        if (cacheFile.exists() &&
            diskMatchesNight &&
            (cachedId == wallpaperId || wallpaperId == Int.MIN_VALUE)
        ) {
            try {
                BitmapFactory.decodeFile(cacheFile.absolutePath)?.let { decoded ->
                    storeInMemory(cacheKey, decoded)
                    return decoded
                }
            } catch (e: Exception) {
                Log.i(TAG, "cache decode failed, rebake: ${e.message}")
            }
        }

        val wallpaper = try {
            wallpaperManager.drawable
        } catch (e: Exception) {
            Log.i(TAG, "wallpaper drawable threw: $e")
            null
        }
        if (wallpaper == null) {
            Log.i(TAG, "wallpaper drawable is null -> fallback to painted glass")
            return null
        }
        var ownsSource = false
        val source = decodeWallpaper(wallpaper) { ownsSource = true }
        if (source == null) {
            Log.i(TAG, "decodeWallpaper failed (dynamic wallpaper?) -> fallback")
            return null
        }

        val result = try {
            bakeGlass(appContext, source, systemNight)
        } finally {
            if (ownsSource && !source.isRecycled) {
                source.recycle()
            }
        }
        writeCacheAtomically(cacheFile, result, prefs, wallpaperId, systemNight)
        storeInMemory(cacheKey, result)
        Log.i(TAG, "glass baked ok (${result.width}x${result.height})")
        return result
    }

    private fun storeInMemory(key: Pair<Int, Boolean>, bitmap: Bitmap) {
        synchronized(cacheLock) {
            memoryCacheKey = key
            memoryCacheBitmap = bitmap
        }
    }

    private fun writeCacheAtomically(
        cacheFile: File,
        bitmap: Bitmap,
        prefs: android.content.SharedPreferences,
        wallpaperId: Int,
        systemNight: Boolean,
    ) {
        val tmpFile = File(cacheFile.parentFile, "$CACHE_FILE.tmp")
        try {
            FileOutputStream(tmpFile).use { out ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                out.fd.sync()
            }
            if (!tmpFile.renameTo(cacheFile)) {
                tmpFile.copyTo(cacheFile, overwrite = true)
                tmpFile.delete()
            }
            prefs.edit()
                .putInt(KEY_WALLPAPER_ID, wallpaperId)
                .putBoolean(KEY_NIGHT_MODE, systemNight)
                .apply()
        } catch (e: Exception) {
            tmpFile.delete()
            Log.i(TAG, "cache write failed: ${e.message}")
        }
    }

    private fun decodeWallpaper(
        wallpaper: android.graphics.drawable.Drawable,
        onCreated: () -> Unit,
    ): Bitmap? =
        try {
            if (wallpaper is BitmapDrawable) {
                wallpaper.bitmap
            } else {
                val w = wallpaper.intrinsicWidth.takeIf { it > 0 } ?: OUTPUT_WIDTH
                val h = wallpaper.intrinsicHeight.takeIf { it > 0 } ?: OUTPUT_HEIGHT
                val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                wallpaper.setBounds(0, 0, w, h)
                wallpaper.draw(canvas)
                onCreated()
                bitmap
            }
        } catch (_: Exception) {
            null
        }

    private fun bakeGlass(context: Context, source: Bitmap, systemNight: Boolean): Bitmap {
        var cropped: Bitmap? = null
        var small: Bitmap? = null
        var blurred: Bitmap? = null
        var layer: Bitmap? = null
        var mask: Bitmap? = null
        try {
            cropped = centerCrop(source, OUTPUT_WIDTH, OUTPUT_HEIGHT)

            val smallWidth = (OUTPUT_WIDTH / 12f).toInt().coerceAtLeast(16)
            val smallHeight = (OUTPUT_HEIGHT / 12f).toInt().coerceAtLeast(16)
            small = Bitmap.createScaledBitmap(cropped, smallWidth, smallHeight, true)
            blurred = Bitmap.createScaledBitmap(small, OUTPUT_WIDTH, OUTPUT_HEIGHT, true)

            val dpScale = OUTPUT_WIDTH / BASE_WIDTH_DP
            val radiusPx = CORNER_RADIUS_DP * dpScale
            val borderPx = 1f * dpScale
            val tint = colorOf(
                context,
                if (systemNight) R.color.inkpaper_widget_glass_tint_night else R.color.inkpaper_widget_glass_tint,
            )
            val highlightStart = colorOf(
                context,
                if (systemNight) {
                    R.color.inkpaper_widget_glass_highlight_start_night
                } else {
                    R.color.inkpaper_widget_glass_highlight_start
                },
            )
            val highlightEnd = colorOf(
                context,
                if (systemNight) {
                    R.color.inkpaper_widget_glass_highlight_end_night
                } else {
                    R.color.inkpaper_widget_glass_highlight_end
                },
            )
            val borderColor = colorOf(
                context,
                if (systemNight) R.color.inkpaper_widget_glass_border_night else R.color.inkpaper_widget_glass_border,
            )

            layer = Bitmap.createBitmap(OUTPUT_WIDTH, OUTPUT_HEIGHT, Bitmap.Config.ARGB_8888)
            val layerCanvas = Canvas(layer)
            val rect = RectF(0f, 0f, OUTPUT_WIDTH.toFloat(), OUTPUT_HEIGHT.toFloat())
            layerCanvas.drawBitmap(blurred, 0f, 0f, null)
            layerCanvas.drawColor(tint)
            layerCanvas.drawRect(
                rect,
                Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    shader = LinearGradient(
                        0f,
                        0f,
                        OUTPUT_WIDTH.toFloat(),
                        OUTPUT_HEIGHT.toFloat(),
                        highlightStart,
                        highlightEnd,
                        Shader.TileMode.CLAMP,
                    )
                },
            )
            val borderRect = RectF(rect)
            borderRect.inset(borderPx / 2f, borderPx / 2f)
            layerCanvas.drawRect(
                borderRect,
                Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    style = Paint.Style.STROKE
                    strokeWidth = borderPx
                    color = borderColor
                },
            )

            val result = Bitmap.createBitmap(OUTPUT_WIDTH, OUTPUT_HEIGHT, Bitmap.Config.ARGB_8888)
            val resultCanvas = Canvas(result)
            resultCanvas.drawBitmap(layer, 0f, 0f, null)
            mask = Bitmap.createBitmap(OUTPUT_WIDTH, OUTPUT_HEIGHT, Bitmap.Config.ARGB_8888)
            Canvas(mask).drawRoundRect(
                rect,
                radiusPx,
                radiusPx,
                Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.BLACK },
            )
            resultCanvas.drawBitmap(
                mask,
                0f,
                0f,
                Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    xfermode = PorterDuffXfermode(PorterDuff.Mode.DST_IN)
                },
            )
            return result
        } finally {
            if (mask != null && !mask.isRecycled) mask.recycle()
            if (layer != null && !layer.isRecycled) layer.recycle()
            if (blurred != null && blurred !== small && !blurred.isRecycled) blurred.recycle()
            if (small != null && small !== cropped && !small.isRecycled) small.recycle()
            if (cropped != null && cropped !== source && !cropped.isRecycled) cropped.recycle()
        }
    }

    private fun centerCrop(source: Bitmap, outWidth: Int, outHeight: Int): Bitmap {
        val scale = max(
            outWidth / source.width.toFloat(),
            outHeight / source.height.toFloat(),
        )
        val scaledWidth = (source.width * scale).toInt().coerceAtLeast(outWidth)
        val scaledHeight = (source.height * scale).toInt().coerceAtLeast(outHeight)
        val scaled = Bitmap.createScaledBitmap(source, scaledWidth, scaledHeight, true)
        return try {
            val offsetX = ((scaledWidth - outWidth) / 2).coerceIn(0, (scaledWidth - outWidth).coerceAtLeast(0))
            val offsetY = ((scaledHeight - outHeight) / 2).coerceIn(0, (scaledHeight - outHeight).coerceAtLeast(0))
            Bitmap.createBitmap(scaled, offsetX, offsetY, outWidth, outHeight)
        } finally {
            if (scaled !== source && !scaled.isRecycled) {
                scaled.recycle()
            }
        }
    }

    private fun isSystemNightMode(): Boolean =
        (Resources.getSystem().configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES

    private fun colorOf(context: Context, id: Int): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            context.resources.getColor(id, null)
        } else {
            @Suppress("DEPRECATION")
            context.resources.getColor(id)
        }
}
