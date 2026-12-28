package com.cheesy.cracker.player

import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Bundle
import android.util.Log
import android.view.Display
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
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
 * VLC-style secondary display presentation containing a dedicated `SurfaceView`
 * (`surface_video`) for video output and a translucent `SubtitleView` layered on
 * top — zero playback controls, zero OSD chrome.
 *
 * ExoPlayer is NEVER attached in [onCreate] or synchronously after [show];
 * callers wait for [onSurfaceReady] fired exclusively from
 * [SurfaceHolder.Callback.surfaceCreated].
 */
@OptIn(UnstableApi::class)
class VideoPresentation(
    outerContext: Context,
    display: Display,
    private val onSurfaceReady: (SurfaceHolder) -> Unit,
    private val onSurfaceDestroyedCallback: () -> Unit,
    private val onLayoutChangedCallback: (width: Int, height: Int) -> Unit = { _, _ -> },
) : Presentation(outerContext, display) {

    private var rootFrame: FrameLayout? = null
    private var aspectRatioLayout: AspectRatioFrameLayout? = null
    private var videoSurfaceView: SurfaceView? = null
    private var subtitleView: SubtitleView? = null

    private val surfaceCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            val surface = holder.surface
            Log.i(
                TAG,
                "surfaceCreated: displayId=${display.displayId} name='${display.name}' " +
                    "surface.isValid=${surface?.isValid}",
            )
            if (surface != null && surface.isValid) {
                onSurfaceReady(holder)
            }
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            Log.d(
                TAG,
                "surfaceChanged: displayId=${display.displayId} ${width}x$height " +
                    "format=$format surface.isValid=${holder.surface?.isValid}",
            )
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) {
            Log.i(
                TAG,
                "surfaceDestroyed: displayId=${display.displayId} name='${display.name}'",
            )
            onSurfaceDestroyedCallback()
        }
    }

    private val layoutChangeListener =
        View.OnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            val width = right - left
            val height = bottom - top
            val oldWidth = oldRight - oldLeft
            val oldHeight = oldBottom - oldTop
            if (width != oldWidth || height != oldHeight) {
                Log.d(
                    TAG,
                    "VideoPresentation layout changed: ${oldWidth}x$oldHeight -> ${width}x$height",
                )
                aspectRatioLayout?.requestLayout()
                onLayoutChangedCallback(width, height)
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
            addOnLayoutChangeListener(layoutChangeListener)
        }

        val ratioFrame = AspectRatioFrameLayout(context).apply {
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            )
        }

        // Dedicated video surface (mirrors VLC's surface_video).
        val surfaceVideo = SurfaceView(context).apply {
            id = View.generateViewId()
            keepScreenOn = true
            holder.setFormat(PixelFormat.TRANSLUCENT)
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            holder.addCallback(surfaceCallback)
        }

        // Subtitle overlay layered cleanly above video surface.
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

        ratioFrame.addView(surfaceVideo)
        root.addView(ratioFrame)
        root.addView(subs)
        setContentView(root)

        rootFrame = root
        aspectRatioLayout = ratioFrame
        videoSurfaceView = surfaceVideo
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
        videoSurfaceView?.holder?.removeCallback(surfaceCallback)
        rootFrame?.removeOnLayoutChangeListener(layoutChangeListener)
        clearCues()
        super.onStop()
    }

    companion object {
        const val TAG = "CrackerExternalDisplay"
    }
}
