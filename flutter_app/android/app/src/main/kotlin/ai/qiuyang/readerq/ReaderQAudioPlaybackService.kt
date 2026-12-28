package ai.qiuyang.readerq

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.MediaPlayer
import android.media.PlaybackParams
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.LruCache
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Native Android Foreground Service hosting `MediaSession`, `MediaPlayer`, AudioFocus,
 * becoming-noisy protection, and `Notification.MediaStyle` lock-screen controls.
 *
 * Uses only platform SDK APIs (API 26–36) with zero extra Gradle dependencies.
 */
class ReaderQAudioPlaybackService : Service() {

    companion object {
        const val CHANNEL_ID = "readerq_audiobook_playback"
        const val NOTIFICATION_ID = 20081

        const val ACTION_PREV = "ai.qiuyang.readerq.audio.PREV"
        const val ACTION_TOGGLE = "ai.qiuyang.readerq.audio.TOGGLE"
        const val ACTION_NEXT = "ai.qiuyang.readerq.audio.NEXT"
        const val ACTION_STOP = "ai.qiuyang.readerq.audio.STOP"

        @Volatile
        private var instance: ReaderQAudioPlaybackService? = null

        fun getInstance(): ReaderQAudioPlaybackService? = instance
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val artworkExecutor = Executors.newSingleThreadExecutor()
    private val artworkCache = object : LruCache<String, Bitmap>(6 * 1024 * 1024) {
        override fun sizeOf(key: String, value: Bitmap): Int = value.byteCount
    }

    private lateinit var audioManager: AudioManager
    private lateinit var notificationManager: NotificationManager
    private lateinit var mediaSession: MediaSession
    private var audioFocusRequest: AudioFocusRequest? = null
    private var mediaPlayer: MediaPlayer? = null
    private var noisyReceiverRegistered = false

    private var isPlaying = false
    private var isPausedMidChunk = false
    private var isPrepared = false
    private var activeRate = 1.0f
    private var currentTitle = "ReaderQ 精读朗读"
    private var currentArtist = "ReaderQ"
    private var currentAlbum = "精读"
    private var totalDurationSec = 60.0
    private var chunkStartSec = 0.0
    private var currentCoverUrl = ""
    private var currentArtwork: Bitmap? = null
    private var isForegroundActive = false
    private var resumeOnFocusGain = false

    private val progressTicker = object : Runnable {
        override fun run() {
            if (isPlaying) {
                updatePlaybackState()
                mainHandler.postDelayed(this, 500L)
            }
        }
    }

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && isPlaying) {
                pausePlayback()
                NowPlayingAudioBridge.emitRemoteCommand("pause")
            }
        }
    }

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS -> {
                resumeOnFocusGain = false
                if (isPlaying) {
                    pausePlayback()
                    NowPlayingAudioBridge.emitRemoteCommand("pause")
                }
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                if (isPlaying) {
                    resumeOnFocusGain = true
                    pausePlayback()
                    NowPlayingAudioBridge.emitRemoteCommand("pause")
                }
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                try {
                    mediaPlayer?.setVolume(0.25f, 0.25f)
                } catch (_: Exception) {
                }
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                try {
                    mediaPlayer?.setVolume(1.0f, 1.0f)
                } catch (_: Exception) {
                }
                if (resumeOnFocusGain && isPausedMidChunk) {
                    resumeOnFocusGain = false
                    resumePlayback(activeRate.toDouble())
                    NowPlayingAudioBridge.emitRemoteCommand("play")
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        instance = this
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        ensureNotificationChannel()

        mediaSession = MediaSession(this, "ReaderQAudiobook").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    NowPlayingAudioBridge.emitRemoteCommand("play")
                }

                override fun onPause() {
                    NowPlayingAudioBridge.emitRemoteCommand("pause")
                }

                override fun onSkipToNext() {
                    NowPlayingAudioBridge.emitRemoteCommand("next")
                }

                override fun onSkipToPrevious() {
                    NowPlayingAudioBridge.emitRemoteCommand("previous")
                }

                override fun onStop() {
                    clearNowPlaying()
                    NowPlayingAudioBridge.emitRemoteCommand("pause")
                }

                override fun onSeekTo(pos: Long) {
                    val targetSec = (pos / 1000.0).coerceAtLeast(0.0)
                    NowPlayingAudioBridge.emitSeekCommand(targetSec)
                }
            })
            isActive = true
        }

        registerNoisyReceiverIfNeeded()
        NowPlayingAudioBridge.onServiceReady(this)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREV -> NowPlayingAudioBridge.emitRemoteCommand("previous")
            ACTION_TOGGLE -> NowPlayingAudioBridge.emitRemoteCommand("toggle")
            ACTION_NEXT -> NowPlayingAudioBridge.emitRemoteCommand("next")
            ACTION_STOP -> {
                clearNowPlaying()
                NowPlayingAudioBridge.emitRemoteCommand("pause")
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(progressTicker)
        unregisterNoisyReceiverIfNeeded()
        releasePlayer()
        abandonAudioFocus()
        mediaSession.isActive = false
        mediaSession.release()
        artworkExecutor.shutdownNow()
        if (instance === this) {
            instance = null
        }
        super.onDestroy()
    }

    fun activateSession() {
        requestAudioFocus()
        mediaSession.isActive = true
    }

    fun playFile(path: String, rate: Double) {
        val file = File(path)
        if (!file.exists()) return
        activeRate = rate.toFloat().coerceIn(0.75f, 2.0f)
        requestAudioFocus()
        mediaSession.isActive = true

        releasePlayer()
        isPrepared = false
        isPausedMidChunk = false

        try {
            val mp = MediaPlayer().apply {
                setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                setDataSource(path)
                setOnPreparedListener { preparedPlayer ->
                    isPrepared = true
                    applyRateToPlayer(preparedPlayer, activeRate)
                    preparedPlayer.start()
                    this@ReaderQAudioPlaybackService.isPlaying = true
                    isPausedMidChunk = false
                    updatePlaybackState()
                    promoteOrUpdateForeground()
                    mainHandler.removeCallbacks(progressTicker)
                    mainHandler.postDelayed(progressTicker, 500L)
                }
                setOnCompletionListener {
                    this@ReaderQAudioPlaybackService.isPlaying = false
                    isPausedMidChunk = false
                    mainHandler.removeCallbacks(progressTicker)
                    updatePlaybackState()
                    NowPlayingAudioBridge.emitChunkComplete()
                }
                setOnErrorListener { _, _, _ ->
                    this@ReaderQAudioPlaybackService.isPlaying = false
                    isPausedMidChunk = false
                    mainHandler.removeCallbacks(progressTicker)
                    updatePlaybackState()
                    NowPlayingAudioBridge.emitChunkComplete()
                    true
                }
                prepareAsync()
            }
            mediaPlayer = mp
            isPlaying = true
            promoteOrUpdateForeground()
        } catch (_: Exception) {
            isPlaying = false
            updatePlaybackState()
            NowPlayingAudioBridge.emitChunkComplete()
        }
    }

    fun pausePlayback() {
        mainHandler.removeCallbacks(progressTicker)
        try {
            if (isPrepared && mediaPlayer?.isPlaying == true) {
                mediaPlayer?.pause()
                isPausedMidChunk = true
            }
        } catch (_: Exception) {
        }
        isPlaying = false
        updatePlaybackState()
        updateNotificationOnly()
    }

    fun resumePlayback(rate: Double) {
        activeRate = rate.toFloat().coerceIn(0.75f, 2.0f)
        requestAudioFocus()
        try {
            val mp = mediaPlayer
            if (mp != null && isPrepared) {
                applyRateToPlayer(mp, activeRate)
                mp.start()
                isPlaying = true
                isPausedMidChunk = false
                updatePlaybackState()
                promoteOrUpdateForeground()
                mainHandler.removeCallbacks(progressTicker)
                mainHandler.postDelayed(progressTicker, 500L)
            }
        } catch (_: Exception) {
        }
    }

    fun setPlaybackRate(rate: Double) {
        activeRate = rate.toFloat().coerceIn(0.75f, 2.0f)
        val mp = mediaPlayer
        if (mp != null && isPrepared) {
            applyRateToPlayer(mp, activeRate)
        }
        updatePlaybackState()
    }

    fun stopPlayback() {
        mainHandler.removeCallbacks(progressTicker)
        releasePlayer()
        isPlaying = false
        isPausedMidChunk = false
        updatePlaybackState()
    }

    fun updateNowPlaying(args: Map<*, *>) {
        val title = (args["title"] as? String)?.trim().orEmpty()
        val artist = (args["artist"] as? String)?.trim().orEmpty()
        val album = (args["album"] as? String)?.trim().orEmpty()
        val coverUrl = (args["coverUrl"] as? String)?.trim().orEmpty()

        if (title.isNotEmpty()) currentTitle = title
        if (artist.isNotEmpty()) currentArtist = artist
        if (album.isNotEmpty()) currentAlbum = album
        totalDurationSec = ((args["totalDurationSec"] as? Number)?.toDouble() ?: totalDurationSec)
            .coerceAtLeast(1.0)
        chunkStartSec = ((args["chunkStartSec"] as? Number)?.toDouble() ?: chunkStartSec)
            .coerceAtLeast(0.0)
        activeRate = ((args["rate"] as? Number)?.toFloat() ?: activeRate).coerceIn(0.75f, 2.0f)

        val requestedPlaying = args["isPlaying"] as? Boolean
        if (requestedPlaying != null) {
            isPlaying = requestedPlaying
        }

        if (coverUrl != currentCoverUrl) {
            currentCoverUrl = coverUrl
            if (coverUrl.isEmpty()) {
                currentArtwork = null
            } else {
                val cached = artworkCache.get(coverUrl)
                if (cached != null && !cached.isRecycled) {
                    currentArtwork = cached
                } else {
                    fetchArtworkAsync(coverUrl)
                }
            }
        }

        updateMediaMetadata()
        updatePlaybackState()
        promoteOrUpdateForeground()
    }

    fun clearNowPlaying() {
        mainHandler.removeCallbacks(progressTicker)
        releasePlayer()
        abandonAudioFocus()
        isPlaying = false
        isPausedMidChunk = false
        updatePlaybackState()
        if (isForegroundActive) {
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (_: Exception) {
            }
            isForegroundActive = false
        }
        try {
            notificationManager.cancel(NOTIFICATION_ID)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    private fun applyRateToPlayer(mp: MediaPlayer, rate: Float) {
        try {
            val params = PlaybackParams().setSpeed(rate)
            mp.playbackParams = params
        } catch (_: Exception) {
        }
    }

    private fun releasePlayer() {
        isPrepared = false
        val mp = mediaPlayer
        mediaPlayer = null
        if (mp != null) {
            try {
                if (mp.isPlaying) mp.stop()
            } catch (_: Exception) {
            }
            try {
                mp.reset()
            } catch (_: Exception) {
            }
            try {
                mp.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "听书朗读播放控制",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "ReaderQ 听书锁屏与通知栏播放控制"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                enableVibration(false)
                setSound(null, null)
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun updateMediaMetadata() {
        val builder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, currentArtist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, currentAlbum)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, (totalDurationSec * 1000.0).toLong())
        val art = currentArtwork
        if (art != null && !art.isRecycled) {
            builder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, art)
        }
        mediaSession.setMetadata(builder.build())
    }

    private fun currentArticlePositionMs(): Long {
        val chunkOffsetSec = try {
            val mp = mediaPlayer
            if (mp != null && isPrepared) {
                (mp.currentPosition / 1000.0) / activeRate.coerceAtLeast(0.5f)
            } else {
                0.0
            }
        } catch (_: Exception) {
            0.0
        }
        val combinedSec = (chunkStartSec + chunkOffsetSec).coerceIn(0.0, totalDurationSec)
        return (combinedSec * 1000.0).toLong()
    }

    private fun updatePlaybackState() {
        val state = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val speed = if (isPlaying) activeRate else 0f
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_STOP
        mediaSession.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(state, currentArticlePositionMs(), speed)
                .build()
        )
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPending = PendingIntent.getActivity(
            this,
            100,
            openIntent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        val prevPending = serviceActionPendingIntent(ACTION_PREV, 101)
        val togglePending = serviceActionPendingIntent(ACTION_TOGGLE, 102)
        val nextPending = serviceActionPendingIntent(ACTION_NEXT, 103)

        val toggleIcon = if (isPlaying) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.ic_media_play
        }
        val toggleLabel = if (isPlaying) "暂停" else "播放"

        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(currentTitle)
            .setContentText(currentArtist)
            .setSubText(currentAlbum)
            .setContentIntent(contentPending)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(isPlaying)
            .setShowWhen(false)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "上一句",
                    prevPending,
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    toggleIcon,
                    toggleLabel,
                    togglePending,
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "下一句",
                    nextPending,
                ).build()
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(mediaSession.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )

        val art = currentArtwork
        if (art != null && !art.isRecycled) {
            builder.setLargeIcon(art)
        }
        return builder.build()
    }

    private fun serviceActionPendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, ReaderQAudioPlaybackService::class.java).apply {
            this.action = action
        }
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private fun promoteOrUpdateForeground() {
        val notification = buildNotification()
        try {
            if (!isForegroundActive) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
                isForegroundActive = true
            } else {
                notificationManager.notify(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            try {
                notificationManager.notify(NOTIFICATION_ID, notification)
            } catch (_: Exception) {
            }
        }
    }

    private fun updateNotificationOnly() {
        try {
            notificationManager.notify(NOTIFICATION_ID, buildNotification())
        } catch (_: Exception) {
        }
    }

    private fun requestAudioFocus() {
        try {
            if (audioFocusRequest == null) {
                audioFocusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .setOnAudioFocusChangeListener(audioFocusListener)
                    .build()
            }
            audioFocusRequest?.let { audioManager.requestAudioFocus(it) }
        } catch (_: Exception) {
        }
    }

    private fun abandonAudioFocus() {
        try {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
        } catch (_: Exception) {
        }
    }

    private fun registerNoisyReceiverIfNeeded() {
        if (noisyReceiverRegistered) return
        try {
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(becomingNoisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(becomingNoisyReceiver, filter)
            }
            noisyReceiverRegistered = true
        } catch (_: Exception) {
        }
    }

    private fun unregisterNoisyReceiverIfNeeded() {
        if (!noisyReceiverRegistered) return
        try {
            unregisterReceiver(becomingNoisyReceiver)
        } catch (_: Exception) {
        }
        noisyReceiverRegistered = false
    }

    private fun fetchArtworkAsync(urlStr: String) {
        artworkExecutor.execute {
            try {
                if (!urlStr.startsWith("http://") && !urlStr.startsWith("https://")) return@execute
                val conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                    connectTimeout = 8000
                    readTimeout = 8000
                    instanceFollowRedirects = true
                }
                conn.connect()
                if (conn.responseCode !in 200..299) return@execute
                val bytes = conn.inputStream.use { it.readBytes() }
                conn.disconnect()
                val bitmap = decodeSampledBitmap(bytes, 512, 512) ?: return@execute
                artworkCache.put(urlStr, bitmap)
                mainHandler.post {
                    if (currentCoverUrl == urlStr) {
                        currentArtwork = bitmap
                        updateMediaMetadata()
                        updateNotificationOnly()
                    }
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun decodeSampledBitmap(bytes: ByteArray, reqWidth: Int, reqHeight: Int): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        var inSampleSize = 1
        while (bounds.outHeight / inSampleSize > reqHeight || bounds.outWidth / inSampleSize > reqWidth) {
            inSampleSize *= 2
        }
        val opts = BitmapFactory.Options().apply { this.inSampleSize = inSampleSize }
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts)
    }
}
