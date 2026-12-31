package com.cheesy.cracker.cast

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.util.Log
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Discovers devices on the physical Wi-Fi LAN (TRANSPORT_WIFI + NET_CAPABILITY_NOT_VPN)
 * while leaving process-wide routing untouched so Tailscale VPN continues handling
 * remote media fetches (e.g. 100.x.x.x).
 *
 * IMPORTANT: Never calls ConnectivityManager.bindProcessToNetwork().
 */
class WifiDiscoveryHelper(context: Context) {
    private val appContext = context.applicationContext
    private val connectivityManager =
        appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val wifiManager =
        appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val executor = Executors.newCachedThreadPool()

    @Volatile
    private var wifiNetwork: Network? = null

    @Volatile
    private var wifiLinkProperties: LinkProperties? = null

    @Volatile
    private var multicastLock: WifiManager.MulticastLock? = null
    private val activeScans = AtomicInteger(0)

    private var callbackRegistered = false
    private val wifiWaiters = mutableListOf<CountDownLatch>()

    private val wifiCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            wifiNetwork = network
            wifiLinkProperties = connectivityManager.getLinkProperties(network)
            val lanIp = extractIpv4(wifiLinkProperties, excludeTailscale = true)
            val defaultIp = getDefaultNetworkIp()
            Log.i(
                TAG,
                "Physical Wi-Fi network available: network=$network, wifiLanIp=$lanIp, default/vpnIp=$defaultIp"
            )
            synchronized(wifiWaiters) {
                wifiWaiters.forEach { it.countDown() }
                wifiWaiters.clear()
            }
        }

        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
            if (network == wifiNetwork) {
                wifiLinkProperties = linkProperties
                val lanIp = extractIpv4(linkProperties, excludeTailscale = true)
                Log.d(TAG, "Physical Wi-Fi LinkProperties changed: wifiLanIp=$lanIp")
            }
        }

        override fun onLost(network: Network) {
            if (network == wifiNetwork) {
                Log.i(TAG, "Physical Wi-Fi network lost: $network")
                wifiNetwork = null
                wifiLinkProperties = null
            }
        }
    }

    fun start() {
        if (callbackRegistered) return
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        try {
            connectivityManager.requestNetwork(request, wifiCallback)
            callbackRegistered = true
            Log.d(TAG, "Requested physical Wi-Fi network (TRANSPORT_WIFI, NOT_VPN)")
        } catch (e: SecurityException) {
            Log.e(TAG, "SecurityException requesting Wi-Fi network (check CHANGE_NETWORK_STATE): ${e.message}")
        } catch (e: Exception) {
            Log.e(TAG, "Failed to request Wi-Fi network: ${e.message}")
        }
    }

    fun stop() {
        if (callbackRegistered) {
            try {
                connectivityManager.unregisterNetworkCallback(wifiCallback)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to unregister Wi-Fi callback: ${e.message}")
            }
            callbackRegistered = false
        }
        wifiNetwork = null
        wifiLinkProperties = null
        unregisterHttpService()
        forceReleaseMulticastLock()
        executor.shutdownNow()
    }

    fun getNetworkInfo(): Map<String, Any?> {
        start()
        val net = ensureWifiNetwork(waitMs = 1000)
        val wifiIp = extractIpv4(
            net?.let { connectivityManager.getLinkProperties(it) } ?: wifiLinkProperties,
            excludeTailscale = true
        )
        val defaultNet = connectivityManager.activeNetwork
        val defaultCaps = defaultNet?.let { connectivityManager.getNetworkCapabilities(it) }
        val hasVpn = defaultCaps?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        val defaultIp = getDefaultNetworkIp()

        Log.i(
            TAG,
            "Network info: default/fetchIp=$defaultIp (vpn=$hasVpn), wifiLanIp=$wifiIp (wifiBound=${net != null})"
        )
        return mapOf(
            "wifiLanIp" to wifiIp,
            "defaultNetworkIp" to defaultIp,
            "hasVpn" to hasVpn,
            "wifiBound" to (net != null),
        )
    }

    fun acquireMulticastLock(): Boolean {
        return try {
            val wm = wifiManager ?: return false
            if (multicastLock == null) {
                multicastLock = wm.createMulticastLock("cracker_ssdp_mdns_lock").apply {
                    setReferenceCounted(false)
                }
            }
            if (multicastLock?.isHeld == false) {
                multicastLock?.acquire()
                Log.d(TAG, "WifiManager.MulticastLock acquired")
            }
            multicastLock?.isHeld == true
        } catch (e: SecurityException) {
            Log.e(TAG, "SecurityException acquiring MulticastLock: ${e.message}")
            false
        } catch (e: Exception) {
            Log.w(TAG, "Failed to acquire MulticastLock: ${e.message}")
            false
        }
    }

    fun releaseMulticastLock() {
        if (activeScans.get() > 0) return
        forceReleaseMulticastLock()
    }

    private fun forceReleaseMulticastLock() {
        try {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
                Log.d(TAG, "WifiManager.MulticastLock released")
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to release MulticastLock: ${e.message}")
        }
    }

    fun scanSsdpOnWifi(
        targets: List<String>,
        timeoutMs: Int,
        onComplete: (List<Map<String, Any>>) -> Unit
    ) {
        start()
        executor.execute {
            val results = mutableListOf<Map<String, Any>>()
            activeScans.incrementAndGet()
            acquireMulticastLock()

            var socket: MulticastSocket? = null
            var joinedInterface: NetworkInterface? = null
            val ssdpAddr = InetAddress.getByName("239.255.255.250")
            try {
                val net = ensureWifiNetwork(waitMs = 1500)
                val lp = net?.let { connectivityManager.getLinkProperties(it) } ?: wifiLinkProperties
                val wifiIp = extractIpv4(lp, excludeTailscale = true)
                val wlanInterface = resolveWlanInterface(lp, wifiIp)
                val defaultIp = getDefaultNetworkIp()
                Log.i(
                    TAG,
                    "SSDP MulticastSocket scan starting: wifiLanIp=$wifiIp iface=${wlanInterface?.name} " +
                        "(boundToWifi=${net != null}), default/fetchIp=$defaultIp"
                )

                // Create an unconnected MulticastSocket before calling Network.bindSocket().
                socket = MulticastSocket(null).apply {
                    reuseAddress = true
                    broadcast = true
                    soTimeout = 400
                }
                if (net != null) {
                    try {
                        net.bindSocket(socket)
                        Log.d(TAG, "SSDP MulticastSocket bound to physical Wi-Fi Network=$net")
                    } catch (e: IOException) {
                        Log.e(TAG, "IOException binding SSDP socket to Wi-Fi network: ${e.message}")
                    } catch (e: SecurityException) {
                        Log.e(TAG, "SecurityException binding SSDP socket to Wi-Fi network: ${e.message}")
                    }
                } else {
                    Log.w(TAG, "No physical Wi-Fi Network available; SSDP socket will use default routing")
                }

                var boundSsdpPort = 0
                for (udpPort in 3339..3438) {
                    try {
                        socket.bind(InetSocketAddress(udpPort))
                        boundSsdpPort = udpPort
                        break
                    } catch (_: IOException) {
                        // Try next port in go2tv SSDP range 3339-3438
                    }
                }
                if (boundSsdpPort == 0) {
                    socket.bind(InetSocketAddress(0))
                    boundSsdpPort = socket.localPort
                }
                Log.i(TAG, "SSDP MulticastSocket bound on UDP port $boundSsdpPort (go2tv range 3339-3438)")

                if (wlanInterface != null) {
                    try {
                        socket.networkInterface = wlanInterface
                        socket.joinGroup(InetSocketAddress(ssdpAddr, 1900), wlanInterface)
                        joinedInterface = wlanInterface
                        Log.d(TAG, "Joined SSDP multicast group 239.255.255.250:1900 on ${wlanInterface.name}")
                    } catch (e: Exception) {
                        Log.w(TAG, "Failed to join SSDP group on ${wlanInterface.name}: ${e.message}")
                    }
                } else {
                    runCatching {
                        @Suppress("DEPRECATION")
                        socket.joinGroup(ssdpAddr)
                    }.onFailure { Log.w(TAG, "Fallback joinGroup failed: ${it.message}") }
                }

                fun sendBurst() {
                    for (st in targets) {
                        val payload = (
                            "M-SEARCH * HTTP/1.1\r\n" +
                                "HOST: 239.255.255.250:1900\r\n" +
                                "MAN: \"ssdp:discover\"\r\n" +
                                "MX: 2\r\n" +
                                "ST: $st\r\n\r\n"
                            ).toByteArray(Charsets.UTF_8)
                        try {
                            socket.send(DatagramPacket(payload, payload.size, ssdpAddr, 1900))
                            Log.d(TAG, "Sent SSDP M-SEARCH ST=$st via wifiLanIp=$wifiIp")
                        } catch (e: IOException) {
                            Log.e(TAG, "IOException sending SSDP M-SEARCH ST=$st: ${e.message}")
                        } catch (e: SecurityException) {
                            Log.e(TAG, "SecurityException sending SSDP M-SEARCH ST=$st: ${e.message}")
                        }
                    }
                }

                sendBurst()
                val startTime = System.currentTimeMillis()
                val deadline = startTime + timeoutMs.coerceIn(1000, 10000)
                var retried = false
                val buffer = ByteArray(8192)

                while (System.currentTimeMillis() < deadline && !Thread.currentThread().isInterrupted) {
                    if (!retried && System.currentTimeMillis() - startTime >= 700) {
                        retried = true
                        sendBurst()
                    }
                    try {
                        val packet = DatagramPacket(buffer, buffer.size)
                        socket.receive(packet)
                        val text = String(packet.data, packet.offset, packet.length, Charsets.UTF_8)
                        val remoteIp = packet.address?.hostAddress ?: ""
                        Log.d(TAG, "SSDP raw response from $remoteIp:${packet.port}:\n$text")
                        results.add(
                            mapOf(
                                "raw" to text,
                                "remoteAddress" to remoteIp,
                                "remotePort" to packet.port,
                            )
                        )
                    } catch (_: SocketTimeoutException) {
                        // Continue until deadline.
                    }
                }
                Log.i(TAG, "SSDP scan finished with ${results.size} raw responses")
            } catch (e: IOException) {
                Log.e(TAG, "IOException in SSDP scan: ${e.message}")
            } catch (e: SecurityException) {
                Log.e(TAG, "SecurityException in SSDP scan: ${e.message}")
            } catch (e: Exception) {
                Log.e(TAG, "Unexpected error in SSDP scan: ${e.message}")
            } finally {
                try {
                    if (joinedInterface != null) {
                        socket?.leaveGroup(InetSocketAddress(ssdpAddr, 1900), joinedInterface)
                    }
                } catch (_: Exception) {}
                try {
                    socket?.close()
                } catch (_: Exception) {}
                activeScans.decrementAndGet()
                releaseMulticastLock()
                onComplete(results)
            }
        }
    }

    fun getPhysicalWifiLanIp(): String? {
        // 1. Check active ConnectivityManager Wi-Fi network without blocking if already known
        val knownNet = wifiNetwork
        if (knownNet != null) {
            val lp = connectivityManager.getLinkProperties(knownNet)
            val cmIp = extractIpv4(lp, excludeTailscale = true)
            if (!cmIp.isNullOrBlank() && isRfc1918Ipv4(cmIp)) {
                val ifName = lp?.interfaceName ?: "wlan0"
                Log.i(TAG, "Relay bound to $ifName -> $cmIp")
                return cmIp
            }
        }

        // 2. Enumerate NetworkInterfaces immediately (covers Wi-Fi client + Mobile Hotspot + Tethering)
        findBestLanOrHotspotIp()?.let { (ifName, ip) ->
            Log.i(TAG, "Relay bound to $ifName -> $ip")
            return ip
        }

        // 3. Brief wait only if Wi-Fi network callback is still pending and no hotspot interface is up
        val net = ensureWifiNetwork(waitMs = 300)
        val lp = net?.let { connectivityManager.getLinkProperties(it) } ?: wifiLinkProperties
        val cmIp = extractIpv4(lp, excludeTailscale = true)
        if (!cmIp.isNullOrBlank() && isRfc1918Ipv4(cmIp)) {
            val ifName = lp?.interfaceName ?: "wlan0"
            Log.i(TAG, "Relay bound to $ifName -> $cmIp")
            return cmIp
        }
        return null
    }

    fun getTailscaleIpv4(): String? {
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val name = (iface.name ?: "").lowercase(Locale.US)
                val isTunOrTs = name.startsWith("tun") || name.contains("tailscale") || name.startsWith("utun")
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement() as? Inet4Address ?: continue
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (isTailscaleIp(ip) && (isTunOrTs || ip.startsWith("100."))) {
                        Log.i(TAG, "Tailscale IPv4 detected on ${iface.name} -> $ip")
                        return ip
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "getTailscaleIpv4 failed: ${e.message}")
        }
        return null
    }

    private fun findBestLanOrHotspotIp(): Pair<String, String>? {
        var tier1Wifi: Pair<String, String>? = null       // wlan0, eth0, en0
        var tier2Hotspot: Pair<String, String>? = null    // ap0, wlan1, swlan0, softap0, wlan2
        var tier3Tether: Pair<String, String>? = null     // rndis0, bt-pan, usb0
        var tier4Fallback: Pair<String, String>? = null   // any other non-VPN, non-cellular RFC1918

        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                val name = iface.name ?: continue
                if (isVpnOrVirtualInterfaceName(name)) continue
                val lower = name.lowercase(Locale.US)
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement() as? Inet4Address ?: continue
                    if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (isTailscaleIp(ip) || !isRfc1918Ipv4(ip)) continue

                    when {
                        lower == "wlan0" || lower == "eth0" || lower == "en0" -> {
                            if (tier1Wifi == null) tier1Wifi = name to ip
                        }
                        lower == "ap0" || lower == "wlan1" || lower == "swlan0" ||
                            lower == "softap0" || lower == "wlan2" ||
                            lower.startsWith("ap") || lower.startsWith("softap") -> {
                            if (tier2Hotspot == null) tier2Hotspot = name to ip
                        }
                        lower == "rndis0" || lower == "bt-pan" || lower == "usb0" ||
                            lower.startsWith("rndis") || lower.startsWith("usb") -> {
                            if (tier3Tether == null) tier3Tether = name to ip
                        }
                        lower.startsWith("wlan") || lower.startsWith("eth") || lower.startsWith("en") -> {
                            if (tier1Wifi == null) tier1Wifi = name to ip
                        }
                        else -> {
                            if (tier4Fallback == null) tier4Fallback = name to ip
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "NetworkInterface enumeration failed: ${e.message}")
        }
        return tier1Wifi ?: tier2Hotspot ?: tier3Tether ?: tier4Fallback
    }

    fun scanNsdOnWifi(
        timeoutMs: Int,
        serviceType: String = "_googlecast._tcp.",
        onComplete: (List<Map<String, Any?>>) -> Unit
    ) {
        start()
        executor.execute {
            val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager
            if (nsdManager == null) {
                Log.w(TAG, "NsdManager unavailable on this device")
                onComplete(emptyList())
                return@execute
            }

            activeScans.incrementAndGet()
            acquireMulticastLock()
            val discovered = ConcurrentHashMap<String, Map<String, Any?>>()
            val resolveSemaphore = java.util.concurrent.Semaphore(1)

            val discoveryListener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {
                    Log.d(TAG, "NsdManager discovery started for $regType")
                }

                override fun onServiceFound(service: NsdServiceInfo) {
                    Log.d(TAG, "NsdManager found service: name='${service.serviceName}' type='${service.serviceType}'")
                    executor.execute {
                        resolveSemaphore.acquire()
                        val resolvedLatch = CountDownLatch(1)
                        val resolveListener = object : NsdManager.ResolveListener {
                            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                                Log.w(TAG, "NsdManager resolve failed for '${serviceInfo.serviceName}': code=$errorCode")
                                resolvedLatch.countDown()
                            }

                            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                                try {
                                    @Suppress("DEPRECATION")
                                    val hostAddr = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                                        serviceInfo.hostAddresses.firstOrNull { it is Inet4Address }?.hostAddress
                                            ?: serviceInfo.host?.hostAddress
                                    } else {
                                        serviceInfo.host?.hostAddress
                                    }
                                    if (hostAddr.isNullOrBlank() || isTailscaleIp(hostAddr)) return

                                    val attrs = serviceInfo.attributes
                                    val fn = attrs["fn"]?.let { String(it, Charsets.UTF_8) }?.takeIf { it.isNotBlank() }
                                    val md = attrs["md"]?.let { String(it, Charsets.UTF_8) }?.takeIf { it.isNotBlank() }
                                        ?: attrs["model"]?.let { String(it, Charsets.UTF_8) }?.takeIf { it.isNotBlank() }
                                    val name = fn ?: serviceInfo.serviceName
                                    val defaultPort = if (serviceType.contains("airplay")) 7000 else 8009
                                    val port = if (serviceInfo.port > 0) serviceInfo.port else defaultPort
                                    val key = "$hostAddr:$port"

                                    discovered[key] = mapOf(
                                        "name" to name,
                                        "host" to hostAddr,
                                        "port" to port,
                                        "model" to md,
                                        "serviceType" to serviceType,
                                    )
                                    Log.i(TAG, "NsdManager resolved $serviceType: '$name' at $hostAddr:$port (model=$md)")
                                } finally {
                                    resolvedLatch.countDown()
                                }
                            }
                        }

                        try {
                            @Suppress("DEPRECATION")
                            nsdManager.resolveService(service, resolveListener)
                            resolvedLatch.await(1500, TimeUnit.MILLISECONDS)
                        } catch (e: Exception) {
                            Log.w(TAG, "NsdManager resolveService error: ${e.message}")
                        } finally {
                            resolveSemaphore.release()
                        }
                    }
                }

                override fun onServiceLost(service: NsdServiceInfo) {}
                override fun onDiscoveryStopped(serviceType: String) {
                    Log.d(TAG, "NsdManager discovery stopped for $serviceType")
                }

                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NsdManager startDiscoveryFailed: code=$errorCode")
                }

                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NsdManager stopDiscoveryFailed: code=$errorCode")
                }
            }

            try {
                nsdManager.discoverServices(serviceType, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
                Thread.sleep(timeoutMs.coerceIn(1000, 10000).toLong())
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (e: Exception) {
                Log.w(TAG, "NsdManager scan error: ${e.message}")
            } finally {
                runCatching { nsdManager.stopServiceDiscovery(discoveryListener) }
                activeScans.decrementAndGet()
                releaseMulticastLock()
                Log.i(TAG, "NsdManager scan ($serviceType) finished with ${discovered.size} device(s)")
                onComplete(discovered.values.toList())
            }
        }
    }

    @Volatile private var mdnsSocket: MulticastSocket? = null
    @Volatile private var mdnsLock: WifiManager.MulticastLock? = null
    @Volatile private var mdnsThread: Thread? = null
    @Volatile private var mdnsRunning = false
    @Volatile private var registeredServiceName: String? = null
    @Volatile private var registeredPort: Int = 0
    @Volatile private var registeredIp: String? = null

    @Volatile private var registeredBaseName: String? = null

    private fun sanitizeDnsLabel(raw: String?): String {
        val cleaned = (raw ?: "cracker")
            .trim()
            .lowercase()
            .removeSuffix(".local")
            .replace(Regex("[^a-z0-9-]"), "-")
            .replace(Regex("-{2,}"), "-")
            .trim('-')
            .take(63)
            .trimEnd('-')
        return if (cleaned.isEmpty()) "cracker" else cleaned
    }

    fun registerHttpService(
        port: Int,
        preferredHostname: String = "cracker",
        probeMs: Long = 600,
    ): String? {
        if (port <= 0) return null
        val baseName = sanitizeDnsLabel(preferredHostname)
        val wifiIp = getPhysicalWifiLanIp()
        if (wifiIp.isNullOrBlank()) {
            Log.w(TAG, "mDNS responder skipped: no physical Wi-Fi LAN IP")
            return null
        }
        if (mdnsRunning &&
            registeredPort == port &&
            registeredIp == wifiIp &&
            registeredBaseName == baseName &&
            !registeredServiceName.isNullOrBlank()
        ) {
            return registeredServiceName
        }
        unregisterHttpService()

        val wifiNet = ensureWifiNetwork(1500)
        val wlanInterface = resolveWlanInterface(wifiLinkProperties, wifiIp)
        val mdnsGroup = InetAddress.getByName("224.0.0.251")

        val lock = try {
            wifiManager?.createMulticastLock("CrackerMdnsResponder")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed to acquire CrackerMdnsResponder MulticastLock: ${e.message}")
            null
        }

        var socket: MulticastSocket? = null
        try {
            socket = MulticastSocket(null).apply {
                reuseAddress = true
                timeToLive = 255
                soTimeout = 150
            }
            if (wifiNet != null) {
                try {
                    wifiNet.bindSocket(socket)
                } catch (e: Exception) {
                    Log.w(TAG, "wifiNet.bindSocket(5353) warning: ${e.message}")
                }
            }
            socket.bind(InetSocketAddress(5353))
            if (wlanInterface != null) {
                socket.networkInterface = wlanInterface
                socket.joinGroup(InetSocketAddress(mdnsGroup, 5353), wlanInterface)
            } else {
                @Suppress("DEPRECATION")
                socket.joinGroup(mdnsGroup)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to bind mDNS responder socket on 5353: ${e.message}")
            runCatching { socket?.close() }
            runCatching { if (lock?.isHeld == true) lock.release() }
            return null
        }

        val ipBytes = InetAddress.getByName(wifiIp).address
        if (ipBytes.size != 4) {
            runCatching { socket.close() }
            runCatching { if (lock?.isHeld == true) lock.release() }
            return null
        }

        // Probe <baseName>.local, <baseName>-2.local, <baseName>-3.local, ... for ~600ms each
        var chosenName = baseName
        for (idx in 1..20) {
            val candidate = if (idx == 1) baseName else "$baseName-$idx"
            val fqdn = "$candidate.local"
            if (!isMdnsNameClaimed(socket, mdnsGroup, fqdn, wifiIp, probeMs)) {
                chosenName = candidate
                break
            }
            Log.i(TAG, "mDNS probe: $fqdn already claimed on LAN, trying next")
        }

        mdnsSocket = socket
        mdnsLock = lock
        registeredBaseName = baseName
        registeredServiceName = chosenName
        registeredPort = port
        registeredIp = wifiIp
        mdnsRunning = true

        val skippedVpn = describeSkippedVpnInterfaces()
        val ifaceName = wlanInterface?.name ?: "wlan0"
        Log.i(TAG, "mDNS/Relay bound to $ifaceName -> $wifiIp ($skippedVpn), advertising $chosenName.local:$port")

        // Send initial gratuitous announcement so LAN hosts learn the mapping immediately
        val announce = buildMdnsAResponse("$chosenName.local", ipBytes, txId = 0, cacheFlush = true)
        runCatching { socket.send(DatagramPacket(announce, announce.size, mdnsGroup, 5353)) }

        val responderThread = Thread({
            val buf = ByteArray(1500)
            val fqdn = "$chosenName.local"
            Log.i(TAG, "mDNS responder active: $fqdn -> $wifiIp:$port (iface=${wlanInterface?.name})")
            try {
                socket.soTimeout = 1000
                while (mdnsRunning && !socket.isClosed) {
                    val packet = DatagramPacket(buf, buf.size)
                    try {
                        socket.receive(packet)
                    } catch (_: SocketTimeoutException) {
                        continue
                    } catch (_: IOException) {
                        if (!mdnsRunning) break
                        continue
                    }
                    handleMdnsQueryPacket(
                        socket = socket,
                        mdnsGroup = mdnsGroup,
                        data = packet.data,
                        length = packet.length,
                        senderAddr = packet.address,
                        senderPort = packet.port,
                        targetFqdn = fqdn,
                        ipBytes = ipBytes,
                        wifiIp = wifiIp,
                    )
                }
            } catch (e: Exception) {
                if (mdnsRunning) {
                    Log.w(TAG, "mDNS responder loop ended: ${e.message}")
                }
            }
        }, "Cracker-mDNS-Responder").apply {
            isDaemon = true
            start()
        }
        mdnsThread = responderThread
        return chosenName
    }

    fun unregisterHttpService() {
        mdnsRunning = false
        val sock = mdnsSocket
        mdnsSocket = null
        registeredServiceName = null
        registeredPort = 0
        registeredIp = null
        if (sock != null) {
            runCatching {
                val mdnsGroup = InetAddress.getByName("224.0.0.251")
                val wlan = resolveWlanInterface(wifiLinkProperties, getPhysicalWifiLanIp())
                if (wlan != null) {
                    sock.leaveGroup(InetSocketAddress(mdnsGroup, 5353), wlan)
                } else {
                    @Suppress("DEPRECATION")
                    sock.leaveGroup(mdnsGroup)
                }
            }
            runCatching { sock.close() }
        }
        runCatching { mdnsThread?.interrupt() }
        mdnsThread = null
        val lock = mdnsLock
        mdnsLock = null
        if (lock != null && lock.isHeld) {
            runCatching { lock.release() }
        }
    }

    private fun isMdnsNameClaimed(
        socket: MulticastSocket,
        mdnsGroup: InetAddress,
        fqdn: String,
        ownIp: String,
        probeMs: Long,
    ): Boolean {
        val query = buildMdnsAQuery(fqdn)
        runCatching { socket.send(DatagramPacket(query, query.size, mdnsGroup, 5353)) }
        val buf = ByteArray(1500)
        val deadline = System.currentTimeMillis() + probeMs.coerceIn(300, 1200)
        while (System.currentTimeMillis() < deadline) {
            val pkt = DatagramPacket(buf, buf.size)
            try {
                socket.receive(pkt)
            } catch (_: SocketTimeoutException) {
                continue
            } catch (_: Exception) {
                break
            }
            if (pkt.length < 12) continue
            val flags = ((pkt.data[2].toInt() and 0xFF) shl 8) or (pkt.data[3].toInt() and 0xFF)
            if ((flags and 0x8000) == 0) continue // ignore queries
            val answerIp = extractARecordIp(pkt.data, pkt.length, fqdn)
            if (answerIp != null && answerIp != ownIp) {
                return true
            }
        }
        return false
    }

    private fun handleMdnsQueryPacket(
        socket: MulticastSocket,
        mdnsGroup: InetAddress,
        data: ByteArray,
        length: Int,
        senderAddr: InetAddress,
        senderPort: Int,
        targetFqdn: String,
        ipBytes: ByteArray,
        wifiIp: String,
    ) {
        if (length < 12) return
        val txId = ((data[0].toInt() and 0xFF) shl 8) or (data[1].toInt() and 0xFF)
        val flags = ((data[2].toInt() and 0xFF) shl 8) or (data[3].toInt() and 0xFF)
        if ((flags and 0x8000) != 0) return // ignore responses

        val qdCount = ((data[4].toInt() and 0xFF) shl 8) or (data[5].toInt() and 0xFF)
        if (qdCount <= 0 || qdCount > 32) return

        var offset = 12
        for (i in 0 until qdCount) {
            val (name, nextOffset) = decodeDnsName(data, length, offset) ?: return
            offset = nextOffset
            if (offset + 4 > length) return
            val qtype = ((data[offset].toInt() and 0xFF) shl 8) or (data[offset + 1].toInt() and 0xFF)
            val rawQclass = ((data[offset + 2].toInt() and 0xFF) shl 8) or (data[offset + 3].toInt() and 0xFF)
            offset += 4

            val unicastRequested = (rawQclass and 0x8000) != 0
            val qclass = rawQclass and 0x7FFF
            if (name.equals(targetFqdn, ignoreCase = true) && (qtype == 1 || qtype == 255) && qclass == 1) {
                val resp = buildMdnsAResponse(
                    fqdn = targetFqdn,
                    ipBytes = ipBytes,
                    txId = if (unicastRequested) txId else 0,
                    cacheFlush = true,
                )
                if (unicastRequested) {
                    runCatching { socket.send(DatagramPacket(resp, resp.size, senderAddr, senderPort)) }
                }
                runCatching { socket.send(DatagramPacket(resp, resp.size, mdnsGroup, 5353)) }
                Log.i(TAG, "mDNS answered A query for $targetFqdn -> $wifiIp (from ${senderAddr.hostAddress}:$senderPort)")
                return
            }
        }
    }

    private fun buildMdnsAQuery(fqdn: String): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        // Header: ID=0, Flags=0, QDCOUNT=1, AN/NS/AR=0
        out.write(byteArrayOf(0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0))
        writeDnsName(out, fqdn)
        // QTYPE = A (1), QCLASS = IN (1)
        out.write(byteArrayOf(0, 1, 0, 1))
        return out.toByteArray()
    }

    private fun buildMdnsAResponse(
        fqdn: String,
        ipBytes: ByteArray,
        txId: Int,
        cacheFlush: Boolean,
    ): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        // Header: ID, Flags=0x8400 (Response + Authoritative), QD=0, AN=1, NS=0, AR=0
        out.write((txId ushr 8) and 0xFF)
        out.write(txId and 0xFF)
        out.write(byteArrayOf(0x84.toByte(), 0x00, 0, 0, 0, 1, 0, 0, 0, 0))
        writeDnsName(out, fqdn)
        // TYPE = A (1)
        out.write(byteArrayOf(0, 1))
        // CLASS = IN (1) with optional cache-flush bit (0x8001)
        out.write(if (cacheFlush) 0x80 else 0x00)
        out.write(0x01)
        // TTL = 60s
        out.write(byteArrayOf(0, 0, 0, 60))
        // RDLENGTH = 4, RDATA = IPv4 bytes
        out.write(byteArrayOf(0, 4))
        out.write(ipBytes)
        return out.toByteArray()
    }

    private fun writeDnsName(out: java.io.ByteArrayOutputStream, fqdn: String) {
        for (label in fqdn.trimEnd('.').split('.')) {
            val bytes = label.toByteArray(Charsets.UTF_8)
            out.write(bytes.size and 0x3F)
            out.write(bytes)
        }
        out.write(0)
    }

    private fun decodeDnsName(data: ByteArray, length: Int, startOffset: Int): Pair<String, Int>? {
        val sb = StringBuilder()
        var offset = startOffset
        var jumped = false
        var nextOffset = startOffset
        var jumps = 0
        while (offset < length) {
            val len = data[offset].toInt() and 0xFF
            if (len == 0) {
                if (!jumped) nextOffset = offset + 1
                return Pair(sb.toString(), nextOffset)
            }
            if ((len and 0xC0) == 0xC0) {
                if (offset + 1 >= length) return null
                val ptr = ((len and 0x3F) shl 8) or (data[offset + 1].toInt() and 0xFF)
                if (!jumped) nextOffset = offset + 2
                jumped = true
                offset = ptr
                if (++jumps > 10) return null
                continue
            }
            offset++
            if (offset + len > length) return null
            if (sb.isNotEmpty()) sb.append('.')
            sb.append(String(data, offset, len, Charsets.UTF_8))
            offset += len
            if (!jumped) nextOffset = offset
        }
        return null
    }

    private fun extractARecordIp(data: ByteArray, length: Int, targetFqdn: String): String? {
        if (length < 12) return null
        val qdCount = ((data[4].toInt() and 0xFF) shl 8) or (data[5].toInt() and 0xFF)
        val anCount = ((data[6].toInt() and 0xFF) shl 8) or (data[7].toInt() and 0xFF)
        var offset = 12
        for (i in 0 until qdCount) {
            val (_, next) = decodeDnsName(data, length, offset) ?: return null
            offset = next + 4
            if (offset > length) return null
        }
        for (i in 0 until anCount) {
            val (name, next) = decodeDnsName(data, length, offset) ?: return null
            offset = next
            if (offset + 10 > length) return null
            val rtype = ((data[offset].toInt() and 0xFF) shl 8) or (data[offset + 1].toInt() and 0xFF)
            val rdLength = ((data[offset + 8].toInt() and 0xFF) shl 8) or (data[offset + 9].toInt() and 0xFF)
            offset += 10
            if (offset + rdLength > length) return null
            if (rtype == 1 && rdLength == 4 && name.equals(targetFqdn, ignoreCase = true)) {
                return "${data[offset].toInt() and 0xFF}.${data[offset + 1].toInt() and 0xFF}.${data[offset + 2].toInt() and 0xFF}.${data[offset + 3].toInt() and 0xFF}"
            }
            offset += rdLength
        }
        return null
    }

    private fun resolveWlanInterface(lp: LinkProperties?, wifiIp: String?): NetworkInterface? {
        try {
            val ifName = lp?.interfaceName
            if (!ifName.isNullOrBlank() && !isVpnOrVirtualInterfaceName(ifName)) {
                NetworkInterface.getByName(ifName)?.let { return it }
            }
            if (!wifiIp.isNullOrBlank()) {
                val target = InetAddress.getByName(wifiIp)
                NetworkInterface.getByInetAddress(target)?.let {
                    if (!isVpnOrVirtualInterfaceName(it.name ?: "")) return it
                }
            }
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                val name = iface.name ?: continue
                if (isVpnOrVirtualInterfaceName(name)) continue
                val lower = name.lowercase(Locale.US)
                if (lower.startsWith("wlan") || lower.startsWith("eth") || lower.startsWith("en") ||
                    lower.startsWith("ap") || lower.startsWith("swlan") || lower.startsWith("softap") ||
                    lower.startsWith("rndis") || lower == "bt-pan" || lower.startsWith("usb")
                ) {
                    return iface
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "resolveWlanInterface failed: ${e.message}")
        }
        return null
    }

    private fun isVpnOrVirtualInterfaceName(name: String): Boolean {
        val lower = name.lowercase(Locale.US)
        return lower.startsWith("tun") ||
            lower.startsWith("ppp") ||
            lower.startsWith("wg") ||
            lower.startsWith("utun") ||
            lower.contains("tailscale") ||
            lower.startsWith("ipsec") ||
            lower.startsWith("lo") ||
            lower.startsWith("rmnet") ||
            lower.startsWith("ccmni") ||
            lower.startsWith("pdp")
    }

    private fun isRfc1918Ipv4(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        return a == 10 ||
            (a == 192 && b == 168) ||
            (a == 172 && b in 16..31)
    }

    private fun describeSkippedVpnInterfaces(): String {
        val skipped = mutableListOf<String>()
        try {
            val ifaces = NetworkInterface.getNetworkInterfaces()
            while (ifaces != null && ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                val name = iface.name ?: continue
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement() as? Inet4Address ?: continue
                    val ip = addr.hostAddress ?: continue
                    if (isVpnOrVirtualInterfaceName(name) || isTailscaleIp(ip)) {
                        if (!addr.isLoopbackAddress) {
                            skipped.add("skipped $name -> $ip")
                        }
                    }
                }
            }
        } catch (_: Exception) {}
        return if (skipped.isEmpty()) "no VPN interfaces active" else skipped.joinToString(", ")
    }

    private fun ensureWifiNetwork(waitMs: Long): Network? {
        wifiNetwork?.let { return it }
        val latch = CountDownLatch(1)
        synchronized(wifiWaiters) {
            wifiWaiters.add(latch)
        }
        try {
            latch.await(waitMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        return wifiNetwork
    }

    private fun getDefaultNetworkIp(): String? {
        return try {
            val active = connectivityManager.activeNetwork ?: return null
            extractIpv4(connectivityManager.getLinkProperties(active), excludeTailscale = false)
        } catch (e: SecurityException) {
            Log.w(TAG, "SecurityException reading default network IP: ${e.message}")
            null
        }
    }

    private fun extractIpv4(linkProperties: LinkProperties?, excludeTailscale: Boolean): String? {
        if (linkProperties == null) return null
        val addresses = linkProperties.linkAddresses
            .mapNotNull { it.address as? Inet4Address }
            .filter { !it.isLoopbackAddress && !it.isLinkLocalAddress }
            .mapNotNull { it.hostAddress }

        return if (excludeTailscale) {
            addresses.firstOrNull { !isTailscaleIp(it) }
        } else {
            addresses.firstOrNull()
        }
    }

    private fun isTailscaleIp(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        // Tailscale uses CGNAT range 100.64.0.0/10 (100.64.x.x - 100.127.x.x)
        return first == 100 && second in 64..127
    }

    companion object {
        private const val TAG = "CastDiscovery"
    }
}
