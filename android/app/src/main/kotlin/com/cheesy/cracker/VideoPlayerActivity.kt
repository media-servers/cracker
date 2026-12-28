package com.cheesy.cracker

import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.Surface
import android.view.View
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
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
import com.cheesy.cracker.player.VideoPresentation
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
    private var videoPresentation: VideoPresentation? = null
    private var phonePlayerView: PlayerView? = null
    private var externalSurface: Surface? = null
    private var attachedListenerPlayer: Player? = null
    private var externalModeEnabled = true

    private val _externalDisplay = MutableStateFlow<Display?>(null)
    val externalDisplay: StateFlow<Display?> = _externalDisplay.asStateFlow()

    private val _isPresentingExternally = MutableStateFlow(false)
    val isPresentingExternally: StateFlow<Boolean> = _isPresentingExternally.asStateFlow()

    private val presentationPlayerListener = object : Player.Listener {
        override fun onCues(cueGroup: CueGroup) {
            videoPresentation?.setCues(cueGroup)
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            val ratio = if (videoSize.height > 0) {
                (videoSize.width * videoSize.pixelWidthHeightRatio) / videoSize.height.toFloat()
            } else {
                0f
            }
            videoPresentation?.setVideoAspectRatio(ratio)
            Log.d(
                TAG,
                "onVideoSizeChanged: ${videoSize.width}x${videoSize.height} ratio=$ratio " +
                    "isPlaying=${VideoPlayerObject.implementation.player?.isPlaying}",
            )
        }
    }

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {
            Log.i(TAG, "onDisplayAdded: displayId=$displayId")
            refreshExternalDisplays()
        }

        override fun onDisplayRemoved(displayId: Int) {
            Log.i(TAG, "onDisplayRemoved: displayId=$displayId")
            if (videoPresentation?.display?.displayId == displayId) {
                dismissPresentationAndReattachPhone()
            }
            refreshExternalDisplays()
        }

        override fun onDisplayChanged(displayId: Int) {
            if (videoPresentation?.display?.displayId == displayId) {
                refreshExternalDisplays()
            }
        }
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

        setContent {
            VideoPlayerTheme {
                VideoPlayerScreen()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        displayManager.registerDisplayListener(displayListener, mainHandler)
        refreshExternalDisplays()
    }

    override fun onStop() {
        displayManager.unregisterDisplayListener(displayListener)
        dismissPresentationAndReattachPhone()
        super.onStop()
    }

    fun registerPhonePlayerView(view: PlayerView?) {
        phonePlayerView = view
        if (view != null && !_isPresentingExternally.value) {
            view.visibility = View.VISIBLE
            val player = VideoPlayerObject.implementation.player
            if (player != null && view.player !== player) {
                view.player = player
            }
        } else if (view != null && _isPresentingExternally.value) {
            // Keep phone PlayerView detached while presenting externally.
            view.player = null
        }
    }

    fun setExternalDisplayMode(enabled: Boolean) {
        externalModeEnabled = enabled
        Log.i(TAG, "setExternalDisplayMode: enabled=$enabled")
        if (enabled) {
            val display = _externalDisplay.value
            if (display != null && display.isValid) {
                showPresentationOn(display)
            }
        } else {
            dismissPresentationAndReattachPhone()
        }
    }

    /**
     * Called after ExoPlayer finishes initializing inside Compose.
     * Re-binds the player listener and attaches to the external Surface if ready.
     */
    fun syncPlayerSurface() {
        val player = VideoPlayerObject.implementation.player ?: return
        attachPresentationListener(player)

        val surface = externalSurface
        if (_isPresentingExternally.value && surface != null && surface.isValid) {
            bindPlayerToExternalSurface(surface)
        } else if (!_isPresentingExternally.value) {
            phonePlayerView?.let { pv ->
                pv.visibility = View.VISIBLE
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

    private fun refreshExternalDisplays() {
        val displays = displayManager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
        val firstExternal = displays.firstOrNull { it.displayId != Display.DEFAULT_DISPLAY && it.isValid }
        _externalDisplay.value = firstExternal

        Log.i(
            TAG,
            "refreshExternalDisplays: count=${displays.size}, selected=" +
                (firstExternal?.let { "id=${it.displayId} name='${it.name}' isValid=${it.isValid}" } ?: "none"),
        )

        if (firstExternal != null && externalModeEnabled) {
            if (videoPresentation?.display?.displayId != firstExternal.displayId || videoPresentation?.isShowing != true) {
                showPresentationOn(firstExternal)
            }
        } else {
            dismissPresentationAndReattachPhone()
        }
    }

    /**
     * Strict VLC handoff sequence (Phone -> External Monitor):
     * 1. Detach phone PlayerView (`player = null`) & call `exoPlayer.clearVideoSurface()`.
     * 2. Switch phone UI to Remote Control state (`_isPresentingExternally.value = true`).
     * 3. Create & call `videoPresentation.show()`.
     * 4. Wait for `SurfaceHolder.Callback.surfaceCreated` -> `onSurfaceReady(surface)`.
     */
    private fun showPresentationOn(display: Display) {
        val player = VideoPlayerObject.implementation.player
        Log.i(
            TAG,
            "showPresentationOn: displayId=${display.displayId} name='${display.name}' isValid=${display.isValid} " +
                "hasPlayer=${player != null} videoSize=${player?.videoSize?.width}x${player?.videoSize?.height} " +
                "isPlaying=${player?.isPlaying}",
        )
        try {
            if (videoPresentation?.display?.displayId == display.displayId && videoPresentation?.isShowing == true) {
                return
            }

            // Step 1: Detach phone surface completely first.
            phonePlayerView?.player = null
            player?.clearVideoSurface()
            externalSurface = null

            // Clean up any stale presentation for another display.
            videoPresentation?.let { old ->
                old.clearCues()
                if (old.isShowing) {
                    runCatching { old.dismiss() }
                }
            }
            videoPresentation = null

            // Step 2: Switch phone UI to Remote Control state before showing presentation.
            _isPresentingExternally.value = true

            // Step 3: Create VideoPresentation with SurfaceHolder callbacks & call show().
            val presentation = VideoPresentation(
                outerContext = this,
                display = display,
                onSurfaceReady = { surface ->
                    mainHandler.post {
                        externalSurface = surface
                        bindPlayerToExternalSurface(surface)
                    }
                },
                onSurfaceDestroyedCallback = {
                    mainHandler.post {
                        externalSurface = null
                        val activePlayer = VideoPlayerObject.implementation.player
                        Log.i(
                            TAG,
                            "Clearing video surface on surfaceDestroyed (isPlaying=${activePlayer?.isPlaying})",
                        )
                        activePlayer?.clearVideoSurface()
                    }
                },
            )
            videoPresentation = presentation
            Log.i(TAG, "Calling Presentation.show() for displayId=${display.displayId}")
            presentation.show()
        } catch (e: Exception) {
            Log.e(TAG, "Exception during Presentation.show() on display ${display.displayId}: ${e.message}", e)
            dismissPresentationAndReattachPhone()
        }
    }

    /**
     * Step 4: Bind ExoPlayer to the validated external Surface on the main thread,
     * preserving `playWhenReady` and nudging the decoder if frames stall.
     */
    private fun bindPlayerToExternalSurface(surface: Surface) {
        val player = VideoPlayerObject.implementation.player ?: run {
            Log.w(TAG, "bindPlayerToExternalSurface: player is null; waiting for syncPlayerSurface()")
            return
        }
        if (!surface.isValid) {
            Log.w(TAG, "bindPlayerToExternalSurface: surface is not valid")
            return
        }
        attachPresentationListener(player)

        val wasPlayWhenReady = player.playWhenReady
        val currentPos = player.currentPosition
        val vs = player.videoSize
        if (vs.height > 0) {
            videoPresentation?.setVideoAspectRatio((vs.width * vs.pixelWidthHeightRatio) / vs.height.toFloat())
        }

        // Ensure phone surface stays detached so there is no codec surface race.
        phonePlayerView?.player = null
        player.setVideoSurface(surface)
        player.playWhenReady = wasPlayWhenReady
        // Nudge the decoder so the current frame renders immediately on the new external surface.
        if (currentPos > 0L) {
            player.seekTo(currentPos)
        }
        Log.i(
            TAG,
            "Bound ExoPlayer to external surface (surface.isValid=${surface.isValid}, " +
                "videoSize=${vs.width}x${vs.height}, isPlaying=${player.isPlaying}, " +
                "playWhenReady=${player.playWhenReady}, pos=$currentPos)",
        )
    }

    /**
     * Strict VLC return sequence (External Monitor -> Phone / onDisplayRemoved):
     * 1. Call `exoPlayer.clearVideoSurface()` BEFORE `videoPresentation.dismiss()`.
     * 2. Dismiss `videoPresentation`.
     * 3. Re-attach `phonePlayerView.player = exoPlayer` and force `View.VISIBLE`.
     */
    private fun dismissPresentationAndReattachPhone() {
        val presentation = videoPresentation
        val player = VideoPlayerObject.implementation.player

        // Step 1: Clear external video surface BEFORE dismissing the Presentation.
        if (presentation != null || externalSurface != null) {
            Log.i(
                TAG,
                "Returning video to phone: clearing video surface before dismiss " +
                    "(videoSize=${player?.videoSize?.width}x${player?.videoSize?.height}, isPlaying=${player?.isPlaying})",
            )
            player?.clearVideoSurface()
            externalSurface = null
        }

        // Step 2: Dismiss the Presentation safely.
        videoPresentation = null
        try {
            presentation?.clearCues()
            if (presentation?.isShowing == true) {
                presentation.dismiss()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Exception dismissing VideoPresentation: ${e.message}", e)
        }

        detachPresentationListener()
        _isPresentingExternally.value = false

        // Step 3: Re-attach ExoPlayer to phone PlayerView and ensure visibility.
        phonePlayerView?.let { pv ->
            pv.visibility = View.VISIBLE
            if (player != null) {
                pv.player = player
            }
        }
    }

    suspend fun applyVideoRefreshRate(videoWidth: Int, videoHeight: Int, frameRate: Float) {
        val previousModeId = applyRefreshRate(window, displayManager, videoWidth, videoHeight, frameRate)
        // Keep the first captured mode across episode transitions so we restore the true original.
        if (previousModeId != null && originalModeId == null) {
            originalModeId = previousModeId
        }
    }

    override fun finish() {
        dismissPresentationAndReattachPhone()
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
        VideoPlayerObject.implementation.pause()
    }

    override fun onDestroy() {
        dismissPresentationAndReattachPhone()
        phonePlayerView = null
        super.onDestroy()
        // Fallback for destruction without finish(); normally the mode is already restored.
        if (originalModeId != null) {
            resetRefreshRate(window)
        }
        VideoPlayerObject.currentActivity = null
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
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
