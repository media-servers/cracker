package com.cheesy.cracker

import android.content.pm.ActivityInfo
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.SurfaceHolder
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import com.cheesy.cracker.composables.controls.CustomVideoControls
import com.cheesy.cracker.composables.overlays.screensavers.ScreenSaver
import com.cheesy.cracker.objects.VideoPlayerObject
import com.cheesy.cracker.player.ExoPlayer
import com.cheesy.cracker.player.ExternalPlaybackService
import com.cheesy.cracker.player.SecondaryDisplayHelper
import com.cheesy.cracker.utility.ScaledContent
import com.cheesy.cracker.utility.applyRefreshRate
import com.cheesy.cracker.utility.leanBackEnabled
import com.cheesy.cracker.utility.resetRefreshRate
import com.cheesy.cracker.utility.resetRefreshRateAndWait

@OptIn(UnstableApi::class)
class VideoPlayerActivity : ComponentActivity() {
    // Display mode active before refresh rate matching switched it; restored on exit.
    private var originalModeId: Int? = null
    private var finishingWithModeReset = false

    private val mainHandler = Handler(Looper.getMainLooper())
    private val displayManager by lazy {
        getSystemService(DISPLAY_SERVICE) as DisplayManager
    }

    private lateinit var secondaryDisplayHelper: SecondaryDisplayHelper
    private var phonePlayerView: PlayerView? = null
    private var externalHolder: SurfaceHolder? = null
    private var attachedListenerPlayer: Player? = null

    private val _surfaceStatus = MutableStateFlow("Waiting for surface")
    val surfaceStatus: StateFlow<String> = _surfaceStatus.asStateFlow()

    private val _showExternalBanner = MutableStateFlow(false)
    val showExternalBanner: StateFlow<Boolean> = _showExternalBanner.asStateFlow()

    private val bannerHideRunnable = Runnable {
        _showExternalBanner.value = false
    }

    val isPrimary: Boolean
        get() = if (::secondaryDisplayHelper.isInitialized) secondaryDisplayHelper.isPrimary else true

    val externalDisplay: StateFlow<Display?>
        get() = secondaryDisplayHelper.externalDisplay

    val isPresentingExternally: StateFlow<Boolean>
        get() = secondaryDisplayHelper.isPresentingExternally

    private val presentationPlayerListener = object : Player.Listener {
        override fun onCues(cueGroup: CueGroup) {
            secondaryDisplayHelper.presentation?.setCues(cueGroup)
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            applyMediaOrientationLock(videoSize)
            val ratio = if (videoSize.height > 0) {
                (videoSize.width * videoSize.pixelWidthHeightRatio) / videoSize.height.toFloat()
            } else {
                0f
            }
            secondaryDisplayHelper.presentation?.setVideoAspectRatio(ratio)
            if (externalHolder?.surface?.isValid == true && videoSize.width > 0 && videoSize.height > 0) {
                _surfaceStatus.value = "Attached: ${videoSize.width}x${videoSize.height}"
            }
            Log.d(
                TAG,
                "onVideoSizeChanged: ${videoSize.width}x${videoSize.height} ratio=$ratio " +
                    "isPlaying=${VideoPlayerObject.implementation.player?.isPlaying}",
            )
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (!isPrimary && secondaryDisplayHelper.presentation?.isShowing == true) {
                ExternalPlaybackService.updateState(
                    this@VideoPlayerActivity,
                    ExternalPlaybackService.MODE_EXTERNAL_DISPLAY,
                    currentMediaTitle(),
                    isPlaying,
                )
            }
        }
    }

    private fun currentMediaTitle(): String {
        return VideoPlayerObject.implementation.playbackData.value?.currentItem?.title
            ?.takeIf { it.isNotBlank() }
            ?: "Cracker"
    }

    private fun shouldKeepAliveInBackground(): Boolean {
        val player = VideoPlayerObject.implementation.player ?: return false
        val display = if (::secondaryDisplayHelper.isInitialized) {
            secondaryDisplayHelper.externalDisplay.value
        } else {
            null
        }
        val presentationShowing = if (::secondaryDisplayHelper.isInitialized) {
            secondaryDisplayHelper.presentation?.isShowing == true
        } else {
            false
        }
        return !isPrimary &&
            display != null &&
            display.isValid &&
            presentationShowing &&
            (player.isPlaying || player.playWhenReady)
    }

    fun stopExternalPlaybackFromService() {
        Log.i(TAG, "Stopping external playback requested from notification")
        returnToPrimaryDisplay()
        finish()
    }

