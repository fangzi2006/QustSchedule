package com.fangzi.qustschedule.reminder

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.util.Log
import java.util.Calendar
import java.util.concurrent.TimeUnit

/** `sync` 的结果，直接映射给 Dart 的诊断页。 */
data class ReminderSyncOutcome(
    val scheduled: Int,
    val nextTriggerMs: Long?,
    val coverageEndMs: Long?,
    val style: String,
    val exactAllowed: Boolean,
)

/**
 * 排程器：把 payload 里的绝对毫秒挂成系统闹钟。
 *
 * 与参考实现（sleepy）的差异：课程事件按"能多准就多准"排。
 *  - **闹钟 API 分工**：有精确闹钟权限时，课程事件使用 `setAlarmClock`
 *    （不会被 OEM 拉长投递窗口——ColorOS 16 实测会把
 *    `setExactAndAllowWhileIdle` 拉成 1 小时窗口）；无权限时统一降级
 *    `setAndAllowWhileIdle`（不精确但能穿透 Doze）。每日 00:05 自愈链用
 *    `setExactAndAllowWhileIdle`，晚几分钟无害，也不必占用闹钟图标。
 *    不用 `setWindow`（10 分钟窗口对 5 分钟提前量毫无意义）。
 *  - **开课自动收起通知**：不再为每节课预挂 `ACTION_DISMISS` 高危闹钟。普通横幅
 *    交由系统通知 `setTimeoutAfter` 到点自动消除；流体云卡片仅在弹出期间由
 *    [ReminderFluidService] 临时挂单条兜底收起定时器。
 *  - **滚动挂钟窗口**：本地持久化保存完整 14 天 payload，系统闹钟表只预挂未来
 *    [SYSTEM_ALARM_WINDOW_DAYS]（10 天）内的课程，由每日 00:05 自愈重排与每次
 *    触发后顺延补齐。
 *  - **账本差分撤销**：只撤"上次排过但现在不需要"的 code，仍需要的槽位原地
 *    覆盖，不制造"先撤再排"的空窗。
 *  - 同一事件 requestCode 稳定（由事件 id 派生），重复排程即覆盖。
 */
class ReminderScheduler(context: Context) {

    private val appContext = context.applicationContext
    private val store = ReminderStore(appContext)

    /**
     * 重排全部提醒。
     *
     * @param fromFlutter true = Dart 按当前时钟重新规划的结果，可清 dirty；
     *   false = 开机/每日自愈恢复旧 payload，用户的时钟可能已变，dirty 留给
     *   下次 App 打开处理。
     */
    fun sync(
        payload: ReminderPayload,
        rawJson: String,
        fromFlutter: Boolean,
    ): ReminderSyncOutcome = synchronized(LOCK) {
        ReminderNotifier.ensureAllChannels(appContext)
        store.savePayload(rawJson, payload)
        if (fromFlutter) store.clearDirty()

        // 形态切回横幅，或 payload 里已没有正在上的课：流体云立刻收摊。
        if (payload.style != ReminderPayload.STYLE_FLUID) {
            ReminderFluidService.stop(appContext)
        }

        val now = System.currentTimeMillis()
        val armUntilMs = now + SYSTEM_ALARM_WINDOW_MS
        val previous = store.alarmCodes().toSet()
        val desired = LinkedHashMap<Int, ReminderEvent>()
        val windowCodes = HashSet<Int>()
        for (event in payload.events) {
            val code = requestCodeFor(event.id)
            windowCodes.add(code)
            if (event.remindAtMs > now + MIN_LEAD_MS && event.remindAtMs <= armUntilMs) {
                desired[code] = event
            }
        }

        // 账本差分：上次排过但这次不需要的（含换表/删课/窗口外残留）全部撤掉。
        for (code in (previous + windowCodes) - desired.keys) cancel(code)

        val armed = LinkedHashSet<Int>()
        var scheduled = 0
        var nextTriggerMs: Long? = null
        var coverageEndMs: Long? = null
        for ((code, event) in desired) {
            if (!arm(code, event, payload.fingerprint)) {
                Log.e(TAG, "drop event ${event.id}: cannot schedule")
                continue
            }
            armed.add(code)
            scheduled++
            if (nextTriggerMs == null) nextTriggerMs = event.remindAtMs
            coverageEndMs = event.startMs
        }
        store.setAlarmCodes(armed)
        armDailyResync()

        val exactAllowed = ReminderPermissions.canScheduleExactAlarms(appContext)
        Log.i(
            TAG,
            "sync scheduled=$scheduled/${payload.events.size} " +
                "style=${payload.style} exact=$exactAllowed " +
                "lead=${payload.leadMinutes} fp=${payload.fingerprint}",
        )
        ReminderSyncOutcome(
            scheduled = scheduled,
            nextTriggerMs = nextTriggerMs,
            coverageEndMs = coverageEndMs,
            style = payload.style,
            exactAllowed = exactAllowed,
        )
    }

