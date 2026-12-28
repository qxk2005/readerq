package ai.qiuyang.readerq

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Mirrors iOS `NowPlayingAudioBridge` over `ai.qiuyang.readerq/now_playing`,
 * delegating playback & MediaSession controls to `ReaderQAudioPlaybackService`.
 */
object NowPlayingAudioBridge {
    private const val CHANNEL_NAME = "ai.qiuyang.readerq/now_playing"

    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingCommands = mutableListOf<(ReaderQAudioPlaybackService) -> Unit>()
    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var requestedNotificationPermission = false

    fun configure(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        val ch = MethodChannel(messenger, CHANNEL_NAME)
        ch.setMethodCallHandler { call, result ->
            val args = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any>()
            when (call.method) {
                "activateSession" -> {
                    maybeRequestNotificationPermission()
                    withService { it.activateSession() }
                    result.success(true)
                }
                "playFile" -> {
                    val path = (args["path"] as? String)?.trim().orEmpty()
                    if (path.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val rate = (args["rate"] as? Number)?.toDouble() ?: 1.0
                    maybeRequestNotificationPermission()
                    withService { it.playFile(path, rate) }
                    result.success(true)
                }
                "pausePlayback" -> {
                    ReaderQAudioPlaybackService.getInstance()?.pausePlayback()
                    result.success(true)
                }
                "resumePlayback" -> {
                    val rate = (args["rate"] as? Number)?.toDouble() ?: 1.0
                    withService { it.resumePlayback(rate) }
                    result.success(true)
                }
                "setPlaybackRate" -> {
                    val rate = (args["rate"] as? Number)?.toDouble() ?: 1.0
                    ReaderQAudioPlaybackService.getInstance()?.setPlaybackRate(rate)
                    result.success(true)
                }
                "stopPlayback" -> {
                    ReaderQAudioPlaybackService.getInstance()?.stopPlayback()
                    result.success(true)
                }
                "updateNowPlaying" -> {
                    maybeRequestNotificationPermission()
                    withService { it.updateNowPlaying(args) }
                    result.success(true)
                }
                "clearNowPlaying" -> {
                    pendingCommands.clear()
                    ReaderQAudioPlaybackService.getInstance()?.clearNowPlaying()
                    result.success(true)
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

    fun onServiceReady(service: ReaderQAudioPlaybackService) {
        mainHandler.post {
            val queued = pendingCommands.toList()
            pendingCommands.clear()
            for (cmd in queued) {
                cmd(service)
            }
        }
    }

    fun emitChunkComplete() {
        mainHandler.post {
            channel?.invokeMethod("onChunkComplete", null)
        }
    }

    fun emitRemoteCommand(action: String) {
        mainHandler.post {
            channel?.invokeMethod("onRemoteCommand", mapOf("action" to action))
        }
    }

    fun emitSeekCommand(positionSeconds: Double) {
        mainHandler.post {
            channel?.invokeMethod(
                "onRemoteCommand",
                mapOf("action" to "seekPosition", "positionSeconds" to positionSeconds),
            )
        }
    }

    private fun withService(block: (ReaderQAudioPlaybackService) -> Unit) {
        val current = ReaderQAudioPlaybackService.getInstance()
        if (current != null) {
            block(current)
            return
        }
        pendingCommands.add(block)
        val ctx = appContext ?: return
        try {
            val intent = Intent(ctx, ReaderQAudioPlaybackService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(intent)
            } else {
                ctx.startService(intent)
            }
        } catch (_: Exception) {
            try {
                ctx.startService(Intent(ctx, ReaderQAudioPlaybackService::class.java))
            } catch (_: Exception) {
            }
        }
    }

    private fun maybeRequestNotificationPermission() {
        if (requestedNotificationPermission) return
        requestedNotificationPermission = true
        MainActivity.requestNotificationPermissionIfNeeded()
    }
}
