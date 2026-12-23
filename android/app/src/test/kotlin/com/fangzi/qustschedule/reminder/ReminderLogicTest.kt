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

    @Test
    fun computeSyncPlan_reusesUnchangedAlarmsAndInvalidatesOnChange() {
        val now = 1_700_000_000_000L
        val e1 = ReminderEvent(
            id = "e_1",
            name = "高等数学",
            teacher = "张老师",
            location = "101",
            startMs = now + 3_600_000L,
            endMs = now + 7_200_000L,
            remindAtMs = now + 3_000_000L,
            startPeriod = 1,
            endPeriod = 2,
            week = 1,
        )
        val e2 = ReminderEvent(
            id = "e_2",
            name = "大学物理",
            teacher = "王老师",
            location = "202",
            startMs = now + 86_400_000L,
            endMs = now + 90_000_000L,
            remindAtMs = now + 85_800_000L,
            startPeriod = 3,
            endPeriod = 4,
            week = 1,
        )
        val payload = ReminderPayload(
            version = 1,
            generatedAtMs = now,
            leadMinutes = 10,
            fingerprint = "fp-same",
            style = ReminderPayload.STYLE_BANNER,
            events = listOf(e1, e2),
        )
        val c1 = ReminderScheduler.requestCodeFor(e1.id)
        val c2 = ReminderScheduler.requestCodeFor(e2.id)
        val staleCode = ReminderScheduler.requestCodeFor("e_removed")

        // 同指纹、同精确权限且非脏态：e1 已在账本且时间一致应进入 keptCandidates，
        // e2 不在旧账本需新挂，staleCode 进入 toCancel。
        val diffPlan = ReminderScheduler.computeSyncPlan(
            payload = payload,
            nowMs = now,
            previousPayload = payload,
            previousCodes = setOf(c1, staleCode),
            previousExact = true,
            currentExact = true,
            wasDirty = false,
            forceRearm = false,
        )
        assertEquals(setOf(c1, c2), diffPlan.desired.keys)
        assertEquals(setOf(staleCode), diffPlan.toCancel)
        assertEquals(setOf(c1), diffPlan.keptCandidates)

        // 指纹变更 / 精确闹钟权限变更 / dirty / forceRearm 时必须清零 keptCandidates 强制重挂。
        val changedFp = ReminderScheduler.computeSyncPlan(
            payload = payload.copy(fingerprint = "fp-new"),
            nowMs = now,
            previousPayload = payload,
            previousCodes = setOf(c1, c2),
            previousExact = true,
            currentExact = true,
            wasDirty = false,
            forceRearm = false,
        )
        assertTrue(changedFp.keptCandidates.isEmpty())

        val changedExact = ReminderScheduler.computeSyncPlan(
            payload = payload,
            nowMs = now,
            previousPayload = payload,
            previousCodes = setOf(c1, c2),
            previousExact = false,
            currentExact = true,
            wasDirty = false,
            forceRearm = false,
        )
        assertTrue(changedExact.keptCandidates.isEmpty())

        val dirtyPlan = ReminderScheduler.computeSyncPlan(
            payload = payload,
            nowMs = now,
            previousPayload = payload,
            previousCodes = setOf(c1, c2),
            previousExact = true,
            currentExact = true,
            wasDirty = true,
            forceRearm = false,
        )
        assertTrue(dirtyPlan.keptCandidates.isEmpty())

        val forcedPlan = ReminderScheduler.computeSyncPlan(
            payload = payload,
            nowMs = now,
            previousPayload = payload,
            previousCodes = setOf(c1, c2),
            previousExact = true,
            currentExact = true,
            wasDirty = false,
            forceRearm = true,
        )
        assertTrue(forcedPlan.keptCandidates.isEmpty())
    }

    @Test
    fun reminderPayloadParse_acceptsValidBannerAndFluidAndClampsEndMs() {
        val validJson = """
            {
              "v": 1,
              "generatedAtMs": 1700000000000,
              "leadMinutes": 10,
              "fingerprint": "abcdef12",
              "style": "fluid",
              "events": [
                {
                  "id": "ev_1",
                  "name": "高等数学",
                  "teacher": "张老师",
                  "location": "M1-101",
                  "startMs": 1700003600000,
                  "endMs": 1700003000000,
                  "remindAtMs": 1700003000000,
                  "startPeriod": 1,
                  "endPeriod": 2,
                  "week": 3
                }
              ]
            }
        """.trimIndent()
        val parsed = ReminderPayload.parse(validJson)
        assertEquals(1, parsed.version)
        assertEquals(10, parsed.leadMinutes)
        assertEquals("abcdef12", parsed.fingerprint)
        assertEquals(ReminderPayload.STYLE_FLUID, parsed.style)
        assertEquals(1, parsed.events.size)
        val ev = parsed.events[0]
        assertEquals("ev_1", ev.id)
        // endMs < startMs 时安全夹紧至 startMs
        assertEquals(ev.startMs, ev.endMs)

        // 缺失 style 字段时默认回退 STYLE_BANNER
        val defaultStyleJson = """
            {
              "v": 1,
              "generatedAtMs": 1700000000000,
              "leadMinutes": 15,
              "fingerprint": "fp2",
              "events": []
            }
        """.trimIndent()
        assertEquals(ReminderPayload.STYLE_BANNER, ReminderPayload.parse(defaultStyleJson).style)
    }

    @Test
    fun reminderPayloadParse_rejectsMalformedAndOutOfRangePayloads() {
        val badPayloads = listOf(
            "not-json",
            """{"v":0,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a"}""",
            """{"v":2,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a"}""",
            """{"v":1,"generatedAtMs":0,"leadMinutes":10,"fingerprint":"a"}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":0,"fingerprint":"a"}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":181,"fingerprint":"a"}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":""}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","style":"popup"}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","events":["bad"]}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","events":[{"id":"","startMs":2000,"endMs":3000,"remindAtMs":1000,"startPeriod":1,"endPeriod":2}]}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","events":[{"id":"e1","startMs":2000,"endMs":3000,"remindAtMs":2000,"startPeriod":1,"endPeriod":2}]}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","events":[{"id":"e1","startMs":2000,"endMs":3000,"remindAtMs":1000,"startPeriod":3,"endPeriod":2}]}""",
            """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"a","events":[{"id":"dup","startMs":2000,"endMs":3000,"remindAtMs":1000,"startPeriod":1,"endPeriod":2},{"id":"dup","startMs":4000,"endMs":5000,"remindAtMs":3000,"startPeriod":3,"endPeriod":4}]}""",
        )
        for (raw in badPayloads) {
            var threw = false
            try {
                ReminderPayload.parse(raw)
            } catch (_: ReminderPayloadException) {
                threw = true
            }
            assertTrue("Expected ReminderPayloadException for: $raw", threw)
        }

        // 超过 MAX_EVENTS (200) 必须整体拒绝
        val manyEvents = (1..(ReminderPayload.MAX_EVENTS + 1)).joinToString(",") { idx ->
            """{"id":"e_$idx","startMs":2000,"endMs":3000,"remindAtMs":1000,"startPeriod":1,"endPeriod":2}"""
        }
        var overflowThrew = false
        try {
            ReminderPayload.parse(
                """{"v":1,"generatedAtMs":1,"leadMinutes":10,"fingerprint":"fp","events":[$manyEvents]}""",
            )
        } catch (_: ReminderPayloadException) {
            overflowThrew = true
        }
        assertTrue("Expected overflow rejection above MAX_EVENTS", overflowThrew)
    }
}
