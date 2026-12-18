package com.fangzi.qustschedule.widget

import android.content.SharedPreferences
import com.fangzi.qustschedule.R
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

private class InMemorySharedPreferences : SharedPreferences {
    private val map = HashMap<String, Any?>()
    var commitCount: Int = 0
        private set

    override fun getAll(): MutableMap<String, *> = HashMap(map)
    override fun getString(key: String?, defValue: String?): String? =
        (map[key] as? String) ?: defValue
    override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
        @Suppress("UNCHECKED_CAST") ((map[key] as? MutableSet<String>) ?: defValues)
    override fun getInt(key: String?, defValue: Int): Int =
        (map[key] as? Int) ?: defValue
    override fun getLong(key: String?, defValue: Long): Long =
        (map[key] as? Long) ?: defValue
    override fun getFloat(key: String?, defValue: Float): Float =
        (map[key] as? Float) ?: defValue
    override fun getBoolean(key: String?, defValue: Boolean): Boolean =
        (map[key] as? Boolean) ?: defValue
    override fun contains(key: String?): Boolean = map.containsKey(key)

    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private val pending = HashMap<String, Any?>()
        private val removals = HashSet<String>()
        private var clearAll = false

        override fun putString(key: String?, value: String?): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = value
            }
            return this
        }

        override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = values?.let { HashSet(it) }
            }
            return this
        }

        override fun putInt(key: String?, value: Int): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = value
            }
            return this
        }

        override fun putLong(key: String?, value: Long): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = value
            }
            return this
        }

        override fun putFloat(key: String?, value: Float): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = value
            }
            return this
        }

        override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor {
            if (key != null) {
                removals.remove(key)
                pending[key] = value
            }
            return this
        }

        override fun remove(key: String?): SharedPreferences.Editor {
            if (key != null) {
                pending.remove(key)
                removals.add(key)
            }
            return this
        }

        override fun clear(): SharedPreferences.Editor {
            clearAll = true
            pending.clear()
            removals.clear()
            return this
        }

        private fun flush() {
            if (clearAll) map.clear()
            for (k in removals) map.remove(k)
            for ((k, v) in pending) {
                if (v == null) map.remove(k) else map[k] = v
            }
        }

        override fun commit(): Boolean {
            flush()
            commitCount++
            return true
        }

        override fun apply() {
            flush()
        }
    }

    override fun registerOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) {}

    override fun unregisterOnSharedPreferenceChangeListener(
        listener: SharedPreferences.OnSharedPreferenceChangeListener?,
    ) {}
}

class WidgetStoreAndWeekBuilderTest {

    @Before
    fun setUp() {
        WidgetStore.resetCacheForTest()
    }

    private fun sampleSnapshotJson(
        fingerprint: String = "fp_01",
        todayOpacity: Double = 1.0,
        weekOpacity: Double = 1.0,
        cornerRadius: Double = 20.0,
        fontScale: Double = 1.0,
    ): String = """
        {
          "v": 1,
          "signedIn": true,
          "termId": "2026-2027-1",
          "termStartIso": "2026-09-07",
          "maxWeek": 18,
          "fingerprint": "$fingerprint",
          "days": [],
          "upcomingExams": [],
          "weeks": [
            {
              "week": 1,
              "startDateIso": "2026-09-07",
              "dayLabels": ["9/7", "9/8", "9/9", "9/10", "9/11", "9/12", "9/13"],
              "maxSection": 10,
              "sectionStarts": [],
              "sectionEnds": [],
              "blocks": []
            }
          ],
          "styles": {
            "today": {
              "backgroundOpacity": $todayOpacity,
              "cornerRadius": $cornerRadius,
              "fontScale": $fontScale
            },
            "week": {
              "backgroundOpacity": $weekOpacity
            }
          }
        }
    """.trimIndent()

