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

/**
 * Responsive NYT-style "读客日报 · ReaderQ" AppWidget.
 * Adapts automatically between compact 4x2 headline layout and full 4x4+ newspaper edition.
 */
class ReaderQNewspaperWidgetProvider : AppWidgetProvider() {

    companion object {
        const val ACTION_REFRESH_WIDGET = "ai.qiuyang.readerq.action.REFRESH_WIDGET"
        private const val FULL_LAYOUT_MIN_HEIGHT_DP = 210
        private val refreshExecutor = Executors.newSingleThreadExecutor()

        fun refreshAllWidgets(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, ReaderQNewspaperWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            if (ids.isEmpty()) return
            for (id in ids) {
                val opts = manager.getAppWidgetOptions(id)
                updateSingleWidget(context, manager, id, opts)
            }
        }

        private fun updateSingleWidget(
            context: Context,
            manager: AppWidgetManager,
            appWidgetId: Int,
            options: Bundle?,
        ) {
            val minHeight = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110) ?: 110
            val useFull = minHeight >= FULL_LAYOUT_MIN_HEIGHT_DP
            val snapshot = NewspaperWidgetStore.readSnapshot(context)
            val views = if (useFull) {
                buildFullViews(context, snapshot, appWidgetId)
            } else {
                buildCompactViews(context, snapshot, appWidgetId)
            }
            manager.updateAppWidget(appWidgetId, views)
        }

