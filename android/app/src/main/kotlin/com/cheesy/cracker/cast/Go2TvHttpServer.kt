package com.cheesy.cracker.cast

import android.content.Context
import android.util.Log
import com.antonkarpenko.ffmpegkit.FFmpegKit
import com.antonkarpenko.ffmpegkit.FFmpegKitConfig
import com.antonkarpenko.ffmpegkit.FFmpegSession
import com.antonkarpenko.ffmpegkit.Level
import com.antonkarpenko.ffmpegkit.ReturnCode
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.FileInputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URL
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import java.util.Collections
import java.util.Locale
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Kotlin HTTP media server & LAN Web UI receiver implementing
 * `go2tv` v3+ dual-route networking on Android:
 *
 * - Inbound HTTP server binds strictly to the physical non-VPN Wi-Fi IPv4
 *   address (`wlan0`) on the first free TCP port in `3500–4499`.
 * - Upstream Jellyfin/media requests use the default OS route (`HttpURLConnection`),
 *   keeping Tailscale VPN (`tun0` / `100.x.x.x`) intact.
 * - Serves `GET /ping` (`pong`), `GET /r/<code>` (self-contained dark HTML5
 *   receiver), `GET /ws?code=<code>` (RFC 6455 WebSocket sync), and
 *   `/<secret>/media|sub.srt|sub.vtt|art.jpg` with byte-range seek and DLNA headers.
 */