    @Test
    fun widgetSnapshotParse_clampsStylesDefaultsAndIsolatesKindSignatures() {
        assertNull(WidgetSnapshotModel.parse(""))
        assertNull(WidgetSnapshotModel.parse("{invalid"))

        val clamped = WidgetSnapshotModel.parse(
            sampleSnapshotJson(todayOpacity = 5.0, cornerRadius = 99.0, fontScale = 0.2),
        )
        assertNotNull(clamped)
        val todayStyle = clamped!!.styleOf(KIND_TODAY)
        val weekStyle = clamped.styleOf(KIND_WEEK)
        assertEquals(1.0f, todayStyle.backgroundOpacity, 1e-4f)
        assertEquals(28.0f, todayStyle.cornerRadius, 1e-4f)
        assertEquals(0.75f, todayStyle.fontScale, 1e-4f)
        assertTrue(todayStyle.showTeacher)
        assertFalse(weekStyle.showTeacher)

        // 修改 today 样式仅改变 KIND_TODAY 签名，不影响 KIND_WEEK 签名。
        val otherToday = WidgetSnapshotModel.parse(
            sampleSnapshotJson(todayOpacity = 0.5, weekOpacity = 1.0),
        )!!
        assertNotEquals(clamped.kindSignature(KIND_TODAY), otherToday.kindSignature(KIND_TODAY))
        assertEquals(clamped.kindSignature(KIND_WEEK), otherToday.kindSignature(KIND_WEEK))
    }

    @Test
    fun widgetStore_deduplicatesHotColdAndSemanticWritesAndSkipsSameMeta() {
        val prefs = InMemorySharedPreferences()
        val json1 = sampleSnapshotJson(fingerprint = "fp_same")

        // 1) 首次落盘：commit 1 次
        val saved1 = WidgetStore.saveSnapshotWithPrefs(prefs, json1)
        assertNotNull(saved1)
        assertEquals(1, prefs.commitCount)

        // 2) 热内存命中同串：0 次额外 commit
        val saved2 = WidgetStore.saveSnapshotWithPrefs(prefs, json1)
        assertEquals(saved1, saved2)
        assertEquals(1, prefs.commitCount)

        // 3) 模拟冷启动清内存缓存后写入同串：命中磁盘原文比对，0 次额外 commit 且回填内存缓存
        WidgetStore.resetCacheForTest()
        val saved3 = WidgetStore.saveSnapshotWithPrefs(prefs, json1)
        assertEquals(saved1, saved3)
        assertEquals(1, prefs.commitCount)

        // 4) 仅空白变化但语义与指纹一致：0 次额外 commit
        val prettySame = "$json1\n"
        val saved4 = WidgetStore.saveSnapshotWithPrefs(prefs, prettySame)
        assertEquals(saved1, saved4)
        assertEquals(1, prefs.commitCount)

        // 5) 内容变更：触发第 2 次 commit，并可完整读回
        val json2 = sampleSnapshotJson(fingerprint = "fp_next", weekOpacity = 0.6)
        val saved5 = WidgetStore.saveSnapshotWithPrefs(prefs, json2)
        assertNotNull(saved5)
        assertEquals(2, prefs.commitCount)
        assertEquals("fp_next", WidgetStore.loadSnapshotWithPrefs(prefs)?.fingerprint)

        // 6) Meta 同值跳过 commit，变更时才写
        WidgetStore.saveTodayHeaderSigWithPrefs(prefs, 7, "sigA")
        WidgetStore.saveTodayHeaderSigWithPrefs(prefs, 7, "sigA")
        WidgetStore.saveTodayWidthDpWithPrefs(prefs, 7, 260)
        WidgetStore.saveTodayWidthDpWithPrefs(prefs, 7, 260)
        WidgetStore.saveLastWeekRenderDateIsoWithPrefs(prefs, "2026-09-07")
        WidgetStore.saveLastWeekRenderDateIsoWithPrefs(prefs, "2026-09-07")
        assertEquals(5, prefs.commitCount)

        // 7) clear 清理快照与内存缓存
        WidgetStore.clearWithPrefs(prefs)
        assertNull(WidgetStore.loadSnapshotWithPrefs(prefs))
    }

