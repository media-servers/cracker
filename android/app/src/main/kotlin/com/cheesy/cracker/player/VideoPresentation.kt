package com.cheesy.cracker.player

import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.os.Bundle
import android.view.Display
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView

/**
 * Fullscreen black secondary-display surface with no OSD/controller chrome.
 * Subtitles/captions stay enabled on the external monitor while controls stay
 * interactive on the phone screen.
 */
@OptIn(UnstableApi::class)
class VideoPresentation(
    outerContext: Context,
    display: Display,
) : Presentation(outerContext, display) {

    var playerView: PlayerView? = null
        private set

    private var pendingPlayer: ExoPlayer? = null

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

        val view = PlayerView(context).apply {
            useController = false
            resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
            keepScreenOn = true
            layoutParams = FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            subtitleView?.apply {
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
            }
            player = pendingPlayer
        }

        root.addView(view)
        setContentView(root)
        playerView = view
    }

    fun attachPlayer(player: ExoPlayer?) {
        pendingPlayer = player
        playerView?.player = player
    }

    fun detachPlayer() {
        pendingPlayer = null
        playerView?.player = null
    }

    override fun onStop() {
        detachPlayer()
        super.onStop()
    }
}
