package com.cheesy.cracker.updater

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import com.cheesy.cracker.R
import java.io.File

/**
 * Receives `PackageInstaller.Session` commit results and `MY_PACKAGE_REPLACED`
 * broadcasts to support Metrolist-style prompt-free in-app updates and
 * automatic `<cacheDir>/updates/` APK cleanup.
 */
class UpdateInstallReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "CrackerUpdater"
        const val ACTION_INSTALL_COMMIT = "com.cheesy.cracker.ACTION_INSTALL_COMMIT"
        private const val CHANNEL_ID = "cracker_app_updates"
        private const val NOTIFICATION_ID = 4401

        @Volatile
        var isAppResumed: Boolean = false

        @Volatile
        var installResultListener: ((success: Boolean, message: String?) -> Unit)? = null

        fun cleanupCachedApks(context: Context) {
            try {
                val updatesDir = File(context.cacheDir, "updates")
                if (updatesDir.exists()) {
                    updatesDir.listFiles()?.forEach { file ->
                        if (file.isFile && (file.name.endsWith(".apk") || file.name.endsWith(".part"))) {
                            file.delete()
                        }
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "Failed to clean cached APKs: ${e.message}")
            }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                Log.i(TAG, "MY_PACKAGE_REPLACED: clearing update notification and cached APKs")
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.cancel(NOTIFICATION_ID)
                cleanupCachedApks(context)
            }

            ACTION_INSTALL_COMMIT -> {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                Log.i(TAG, "PackageInstaller commit status=$status message=$message")

                when (status) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        @Suppress("DEPRECATION")
                        val confirmIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                        } else {
                            intent.getParcelableExtra(Intent.EXTRA_INTENT)
                        }
                        if (confirmIntent == null) {
                            installResultListener?.invoke(false, "Installer confirmation intent missing")
                            return
                        }
                        confirmIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        if (isAppResumed) {
                            context.startActivity(confirmIntent)
                        } else {
                            postConfirmNotification(context, confirmIntent)
                        }
                    }

                    PackageInstaller.STATUS_SUCCESS -> {
                        cleanupCachedApks(context)
                        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                        nm?.cancel(NOTIFICATION_ID)
                        installResultListener?.invoke(true, null)
                    }

                    else -> {
                        cleanupCachedApks(context)
                        installResultListener?.invoke(false, message ?: "Installation failed (status $status)")
                    }
                }
            }
        }
    }

    private fun postConfirmNotification(context: Context, confirmIntent: Intent) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(CHANNEL_ID) == null) {
            val ch = NotificationChannel(CHANNEL_ID, "App Updates", NotificationManager.IMPORTANCE_HIGH)
            nm.createNotificationChannel(ch)
        }
        val pi = PendingIntent.getActivity(
            context,
            NOTIFICATION_ID,
            confirmIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notif = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("Cracker update ready")
            .setContentText("Tap to finish installing the update")
            .setContentIntent(pi)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .build()
        try {
            nm.notify(NOTIFICATION_ID, notif)
        } catch (e: SecurityException) {
            Log.w(TAG, "Cannot post update notification: ${e.message}")
        }
    }
}
