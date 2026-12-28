package ai.qiuyang.readerq

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Handles `readerq://` deep links across cold start (`onCreate`), warm wake (`onNewIntent`),
 * Bark notifications, and the Android "读客日报 · ReaderQ" AppWidget.
 *
 * Uses the same `ai.qiuyang.readerq/duo_shell` channel protocol and seq/ack handshake
 * as iOS `DuoShellBridge` so Dart routing stays 100% unified across platforms.
 */
object DeepLinkBridge {
    private const val CHANNEL_NAME = "ai.qiuyang.readerq/duo_shell"

    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var appContext: Context? = null

    private var deepLinkSeq: Long = 0L
    private var pendingSeq: Long = 0L
    private var pendingDeepLinkPayload: Map<String, Any>? = null
    private var isDartDeepLinkReady: Boolean = false

    fun configure(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        val ch = MethodChannel(messenger, CHANNEL_NAME)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialState" -> {
                    result.success(emptyMap<String, Any>())
                }
                "consumePendingDeepLink" -> {
                    isDartDeepLinkReady = true
                    result.success(pendingDeepLinkPayload)
                }
                "ackDeepLink" -> {
                    val seq = (call.arguments as? Map<*, *>)?.get("seq")
                    val ackSeq = when (seq) {
                        is Number -> seq.toLong()
                        else -> 0L
                    }
                    if (ackSeq >= pendingSeq) {
                        pendingDeepLinkPayload = null
                    }
                    result.success(null)
                }
                "syncWorkspaceState", "triggerHaptic", "setTabBarMinimized" -> {
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
        isDartDeepLinkReady = false
    }

    fun routeIncomingUri(context: Context, uri: Uri?) {
        if (uri == null) return
        if (!uri.scheme.equals("readerq", ignoreCase = true)) return

        val host = (uri.host ?: "").lowercase()
        val pathSegments = uri.pathSegments.filter { it.isNotBlank() }

        val payload: MutableMap<String, Any> = when (host) {
            "read", "open" -> {
                val rawId = pathSegments.firstOrNull()
                    ?: uri.getQueryParameter("id")
                    ?: ""
                val docId = Uri.decode(rawId).trim()
                if (docId.isEmpty()) return
                val map = mutableMapOf<String, Any>(
                    "action" to "open_doc",
                    "id" to docId,
                )
                val requestedView = uri.getQueryParameter("view")?.trim()?.lowercase()
                if (!requestedView.isNullOrEmpty()) {
                    map["view"] = requestedView
                }
                val seed = NewspaperWidgetStore.readSnapshotArticle(context, docId)
                if (seed != null) {
                    map["seed_meta"] = seed
                } else {
                    val querySeed = mutableMapOf<String, Any>("id" to docId)
                    for (name in uri.queryParameterNames) {
                        val v = uri.getQueryParameter(name)
                        if (!v.isNullOrEmpty()) {
                            querySeed[name] = v
                        }
                    }
                    if (querySeed.containsKey("title")) {
                        map["seed_meta"] = querySeed
                    }
                }
                map
            }
            "home" -> mutableMapOf("action" to "select_tab", "tab" to "home")
            "settings" -> mutableMapOf("action" to "select_tab", "tab" to "settings")
            "tab" -> {
                val tab = pathSegments.firstOrNull() ?: "home"
                mutableMapOf("action" to "select_tab", "tab" to tab)
            }
            else -> return
        }

        mainHandler.post {
            deepLinkSeq += 1L
            pendingSeq = deepLinkSeq
            payload["seq"] = deepLinkSeq
            val immutable = payload.toMap()
            pendingDeepLinkPayload = immutable
            if (isDartDeepLinkReady) {
                channel?.invokeMethod("onNativeCommand", immutable)
            }
        }
    }
}
