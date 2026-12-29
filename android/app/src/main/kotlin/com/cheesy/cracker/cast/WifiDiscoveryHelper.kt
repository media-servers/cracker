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
        val net = ensureWifiNetwork(waitMs = 1200)
        val lp = net?.let { connectivityManager.getLinkProperties(it) } ?: wifiLinkProperties
        return extractIpv4(lp, excludeTailscale = true)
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

    @Volatile private var registrationListener: NsdManager.RegistrationListener? = null
    @Volatile private var registeredServiceName: String? = null
    @Volatile private var registeredPort: Int = 0

    fun registerHttpService(port: Int, browseMs: Long = 700): String? {
        if (port <= 0) return null
        if (registrationListener != null && registeredPort == port && !registeredServiceName.isNullOrBlank()) {
            return registeredServiceName
        }
        unregisterHttpService()

        val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return null
        val takenNames = ConcurrentHashMap.newKeySet<String>()
        val nameRegex = Regex("^cracker(?:-(\\d+))?$", RegexOption.IGNORE_CASE)

        val browseListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                val raw = service.serviceName.trim()
                if (nameRegex.matches(raw)) {
                    takenNames.add(raw.lowercase(Locale.US))
                }
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }

        try {
            acquireMulticastLock()
            nsdManager.discoverServices("_http._tcp.", NsdManager.PROTOCOL_DNS_SD, browseListener)
            Thread.sleep(browseMs.coerceIn(400, 1200))
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        } catch (e: Exception) {
            Log.w(TAG, "mDNS pre-browse failed: ${e.message}")
        } finally {
            runCatching { nsdManager.stopServiceDiscovery(browseListener) }
            releaseMulticastLock()
        }

        var candidate = "cracker"
        if (takenNames.contains("cracker")) {
            var idx = 2
            while (takenNames.contains("cracker-$idx")) {
                idx++
            }
            candidate = "cracker-$idx"
        }

        val latch = CountDownLatch(1)
        var resolvedName: String? = null
        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                val sanitized = serviceInfo.serviceName
                    .trim()
                    .lowercase(Locale.US)
                    .replace(Regex("[^a-z0-9-]+"), "-")
                    .trim('-')
                resolvedName = sanitized.ifBlank { candidate }
                Log.i(TAG, "mDNS _http._tcp. registered: requested='$candidate' resolved='$resolvedName' port=$port")
                latch.countDown()
            }

            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "mDNS _http._tcp. registration failed: code=$errorCode")
                latch.countDown()
            }

            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {
                Log.d(TAG, "mDNS _http._tcp. unregistered: '${serviceInfo.serviceName}'")
            }

            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "mDNS _http._tcp. unregistration failed: code=$errorCode")
            }
        }

        val info = NsdServiceInfo().apply {
            serviceName = candidate
            serviceType = "_http._tcp."
            this.port = port
        }

        try {
            nsdManager.registerService(info, NsdManager.PROTOCOL_DNS_SD, regListener)
            latch.await(1500, TimeUnit.MILLISECONDS)
        } catch (e: Exception) {
            Log.w(TAG, "mDNS registerService error: ${e.message}")
            runCatching { nsdManager.unregisterService(regListener) }
            return null
        }

        if (resolvedName != null) {
            registrationListener = regListener
            registeredServiceName = resolvedName
            registeredPort = port
        } else {
            runCatching { nsdManager.unregisterService(regListener) }
        }
        return resolvedName
    }

    fun unregisterHttpService() {
        val listener = registrationListener ?: return
        registrationListener = null
        registeredServiceName = null
        registeredPort = 0
        val nsdManager = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
        runCatching { nsdManager.unregisterService(listener) }
    }

    private fun resolveWlanInterface(lp: LinkProperties?, wifiIp: String?): NetworkInterface? {
        try {
            val ifName = lp?.interfaceName
            if (!ifName.isNullOrBlank()) {
                NetworkInterface.getByName(ifName)?.let { return it }
            }
            if (!wifiIp.isNullOrBlank()) {
                val target = InetAddress.getByName(wifiIp)
                NetworkInterface.getByInetAddress(target)?.let { return it }
            }
        } catch (e: Exception) {
            Log.w(TAG, "resolveWlanInterface failed: ${e.message}")
        }
        return null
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