    /** 取消全部（关闭提醒 / 退出登录）：闹钟、账本、通知/卡片、payload 一起清。 */
    fun cancelAll() {
        synchronized(LOCK) {
            for (code in store.alarmCodes()) cancel(code)
            store.clearAlarmCodes()
            cancelDailyResync()
            ReminderNotifier.cancelBanner(appContext)
            ReminderFluidService.stop(appContext)
            store.clear()
        }
        Log.i(TAG, "cancelAll: alarms, notifications and payload cleared")
    }

    /** 只用已保存的 payload 重排（开机、覆盖安装、每日 00:05 自愈）。 */
    fun rescheduleFromStore(): ReminderSyncOutcome? = synchronized(LOCK) {
        val json = store.loadPayloadJson()
        if (json == null) {
            Log.i(TAG, "reschedule skipped: no payload")
            return null
        }
        val payload = runCatching { ReminderPayload.parse(json) }.getOrNull()
        if (payload == null) {
            Log.w(TAG, "reschedule skipped: payload invalid")
            return null
        }
        return sync(payload, json, fromFlutter = false)
    }

    /**
     * 滚动补齐未来 [SYSTEM_ALARM_WINDOW_DAYS] 天内尚未挂载的事件闹钟。
     *
     * 每次提醒触发后顺手调用：只在刚好有新事件进入 10 天窗口且账本里还没有它时
     * 才挂载，既避免重复全量重排，也防止 OEM 杀掉夜间自愈后第 11~14 天掉链子。
     */
    fun topUpWindowFromStore(): Int = synchronized(LOCK) {
        val payload = store.loadPayload() ?: return 0
        val now = System.currentTimeMillis()
        val armUntilMs = now + SYSTEM_ALARM_WINDOW_MS
        val armed = store.alarmCodes().toMutableSet()
        var added = 0
        for (event in payload.events) {
            if (event.remindAtMs <= now + MIN_LEAD_MS || event.remindAtMs > armUntilMs) {
                continue
            }
            val code = requestCodeFor(event.id)
            if (armed.contains(code)) continue
            if (arm(code, event, payload.fingerprint)) {
                armed.add(code)
                added++
            }
        }
        if (added > 0) {
            store.setAlarmCodes(armed)
            Log.i(TAG, "topped up $added alarm(s) into ${SYSTEM_ALARM_WINDOW_DAYS}d window")
        }
        added
    }

    /**
     * 系统提前投递闹钟时重新挂回原定时刻。
     *
     * @return true = 已成功重挂，调用方应放弃本次弹出；
     *   false = 期间已到点或重挂失败，调用方应直接放行弹出以免漏提醒。
     */
    fun rearmEarly(
        event: ReminderEvent,
        fingerprint: String,
        attempt: Int,
    ): Boolean = synchronized(LOCK) {
        val now = System.currentTimeMillis()
        if (event.remindAtMs <= now + MIN_LEAD_MS) return false
        val code = requestCodeFor(event.id)
        if (!arm(code, event, fingerprint, earlyRearmCount = attempt)) {
            Log.e(TAG, "rearmEarly failed id=${event.id} attempt=$attempt")
            return false
        }
        val armed = store.alarmCodes().toMutableSet()
        if (armed.add(code)) {
            store.setAlarmCodes(armed)
        }
        true
    }

