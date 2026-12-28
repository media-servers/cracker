package com.cheesy.cracker

import BatteryOptimizationPigeon
import FlutterError
import LocalNetworkPermissionPigeon
import NativeVideoActivity
import PlayerSettingsPigeon
import StartResult
import TranslationsPigeon
import VideoPlayerApi
import VideoPlayerControlsCallback
import VideoPlayerListenerCallback
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import android.net.Uri
import android.util.Log
import android.provider.Settings
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import com.ryanheise.audioservice.AudioServiceFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.cheesy.cracker.cast.WifiDiscoveryHelper
import com.cheesy.cracker.objects.PlayerSettingsObject
import com.cheesy.cracker.objects.TranslationsMessenger
import com.cheesy.cracker.objects.VideoPlayerObject
import com.cheesy.cracker.utility.leanBackEnabled
import androidx.core.net.toUri
import com.cheesy.cracker.wallpaper.WallpaperApi
import com.cheesy.cracker.wallpaper.WallpaperApiUtility
import java.io.File
import java.util.Objects

class WallpaperFileProvider : FileProvider()

class MainActivity : AudioServiceFragmentActivity(), NativeVideoActivity {
    private lateinit var videoPlayerLauncher: ActivityResultLauncher<Intent>
    private var videoPlayerCallback: ((Result<StartResult>) -> Unit)? = null
    private lateinit var wifiDiscoveryHelper: WifiDiscoveryHelper

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        wifiDiscoveryHelper = WifiDiscoveryHelper(applicationContext)
        wifiDiscoveryHelper.start()

