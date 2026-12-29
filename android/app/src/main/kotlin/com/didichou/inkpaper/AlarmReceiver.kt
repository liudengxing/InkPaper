package com.didichou.inkpaper

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * 原生闹钟持久化与离线保存队列：
 * 1. 触发时把提醒记录持久化到 SharedPreferences（经由 goAsync() 后台线程写入），
 *    彻底移除被 Android 10+ BAL 拦截的后台 startActivity/PendingIntent.send()；
 * 2. 记录已调度的闹钟并在设备重启（BOOT_COMPLETED）或应用升级后自动重新调度。
 */
internal object AlarmPersistence {
    private const val PREFS_NAME = "inkpaper_alarm_store"
    private const val KEY_PENDING_SAVES = "pending_reminder_saves"
    private const val KEY_SCHEDULED_ALARMS = "scheduled_alarms"
    private const val MAX_PENDING_SAVES = 100

    private val lock = Any()
    private val executor = Executors.newSingleThreadExecutor()

    /**
     * 主 Activity 存活且保存通道已就绪时的进程内回调；返回 true 表示已实时推送到 Flutter，
     * 无需写入离线持久化队列。
     */
    @Volatile
    var activeSaveDeliverer: ((Map<String, Any>) -> Boolean)? = null

    fun runAsync(task: () -> Unit) {
        executor.execute(task)
    }

    fun enqueuePendingSave(context: Context, payload: Map<String, Any>) {
        synchronized(lock) {
            val prefs = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val existing = runCatching {
                JSONArray(prefs.getString(KEY_PENDING_SAVES, "[]") ?: "[]")
            }.getOrElse { JSONArray() }

            val item = JSONObject().apply {
                put("noteId", payload["noteId"] as? Int ?: 0)
                (payload["noteIdString"] as? String)?.let { put("noteIdString", it) }
                (payload["saveToken"] as? String)?.let { put("saveToken", it) }
                put("title", payload["title"] as? String ?: "")
                put("body", payload["body"] as? String ?: "")
                put("triggerTime", payload["triggerTime"] as? Long ?: 0L)
            }
            existing.put(item)

            // 限制队列长度，避免极端情况下无限增长。
            val trimmed = if (existing.length() > MAX_PENDING_SAVES) {
                JSONArray().apply {
                    for (i in (existing.length() - MAX_PENDING_SAVES) until existing.length()) {
                        put(existing.get(i))
                    }
                }
            } else {
                existing
            }
            prefs.edit().putString(KEY_PENDING_SAVES, trimmed.toString()).commit()
        }
    }