    @Test
    fun weekGridBuilder_metricsLayoutsAndLongSpanConflictLanesMatchDartSpec() {
        // 1) 6 档圆角量化公式对齐 Dart
        assertEquals(8f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(8f), 1e-4f)
        assertEquals(12f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(10f), 1e-4f)
        assertEquals(16f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(15f), 1e-4f)
        assertEquals(20f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(20f), 1e-4f)
        assertEquals(24f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(25f), 1e-4f)
        assertEquals(28f, WidgetBackgroundRenderer.quantizedCornerRadiusDp(28f), 1e-4f)

        // 2) 轴宽与可用宽高扣减（6dp 宽 / 5dp 高）
        assertEquals(0f, WeekGridRemoteViewsBuilder.weekAxisWidthDp(false, 1.0f), 1e-4f)
        assertEquals(18f, WeekGridRemoteViewsBuilder.weekAxisWidthDp(true, 1.0f), 1e-4f)
        assertEquals(18.4f, WeekGridRemoteViewsBuilder.weekAxisWidthDp(true, 1.2f), 1e-4f)
        val (availW, availH) = WeekGridRemoteViewsBuilder.computeAvailableBlockSizeDp(50f, 24f, 8)
        assertEquals(44f, availW, 1e-4f)
        assertEquals(187f, availH, 1e-4f)

        // 3) 完整支持 1..14 节单块与多栏簇布局，不再在 6 节截断
        val distinctBlocks = (1..14).map { WeekGridRemoteViewsBuilder.blockLayoutForSpan(it) }.toSet()
        val distinctClusters = (1..14).map { WeekGridRemoteViewsBuilder.clusterLayoutForSpan(it) }.toSet()
        assertEquals(14, distinctBlocks.size)
        assertEquals(14, distinctClusters.size)
        assertEquals(R.layout.widget_week_block_w8, WeekGridRemoteViewsBuilder.blockLayoutForSpan(8))
        assertEquals(R.layout.widget_week_block_w14, WeekGridRemoteViewsBuilder.blockLayoutForSpan(14))
        assertEquals(R.layout.widget_week_cluster_w10, WeekGridRemoteViewsBuilder.clusterLayoutForSpan(10))

        // 4) 链式重叠 + >6 节超长重叠簇的聚类与贪心泳道
        fun block(id: String, s: Int, e: Int, idx: Int = 0) = WeekBlockData(
            id = id,
            name = id,
            location = "",
            teacher = "",
            day = 1,
            startPeriod = s,
            endPeriod = e,
            conflictIndex = idx,
            conflictTotal = 2,
            colorIndex = 0,
            rescheduled = false,
        )
        val clusters = WeekGridRemoteViewsBuilder.buildDayClusters(
            listOf(
                block("a", 1, 2, 0),
                block("b", 2, 3, 1),
                block("c", 3, 4, 2),
                block("long1", 5, 12, 0),
                block("long2", 6, 13, 1),
            ),
            maxSection = 14,
        )
        assertEquals(2, clusters.size)
        val lanes1 = WeekGridRemoteViewsBuilder.buildConflictLanes(clusters[0].blocks, 14)
        assertEquals(2, lanes1.size)
        assertEquals(listOf("a", "c"), lanes1[0].map { it.id })
        assertEquals(listOf("b"), lanes1[1].map { it.id })

        val lanes2 = WeekGridRemoteViewsBuilder.buildConflictLanes(clusters[1].blocks, 14)
        assertEquals(2, lanes2.size)
        assertEquals(9, clusters[1].endPeriod - clusters[1].startPeriod + 1)
    }

