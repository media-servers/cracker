package com.cheesy.cracker

import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.Display
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.annotation.OptIn
import androidx.annotation.RequiresApi
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.lifecycleScope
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

class VideoPlayerActivity : ComponentActivity() {
    // Display mode active before refresh rate matching switched it; restored on exit.
    private var originalModeId: Int? = null
    private var finishingWithModeReset = false

    private val displayManager by lazy {
        getSystemService(DISPLAY_SERVICE) as DisplayManager
    }
    private var videoPresentation: VideoPresentation? = null
    private var phonePlayerView: PlayerView? = null
    private var externalModeEnabled = true

    private val _externalDisplay = MutableStateFlow<Display?>(null)
    val externalDisplay: StateFlow<Display?> = _externalDisplay.asStateFlow()

    private val _isPresentingExternally = MutableStateFlow(false)
    val isPresentingExternally: StateFlow<Boolean> = _isPresentingExternally.asStateFlow()

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {
            Log.d(TAG, "Display added: $displayId")
            refreshExternalDisplays()
        }

        override fun onDisplayRemoved(displayId: Int) {
            Log.d(TAG, "Display removed: $displayId")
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
        displayManager.registerDisplayListener(displayListener, null)
        refreshExternalDisplays()
    }

    override fun onStop() {
        displayManager.unregisterDisplayListener(displayListener)
        dismissPresentationAndReattachPhone()
        super.onStop()
    }

    fun registerPhonePlayerView(view: PlayerView?) {
        phonePlayerView = view
        syncPlayerSurface()
    }

    fun setExternalDisplayMode(enabled: Boolean) {
        externalModeEnabled = enabled
        if (enabled) {
            val display = _externalDisplay.value
            if (display != null) {
                showPresentationOn(display)
            }
        } else {
            dismissPresentationAndReattachPhone()
        }
    }

    fun syncPlayerSurface() {
        val player = VideoPlayerObject.implementation.player
        val presentation = videoPresentation
        if (presentation != null && presentation.isShowing && _isPresentingExternally.value) {
            phonePlayerView?.player = null
            presentation.attachPlayer(player)
        } else {
            presentation?.detachPlayer()
            phonePlayerView?.player = player
        }
    }

    private fun refreshExternalDisplays() {
        val displays = displayManager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
        val firstExternal = displays.firstOrNull { it.displayId != Display.DEFAULT_DISPLAY }
        _externalDisplay.value = firstExternal

        if (firstExternal != null && externalModeEnabled) {
            if (videoPresentation?.display?.displayId != firstExternal.displayId || videoPresentation?.isShowing != true) {
                showPresentationOn(firstExternal)
            }
        } else {
            dismissPresentationAndReattachPhone()
        }
    }

    private fun showPresentationOn(display: Display) {
        val player = VideoPlayerObject.implementation.player
        try {
            if (videoPresentation?.display?.displayId != display.displayId) {
                dismissPresentationAndReattachPhone()
                videoPresentation = VideoPresentation(this, display)
            }
            val presentation = videoPresentation ?: return
            // Detach from the phone surface first so the decoder transfers cleanly.
            phonePlayerView?.player = null
            presentation.attachPlayer(player)
            if (!presentation.isShowing) {
                presentation.show()
            }
            _isPresentingExternally.value = true
            Log.i(TAG, "Presenting fullscreen video on display ${display.displayId} (${display.name})")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to show VideoPresentation on display ${display.displayId}: ${e.message}")
            dismissPresentationAndReattachPhone()
        }
    }

    private fun dismissPresentationAndReattachPhone() {
        val presentation = videoPresentation
        videoPresentation = null
        try {
            presentation?.detachPlayer()
            if (presentation?.isShowing == true) {
                presentation.dismiss()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error dismissing VideoPresentation: ${e.message}")
        }
        _isPresentingExternally.value = false
        val player = VideoPlayerObject.implementation.player
        if (player != null) {
            phonePlayerView?.player = player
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
        private const val TAG = "ExternalDisplay"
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
