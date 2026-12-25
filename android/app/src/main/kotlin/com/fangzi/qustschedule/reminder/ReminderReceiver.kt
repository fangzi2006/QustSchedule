package com.fangzi.qustschedule.reminder

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * 闹钟到点：先核对"这条闹钟还属于当前课表吗"，再按形态发通知/起卡片。
 *
 * 校验三件套（指纹 + 事件 id + 时刻）缺一不可：闹钟是按绝对毫秒挂的，改课表、
 * 改提前量、改时区之后旧闹钟仍可能在系统里。对不上的直接丢弃并按当前 payload
 * 重排——宁可少响一条，也不要按旧课表误响。
 *
 * 耗时部分用 `goAsync()` 包住：广播默认只有 10 秒，起前台服务/重排都可能超时，
 * 一旦被系统判定超时，进程会被直接冻结，后面的闹钟全丢。
 */
class ReminderReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        when (action) {
            ACTION_TEST,
            ACTION_DISMISS,
            ACTION_FLUID_STOP,
            ACTION_REMIND -> Unit
            else -> return
        }
        ReminderWorker.runBroadcastAsync(this, TAG) {
            when (action) {
                ACTION_TEST -> handleTest(context, intent)

                // 流体云到点收起兜底闹钟（以及旧版本遗留的 ACTION_DISMISS）
                ACTION_DISMISS -> {
                    ReminderNotifier.cancelBanner(context)
                    ReminderFluidService.stop(context)
                    Log.i(TAG, "reminder dismissed by alarm action=$action")
                }

                ACTION_FLUID_STOP -> {
                    ReminderFluidService.stop(context)
                    Log.i(TAG, "reminder dismissed by alarm action=$action")
                }

                ACTION_REMIND -> handleRemind(context, intent)
            }
        }
    }

    private fun handleRemind(context: Context, intent: Intent) {
        val eventId = intent.getStringExtra(EXTRA_EVENT_ID)
        val fingerprint = intent.getStringExtra(EXTRA_FINGERPRINT)
        val expected = intent.getLongExtra(EXTRA_REMIND_AT_MS, 0L)
        val code = intent.getIntExtra(EXTRA_REQUEST_CODE, 0)
        if (eventId.isNullOrEmpty() || fingerprint.isNullOrEmpty() || expected <= 0L) {
            Log.w(TAG, "malformed alarm, ignored")
            return
        }

        val store = ReminderStore(context)
        val payload = store.loadPayload()
        if (payload == null) {
            Log.w(TAG, "payload missing while firing id=$eventId")
            return
        }
        val scheduler = ReminderScheduler(context)
        if (fingerprint != payload.fingerprint) {
            Log.w(
                TAG,
                "stale alarm fingerprint=$fingerprint current=${payload.fingerprint}, resyncing",
            )
            scheduler.rescheduleFromStore(forceRearm = true)
            return
        }
        val event = payload.events.firstOrNull { it.id == eventId }
        if (event == null) {
            Log.w(TAG, "event $eventId no longer in payload, resyncing")
            scheduler.rescheduleFromStore(forceRearm = true)
            return
        }
        if (kotlin.math.abs(event.remindAtMs - expected) > 1000L) {
            Log.w(
                TAG,
                "alarm time $expected does not match current event time ${event.remindAtMs}, resyncing",
            )
            scheduler.rescheduleFromStore(forceRearm = true)
            return
        }

        val actual = System.currentTimeMillis()
        val earlyMs = event.remindAtMs - actual
        val rearmCount = intent.getIntExtra(EXTRA_EARLY_REARM_COUNT, 0)
        if (shouldInterceptEarlyFire(event.remindAtMs, actual, rearmCount)) {
            if (scheduler.rearmEarly(event, payload.fingerprint, rearmCount + 1)) {
                Log.w(
                    TAG,
                    "early alarm intercepted id=$eventId earlyMs=$earlyMs " +
                        "attempt=${rearmCount + 1}/$MAX_EARLY_REARM_ATTEMPTS",
                )
                return
            }
        }
        if (actual >= event.startMs) {
            if (code != 0) store.removeAlarmCode(code)
            scheduler.topUpWindowFromStore()
            Log.i(
                TAG,
                "skipped late alarm id=$eventId startMs=${event.startMs} " +
                    "actual=$actual lateMs=${actual - event.startMs}",
            )
            return
        }

        val fluid = payload.style == ReminderPayload.STYLE_FLUID
        var posted = false
        if (fluid) {
            val started = ReminderFluidService.start(
                context,
                event,
            )
            if (!started) {
                Log.w(TAG, "fluid service start rejected, falling back to banner notification")
                posted = ReminderNotifier.show(context, event, payload.leadMinutes)
            } else {
                posted = true
            }
        } else {
            posted = ReminderNotifier.show(context, event, payload.leadMinutes)
        }
        if (code != 0) store.removeAlarmCode(code)
        scheduler.topUpWindowFromStore()
        Log.i(
            TAG,
            "fired id=$eventId style=${payload.style} expected=$expected " +
                "actual=$actual deltaMs=${actual - expected} " +
                "fluid=$fluid posted=$posted",
        )
    }

    /** 诊断页"测试提醒"：不读 payload，直接发一条示例。 */
    private fun handleTest(context: Context, intent: Intent) {
        val style = intent.getStringExtra(EXTRA_TEST_STYLE)
            ?: ReminderPayload.STYLE_BANNER
        val event = ReminderSamples.event(TEST_LEAD_MINUTES)
        if (style == ReminderPayload.STYLE_FLUID) {
            val started = ReminderFluidService.start(context, event)
            if (!started) {
                ReminderNotifier.show(context, event, TEST_LEAD_MINUTES)
            }
        } else if (!ReminderNotifier.show(context, event, TEST_LEAD_MINUTES)) {
            Log.w(TAG, "test reminder not posted: notification unavailable")
        }
        Log.i(TAG, "test reminder fired style=$style")
    }

    companion object {
        const val TAG = "ReminderReceiver"
        const val ACTION_REMIND = "com.fangzi.qustschedule.action.REMIND"
        const val ACTION_TEST = "com.fangzi.qustschedule.action.TEST_REMIND"
        const val ACTION_DISMISS = "com.fangzi.qustschedule.action.DISMISS"
        const val ACTION_FLUID_STOP = "com.fangzi.qustschedule.action.FLUID_STOP"
        const val EXTRA_EVENT_ID = "event_id"
        const val EXTRA_FINGERPRINT = "fingerprint"
        const val EXTRA_REMIND_AT_MS = "remind_at_ms"
        const val EXTRA_REQUEST_CODE = "request_code"
        const val EXTRA_EARLY_REARM_COUNT = "early_rearm_count"
        const val EXTRA_TEST_STYLE = "test_style"

        /** 早到拦截阈值：系统提前超过 15 秒投递时重挂回原定时刻。 */
        internal const val EARLY_FIRE_TOLERANCE_MS = 15_000L

        /** 单条事件最多早到重挂次数，超限直接放行以防死循环或漏提醒。 */
        internal const val MAX_EARLY_REARM_ATTEMPTS = 2

        /** 判定本次广播是否属于系统过早投递且仍允许重挂。 */
        internal fun shouldInterceptEarlyFire(
            remindAtMs: Long,
            nowMs: Long,
            rearmCount: Int,
        ): Boolean =
            (remindAtMs - nowMs) > EARLY_FIRE_TOLERANCE_MS &&
                rearmCount < MAX_EARLY_REARM_ATTEMPTS

        /** 测试提醒的展示用提前量：与正式排程无关，只影响文案。 */
        private const val TEST_LEAD_MINUTES = 10
    }
}
