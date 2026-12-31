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
import android.content.pm.PackageManager
import android.os.Build
import android.os.PowerManager
import android.net.Uri
import android.util.Log
import android.provider.Settings
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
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
    private lateinit var localNetworkPermissionLauncher: ActivityResultLauncher<String>
    private val pendingLocalNetworkCallbacks = mutableListOf<(Boolean) -> Unit>()
    private var requestingLocalNetworkPermission = false
    private lateinit var wifiDiscoveryHelper: WifiDiscoveryHelper
    private val go2TvHttpServer = com.cheesy.cracker.cast.Go2TvHttpServer { applicationContext }
    private val go2TvExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    private fun ensureLocalNetworkPermission(onResult: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < 37) {
            onResult(true)
            return
        }
        val permission = "android.permission.ACCESS_LOCAL_NETWORK"
        if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
            onResult(true)
            return
        }
        runOnUiThread {
            if (ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED) {
                onResult(true)
                return@runOnUiThread
            }
            pendingLocalNetworkCallbacks.add(onResult)
            if (!requestingLocalNetworkPermission) {
                requestingLocalNetworkPermission = true
                localNetworkPermissionLauncher.launch(permission)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        wifiDiscoveryHelper = WifiDiscoveryHelper(applicationContext)
        wifiDiscoveryHelper.start()

        val castDiscoveryChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.cheesy.cracker/cast_discovery"
        )
        go2TvHttpServer.onBrowserConnectedChanged = { connected ->
            runOnUiThread {
                castDiscoveryChannel.invokeMethod("onBrowserConnectedChanged", connected)
            }
        }
        go2TvHttpServer.onBrowserState = { rawJson ->
            runOnUiThread {
                castDiscoveryChannel.invokeMethod("onBrowserState", rawJson)
            }
        }
        go2TvHttpServer.onSyncAction = { rawJson ->
            runOnUiThread {
                castDiscoveryChannel.invokeMethod("onSyncAction", rawJson)
            }
        }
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
                    ensureLocalNetworkPermission { granted ->
                        if (!granted) {
                            runOnUiThread { result.success(emptyList<Map<String, Any?>>()) }
                            return@ensureLocalNetworkPermission
                        }
                        wifiDiscoveryHelper.scanSsdpOnWifi(targets, timeoutMs) { responses ->
                            runOnUiThread { result.success(responses) }
                        }
                    }
                }

                "startGo2TvServer" -> {
                    val upstreamUrl = call.argument<String>("upstreamUrl") ?: ""
                    val title = call.argument<String>("title")
                    val subtitleUpstreamUrl = call.argument<String>("subtitleUpstreamUrl")
                    val subtitleText = call.argument<String>("subtitleText")
                    val artUpstreamUrl = call.argument<String>("artUpstreamUrl")
                    val allowTailscalePeers = call.argument<Boolean>("allowTailscalePeers") ?: false
                    val mdnsHostname = call.argument<String>("mdnsHostname") ?: "cracker"
                    val customLogoPath = call.argument<String>("customLogoPath")
                    val audioCodec = call.argument<String>("audioCodec")
                    val audioStreamPos = call.argument<Int>("audioStreamPos")
                    val startSec = call.argument<Double>("startSec") ?: 0.0
                    val totalDurationSec = call.argument<Double>("totalDurationSec") ?: 0.0
                    val subtitleIndex = call.argument<Int>("subtitleIndex") ?: -1
                    val subtitleStreamPos = call.argument<Int>("subtitleStreamPos") ?: 0
                    val subtitleIsExternal = call.argument<Boolean>("subtitleIsExternal") ?: false
                    val subtitleCodec = call.argument<String>("subtitleCodec")
                    val burnInSubtitles = call.argument<Boolean>("burnInSubtitles") ?: false
                    go2TvExecutor.execute {
                        try {
                            val lanIp = wifiDiscoveryHelper.getPhysicalWifiLanIp()
                            if (lanIp.isNullOrBlank()) {
                                runOnUiThread {
                                    result.error("NO_LAN_IP", "No Wi-Fi or Hotspot LAN IPv4 found", null)
                                }
                            } else {
                                go2TvHttpServer.customLogoPath = customLogoPath
                                val info = go2TvHttpServer.startOrUpdate(
                                    upstreamUrl = upstreamUrl,
                                    lanIp = lanIp,
                                    title = title,
                                    subtitleUpstreamUrl = subtitleUpstreamUrl,
                                    subtitleText = subtitleText,
                                    artUpstreamUrl = artUpstreamUrl,
                                    allowTailscalePeers = allowTailscalePeers,
                                    audioCodec = audioCodec,
                                    audioStreamPos = audioStreamPos,
                                    startSec = startSec,
                                    totalDurationSec = totalDurationSec,
                                    subtitleIndex = subtitleIndex,
                                    subtitleStreamPos = subtitleStreamPos,
                                    subtitleIsExternal = subtitleIsExternal,
                                    subtitleCodec = subtitleCodec,
                                    burnInSubtitles = burnInSubtitles,
                                ).toMutableMap()
                                val boundPort = (info["boundPort"] as? Int) ?: 0
                                val mdnsName = if (boundPort > 0) {
                                    wifiDiscoveryHelper.registerHttpService(boundPort, mdnsHostname)
                                } else {
                                    null
                                }
                                go2TvHttpServer.mdnsHostLabel = mdnsName ?: mdnsHostname
                                info["mdnsName"] = mdnsName
                                val portSuffix = if (boundPort == 80) "" else ":$boundPort"
                                info["mdnsUrl"] = if (!mdnsName.isNullOrBlank() && boundPort > 0) {
                                    "http://$mdnsName.local$portSuffix"
                                } else {
                                    null
                                }
                                runOnUiThread { result.success(info) }
                            }
                        } catch (e: Exception) {
                            runOnUiThread {
                                result.error("SERVER_ERROR", e.message ?: "Failed to start Go2TvHttpServer", null)
                            }
                        }
                    }
                }

                "setLauncherIconPreset" -> {
                    val preset = call.argument<String>("preset") ?: "classic"
                    val aliasMap = mapOf(
                        "classic" to "com.cheesy.cracker.LauncherClassic",
                        "amoled" to "com.cheesy.cracker.LauncherAmoled",
                        "sunset" to "com.cheesy.cracker.LauncherSunset",
                        "monochrome" to "com.cheesy.cracker.LauncherMonochrome",
                    )
                    val targetAlias = aliasMap[preset] ?: aliasMap["classic"]!!
                    try {
                        val pm = applicationContext.packageManager
                        for ((_, className) in aliasMap) {
                            val component = android.content.ComponentName(applicationContext, className)
                            val newState = if (className == targetAlias) {
                                android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                            } else {
                                android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED
                            }
                            pm.setComponentEnabledSetting(
                                component,
                                newState,
                                android.content.pm.PackageManager.DONT_KILL_APP,
                            )
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("ICON_PRESET_ERROR", e.message ?: "Failed to switch launcher icon", null)
                    }
                }

                "stopGo2TvServer" -> {
                    go2TvExecutor.execute {
                        wifiDiscoveryHelper.unregisterHttpService()
                        go2TvHttpServer.stop()
                        runOnUiThread { result.success(true) }
                    }
                }

                "updateSyncState" -> {
                    val playing = call.argument<Boolean>("playing") ?: false
                    val positionSec = call.argument<Double>("positionSec") ?: 0.0
                    go2TvExecutor.execute {
                        go2TvHttpServer.updateSyncState(playing, positionSec)
                        runOnUiThread { result.success(true) }
                    }
                }

                "setRelayTracks" -> {
                    val audioIndex = call.argument<Int>("audioIndex")
                    val subtitleIndex = call.argument<Int>("subtitleIndex")
                    val subtitleUrl = call.argument<String>("subtitleUrl")
                    val upstreamUrl = call.argument<String>("upstreamUrl")
                    val audioCodec = call.argument<String>("audioCodec")
                    val audioStreamPos = call.argument<Int>("audioStreamPos")
                    val startSec = call.argument<Double>("startSec")
                    val subtitleStreamPos = call.argument<Int>("subtitleStreamPos")
                    val subtitleIsExternal = call.argument<Boolean>("subtitleIsExternal")
                    val subtitleCodec = call.argument<String>("subtitleCodec")
                    val burnInSubtitles = call.argument<Boolean>("burnInSubtitles")
                    go2TvExecutor.execute {
                        go2TvHttpServer.setRelayTracks(
                            audioIndex = audioIndex,
                            subtitleIndex = subtitleIndex,
                            subtitleUrl = subtitleUrl,
                            upstreamUrlOverride = upstreamUrl,
                            audioCodec = audioCodec,
                            audioStreamPos = audioStreamPos,
                            startSec = startSec,
                            subtitleStreamPos = subtitleStreamPos,
                            subtitleIsExternal = subtitleIsExternal,
                            subtitleCodec = subtitleCodec,
                            burnInSubtitles = burnInSubtitles,
                        )
                        runOnUiThread { result.success(true) }
                    }
                }

                "setRelaySeek" -> {
                    val positionSec = call.argument<Double>("positionSec") ?: 0.0
                    go2TvExecutor.execute {
                        go2TvHttpServer.setRelaySeek(positionSec)
                        runOnUiThread { result.success(true) }
                    }
                }

                "sendBrowserCommand" -> {
                    val cmd = call.argument<String>("cmd") ?: ""
                    val value = call.argument<Double>("value")
                    val url = call.argument<String>("url")
                    val title = call.argument<String>("title")
                    val subtitleUrl = call.argument<String>("subtitleUrl")
                    go2TvExecutor.execute {
                        go2TvHttpServer.sendBrowserCommand(
                            cmd = cmd,
                            value = value,
                            url = url,
                            title = title,
                            subtitleUrl = subtitleUrl,
                        )
                        runOnUiThread { result.success(true) }
                    }
                }

                "getCastDiagnostics" -> {
                    go2TvExecutor.execute {
                        val netInfo = wifiDiscoveryHelper.getNetworkInfo()
                        val ifaceInfo = go2TvHttpServer.getNetworkInterfacesSummary()
                        val logs = go2TvHttpServer.getDiagnosticLogs()
                        runOnUiThread {
                            result.success(
                                mapOf(
                                    "networkInfo" to netInfo,
                                    "server" to ifaceInfo,
                                    "logs" to logs,
                                )
                            )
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
                    val serviceType = call.argument<String>("serviceType") ?: "_googlecast._tcp."
                    ensureLocalNetworkPermission { granted ->
                        if (!granted) {
                            runOnUiThread { result.success(emptyList<Map<String, Any?>>()) }
                            return@ensureLocalNetworkPermission
                        }
                        wifiDiscoveryHelper.scanNsdOnWifi(timeoutMs, serviceType) { devices ->
                            runOnUiThread { result.success(devices) }
                        }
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

        val updaterChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.cheesy.cracker/app_updater"
        )
        val updaterProgressChannel = io.flutter.plugin.common.EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.cheesy.cracker/app_updater_progress"
        )
        updaterProgressChannel.setStreamHandler(object : io.flutter.plugin.common.EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: io.flutter.plugin.common.EventChannel.EventSink?) {
                com.cheesy.cracker.updater.UpdateDownloadService.progressListener = { stateMap ->
                    runOnUiThread { events?.success(stateMap) }
                }
                events?.success(com.cheesy.cracker.updater.UpdateDownloadService.currentStateMap)
            }

            override fun onCancel(arguments: Any?) {
                com.cheesy.cracker.updater.UpdateDownloadService.progressListener = null
            }
        })
        com.cheesy.cracker.updater.UpdateInstallReceiver.installResultListener = { success, message ->
            runOnUiThread {
                updaterChannel.invokeMethod(
                    "onInstallResult",
                    mapOf("success" to success, "message" to message)
                )
            }
        }
        updaterChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startUpdateDownload" -> {
                    val url = call.argument<String>("url") ?: ""
                    val version = call.argument<String>("version") ?: ""
                    val expectedBytes = (call.argument<Number>("expectedBytes"))?.toLong() ?: 0L
                    com.cheesy.cracker.updater.UpdateDownloadService.start(
                        applicationContext,
                        url,
                        version,
                        expectedBytes,
                    )
                    result.success(true)
                }

                "cancelUpdateDownload" -> {
                    com.cheesy.cracker.updater.UpdateDownloadService.cancel(applicationContext)
                    result.success(true)
                }

                "getUpdateDownloadState" -> {
                    result.success(com.cheesy.cracker.updater.UpdateDownloadService.currentStateMap)
                }

                "canRequestPackageInstalls" -> {
                    val canInstall = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        packageManager.canRequestPackageInstalls()
                    } else {
                        true
                    }
                    result.success(canInstall)
                }

                "openInstallUnknownAppsSettings" -> {
                    val launched = try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            )
                            true
                        } else {
                            true
                        }
                    } catch (_: Exception) {
                        runCatching {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")
                                ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                            )
                            true
                        }.getOrDefault(false)
                    }
                    result.success(launched)
                }

                "installApk" -> {
                    val filePath = call.argument<String>("filePath")
                    if (filePath.isNullOrBlank()) {
                        result.error("INVALID_PATH", "APK file path is empty", null)
                        return@setMethodCallHandler
                    }
                    go2TvExecutor.execute {
                        var session: android.content.pm.PackageInstaller.Session? = null
                        try {
                            val file = File(filePath)
                            if (!file.exists()) {
                                runOnUiThread {
                                    result.error("FILE_MISSING", "Downloaded APK not found at $filePath", null)
                                }
                                return@execute
                            }
                            val installer = packageManager.packageInstaller
                            val params = android.content.pm.PackageInstaller.SessionParams(
                                android.content.pm.PackageInstaller.SessionParams.MODE_FULL_INSTALL
                            ).apply {
                                setAppPackageName(packageName)
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                    setRequireUserAction(
                                        android.content.pm.PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED
                                    )
                                }
                            }
                            val sessionId = installer.createSession(params)
                            session = installer.openSession(sessionId)
                            val sizeBytes = file.length()
                            file.inputStream().use { input ->
                                session.openWrite("cracker_update", 0, sizeBytes).use { output ->
                                    input.copyTo(output, bufferSize = 64 * 1024)
                                    session.fsync(output)
                                }
                            }
                            val commitIntent = Intent(
                                this,
                                com.cheesy.cracker.updater.UpdateInstallReceiver::class.java
                            ).apply {
                                action = com.cheesy.cracker.updater.UpdateInstallReceiver.ACTION_INSTALL_COMMIT
                            }
                            val flags = android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                                    android.app.PendingIntent.FLAG_MUTABLE
                                } else {
                                    0
                                }
                            val pendingIntent = android.app.PendingIntent.getBroadcast(
                                this,
                                sessionId,
                                commitIntent,
                                flags
                            )
                            session.commit(pendingIntent.intentSender)
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runCatching { session?.abandon() }
                            com.cheesy.cracker.updater.UpdateInstallReceiver.cleanupCachedApks(applicationContext)
                            runOnUiThread {
                                result.error("INSTALL_FAILED", e.message ?: "Failed to commit install session", null)
                            }
                        }
                    }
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

        localNetworkPermissionLauncher = registerForActivityResult(
            ActivityResultContracts.RequestPermission()
        ) { granted ->
            requestingLocalNetworkPermission = false
            val callbacks = pendingLocalNetworkCallbacks.toList()
            pendingLocalNetworkCallbacks.clear()
            callbacks.forEach { it(granted) }
        }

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

    override fun onResume() {
        super.onResume()
        com.cheesy.cracker.updater.UpdateInstallReceiver.isAppResumed = true
    }

    override fun onPause() {
        com.cheesy.cracker.updater.UpdateInstallReceiver.isAppResumed = false
        super.onPause()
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