    /** 诊断页"一分钟后测试提醒"：走真实闹钟链路，触发时发示例通知。 */
    fun scheduleTest(delaySeconds: Int, style: String): Long? {
        val delay = delaySeconds.coerceIn(MIN_TEST_SECONDS, MAX_TEST_SECONDS)
        val epoch = System.currentTimeMillis() + delay * 1000L
        val intent = Intent(appContext, ReminderReceiver::class.java).apply {
            action = ReminderReceiver.ACTION_TEST
            putExtra(ReminderReceiver.EXTRA_TEST_STYLE, style)
        }
        val manager = appContext.getSystemService(AlarmManager::class.java)
            ?: return null
        // 重排测试闹钟前先撤销同槽位旧闹钟与 PendingIntent，避免部分系统复用旧触发时间。
        cancelPendingAlarm(
            manager,
            RC_TEST,
            Intent(appContext, ReminderReceiver::class.java).apply {
                action = ReminderReceiver.ACTION_TEST
            },
        )
        val operation = PendingIntent.getBroadcast(
            appContext,
            RC_TEST,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val exact = ReminderPermissions.canScheduleExactAlarms(appContext)
        return try {
            if (exact) {
                val info = AlarmManager.AlarmClockInfo(
                    epoch,
                    ReminderNotifier.contentIntent(appContext),
                )
                manager.setAlarmClock(info, operation)
            } else {
                manager.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    epoch,
                    operation,
                )
            }
            Log.i(TAG, "test reminder in ${delay}s style=$style")
            epoch
        } catch (error: SecurityException) {
            Log.e(TAG, "test reminder denied", error)
            null
        }
    }

    /** 当前状态（诊断页读它，不进 build 热路径）。 */
    fun status(): Map<String, Any?> = synchronized(LOCK) {
        val payload = store.loadPayload()
        val now = System.currentTimeMillis()
        val next = payload?.events
            ?.filter { it.remindAtMs > now }
            ?.minOfOrNull { it.remindAtMs }
        val payloadAt = store.payloadAtMs()
        mapOf(
            "notificationPermission" to
                ReminderPermissions.hasNotificationPermission(appContext),
            "notificationsEnabled" to
                ReminderPermissions.notificationsEnabled(appContext),
            "exactAlarmAllowed" to
                ReminderPermissions.canScheduleExactAlarms(appContext),
            "batteryOptimizationIgnored" to
                ReminderPermissions.isIgnoringBatteryOptimizations(appContext),
            "autoStartVendorPage" to
                ReminderPermissions.hasAutostartSettings(appContext),
            "scheduled" to store.alarmCodes().size,
            "nextTriggerMs" to next,
            "payloadAtMs" to if (payloadAt > 0) payloadAt else null,
            "fingerprint" to store.fingerprint(),
            "style" to store.style(),
            "dirty" to store.isDirty(),
            "fluidCasting" to ReminderFluidService.casting,
        )
    }

    // -------------------------------------------------------------------------
    // 内部
    // -------------------------------------------------------------------------

    private fun arm(
        code: Int,
        event: ReminderEvent,
        fingerprint: String,
        earlyRearmCount: Int = 0,
    ): Boolean {
        val manager = appContext.getSystemService(AlarmManager::class.java)
            ?: return false
        // 修改提前量/课表重排同一槽位时，先撤销旧闹钟并作废旧 PendingIntent，
        // 避免部分国产 ROM 对同 requestCode 的 setAlarmClock 原地覆盖保留旧触发时间。
        cancelReminderOperation(manager, code)
        val operation = pendingIntent(code, event, fingerprint, earlyRearmCount)
        var exact = ReminderPermissions.canScheduleExactAlarms(appContext)
        var armed = false
        while (true) {
            try {
                if (exact) {
                    val info = AlarmManager.AlarmClockInfo(
                        event.remindAtMs,
                        ReminderNotifier.contentIntent(appContext),
                    )
                    manager.setAlarmClock(info, operation)
                } else {
                    manager.setAndAllowWhileIdle(
                        AlarmManager.RTC_WAKEUP,
                        event.remindAtMs,
                        operation,
                    )
                }
                armed = true
                break
            } catch (error: SecurityException) {
                if (!exact) {
                    Log.e(TAG, "arm denied code=$code", error)
                    return false
                }
                // 权限刚被收回：降级重试一次，绝不崩溃。
                Log.w(TAG, "exact denied, fallback to allow-while-idle")
                exact = false
            }
        }

        // 清理旧版本遗留的开课收起闹钟（新版本由系统 setTimeoutAfter / 流体云服务自停处理）。
        cancelLegacyDismiss(manager, dismissCodeFor(event.id))

        return armed
    }

    private fun cancel(code: Int) {
        val manager = appContext.getSystemService(AlarmManager::class.java)
            ?: return
        cancelReminderOperation(manager, code)

        val dismissCode = (code and 0x3fffffff) or 0x40000000
        cancelLegacyDismiss(manager, dismissCode)
    }

    private fun cancelReminderOperation(manager: AlarmManager, code: Int) {
        cancelPendingAlarm(
            manager,
            code,
            Intent(appContext, ReminderReceiver::class.java).apply {
                action = ReminderReceiver.ACTION_REMIND
            },
        )
    }

