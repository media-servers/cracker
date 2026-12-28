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

                socket.bind(InetSocketAddress(0))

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

    fun scanMdnsOnWifi(
        queryBytes: ByteArray,
        timeoutMs: Int,
        onComplete: (List<Map<String, Any>>) -> Unit
    ) {
        start()
        executor.execute {
            val results = mutableListOf<Map<String, Any>>()
            activeScans.incrementAndGet()
            acquireMulticastLock()

            var socket: DatagramSocket? = null
            try {
                val net = ensureWifiNetwork(waitMs = 1500)
                val wifiIp = extractIpv4(
                    net?.let { connectivityManager.getLinkProperties(it) } ?: wifiLinkProperties,
                    excludeTailscale = true
                )
                Log.i(TAG, "mDNS scan starting: wifiLanIp=$wifiIp (boundToWifi=${net != null})")

                // Create an unconnected socket before calling Network.bindSocket().
                socket = DatagramSocket(null).apply {
                    reuseAddress = true
                    soTimeout = 400
                }
                if (net != null) {
                    try {
                        net.bindSocket(socket)
                        Log.d(TAG, "mDNS socket bound to physical Wi-Fi Network=$net")
                    } catch (e: IOException) {
                        Log.e(TAG, "IOException binding mDNS socket to Wi-Fi network: ${e.message}")
                    } catch (e: SecurityException) {
                        Log.e(TAG, "SecurityException binding mDNS socket to Wi-Fi network: ${e.message}")
                    }
                } else {
                    Log.w(TAG, "No physical Wi-Fi Network available; mDNS socket will use default routing")
                }

                socket.bind(InetSocketAddress(0))
                val mdnsAddr = InetAddress.getByName("224.0.0.251")

                fun sendQuery() {
                    try {
                        socket.send(DatagramPacket(queryBytes, queryBytes.size, mdnsAddr, 5353))
                        Log.d(TAG, "Sent mDNS PTR query via wifiLanIp=$wifiIp")
                    } catch (e: IOException) {
                        Log.e(TAG, "IOException sending mDNS query: ${e.message}")
                    } catch (e: SecurityException) {
                        Log.e(TAG, "SecurityException sending mDNS query: ${e.message}")
                    }
                }

                sendQuery()
                val startTime = System.currentTimeMillis()
                val deadline = startTime + timeoutMs.coerceIn(1000, 10000)
                var retried = false
                val buffer = ByteArray(4096)

                while (System.currentTimeMillis() < deadline && !Thread.currentThread().isInterrupted) {
                    if (!retried && System.currentTimeMillis() - startTime >= 600) {
                        retried = true
                        sendQuery()
                    }
                    try {
                        val packet = DatagramPacket(buffer, buffer.size)
                        socket.receive(packet)
                        val bytes = packet.data.copyOfRange(packet.offset, packet.offset + packet.length)
                        val remoteIp = packet.address?.hostAddress ?: ""
                        Log.d(TAG, "mDNS packet (${bytes.size} bytes) from $remoteIp:${packet.port}")
                        results.add(
                            mapOf(
                                "data" to bytes,
                                "remoteAddress" to remoteIp,
                                "remotePort" to packet.port,
                            )
                        )
                    } catch (_: SocketTimeoutException) {
                        // Continue until deadline.
                    }
                }
                Log.i(TAG, "mDNS scan finished with ${results.size} packets")
            } catch (e: IOException) {
                Log.e(TAG, "IOException in mDNS scan: ${e.message}")
            } catch (e: SecurityException) {
                Log.e(TAG, "SecurityException in mDNS scan: ${e.message}")
            } catch (e: Exception) {
                Log.e(TAG, "Unexpected error in mDNS scan: ${e.message}")
            } finally {
                try {
                    socket?.close()
                } catch (_: Exception) {}
                activeScans.decrementAndGet()
                releaseMulticastLock()
                onComplete(results)
            }
        }
    }

    fun scanNsdOnWifi(
        timeoutMs: Int,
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
            val resolveLock = Any()

            val discoveryListener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {
                    Log.d(TAG, "NsdManager discovery started for $regType")
                }

                override fun onServiceFound(service: NsdServiceInfo) {
                    Log.d(TAG, "NsdManager found service: name='${service.serviceName}' type='${service.serviceType}'")
                    val resolveListener = object : NsdManager.ResolveListener {
                        override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                            Log.w(TAG, "NsdManager resolve failed for '${serviceInfo.serviceName}': code=$errorCode")
                        }

                        override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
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
                            val name = fn ?: serviceInfo.serviceName
                            val port = if (serviceInfo.port > 0) serviceInfo.port else 8009
                            val key = "$hostAddr:$port"

                            discovered[key] = mapOf(
                                "name" to name,
                                "host" to hostAddr,
                                "port" to port,
                                "model" to md,
                            )
                            Log.i(TAG, "NsdManager resolved Google Cast: '$name' at $hostAddr:$port (model=$md)")
                        }
                    }

                    synchronized(resolveLock) {
                        try {
                            @Suppress("DEPRECATION")
                            nsdManager.resolveService(service, resolveListener)
                        } catch (e: Exception) {
                            Log.w(TAG, "NsdManager resolveService error: ${e.message}")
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
                nsdManager.discoverServices("_googlecast._tcp.", NsdManager.PROTOCOL_DNS_SD, discoveryListener)
                Thread.sleep(timeoutMs.coerceIn(1000, 10000).toLong())
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
            } catch (e: Exception) {
                Log.w(TAG, "NsdManager scan error: ${e.message}")
            } finally {
                runCatching { nsdManager.stopServiceDiscovery(discoveryListener) }
                activeScans.decrementAndGet()
                releaseMulticastLock()
                Log.i(TAG, "NsdManager scan finished with ${discovered.size} Google Cast device(s)")
                onComplete(discovered.values.toList())
            }
        }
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
