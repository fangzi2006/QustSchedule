package com.fangzi.qustschedule.reminder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ReminderLogicTest {

    @Test
    fun requestCodeFor_isStableAndNeverEntersReservedRange() {
        val samples = listOf(
            "",
            "a",
            "2026-09-07|1-2|高等数学",
            "2026-09-07|3-4|大学物理",
            "polygenelubricants", // hashCode() == Int.MIN_VALUE
            "GydZG_", // 负 hash 边界
        )
        for (id in samples) {
            val code = ReminderScheduler.requestCodeFor(id)
            assertTrue("code=$code for '$id' must be >= 10000", code >= ReminderScheduler.MIN_EVENT_REQUEST_CODE)
            assertTrue("code=$code for '$id' must be positive", code > 0)
            assertEquals("same id must produce stable code", code, ReminderScheduler.requestCodeFor(id))
        }
    }

    @Test
    fun shouldInterceptEarlyFire_respectsToleranceAndMaxAttempts() {
        val target = 1_700_000_000_000L
        val tolerance = ReminderReceiver.EARLY_FIRE_TOLERANCE_MS

        // 恰好 15 秒或更接近目标时间：直接放行，不拦截
        assertFalse(ReminderReceiver.shouldInterceptEarlyFire(target, target - tolerance, 0))
        assertFalse(ReminderReceiver.shouldInterceptEarlyFire(target, target, 0))
        assertFalse(ReminderReceiver.shouldInterceptEarlyFire(target, target + 5_000L, 0))

        // 提前超过 15 秒且未超重挂次数上限：拦截重挂
        assertTrue(ReminderReceiver.shouldInterceptEarlyFire(target, target - tolerance - 1L, 0))
        assertTrue(ReminderReceiver.shouldInterceptEarlyFire(target, target - 60_000L, 1))

        // 达到最大重挂次数（2 次）后强制放行，防止死循环或漏提醒
        assertFalse(
            ReminderReceiver.shouldInterceptEarlyFire(
                target,
                target - 60_000L,
                ReminderReceiver.MAX_EARLY_REARM_ATTEMPTS,
            ),
        )
        assertFalse(
            ReminderReceiver.shouldInterceptEarlyFire(
                target,
                target - 60_000L,
                ReminderReceiver.MAX_EARLY_REARM_ATTEMPTS + 1,
            ),
        )
    }
}
