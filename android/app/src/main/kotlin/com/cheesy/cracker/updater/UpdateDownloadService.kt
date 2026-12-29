package com.cheesy.cracker.updater

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.cheesy.cracker.MainActivity
import com.cheesy.cracker.R
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native `dataSync` foreground service that downloads the Cracker APK update
 * while holding a `PARTIAL_WAKE_LOCK` and displaying a live progress
 * notification, then automatically commits `PackageInstaller.Session`
 * (`USER_ACTION_NOT_REQUIRED` on Android 12+) even if the screen is locked.
 */
class UpdateDownloadService : Service() {

    companion object {
        private const val TAG = "CrackerUpdateSvc"
        const val CHANNEL_ID = "cracker_updates"
        const val NOTIFICATION_ID = 4402

        const val ACTION_START = "com.cheesy.cracker.updater.START_DOWNLOAD"
        const val ACTION_CANCEL = "com.cheesy.cracker.updater.CANCEL_DOWNLOAD"
        const val EXTRA_URL = "url"
        const val EXTRA_VERSION = "version"
        const val EXTRA_EXPECTED_BYTES = "expectedBytes"

        private const val WAKE_LOCK_TIMEOUT_MS = 20L * 60L * 1000L

        @Volatile
        var currentStateMap: Map<String, Any?> = mapOf(
            "state" to "idle",
            "bytesRead" to 0L,
            "totalBytes" to 0L,
            "error" to null,
        )
            private set

        @Volatile
        var progressListener: ((Map<String, Any?>) -> Unit)? = null

        fun start(context: Context, url: String, version: String, expectedBytes: Long) {
            val intent = Intent(context, UpdateDownloadService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_URL, url)
                putExtra(EXTRA_VERSION, version)
                putExtra(EXTRA_EXPECTED_BYTES, expectedBytes)
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun cancel(context: Context) {
            val intent = Intent(context, UpdateDownloadService::class.java).apply {
                action = ACTION_CANCEL
            }
            context.startService(intent)
        }
    }

    private val executor = Executors.newSingleThreadExecutor()
    private val cancelled = AtomicBoolean(false)
    private val downloading = AtomicBoolean(false)
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_CANCEL -> {
                cancelled.set(true)
                emitState("cancelled", 0L, 0L, null)
                UpdateInstallReceiver.cleanupCachedApks(applicationContext)
                stopForegroundAndSelf()
                return START_NOT_STICKY
            }

            ACTION_START -> {
                val url = intent.getStringExtra(EXTRA_URL) ?: ""
                val version = intent.getStringExtra(EXTRA_VERSION) ?: ""
                val expectedBytes = intent.getLongExtra(EXTRA_EXPECTED_BYTES, 0L)
                if (url.isBlank()) {
                    emitState("error", 0L, 0L, "Empty APK download URL")
                    stopForegroundAndSelf()
                    return START_NOT_STICKY
                }
                if (downloading.compareAndSet(false, true)) {
                    cancelled.set(false)
                    promoteForeground(buildProgressNotification(version, 0, 0L, expectedBytes))
                    executor.execute { runDownloadAndInstall(url, version, expectedBytes) }
                }
                return START_NOT_STICKY
            }

            else -> return START_NOT_STICKY
        }
    }

    private fun runDownloadAndInstall(urlStr: String, version: String, expectedBytes: Long) {
        acquireWakeLock()
        var conn: HttpURLConnection? = null
        val updatesDir = File(cacheDir, "updates").apply { mkdirs() }
        val partFile = File(updatesDir, "cracker-latest.apk.part")
        val targetFile = File(updatesDir, "cracker-latest.apk")

        try {
            if (partFile.exists()) partFile.delete()

            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 15_000
                readTimeout = 30_000
                instanceFollowRedirects = true
                setRequestProperty("User-Agent", "Cracker-Updater")
            }

            val code = conn.responseCode
            if (code !in 200..299) {
                throw Exception("APK download failed (HTTP $code)")
            }

            val contentLen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                conn.contentLengthLong
            } else {
                conn.contentLength.toLong()
            }
            val totalBytes = if (contentLen > 0L) contentLen else expectedBytes

            var bytesRead = 0L
            var lastNotifyMs = 0L
            emitState("downloading", 0L, totalBytes, null)

            conn.inputStream.use { input ->
                FileOutputStream(partFile).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (cancelled.get()) {
                            throw InterruptedException("Download cancelled")
                        }
                        val read = input.read(buffer)
                        if (read <= 0) break
                        output.write(buffer, 0, read)
                        bytesRead += read

                        val now = System.currentTimeMillis()
                        if (now - lastNotifyMs >= 180 || (totalBytes > 0 && bytesRead >= totalBytes)) {
                            lastNotifyMs = now
                            emitState("downloading", bytesRead, totalBytes, null)
                            val pct = if (totalBytes > 0) ((bytesRead * 100) / totalBytes).toInt().coerceIn(0, 100) else 0
                            updateNotification(buildProgressNotification(version, pct, bytesRead, totalBytes))
                        }
                    }
                    output.flush()
                }
            }

            if (cancelled.get()) {
                throw InterruptedException("Download cancelled")
            }

            if (targetFile.exists()) targetFile.delete()
            if (!partFile.renameTo(targetFile)) {
                partFile.copyTo(targetFile, overwrite = true)
                partFile.delete()
            }

            emitState("installing", bytesRead, totalBytes, null)
            updateNotification(buildInstallingNotification(version))
            commitPackageInstallerSession(targetFile)
        } catch (e: InterruptedException) {
            Log.i(TAG, "Download cancelled by user")
            UpdateInstallReceiver.cleanupCachedApks(applicationContext)
            emitState("cancelled", 0L, 0L, null)
        } catch (e: Exception) {
            Log.e(TAG, "Download/install failed: ${e.message}", e)
            UpdateInstallReceiver.cleanupCachedApks(applicationContext)
            emitState("error", 0L, 0L, e.message ?: "Download failed")
        } finally {
            conn?.disconnect()
            downloading.set(false)
            releaseWakeLock()
            stopForegroundAndSelf()
        }
    }

    private fun commitPackageInstallerSession(apkFile: File) {
        var session: PackageInstaller.Session? = null
        try {
            val installer = packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
                setAppPackageName(packageName)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                }
            }
            val sessionId = installer.createSession(params)
            session = installer.openSession(sessionId)
            val sizeBytes = apkFile.length()
            apkFile.inputStream().use { input ->
                session.openWrite("cracker_update", 0, sizeBytes).use { output ->
                    input.copyTo(output, bufferSize = 64 * 1024)
                    session.fsync(output)
                }
            }
            val commitIntent = Intent(this, UpdateInstallReceiver::class.java).apply {
                action = UpdateInstallReceiver.ACTION_INSTALL_COMMIT
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val pendingIntent = PendingIntent.getBroadcast(this, sessionId, commitIntent, flags)
            session.commit(pendingIntent.intentSender)
            Log.i(TAG, "Committed PackageInstaller session $sessionId from UpdateDownloadService")
        } catch (e: Exception) {
            runCatching { session?.abandon() }
            throw e
        }
    }

    private fun emitState(state: String, bytesRead: Long, totalBytes: Long, error: String?) {
        val map = mapOf<String, Any?>(
            "state" to state,
            "bytesRead" to bytesRead,
            "totalBytes" to totalBytes,
            "error" to error,
        )
        currentStateMap = map
        progressListener?.invoke(map)
    }

    private fun promoteForeground(notification: Notification) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.w(TAG, "startForeground failed: ${e.message}")
        }
    }

    private fun updateNotification(notification: Notification) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        runCatching { nm.notify(NOTIFICATION_ID, notification) }
    }

    private fun buildProgressNotification(
        version: String,
        pct: Int,
        bytesRead: Long,
        totalBytes: Long,
    ): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val cancelIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, UpdateDownloadService::class.java).apply { action = ACTION_CANCEL },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val title = if (version.isNotBlank()) "Downloading Cracker v$version · $pct%" else "Downloading Cracker · $pct%"
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setProgress(100, pct, totalBytes <= 0L)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Cancel", cancelIntent)
            .build()
    }

    private fun buildInstallingNotification(version: String): Notification {
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(if (version.isNotBlank()) "Installing Cracker v$version..." else "Installing update...")
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setProgress(0, 0, true)
            .build()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "App Updates", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Background APK download and installation progress"
                setShowBadge(false)
            }
        )
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "cracker:update_download")
                    ?.apply { setReferenceCounted(false) }
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to acquire PARTIAL_WAKE_LOCK: ${e.message}")
        }
    }

    private fun releaseWakeLock() {
        runCatching {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        }
    }

    private fun stopForegroundAndSelf() {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        }
        stopSelf()
    }

    override fun onDestroy() {
        releaseWakeLock()
        executor.shutdownNow()
        super.onDestroy()
    }
}
