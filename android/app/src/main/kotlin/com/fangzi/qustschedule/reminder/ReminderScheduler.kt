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
     * @param forceRearm true = 强制原地重挂窗口内全部事件（用于重启/覆盖安装/
     *   改时间时区/精确闹钟权限变化/过时闹钟自愈）；false = 启用事件差分跳过已完整挂载的未变事件。
     */
    fun sync(
        payload: ReminderPayload,
        rawJson: String,
        fromFlutter: Boolean,
        forceRearm: Boolean = false,
    ): ReminderSyncOutcome = synchronized(LOCK) {
        ReminderNotifier.ensureAllChannels(appContext)

        // 形态切回横幅，或 payload 里已没有正在上的课：流体云立刻收摊。
        if (payload.style != ReminderPayload.STYLE_FLUID) {
            ReminderFluidService.stop(appContext)
        }

        val now = System.currentTimeMillis()
        val manager = appContext.getSystemService(AlarmManager::class.java)
        var exactAllowed = ReminderPermissions.canScheduleExactAlarms(appContext)
        val previousCodes = store.alarmCodes().toSet()
        val previousExact = store.lastExactAllowed()
        val wasDirty = store.isDirty()
        val cleanLegacyDismiss = !store.isLegacyDismissCleaned()
        val canDiffReuse = !forceRearm &&
            !wasDirty &&
            previousExact == exactAllowed &&
            store.fingerprint() == payload.fingerprint
        val previousPayload = if (canDiffReuse) store.loadPayload() else null

        val plan = computeSyncPlan(
            payload = payload,
            nowMs = now,
            previousPayload = previousPayload,
            previousCodes = previousCodes,
            previousExact = previousExact,
            currentExact = exactAllowed,
            wasDirty = wasDirty,
            forceRearm = forceRearm,
        )

        // 账本差分：上次排过但这次不需要的（含换表/删课/窗口外残留）全部撤掉。
        if (manager != null) {
            for (code in plan.toCancel) {
                cancel(manager, code, cleanLegacyDismiss = cleanLegacyDismiss)
            }
        }

        val armed = LinkedHashSet<Int>(plan.desired.size)
        var scheduled = 0
        var nextTriggerMs: Long? = null
        var coverageEndMs: Long? = null
        var reusedCount = 0
        val contentIntent = if (manager != null && exactAllowed) {
            ReminderNotifier.contentIntent(appContext)
        } else {
            null
        }

        for ((code, event) in plan.desired) {
            val canReuse = code in plan.keptCandidates &&
                manager != null &&
                hasReminderOperation(code)
            if (canReuse) {
                armed.add(code)
                scheduled++
                reusedCount++
                if (nextTriggerMs == null) nextTriggerMs = event.remindAtMs
                coverageEndMs = event.startMs
                continue
            }
            val armResult = if (manager != null) {
                arm(
                    manager = manager,
                    code = code,
                    event = event,
                    fingerprint = payload.fingerprint,
                    exactAllowed = exactAllowed,
                    contentIntent = contentIntent,
                    cleanLegacyDismiss = cleanLegacyDismiss,
                )
            } else {
                ArmResult(armed = false, exactUsed = exactAllowed)
            }
            exactAllowed = armResult.exactUsed
            if (!armResult.armed) {
                Log.e(TAG, "drop event ${event.id}: cannot schedule")
                continue
            }
            armed.add(code)
            scheduled++
            if (nextTriggerMs == null) nextTriggerMs = event.remindAtMs
            coverageEndMs = event.startMs
        }

        // 单次原子 commit：同时写入 payload、账本、精确闹钟状态、遗留清理标记与（可选）清 dirty。
        store.commitSyncState(
            json = rawJson,
            payload = payload,
            alarmCodes = armed,
            clearDirty = fromFlutter,
            exactAllowed = exactAllowed,
            legacyDismissCleaned = store.isLegacyDismissCleaned() || manager != null,
        )
        if (manager != null) {
            armDailyResync(manager, exactAllowed)
        }

        Log.i(
            TAG,
            "sync scheduled=$scheduled/${payload.events.size} reused=$reusedCount " +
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
            val manager = appContext.getSystemService(AlarmManager::class.java)
            if (manager != null) {
                val cleanLegacy = !store.isLegacyDismissCleaned()
                for (code in store.alarmCodes()) {
                    cancel(manager, code, cleanLegacyDismiss = cleanLegacy)
                }
                cancelDailyResync(manager)
            }
            ReminderNotifier.cancelBanner(appContext)
            ReminderFluidService.stop(appContext)
            store.clear()
        }
        Log.i(TAG, "cancelAll: alarms, notifications and payload cleared")
    }

    /** 只用已保存的 payload 重排（开机、覆盖安装、每日 00:05 自愈）。 */
    fun rescheduleFromStore(forceRearm: Boolean = false): ReminderSyncOutcome? = synchronized(LOCK) {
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
        return sync(payload, json, fromFlutter = false, forceRearm = forceRearm)
    }

    /**
     * 滚动补齐未来 [SYSTEM_ALARM_WINDOW_DAYS] 天内尚未挂载的事件闹钟。
     *
     * 每次提醒触发后顺手调用：只在刚好有新事件进入 10 天窗口且账本里还没有它时
     * 才挂载，既避免重复全量重排，也防止 OEM 杀掉夜间自愈后第 11~14 天掉链子。
     */
    fun topUpWindowFromStore(): Int = synchronized(LOCK) {
        val payload = store.loadPayload() ?: return 0
        val manager = appContext.getSystemService(AlarmManager::class.java) ?: return 0
        val now = System.currentTimeMillis()
        val armUntilMs = now + SYSTEM_ALARM_WINDOW_MS
        val armed = store.alarmCodes().toMutableSet()
        var exactAllowed = ReminderPermissions.canScheduleExactAlarms(appContext)
        val contentIntent = if (exactAllowed) ReminderNotifier.contentIntent(appContext) else null
        val cleanLegacy = !store.isLegacyDismissCleaned()
        var added = 0
        for (event in payload.events) {
            if (event.remindAtMs <= now + MIN_LEAD_MS || event.remindAtMs > armUntilMs) {
                continue
            }
            val code = requestCodeFor(event.id)
            if (armed.contains(code)) continue
            val result = arm(
                manager = manager,
                code = code,
                event = event,
                fingerprint = payload.fingerprint,
                exactAllowed = exactAllowed,
                contentIntent = contentIntent,
                cleanLegacyDismiss = cleanLegacy,
            )
            exactAllowed = result.exactUsed
            if (result.armed) {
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
        val manager = appContext.getSystemService(AlarmManager::class.java) ?: return false
        val exactAllowed = ReminderPermissions.canScheduleExactAlarms(appContext)
        val contentIntent = if (exactAllowed) ReminderNotifier.contentIntent(appContext) else null
        val code = requestCodeFor(event.id)
        val result = arm(
            manager = manager,
            code = code,
            event = event,
            fingerprint = fingerprint,
            exactAllowed = exactAllowed,
            contentIntent = contentIntent,
            earlyRearmCount = attempt,
            cleanLegacyDismiss = false,
        )
        if (!result.armed) {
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

    private data class ArmResult(
        val armed: Boolean,
        val exactUsed: Boolean,
    )

    private fun arm(
        manager: AlarmManager,
        code: Int,
        event: ReminderEvent,
        fingerprint: String,
        exactAllowed: Boolean,
        contentIntent: PendingIntent?,
        earlyRearmCount: Int = 0,
        cleanLegacyDismiss: Boolean = false,
    ): ArmResult {
        // 修改提前量/课表重排同一槽位时，先撤销旧闹钟并作废旧 PendingIntent，
        // 避免部分国产 ROM 对同 requestCode 的 setAlarmClock 原地覆盖保留旧触发时间。
        cancelReminderOperation(manager, code)
        val operation = pendingIntent(code, event, fingerprint, earlyRearmCount)
        var exact = exactAllowed
        var armed = false
        while (true) {
            try {
                if (exact) {
                    val info = AlarmManager.AlarmClockInfo(
                        event.remindAtMs,
                        contentIntent ?: ReminderNotifier.contentIntent(appContext),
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
                    return ArmResult(armed = false, exactUsed = false)
                }
                // 权限刚被收回：降级重试一次，绝不崩溃。
                Log.w(TAG, "exact denied, fallback to allow-while-idle")
                exact = false
            }
        }

        // 仅在首次升级尚未清理时清理旧版本遗留的开课收起闹钟，避免每次 sync 多打 N 次 IPC。
        if (cleanLegacyDismiss) {
            cancelLegacyDismiss(manager, dismissCodeFor(event.id))
        }

        return ArmResult(armed = armed, exactUsed = exact)
    }

    private fun cancel(
        manager: AlarmManager,
        code: Int,
        cleanLegacyDismiss: Boolean,
    ) {
        cancelReminderOperation(manager, code)

        if (cleanLegacyDismiss) {
            val dismissCode = (code and 0x3fffffff) or 0x40000000
            cancelLegacyDismiss(manager, dismissCode)
        }
    }

    private fun hasReminderOperation(code: Int): Boolean {
        val intent = Intent(appContext, ReminderReceiver::class.java).apply {
            action = ReminderReceiver.ACTION_REMIND
        }
        return PendingIntent.getBroadcast(
            appContext,
            code,
            intent,
            PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
        ) != null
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
    private fun armDailyResync(manager: AlarmManager, exactAllowed: Boolean) {
        cancelDailyResync(manager)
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
        try {
            if (exactAllowed) {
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

    private fun cancelDailyResync(manager: AlarmManager) {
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

        internal data class AlarmSyncPlan(
            val desired: LinkedHashMap<Int, ReminderEvent>,
            val toCancel: Set<Int>,
            val keptCandidates: Set<Int>,
        )

        /**
         * 纯函数计算本次 sync 的账本差分与可复用槽位：
         * - 仅当 `!forceRearm && !wasDirty` 且指纹与精确闹钟权限均未变时，已在账本中且
         *   `remindAtMs` 一致的事件才进入 [AlarmSyncPlan.keptCandidates]，运行时校验
         *   `PendingIntent(FLAG_NO_CREATE)` 仍存活即可零 IPC 跳过重挂。
         */
        internal fun computeSyncPlan(
            payload: ReminderPayload,
            nowMs: Long,
            previousPayload: ReminderPayload?,
            previousCodes: Set<Int>,
            previousExact: Boolean?,
            currentExact: Boolean,
            wasDirty: Boolean,
            forceRearm: Boolean,
        ): AlarmSyncPlan {
            val armUntilMs = nowMs + SYSTEM_ALARM_WINDOW_MS
            val desired = LinkedHashMap<Int, ReminderEvent>()
            for (event in payload.events) {
                if (event.remindAtMs > nowMs + MIN_LEAD_MS && event.remindAtMs <= armUntilMs) {
                    desired[requestCodeFor(event.id)] = event
                }
            }
            val toCancel = previousCodes - desired.keys

            val canDiffReuse = !forceRearm &&
                !wasDirty &&
                previousPayload != null &&
                previousPayload.fingerprint == payload.fingerprint &&
                previousExact != null &&
                previousExact == currentExact
            val keptCandidates = if (canDiffReuse) {
                val prevById = HashMap<String, ReminderEvent>(previousPayload.events.size)
                for (prev in previousPayload.events) {
                    prevById[prev.id] = prev
                }
                val kept = HashSet<Int>(desired.size)
                for ((code, event) in desired) {
                    val prev = prevById[event.id]
                    if (code in previousCodes && prev != null && prev.remindAtMs == event.remindAtMs) {
                        kept.add(code)
                    }
                }
                kept
            } else {
                emptySet()
            }

            return AlarmSyncPlan(
                desired = desired,
                toCancel = toCancel,
                keptCandidates = keptCandidates,
            )
        }

        private const val RC_DAILY_RESYNC = 2001
        private const val RC_TEST = 2002
        private const val MIN_TEST_SECONDS = 5
        private const val MAX_TEST_SECONDS = 3600
    }
}
