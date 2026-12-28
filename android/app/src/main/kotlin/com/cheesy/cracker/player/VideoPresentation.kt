package com.cheesy.cracker.player

import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.SubtitleView

/**
 * VLC-style secondary display presentation containing only a dedicated
 * [SurfaceView] (wrapped in [AspectRatioFrameLayout] for correct letterboxing)
 * and a layered [SubtitleView] — zero controls, zero chrome.
 *
 * ExoPlayer is NEVER attached inside [onCreate] or synchronously after [show];
 * callers must wait for [onSurfaceReady] fired from [SurfaceHolder.Callback.surfaceCreated].
 */
@OptIn(UnstableApi::class)
class VideoPresentation(
    outerContext: Context,
    display: Display,
    private val onSurfaceReady: (Surface) -> Unit,
    private val onSurfaceChangedCallback: (width: Int, height: Int) -> Unit = { _, _ -> },
    private val onSurfaceDestroyedCallback: () -> Unit,
) : Presentation(outerContext, display) {

    private var surfaceView: SurfaceView? = null
    private var aspectRatioLayout: AspectRatioFrameLayout? = null
    private var subtitleView: SubtitleView? = null

    private val surfaceCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            val surface = holder.surface
            Log.i(
                TAG,
                "surfaceCreated on display ${display.displayId} (${display.name}): surface.isValid=${surface?.isValid}",
            )
            if (surface != null && surface.isValid) {
                onSurfaceReady(surface)
            }
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            Log.d(
                TAG,
                "surfaceChanged on display ${display.displayId}: ${width}x$height format=$format valid=${holder.surface?.isValid}",
            )
            onSurfaceChangedCallback(width, height)
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            Log.i(TAG, "surfaceDestroyed on display ${display.displayId} (${display.name})")
            onSurfaceDestroyedCallback()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        window?.apply {
            addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            addFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED)
            setLayout(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
            )
        }

        val root = FrameLayout(context).apply {
            setBackgroundColor(Color.BLACK)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
        }

        val ratioFrame = AspectRatioFrameLayout(context).apply {
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            )
        }

        val sv = SurfaceView(context).apply {
            keepScreenOn = true
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            holder.addCallback(surfaceCallback)
        }

        val subs = SubtitleView(context).apply {
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            setStyle(
                CaptionStyleCompat(
                    Color.WHITE,
                    Color.TRANSPARENT,
                    Color.TRANSPARENT,
                    CaptionStyleCompat.EDGE_TYPE_OUTLINE,
                    Color.BLACK,
                    null,
                )
            )
            setUserDefaultTextSize()
            setUserDefaultStyle()
        }

        ratioFrame.addView(sv)
        root.addView(ratioFrame)
        root.addView(subs)
        setContentView(root)

        aspectRatioLayout = ratioFrame
        surfaceView = sv
        subtitleView = subs
    }

    fun setVideoAspectRatio(widthHeightRatio: Float) {
        if (widthHeightRatio > 0f) {
            aspectRatioLayout?.setAspectRatio(widthHeightRatio)
        }
    }

    fun setCues(cueGroup: CueGroup) {
        subtitleView?.setCues(cueGroup.cues)
    }

    fun clearCues() {
        subtitleView?.setCues(emptyList())
    }

    override fun onStop() {
        surfaceView?.holder?.removeCallback(surfaceCallback)
        clearCues()
        super.onStop()
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
    }
}