    @Test
    fun solveCourseBlockPlanCore_followsShrinkBackfillAndCap12Rules() {
        val titleH = 10f
        val detailH = 8f
        val gap = 1f

        // 1) 空间充裕：全量展示且余量释放追加至 titleLines（上限 12）
        val spacious = WeekGridRemoteViewsBuilder.solveCourseBlockPlanCore(
            titleNeeded = 2,
            titleSingleLineH = titleH,
            teacherNeeded = 1,
            locationNeeded = 2,
            availH = 200f,
            fieldGap = gap,
            titleHeight = { it * titleH },
            teacherHeight = { it * detailH },
            locationHeight = { it * detailH },
        )
        assertEquals(12, spacious.titleLines)
        assertEquals(1, spacious.teacherLines)
        assertEquals(2, spacious.locationLines)

        // 2) 中度紧缩：仅够 1 行课名 + 1 行地点（10 + 1 + 8 = 19）→ 优先保地点、砍掉教师
        val tight = WeekGridRemoteViewsBuilder.solveCourseBlockPlanCore(
            titleNeeded = 2,
            titleSingleLineH = titleH,
            teacherNeeded = 1,
            locationNeeded = 2,
            availH = 19.5f,
            fieldGap = gap,
            titleHeight = { it * titleH },
            teacherHeight = { it * detailH },
            locationHeight = { it * detailH },
        )
        assertEquals(1, tight.titleLines)
        assertEquals(0, tight.teacherLines)
        assertEquals(1, tight.locationLines)

        // 3) 极窄高度：连 1 行课名都放不下 → 全清零
        val tiny = WeekGridRemoteViewsBuilder.solveCourseBlockPlanCore(
            titleNeeded = 1,
            titleSingleLineH = titleH,
            teacherNeeded = 1,
            locationNeeded = 1,
            availH = 5f,
            fieldGap = gap,
            titleHeight = { it * titleH },
            teacherHeight = { it * detailH },
            locationHeight = { it * detailH },
        )
        assertEquals(0, tiny.titleLines)
        assertEquals(0, tiny.teacherLines)
        assertEquals(0, tiny.locationLines)
    }

    @Test
    fun nextClassLayoutSpec_handlesUltraCompactStripAndSpaciousTall() {
        val style = WidgetStyleData.defaultFor(KIND_NEXT)
        val ongoingVm = NextWidgetViewModel(
            signedIn = true,
            statusKind = NextStatusKind.ONGOING,
            badge = "正在上课",
            shortBadge = "上课中",
            title = "单片机原理及应用A",
            timeText = "10:25-12:00",
            dateHint = "",
            subtitle = "M1-215 · 王老师",
            colorIndex = 1,
        )

        // 极窄条（< 170dp, h < 60dp）：用 shortBadge、截断结束时间仅留开始时间、padV = 4dp
        val ultra = NextClassWidgetProvider.resolveLayoutSpec(164, 56, style, ongoingVm)
        assertTrue(ultra.isStrip)
        assertTrue(ultra.isUltraCompactStrip)
        assertEquals("上课中", ultra.badgeText)
        assertEquals("10:25", ultra.stripTimeText)
        assertEquals(4.0f, ultra.padVDp, 1e-4f)

        // 4×1 常规条（336×76）：完整 badge 与起止时间
        val wideStrip = NextClassWidgetProvider.resolveLayoutSpec(336, 76, style, ongoingVm)
        assertTrue(wideStrip.isStrip)
        assertFalse(wideStrip.isUltraCompactStrip)
        assertEquals("正在上课", wideStrip.badgeText)
        assertEquals("10:25-12:00", wideStrip.stripTimeText)
        assertEquals(6.0f, wideStrip.padVDp, 1e-4f)

        // 考试超窄条 vs 常规条：超窄仅留日期 md，常规显示 "$md $startHm"
        val examVm = ongoingVm.copy(
            statusKind = NextStatusKind.EXAM_UPCOMING,
            badge = "考试倒计时 3天",
            shortBadge = "3天后考",
            timeText = "14:00-16:00",
            dateHint = "9/12 周六",
        )
        assertEquals("9/12", NextClassWidgetProvider.resolveLayoutSpec(180, 72, style, examVm).stripTimeText)
        assertEquals("9/12 14:00", NextClassWidgetProvider.resolveLayoutSpec(300, 72, style, examVm).stripTimeText)

        // 宽大 4×2 竖卡（>= 220dp）：isSpaciousTall
        val spacious = NextClassWidgetProvider.resolveLayoutSpec(260, 140, style, ongoingVm)
        assertFalse(spacious.isStrip)
        assertTrue(spacious.isSpaciousTall)
        assertEquals(15.0f, spacious.titleDp, 1e-4f)
        assertEquals(12.5f, spacious.timeDp, 1e-4f)
    }
}