    private fun cancelLegacyDismiss(manager: AlarmManager, dismissCode: Int) {
        cancelPendingAlarm(
            manager,
            dismissCode,
            Intent(appContext, ReminderReceiver::class.java).apply {
                action = ReminderReceiver.ACTION_DISMISS
            },
        )
    }

    private fun cancelPendingAlarm(
        manager: AlarmManager,
        code: Int,
        intent: Intent,
    ) {
        val operation = PendingIntent.getBroadcast(
            appContext,
            code,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        ) ?: return
        manager.cancel(operation)
        operation.cancel()
    }

    /** 每天 00:05 重挂一次自愈闹钟（一次性链，触发后再挂次日）。 */
    private fun armDailyResync() {
        val manager = appContext.getSystemService(AlarmManager::class.java)
            ?: return
        cancelDailyResync()
        val target = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 5)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (timeInMillis <= System.currentTimeMillis()) {
                add(Calendar.DAY_OF_YEAR, 1)
            }
        }
        val operation = PendingIntent.getBroadcast(
            appContext,
            RC_DAILY_RESYNC,
            dailyResyncIntent(),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val exact = ReminderPermissions.canScheduleExactAlarms(appContext)
        try {
            if (exact) {
                manager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    target.timeInMillis,
                    operation,
                )
            } else {
                manager.setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    target.timeInMillis,
                    operation,
                )
            }
        } catch (error: SecurityException) {
            Log.w(TAG, "daily resync arm denied", error)
        }
    }

    private fun cancelDailyResync() {
        val manager = appContext.getSystemService(AlarmManager::class.java)
            ?: return
        cancelPendingAlarm(manager, RC_DAILY_RESYNC, dailyResyncIntent())
    }

    private fun dailyResyncIntent(): Intent =
        Intent(appContext, ReminderDailyResyncReceiver::class.java).apply {
            action = ReminderDailyResyncReceiver.ACTION_RESYNC
        }

    private fun pendingIntent(
        code: Int,
        event: ReminderEvent,
        fingerprint: String,
        earlyRearmCount: Int = 0,
    ): PendingIntent {
        val intent = Intent(appContext, ReminderReceiver::class.java).apply {
            action = ReminderReceiver.ACTION_REMIND
            putExtra(ReminderReceiver.EXTRA_EVENT_ID, event.id)
            putExtra(ReminderReceiver.EXTRA_FINGERPRINT, fingerprint)
            putExtra(ReminderReceiver.EXTRA_REMIND_AT_MS, event.remindAtMs)
            putExtra(ReminderReceiver.EXTRA_REQUEST_CODE, code)
            if (earlyRearmCount > 0) {
                putExtra(ReminderReceiver.EXTRA_EARLY_REARM_COUNT, earlyRearmCount)
            }
        }
        return PendingIntent.getBroadcast(
            appContext,
            code,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** 旧版撤销闹钟 requestCode：仅用于升级后清理历史遗留闹钟。 */
    private fun dismissCodeFor(eventId: String): Int =
        requestCodeFor(eventId) or 0x40000000

    companion object {
        const val TAG = "ReminderScheduler"

        /** 进程级锁：桥接线程与各 Receiver 是不同实例，必须串行化排程。 */
        private val LOCK = Any()

        /** 系统闹钟表预挂窗口（10 天）：本地仍存 14 天，超出的由每日自愈与触发滚动补齐。 */
        private const val SYSTEM_ALARM_WINDOW_DAYS = 10L
        private val SYSTEM_ALARM_WINDOW_MS = TimeUnit.DAYS.toMillis(SYSTEM_ALARM_WINDOW_DAYS)

        /** 剩余不足一秒的事件直接跳过，避免刚排上就触发。 */
        private const val MIN_LEAD_MS = 1000L

        /** 0..9999 保留给固定 requestCode（2001/2002/2003/3001/4402/4403/4501）。 */
        internal const val MIN_EVENT_REQUEST_CODE = 10_000

        /** 稳定 requestCode：同一事件永远落在同一槽位，重排即覆盖（保留 0..9999 给固定槽位）。 */
        internal fun requestCodeFor(eventId: String): Int {
            val raw = eventId.hashCode() and 0x3fffffff
            return if (raw < MIN_EVENT_REQUEST_CODE) raw + MIN_EVENT_REQUEST_CODE else raw
        }

        private const val RC_DAILY_RESYNC = 2001
        private const val RC_TEST = 2002
        private const val MIN_TEST_SECONDS = 5
        private const val MAX_TEST_SECONDS = 3600
    }
}