        private fun buildCompactViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_compact)
            bindHeaderAndRefresh(context, views, snapshot, appWidgetId)

            val lead = snapshot?.leadItem
            if (lead == null) {
                views.setTextViewText(R.id.widget_lead_kicker, "头版精选")
                views.setTextViewText(R.id.widget_lead_title, "打开 ReaderQ 同步今日深度精读")
                views.setTextViewText(R.id.widget_lead_meta, "轻触打开应用")
                views.setViewVisibility(R.id.widget_lead_progress, View.GONE)
                views.setViewVisibility(R.id.widget_lead_thumb, View.GONE)
                views.setViewVisibility(R.id.widget_sub_divider, View.GONE)
                views.setViewVisibility(R.id.widget_item_1, View.GONE)
                views.setViewVisibility(R.id.widget_item_2, View.GONE)
                views.setOnClickPendingIntent(
                    R.id.widget_lead_container,
                    buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100 + 1),
                )
                return views
            }

            bindLeadItem(context, views, lead, appWidgetId * 100 + 1, showSummary = false)

            val others = buildCombinedFeed(snapshot, excludeId = lead.id).take(2)
            views.setViewVisibility(
                R.id.widget_sub_divider,
                if (others.isNotEmpty()) View.VISIBLE else View.GONE,
            )
            bindSubRow(
                context,
                views,
                others.getOrNull(0),
                R.id.widget_item_1,
                R.id.widget_item_1_title,
                R.id.widget_item_1_source,
                appWidgetId * 100 + 2,
            )
            bindSubRow(
                context,
                views,
                others.getOrNull(1),
                R.id.widget_item_2,
                R.id.widget_item_2_title,
                R.id.widget_item_2_source,
                appWidgetId * 100 + 3,
            )
            return views
        }

        private fun buildFullViews(
            context: Context,
            snapshot: NewspaperSnapshot?,
            appWidgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_newspaper_full)
            bindHeaderAndRefresh(context, views, snapshot, appWidgetId)

            val lead = snapshot?.leadItem
            if (lead == null) {
                views.setTextViewText(R.id.widget_lead_kicker, "头版头条")
                views.setTextViewText(R.id.widget_lead_title, "打开 ReaderQ 同步今日深度精读")
                views.setTextViewText(R.id.widget_lead_meta, "轻触打开应用")
                views.setViewVisibility(R.id.widget_lead_summary, View.GONE)
                views.setViewVisibility(R.id.widget_lead_progress, View.GONE)
                views.setViewVisibility(R.id.widget_lead_thumb, View.GONE)
                views.setViewVisibility(R.id.widget_section_reading, View.GONE)
                views.setViewVisibility(R.id.widget_latest_divider, View.GONE)
                views.setViewVisibility(R.id.widget_section_latest, View.GONE)
                views.setOnClickPendingIntent(
                    R.id.widget_lead_container,
                    buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100 + 1),
                )
                return views
            }

            bindLeadItem(context, views, lead, appWidgetId * 100 + 1, showSummary = true)

            val readingRest = snapshot.readingItems.filter { it.id != lead.id }.take(2)
            views.setViewVisibility(
                R.id.widget_section_reading,
                if (readingRest.isNotEmpty()) View.VISIBLE else View.GONE,
            )
            bindReadingRow(
                context,
                views,
                readingRest.getOrNull(0),
                R.id.widget_reading_1,
                R.id.widget_reading_1_title,
                R.id.widget_reading_1_meta,
                appWidgetId * 100 + 10,
            )
            bindReadingRow(
                context,
                views,
                readingRest.getOrNull(1),
                R.id.widget_reading_2,
                R.id.widget_reading_2_title,
                R.id.widget_reading_2_meta,
                appWidgetId * 100 + 11,
            )

            val latestRest = snapshot.latestItems.filter { it.id != lead.id }.take(3)
            views.setViewVisibility(
                R.id.widget_latest_divider,
                if (readingRest.isNotEmpty() && latestRest.isNotEmpty()) View.VISIBLE else View.GONE,
            )
            views.setViewVisibility(
                R.id.widget_section_latest,
                if (latestRest.isNotEmpty()) View.VISIBLE else View.GONE,
            )
            bindSubRow(
                context,
                views,
                latestRest.getOrNull(0),
                R.id.widget_latest_1,
                R.id.widget_latest_1_title,
                R.id.widget_latest_1_source,
                appWidgetId * 100 + 20,
            )
            bindSubRow(
                context,
                views,
                latestRest.getOrNull(1),
                R.id.widget_latest_2,
                R.id.widget_latest_2_title,
                R.id.widget_latest_2_source,
                appWidgetId * 100 + 21,
            )
            bindSubRow(
                context,
                views,
                latestRest.getOrNull(2),
                R.id.widget_latest_3,
                R.id.widget_latest_3_title,
                R.id.widget_latest_3_source,
                appWidgetId * 100 + 22,
            )
            return views
        }

        private fun bindHeaderAndRefresh(
            context: Context,
            views: RemoteViews,
            snapshot: NewspaperSnapshot?,
            appWidgetId: Int,
        ) {
            val dateText = SimpleDateFormat("M月d日", Locale.SIMPLIFIED_CHINESE).format(Date())
            val meta = if (snapshot != null) {
                "$dateText · 在读 ${snapshot.inProgressCount} · 收件 ${snapshot.inboxCount}"
            } else {
                "$dateText · 每日精读"
            }
            views.setTextViewText(R.id.widget_masthead_meta, meta)
            views.setOnClickPendingIntent(
                R.id.widget_masthead_tap,
                buildDeepLinkIntent(context, "readerq://home", appWidgetId * 100),
            )
            val refreshIntent = Intent(context, ReaderQNewspaperWidgetProvider::class.java).apply {
                action = ACTION_REFRESH_WIDGET
            }
            val refreshPending = PendingIntent.getBroadcast(
                context,
                appWidgetId * 100 + 99,
                refreshIntent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            views.setOnClickPendingIntent(R.id.widget_refresh_btn, refreshPending)
        }

        private fun bindLeadItem(
            context: Context,
            views: RemoteViews,
            lead: NewspaperWidgetItem,
            requestCode: Int,
            showSummary: Boolean,
        ) {
            val isReading = lead.highlightsCount > 0 || lead.readingProgress >= 0.02
            views.setTextViewText(R.id.widget_lead_kicker, if (isReading) "继续精读" else "头版精选")
            views.setTextViewText(R.id.widget_lead_title, lead.title)

            val parts = mutableListOf(lead.sourceLabel)
            if (lead.highlightsCount > 0) parts.add("${lead.highlightsCount} 条划线")
            if (lead.readingProgress >= 0.02) parts.add("已读 ${lead.progressPercent}%")
            views.setTextViewText(R.id.widget_lead_meta, parts.joinToString(" · "))

            if (showSummary) {
                val summary = lead.summary?.trim()
                if (!summary.isNullOrEmpty()) {
                    views.setTextViewText(R.id.widget_lead_summary, summary)
                    views.setViewVisibility(R.id.widget_lead_summary, View.VISIBLE)
                } else {
                    views.setViewVisibility(R.id.widget_lead_summary, View.GONE)
                }
            }

            if (lead.readingProgress >= 0.02) {
                views.setProgressBar(R.id.widget_lead_progress, 100, lead.progressPercent, false)
                views.setViewVisibility(R.id.widget_lead_progress, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_lead_progress, View.GONE)
            }

            val bmp = NewspaperWidgetStore.loadCachedThumbnail(context, lead.imageUrl)
            if (bmp != null) {
                views.setImageViewBitmap(R.id.widget_lead_thumb, bmp)
                views.setViewVisibility(R.id.widget_lead_thumb, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_lead_thumb, View.GONE)
            }

            views.setOnClickPendingIntent(
                R.id.widget_lead_container,
                buildDocDeepLinkIntent(context, lead.id, requestCode),
            )
        }

        private fun bindReadingRow(
            context: Context,
            views: RemoteViews,
            item: NewspaperWidgetItem?,
            containerId: Int,
            titleId: Int,
            metaId: Int,
            requestCode: Int,
        ) {
            if (item == null) {
                views.setViewVisibility(containerId, View.GONE)
                return
            }
            views.setViewVisibility(containerId, View.VISIBLE)
            views.setTextViewText(titleId, item.title)
            val metaParts = mutableListOf(item.sourceLabel)
            if (item.highlightsCount > 0) metaParts.add("${item.highlightsCount} 划线")
            if (item.readingProgress >= 0.02) metaParts.add("${item.progressPercent}%")
            views.setTextViewText(metaId, metaParts.joinToString(" · "))
            views.setOnClickPendingIntent(
                containerId,
                buildDocDeepLinkIntent(context, item.id, requestCode),
            )
        }

        private fun bindSubRow(
            context: Context,
            views: RemoteViews,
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
            views.setTextViewText(sourceId, item.sourceLabel.take(12))
            views.setOnClickPendingIntent(
                containerId,
                buildDocDeepLinkIntent(context, item.id, requestCode),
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
            updateSingleWidget(context, appWidgetManager, id, opts)
        }
        val pendingResult = goAsync()
        refreshExecutor.execute {
            try {
                if (NewspaperWidgetStore.fetchFreshReadwiseSnapshotIfPossible(context)) {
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
        updateSingleWidget(context, appWidgetManager, appWidgetId, newOptions)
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