    fun applyMediaOrientationLock(videoSize: VideoSize?) {
        if (videoSize == null || videoSize.width == 0 || videoSize.height == 0) return
        val effectiveWidth = videoSize.width * videoSize.pixelWidthHeightRatio
        val effectiveHeight = videoSize.height.toFloat()
        val targetOrientation = if (effectiveWidth >= effectiveHeight) {
            ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
        if (requestedOrientation != targetOrientation) {
            requestedOrientation = targetOrientation
            Log.i(
                TAG,
                "Locked orientation to ${if (targetOrientation == ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE) "LANDSCAPE" else "PORTRAIT"} " +
                    "(effective=${effectiveWidth}x$effectiveHeight, isPrimary=$isPrimary)",
            )
        }
    }

    fun setExternalBannerVisible(visible: Boolean) {
        mainHandler.removeCallbacks(bannerHideRunnable)
        _showExternalBanner.value = visible
    }

    fun showExternalBannerTemporarily() {
        mainHandler.removeCallbacks(bannerHideRunnable)
        _showExternalBanner.value = true
        mainHandler.postDelayed(bannerHideRunnable, EXTERNAL_BANNER_TIMEOUT_MS)
    }

    private fun cancelBannerAutoHide() {
        mainHandler.removeCallbacks(bannerHideRunnable)
    }

    @RequiresApi(Build.VERSION_CODES.O)
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        VideoPlayerObject.currentActivity = this

        window.setFlags(
            WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED
        )

        window.setFormat(PixelFormat.TRANSLUCENT)

        // Modeled on VLC VideoHelper + DisplayManager: detect secondary display BEFORE
        // Compose creates or attaches ExoPlayer to the phone's PlayerView.
        secondaryDisplayHelper = SecondaryDisplayHelper(
            context = this,
            onDisplayChanged = { primary, display ->
                if (!primary && display != null) {
                    enterExternalDisplayMode(display)
                } else {
                    returnToPrimaryDisplay()
                }
            },
            onSurfaceReady = { holder ->
                externalHolder = holder
                bindPlayerToExternalHolder(holder)
            },
            onSurfaceDestroyed = {
                externalHolder = null
                _surfaceStatus.value = "Surface destroyed"
                val player = VideoPlayerObject.implementation.player
                Log.i(TAG, "onSurfaceDestroyed: clearing video surface (isPlaying=${player?.isPlaying})")
                player?.clearVideoSurface()
            },
            onLayoutChanged = { width, height ->
                val player = VideoPlayerObject.implementation.player
                val vs = player?.videoSize
                if (vs != null && vs.height > 0) {
                    secondaryDisplayHelper.presentation?.setVideoAspectRatio(
                        (vs.width * vs.pixelWidthHeightRatio) / vs.height.toFloat()
                    )
                }
                Log.d(TAG, "External display layout updated: ${width}x$height")
            },
        )

        // Automatic startup check BEFORE setContent / attachViews.
        val startupDisplay = secondaryDisplayHelper.checkDisplay()
        if (!secondaryDisplayHelper.isPrimary && startupDisplay != null) {
            enterExternalDisplayMode(startupDisplay)
        }

        setContent {
            VideoPlayerTheme {
                VideoPlayerScreen()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        secondaryDisplayHelper.start()
    }

    override fun onStop() {
        cancelBannerAutoHide()
        if (shouldKeepAliveInBackground()) {
            try {
                val player = VideoPlayerObject.implementation.player
                ExternalPlaybackService.startExternalDisplay(
                    this,
                    currentMediaTitle(),
                    player?.isPlaying == true || player?.playWhenReady == true,
                )
                val presentation = secondaryDisplayHelper.presentation
                if (presentation?.isShowing == true) {
                    Log.i(
                        TAG,
                        "onStop: keeping external VideoPresentation alive in background " +
                            "(displayId=${presentation.display.displayId})",
                    )
                    super.onStop()
                    return
                }
                Log.w(
                    TAG,
                    "onStop: Android did not keep Presentation alive in background; falling back to default cleanup",
                )
            } catch (e: Exception) {
                Log.w(
                    TAG,
                    "onStop: failed to persist external Presentation in background (overlay permission?): ${e.message}",
                )
            }
            ExternalPlaybackService.stop(this)
        }
        secondaryDisplayHelper.stop()
        returnToPrimaryDisplay()
        super.onStop()
    }

    fun registerPhonePlayerView(view: PlayerView?) {
        phonePlayerView = view
        if (view == null) return

        if (!isPrimary || secondaryDisplayHelper.isPresentingExternally.value) {
            // Never attach ExoPlayer to the phone view while an external monitor is active.
            view.player = null
        } else {
            view.visibility = View.VISIBLE
            val player = VideoPlayerObject.implementation.player
            if (player != null && view.player !== player) {
                view.player = player
            }
        }
    }

    fun setExternalDisplayMode(enabled: Boolean) {
        secondaryDisplayHelper.setExternalModeEnabled(enabled)
    }

    /**
     * Called right after ExoPlayer is initialized inside Compose.
     */
    fun syncPlayerSurface() {
        val player = VideoPlayerObject.implementation.player ?: return
        attachPresentationListener(player)
        applyMediaOrientationLock(player.videoSize)

        val holder = externalHolder
        if (!isPrimary && holder != null && holder.surface?.isValid == true) {
            bindPlayerToExternalHolder(holder)
        } else if (!isPrimary) {
            // Ensure phone surface stays detached while waiting for surfaceCreated().
            phonePlayerView?.player = null
            showExternalBannerTemporarily()
            val d = secondaryDisplayHelper.externalDisplay.value
            if (d != null && secondaryDisplayHelper.presentation?.isShowing != true) {
                secondaryDisplayHelper.showPresentation(d)
            }
        } else {
            phonePlayerView?.let { pv ->
                pv.visibility = View.VISIBLE
                pv.player = player
            }
        }
    }

    private fun enterExternalDisplayMode(display: Display) {
        val player = VideoPlayerObject.implementation.player
        // Step 1: Clear the phone view & surface first.
        phonePlayerView?.player = null
        player?.clearVideoSurface()
        externalHolder = null
        _surfaceStatus.value = "Waiting for surface"
        applyMediaOrientationLock(player?.videoSize)
        showExternalBannerTemporarily()

        // Step 2 & 3: Show VideoPresentation (sets Remote Control state & waits for surfaceCreated).
        val shown = secondaryDisplayHelper.showPresentation(display)
        if (!shown) {
            _surfaceStatus.value = "Presentation failed"
            returnToPrimaryDisplay()
        }
    }

    /**
     * Step 4: Bind ExoPlayer to the validated SurfaceHolder on the main thread.
     */
    private fun bindPlayerToExternalHolder(holder: SurfaceHolder) {
        val player = VideoPlayerObject.implementation.player ?: run {
            _surfaceStatus.value = "Waiting for player"
            Log.w(TAG, "bindPlayerToExternalHolder: player is null; waiting for syncPlayerSurface()")
            return
        }
        val surface = holder.surface
        if (surface == null || !surface.isValid) {
            _surfaceStatus.value = "Invalid surface"
            Log.w(TAG, "bindPlayerToExternalHolder: holder.surface is not valid")
            return
        }

        attachPresentationListener(player)

        val wasPlayWhenReady = player.playWhenReady
        val currentPos = player.currentPosition
        val vs = player.videoSize
        applyMediaOrientationLock(vs)
        if (vs.height > 0) {
            secondaryDisplayHelper.presentation?.setVideoAspectRatio(
                (vs.width * vs.pixelWidthHeightRatio) / vs.height.toFloat()
            )
        }

        phonePlayerView?.player = null
        player.setVideoSurfaceHolder(holder)
        player.playWhenReady = wasPlayWhenReady
        if (currentPos > 0L) {
            player.seekTo(currentPos)
        }

        _surfaceStatus.value = if (vs.width > 0 && vs.height > 0) {
            "Attached: ${vs.width}x${vs.height}"
        } else {
            "Attached (loading video...)"
        }
        showExternalBannerTemporarily()

        if (player.isPlaying || player.playWhenReady) {
            ExternalPlaybackService.startExternalDisplay(
                this,
                currentMediaTitle(),
                player.isPlaying || player.playWhenReady,
            )
        }

        Log.i(
            TAG,
            "setVideoSurfaceHolder complete: isPrimary=$isPrimary surface.isValid=${surface.isValid} " +
                "videoSize=${vs.width}x${vs.height} isPlaying=${player.isPlaying} " +
                "playWhenReady=${player.playWhenReady} pos=$currentPos",
        )
    }

    /**
     * Strict VLC return sequence (External Monitor -> Phone / onDisplayRemoved):
     * 1. Clear video surface BEFORE dismissing VideoPresentation.
     * 2. Dismiss VideoPresentation safely.
     * 3. Re-attach phonePlayerView.player = exoPlayer and force View.VISIBLE.
     */
    private fun returnToPrimaryDisplay() {
        cancelBannerAutoHide()
        _showExternalBanner.value = false
        ExternalPlaybackService.stop(this)

        val player = VideoPlayerObject.implementation.player
        if (secondaryDisplayHelper.presentation != null || externalHolder != null) {
            Log.i(
                TAG,
                "Returning to primary display: clearing video surface before dismiss " +
                    "(videoSize=${player?.videoSize?.width}x${player?.videoSize?.height}, isPlaying=${player?.isPlaying})",
            )
            player?.clearVideoSurface()
            externalHolder = null
        }

        secondaryDisplayHelper.dismissPresentation()
        detachPresentationListener()
        _surfaceStatus.value = "Phone display"

        // If the monitor was unplugged while the app was backgrounded, pause playback
        // so audio doesn't unexpectedly continue on the phone speaker.
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) && player != null) {
            Log.i(TAG, "Monitor removed while backgrounded; pausing playback")
            VideoPlayerObject.implementation.pause()
        }

        phonePlayerView?.let { pv ->
            pv.visibility = View.VISIBLE
            if (player != null) {
                pv.player = player
            }
        }
    }

