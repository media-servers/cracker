package com.cheesy.cracker.player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.cheesy.cracker.MainActivity
import com.cheesy.cracker.R
import com.cheesy.cracker.VideoPlayerActivity
import com.cheesy.cracker.objects.VideoPlayerObject

/**
 * Lightweight `mediaPlayback` foreground service that keeps Android's process,
 * CPU/Wi-Fi locks, and playback/relay alive while:
 * 1. Playing on a wired/wireless external monitor (`VideoPresentation`), or
 * 2. Serving a Google Cast / DLNA / Fire TV LAN relay (`LocalMediaProxy`).
 *
 * Normal phone-only playback (`isPrimary == true`) never starts this service.
 */
class ExternalPlaybackService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    private var currentMode: String = MODE_EXTERNAL_DISPLAY
    private var currentTitle: String = "Cracker"
    private var currentIsPlaying: Boolean = true

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START
        when (action) {
            ACTION_STOP -> {
                handleStopAction()
                return START_NOT_STICKY
            }

            ACTION_PLAY_PAUSE -> {
                handlePlayPauseAction()
                return START_STICKY
            }

            ACTION_START, ACTION_UPDATE -> {
                currentMode = intent?.getStringExtra(EXTRA_MODE) ?: currentMode
                currentTitle = intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() } ?: currentTitle
                currentIsPlaying = intent?.getBooleanExtra(EXTRA_IS_PLAYING, currentIsPlaying) ?: currentIsPlaying

                acquireLocksIfNeeded()
                promoteToForeground()
                return START_STICKY
            }

            else -> return START_NOT_STICKY
        }
    }

    private fun handlePlayPauseAction() {
        if (currentMode == MODE_CAST_RELAY) {
            val nextPlaying = !currentIsPlaying
            currentIsPlaying = nextPlaying
            val cmd = if (nextPlaying) "play" else "pause"
            Log.d(TAG, "Notification action in cast relay mode: $cmd")
            castActionListener?.invoke(cmd)
            updateNotification()
            return
        }

        val player = VideoPlayerObject.implementation.player
        if (player != null) {
            val shouldPlay = !(player.isPlaying || player.playWhenReady)
            if (shouldPlay) {
                VideoPlayerObject.implementation.play()
            } else {
                VideoPlayerObject.implementation.pause()
            }
            currentIsPlaying = shouldPlay
            Log.d(TAG, "Notification action in external display mode: isPlaying=$currentIsPlaying")
        } else {
            currentIsPlaying = !currentIsPlaying
        }
        updateNotification()
    }

    private fun handleStopAction() {
        Log.i(TAG, "Notification Stop received (mode=$currentMode)")
        if (currentMode == MODE_CAST_RELAY) {
            castActionListener?.invoke("stop")
        } else {
            VideoPlayerObject.implementation.pause()
            VideoPlayerObject.currentActivity?.runOnUiThread {
                VideoPlayerObject.currentActivity?.stopExternalPlaybackFromService()
            }
        }
        stopServiceInternal()
    }

    private fun promoteToForeground() {
        val notification = buildNotification()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            Log.d(TAG, "Foreground service active: mode=$currentMode title='$currentTitle' playing=$currentIsPlaying")
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException starting foreground service: ${e.message}")
        } catch (e: IllegalStateException) {
            Log.w(TAG, "IllegalStateException starting foreground service: ${e.message}")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to start foreground service: ${e.message}")
        }
    }

    private fun updateNotification() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        try {
            nm.notify(NOTIFICATION_ID, buildNotification())
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException updating notification: ${e.message}")
        }
    }

    private fun buildNotification(): Notification {
        val openTarget = if (currentMode == MODE_CAST_RELAY) {
            MainActivity::class.java
        } else {
            VideoPlayerActivity::class.java
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, openTarget).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val playPauseIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, ExternalPlaybackService::class.java).apply { action = ACTION_PLAY_PAUSE },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, ExternalPlaybackService::class.java).apply { action = ACTION_STOP },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val statusText = when {
            currentMode == MODE_CAST_RELAY && currentIsPlaying -> "Casting via LAN Relay"
            currentMode == MODE_CAST_RELAY -> "Cast Relay Active"
            currentIsPlaying -> "Playing on External Display"
            else -> "Paused on External Display"
        }

        val toggleLabel = if (currentIsPlaying) "Pause" else "Play"
        val toggleIcon = if (currentIsPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(currentTitle)
            .setContentText(statusText)
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .addAction(toggleIcon, toggleLabel, playPauseIntent)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", stopIntent)
            .build()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "External Display & Cast Relay",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Keeps external monitor playback and Cast relay active in the background"
            setShowBadge(false)
        }
        nm.createNotificationChannel(channel)
    }

    private fun acquireLocksIfNeeded() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "cracker:external_playback")
                    ?.apply { setReferenceCounted(false) }
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(MAX_LOCK_DURATION_MS)
                Log.d(TAG, "PARTIAL_WAKE_LOCK acquired")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to acquire PARTIAL_WAKE_LOCK: ${e.message}")
        }

        try {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm?.createWifiLock(lockMode, "cracker:external_wifi_lock")
                    ?.apply { setReferenceCounted(false) }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
                Log.d(TAG, "WifiLock acquired")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to acquire WifiLock: ${e.message}")
        }

        if (currentMode == MODE_CAST_RELAY) {
            try {
                if (multicastLock == null) {
                    val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    multicastLock = wm?.createMulticastLock("cracker:cast_service_multicast")
                        ?.apply { setReferenceCounted(false) }
                }
                if (multicastLock?.isHeld == false) {
                    multicastLock?.acquire()
                    Log.d(TAG, "MulticastLock acquired")
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to acquire MulticastLock: ${e.message}")
            }
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
                Log.d(TAG, "PARTIAL_WAKE_LOCK released")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to release PARTIAL_WAKE_LOCK: ${e.message}")
        }

        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
                Log.d(TAG, "WifiLock released")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to release WifiLock: ${e.message}")
        }

        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
                Log.d(TAG, "MulticastLock released")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to release MulticastLock: ${e.message}")
        }
    }

    private fun stopServiceInternal() {
        releaseLocks()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to stopForeground: ${e.message}")
        }
        stopSelf()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (currentMode == MODE_CAST_RELAY) {
            castActionListener?.invoke("stop")
        }
        stopServiceInternal()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseLocks()
        super.onDestroy()
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
        private const val CHANNEL_ID = "cracker_external_playback"
        private const val NOTIFICATION_ID = 4201
        private const val MAX_LOCK_DURATION_MS = 6 * 60 * 60 * 1000L // 6h safety cap

        const val MODE_EXTERNAL_DISPLAY = "external_display"
        const val MODE_CAST_RELAY = "cast_relay"

        private const val ACTION_START = "com.cheesy.cracker.action.EXT_PLAYBACK_START"
        private const val ACTION_UPDATE = "com.cheesy.cracker.action.EXT_PLAYBACK_UPDATE"
        private const val ACTION_PLAY_PAUSE = "com.cheesy.cracker.action.EXT_PLAYBACK_PLAY_PAUSE"
        private const val ACTION_STOP = "com.cheesy.cracker.action.EXT_PLAYBACK_STOP"

        private const val EXTRA_MODE = "mode"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_IS_PLAYING = "is_playing"

        @Volatile
        var castActionListener: ((String) -> Unit)? = null

        fun startExternalDisplay(context: Context, title: String?, isPlaying: Boolean) {
            val intent = Intent(context, ExternalPlaybackService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_MODE, MODE_EXTERNAL_DISPLAY)
                putExtra(EXTRA_TITLE, title ?: "Cracker")
                putExtra(EXTRA_IS_PLAYING, isPlaying)
            }
            safeStartForeground(context, intent)
        }

        fun startCastRelay(context: Context, title: String?, isPlaying: Boolean) {
            val intent = Intent(context, ExternalPlaybackService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_MODE, MODE_CAST_RELAY)
                putExtra(EXTRA_TITLE, title ?: "Cracker Cast")
                putExtra(EXTRA_IS_PLAYING, isPlaying)
            }
            safeStartForeground(context, intent)
        }

        fun updateState(context: Context, mode: String, title: String?, isPlaying: Boolean) {
            val intent = Intent(context, ExternalPlaybackService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_MODE, mode)
                putExtra(EXTRA_TITLE, title ?: "Cracker")
                putExtra(EXTRA_IS_PLAYING, isPlaying)
            }
            runCatching { context.startService(intent) }
                .onFailure { Log.w(TAG, "Failed to update ExternalPlaybackService: ${it.message}") }
        }

        fun stop(context: Context) {
            runCatching {
                context.stopService(Intent(context, ExternalPlaybackService::class.java))
            }.onFailure {
                Log.w(TAG, "Failed to stop ExternalPlaybackService: ${it.message}")
            }
        }

        private fun safeStartForeground(context: Context, intent: Intent) {
            try {
                ContextCompat.startForegroundService(context, intent)
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Cannot start ExternalPlaybackService in current state: ${e.message}")
            } catch (e: SecurityException) {
                Log.w(TAG, "SecurityException starting ExternalPlaybackService: ${e.message}")
            } catch (e: Exception) {
                Log.w(TAG, "Unexpected error starting ExternalPlaybackService: ${e.message}")
            }
        }
    }
}
