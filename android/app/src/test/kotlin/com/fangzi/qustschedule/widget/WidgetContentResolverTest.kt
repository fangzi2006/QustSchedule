package com.fangzi.qustschedule.widget

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar

class WidgetContentResolverTest {

    private fun msOf(year: Int, month: Int, day: Int, hour: Int, minute: Int): Long =
        Calendar.getInstance().apply {
            clear()
            set(year, month - 1, day, hour, minute, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

    private fun sampleItem(
        id: String,
        title: String,
        startMs: Long,
        endMs: Long,
        kind: String = "course",
        colorIndex: Int = 0,
    ): TimelineItemData = TimelineItemData(
        kind = kind,
        id = id,
        title = title,
        location = "弘毅楼 101",
        teacher = "张老师",
        seatNumber = "",
        examForm = "",
        startPeriod = 1,
        endPeriod = 2,
        startLabel = "08:00",
        endLabel = "09:40",
        startMs = startMs,
        endMs = endMs,
        colorIndex = colorIndex,
        rescheduled = false,
    )

    private fun sampleSnapshot(
        signedIn: Boolean = true,
        days: List<DayPlanData> = emptyList(),
        upcomingExams: List<UpcomingExamData> = emptyList(),
    ): WidgetSnapshotModel = WidgetSnapshotModel(
        version = 1,
        signedIn = signedIn,
        termId = "2026-2027-1",
        termStartIso = "2026-09-07",
        maxWeek = 18,
        fingerprint = "fp-1",
        days = days,
        upcomingExams = upcomingExams,
        weeks = emptyList(),
        styles = emptyMap(),
    )

    private fun dummyTheme(isDark: Boolean): ResolvedWidgetTheme = ResolvedWidgetTheme(
        isDark = isDark,
        surfaceColor = 0,
        borderColor = 0,
        primaryTextColor = 0,
        secondaryTextColor = 0,
        tertiaryTextColor = 0,
        accentColor = 0,
        accentBgColor = 0,
        ongoingFgColor = 0,
        ongoingBgColor = 0,
        ongoingRowBgColor = 0,
        tomorrowFgColor = 0,
        tomorrowBgColor = 0,
        examBgColor = 0,
        examFgColor = 0,
        examCardBgColor = 0,
        examRowBgColor = 0,
        rescheduleFgColor = 0,
        rescheduleBgColor = 0,
        rescheduleDotColor = 0,
        neutralFgColor = 0,
        neutralBgColor = 0,
        neutralBarColor = 0,
        todayColumnHighlightColor = 0,
    )

    @Test
    fun formatTimeRange_handlesEmptyAndPartialLabels() {
        assertEquals("", WidgetContentResolver.formatTimeRange("", "09:40"))
        assertEquals("", WidgetContentResolver.formatTimeRange("   ", "09:40"))
        assertEquals("08:00", WidgetContentResolver.formatTimeRange(" 08:00 ", ""))
        assertEquals("08:00-09:40", WidgetContentResolver.formatTimeRange("08:00", "09:40"))
    }

    @Test
    fun courseColor_wrapsNegativeAndOverflowIndicesAcross9Pairs() {
        val light = dummyTheme(isDark = false)
        val dark = dummyTheme(isDark = true)
        assertEquals(light.courseColor(0), light.courseColor(9))
        assertEquals(light.courseColor(8), light.courseColor(-1))
        assertEquals(dark.courseColor(0), dark.courseColor(9))
        assertEquals(dark.courseColor(8), dark.courseColor(-1))
        assertFalse(light.courseColor(0) == dark.courseColor(0))
    }

    @Test
    fun resolveToday_signedOutAndStaleSnapshots() {
        val now = msOf(2026, 9, 7, 9, 0)
        val style = WidgetStyleData.defaultFor(KIND_TODAY)

        val signedOut = WidgetContentResolver.resolveToday(null, style, now)
        assertFalse(signedOut.signedIn)
        assertEquals("未登录", signedOut.headerRight)

        val staleSnapshot = sampleSnapshot(
            days = listOf(
                DayPlanData("2026-09-01", week = 1, weekday = 2, items = emptyList()),
            ),
        )
        val stale = WidgetContentResolver.resolveToday(staleSnapshot, style, now)
        assertTrue(stale.signedIn)
        assertTrue(stale.isStale)
        assertEquals("需刷新", stale.badgeText)
    }

    @Test
    fun resolveToday_respectsFinishedModeAndAutoSwitchTomorrow() {
        val c1 = sampleItem(
            id = "c1",
            title = "高等数学",
            startMs = msOf(2026, 9, 7, 8, 0),
            endMs = msOf(2026, 9, 7, 9, 40),
        )
        val c2 = sampleItem(
            id = "c2",
            title = "大学物理",
            startMs = msOf(2026, 9, 7, 10, 0),
            endMs = msOf(2026, 9, 7, 11, 40),
        )
        val exam = sampleItem(
            id = "e1",
            title = "物理期中",
            startMs = msOf(2026, 9, 7, 14, 0),
            endMs = msOf(2026, 9, 7, 16, 0),
            kind = "exam",
        )
        val tomorrowCourse = sampleItem(
            id = "c3",
            title = "线性代数",
            startMs = msOf(2026, 9, 8, 8, 0),
            endMs = msOf(2026, 9, 8, 9, 40),
        )
        val snapshot = sampleSnapshot(
            days = listOf(
                DayPlanData("2026-09-07", week = 1, weekday = 1, items = listOf(c1, c2, exam)),
                DayPlanData("2026-09-08", week = 1, weekday = 2, items = listOf(tomorrowCourse)),
            ),
        )

        // 09:50：c1 已结束，hide 模式只剩 c2（同时测试 showExams=false 过滤考试）
        val hideStyle = WidgetStyleData.defaultFor(KIND_TODAY).copy(
            finishedCourseMode = "hide",
            showExams = false,
        )
        val midDay = WidgetContentResolver.resolveToday(snapshot, hideStyle, msOf(2026, 9, 7, 9, 50))
        assertFalse(midDay.isTomorrow)
        assertEquals("剩1节", midDay.headerRight)
        assertEquals(listOf("c2"), midDay.items.map { it.id })

        // 17:00：今日已全部结束，开启 autoSwitchTomorrow 时自动预告明日课表
        val autoTomorrow = WidgetContentResolver.resolveToday(
            snapshot,
            WidgetStyleData.defaultFor(KIND_TODAY).copy(autoSwitchTomorrow = true),
            msOf(2026, 9, 7, 17, 0),
        )
        assertTrue(autoTomorrow.isTomorrow)
        assertEquals(listOf("c3"), autoTomorrow.items.map { it.id })

        // 17:00：关闭 autoSwitchTomorrow 时留在今日并显示「已结束」
        val stayToday = WidgetContentResolver.resolveToday(
            snapshot,
            WidgetStyleData.defaultFor(KIND_TODAY).copy(autoSwitchTomorrow = false),
            msOf(2026, 9, 7, 17, 0),
        )
        assertFalse(stayToday.isTomorrow)
        assertEquals("已结束", stayToday.headerRight)
    }

    @Test
    fun resolveNext_transitionsFromOngoingToUpcomingAndTomorrow() {
        val c1 = sampleItem(
            id = "c1",
            title = "高等数学",
            startMs = msOf(2026, 9, 7, 8, 0),
            endMs = msOf(2026, 9, 7, 9, 40),
        )
        val c2 = sampleItem(
            id = "c2",
            title = "线性代数",
            startMs = msOf(2026, 9, 8, 8, 0),
            endMs = msOf(2026, 9, 8, 9, 40),
        )
        val snapshot = sampleSnapshot(
            days = listOf(
                DayPlanData("2026-09-07", week = 1, weekday = 1, items = listOf(c1)),
                DayPlanData("2026-09-08", week = 1, weekday = 2, items = listOf(c2)),
            ),
        )
        val style = WidgetStyleData.defaultFor(KIND_NEXT)

        val ongoing = WidgetContentResolver.resolveNext(snapshot, style, msOf(2026, 9, 7, 8, 30))
        assertEquals(NextStatusKind.ONGOING, ongoing.statusKind)
        assertEquals("高等数学", ongoing.title)

        val tomorrow = WidgetContentResolver.resolveNext(snapshot, style, msOf(2026, 9, 7, 10, 0))
        assertEquals(NextStatusKind.TOMORROW, tomorrow.statusKind)
        assertEquals("线性代数", tomorrow.title)

        // 提前 300ms 落在 [endMs - 500ms, endMs) 区间时仍必须安排下课后的兜底刷新，不得跳过进入死区
        val nearEndNow = c1.endMs - 300L
        val plan = WidgetContentResolver.computeNextRefreshPlan(
            snapshot = snapshot,
            nowMs = nearEndNow,
            hasToday = true,
            hasNext = true,
            hasWeek = false,
        )
        assertEquals(nearEndNow + 5_000L, plan.triggerAtMs)
    }

    @Test
    fun todayLastItemExtraBottomDp_matchesTopMarginAndCornerClearance() {
        val base = WidgetStyleData.defaultFor(KIND_TODAY)
        // 宽卡舒适 r=20 (clearance=6.0 < baseV=10.0), 扣除容器 1dp → 9.0dp
        assertEquals(9.0f, TodayItemViewBinder.lastItemExtraBottomDp(base, isNarrow = false), 1e-4f)
        // 宽卡紧凑 r=20 (baseV=7.0), 扣除 1dp → 6.0dp
        assertEquals(
            6.0f,
            TodayItemViewBinder.lastItemExtraBottomDp(base.copy(density = "compact"), isNarrow = false),
            1e-4f,
        )
        // 窄卡紧凑大圆角 r=28 (clearance=8.4 > baseV=5.5), 扣除 1dp → 7.4dp
        assertEquals(
            7.4f,
            TodayItemViewBinder.lastItemExtraBottomDp(
                base.copy(density = "compact", cornerRadius = 28f),
                isNarrow = true,
            ),
            1e-4f,
        )
        // 0% 透明无外框 (containerBottomDp=0, clearance=0) → 直接对称 baseV=10.0dp / 窄卡 7.5dp
        assertEquals(
            10.0f,
            TodayItemViewBinder.lastItemExtraBottomDp(base.copy(backgroundOpacity = 0f), isNarrow = false),
            1e-4f,
        )
        assertEquals(
            7.5f,
            TodayItemViewBinder.lastItemExtraBottomDp(base.copy(backgroundOpacity = 0f), isNarrow = true),
            1e-4f,
        )
    }

    @Test
    fun cardShapeDrawableRes_mapsCornerRadiusIntoSixVectorTiers() {
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r8, WidgetBackgroundRenderer.cardShapeDrawableRes(0f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r8, WidgetBackgroundRenderer.cardShapeDrawableRes(8f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r12, WidgetBackgroundRenderer.cardShapeDrawableRes(12f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r16, WidgetBackgroundRenderer.cardShapeDrawableRes(16f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r20, WidgetBackgroundRenderer.cardShapeDrawableRes(20f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r24, WidgetBackgroundRenderer.cardShapeDrawableRes(24f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r28, WidgetBackgroundRenderer.cardShapeDrawableRes(28f))
        assertEquals(com.fangzi.qustschedule.R.drawable.widget_week_card_r28, WidgetBackgroundRenderer.cardShapeDrawableRes(40f))
    }
}
