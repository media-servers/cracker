package com.cheesy.cracker.player

import PlaybackState
import android.app.ActivityManager
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.view.WindowManager
import androidx.activity.compose.LocalActivity
import androidx.annotation.OptIn
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.displayCutoutPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.cheesy.cracker.VideoPlayerActivity
import androidx.core.content.getSystemService
import androidx.core.os.postDelayed
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.ts.TsExtractor
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import io.github.peerless2012.ass.media.kt.buildWithAssSupport
import io.github.peerless2012.ass.media.type.AssRenderType
import kotlinx.coroutines.delay

import com.cheesy.cracker.composables.overlays.guide.GuideOverlay
import com.cheesy.cracker.composables.overlays.NextUpOverlay
import com.cheesy.cracker.messengers.properlySetSubAndAudioTracks
import com.cheesy.cracker.objects.PlayerSettingsObject
import com.cheesy.cracker.objects.VideoPlayerObject
import com.cheesy.cracker.utility.AllowedOrientations
import com.cheesy.cracker.utility.conditional
import com.cheesy.cracker.utility.getAudioTracks
import com.cheesy.cracker.utility.getSubtitleTracks
import kotlin.time.Duration.Companion.seconds

val LocalPlayer = compositionLocalOf<ExoPlayer?> { null }

private const val LOW_RESOURCE_BUFFER_BYTES = 64 * 1024 * 1024

