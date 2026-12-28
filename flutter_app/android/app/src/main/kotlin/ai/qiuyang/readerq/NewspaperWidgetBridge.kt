package ai.qiuyang.readerq

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

/**
 * Receives live newspaper briefing snapshots over `ai.qiuyang.readerq/widget_sync`
 * from Flutter and pushes updates to `ReaderQNewspaperWidgetProvider`.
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