    fun drainPendingSaves(context: Context): List<Map<String, Any>> {
        synchronized(lock) {
            val prefs = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_PENDING_SAVES, null) ?: return emptyList()
            prefs.edit().remove(KEY_PENDING_SAVES).apply()
            val array = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
            val result = ArrayList<Map<String, Any>>(array.length())
            for (i in 0 until array.length()) {
                val obj = array.optJSONObject(i) ?: continue
                val map = mutableMapOf<String, Any>(
                    "noteId" to obj.optInt("noteId", 0),
                    "title" to obj.optString("title", ""),
                    "body" to obj.optString("body", ""),
                    "triggerTime" to obj.optLong("triggerTime", 0L),
                )
                obj.optString("noteIdString", "").takeIf { it.isNotEmpty() }?.let {
                    map["noteIdString"] = it
                }
                obj.optString("saveToken", "").takeIf { it.isNotEmpty() }?.let {
                    map["saveToken"] = it
                }
                result.add(map)
            }
            return result
        }
    }

    fun saveScheduledAlarm(
        context: Context,
        noteId: Int,
        noteIdString: String?,
        title: String,
        body: String,
        triggerTime: Long,
    ) {
        synchronized(lock) {
            val prefs = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val root = runCatching {
                JSONObject(prefs.getString(KEY_SCHEDULED_ALARMS, "{}") ?: "{}")
            }.getOrElse { JSONObject() }
            val entry = JSONObject().apply {
                put("noteId", noteId)
                if (noteIdString != null) {
                    put("noteIdString", noteIdString)
                }
                put("title", title)
                put("body", body)
                put("triggerTime", triggerTime)
            }
            root.put(noteId.toString(), entry)
            prefs.edit().putString(KEY_SCHEDULED_ALARMS, root.toString()).apply()
        }
    }

    fun removeScheduledAlarm(context: Context, noteId: Int) {
        synchronized(lock) {
            val prefs = context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_SCHEDULED_ALARMS, null) ?: return
            val root = runCatching { JSONObject(raw) }.getOrNull() ?: return
            if (root.remove(noteId.toString()) != null) {
                prefs.edit().putString(KEY_SCHEDULED_ALARMS, root.toString()).apply()
            }
        }
    }

    fun rescheduleAllPending(context: Context) {
        val appContext = context.applicationContext
        val now = System.currentTimeMillis()
        val toSchedule = mutableListOf<JSONObject>()
        synchronized(lock) {
            val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val raw = prefs.getString(KEY_SCHEDULED_ALARMS, null) ?: return
            val root = runCatching { JSONObject(raw) }.getOrNull() ?: return
            val kept = JSONObject()
            val keys = root.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                val item = root.optJSONObject(key) ?: continue
                val triggerTime = item.optLong("triggerTime", 0L)
                if (triggerTime > now) {
                    kept.put(key, item)
                    toSchedule.add(item)
                }
            }
            prefs.edit().putString(KEY_SCHEDULED_ALARMS, kept.toString()).commit()
        }

        for (item in toSchedule) {
            scheduleAlarmOnSystem(
                context = appContext,
                noteId = item.optInt("noteId", 0),
                noteIdString = item.optString("noteIdString", "").ifEmpty { null },
                title = item.optString("title", ""),
                body = item.optString("body", ""),
                triggerTime = item.optLong("triggerTime", 0L),
            )
        }
    }

    fun scheduleAlarmOnSystem(
        context: Context,
        noteId: Int,
        noteIdString: String?,
        title: String,
        body: String,
        triggerTime: Long,
    ): Boolean {
        return try {
            val appContext = context.applicationContext
            val alarmManager = appContext.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val intent = Intent(appContext, AlarmReceiver::class.java).apply {
                putExtra("noteId", noteId)
                if (noteIdString != null) {
                    putExtra("noteIdString", noteIdString)
                }
                putExtra("title", title)
                putExtra("body", body)
            }
            val pendingIntent = PendingIntent.getBroadcast(
                appContext,
                noteId,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (alarmManager.canScheduleExactAlarms()) {
                    alarmManager.setExactAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerTime,
                        pendingIntent,
                    )
                } else {
                    alarmManager.setAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        triggerTime,
                        pendingIntent,
                    )
                }
            } else {
                alarmManager.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerTime,
                    pendingIntent,
                )
            }
            true
        } catch (e: Exception) {
            ReleaseLog.printStackTrace(e)
            false
        }
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val noteId = intent.getIntExtra("noteId", 0)
        val noteContent = intent.getStringExtra("body") ?: ""
        // 调度时随闹钟带过来的字符串笔记 ID；老版本排下的闹钟没有这一项。
        val noteIdString = intent.getStringExtra("noteIdString")

        // 过滤无效的测试提醒（noteId=0）
        if (noteId == 0) {
            ReleaseLog.e("AlarmReceiver", "🚫 忽略测试提醒 noteId=0")
            return
        }

        val title = "📝 笔记提醒"
        val body = if (noteContent.isNotEmpty()) noteContent else "您有一条笔记提醒"

        ReleaseLog.e("AlarmReceiver", "⏰ 闹钟触发 noteId=$noteId")

        val appContext = context.applicationContext
        val notificationManager =
            appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val channelId = "note_reminders_v2"

        // 创建通知渠道（Android 8.0+）：声音与振动完全交由系统通知渠道控制，
        // 尊重系统勿扰模式，不再额外手动播放 Ringtone 或强行触发 Vibrator。
        if (Build.VERSION.SDK_INT >= 26) {
            try {
                notificationManager.deleteNotificationChannel("note_reminders")
            } catch (_: Exception) {
                // 旧渠道可能已不存在，忽略。
            }
            val channel = NotificationChannel(
                channelId,
                "笔记提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                description = "重要笔记提醒通知"
                setSound(
                    android.provider.Settings.System.DEFAULT_NOTIFICATION_URI,
                    android.media.AudioAttributes.Builder()
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION)
                        .build(),
                )
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 300, 200, 300)
                enableLights(true)
                lightColor = 0xFF2C9678.toInt()
                lockscreenVisibility = android.app.Notification.VISIBILITY_PUBLIC
                setShowBadge(true)
                setBypassDnd(false)
            }
            notificationManager.createNotificationChannel(channel)
        }

        val notificationsEnabled = if (Build.VERSION.SDK_INT >= 24) {
            notificationManager.areNotificationsEnabled()
        } else {
            true
        }

        val saveTriggerTime = System.currentTimeMillis()
        val savePayload = mutableMapOf<String, Any>(
            "noteId" to noteId,
            "saveToken" to "$noteId-$saveTriggerTime",
            "title" to title,
            "body" to body,
            "triggerTime" to saveTriggerTime,
        )
        noteIdString?.let { savePayload["noteIdString"] = it }

        if (notificationsEnabled) {
            val notificationIntent = Intent(appContext, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                action = "com.didichou.inkpaper.OPEN_NOTE"
                putExtra("noteId", noteId)
                noteIdString?.let { putExtra("noteIdString", it) }
                putExtra("tapToken", "$noteId-$saveTriggerTime")
            }
            val pendingIntent = PendingIntent.getActivity(
                appContext,
                noteId + 10000,
                notificationIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )

            val defaultSoundUri = android.provider.Settings.System.DEFAULT_NOTIFICATION_URI
            val notificationTitle = if (body.isNotEmpty()) {
                if (body.length > 20) body.substring(0, 20) + "..." else body
            } else {
                "笔记提醒"
            }
            val notificationContent = if (body.isNotEmpty()) {
                body
            } else {
                "您有一条新的笔记提醒，点击查看详情"
            }

            val notification = NotificationCompat.Builder(appContext, channelId)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setLargeIcon(
                    android.graphics.BitmapFactory.decodeResource(
                        appContext.resources,
                        R.mipmap.ic_launcher,
                    ),
                )
                .setContentTitle(notificationTitle)
                .setContentText(notificationContent)
                .setStyle(
                    NotificationCompat.BigTextStyle()
                        .bigText(notificationContent)
                        .setBigContentTitle(notificationTitle),
                )
                .setColor(0xFF2C9678.toInt())
                .setColorized(false)
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setSound(defaultSoundUri, android.media.AudioManager.STREAM_NOTIFICATION)
                .setVibrate(longArrayOf(0, 300, 200, 300))
                .setLights(0xFF2C9678.toInt(), 1000, 1000)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
                .setShowWhen(true)
                .setWhen(saveTriggerTime)
                .setOnlyAlertOnce(false)
                .setAutoCancel(true)
                .setContentIntent(pendingIntent)
                .build()

            try {
                notificationManager.notify(noteId, notification)
                ReleaseLog.e("AlarmReceiver", "✅ 通知已发送 noteId=$noteId")
            } catch (e: Exception) {
                ReleaseLog.e("AlarmReceiver", "❌ 通知发送失败: ${e.message}")
            }
        } else {
            ReleaseLog.e("AlarmReceiver", "⚠️ 通知权限未开启，仅记录提醒触发")
        }

        // 不再从后台拉起 MainActivity（Android 10+ BAL 会拦截）：
        // 若前台进程活跃且通道就绪直接回调，否则经 goAsync() 写入 SharedPreferences，
        // 待下次打开 App 时由 getInitialReminderSave 一次性消费落库。
        val pendingResult = goAsync()
        AlarmPersistence.runAsync {
            try {
                AlarmPersistence.removeScheduledAlarm(appContext, noteId)
                val delivered = try {
                    AlarmPersistence.activeSaveDeliverer?.invoke(savePayload) == true
                } catch (_: Exception) {
                    false
                }
                if (!delivered) {
                    AlarmPersistence.enqueuePendingSave(appContext, savePayload)
                }
            } catch (e: Exception) {
                ReleaseLog.e("AlarmReceiver", "⚠️ 持久化提醒记录失败: ${e.message}")
            } finally {
                pendingResult.finish()
            }
        }
    }
}

/**
 * 设备重启或应用更新后重新调度尚未到点的笔记提醒。
 */
class AlarmBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        val appContext = context.applicationContext
        val pendingResult = goAsync()
        AlarmPersistence.runAsync {
            try {
                AlarmPersistence.rescheduleAllPending(appContext)
            } catch (e: Exception) {
                ReleaseLog.e("AlarmBootReceiver", "重排闹钟失败: ${e.message}")
            } finally {
                pendingResult.finish()
            }
        }
    }
}
