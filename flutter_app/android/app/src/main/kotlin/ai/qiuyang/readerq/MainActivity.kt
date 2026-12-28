package ai.qiuyang.readerq

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.lang.ref.WeakReference

class MainActivity : FlutterActivity() {

    companion object {
        private const val REQ_POST_NOTIFICATIONS = 20082
        private var currentActivityRef: WeakReference<MainActivity>? = null

        fun requestNotificationPermissionIfNeeded() {
            val activity = currentActivityRef?.get() ?: return
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
            if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                == PackageManager.PERMISSION_GRANTED
            ) {
                return
            }
            activity.runOnUiThread {
                try {
                    activity.requestPermissions(
                        arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                        REQ_POST_NOTIFICATIONS,
                    )
                } catch (_: Exception) {
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        currentActivityRef = WeakReference(this)
        DeepLinkBridge.routeIncomingUri(this, intent?.data)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        DeepLinkBridge.routeIncomingUri(this, intent.data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        DeepLinkBridge.configure(this, messenger)
        MediaSaverBridge.configure(this, messenger)
        NowPlayingAudioBridge.configure(this, messenger)
        NewspaperWidgetBridge.configure(this, messenger)
    }

    override fun onDestroy() {
        if (currentActivityRef?.get() === this) {
            currentActivityRef = null
        }
        DeepLinkBridge.detach()
        MediaSaverBridge.detach()
        NowPlayingAudioBridge.detach()
        NewspaperWidgetBridge.detach()
        super.onDestroy()
    }
}
