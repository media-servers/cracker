package com.cheesy.cracker.player

import android.content.Context
import android.hardware.display.DisplayManager
import android.media.MediaRouter
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Display
import android.view.SurfaceHolder
import android.view.WindowManager
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Modeled on `org.videolan.libvlc.util.DisplayManager` from `videolan/vlc-android`.
 *
 * Combines [DisplayManager] (`DISPLAY_CATEGORY_PRESENTATION`) and [MediaRouter]
 * (`ROUTE_TYPE_LIVE_VIDEO`) to detect secondary displays (USB-C/HDMI or wireless
 * Miracast/Cast displays) before attaching the initial video surface.
 */
class SecondaryDisplayHelper(
    private val context: Context,
    private val onDisplayChanged: (isPrimary: Boolean, display: Display?) -> Unit,
    private val onSurfaceReady: (holder: SurfaceHolder) -> Unit,
    private val onSurfaceDestroyed: () -> Unit,
    private val onLayoutChanged: (width: Int, height: Int) -> Unit = { _, _ -> },
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val displayManager =
        context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val mediaRouter =
        context.getSystemService(Context.MEDIA_ROUTER_SERVICE) as? MediaRouter

    private var started = false
    private var externalModeEnabled = true

    var presentation: VideoPresentation? = null
        private set

    private val _externalDisplay = MutableStateFlow<Display?>(null)
    val externalDisplay: StateFlow<Display?> = _externalDisplay.asStateFlow()

    private val _isPresentingExternally = MutableStateFlow(false)
    val isPresentingExternally: StateFlow<Boolean> = _isPresentingExternally.asStateFlow()

    /**
     * Matches VLC's `DisplayManager.isPrimary()`:
     * Returns `true` only when no valid presentation display is active (or when
     * the user explicitly switched playback back to the phone).
     */
    val isPrimary: Boolean
        get() {
            val d = _externalDisplay.value
            return !externalModeEnabled || d == null || !d.isValid
        }

    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {
            Log.i(TAG, "DisplayListener.onDisplayAdded: displayId=$displayId")
            updateDisplay()
        }

        override fun onDisplayRemoved(displayId: Int) {
            Log.i(TAG, "DisplayListener.onDisplayRemoved: displayId=$displayId")
            if (presentation?.display?.displayId == displayId) {
                onDisplayChanged(true, null)
            }
            updateDisplay()
        }

        override fun onDisplayChanged(displayId: Int) {
            if (presentation?.display?.displayId == displayId) {
                updateDisplay()
            }
        }
    }

    private val mediaRouterCallback = object : MediaRouter.SimpleCallback() {
        override fun onRouteSelected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) {
            Log.i(TAG, "MediaRouter.onRouteSelected: type=$type name='${info.name}'")
            updateDisplay()
        }

        override fun onRouteUnselected(router: MediaRouter, type: Int, info: MediaRouter.RouteInfo) {
            Log.i(TAG, "MediaRouter.onRouteUnselected: type=$type name='${info.name}'")
            updateDisplay()
        }

        override fun onRoutePresentationDisplayChanged(
            router: MediaRouter,
            info: MediaRouter.RouteInfo,
        ) {
            Log.i(
                TAG,
                "MediaRouter.onRoutePresentationDisplayChanged: name='${info.name}' " +
                    "display=${info.presentationDisplay?.displayId}",
            )
            updateDisplay()
        }
    }

    /**
     * Starts listening for secondary displays and immediately runs a detection check.
     */
    fun start() {
        if (!started) {
            started = true
            displayManager.registerDisplayListener(displayListener, mainHandler)
            mediaRouter?.addCallback(
                MediaRouter.ROUTE_TYPE_LIVE_VIDEO,
                mediaRouterCallback,
                MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN,
            )
        }
        updateDisplay()
    }

    /**
     * Stops listening for secondary displays.
     */
    fun stop() {
        if (started) {
            started = false
            displayManager.unregisterDisplayListener(displayListener)
            runCatching { mediaRouter?.removeCallback(mediaRouterCallback) }
        }
    }

    /**
     * Performs an immediate synchronous lookup of active presentation displays.
     * Call in `onCreate()` before attaching ExoPlayer to any View.
     */
    fun checkDisplay(): Display? {
        val display = findSecondaryDisplay()
        _externalDisplay.value = display
        val res = display?.mode?.let { "${it.physicalWidth}x${it.physicalHeight}" } ?: "n/a"
        Log.i(
            TAG,
            "checkDisplay: isPrimary=$isPrimary " +
                (display?.let {
                    "displayId=${it.displayId} name='${it.name}' isValid=${it.isValid} res=$res"
                } ?: "no secondary display"),
        )
        return display
    }

    fun setExternalModeEnabled(enabled: Boolean) {
        externalModeEnabled = enabled
        val d = _externalDisplay.value
        Log.i(TAG, "setExternalModeEnabled: enabled=$enabled isPrimary=$isPrimary displayId=${d?.displayId}")
        onDisplayChanged(isPrimary, if (isPrimary) null else d)
    }

    /**
     * Creates and shows [VideoPresentation] on [display], logging any
     * [WindowManager.BadTokenException] or [IllegalStateException].
     */
    fun showPresentation(display: Display): Boolean {
        if (!display.isValid) {
            Log.w(TAG, "showPresentation skipped: display ${display.displayId} is invalid")
            return false
        }
        if (presentation?.display?.displayId == display.displayId && presentation?.isShowing == true) {
            _isPresentingExternally.value = true
            return true
        }

        dismissPresentation()

        val res = display.mode?.let { "${it.physicalWidth}x${it.physicalHeight}" } ?: "unknown"
        Log.i(
            TAG,
            "Creating VideoPresentation: isPrimary=$isPrimary displayId=${display.displayId} " +
                "name='${display.name}' isValid=${display.isValid} res=$res",
        )

        return try {
            val pres = VideoPresentation(
                outerContext = context,
                display = display,
                onSurfaceReady = { holder ->
                    mainHandler.post { onSurfaceReady(holder) }
                },
                onSurfaceDestroyedCallback = {
                    mainHandler.post { onSurfaceDestroyed() }
                },
                onLayoutChangedCallback = { w, h ->
                    mainHandler.post { onLayoutChanged(w, h) }
                },
            )
            presentation = pres
            _isPresentingExternally.value = true
            Log.i(TAG, "Calling Presentation.show() on displayId=${display.displayId}")
            pres.show()
            true
        } catch (e: WindowManager.BadTokenException) {
            Log.e(TAG, "WindowManager.BadTokenException showing VideoPresentation: ${e.message}", e)
            presentation = null
            _isPresentingExternally.value = false
            false
        } catch (e: IllegalStateException) {
            Log.e(TAG, "IllegalStateException showing VideoPresentation: ${e.message}", e)
            presentation = null
            _isPresentingExternally.value = false
            false
        } catch (e: Exception) {
            Log.e(TAG, "Unexpected exception showing VideoPresentation: ${e.message}", e)
            presentation = null
            _isPresentingExternally.value = false
            false
        }
    }

    /**
     * Safely dismisses the active [VideoPresentation].
     * Callers MUST call `exoPlayer.clearVideoSurface()` before invoking this method.
     */
    fun dismissPresentation() {
        val pres = presentation
        presentation = null
        _isPresentingExternally.value = false
        if (pres == null) return
        try {
            pres.clearCues()
            if (pres.isShowing) {
                Log.i(TAG, "Dismissing VideoPresentation on displayId=${pres.display.displayId}")
                pres.dismiss()
            }
        } catch (e: IllegalStateException) {
            Log.w(TAG, "IllegalStateException dismissing VideoPresentation: ${e.message}", e)
        } catch (e: Exception) {
            Log.w(TAG, "Exception dismissing VideoPresentation: ${e.message}", e)
        }
    }

    private fun updateDisplay() {
        val previous = _externalDisplay.value
        val current = checkDisplay()
        if (previous?.displayId != current?.displayId ||
            (current != null && !isPrimary && presentation?.isShowing != true) ||
            (current == null && _isPresentingExternally.value)
        ) {
            onDisplayChanged(isPrimary, if (isPrimary) null else current)
        }
    }

    private fun findSecondaryDisplay(): Display? {
        // 1. Primary: DisplayManager presentation displays (wired USB-C / HDMI / wireless).
        val presentationDisplays =
            displayManager.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
        val dmDisplay = presentationDisplays.firstOrNull {
            it.displayId != Display.DEFAULT_DISPLAY && it.isValid
        }
        if (dmDisplay != null) return dmDisplay

        // 2. Fallback: MediaRouter live video presentation display (matches VLC DisplayManager).
        val routerDisplay = runCatching {
            mediaRouter?.getSelectedRoute(MediaRouter.ROUTE_TYPE_LIVE_VIDEO)?.presentationDisplay
        }.getOrNull()
        if (routerDisplay != null &&
            routerDisplay.displayId != Display.DEFAULT_DISPLAY &&
            routerDisplay.isValid
        ) {
            return routerDisplay
        }

        return null
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
    }
}