    private fun attachPresentationListener(player: Player) {
        if (attachedListenerPlayer === player) return
        attachedListenerPlayer?.removeListener(presentationPlayerListener)
        player.addListener(presentationPlayerListener)
        attachedListenerPlayer = player
    }

    private fun detachPresentationListener() {
        attachedListenerPlayer?.removeListener(presentationPlayerListener)
        attachedListenerPlayer = null
    }

    suspend fun applyVideoRefreshRate(videoWidth: Int, videoHeight: Int, frameRate: Float) {
        val previousModeId = applyRefreshRate(window, displayManager, videoWidth, videoHeight, frameRate)
        // Keep the first captured mode across episode transitions so we restore the true original.
        if (previousModeId != null && originalModeId == null) {
            originalModeId = previousModeId
        }
    }

    override fun finish() {
        ExternalPlaybackService.stop(this)
        returnToPrimaryDisplay()
        // Restore the original display mode and let the HDMI handshake settle while the window
        // and video surface are still alive. Switching during teardown can leave pass-through
        // soundbars/AVRs with a black screen that needs a power cycle.
        val modeId = originalModeId
        if (modeId == null || finishingWithModeReset) {
            super.finish()
            return
        }
        finishingWithModeReset = true
        // Player may already be released when finishing via disposeActivity().
        runCatching { VideoPlayerObject.implementation.player?.playWhenReady = false }
        lifecycleScope.launch {
            resetRefreshRateAndWait(window, displayManager, modeId)
            originalModeId = null
            super.finish()
        }
    }