@OptIn(UnstableApi::class)
@Composable
internal fun ExoPlayer(
    controls: @Composable (
        player: ExoPlayer,
    ) -> Unit,
) {
    val videoHost = VideoPlayerObject
    val context = LocalContext.current

    val extractorsFactory = DefaultExtractorsFactory().apply {
        val isLowRamDevice = context.getSystemService<ActivityManager>()?.isLowRamDevice == true
        setTsExtractorTimestampSearchBytes(
            when (isLowRamDevice) {
                true -> TsExtractor.TS_PACKET_SIZE * 1800
                false -> TsExtractor.DEFAULT_TIMESTAMP_SEARCH_BYTES
            }
        )
        setConstantBitrateSeekingEnabled(true)
        setConstantBitrateSeekingAlwaysEnabled(true)
    }

    val dataSourceFactory = remember {
        DefaultDataSource.Factory(context, DefaultHttpDataSource.Factory())
    }

    val audioAttributes = AudioAttributes.Builder()
        .setUsage(C.USAGE_MEDIA)
        .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
        .build()

    val renderersFactory = DefaultRenderersFactory(context)
        .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON)
        .setEnableDecoderFallback(true)

    val trackSelector = DefaultTrackSelector(context).apply {
        setParameters(buildUponParameters().apply {
            setAudioOffloadPreferences(
                TrackSelectionParameters.AudioOffloadPreferences.DEFAULT.buildUpon().apply {
                    setAudioOffloadMode(TrackSelectionParameters.AudioOffloadPreferences.AUDIO_OFFLOAD_MODE_ENABLED)
                }.build()
            )
            setTunnelingEnabled(PlayerSettingsObject.settings.value?.enableTunneling ?: false)
            setAllowInvalidateSelectionsOnRendererCapabilitiesChange(true)
        })
    }

    val exoPlayer = remember {
        val builder = ExoPlayer.Builder(context, renderersFactory)
        if (PlayerSettingsObject.settings.value?.lowResourceMode == true) {
            builder.setLoadControl(
                DefaultLoadControl.Builder()
                    .setTargetBufferBytes(LOW_RESOURCE_BUFFER_BYTES)
                    .build()
            )
        }
        builder
            .setTrackSelector(trackSelector)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSourceFactory, extractorsFactory))
            .setAudioAttributes(audioAttributes, true)
            .setHandleAudioBecomingNoisy(true)
            .setPauseAtEndOfMediaItems(true)
            .setVideoScalingMode(C.VIDEO_SCALING_MODE_SCALE_TO_FIT)
            .buildWithAssSupport(
                context,
                renderersFactory = renderersFactory,
                extractorsFactory = extractorsFactory,
                renderType = AssRenderType.CUES
            )
    }

    fun updatePlaybackState() {
        videoHost.setPlaybackState(
            PlaybackState(
                position = exoPlayer.currentPosition,
                buffered = exoPlayer.bufferedPosition,
                duration = exoPlayer.duration,
                playing = exoPlayer.isPlaying,
                buffering = exoPlayer.playbackState == Player.STATE_BUFFERING,
                completed = exoPlayer.playbackState == Player.STATE_ENDED,
                failed = exoPlayer.playbackState == Player.STATE_IDLE
            )
        )
    }

    LaunchedEffect(exoPlayer) {
        while (true) {
            updatePlaybackState()
            delay(1.seconds)
        }
    }

    val activity = LocalActivity.current

    DisposableEffect(exoPlayer) {
        val listener = object : Player.Listener {
            override fun onIsPlayingChanged(isPlaying: Boolean) {
                activity?.window?.let {
                    if (isPlaying) {
                        it.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        it.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                }
                super.onIsPlayingChanged(isPlaying)
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                videoHost.setPlaybackState(
                    PlaybackState(
                        position = exoPlayer.currentPosition,
                        buffered = exoPlayer.bufferedPosition,
                        duration = exoPlayer.duration,
                        playing = exoPlayer.isPlaying,
                        buffering = playbackState == Player.STATE_BUFFERING,
                        completed = playbackState == Player.STATE_ENDED,
                        failed = playbackState == Player.STATE_IDLE
                    )
                )
            }

            override fun onEvents(player: Player, events: Player.Events) {
                super.onEvents(player, events)
                if (events.containsAny(
                        Player.EVENT_POSITION_DISCONTINUITY,
                        Player.EVENT_IS_PLAYING_CHANGED,
                        Player.EVENT_TIMELINE_CHANGED,
                    )
                ) {
                    updatePlaybackState()
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                super.onTracksChanged(tracks)
                val subTracks = exoPlayer.getSubtitleTracks()
                val audioTracks = exoPlayer.getAudioTracks()

                val subsInitialized = VideoPlayerObject.implementation.subsInitialized

                if (subTracks.isEmpty() && audioTracks.isEmpty()) return

                if (!subsInitialized) {
                    VideoPlayerObject.implementation.subsInitialized = true
                    val playbackData = VideoPlayerObject.implementation.playbackData.value
                    Handler(Looper.getMainLooper()).postDelayed(delayInMillis = 1.seconds.inWholeMilliseconds) {
                        playbackData?.let {
                            exoPlayer.properlySetSubAndAudioTracks(it)
                        }
                        VideoPlayerObject.exoSubTracks.value = subTracks
                        VideoPlayerObject.exoAudioTracks.value = audioTracks
                    }
                }

            }
        }
        exoPlayer.addListener(listener)
        onDispose {
            exoPlayer.removeListener(listener)
        }
    }

    val videoActivity = LocalActivity.current as? VideoPlayerActivity
    val externalDisplay by (videoActivity?.externalDisplay?.collectAsState() ?: remember { androidx.compose.runtime.mutableStateOf(null) })
    val isPresentingExternally by (videoActivity?.isPresentingExternally?.collectAsState() ?: remember { androidx.compose.runtime.mutableStateOf(false) })

    DisposableEffect(Unit) {
        VideoPlayerObject.implementation.init(exoPlayer)
        videoActivity?.syncPlayerSurface()
        onDispose {
            videoActivity?.registerPhonePlayerView(null)
            videoHost.videoPlayerControls?.onStop(callback = {})
            VideoPlayerObject.implementation.playbackData.value = null
            VideoPlayerObject.tvGuide.value = null
            VideoPlayerObject.implementation.init(null)
            exoPlayer.release()
        }
    }

    val acceptedOrientations by PlayerSettingsObject.acceptedOrientations.collectAsState(emptyList())
    val fillScreen by PlayerSettingsObject.fillScreen.collectAsState(false)
    val videoFit by PlayerSettingsObject.videoFit.collectAsState(AspectRatioFrameLayout.RESIZE_MODE_FIT)

    val isTVPlayback by VideoPlayerObject.implementation.isTVMode.collectAsState(false)
    val nativeSubtitleSettings by PlayerSettingsObject.subtitleSettings.collectAsState(null)

    @Composable
    fun createPlayer(showControls: Boolean) {
        var showPhoneControlsOnExternal by remember(isPresentingExternally) { mutableStateOf(false) }

        Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
            AndroidView(
                modifier = Modifier
                    .fillMaxSize()
                    .background(color = Color.Black)
                    .conditional(!fillScreen) {
                        displayCutoutPadding()
                    },
                factory = {
                    PlayerView(it).apply {
                        val attachToPhone = (videoActivity?.isPrimary != false) && !isPresentingExternally
                        player = if (attachToPhone) exoPlayer else null
                        useController = false
                        resizeMode = videoFit
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        )
                        keepScreenOn = false
                        subtitleView?.apply {
                            setStyle(
                                CaptionStyleCompat(
                                    android.graphics.Color.WHITE,
                                    android.graphics.Color.TRANSPARENT,
                                    android.graphics.Color.TRANSPARENT,
                                    CaptionStyleCompat.EDGE_TYPE_OUTLINE,
                                    android.graphics.Color.BLACK,
                                    null
                                )
                            )
                        }
                        videoActivity?.registerPhonePlayerView(this)
                    }
                },
                update = { view ->
                    videoActivity?.registerPhonePlayerView(view)
                    nativeSubtitleSettings?.let { subtitleSettings ->
                        view.subtitleView?.apply {
                            setApplyEmbeddedFontSizes(false)

                            val frac =
                                (subtitleSettings.fontSize / 1080.0).toFloat().coerceIn(0.01f, 1f)
                            setFractionalTextSize(frac)

                            setBottomPaddingFraction(
                                subtitleSettings.verticalOffset.toFloat().coerceIn(0f, 0.5f)
                            )

                            setStyle(
                                CaptionStyleCompat(
                                    subtitleSettings.color.toInt(),
                                    subtitleSettings.backgroundColor.toInt(),
                                    android.graphics.Color.TRANSPARENT,
                                    CaptionStyleCompat.EDGE_TYPE_OUTLINE,
                                    subtitleSettings.outlineColor.toInt(),
                                    if (subtitleSettings.fontWeight >= 700) android.graphics.Typeface.DEFAULT_BOLD else android.graphics.Typeface.DEFAULT
                                )
                            )
                        }
                    }
                },
            )

            if (isPresentingExternally) {
                val showBanner by (videoActivity?.showExternalBanner?.collectAsState()
                    ?: remember { mutableStateOf(true) })
                val statusText by (videoActivity?.surfaceStatus?.collectAsState()
                    ?: remember { mutableStateOf("Waiting for surface") })

                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black)
                        .pointerInput(isPresentingExternally) {
                            awaitPointerEventScope {
                                while (true) {
                                    val event = awaitPointerEvent(PointerEventPass.Initial)
                                    if (event.changes.any { it.pressed && !it.previousPressed }) {
                                        videoActivity?.showExternalBannerTemporarily()
                                    }
                                }
                            }
                        }
                        .padding(24.dp),
                ) {
                    AnimatedVisibility(
                        visible = showBanner,
                        enter = fadeIn(animationSpec = tween(200)),
                        exit = fadeOut(animationSpec = tween(400)),
                        modifier = Modifier
                            .align(Alignment.TopCenter)
                            .displayCutoutPadding()
                            .padding(top = 24.dp),
                    ) {
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center,
                        ) {
                            Text(
                                text = "Playing on External Display",
                                style = MaterialTheme.typography.titleLarge,
                                color = Color.White,
                            )
                            externalDisplay?.let { display ->
                                Spacer(modifier = Modifier.height(6.dp))
                                Text(
                                    text = "${display.name.ifBlank { "External Monitor" }} (ID #${display.displayId})",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = Color.White.copy(alpha = 0.8f),
                                )
                            }
                            Spacer(modifier = Modifier.height(4.dp))
                            Text(
                                text = statusText,
                                style = MaterialTheme.typography.labelSmall,
                                color = Color.White.copy(alpha = 0.6f),
                            )
                        }
                    }
                }
            } else if (externalDisplay != null) {
                FilledTonalButton(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .displayCutoutPadding()
                        .padding(16.dp),
                    onClick = { videoActivity?.setExternalDisplayMode(true) },
                ) {
                    Text("External Display")
                }
            }

            val effectiveShowControls = if (isPresentingExternally) {
                showControls && showPhoneControlsOnExternal
            } else {
                showControls
            }
            if (effectiveShowControls) {
                CompositionLocalProvider(LocalPlayer provides exoPlayer) {
                    controls(exoPlayer)
                }
            }

            if (isPresentingExternally) {
                Surface(
                    modifier = Modifier.align(Alignment.Center),
                    shape = CircleShape,
                    color = Color.Black.copy(alpha = 0.58f),
                    border = BorderStroke(1.dp, Color.White.copy(alpha = 0.18f)),
                ) {
                    IconButton(
                        modifier = Modifier
                            .size(56.dp)
                            .semantics {
                                contentDescription = if (showPhoneControlsOnExternal) {
                                    "Hide controls"
                                } else {
                                    "Show controls"
                                }
                            },
                        onClick = { showPhoneControlsOnExternal = !showPhoneControlsOnExternal },
                    ) {
                        val iconTint = Color.White.copy(alpha = 0.92f)
                        Canvas(modifier = Modifier.size(26.dp)) {
                            val w = size.width
                            val h = size.height
                            val strokePx = 2.2.dp.toPx()
                            val eyePath = Path().apply {
                                moveTo(w * 0.08f, h * 0.5f)
                                quadraticBezierTo(w * 0.5f, h * 0.14f, w * 0.92f, h * 0.5f)
                                quadraticBezierTo(w * 0.5f, h * 0.86f, w * 0.08f, h * 0.5f)
                                close()
                            }
                            drawPath(
                                path = eyePath,
                                color = iconTint,
                                style = Stroke(width = strokePx, cap = StrokeCap.Round),
                            )
                            drawCircle(
                                color = iconTint,
                                radius = w * 0.14f,
                                center = Offset(w * 0.5f, h * 0.5f),
                                style = Stroke(width = strokePx),
                            )
                            if (showPhoneControlsOnExternal) {
                                drawLine(
                                    color = iconTint,
                                    start = Offset(w * 0.16f, h * 0.84f),
                                    end = Offset(w * 0.84f, h * 0.16f),
                                    strokeWidth = strokePx,
                                    cap = StrokeCap.Round,
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    // Orientation is strictly locked by media resolution in VideoPlayerActivity.
    when (isTVPlayback) {
        true -> GuideOverlay(
            modifier = Modifier.fillMaxSize(),
            overlay = {
                createPlayer(showControls = it)
            }
        )

        false -> NextUpOverlay(
            modifier = Modifier
                .fillMaxSize(),
            overlay = {
                createPlayer(showControls = it)
            },
        )
    }
}