class Go2TvHttpServer(
    private val contextProvider: (() -> Context)? = null,
) {
    companion object {
        private const val TAG = "Go2TvHttp"
        const val PORT_RANGE_START = 3500
        const val PORT_RANGE_END = 4499
        private const val WS_MAGIC_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private const val DLNA_CONTENT_FEATURES =
            "DLNA.ORG_OP=01;DLNA.ORG_FLAGS=01700000000000000000000000000000"
    }

    private val running = AtomicBoolean(false)
    private val random = SecureRandom()
    private val clientPool: ExecutorService = Executors.newCachedThreadPool()
    private val wsClients = CopyOnWriteArraySet<WsClient>()
    private val diagnosticLogs = Collections.synchronizedList(ArrayList<String>(120))

    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile var boundIp: String? = null
        private set
    @Volatile var boundPort: Int = 0
        private set

    @Volatile var upstreamUrl: String? = null
    @Volatile var subtitleUpstreamUrl: String? = null
    @Volatile var subtitleText: String? = null
    @Volatile var artUpstreamUrl: String? = null
    @Volatile var contentType: String = "video/mp4"
    @Volatile var mediaTitle: String = "Cracker Stream"
    @Volatile var secret: String = ""
        private set
    @Volatile var browserCode: String = ""
        private set
    @Volatile var allowTailscalePeers: Boolean = false
    @Volatile var mdnsHostLabel: String = "cracker"
    @Volatile var customLogoPath: String? = null
    @Volatile private var tokenCounter: Int = 0
    @Volatile var syncPlaying: Boolean = false
    @Volatile var syncPositionSec: Double = 0.0
    @Volatile var syncUpdatedAt: Long = 0L
    @Volatile var mediaVersion: Int = 1
    @Volatile var subtitleVersion: Int = 1
    @Volatile var subtitleEnabled: Boolean = false
    @Volatile var audioCodec: String? = null
    @Volatile var audioStreamPos: Int? = null
    @Volatile var startSec: Double = 0.0
    @Volatile var totalDurationSec: Double = 0.0
    @Volatile var subtitleIndex: Int = -1
    @Volatile var subtitleStreamPos: Int = 0
    @Volatile var subtitleIsExternal: Boolean = false
    @Volatile var subtitleCodec: String? = null
    @Volatile var burnInSubtitles: Boolean = false
    @Volatile private var cachedExternalSubFile: java.io.File? = null
    @Volatile private var cachedEmbeddedVttFile: java.io.File? = null
    @Volatile private var activeFfmpegSession: FFmpegSession? = null
    @Volatile private var activeSessionLatch: CountDownLatch? = null
    @Volatile private var activePipeIn: FileInputStream? = null
    @Volatile private var activePipePath: String? = null
    @Volatile private var activeClientOut: OutputStream? = null
    private val ffmpegLock = Any()
    private val remuxStartLock = Any()

    var onBrowserConnectedChanged: ((Boolean) -> Unit)? = null
    var onBrowserState: ((String) -> Unit)? = null
    var onSyncAction: ((String) -> Unit)? = null

    fun updateSyncState(playing: Boolean, positionSec: Double) {
        syncPlaying = playing
        syncPositionSec = if (positionSec.isFinite() && positionSec >= 0) positionSec else 0.0
        syncUpdatedAt = System.currentTimeMillis()
    }

    private fun shouldRemuxAudio(): Boolean {
        if (contextProvider == null) return false
        if (subtitleIndex >= 0) return true
        val codec = audioCodec?.trim()?.lowercase(Locale.US) ?: ""
        return codec != "aac" && codec != "mp3" && codec != "mp4a"
    }

    private fun isImageSubtitleCodec(codec: String?): Boolean {
        val c = codec?.trim()?.lowercase(Locale.US) ?: ""
        return c == "pgssub" || c == "dvdsub" || c == "hdmv_pgs_subtitle" || c == "dvb_subtitle" || c == "vobsub"
    }

    private fun cleanupTempSubtitleFiles() {
        runCatching { cachedExternalSubFile?.delete() }
        cachedExternalSubFile = null
        runCatching { cachedEmbeddedVttFile?.delete() }
        cachedEmbeddedVttFile = null
    }

    private fun prepareExternalSubtitleFile(ctx: Context, subUrl: String): java.io.File? {
        val existing = cachedExternalSubFile
        if (existing != null && existing.isFile && existing.length() > 0) {
            return existing
        }
        val outFile = java.io.File(ctx.cacheDir, "active_sub.srt")
        val maskedSub = subUrl.replace(Regex("(?i)(api_key=)[^&]+"), "$1***")
        return try {
            val conn = (URL(subUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 10_000
                readTimeout = 15_000
            }
            try {
                val status = conn.responseCode
                if (status !in 200..299) {
                    Log.w(TAG, "Failed to download external subtitle $maskedSub -> HTTP $status")
                    return null
                }
                val text = conn.inputStream.bufferedReader(StandardCharsets.UTF_8).readText()
                if (text.isBlank()) return null
                outFile.writeText(text, StandardCharsets.UTF_8)
                cachedExternalSubFile = outFile
                Log.i(TAG, "Cached external subtitle to ${outFile.name} (${text.length} chars) from $maskedSub")
                recordLog("Cached external subtitle ${outFile.name} (${text.length} chars)")
                outFile
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error caching external subtitle $maskedSub: ${e.message}")
            null
        }
    }

    private fun cancelActiveFfmpeg(waitMs: Long = 1500L) {
        val session: FFmpegSession?
        val latch: CountDownLatch?
        val pipeIn: FileInputStream?
        val pipePath: String?
        val clientOut: OutputStream?
        synchronized(ffmpegLock) {
            session = activeFfmpegSession
            latch = activeSessionLatch
            pipeIn = activePipeIn
            pipePath = activePipePath
            clientOut = activeClientOut
            activeFfmpegSession = null
            activeSessionLatch = null
            activePipeIn = null
            activePipePath = null
            activeClientOut = null
        }
        runCatching { pipeIn?.close() }
        runCatching { clientOut?.close() }
        if (session != null) {
            runCatching { FFmpegKit.cancel(session.sessionId) }
            recordLog("Cancelled active FFmpeg session #${session.sessionId}")
        }
        if (pipePath != null) {
            runCatching { FFmpegKitConfig.closeFFmpegPipe(pipePath) }
        }
        if (latch != null && waitMs > 0) {
            runCatching { latch.await(waitMs, TimeUnit.MILLISECONDS) }
        }
    }

    fun setRelaySeek(positionSec: Double) {
        val target = if (positionSec.isFinite() && positionSec >= 0.0) positionSec else 0.0
        this.startSec = target
        this.syncPositionSec = target
        cancelActiveFfmpeg()
        mediaVersion++
        if (subtitleEnabled) {
            subtitleVersion++
        }
        syncUpdatedAt = System.currentTimeMillis()
        recordLog("Relay seek updated: startSec=${String.format(Locale.US, "%.1f", target)} mediaVer=$mediaVersion")
    }

    fun setRelayTracks(
        audioIndex: Int?,
        subtitleIndex: Int?,
        subtitleUrl: String?,
        upstreamUrlOverride: String? = null,
        audioCodec: String? = null,
        audioStreamPos: Int? = null,
        startSec: Double? = null,
        subtitleStreamPos: Int? = null,
        subtitleIsExternal: Boolean? = null,
        subtitleCodec: String? = null,
        burnInSubtitles: Boolean? = null,
    ) {
        var mediaChanged = false
        var subChanged = false
        if (audioCodec != null && audioCodec != this.audioCodec) {
            this.audioCodec = audioCodec
            mediaChanged = true
        }
        if (audioStreamPos != null && audioStreamPos != this.audioStreamPos) {
            this.audioStreamPos = audioStreamPos
            mediaChanged = true
        }
        if (startSec != null && startSec.isFinite() && startSec >= 0.0) {
            this.startSec = startSec
        }
        if (!upstreamUrlOverride.isNullOrBlank() && upstreamUrlOverride != this.upstreamUrl) {
            this.upstreamUrl = upstreamUrlOverride
            mediaChanged = true
        } else if (audioIndex != null && !this.upstreamUrl.isNullOrBlank()) {
            val cur = this.upstreamUrl!!
            val updated = if (cur.contains("AudioStreamIndex=")) {
                cur.replace(Regex("AudioStreamIndex=[^&]*"), "AudioStreamIndex=$audioIndex")
            } else if (cur.contains("?")) {
                "$cur&AudioStreamIndex=$audioIndex"
            } else {
                "$cur?AudioStreamIndex=$audioIndex"
            }
            if (updated != cur) {
                this.upstreamUrl = updated
                mediaChanged = true
            }
        }
        if (subtitleIndex != null && subtitleIndex != this.subtitleIndex) {
            this.subtitleIndex = subtitleIndex
            subChanged = true
            mediaChanged = true
        }
        if (subtitleStreamPos != null && subtitleStreamPos != this.subtitleStreamPos) {
            this.subtitleStreamPos = subtitleStreamPos
            subChanged = true
            mediaChanged = true
        }
        if (subtitleIsExternal != null && subtitleIsExternal != this.subtitleIsExternal) {
            this.subtitleIsExternal = subtitleIsExternal
            subChanged = true
            mediaChanged = true
        }
        if (subtitleCodec != null && subtitleCodec != this.subtitleCodec) {
            this.subtitleCodec = subtitleCodec
            subChanged = true
            mediaChanged = true
        }
        if (burnInSubtitles != null && burnInSubtitles != this.burnInSubtitles) {
            this.burnInSubtitles = burnInSubtitles
            subChanged = true
            mediaChanged = true
        }
        val nextSubEnabled = (this.subtitleIndex >= 0) || !subtitleUrl.isNullOrBlank()
        if (subtitleUrl != this.subtitleUpstreamUrl || nextSubEnabled != this.subtitleEnabled) {
            this.subtitleUpstreamUrl = subtitleUrl
            this.subtitleEnabled = nextSubEnabled
            subChanged = true
        }
        if (subChanged) {
            cleanupTempSubtitleFiles()
            subtitleVersion++
        }
        if (mediaChanged) {
            mediaVersion++
        }
        if (mediaChanged || subChanged) {
            cancelActiveFfmpeg()
            syncUpdatedAt = System.currentTimeMillis()
            val masked = (this.upstreamUrl ?: "").replace(Regex("(?i)(api_key=)[^&]+"), "$1***")
            recordLog(
                "Tracks updated: mediaVer=$mediaVersion subVer=$subtitleVersion " +
                    "audioCodec=${this.audioCodec} subIdx=${this.subtitleIndex} " +
                    "subExt=${this.subtitleIsExternal} subCodec=${this.subtitleCodec} burnIn=${this.burnInSubtitles} upstream=$masked"
            )
            Log.i(TAG, "Relay tracks updated: audioCodec=${this.audioCodec}, subIdx=${this.subtitleIndex}, subExt=${this.subtitleIsExternal}, subCodec=${this.subtitleCodec}, burnIn=${this.burnInSubtitles}")
        }
    }

    val isRunning: Boolean get() = running.get() && serverSocket != null
    val hasBrowserClient: Boolean get() = wsClients.isNotEmpty()

    private class WsClient(
        val socket: Socket,
        val out: OutputStream,
    ) {
        @Synchronized
        fun sendText(text: String) {
            val payload = text.toByteArray(StandardCharsets.UTF_8)
            val header = ByteArrayOutputStream()
            header.write(0x81) // FIN + text frame
            when {
                payload.size <= 125 -> header.write(payload.size)
                payload.size <= 65535 -> {
                    header.write(126)
                    header.write((payload.size ushr 8) and 0xFF)
                    header.write(payload.size and 0xFF)
                }
                else -> {
                    header.write(127)
                    val len = payload.size.toLong()
                    for (i in 7 downTo 0) {
                        header.write(((len ushr (i * 8)) and 0xFFL).toInt())
                    }
                }
            }
            out.write(header.toByteArray())
            out.write(payload)
            out.flush()
        }
    }

    private fun recordLog(line: String) {
        Log.i(TAG, line)
        synchronized(diagnosticLogs) {
            if (diagnosticLogs.size >= 120) diagnosticLogs.removeAt(0)
            diagnosticLogs.add(line)
        }
    }

    fun getDiagnosticLogs(): List<String> = synchronized(diagnosticLogs) { diagnosticLogs.toList() }

    fun getNetworkInterfacesSummary(): Map<String, Any?> {
        val list = mutableListOf<Map<String, String>>()
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (!addr.isLoopbackAddress && addr is Inet4Address) {
                        val lowerName = iface.name.lowercase(Locale.US)
                        val isVpn = lowerName.startsWith("tun") ||
                            lowerName.startsWith("ppp") ||
                            lowerName.startsWith("wg") ||
                            lowerName.startsWith("utun") ||
                            lowerName.contains("tailscale") ||
                            isTailscaleIp(addr.hostAddress ?: "")
                        list.add(
                            mapOf(
                                "name" to iface.name,
                                "ip" to (addr.hostAddress ?: ""),
                                "isVpn" to isVpn.toString(),
                            )
                        )
                    }
                }
            }
        } catch (e: Exception) {
            recordLog("Interface enum error: ${e.message}")
        }
        return mapOf(
            "boundIp" to boundIp,
            "boundPort" to boundPort,
            "interfaces" to list,
        )
    }

    @Synchronized
    fun startOrUpdate(
        upstreamUrl: String,
        lanIp: String,
        title: String? = null,
        subtitleUpstreamUrl: String? = null,
        subtitleText: String? = null,
        artUpstreamUrl: String? = null,
        allowTailscalePeers: Boolean = false,
        audioCodec: String? = null,
        audioStreamPos: Int? = null,
        startSec: Double = 0.0,
        totalDurationSec: Double = 0.0,
        subtitleIndex: Int = -1,
        subtitleStreamPos: Int = 0,
        subtitleIsExternal: Boolean = false,
        subtitleCodec: String? = null,
        burnInSubtitles: Boolean = false,
    ): Map<String, Any?> {
        cancelActiveFfmpeg()
        cleanupTempSubtitleFiles()
        val isBurnedSub = upstreamUrl.contains("SubtitleMethod=Encode", ignoreCase = true)
        this.upstreamUrl = upstreamUrl
        this.audioCodec = audioCodec
        this.audioStreamPos = audioStreamPos
        this.startSec = if (startSec.isFinite() && startSec >= 0.0) startSec else 0.0
        if (totalDurationSec.isFinite() && totalDurationSec > 0.0) {
            this.totalDurationSec = totalDurationSec
        }
        this.subtitleIndex = subtitleIndex
        this.subtitleStreamPos = subtitleStreamPos
        this.subtitleIsExternal = subtitleIsExternal
        this.subtitleCodec = subtitleCodec
        this.burnInSubtitles = burnInSubtitles
        this.subtitleUpstreamUrl = if (isBurnedSub) null else subtitleUpstreamUrl?.takeIf { it.isNotBlank() }
        this.subtitleText = if (isBurnedSub) null else subtitleText
        this.subtitleEnabled = !isBurnedSub && (this.subtitleIndex >= 0 || this.subtitleUpstreamUrl != null || this.subtitleText != null)
        this.artUpstreamUrl = artUpstreamUrl?.takeIf { it.isNotBlank() }
        this.allowTailscalePeers = allowTailscalePeers
        if (!title.isNullOrBlank()) {
            this.mediaTitle = title.trim()
        }
        this.contentType = probeContentType(upstreamUrl)
        val masked = upstreamUrl.replace(Regex("(?i)(api_key=)[^&]+"), "$1***")
        Log.i(TAG, "startOrUpdate upstream=$masked audioCodec=$audioCodec audioPos=$audioStreamPos startSec=${this.startSec}")
        recordLog("startOrUpdate upstream=$masked audioCodec=$audioCodec audioPos=$audioStreamPos")

        if (!isRunning || boundIp != lanIp) {
            stopServerSocketOnly()
            val bound = bindFirstFreePort(lanIp)
            if (!bound) {
                throw IOException("Failed to bind Go2TvHttpServer on $lanIp in ports $PORT_RANGE_START-$PORT_RANGE_END")
            }
        }

        tokenCounter++
        secret = randomHex(16)
        if (browserCode.isEmpty()) {
            browserCode = (100000 + random.nextInt(900000)).toString()
        }

        val ip = boundIp ?: lanIp
        val port = boundPort
        val portSuffix = if (port == 80) "" else ":$port"
        val ext = extensionForType(contentType)
        val mediaUrl = "http://$ip$portSuffix/$secret/media$ext?t=$tokenCounter"
        val vttUrl = if (this.subtitleUpstreamUrl != null || this.subtitleText != null) {
            "http://$ip$portSuffix/$secret/sub.vtt?t=$tokenCounter"
        } else null
        val srtUrl = if (this.subtitleUpstreamUrl != null || this.subtitleText != null) {
            "http://$ip$portSuffix/$secret/sub.srt?t=$tokenCounter"
        } else null
        val artUrl = if (this.artUpstreamUrl != null) {
            "http://$ip$portSuffix/$secret/art.jpg"
        } else null
        val browserUrl = "http://$ip$portSuffix"

        recordLog("Ready: $mediaUrl (browser=$browserUrl, type=$contentType)")

        if (wsClients.isNotEmpty()) {
            sendBrowserCommand(
                cmd = "load",
                url = mediaUrl,
                title = mediaTitle,
                subtitleUrl = vttUrl,
            )
        }

        return mapOf(
            "mediaUrl" to mediaUrl,
            "vttUrl" to vttUrl,
            "srtUrl" to srtUrl,
            "artUrl" to artUrl,
            "browserUrl" to browserUrl,
            "browserCode" to browserCode,
            "contentType" to contentType,
            "boundIp" to ip,
            "boundPort" to port,
        )
    }

    private fun bindFirstFreePort(lanIp: String): Boolean {
        val anyAddr = runCatching { InetAddress.getByName("0.0.0.0") }.getOrNull()
        val candidatePorts = listOf(80) + (PORT_RANGE_START..PORT_RANGE_END).toList()
        for (port in candidatePorts) {
            try {
                val ss = ServerSocket()
                ss.reuseAddress = true
                if (anyAddr != null) {
                    ss.bind(InetSocketAddress(anyAddr, port), 50)
                } else {
                    ss.bind(InetSocketAddress(port), 50)
                }
                serverSocket = ss
                boundIp = lanIp
                boundPort = port
                running.set(true)
                Log.i(TAG, "Relay HTTP bound to 0.0.0.0:$port -> advertising $boundIp:$port")
                recordLog("Listening on 0.0.0.0:$port (advertising $boundIp:$port)")
                clientPool.execute { acceptLoop(ss) }
                return true
            } catch (_: Exception) {
                // Port 80 may fail with EACCES/BindException on older kernels; fall back to 3500..4499
            }
        }
        return false
    }

    private fun acceptLoop(ss: ServerSocket) {
        while (running.get() && !ss.isClosed) {
            try {
                val socket = ss.accept()
                clientPool.execute { handleConnection(socket) }
            } catch (e: IOException) {
                if (running.get()) {
                    recordLog("Accept error: ${e.message}")
                }
                break
            }
        }
    }

    private fun handleConnection(socket: Socket) {
        var upgradedToWs = false
        val rawRemote = socket.inetAddress?.hostAddress ?: ""
        val remoteIp = normalizeIp(rawRemote)
        try {
            socket.soTimeout = 30_000
            val input = BufferedInputStream(socket.getInputStream())
            val out = socket.getOutputStream()

            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(" ")
            if (parts.size < 2) {
                writeSimpleResponse(out, 400, "text/plain", "Bad Request".toByteArray())
                return
            }
            val method = parts[0].uppercase(Locale.US)
            val fullTarget = parts[1]
            val qIdx = fullTarget.indexOf('?')
            val rawPath = if (qIdx >= 0) fullTarget.substring(0, qIdx) else fullTarget
            val query = if (qIdx >= 0) fullTarget.substring(qIdx + 1) else ""

            val headers = mutableMapOf<String, String>()
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0) {
                    val key = line.substring(0, colon).trim().lowercase(Locale.US)
                    val value = line.substring(colon + 1).trim()
                    headers[key] = value
                }
            }

            if (remoteIp.isNotEmpty() && !isAllowedClient(remoteIp, allowTailscalePeers)) {
                val msg = "403 Forbidden: client IP $remoteIp rejected (LAN only)"
                recordLog("$method $rawPath from $remoteIp -> 403")
                writeSimpleResponse(out, 403, "text/plain; charset=utf-8", msg.toByteArray(StandardCharsets.UTF_8))
                return
            }

            val segments = rawPath.split('/').filter { it.isNotEmpty() }

            // 0. Root & /r/<code> LAN Browser Receiver (no 6-digit code gate)
            if ((method == "GET" || method == "HEAD") &&
                (segments.isEmpty() || (segments.size == 2 && segments[0] == "r"))
            ) {
                val hasStream = !upstreamUrl.isNullOrBlank() && secret.isNotEmpty()
                val html = if (hasStream) {
                    val isBurnedSub = upstreamUrl?.contains("SubtitleMethod=Encode", ignoreCase = true) == true
                    val hasSub = !isBurnedSub && (subtitleEnabled || subtitleUpstreamUrl != null || subtitleText != null)
                    val mediaPath = "/stream?v=$mediaVersion"
                    val subPath = if (hasSub) "/subtitles.vtt?v=$subtitleVersion" else ""
                    buildBrowserReceiverHtml(mediaTitle, browserCode, mediaPath, subPath)
                } else {
                    buildNoActiveCastHtml()
                }
                val bytes = html.toByteArray(StandardCharsets.UTF_8)
                recordLog("$method $rawPath from $remoteIp -> 200 (${bytes.size} bytes)")
                writeSimpleResponse(
                    out,
                    200,
                    "text/html; charset=utf-8",
                    bytes,
                    headOnly = method == "HEAD",
                    extraHeaders = mapOf("Cache-Control" to "no-store"),
                )
                return
            }

            // 1. Health check: GET /ping
            if ((method == "GET" || method == "HEAD") && segments.size == 1 && segments[0] == "ping") {
                val body = "pong".toByteArray(StandardCharsets.UTF_8)
                recordLog("$method /ping from $remoteIp -> 200")
                writeSimpleResponse(out, 200, "text/plain; charset=utf-8", body, headOnly = method == "HEAD")
                return
            }

            // 1.5 Favicon from uploaded custom logo (fallback 404)
            if ((method == "GET" || method == "HEAD") &&
                segments.size == 1 &&
                (segments[0] == "favicon.png" || segments[0] == "favicon.ico")
            ) {
                val logoFile = customLogoPath?.let { java.io.File(it) }?.takeIf { it.isFile }
                if (logoFile != null) {
                    val bytes = logoFile.readBytes()
                    val ext = logoFile.extension.lowercase()
                    val mime = when (ext) {
                        "jpg", "jpeg" -> "image/jpeg"
                        "webp" -> "image/webp"
                        else -> "image/png"
                    }
                    writeSimpleResponse(out, 200, mime, bytes, headOnly = method == "HEAD")
                } else {
                    writeSimpleResponse(out, 404, "text/plain", ByteArray(0), headOnly = method == "HEAD")
                }
                return
            }

            // 1a. Relative /stream and /subtitles.vtt (/subtitle.vtt) routes for minimal web player
            if ((method == "GET" || method == "HEAD") &&
                segments.size == 1 &&
                (segments[0] == "subtitles.vtt" || segments[0] == "subtitle.vtt")
            ) {
                serveSubtitles(out, true, method == "HEAD", remoteIp)
                return
            }
            if ((method == "GET" || method == "HEAD") && segments.size == 1 && segments[0] == "stream") {
                val upstream = upstreamUrl
                if (upstream.isNullOrBlank()) {
                    writeSimpleResponse(out, 404, "text/plain", "Not Found".toByteArray())
                    return
                }
                serveMediaOrRemux(
                    out = out,
                    method = method,
                    upstream = upstream,
                    rangeHeader = headers["range"],
                    remoteIp = remoteIp,
                    requestHostHeader = headers["host"],
                    isArt = false,
                )
                return
            }

            // 1b. SyncPlay & Seek Web Relay endpoints: GET /sync/state, POST /sync/action, POST /seek
            if (segments.size == 1 && segments[0] == "seek") {
                val corsHeaders = mapOf(
                    "Cache-Control" to "no-store",
                    "Access-Control-Allow-Origin" to "*",
                    "Access-Control-Allow-Methods" to "POST, OPTIONS",
                    "Access-Control-Allow-Headers" to "Content-Type",
                )
                if (method == "OPTIONS") {
                    writeSimpleResponse(out, 204, "text/plain", ByteArray(0), headOnly = true, extraHeaders = corsHeaders)
                    return
                }
                if (method == "POST") {
                    val contentLen = (headers["content-length"]?.trim()?.toIntOrNull() ?: 0).coerceIn(0, 4096)
                    val bodyBuf = ByteArray(contentLen)
                    var readTotal = 0
                    while (readTotal < contentLen) {
                        val n = input.read(bodyBuf, readTotal, contentLen - readTotal)
                        if (n <= 0) break
                        readTotal += n
                    }
                    val bodyStr = String(bodyBuf, 0, readTotal, StandardCharsets.UTF_8)
                    val posMatch = Regex("\"positionSec\"\\s*:\\s*([0-9]+(?:\\.[0-9]+)?)").find(bodyStr)
                    val targetSec = posMatch?.groupValues?.getOrNull(1)?.toDoubleOrNull() ?: syncPositionSec
                    setRelaySeek(targetSec)
                    onSyncAction?.invoke("""{"type":"seek","positionSec":$targetSec}""")
                    recordLog("POST /seek ($targetSec s) from $remoteIp -> 200 (mediaVer=$mediaVersion)")
                    val respJson = """{"ok":true,"mediaVersion":$mediaVersion,"startSec":$startSec}"""
                    writeSimpleResponse(
                        out,
                        200,
                        "application/json; charset=utf-8",
                        respJson.toByteArray(StandardCharsets.UTF_8),
                        extraHeaders = corsHeaders,
                    )
                    return
                }
            }

            if (segments.size == 2 && segments[0] == "sync" && (segments[1] == "state" || segments[1] == "action")) {
                val corsHeaders = mapOf(
                    "Cache-Control" to "no-store",
                    "Access-Control-Allow-Origin" to "*",
                    "Access-Control-Allow-Methods" to "GET, POST, OPTIONS",
                    "Access-Control-Allow-Headers" to "Content-Type",
                )
                if (method == "OPTIONS") {
                    writeSimpleResponse(out, 204, "text/plain", ByteArray(0), headOnly = true, extraHeaders = corsHeaders)
                    return
                }
                if (segments[1] == "state" && (method == "GET" || method == "HEAD")) {
                    val json = """{"playing":$syncPlaying,"positionSec":$syncPositionSec,"updatedAt":$syncUpdatedAt,"mediaVersion":$mediaVersion,"subtitleVersion":$subtitleVersion,"subtitleEnabled":$subtitleEnabled,"startSec":$startSec,"totalDurationSec":$totalDurationSec,"remuxing":${shouldRemuxAudio()}}"""
                    writeSimpleResponse(
                        out,
                        200,
                        "application/json; charset=utf-8",
                        json.toByteArray(StandardCharsets.UTF_8),
                        headOnly = method == "HEAD",
                        extraHeaders = corsHeaders,
                    )
                    return
                }
                if (segments[1] == "action" && method == "POST") {
                    val contentLen = (headers["content-length"]?.trim()?.toIntOrNull() ?: 0).coerceIn(0, 4096)
                    val bodyBuf = ByteArray(contentLen)
                    var readTotal = 0
                    while (readTotal < contentLen) {
                        val n = input.read(bodyBuf, readTotal, contentLen - readTotal)
                        if (n <= 0) break
                        readTotal += n
                    }
                    val bodyStr = String(bodyBuf, 0, readTotal, StandardCharsets.UTF_8)
                    val typeMatch = Regex("\"type\"\\s*:\\s*\"(play|pause|seek)\"").find(bodyStr)
                    val posMatch = Regex("\"positionSec\"\\s*:\\s*([0-9]+(?:\\.[0-9]+)?)").find(bodyStr)
                    val actionType = typeMatch?.groupValues?.getOrNull(1)
                    val posSec = posMatch?.groupValues?.getOrNull(1)?.toDoubleOrNull() ?: syncPositionSec
                    if (actionType != null) {
                        val playing = when (actionType) {
                            "play" -> true
                            "pause" -> false
                            else -> syncPlaying
                        }
                        updateSyncState(playing, posSec)
                        onSyncAction?.invoke("""{"type":"$actionType","positionSec":$posSec}""")
                        recordLog("POST /sync/action ($actionType @ $posSec) from $remoteIp -> 200")
                    }
                    writeSimpleResponse(
                        out,
                        200,
                        "application/json; charset=utf-8",
                        """{"ok":true}""".toByteArray(StandardCharsets.UTF_8),
                        extraHeaders = corsHeaders,
                    )
                    return
                }
            }

            // 2. WebSocket remote sync: GET /ws
            if (segments.size == 1 && segments[0] == "ws") {
                val codeParam = parseQueryParam(query, "code") ?: ""
                if (codeParam.isNotEmpty() && browserCode.isNotEmpty() && codeParam != browserCode) {
                    recordLog("$method /ws from $remoteIp -> 403 (bad code)")
                    writeSimpleResponse(out, 403, "text/plain", "Forbidden".toByteArray())
                    return
                }
                val wsKey = headers["sec-websocket-key"]
                if (wsKey.isNullOrBlank()) {
                    writeSimpleResponse(out, 400, "text/plain", "Bad WebSocket Upgrade".toByteArray())
                    return
                }
                val accept = Base64.getEncoder().encodeToString(
                    MessageDigest.getInstance("SHA-1")
                        .digest((wsKey.trim() + WS_MAGIC_GUID).toByteArray(StandardCharsets.US_ASCII))
                )
                val handshake = "HTTP/1.1 101 Switching Protocols\r\n" +
                    "Upgrade: websocket\r\n" +
                    "Connection: Upgrade\r\n" +
                    "Sec-WebSocket-Accept: $accept\r\n\r\n"
                out.write(handshake.toByteArray(StandardCharsets.US_ASCII))
                out.flush()
                upgradedToWs = true
                socket.soTimeout = 0
                val client = WsClient(socket, out)
                wsClients.add(client)
                recordLog("WebSocket connected from $remoteIp (clients=${wsClients.size})")
                onBrowserConnectedChanged?.invoke(true)
                readWebSocketLoop(input, client)
                return
            }

            // 4. Secret-gated media / subtitle / art routes
            if (secret.isEmpty() || segments.isEmpty() || segments[0] != secret) {
                recordLog("$method $rawPath from $remoteIp -> 404")
                writeSimpleResponse(out, 404, "text/plain", "Not Found".toByteArray())
                return
            }

            if (method == "OPTIONS") {
                val resp = "HTTP/1.1 204 No Content\r\n" +
                    "Access-Control-Allow-Origin: *\r\n" +
                    "Access-Control-Allow-Methods: GET, HEAD\r\n" +
                    "Access-Control-Allow-Headers: *, Range\r\n" +
                    "Content-Length: 0\r\n" +
                    "Connection: close\r\n\r\n"
                out.write(resp.toByteArray(StandardCharsets.US_ASCII))
                out.flush()
                return
            }

            if (method != "GET" && method != "HEAD") {
                writeSimpleResponse(out, 405, "text/plain", "Method Not Allowed".toByteArray())
                return
            }

            val subRoute = segments.size == 2 && (segments[1] == "sub.srt" || segments[1] == "sub.vtt")
            val asVtt = subRoute && segments[1] == "sub.vtt"
            val isArt = segments.size == 2 && segments[1] == "art.jpg"

            if (subRoute) {
                serveSubtitles(out, asVtt, method == "HEAD", remoteIp)
                return
            }

            val upstream = if (isArt) artUpstreamUrl else upstreamUrl
            if (upstream.isNullOrBlank()) {
                writeSimpleResponse(out, 404, "text/plain", "Not Found".toByteArray())
                return
            }

            serveMediaOrRemux(
                out = out,
                method = method,
                upstream = upstream,
                rangeHeader = headers["range"],
                isArt = isArt,
                remoteIp = remoteIp,
                requestHostHeader = headers["host"],
            )
        } catch (e: Exception) {
            if (!upgradedToWs) {
                recordLog("Handler error from $remoteIp: ${e.message}")
                runCatching {
                    val err = "Internal error: ${e.message}".toByteArray(StandardCharsets.UTF_8)
                    writeSimpleResponse(socket.getOutputStream(), 500, "text/plain; charset=utf-8", err)
                }
            }
        } finally {
            if (!upgradedToWs) {
                runCatching { socket.close() }
            }
        }
    }

    private fun readWebSocketLoop(input: InputStream, client: WsClient) {
        try {
            while (running.get() && !client.socket.isClosed) {
                val b0 = input.read()
                if (b0 < 0) break
                val b1 = input.read()
                if (b1 < 0) break
                val opcode = b0 and 0x0F
                val masked = (b1 and 0x80) != 0
                var len = (b1 and 0x7F).toLong()
                if (len == 126L) {
                    len = (((input.read() and 0xFF) shl 8) or (input.read() and 0xFF)).toLong()
                } else if (len == 127L) {
                    len = 0L
                    for (i in 0 until 8) {
                        len = (len shl 8) or (input.read().toLong() and 0xFFL)
                    }
                }
                val mask = if (masked) ByteArray(4).also { readFully(input, it) } else null
                if (len > 1024 * 1024) break
                val payload = ByteArray(len.toInt())
                readFully(input, payload)
                if (mask != null) {
                    for (i in payload.indices) {
                        payload[i] = (payload[i].toInt() xor mask[i % 4].toInt()).toByte()
                    }
                }
                when (opcode) {
                    0x8 -> break // Close
                    0x9 -> { // Ping -> Pong
                        client.out.write(0x8A)
                        client.out.write(payload.size.coerceAtMost(125))
                        if (payload.isNotEmpty()) client.out.write(payload, 0, payload.size.coerceAtMost(125))
                        client.out.flush()
                    }
                    0x1 -> { // Text frame
                        val text = String(payload, StandardCharsets.UTF_8)
                        onBrowserState?.invoke(text)
                    }
                }
            }
        } catch (_: Exception) {
        } finally {
            wsClients.remove(client)
            runCatching { client.socket.close() }
            recordLog("WebSocket disconnected (clients=${wsClients.size})")
            onBrowserConnectedChanged?.invoke(wsClients.isNotEmpty())
        }
    }

    fun sendBrowserCommand(
        cmd: String,
        value: Double? = null,
        url: String? = null,
        title: String? = null,
        subtitleUrl: String? = null,
    ) {
        val sb = StringBuilder("{\"cmd\":\"")
            .append(escapeJson(cmd)).append('"')
        if (value != null) sb.append(",\"value\":").append(value)
        if (url != null) sb.append(",\"url\":\"").append(escapeJson(url)).append('"')
        if (title != null) sb.append(",\"title\":\"").append(escapeJson(title)).append('"')
        if (subtitleUrl != null) sb.append(",\"subtitleUrl\":\"").append(escapeJson(subtitleUrl)).append('"')
        sb.append('}')
        val json = sb.toString()
        for (client in wsClients) {
            try {
                client.sendText(json)
            } catch (_: Exception) {
                wsClients.remove(client)
                runCatching { client.socket.close() }
            }
        }
    }

    private fun serveSubtitles(out: OutputStream, asVtt: Boolean, headOnly: Boolean, remoteIp: String) {
        val ctx = contextProvider?.invoke()
        val cachedExt = if (subtitleIsExternal) cachedExternalSubFile else null
        val raw = subtitleText ?: run {
            if (cachedExt != null && cachedExt.isFile && cachedExt.length() > 0) {
                cachedExt.readText(StandardCharsets.UTF_8)
            } else {
                val subUrl = subtitleUpstreamUrl
                if (!subUrl.isNullOrBlank()) {
                    val maskedSub = subUrl.replace(Regex("(?i)(api_key=)[^&]+"), "$1***")
                    val conn = (URL(subUrl).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 10_000
                        readTimeout = 15_000
                    }
                    try {
                        val status = conn.responseCode
                        val stream = if (status in 200..299) conn.inputStream else conn.errorStream
                        val text = stream?.bufferedReader(StandardCharsets.UTF_8)?.readText() ?: ""
                        val preview = text.replace("\r\n", "\n").split('\n').take(2).joinToString(" | ")
                        Log.i(TAG, "Upstream subtitle $maskedSub -> HTTP $status (${text.length} chars) [$preview]")
                        recordLog("Upstream subtitle HTTP $status (${text.length} chars) $maskedSub")
                        if (status !in 200..299 || text.isBlank()) {
                            writeSimpleResponse(out, 502, "text/plain", "Upstream subtitle error HTTP $status".toByteArray())
                            return
                        }
                        text
                    } finally {
                        conn.disconnect()
                    }
                } else if (subtitleIndex >= 0 && !subtitleIsExternal && !isImageSubtitleCodec(subtitleCodec) && ctx != null && !upstreamUrl.isNullOrBlank()) {
                    val existingEmb = cachedEmbeddedVttFile
                    if (existingEmb != null && existingEmb.isFile && existingEmb.length() > 0) {
                        existingEmb.readText(StandardCharsets.UTF_8)
                    } else {
                        val outVtt = java.io.File(ctx.cacheDir, "active_embedded_sub.vtt")
                        val cmd = arrayOf("-y", "-i", upstreamUrl!!, "-map", "0:s:$subtitleStreamPos", "-c:s", "webvtt", outVtt.absolutePath)
                        val sess = FFmpegKit.executeWithArguments(cmd)
                        if (ReturnCode.isSuccess(sess.returnCode) && outVtt.isFile && outVtt.length() > 0) {
                            cachedEmbeddedVttFile = outVtt
                            outVtt.readText(StandardCharsets.UTF_8)
                        } else {
                            recordLog("Embedded subtitle extraction failed (rc=${sess.returnCode})")
                            writeSimpleResponse(out, 404, "text/plain", "Not Found".toByteArray())
                            return
                        }
                    }
                } else {
                    recordLog("Subtitle 404 for $remoteIp (no subtitle source)")
                    writeSimpleResponse(out, 404, "text/plain", "Not Found".toByteArray())
                    return
                }
            }
        }
        val sanitized = sanitizeSubtitleMarkup(raw)
        var outText = if (asVtt) srtToVtt(sanitized) else sanitized
        if (asVtt && shouldRemuxAudio() && startSec > 0.5) {
            outText = shiftVttTimestamps(outText, startSec)
        }
        val bytes = outText.toByteArray(StandardCharsets.UTF_8)
        val ctype = if (asVtt) "text/vtt; charset=utf-8" else "text/srt; charset=utf-8"
        val first2 = outText.split('\n').take(2).joinToString(" | ")
        Log.i(TAG, "Serving /subtitles.vtt ($ctype, ${bytes.size} bytes, offset=$startSec) [$first2]")
        recordLog("Subtitle (${if (asVtt) "vtt" else "srt"}) served to $remoteIp (${bytes.size} bytes, offset=${String.format(Locale.US, "%.1f", startSec)}s)")
        writeSimpleResponse(
            out = out,
            status = 200,
            contentType = ctype,
            body = bytes,
            headOnly = headOnly,
            extraHeaders = mapOf(
                "Access-Control-Allow-Origin" to "*",
                "Cache-Control" to "no-store",
                "transferMode.dlna.org" to "Streaming",
            ),
        )
    }

    private fun serveMediaOrRemux(
        out: OutputStream,
        method: String,
        upstream: String,
        rangeHeader: String?,
        isArt: Boolean,
        remoteIp: String,
        requestHostHeader: String?,
    ) {
        if (isArt || !shouldRemuxAudio()) {
            if (!isArt) {
                recordLog("Serving direct proxy for $remoteIp (audioCodec=${audioCodec ?: "unknown"})")
            }
            proxyUpstream(
                out = out,
                method = method,
                upstream = upstream,
                rangeHeader = rangeHeader,
                isArt = isArt,
                remoteIp = remoteIp,
                requestHostHeader = requestHostHeader,
            )
            return
        }

        if (method == "HEAD") {
            val sb = StringBuilder("HTTP/1.1 200 OK\r\n")
                .append("Access-Control-Allow-Origin: *\r\n")
                .append("Content-Type: video/mp4\r\n")
                .append("Accept-Ranges: none\r\n")
                .append("contentFeatures.dlna.org: DLNA.ORG_OP=00;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n")
                .append("transferMode.dlna.org: Streaming\r\n")
            if (subtitleUpstreamUrl != null || subtitleText != null) {
                val host = requestHostHeader ?: "$boundIp:$boundPort"
                sb.append("CaptionInfo.sec: http://$host/$secret/sub.srt\r\n")
            }
            sb.append("Connection: close\r\n\r\n")
            out.write(sb.toString().toByteArray(StandardCharsets.US_ASCII))
            out.flush()
            recordLog("HEAD remux metadata for $remoteIp -> 200 (audioCodec=$audioCodec)")
            return
        }

        val ctx = contextProvider?.invoke()
        if (ctx == null) {
            proxyUpstream(out, method, upstream, rangeHeader, isArt, remoteIp, requestHostHeader)
            return
        }

        val pipePath: String
        val seekSec: Double
        val args = mutableListOf<String>()
        val latch = CountDownLatch(1)
        var session: FFmpegSession? = null

        synchronized(remuxStartLock) {
            cancelActiveFfmpeg(waitMs = 1500L)
            pipePath = FFmpegKitConfig.registerNewFFmpegPipe(ctx)
            seekSec = startSec

            val isImgSub = isImageSubtitleCodec(subtitleCodec)
            val extSubUrl = subtitleUpstreamUrl
            val localSubFile = if (subtitleIndex >= 0 && subtitleIsExternal && !extSubUrl.isNullOrBlank()) {
                prepareExternalSubtitleFile(ctx, extSubUrl)
            } else {
                null
            }
            val hasActiveSub = subtitleIndex >= 0 && (!subtitleIsExternal || localSubFile != null)
            val useBurnIn = hasActiveSub && (burnInSubtitles || isImgSub)

            args.addAll(listOf("-nostats", "-threads", "2", "-fflags", "+genpts"))
            if (seekSec > 0.5) {
                args.add("-ss")
                args.add(String.format(Locale.US, "%.2f", seekSec))
            }
            args.addAll(
                listOf(
                    "-reconnect", "1",
                    "-reconnect_streamed", "1",
                    "-reconnect_delay_max", "5",
                    "-i", upstream,
                ),
            )
            if (hasActiveSub && subtitleIsExternal && localSubFile != null) {
                if (seekSec > 0.5) {
                    args.add("-ss")
                    args.add(String.format(Locale.US, "%.2f", seekSec))
                }
                args.addAll(listOf("-i", localSubFile.absolutePath))
            }

            val aPos = (audioStreamPos ?: 0).coerceAtLeast(0)
            val sPos = subtitleStreamPos.coerceAtLeast(0)

            if (useBurnIn) {
                // Mode B — Burn-In
                if (isImgSub && !subtitleIsExternal) {
                    args.addAll(
                        listOf(
                            "-filter_complex", "[0:v:0][0:s:$sPos]overlay[v]",
                            "-map", "[v]",
                            "-map", "0:a:$aPos?",
                        ),
                    )
                } else {
                    val subSrc = if (subtitleIsExternal && localSubFile != null) {
                        localSubFile.absolutePath.replace("\\", "\\\\").replace("'", "\\'").replace(":", "\\:")
                    } else {
                        val esc = upstream.replace("\\", "\\\\").replace("'", "\\'").replace(":", "\\:")
                        "$esc:si=$sPos"
                    }
                    args.addAll(
                        listOf(
                            "-map", "0:v:0",
                            "-map", "0:a:$aPos?",
                            "-vf", "subtitles='$subSrc'",
                        ),
                    )
                }
                args.addAll(
                    listOf(
                        "-c:v", "libx264",
                        "-preset", "ultrafast",
                        "-crf", "24",
                        "-pix_fmt", "yuv420p",
                    ),
                )
            } else if (hasActiveSub) {
                // Mode A — Soft-Mux (-c:v copy + -c:s mov_text)
                args.addAll(listOf("-map", "0:v:0", "-map", "0:a:$aPos?"))
                if (subtitleIsExternal && localSubFile != null) {
                    args.addAll(listOf("-map", "1:0"))
                } else {
                    args.addAll(listOf("-map", "0:s:$sPos?"))
                }
                args.addAll(listOf("-c:v", "copy", "-c:s", "mov_text"))
            } else {
                // Mode C — Subtitles Off
                args.addAll(listOf("-map", "0:v:0", "-map", "0:a:$aPos?", "-c:v", "copy"))
            }

            args.addAll(
                listOf(
                    "-c:a", "aac",
                    "-ac", "2",
                    "-b:a", "192k",
                    "-ar", "48000",
                    "-af", "aresample=async=1:first_pts=0",
                    "-avoid_negative_ts", "make_zero",
                    "-max_muxing_queue_size", "1024",
                    "-threads", "2",
                    "-f", "mp4",
                    "-movflags", "frag_keyframe+empty_moov+default_base_moof",
                    "-y",
                    pipePath,
                ),
            )

            val maskedCmd = args.joinToString(" ") { arg ->
                arg.replace(Regex("(?i)(api_key=)[^&\\s]+"), "$1***")
            }
            Log.i(TAG, "Starting on-device AAC remux for $remoteIp (audioCodec=$audioCodec): ffmpeg $maskedCmd")
            recordLog("On-device AAC remux (codec=${audioCodec ?: "unknown"}, ss=${String.format(Locale.US, "%.1f", seekSec)}): $maskedCmd")

            val sb = StringBuilder("HTTP/1.1 200 OK\r\n")
                .append("Access-Control-Allow-Origin: *\r\n")
                .append("Content-Type: video/mp4\r\n")
                .append("Accept-Ranges: none\r\n")
                .append("contentFeatures.dlna.org: DLNA.ORG_OP=00;DLNA.ORG_FLAGS=01700000000000000000000000000000\r\n")
                .append("transferMode.dlna.org: Streaming\r\n")
            if (subtitleUpstreamUrl != null || subtitleText != null) {
                val host = requestHostHeader ?: "$boundIp:$boundPort"
                sb.append("CaptionInfo.sec: http://$host/$secret/sub.srt\r\n")
            }
            sb.append("Connection: close\r\n\r\n")
            out.write(sb.toString().toByteArray(StandardCharsets.US_ASCII))
            out.flush()

            session = FFmpegKit.executeWithArgumentsAsync(
                args.toTypedArray(),
                { completed ->
                    synchronized(ffmpegLock) {
                        if (activeFfmpegSession?.sessionId == completed.sessionId) {
                            activeFfmpegSession = null
                            activeSessionLatch = null
                        }
                    }
                    latch.countDown()
                    val rc = completed.returnCode
                    if (ReturnCode.isSuccess(rc)) {
                        Log.i(TAG, "FFmpeg remux #${completed.sessionId} completed cleanly")
                    } else if (ReturnCode.isCancel(rc)) {
                        Log.i(TAG, "FFmpeg remux #${completed.sessionId} cancelled")
                    } else {
                        Log.w(TAG, "FFmpeg remux #${completed.sessionId} exited with rc=$rc")
                        recordLog("FFmpeg remux #${completed.sessionId} exited with rc=$rc")
                    }
                },
                { log ->
                    if (log.level.value <= Level.AV_LOG_WARNING.value) {
                        val msg = log.message?.trim() ?: ""
                        if (msg.isNotEmpty()) {
                            Log.w(TAG, "ffmpeg: $msg")
                            recordLog("ffmpeg: $msg")
                        }
                    }
                },
                null,
            )
            synchronized(ffmpegLock) {
                activeFfmpegSession = session
                activeSessionLatch = latch
                activePipePath = pipePath
                activeClientOut = out
            }
        }

        var pipeIn: FileInputStream? = null
        try {
            pipeIn = FileInputStream(pipePath)
            synchronized(ffmpegLock) {
                if (activeFfmpegSession?.sessionId == session?.sessionId) {
                    activePipeIn = pipeIn
                }
            }
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = pipeIn.read(buf)
                if (n <= 0) break
                out.write(buf, 0, n)
            }
            out.flush()
        } catch (_: IOException) {
            // Client disconnected or seek/track switch cancelled the pipe.
        } finally {
            runCatching { pipeIn?.close() }
            val s = session
            if (s != null) {
                synchronized(ffmpegLock) {
                    if (activeFfmpegSession?.sessionId == s.sessionId) {
                        activeFfmpegSession = null
                        activeSessionLatch = null
                        activePipeIn = null
                        activePipePath = null
                        activeClientOut = null
                    }
                }
                runCatching { FFmpegKit.cancel(s.sessionId) }
            }
            runCatching { FFmpegKitConfig.closeFFmpegPipe(pipePath) }
        }
    }

    private fun proxyUpstream(
        out: OutputStream,
        method: String,
        upstream: String,
        rangeHeader: String?,
        isArt: Boolean,
        remoteIp: String,
        requestHostHeader: String?,
    ) {
        val conn = (URL(upstream).openConnection() as HttpURLConnection).apply {
            requestMethod = method
            connectTimeout = 15_000
            readTimeout = 30_000
            instanceFollowRedirects = true
            if (!rangeHeader.isNullOrBlank()) {
                setRequestProperty("Range", rangeHeader)
            }
        }
        try {
            val code = conn.responseCode
            val statusMsg = conn.responseMessage ?: "OK"
            val respType = conn.contentType ?: contentType
            val contentLength = conn.contentLengthLong
            val contentRange = conn.getHeaderField("Content-Range")
            val acceptRanges = conn.getHeaderField("Accept-Ranges") ?: "bytes"

            val sb = StringBuilder("HTTP/1.1 $code $statusMsg\r\n")
                .append("Access-Control-Allow-Origin: *\r\n")
                .append("Content-Type: $respType\r\n")
            if (contentLength >= 0) sb.append("Content-Length: $contentLength\r\n")
            if (!contentRange.isNullOrBlank()) sb.append("Content-Range: $contentRange\r\n")
            if (!isArt) {
                sb.append("Accept-Ranges: $acceptRanges\r\n")
                sb.append("contentFeatures.dlna.org: $DLNA_CONTENT_FEATURES\r\n")
                sb.append("transferMode.dlna.org: Streaming\r\n")
                if (subtitleUpstreamUrl != null || subtitleText != null) {
                    val host = requestHostHeader ?: "$boundIp:$boundPort"
                    sb.append("CaptionInfo.sec: http://$host/$secret/sub.srt\r\n")
                }
            }
            sb.append("Connection: close\r\n\r\n")
            out.write(sb.toString().toByteArray(StandardCharsets.US_ASCII))
            out.flush()

            recordLog("$method /$secret/media from $remoteIp -> $code (range=${rangeHeader ?: "-"})")

            if (method == "HEAD") return

            val stream = if (code >= 400) conn.errorStream else conn.inputStream
            if (stream != null) {
                val buf = ByteArray(64 * 1024)
                while (true) {
                    val read = stream.read(buf)
                    if (read <= 0) break
                    out.write(buf, 0, read)
                }
                out.flush()
            }
        } finally {
            conn.disconnect()
        }
    }

    private fun probeContentType(url: String): String {
        return try {
            val conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "HEAD"
                connectTimeout = 4_000
                readTimeout = 4_000
                instanceFollowRedirects = true
            }
            try {
                conn.contentType?.takeIf { it.isNotBlank() } ?: "video/mp4"
            } finally {
                conn.disconnect()
            }
        } catch (_: Exception) {
            "video/mp4"
        }
    }

    private fun writeSimpleResponse(
        out: OutputStream,
        status: Int,
        contentType: String,
        body: ByteArray,
        headOnly: Boolean = false,
        extraHeaders: Map<String, String> = emptyMap(),
    ) {
        val reason = when (status) {
            200 -> "OK"
            204 -> "No Content"
            400 -> "Bad Request"
            403 -> "Forbidden"
            404 -> "Not Found"
            405 -> "Method Not Allowed"
            else -> "Internal Server Error"
        }
        val sb = StringBuilder("HTTP/1.1 $status $reason\r\n")
            .append("Content-Type: $contentType\r\n")
            .append("Content-Length: ${body.size}\r\n")
            .append("Access-Control-Allow-Origin: *\r\n")
        for ((k, v) in extraHeaders) {
            sb.append("$k: $v\r\n")
        }
        sb.append("Connection: close\r\n\r\n")
        out.write(sb.toString().toByteArray(StandardCharsets.US_ASCII))
        if (!headOnly && body.isNotEmpty()) {
            out.write(body)
        }
        out.flush()
    }

    @Synchronized
    fun stop() {
        cancelActiveFfmpeg()
        cleanupTempSubtitleFiles()
        upstreamUrl = null
        audioCodec = null
        audioStreamPos = null
        startSec = 0.0
        totalDurationSec = 0.0
        subtitleIndex = -1
        subtitleStreamPos = 0
        subtitleIsExternal = false
        subtitleCodec = null
        burnInSubtitles = false
        secret = ""
        browserCode = ""
        stopServerSocketOnly()
        recordLog("Go2TvHttpServer stopped")
    }

    private fun stopServerSocketOnly() {
        running.set(false)
        for (client in wsClients) {
            runCatching { client.socket.close() }
        }
        wsClients.clear()
        runCatching { serverSocket?.close() }
        serverSocket = null
    }

    private fun readLine(input: InputStream): String? {
        val baos = ByteArrayOutputStream()
        var prev = -1
        while (true) {
            val b = input.read()
            if (b == -1) return if (baos.size() == 0) null else baos.toString("UTF-8")
            if (b == '\n'.code) {
                val bytes = baos.toByteArray()
                val len = if (prev == '\r'.code && bytes.isNotEmpty()) bytes.size - 1 else bytes.size
                return String(bytes, 0, len, StandardCharsets.UTF_8)
            }
            baos.write(b)
            prev = b
        }
    }

    private fun readFully(input: InputStream, buf: ByteArray) {
        var offset = 0
        while (offset < buf.size) {
            val r = input.read(buf, offset, buf.size - offset)
            if (r < 0) throw EOFException("Unexpected EOF")
            offset += r
        }
    }

    private fun parseQueryParam(query: String, key: String): String? {
        if (query.isEmpty()) return null
        for (pair in query.split('&')) {
            val idx = pair.indexOf('=')
            val k = if (idx >= 0) pair.substring(0, idx) else pair
            if (k == key) {
                val v = if (idx >= 0) pair.substring(idx + 1) else ""
                return URLDecoder.decode(v, "UTF-8")
            }
        }
        return null
    }

    private fun randomHex(bytesLen: Int): String {
        val bytes = ByteArray(bytesLen)
        random.nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it) }
    }

    private fun normalizeIp(ip: String): String {
        val trimmed = ip.trim()
        return if (trimmed.lowercase(Locale.US).startsWith("::ffff:")) {
            trimmed.substring(7)
        } else {
            trimmed
        }
    }

    private fun isTailscaleIp(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        return first == 100 && second in 64..127
    }

    private fun isAllowedClient(ip: String, allowTailscale: Boolean): Boolean {
        if (ip == "127.0.0.1" || ip == "::1") return true
        if (isTailscaleIp(ip)) return allowTailscale
        if (ip.startsWith("192.168.") || ip.startsWith("10.") || ip.startsWith("169.254.")) return true
        val parts = ip.split('.')
        if (parts.size == 4 && parts[0] == "172") {
            val second = parts[1].toIntOrNull() ?: return false
            if (second in 16..31) return true
        }
        return false
    }

    private fun sanitizeSubtitleMarkup(srt: String): String {
        return srt
            .replace(Regex("""\{\\[^}]*\}"""), "")
            .replace(Regex("""</?(?![ibu]>)[a-zA-Z][^>]*>""", RegexOption.IGNORE_CASE), "")
    }

    private fun srtToVtt(srt: String): String {
        val cleaned = srt.replace("\r\n", "\n").replace("\uFEFF", "").trimStart()
        if (cleaned.startsWith("WEBVTT")) {
            return cleaned
        }
        val timeRegex = Regex("""(\d{1,2}:\d{2}:\d{2}),(\d{3})""")
        val lines = cleaned.split('\n')
        val body = lines.joinToString("\n") { line ->
            if (line.contains("-->")) line.replace(timeRegex, "$1.$2") else line
        }
        return "WEBVTT\n\n$body"
    }

    private fun parseVttSeconds(ts: String): Double {
        val parts = ts.trim().split(':')
        return when (parts.size) {
            3 -> (parts[0].toDoubleOrNull() ?: 0.0) * 3600.0 +
                (parts[1].toDoubleOrNull() ?: 0.0) * 60.0 +
                (parts[2].toDoubleOrNull() ?: 0.0)
            2 -> (parts[0].toDoubleOrNull() ?: 0.0) * 60.0 +
                (parts[1].toDoubleOrNull() ?: 0.0)
            else -> 0.0
        }
    }

    private fun formatVttSeconds(sec: Double): String {
        val clamped = if (sec < 0.0) 0.0 else sec
        val totalMs = (clamped * 1000.0).toLong()
        val h = totalMs / 3_600_000L
        val m = (totalMs % 3_600_000L) / 60_000L
        val s = (totalMs % 60_000L) / 1000L
        val ms = totalMs % 1000L
        return String.format(Locale.US, "%02d:%02d:%02d.%03d", h, m, s, ms)
    }

    private fun shiftVttTimestamps(vtt: String, offsetSec: Double): String {
        if (offsetSec <= 0.0) return vtt
        val cueTimeRegex = Regex("""((?:\d{1,2}:)?\d{2}:\d{2}\.\d{3})\s*-->\s*((?:\d{1,2}:)?\d{2}:\d{2}\.\d{3})(.*)""")
        val blocks = vtt.replace("\r\n", "\n").split(Regex("\n{2,}"))
        val out = mutableListOf<String>()
        for (block in blocks) {
            val trimmed = block.trim()
            if (trimmed.isEmpty()) continue
            if (trimmed.startsWith("WEBVTT") || trimmed.startsWith("NOTE") || trimmed.startsWith("STYLE")) {
                out.add(trimmed)
                continue
            }
            val lines = trimmed.split('\n').toMutableList()
            var timingIdx = -1
            var match: MatchResult? = null
            for (i in lines.indices) {
                val m = cueTimeRegex.find(lines[i])
                if (m != null) {
                    timingIdx = i
                    match = m
                    break
                }
            }
            if (timingIdx == -1 || match == null) {
                out.add(trimmed)
                continue
            }
            val start = parseVttSeconds(match.groupValues[1]) - offsetSec
            val end = parseVttSeconds(match.groupValues[2]) - offsetSec
            if (end <= 0.0) continue
            val rest = match.groupValues[3]
            lines[timingIdx] = "${formatVttSeconds(start)} --> ${formatVttSeconds(end)}$rest"
            out.add(lines.joinToString("\n"))
        }
        return if (out.isEmpty()) "WEBVTT\n\n" else "${out.joinToString("\n\n")}\n"
    }

    private fun extensionForType(type: String): String {
        val t = type.lowercase(Locale.US)
        return when {
            t.contains("matroska") -> ".mkv"
            t.contains("audio/mp4") || t.contains("m4a") || t.contains("audio/aac") -> ".m4a"
            t.contains("mp4") -> ".mp4"
            t.contains("webm") -> ".webm"
            t.contains("mpegurl") -> ".m3u8"
            t.contains("mp2t") -> ".ts"
            t.contains("avi") -> ".avi"
            t.contains("flac") -> ".flac"
            t.contains("audio/mpeg") || t.contains("mp3") -> ".mp3"
            t.contains("ogg") -> ".ogg"
            t.contains("wav") -> ".wav"
            else -> ".mp4"
        }
    }

    private fun escapeHtml(s: String): String = s
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
        .replace("'", "&#39;")

    private fun escapeJson(s: String): String = s
        .replace("\\", "\\\\")
        .replace("\"", "\\\"")
        .replace("\n", "\\n")
        .replace("\r", "\\r")

    private fun buildBrowserReceiverHtml(
        title: String,
        code: String,
        mediaPath: String,
        subPath: String,
    ): String {
        val safeTitle = escapeHtml(title)
        val safeCode = escapeHtml(code)
        val safeMedia = escapeHtml(mediaPath)
        val track = if (subPath.isNotEmpty()) {
            """<track id="sub-track" kind="subtitles" srclang="en" label="Subtitles" src="${escapeHtml(subPath)}" default>"""
        } else ""
        val safeHost = escapeHtml(mdnsHostLabel.ifBlank { "cracker" })
        return """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<link rel="icon" href="/favicon.png">
<title>$safeTitle — $safeHost.local</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
html,body{background:#000;color:#fff;font-family:system-ui,-apple-system,sans-serif;height:100%;overflow:hidden}
#wrap{display:flex;flex-direction:column;height:100%}
#bar{display:flex;align-items:center;gap:12px;padding:10px 14px;background:#0b0b0b;border-bottom:1px solid #222;font-size:13px}
#title{flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-weight:600}
#status{font-size:12px;color:#9ca3af}
#status.ok{color:#4ade80}
#code{font-family:monospace;background:#1a1a1a;padding:3px 7px;border-radius:6px;border:1px solid #333}
button{background:#1f1f1f;color:#fff;border:1px solid #333;border-radius:6px;padding:5px 10px;font-size:12px;cursor:pointer}
button:hover{background:#2d2d2d}
#stage{position:relative;flex:1;min-height:0;display:flex;background:#000}
video{width:100%;height:100%;background:#000;outline:none;min-height:0}
video::cue{background:rgba(0,0,0,0.72);color:#ffffff;font-size:1.05em;line-height:1.4}
#subtitle-overlay{position:absolute;left:6%;right:6%;bottom:11%;text-align:center;pointer-events:none;z-index:15;font-size:clamp(16px,2.2vw,28px);line-height:1.38;font-weight:600;color:#fff;text-shadow:0 2px 6px rgba(0,0,0,0.95);white-space:pre-line}
#subtitle-overlay span{display:inline-block;background:rgba(0,0,0,0.72);padding:4px 10px;border-radius:6px}
#seek-bar{display:flex;align-items:center;gap:10px;padding:8px 14px;background:#0b0b0b;border-top:1px solid #222;font-size:12px;font-variant-numeric:tabular-nums}
#seek-bar.hidden{display:none}
#seek{flex:1;accent-color:#f59e0b;cursor:pointer}
#time-label{color:#d1d5db;min-width:110px;text-align:right}
#unlock-overlay{position:absolute;inset:0;display:none;align-items:center;justify-content:center;background:rgba(0,0,0,0.78);z-index:20}
#unlock-overlay.show{display:flex}
#unlock{background:#f59e0b;color:#111;border:3px solid transparent;border-radius:14px;padding:16px 28px;font-size:18px;font-weight:700;cursor:pointer;box-shadow:0 12px 32px rgba(0,0,0,0.6)}
#unlock:focus,#unlock:hover{outline:none;border-color:#fff;transform:scale(1.03)}
</style>
</head>
<body>
<div id="wrap">
  <div id="bar">
    <span id="title">$safeTitle</span>
    <span id="code">Code: $safeCode</span>
    <span id="status">Connecting...</span>
    <button id="fs" type="button">Fullscreen</button>
  </div>
  <div id="stage">
    <video id="v" controls autoplay playsinline preload="metadata" crossorigin="anonymous" src="$safeMedia">$track</video>
    <div id="subtitle-overlay" aria-live="polite"></div>
    <div id="unlock-overlay" role="dialog" aria-label="Unlock Playback">
      <button id="unlock" type="button" tabindex="0">Press OK to Start Playback</button>
    </div>
  </div>
  <div id="seek-bar" class="${if (totalDurationSec > 0.0) "" else "hidden"}">
    <input id="seek" type="range" min="0" max="1000" value="0" aria-label="Seek">
    <span id="time-label">00:00 / 00:00</span>
  </div>
</div>
<script>
window.MEDIA_DURATION_SEC=$totalDurationSec;
window.STREAM_OFFSET_SEC=$startSec;
(function(){
  const v=document.getElementById('v'),t=document.getElementById('title'),s=document.getElementById('status'),f=document.getElementById('fs'),uWrap=document.getElementById('unlock-overlay'),uBtn=document.getElementById('unlock'),subOverlay=document.getElementById('subtitle-overlay'),seekBar=document.getElementById('seek-bar'),seekEl=document.getElementById('seek'),timeLbl=document.getElementById('time-label'),code='$safeCode';
  v.muted=false;v.playsInline=true;
  let ws=null,rt=null,buf=false,isApplyingRemoteSync=false,isScrubbing=false,lastSyncAt=0,lastMediaVer=$mediaVersion,lastSubVer=$subtitleVersion,syncUnlockTimer=null;
  function fmtTime(sec){
    if(!Number.isFinite(sec)||sec<0)sec=0;
    const tot=Math.floor(sec),h=Math.floor(tot/3600),m=Math.floor((tot%3600)/60),sc=tot%60;
    const pad=function(n){return n<10?'0'+n:''+n;};
    return h>0?(h+':'+pad(m)+':'+pad(sc)):(pad(m)+':'+pad(sc));
  }
  function absPos(){return (window.STREAM_OFFSET_SEC||0)+(Number.isFinite(v.currentTime)?v.currentTime:0);}
  function effDur(){return (window.MEDIA_DURATION_SEC>0)?window.MEDIA_DURATION_SEC:(Number.isFinite(v.duration)?v.duration:0);}
  function updateTimeline(){
    const dur=effDur(),pos=Math.min(dur>0?dur:1e9,absPos());
    if(dur>0){
      seekBar.classList.remove('hidden');
      if(!isScrubbing)seekEl.value=Math.round((pos/dur)*1000);
      timeLbl.textContent=fmtTime(pos)+' / '+fmtTime(dur);
    }else{
      timeLbl.textContent=fmtTime(pos)+' / --:--';
    }
  }
  function renderSubOverlay(){
    if(!subOverlay)return;
    const tr=document.getElementById('sub-track')||document.getElementById('sub');
    const track=tr&&tr.track?tr.track:(v.textTracks&&v.textTracks.length>0?v.textTracks[v.textTracks.length-1]:null);
    if(!track||track.mode==='disabled'||!track.activeCues||track.activeCues.length===0){
      subOverlay.innerHTML='';
      return;
    }
    const lines=[];
    for(let i=0;i<track.activeCues.length;i++){
      const txt=(track.activeCues[i].text||'').replace(/<[^>]+>/g,'').trim();
      if(txt)lines.push(txt);
    }
    if(lines.length===0){subOverlay.innerHTML='';return;}
    subOverlay.innerHTML='';
    const sp=document.createElement('span');
    sp.textContent=lines.join('\n');
    subOverlay.appendChild(sp);
  }
  function forceSubShowing(){
    const tr=document.getElementById('sub-track')||document.getElementById('sub');
    if(tr&&tr.track){
      tr.track.mode='showing';
      tr.track.oncuechange=renderSubOverlay;
    }
    if(v.textTracks&&v.textTracks.length>0){
      for(let i=0;i<v.textTracks.length;i++){
        const isLast=(i===v.textTracks.length-1);
        v.textTracks[i].mode=isLast?'showing':'disabled';
        if(isLast)v.textTracks[i].oncuechange=renderSubOverlay;
      }
    }
    renderSubOverlay();
  }
  v.addEventListener('loadedmetadata',forceSubShowing);
  v.addEventListener('load',forceSubShowing);
  const initTr=document.getElementById('sub-track');
  if(initTr){initTr.addEventListener('load',forceSubShowing);forceSubShowing();}
  seekEl.addEventListener('input',function(){
    isScrubbing=true;
    const dur=effDur();
    if(dur>0){
      const preview=(Number(seekEl.value)/1000)*dur;
      timeLbl.textContent=fmtTime(preview)+' / '+fmtTime(dur);
    }
  });
  seekEl.addEventListener('change',function(){
    isScrubbing=false;
    const dur=effDur();
    if(dur<=0)return;
    const target=(Number(seekEl.value)/1000)*dur;
    fetch('/seek',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({positionSec:target})}).then(function(){pollSyncState();}).catch(function(){});
  });
  function showUnlock(){uWrap.classList.add('show');try{uBtn.focus();}catch(_){}}
  function hideUnlock(){uWrap.classList.remove('show');}
  function safePlay(){
    v.muted=false;
    const p=v.play();
    if(p&&typeof p.then==='function'){
      p.then(function(){hideUnlock();}).catch(function(err){
        if(err&&err.name==='NotAllowedError'){showUnlock();}
      });
    }
  }
  uBtn.addEventListener('click',function(){
    hideUnlock();
    v.muted=false;
    const p=v.play();
    if(p&&typeof p.then==='function'){p.then(function(){pollSyncState();}).catch(function(){});}
    else{pollSyncState();}
  });
  safePlay();
  updateTimeline();
  function applyRemoteSync(fn){
    isApplyingRemoteSync=true;
    clearTimeout(syncUnlockTimer);
    try{fn();}finally{syncUnlockTimer=setTimeout(function(){isApplyingRemoteSync=false;},350);}
  }
  function postSyncAction(type){
    if(isApplyingRemoteSync)return;
    fetch('/sync/action',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({type:type,positionSec:absPos()})}).catch(function(){});
  }
  function applySubtitleTrack(enabled,subVer){
    const old=document.getElementById('sub-track')||document.getElementById('sub');if(old)old.remove();
    if(v.textTracks){for(let i=0;i<v.textTracks.length;i++){v.textTracks[i].mode='disabled';}}
    if(enabled){
      const k=document.createElement('track');k.id='sub-track';k.kind='subtitles';k.srclang='en';k.label='Subtitles';k.src='/subtitles.vtt?v='+subVer;k.default=true;
      k.addEventListener('load',forceSubShowing);
      v.appendChild(k);
      forceSubShowing();
    }
  }
  function pollSyncState(){
    fetch('/sync/state',{cache:'no-store'}).then(function(r){return r.ok?r.json():null;}).then(function(st){
      if(!st)return;
      if(typeof st.totalDurationSec==='number'&&st.totalDurationSec>0){
        window.MEDIA_DURATION_SEC=st.totalDurationSec;
      }
      if(typeof st.subtitleVersion==='number'&&st.subtitleVersion!==lastSubVer){
        lastSubVer=st.subtitleVersion;
        applySubtitleTrack(!!st.subtitleEnabled,st.subtitleVersion);
      }
      if(typeof st.mediaVersion==='number'&&st.mediaVersion!==lastMediaVer){
        lastMediaVer=st.mediaVersion;
        const nextOffset=(typeof st.startSec==='number'&&st.startSec>=0)?st.startSec:0;
        window.STREAM_OFFSET_SEC=nextOffset;
        const resumePos=st.remuxing?0:((typeof st.positionSec==='number'&&st.positionSec>0)?st.positionSec:(v.currentTime||0));
        const wasPlaying=!v.paused&&!v.ended;
        applyRemoteSync(function(){
          v.src='/stream?v='+st.mediaVersion;
          v.addEventListener('loadedmetadata',function onMeta(){
            v.removeEventListener('loadedmetadata',onMeta);
            if(resumePos>0)v.currentTime=resumePos;
            forceSubShowing();
            if(wasPlaying)safePlay();
          });
          v.load();
        });
        updateTimeline();
      }
      if(!st.updatedAt||st.updatedAt<=lastSyncAt)return;
      lastSyncAt=st.updatedAt;
      applyRemoteSync(function(){
        const curPlaying=!v.paused&&!v.ended;
        if(typeof st.playing==='boolean'&&st.playing!==curPlaying){
          if(st.playing)safePlay();else v.pause();
        }
        if(typeof st.positionSec==='number'&&Number.isFinite(st.positionSec)){
          if(!st.remuxing&&Math.abs(absPos()-st.positionSec)>1.5){
            v.currentTime=Math.max(0,st.positionSec-(window.STREAM_OFFSET_SEC||0));
          }
        }
      });
    }).catch(function(){});
  }
  f.addEventListener('click',function(){if(!document.fullscreenElement){(document.documentElement.requestFullscreen||v.requestFullscreen||function(){}).call(v);}else{document.exitFullscreen();}});
  function sendState(){if(!ws||ws.readyState!==1)return;try{ws.send(JSON.stringify({position:absPos(),duration:effDur(),isPlaying:!v.paused&&!v.ended,buffering:buf,volume:Number.isFinite(v.volume)?v.volume:1,muted:v.muted}));}catch(_){}}
  function setSt(x,ok){s.textContent=x;s.className=ok?'ok':'';}
  function connect(){
    clearTimeout(rt);
    const p=location.protocol==='https:'?'wss:':'ws:';
    try{ws=new WebSocket(p+'//'+location.host+'/ws?code='+encodeURIComponent(code));}catch(_){setSt('Disconnected',false);rt=setTimeout(connect,2500);return;}
    ws.onopen=function(){setSt('Connected to phone',true);sendState();};
    ws.onclose=function(){setSt('Reconnecting...',false);rt=setTimeout(connect,2500);};
    ws.onerror=function(){setSt('Connection error',false);};
    ws.onmessage=function(ev){
      let m;try{m=JSON.parse(ev.data);}catch(_){return;}
      if(!m||!m.cmd)return;
      applyRemoteSync(function(){
        switch(m.cmd){
          case 'play':v.play().catch(function(){});break;
          case 'pause':v.pause();break;
          case 'seek':if(typeof m.value==='number'&&Number.isFinite(m.value))v.currentTime=Math.max(0,m.value);break;
          case 'volume':if(typeof m.value==='number'&&Number.isFinite(m.value)){v.volume=Math.max(0,Math.min(1,m.value));v.muted=v.volume===0;}break;
          case 'mute':v.muted=!!m.value;break;
          case 'stop':v.pause();v.currentTime=0;break;
          case 'load':
            if(m.title){t.textContent=m.title;document.title=m.title+' — Cracker Receiver';}
            if(m.url){
              v.src=m.url;
              const o=document.getElementById('sub');if(o)o.remove();
              if(m.subtitleUrl){const k=document.createElement('track');k.id='sub';k.kind='subtitles';k.label='Subtitles';k.src=m.subtitleUrl;k.default=true;v.appendChild(k);}
              v.load();v.play().catch(function(){});
            }
            break;
        }
      });
      sendState();
    };
  }
  v.addEventListener('timeupdate',updateTimeline);
  ['play','pause','ended','seeked','seeking','volumechange','loadedmetadata'].forEach(function(e){
    v.addEventListener(e,function(){
      if(e==='play'||e==='seeked')buf=false;
      if(e==='play'||e==='pause'||e==='seeked')postSyncAction(e==='seeked'?'seek':e);
      sendState();
    });
  });
  v.addEventListener('waiting',function(){buf=true;sendState();});
  v.addEventListener('playing',function(){buf=false;sendState();});
  setInterval(sendState,1000);setInterval(pollSyncState,1000);connect();
})();
</script>
</body>
</html>"""
    }

    private fun buildNoActiveCastHtml(): String = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Cracker Receiver</title>
<style>
  html, body {
    margin: 0; padding: 0; height: 100%;
    background: #000000; color: #9ca3af;
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    display: flex; align-items: center; justify-content: center;
    text-align: center;
  }
  h1 { margin: 0 0 8px; color: #ffffff; font-size: 20px; }
  p { margin: 0; font-size: 14px; }
</style>
</head>
<body>
  <div>
    <h1>Cracker</h1>
    <p>No active cast</p>
  </div>
</body>
</html>"""
}