    override fun onPause() {
        super.onPause()
        if (shouldKeepAliveInBackground()) {
            val player = VideoPlayerObject.implementation.player
            Log.i(TAG, "onPause: keeping external playback active (isPlaying=${player?.isPlaying})")
            ExternalPlaybackService.startExternalDisplay(
                this,
                currentMediaTitle(),
                player?.isPlaying == true || player?.playWhenReady == true,
            )
            return
        }
        VideoPlayerObject.implementation.pause()
    }

    override fun onDestroy() {
        cancelBannerAutoHide()
        ExternalPlaybackService.stop(this)
        if (::secondaryDisplayHelper.isInitialized) {
            secondaryDisplayHelper.stop()
            returnToPrimaryDisplay()
        }
        phonePlayerView = null
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        super.onDestroy()
        // Fallback for destruction without finish(); normally the mode is already restored.
        if (originalModeId != null) {
            resetRefreshRate(window)
        }
        VideoPlayerObject.currentActivity = null
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
        const val EXTERNAL_BANNER_TIMEOUT_MS = 4000L
    }
}

@OptIn(UnstableApi::class)
@Composable
fun VideoPlayerScreen(
) {
    val leanBackEnabled = leanBackEnabled(LocalContext.current)
    ScreenSaver {
        ExoPlayer { player ->
            ScaledContent(
                scale = if (leanBackEnabled) 0.75f else 1f,
                fontScale = if (leanBackEnabled) 1.2f else 1f,
            ) {
                CustomVideoControls(player)
            }
        }
    }
}