        val castDiscoveryChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.cheesy.cracker/cast_discovery"
        )
        com.cheesy.cracker.player.ExternalPlaybackService.castActionListener = { action ->
            runOnUiThread {
                castDiscoveryChannel.invokeMethod("onCastNotificationAction", action)
            }
        }
        castDiscoveryChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireMulticastLock" -> {
                    result.success(wifiDiscoveryHelper.acquireMulticastLock())
                }

                "releaseMulticastLock" -> {
                    wifiDiscoveryHelper.releaseMulticastLock()
                    result.success(true)
                }

                "getNetworkInfo" -> {
                    result.success(wifiDiscoveryHelper.getNetworkInfo())
                }

                "scanSsdpOnWifi" -> {
                    val targets = call.argument<List<String>>("targets") ?: emptyList()
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 4500
                    wifiDiscoveryHelper.scanSsdpOnWifi(targets, timeoutMs) { responses ->
                        runOnUiThread { result.success(responses) }
                    }
                }

                "scanMdnsOnWifi" -> {
                    val queryBytes = call.argument<ByteArray>("queryBytes")
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 4500
                    if (queryBytes == null) {
                        result.success(emptyList<Map<String, Any>>())
                    } else {
                        wifiDiscoveryHelper.scanMdnsOnWifi(queryBytes, timeoutMs) { packets ->
                            runOnUiThread { result.success(packets) }
                        }
                    }
                }

                "openCastSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_CAST_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        Log.w("CastDiscovery", "Failed to open cast settings: ${e.message}")
                        result.success(false)
                    }
                }

                "hasExternalDisplay" -> {
                    val hasExternal = try {
                        val dm = getSystemService(Context.DISPLAY_SERVICE) as android.hardware.display.DisplayManager
                        val dmDisplay = dm.getDisplays(android.hardware.display.DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
                            .firstOrNull { it.displayId != android.view.Display.DEFAULT_DISPLAY && it.isValid }
                        if (dmDisplay != null) {
                            Log.i("CrackerExternalDisplay", "hasExternalDisplay=true via DisplayManager (id=${dmDisplay.displayId}, name='${dmDisplay.name}')")
                            true
                        } else {
                            val mr = getSystemService(Context.MEDIA_ROUTER_SERVICE) as? android.media.MediaRouter
                            val mrDisplay = mr?.getSelectedRoute(android.media.MediaRouter.ROUTE_TYPE_LIVE_VIDEO)?.presentationDisplay
                            val found = mrDisplay != null && mrDisplay.displayId != android.view.Display.DEFAULT_DISPLAY && mrDisplay.isValid
                            if (found) {
                                Log.i("CrackerExternalDisplay", "hasExternalDisplay=true via MediaRouter (id=${mrDisplay.displayId}, name='${mrDisplay.name}')")
                            }
                            found
                        }
                    } catch (e: Exception) {
                        Log.w("CrackerExternalDisplay", "hasExternalDisplay check failed: ${e.message}")
                        false
                    }
                    result.success(hasExternal)
                }

                "startCastRelayService" -> {
                    val title = call.argument<String>("title") ?: "Cracker Cast"
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    com.cheesy.cracker.player.ExternalPlaybackService.startCastRelay(
                        applicationContext,
                        title,
                        isPlaying,
                    )
                    result.success(true)
                }

                "updateCastRelayService" -> {
                    val title = call.argument<String>("title") ?: "Cracker Cast"
                    val isPlaying = call.argument<Boolean>("isPlaying") ?: true
                    com.cheesy.cracker.player.ExternalPlaybackService.updateState(
                        applicationContext,
                        com.cheesy.cracker.player.ExternalPlaybackService.MODE_CAST_RELAY,
                        title,
                        isPlaying,
                    )
                    result.success(true)
                }

                "scanNsdOnWifi" -> {
                    val timeoutMs = call.argument<Int>("timeoutMs") ?: 4500
                    wifiDiscoveryHelper.scanNsdOnWifi(timeoutMs) { devices ->
                        runOnUiThread { result.success(devices) }
                    }
                }

                "isIgnoringBatteryOptimizations" -> {
                    val ignoring = try {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        pm.isIgnoringBatteryOptimizations(packageName)
                    } catch (e: Exception) {
                        true
                    }
                    result.success(ignoring)
                }

                "requestIgnoreBatteryOptimizations" -> {
                    val launched = try {
                        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                            data = Uri.parse("package:$packageName")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        true
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            })
                            true
                        } catch (_: Exception) {
                            runCatching {
                                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                    data = Uri.parse("package:$packageName")
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                })
                                true
                            }.getOrDefault(false)
                        }
                    }
                    result.success(launched)
                }

                "stopCastRelayService" -> {
                    com.cheesy.cracker.player.ExternalPlaybackService.stop(applicationContext)
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        val videoPlayerHost = VideoPlayerObject
        NativeVideoActivity.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            this
        )
        WallpaperApi.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            WallpaperApiUtility(this, wallpaperLauncher)
        )
        VideoPlayerApi.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            videoPlayerHost.implementation
        )
        videoPlayerHost.videoPlayerListener =
            VideoPlayerListenerCallback(flutterEngine.dartExecutor.binaryMessenger)

        videoPlayerHost.videoPlayerControls =
            VideoPlayerControlsCallback(flutterEngine.dartExecutor.binaryMessenger)

        TranslationsMessenger.translation =
            TranslationsPigeon(flutterEngine.dartExecutor.binaryMessenger)

        PlayerSettingsPigeon.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            api = PlayerSettingsObject
        )

        BatteryOptimizationPigeon.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            api = object : BatteryOptimizationPigeon {
                override fun isIgnoringBatteryOptimizations(): Boolean {
                    val pm = getSystemService(POWER_SERVICE) as PowerManager
                    return pm.isIgnoringBatteryOptimizations(packageName)
                }

                override fun openBatteryOptimizationSettings() {
                    startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                }
            }
        )

        LocalNetworkPermissionPigeon.setUp(
            flutterEngine.dartExecutor.binaryMessenger,
            api = object : LocalNetworkPermissionPigeon {
                override fun getAndroidSdkInt(): Long = Build.VERSION.SDK_INT.toLong()
            }
        )

        videoPlayerLauncher = registerForActivityResult(
            ActivityResultContracts.StartActivityForResult()
        ) { result ->
            val callback = videoPlayerCallback
            videoPlayerCallback = null

            val startResult = if (result.resultCode == RESULT_OK) {
                StartResult(resultValue = result.data?.getStringExtra("result") ?: "Finished")
            } else {
                StartResult(resultValue = "Cancelled")
            }

            VideoPlayerObject.implementation.player?.stop()
            VideoPlayerObject.implementation.player?.release()
            callback?.invoke(Result.success(startResult))
        }
    }

    override fun onDestroy() {
        com.cheesy.cracker.player.ExternalPlaybackService.castActionListener = null
        if (::wifiDiscoveryHelper.isInitialized) {
            wifiDiscoveryHelper.stop()
        }
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // Ensure the Activity's intent is updated so Flutter (and plugins / AutoRoute) receive runtime deep-links.
        setIntent(intent)
    }

    private val wallpaperLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        // Handle the result of the wallpaper intent if needed
    }

    override fun launchActivity(callback: (Result<StartResult>) -> Unit) {
        try {
            videoPlayerCallback = callback
            val intent = Intent(this, VideoPlayerActivity::class.java)
            videoPlayerLauncher.launch(intent)
        } catch (e: Exception) {
            e.printStackTrace()
            callback(Result.failure(e))
        }
    }

    override fun disposeActivity() {
        VideoPlayerObject.implementation.player?.stop()
        VideoPlayerObject.implementation.player?.release()
        VideoPlayerObject.currentActivity?.finish()
    }

    override fun isLeanBackEnabled(): Boolean = leanBackEnabled(applicationContext)
}
