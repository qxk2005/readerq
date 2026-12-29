package ai.qiuyang.readerq

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

enum class WidgetLayoutMode {
    MINI,
    COMPACT,
    FULL,
    BROADSHEET,
}

/**
 * Responsive NYT Book Review-style "读客日报 · ReaderQ" AppWidget tailored for ColorOS 17 & Android.
 * Synchronizes 1:1 with iOS `ReaderQNewspaperWidget.swift` aesthetics:
 *  - Symmetric double-rule masthead with full date & weekday
 *  - Hybrid cover strategy: real article cover image first, 8 curated museum masterpieces fallback
 *  - Double-mat engraving frame & vermilion pull-quote box
 *  - Live 4-theme palette synchronization (`light / sepia / zen / dark`)
 *  - 4 independent picker sizes: 2x2 Mini / 4x2 Compact / 4x4 Full / 4x6 Broadsheet
 */
open class ReaderQNewspaperWidgetProvider(
    private val defaultMode: WidgetLayoutMode,
) : AppWidgetProvider() {

    // Public no-arg constructor required by Android framework BroadcastReceiver instantiation.
    constructor() : this(WidgetLayoutMode.COMPACT)

    companion object {
        const val ACTION_REFRESH_WIDGET = "ai.qiuyang.readerq.action.REFRESH_WIDGET"
        private const val MINI_MAX_WIDTH_DP = 210
        private const val FULL_MIN_HEIGHT_DP = 220
        private const val BROADSHEET_MIN_HEIGHT_DP = 350
        private val refreshExecutor = Executors.newSingleThreadExecutor()

        val ALL_PROVIDERS: List<Pair<Class<out ReaderQNewspaperWidgetProvider>, WidgetLayoutMode>> = listOf(
            ReaderQNewspaperMiniWidgetProvider::class.java to WidgetLayoutMode.MINI,
            ReaderQNewspaperWidgetProvider::class.java to WidgetLayoutMode.COMPACT,
            ReaderQNewspaperFullWidgetProvider::class.java to WidgetLayoutMode.FULL,
            ReaderQNewspaperBroadsheetWidgetProvider::class.java to WidgetLayoutMode.BROADSHEET,
        )

        fun providerClassForSize(size: String): Class<out ReaderQNewspaperWidgetProvider> {
            return when (size.trim().lowercase(Locale.ROOT)) {
                "mini", "2x2" -> ReaderQNewspaperMiniWidgetProvider::class.java
                "full", "4x4" -> ReaderQNewspaperFullWidgetProvider::class.java
                "broadsheet", "4x6", "tall" -> ReaderQNewspaperBroadsheetWidgetProvider::class.java
                else -> ReaderQNewspaperWidgetProvider::class.java
            }
        }

        fun layoutModeForSize(size: String): WidgetLayoutMode {
            return when (size.trim().lowercase(Locale.ROOT)) {
                "mini", "2x2" -> WidgetLayoutMode.MINI
                "full", "4x4" -> WidgetLayoutMode.FULL
                "broadsheet", "4x6", "tall" -> WidgetLayoutMode.BROADSHEET
                else -> WidgetLayoutMode.COMPACT
            }
        }

        fun getInstalledWidgetCounts(context: Context): Map<String, Int> {
            val manager = AppWidgetManager.getInstance(context)
            val mini = manager.getAppWidgetIds(
                ComponentName(context, ReaderQNewspaperMiniWidgetProvider::class.java),
            ).size
            val compact = manager.getAppWidgetIds(
                ComponentName(context, ReaderQNewspaperWidgetProvider::class.java),
            ).size
            val full = manager.getAppWidgetIds(
                ComponentName(context, ReaderQNewspaperFullWidgetProvider::class.java),
            ).size
            val broadsheet = manager.getAppWidgetIds(
                ComponentName(context, ReaderQNewspaperBroadsheetWidgetProvider::class.java),
            ).size
            return mapOf(
                "mini" to mini,
                "compact" to compact,
                "full" to full,
                "broadsheet" to broadsheet,
                "total" to (mini + compact + full + broadsheet),
            )
        }

        fun refreshAllWidgets(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for ((providerClass, mode) in ALL_PROVIDERS) {
                val component = ComponentName(context, providerClass)
                val ids = manager.getAppWidgetIds(component)
                if (ids.isEmpty()) continue
                for (id in ids) {
                    val opts = manager.getAppWidgetOptions(id)
                    updateSingleWidget(context, manager, id, opts, mode)
                }
            }
        }

        fun buildPreviewViewsForPin(context: Context, mode: WidgetLayoutMode): RemoteViews {
            val snapshot = NewspaperWidgetStore.readSnapshot(context)
            if (snapshot?.leadItem != null) {
                val palette = NewspaperThemePalette.of(context, snapshot.theme)
                return when (mode) {
                    WidgetLayoutMode.MINI -> buildMiniViews(context, snapshot, palette, 9001)
                    WidgetLayoutMode.COMPACT -> buildCompactViews(context, snapshot, palette, 9002)
                    WidgetLayoutMode.FULL -> buildFullViews(context, snapshot, palette, 9003)
                    WidgetLayoutMode.BROADSHEET -> buildBroadsheetViews(context, snapshot, palette, 9004)
                }
            }
            val layoutRes = when (mode) {
                WidgetLayoutMode.MINI -> R.layout.widget_preview_mini
                WidgetLayoutMode.COMPACT -> R.layout.widget_preview_compact
                WidgetLayoutMode.FULL -> R.layout.widget_preview_full
                WidgetLayoutMode.BROADSHEET -> R.layout.widget_preview_broadsheet
            }
            return RemoteViews(context.packageName, layoutRes)
        }

        fun resolveLayoutMode(options: Bundle?, defaultMode: WidgetLayoutMode): WidgetLayoutMode {
            val minWidth = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0) ?: 0
            val minHeight = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0) ?: 0
            if (minWidth <= 0 || minHeight <= 0) return defaultMode
            return when {
                minWidth < MINI_MAX_WIDTH_DP -> WidgetLayoutMode.MINI
                minHeight >= BROADSHEET_MIN_HEIGHT_DP -> WidgetLayoutMode.BROADSHEET
                minHeight >= FULL_MIN_HEIGHT_DP -> WidgetLayoutMode.FULL
                else -> WidgetLayoutMode.COMPACT
            }
        }

        private fun updateSingleWidget(
            context: Context,
            manager: AppWidgetManager,
            appWidgetId: Int,
            options: Bundle?,
            defaultMode: WidgetLayoutMode,
        ) {
            val mode = resolveLayoutMode(options, defaultMode)
            val snapshot = NewspaperWidgetStore.readSnapshot(context)
            val palette = NewspaperThemePalette.of(context, snapshot?.theme)
            val views = when (mode) {
                WidgetLayoutMode.MINI -> buildMiniViews(context, snapshot, palette, appWidgetId)
                WidgetLayoutMode.COMPACT -> buildCompactViews(context, snapshot, palette, appWidgetId)
                WidgetLayoutMode.FULL -> buildFullViews(context, snapshot, palette, appWidgetId)
                WidgetLayoutMode.BROADSHEET -> buildBroadsheetViews(context, snapshot, palette, appWidgetId)
            }
            manager.updateAppWidget(appWidgetId, views)
        }

        private fun buildMiniViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            palette: NewspaperThemePalette,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_mini)
            views.setInt(android.R.id.background, "setBackgroundResource", palette.paperBgDrawableRes)
            setBgColor(views, R.id.widget_rule_top_thick, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_top_thin, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_bottom, palette.ruleStrong)
            views.setTextColor(R.id.widget_masthead_tap, palette.primaryInk)
            views.setTextColor(R.id.widget_refresh_btn, palette.mutedInk)
            setBgColor(views, R.id.widget_lead_frame_outer, palette.ruleFrameOuter)
            setBgColor(views, R.id.widget_lead_frame_mat, palette.paperBgColor)

            views.setOnClickPendingIntent(
                R.id.widget_masthead_tap,
                buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100 + 30),
            )
            views.setOnClickPendingIntent(
                R.id.widget_refresh_btn,
                buildRefreshPendingIntent(context, appWidgetId * 100 + 39),
            )

            val lead = snapshot?.leadItem
            if (lead == null) {
                views.setImageViewResource(R.id.widget_lead_thumb, R.drawable.plate_vermeer_milkmaid)
                views.setTextViewText(R.id.widget_lead_kicker, "◆ 馆藏深读")
                views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)
                views.setTextViewText(R.id.widget_lead_title, "打开 ReaderQ 同步今日深度精读")
                views.setTextColor(R.id.widget_lead_title, palette.primaryInk)
                views.setTextViewText(R.id.widget_lead_meta, "轻触直达正文 ›")
                views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
                views.setViewVisibility(R.id.widget_lead_progress_img, View.GONE)
                views.setOnClickPendingIntent(
                    R.id.widget_lead_container,
                    buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100 + 31),
                )
                return views
            }

            bindHybridLeadImage(context, views, lead)
            views.setTextViewText(
                R.id.widget_lead_kicker,
                if (lead.isReading) "● 续读 · ${lead.progressPercent}%" else "◆ 馆藏深读",
            )
            views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)
            views.setTextViewText(R.id.widget_lead_title, lead.title)
            views.setTextColor(R.id.widget_lead_title, palette.primaryInk)
            views.setTextViewText(R.id.widget_lead_meta, "${lead.compactSourceLabel} · 直达正文 ›")
            views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
            bindProgressStrip(views, R.id.widget_lead_progress_img, lead, palette)

            views.setOnClickPendingIntent(
                R.id.widget_lead_container,
                buildDocDeepLinkIntent(context, lead.id, appWidgetId * 100 + 31),
            )
            return views
        }

        private fun buildCompactViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            palette: NewspaperThemePalette,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_compact)
            views.setInt(android.R.id.background, "setBackgroundResource", palette.paperBgDrawableRes)
            setBgColor(views, R.id.widget_rule_top_thick, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_top_thin, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_bottom, palette.ruleStrong)
            setBgColor(views, R.id.widget_sub_divider, palette.ruleSubtle)
            views.setTextColor(R.id.widget_masthead_title, palette.primaryInk)
            views.setTextColor(R.id.widget_masthead_sub, palette.mutedInk)
            views.setTextColor(R.id.widget_masthead_meta, palette.accentInk)
            views.setTextColor(R.id.widget_refresh_btn, palette.mutedInk)
            setBgColor(views, R.id.widget_lead_frame_outer, palette.ruleFrameOuter)
            setBgColor(views, R.id.widget_lead_frame_mat, palette.paperBgColor)

            val meta = if (snapshot != null) {
                "在读 ${snapshot.inProgressCount} · 待读 ${snapshot.inboxCount}"
            } else {
                "每日精选"
            }
            views.setTextViewText(R.id.widget_masthead_meta, meta)
            views.setOnClickPendingIntent(
                R.id.widget_masthead_tap,
                buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100),
            )
            views.setOnClickPendingIntent(
                R.id.widget_refresh_btn,
                buildRefreshPendingIntent(context, appWidgetId * 100 + 99),
            )

            val lead = snapshot?.leadItem
            if (lead == null) {
                views.setImageViewResource(R.id.widget_lead_thumb, R.drawable.plate_hokusai_wave)
                views.setTextViewText(R.id.widget_lead_kicker, "◆ 头版头条 · 馆藏深读")
                views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)
                views.setTextViewText(R.id.widget_lead_title, "打开 ReaderQ 同步今日深度精读")
                views.setTextColor(R.id.widget_lead_title, palette.primaryInk)
                views.setTextViewText(R.id.widget_lead_meta, "轻触直达正文 ›")
                views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
                views.setViewVisibility(R.id.widget_lead_progress_img, View.GONE)
                views.setViewVisibility(R.id.widget_sub_divider, View.GONE)
                views.setViewVisibility(R.id.widget_item_1, View.GONE)
                views.setViewVisibility(R.id.widget_item_2, View.GONE)
                views.setOnClickPendingIntent(
                    R.id.widget_lead_container,
                    buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100 + 1),
                )
                return views
            }

            bindHybridLeadImage(context, views, lead)
            views.setTextViewText(
                R.id.widget_lead_kicker,
                if (lead.isReading) "● 正在阅读 · 已读 ${lead.progressPercent}%" else "◆ 头版头条 · 馆藏深读",
            )
            views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)
            views.setTextViewText(R.id.widget_lead_title, lead.title)
            views.setTextColor(R.id.widget_lead_title, palette.primaryInk)

            val parts = mutableListOf(lead.compactSourceLabel)
            if (lead.highlightsCount > 0) parts.add("${lead.highlightsCount} 处划线")
            views.setTextViewText(R.id.widget_lead_meta, parts.joinToString(" · "))
            views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
            bindProgressStrip(views, R.id.widget_lead_progress_img, lead, palette)
            views.setOnClickPendingIntent(
                R.id.widget_lead_container,
                buildDocDeepLinkIntent(context, lead.id, appWidgetId * 100 + 1),
            )

            val others = buildCombinedFeed(snapshot, excludeId = lead.id).take(2)
            views.setViewVisibility(
                R.id.widget_sub_divider,
                if (others.isNotEmpty()) View.VISIBLE else View.GONE,
            )
            bindCompactSubRow(
                context, views, palette, others.getOrNull(0),
                R.id.widget_item_1, R.id.widget_item_1_dot, R.id.widget_item_1_title, R.id.widget_item_1_source,
                appWidgetId * 100 + 2,
            )
            bindCompactSubRow(
                context, views, palette, others.getOrNull(1),
                R.id.widget_item_2, R.id.widget_item_2_dot, R.id.widget_item_2_title, R.id.widget_item_2_source,
                appWidgetId * 100 + 3,
            )
            return views
        }

        private fun buildFullViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            palette: NewspaperThemePalette,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_full)
            bindSymmetricMasthead(context, views, snapshot, palette, appWidgetId)
            bindLeadFrameColors(views, palette)

            val lead = snapshot?.leadItem
            if (lead == null) {
                bindEmptyLeadEditorial(context, views, palette, appWidgetId * 100 + 1)
                views.setViewVisibility(R.id.widget_columns_rule_wrap, View.GONE)
                views.setViewVisibility(R.id.widget_columns_container, View.GONE)
                return views
            }

            bindLeadEditorial(context, views, lead, palette, appWidgetId * 100 + 1)

            val usedIds = mutableSetOf(lead.id)
            val leftItems = mutableListOf<NewspaperWidgetItem>()
            for (item in snapshot.readingItems) {
                if (leftItems.size >= 2) break
                if (usedIds.add(item.id)) leftItems.add(item)
            }
            if (leftItems.size < 2) {
                for (item in snapshot.latestItems) {
                    if (leftItems.size >= 2) break
                    if (usedIds.add(item.id)) leftItems.add(item)
                }
            }
            val rightItems = mutableListOf<NewspaperWidgetItem>()
            for (item in snapshot.latestItems + snapshot.readingItems) {
                if (rightItems.size >= 3) break
                if (usedIds.add(item.id)) rightItems.add(item)
            }

            val showCols = leftItems.isNotEmpty() || rightItems.isNotEmpty()
            views.setViewVisibility(R.id.widget_columns_rule_wrap, if (showCols) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_columns_container, if (showCols) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_columns_rule_top, palette.ruleStrong)
            setBgColor(views, R.id.widget_columns_rule_bot, palette.ruleStrong)
            setBgColor(views, R.id.widget_columns_vrule, palette.ruleStrong and 0x00FFFFFF or 0x55000000)
            views.setTextColor(R.id.widget_left_header, palette.accentInk)
            views.setTextColor(R.id.widget_right_header, palette.secondaryInk)

            bindFeatureItem(
                context, views, palette, leftItems.getOrNull(0),
                R.id.widget_reading_1, R.id.widget_reading_1_kicker, R.id.widget_reading_1_title,
                null, R.id.widget_reading_1_meta, R.id.widget_reading_1_progress_img,
                appWidgetId * 100 + 10,
            )
            val l2 = leftItems.getOrNull(1)
            views.setViewVisibility(R.id.widget_reading_div_2, if (l2 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_reading_div_2, palette.ruleSubtle)
            bindFeatureItem(
                context, views, palette, l2,
                R.id.widget_reading_2, R.id.widget_reading_2_kicker, R.id.widget_reading_2_title,
                null, R.id.widget_reading_2_meta, R.id.widget_reading_2_progress_img,
                appWidgetId * 100 + 11,
            )

            bindDispatchItem(
                context, views, palette, rightItems.getOrNull(0),
                R.id.widget_latest_1, R.id.widget_latest_1_title, R.id.widget_latest_1_source,
                appWidgetId * 100 + 20,
            )
            val r2 = rightItems.getOrNull(1)
            views.setViewVisibility(R.id.widget_latest_div_2, if (r2 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_latest_div_2, palette.ruleSubtle)
            bindDispatchItem(
                context, views, palette, r2,
                R.id.widget_latest_2, R.id.widget_latest_2_title, R.id.widget_latest_2_source,
                appWidgetId * 100 + 21,
            )
            val r3 = rightItems.getOrNull(2)
            views.setViewVisibility(R.id.widget_latest_div_3, if (r3 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_latest_div_3, palette.ruleSubtle)
            bindDispatchItem(
                context, views, palette, r3,
                R.id.widget_latest_3, R.id.widget_latest_3_title, R.id.widget_latest_3_source,
                appWidgetId * 100 + 22,
            )
            return views
        }

        private fun buildBroadsheetViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            palette: NewspaperThemePalette,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_broadsheet)
            bindSymmetricMasthead(context, views, snapshot, palette, appWidgetId)
            bindLeadFrameColors(views, palette)

            val lead = snapshot?.leadItem
            if (lead == null) {
                bindEmptyLeadEditorial(context, views, palette, appWidgetId * 100 + 41)
                views.setViewVisibility(R.id.widget_columns_rule_wrap, View.GONE)
                views.setViewVisibility(R.id.widget_columns_container, View.GONE)
                views.setViewVisibility(R.id.widget_bottom_rule_wrap, View.GONE)
                views.setViewVisibility(R.id.widget_bottom_container, View.GONE)
                return views
            }

            bindLeadEditorial(context, views, lead, palette, appWidgetId * 100 + 41)

            val usedIds = mutableSetOf(lead.id)
            val leftItems = mutableListOf<NewspaperWidgetItem>()
            for (item in snapshot.readingItems) {
                if (leftItems.size >= 3) break
                if (usedIds.add(item.id)) leftItems.add(item)
            }
            if (leftItems.size < 3) {
                for (item in snapshot.latestItems) {
                    if (leftItems.size >= 3) break
                    if (usedIds.add(item.id)) leftItems.add(item)
                }
            }

            val remaining = mutableListOf<NewspaperWidgetItem>()
            for (item in snapshot.latestItems + snapshot.readingItems) {
                if (usedIds.add(item.id)) remaining.add(item)
            }
            val rightItems = remaining.take(5)
            val bottomItems = remaining.drop(5).take(2)

            val showCols = leftItems.isNotEmpty() || rightItems.isNotEmpty()
            views.setViewVisibility(R.id.widget_columns_rule_wrap, if (showCols) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_columns_container, if (showCols) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_columns_rule_top, palette.ruleStrong)
            setBgColor(views, R.id.widget_columns_rule_bot, palette.ruleStrong)
            setBgColor(views, R.id.widget_columns_vrule, palette.ruleStrong and 0x00FFFFFF or 0x55000000)
            views.setTextColor(R.id.widget_left_header, palette.accentInk)
            views.setTextColor(R.id.widget_right_header, palette.secondaryInk)

            // Left Column (3 rich feature items)
            bindFeatureItem(
                context, views, palette, leftItems.getOrNull(0),
                R.id.widget_left_1, R.id.widget_left_1_kicker, R.id.widget_left_1_title,
                R.id.widget_left_1_summary, R.id.widget_left_1_meta, R.id.widget_left_1_progress_img,
                appWidgetId * 100 + 50,
            )
            val l2 = leftItems.getOrNull(1)
            views.setViewVisibility(R.id.widget_left_div_2, if (l2 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_left_div_2, palette.ruleSubtle)
            bindFeatureItem(
                context, views, palette, l2,
                R.id.widget_left_2, R.id.widget_left_2_kicker, R.id.widget_left_2_title,
                R.id.widget_left_2_summary, R.id.widget_left_2_meta, R.id.widget_left_2_progress_img,
                appWidgetId * 100 + 51,
            )
            val l3 = leftItems.getOrNull(2)
            views.setViewVisibility(R.id.widget_left_div_3, if (l3 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_left_div_3, palette.ruleSubtle)
            bindFeatureItem(
                context, views, palette, l3,
                R.id.widget_left_3, R.id.widget_left_3_kicker, R.id.widget_left_3_title,
                null, R.id.widget_left_3_meta, R.id.widget_left_3_progress_img,
                appWidgetId * 100 + 52,
            )

            // Right Column (up to 5 crisp dispatches to fill the entire column cleanly)
            bindDispatchItem(
                context, views, palette, rightItems.getOrNull(0),
                R.id.widget_right_1, R.id.widget_right_1_title, R.id.widget_right_1_source,
                appWidgetId * 100 + 60,
            )
            val rightSpecs = listOf(
                Triple(R.id.widget_right_div_2, R.id.widget_right_2, Pair(R.id.widget_right_2_title, R.id.widget_right_2_source)),
                Triple(R.id.widget_right_div_3, R.id.widget_right_3, Pair(R.id.widget_right_3_title, R.id.widget_right_3_source)),
                Triple(R.id.widget_right_div_4, R.id.widget_right_4, Pair(R.id.widget_right_4_title, R.id.widget_right_4_source)),
                Triple(R.id.widget_right_div_5, R.id.widget_right_5, Pair(R.id.widget_right_5_title, R.id.widget_right_5_source)),
            )
            for ((idx, spec) in rightSpecs.withIndex()) {
                val item = rightItems.getOrNull(idx + 1)
                val (divId, containerId, textIds) = spec
                views.setViewVisibility(divId, if (item != null) View.VISIBLE else View.GONE)
                setBgColor(views, divId, palette.ruleSubtle)
                bindDispatchItem(
                    context, views, palette, item,
                    containerId, textIds.first, textIds.second,
                    appWidgetId * 100 + 61 + idx,
                )
            }

            // Bottom Double-Rule Briefing Strip
            val showBottom = bottomItems.isNotEmpty()
            views.setViewVisibility(R.id.widget_bottom_rule_wrap, if (showBottom) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_bottom_container, if (showBottom) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_bottom_rule_top, palette.ruleStrong)
            setBgColor(views, R.id.widget_bottom_rule_bot, palette.ruleStrong)
            bindDispatchItem(
                context, views, palette, bottomItems.getOrNull(0),
                R.id.widget_bottom_1, R.id.widget_bottom_1_title, R.id.widget_bottom_1_source,
                appWidgetId * 100 + 70,
            )
            val b2 = bottomItems.getOrNull(1)
            views.setViewVisibility(R.id.widget_bottom_mid_div, if (b2 != null) View.VISIBLE else View.GONE)
            setBgColor(views, R.id.widget_bottom_mid_div, palette.ruleSubtle)
            bindDispatchItem(
                context, views, palette, b2,
                R.id.widget_bottom_2, R.id.widget_bottom_2_title, R.id.widget_bottom_2_source,
                appWidgetId * 100 + 71,
            )
            return views
        }

        private fun bindSymmetricMasthead(
            context: Context,
            views: RemoteViews,
            snapshot: NewspaperSnapshot?,
            palette: NewspaperThemePalette,
            appWidgetId: Int,
        ) {
            views.setInt(android.R.id.background, "setBackgroundResource", palette.paperBgDrawableRes)
            setBgColor(views, R.id.widget_rule_top_thick, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_top_thin, palette.ruleStrong)
            setBgColor(views, R.id.widget_rule_mid, palette.ruleSubtle)
            setBgColor(views, R.id.widget_rule_bottom, palette.ruleStrong)

            views.setTextColor(R.id.widget_masthead_title, palette.primaryInk)
            views.setTextColor(R.id.widget_masthead_sub, palette.mutedInk)
            views.setTextColor(R.id.widget_refresh_btn, palette.mutedInk)

            val dateText = SimpleDateFormat("yyyy年M月d日 · EEEE", Locale.SIMPLIFIED_CHINESE).format(Date())
            views.setTextViewText(R.id.widget_masthead_date, dateText)
            views.setTextColor(R.id.widget_masthead_date, palette.secondaryInk)

            val countsText = if (snapshot != null) {
                "在读 ${snapshot.inProgressCount} · 待读 ${snapshot.inboxCount}"
            } else {
                "每日精读"
            }
            views.setTextViewText(R.id.widget_masthead_counts, countsText)
            views.setTextColor(R.id.widget_masthead_counts, palette.accentInk)

            views.setOnClickPendingIntent(
                R.id.widget_masthead_tap,
                buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100),
            )
            views.setOnClickPendingIntent(
                R.id.widget_refresh_btn,
                buildRefreshPendingIntent(context, appWidgetId * 100 + 99),
            )
        }

        private fun bindLeadFrameColors(views: RemoteViews, palette: NewspaperThemePalette) {
            setBgColor(views, R.id.widget_lead_frame_outer, palette.ruleFrameOuter)
            setBgColor(views, R.id.widget_lead_frame_mat, palette.paperBgColor)
            setBgColor(views, R.id.widget_lead_frame_inner, palette.ruleFrameInner)
            setBgColor(views, R.id.widget_lead_quote_box, palette.quoteTintBg)
            setBgColor(views, R.id.widget_lead_quote_bar, palette.accentInk)
        }

        /**
         * Hybrid cover image strategy:
         * 1) Real article cover thumbnail when downloaded and decodable;
         * 2) Curated museum masterpiece plate matched by article topic keywords (never blank!).
         * Returns the matched plate (if fallback was used) or null (if real cover was used).
         */
        private fun bindHybridLeadImage(
            context: Context,
            views: RemoteViews,
            lead: NewspaperWidgetItem,
        ): MasterpiecePlate? {
            val realBmp = NewspaperWidgetStore.loadCachedThumbnail(context, lead.imageUrl)
            if (realBmp != null) {
                views.setImageViewBitmap(R.id.widget_lead_thumb, realBmp)
                return null
            }
            val plate = MasterpiecePlate.select(lead)
            views.setImageViewResource(R.id.widget_lead_thumb, plate.drawableRes)
            return plate
        }

        private fun bindLeadEditorial(
            context: Context,
            views: RemoteViews,
            lead: NewspaperWidgetItem,
            palette: NewspaperThemePalette,
            requestCode: Int,
        ) {
            val fallbackPlate = bindHybridLeadImage(context, views, lead)
            val themePlate = fallbackPlate ?: MasterpiecePlate.select(lead)

            views.setTextViewText(
                R.id.widget_lead_kicker,
                if (lead.isReading) "● 正在阅读 · 已读 ${lead.progressPercent}%" else "◆ 头版头条 · 馆藏深读",
            )
            views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)

            val rightCredit = when {
                lead.highlightsCount > 0 -> "${lead.highlightsCount} 处划线"
                fallbackPlate != null -> fallbackPlate.credit
                else -> lead.compactSourceLabel
            }
            views.setTextViewText(R.id.widget_lead_credit, rightCredit)
            views.setTextColor(R.id.widget_lead_credit, palette.mutedInk)

            views.setTextViewText(R.id.widget_lead_title, lead.title)
            views.setTextColor(R.id.widget_lead_title, palette.primaryInk)

            val quoteText = lead.cleanSummarySnippet ?: themePlate.epigraph
            views.setTextViewText(R.id.widget_lead_summary, "「$quoteText」")
            views.setTextColor(R.id.widget_lead_summary, palette.secondaryInk)
            views.setViewVisibility(R.id.widget_lead_quote_box, View.VISIBLE)

            views.setTextViewText(R.id.widget_lead_meta, lead.editorialByline)
            views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
            views.setTextColor(R.id.widget_lead_cta, palette.accentInk)
            bindProgressStrip(views, R.id.widget_lead_progress_img, lead, palette)

            views.setOnClickPendingIntent(
                R.id.widget_lead_container,
                buildDocDeepLinkIntent(context, lead.id, requestCode),
            )
        }

        private fun bindEmptyLeadEditorial(
            context: Context,
            views: RemoteViews,
            palette: NewspaperThemePalette,
            requestCode: Int,
        ) {
            views.setImageViewResource(R.id.widget_lead_thumb, R.drawable.plate_vermeer_milkmaid)
            views.setTextViewText(R.id.widget_lead_kicker, "◆ 头版头条 · 馆藏深读")
            views.setTextColor(R.id.widget_lead_kicker, palette.accentInk)
            views.setTextViewText(R.id.widget_lead_credit, "维米尔《倒牛奶的女仆》· 约 1658")
            views.setTextColor(R.id.widget_lead_credit, palette.mutedInk)
            views.setTextViewText(R.id.widget_lead_title, "打开 ReaderQ 同步今日深度精读文章")
            views.setTextColor(R.id.widget_lead_title, palette.primaryInk)
            views.setTextViewText(R.id.widget_lead_summary, "「晨光静静倾泻于案头，真正的技艺往往藏在日复一日的专注与打磨之中。」")
            views.setTextColor(R.id.widget_lead_summary, palette.secondaryInk)
            views.setTextViewText(R.id.widget_lead_meta, "轻触同步您的 Readwise 图书馆")
            views.setTextColor(R.id.widget_lead_meta, palette.mutedInk)
            views.setTextColor(R.id.widget_lead_cta, palette.accentInk)
            views.setViewVisibility(R.id.widget_lead_progress_img, View.GONE)
            views.setOnClickPendingIntent(
                R.id.widget_lead_container,
                buildDeepLinkIntent(context, "readerq://home", requestCode),
            )
        }

        private fun bindFeatureItem(
            context: Context,
            views: RemoteViews,
            palette: NewspaperThemePalette,
            item: NewspaperWidgetItem?,
            containerId: Int,
            kickerId: Int,
            titleId: Int,
            summaryId: Int?,
            metaId: Int,
            progressImgId: Int,
            requestCode: Int,
        ) {
            if (item == null) {
                views.setViewVisibility(containerId, View.GONE)
                return
            }
            views.setViewVisibility(containerId, View.VISIBLE)
            if (item.isReading) {
                views.setTextViewText(kickerId, "● 续读 ${item.progressPercent}%")
                views.setTextColor(kickerId, palette.accentInk)
                views.setViewVisibility(kickerId, View.VISIBLE)
            } else {
                views.setViewVisibility(kickerId, View.GONE)
            }
            views.setTextViewText(titleId, item.title)
            views.setTextColor(titleId, palette.primaryInk)

            if (summaryId != null) {
                val deck = item.cleanSummarySnippet
                if (deck != null) {
                    views.setTextViewText(summaryId, deck)
                    views.setTextColor(summaryId, palette.secondaryInk)
                    views.setViewVisibility(summaryId, View.VISIBLE)
                } else {
                    views.setViewVisibility(summaryId, View.GONE)
                }
            }

            val metaParts = mutableListOf(item.compactSourceLabel)
            if (item.highlightsCount > 0) metaParts.add("${item.highlightsCount} 划线")
            if (item.readingTime?.isNotBlank() == true) metaParts.add(item.readingTime.trim())
            views.setTextViewText(metaId, metaParts.joinToString(" · "))
            views.setTextColor(metaId, palette.mutedInk)
            bindProgressStrip(views, progressImgId, item, palette)
            views.setOnClickPendingIntent(
                containerId,
                buildDocDeepLinkIntent(context, item.id, requestCode),
            )
        }

        private fun bindDispatchItem(
            context: Context,
            views: RemoteViews,
            palette: NewspaperThemePalette,
            item: NewspaperWidgetItem?,
            containerId: Int,
            titleId: Int,
            sourceId: Int,
            requestCode: Int,
        ) {
            if (item == null) {
                views.setViewVisibility(containerId, View.GONE)
                return
            }
            views.setViewVisibility(containerId, View.VISIBLE)
            views.setTextViewText(titleId, item.title)
            views.setTextColor(titleId, palette.primaryInk)
            val meta = if (item.isReading) {
                "在读 ${item.progressPercent}% · ${item.compactSourceLabel}"
            } else {
                item.compactSourceLabel
            }
            views.setTextViewText(sourceId, meta)
            views.setTextColor(sourceId, palette.mutedInk)
            views.setOnClickPendingIntent(
                containerId,
                buildDocDeepLinkIntent(context, item.id, requestCode),
            )
        }

        private fun bindCompactSubRow(
            context: Context,
            views: RemoteViews,
            palette: NewspaperThemePalette,
            item: NewspaperWidgetItem?,
            containerId: Int,
            dotId: Int,
            titleId: Int,
            sourceId: Int,
            requestCode: Int,
        ) {
            if (item == null) {
                views.setViewVisibility(containerId, View.GONE)
                return
            }
            views.setViewVisibility(containerId, View.VISIBLE)
            views.setTextColor(dotId, palette.accentInk)
            views.setTextViewText(titleId, item.title)
            views.setTextColor(titleId, palette.primaryInk)
            views.setTextViewText(sourceId, item.compactSourceLabel)
            views.setTextColor(sourceId, palette.mutedInk)
            views.setOnClickPendingIntent(
                containerId,
                buildDocDeepLinkIntent(context, item.id, requestCode),
            )
        }

        private fun bindProgressStrip(
            views: RemoteViews,
            imageViewId: Int,
            item: NewspaperWidgetItem,
            palette: NewspaperThemePalette,
        ) {
            if (item.readingProgress >= 0.02) {
                views.setImageViewBitmap(imageViewId, createProgressStripBitmap(item.readingProgress, palette))
                views.setViewVisibility(imageViewId, View.VISIBLE)
            } else {
                views.setViewVisibility(imageViewId, View.GONE)
            }
        }

        private fun setBgColor(views: RemoteViews, viewId: Int, color: Int) {
            views.setInt(viewId, "setBackgroundColor", color)
        }

        private fun buildRefreshPendingIntent(context: Context, requestCode: Int): PendingIntent {
            val refreshIntent = Intent(context, ReaderQNewspaperWidgetProvider::class.java).apply {
                action = ACTION_REFRESH_WIDGET
            }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                refreshIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        private fun buildCombinedFeed(snapshot: NewspaperSnapshot, excludeId: String): List<NewspaperWidgetItem> {
            val seen = mutableSetOf(excludeId)
            val out = mutableListOf<NewspaperWidgetItem>()
            for (item in snapshot.readingItems + snapshot.latestItems) {
                if (seen.add(item.id)) out.add(item)
            }
            return out
        }

        private fun buildDocDeepLinkIntent(context: Context, docId: String, requestCode: Int): PendingIntent {
            val encoded = Uri.encode(docId)
            return buildDeepLinkIntent(context, "readerq://read/$encoded", requestCode)
        }

        private fun buildDeepLinkIntent(context: Context, url: String, requestCode: Int): PendingIntent {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                setPackage(context.packageName)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        for (id in appWidgetIds) {
            val opts = appWidgetManager.getAppWidgetOptions(id)
            updateSingleWidget(context, appWidgetManager, id, opts, defaultMode)
        }
        val pendingResult = goAsync()
        refreshExecutor.execute {
            try {
                val refreshed = NewspaperWidgetStore.fetchFreshReadwiseSnapshotIfPossible(context)
                val leadImg = NewspaperWidgetStore.readSnapshot(context)?.leadItem?.imageUrl
                val gotThumb = NewspaperWidgetStore.downloadThumbnailIfNeeded(context, leadImg)
                if (refreshed || gotThumb) {
                    refreshAllWidgets(context)
                }
            } finally {
                pendingResult.finish()
            }
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        updateSingleWidget(context, appWidgetManager, appWidgetId, newOptions, defaultMode)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == ACTION_REFRESH_WIDGET) {
            val pendingResult = goAsync()
            refreshExecutor.execute {
                try {
                    NewspaperWidgetStore.fetchFreshReadwiseSnapshotIfPossible(context)
                    val leadImg = NewspaperWidgetStore.readSnapshot(context)?.leadItem?.imageUrl
                    NewspaperWidgetStore.downloadThumbnailIfNeeded(context, leadImg)
                    refreshAllWidgets(context)
                } finally {
                    pendingResult.finish()
                }
            }
        }
    }
}

class ReaderQNewspaperMiniWidgetProvider : ReaderQNewspaperWidgetProvider(WidgetLayoutMode.MINI)

class ReaderQNewspaperFullWidgetProvider : ReaderQNewspaperWidgetProvider(WidgetLayoutMode.FULL)

class ReaderQNewspaperBroadsheetWidgetProvider :
    ReaderQNewspaperWidgetProvider(WidgetLayoutMode.BROADSHEET)
