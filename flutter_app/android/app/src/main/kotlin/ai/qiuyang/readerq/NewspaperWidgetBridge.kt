package ai.qiuyang.readerq

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * Receives live newspaper briefing snapshots over `ai.qiuyang.readerq/widget_sync`
 * from Flutter, reports installed widget counts, and triggers ColorOS/Android
 * native `requestPinAppWidget` dialogs.
 */
object NewspaperWidgetBridge {
    private const val CHANNEL_NAME = "ai.qiuyang.readerq/widget_sync"

    private val executor = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null

    fun configure(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        val ch = MethodChannel(messenger, CHANNEL_NAME)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateNewspaperSnapshot" -> {
                    val args = call.arguments as? Map<*, *>
                    if (args == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val jsonStr = JSONObject(args).toString()
                        NewspaperWidgetStore.saveSnapshotJson(appContext, jsonStr)
                        executor.execute {
                            val leadImg = NewspaperWidgetStore.readSnapshot(appContext)?.leadItem?.imageUrl
                            NewspaperWidgetStore.downloadThumbnailIfNeeded(appContext, leadImg)
                            ReaderQNewspaperWidgetProvider.refreshAllWidgets(appContext)
                        }
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "getWidgetStatus" -> {
                    try {
                        val manager = AppWidgetManager.getInstance(appContext)
                        val pinSupported = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            manager.isRequestPinAppWidgetSupported
                        val counts = ReaderQNewspaperWidgetProvider.getInstalledWidgetCounts(appContext)
                        result.success(
                            mapOf(
                                "pinSupported" to pinSupported,
                                "installedMini" to (counts["mini"] ?: 0),
                                "installedCompact" to (counts["compact"] ?: 0),
                                "installedFull" to (counts["full"] ?: 0),
                                "installedBroadsheet" to (counts["broadsheet"] ?: 0),
                                "installedTotal" to (counts["total"] ?: 0),
                            ),
                        )
                    } catch (_: Exception) {
                        result.success(
                            mapOf(
                                "pinSupported" to false,
                                "installedMini" to 0,
                                "installedCompact" to 0,
                                "installedFull" to 0,
                                "installedBroadsheet" to 0,
                                "installedTotal" to 0,
                            ),
                        )
                    }
                }
                "requestPinWidget" -> {
                    val args = call.arguments as? Map<*, *>
                    val size = args?.get("size")?.toString() ?: "compact"
                    try {
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                            result.success(mapOf("ok" to false, "reason" to "unsupported"))
                            return@setMethodCallHandler
                        }
                        val manager = AppWidgetManager.getInstance(appContext)
                        if (!manager.isRequestPinAppWidgetSupported) {
                            result.success(mapOf("ok" to false, "reason" to "unsupported"))
                            return@setMethodCallHandler
                        }
                        val providerClass = ReaderQNewspaperWidgetProvider.providerClassForSize(size)
                        val mode = ReaderQNewspaperWidgetProvider.layoutModeForSize(size)
                        val component = ComponentName(appContext, providerClass)
                        val extras = Bundle().apply {
                            putParcelable(
                                AppWidgetManager.EXTRA_APPWIDGET_PREVIEW,
                                ReaderQNewspaperWidgetProvider.buildPreviewViewsForPin(appContext, mode),
                            )
                        }
                        val accepted = manager.requestPinAppWidget(component, extras, null)
                        result.success(
                            mapOf(
                                "ok" to accepted,
                                "reason" to if (accepted) "requested" else "rejected",
                            ),
                        )
                    } catch (_: Exception) {
                        result.success(mapOf("ok" to false, "reason" to "error"))
                    }
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
