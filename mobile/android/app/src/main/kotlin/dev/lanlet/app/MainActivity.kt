package dev.lanlet.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.InetAddress

private const val SERVICE_TYPE = "_lanlet._tcp."
private const val SNAKE = "studio.snake-duel"
private const val PROTOCOL = 3
private const val RESOLVE_TIMEOUT_MS = 5000L
private const val REFRESH_INTERVAL_MS = 10000L
private const val MAX_SERVICES = 128
private const val STOP_RETRIES = 3
private val ROOM_ID = Regex("[A-Z0-9]{6}")
private val GAME_ID = Regex("[a-z0-9]+(?:[.-][a-z0-9]+)+")
private val LEGACY_ROOM = Regex("^Snake-([A-Z0-9]{6})(?: \\(\\d+\\))?$")
private val CAPACITIES = setOf(2, 4, 8)
private val JOIN_PHASES = setOf("waiting", "ready", "lobby", "ended")
private val ROOM_PHASES = JOIN_PHASES + setOf("running", "closed")

@Suppress("DEPRECATION")
class MainActivity : FlutterActivity() {
    private lateinit var files: PlatformFiles
    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) files.receiveIntent(intent)
        // Recreation must not replay a previously consumed delivery.
        setIntent(android.content.Intent(this, MainActivity::class.java))
    }

    override fun onNewIntent(intent: android.content.Intent) {
        super.onNewIntent(intent)
        files.receiveIntent(intent)
        setIntent(android.content.Intent(this, MainActivity::class.java))
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        files.onActivityResult(requestCode, resultCode, data)
    }
    private val nsd by lazy { getSystemService(Context.NSD_SERVICE) as NsdManager }
    private val handler = Handler(Looper.getMainLooper())
    private var destroyed = false
    private var sink: EventChannel.EventSink? = null

    private var requestedAd: Advertisement? = null
    private var advertiseResult: MethodChannel.Result? = null
    private var registration: Registration? = null
    private var requestedScan: Long? = null
    private var scan: Scan? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var resolution: Resolution? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        files = PlatformFiles(this, engine)
        val messenger = engine.dartExecutor.binaryMessenger
        EventChannel(messenger, "lanlet/nsd/events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
            }

            override fun onCancel(arguments: Any?) {
                sink = null
            }
        })
        MethodChannel(messenger, "lanlet/nsd").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "advertise" -> advertise(Advertisement.from(call), result)
                    "stopAdvertising" -> {
                        requestedAd = null
                        finishAdvertisement()
                        reconcileAdvertisement()
                        result.success(null)
                    }
                    "startDiscovery" -> {
                        val id = scanId(call)
                        requestedScan = id
                        reconcileScan()
                        result.success(null)
                    }
                    "stopDiscovery" -> {
                        if (requestedScan == scanId(call)) {
                            requestedScan = null
                            reconcileScan()
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("NSD", error.message, null)
            }
        }
    }

    private fun scanId(call: MethodCall): Long =
        requireNotNull(call.argument<Number>("scanId")).toLong().also { require(it > 0) }

    private fun advertise(advertisement: Advertisement, result: MethodChannel.Result) {
        finishAdvertisement()
        requestedAd = advertisement
        advertiseResult = result
        reconcileAdvertisement()
    }

    private fun finishAdvertisement(error: String? = null) {
        val result = advertiseResult
        advertiseResult = null
        if (error == null) result?.success(null) else result?.error("NSD", error, null)
    }

    private fun reconcileAdvertisement() {
        val desired = requestedAd
        val current = registration
        if (current != null) {
            if (!current.registered || current.stopping) return
            if (current.ad == desired) {
                finishAdvertisement()
            } else {
                current.stop()
            }
            return
        }
        if (desired == null || destroyed) return
        val listener = Registration(desired)
        registration = listener
        try {
            nsd.registerService(desired.service(), NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
            registration = null
            requestedAd = null
            finishAdvertisement("无法广播附近 Lanlet Host。")
        }
    }

    private inner class Registration(val ad: Advertisement) : NsdManager.RegistrationListener {
        var registered = false
        var stopping = false
        private var stopRetries = 0

        override fun onServiceRegistered(service: NsdServiceInfo) = runOnUiThread {
            if (registration !== this) return@runOnUiThread
            registered = true
            reconcileAdvertisement()
        }

        override fun onRegistrationFailed(service: NsdServiceInfo, code: Int) = runOnUiThread {
            if (registration !== this) return@runOnUiThread
            registration = null
            if (requestedAd == ad) {
                requestedAd = null
                finishAdvertisement("无法广播附近 Lanlet Host ($code)。")
            }
            reconcileAdvertisement()
        }

        fun stop() {
            stopping = true
            try {
                nsd.unregisterService(this)
            } catch (_: IllegalArgumentException) {
                stopped()
            } catch (_: Exception) {
                stopFailed()
            }
        }

        private fun stopped() {
            if (registration !== this) return
            registration = null
            reconcileAdvertisement()
        }

        private fun stopFailed() {
            if (registration !== this) return
            stopping = false
            // Keep the old listener until Android confirms its cleanup.
            finishAdvertisement("附近 Lanlet Host广播暂时无法更新。")
            if (stopRetries++ < STOP_RETRIES) {
                handler.postDelayed({
                    if (registration === this && !stopping && requestedAd != ad) stop()
                }, 1000)
            }
        }

        override fun onServiceUnregistered(service: NsdServiceInfo) =
            runOnUiThread { stopped() }

        override fun onUnregistrationFailed(service: NsdServiceInfo, code: Int) =
            runOnUiThread { stopFailed() }
    }

    private fun reconcileScan() {
        val current = scan
        val desired = requestedScan
        if (current != null) {
            if (current.id != desired) {
                current.invalidate()
                if (current.started && !current.stopping) current.stop()
            }
            return
        }
        if (desired == null || destroyed) return
        val listener = Scan(desired)
        scan = listener
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            multicastLock = wifi.createMulticastLock("lanlet-discovery").apply {
                setReferenceCounted(false)
                acquire()
            }
            nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Exception) {
            listener.failed("附近扫描不可用，请检查网络后重试。")
        }
    }

    private fun releaseMulticastLock() {
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
    }

    private inner class Scan(val id: Long) : NsdManager.DiscoveryListener {
        val services = linkedMapOf<String, NsdServiceInfo>()
        val pending = linkedMapOf<String, NsdServiceInfo>()
        val listings = mutableMapOf<String, Map<String, Any>>()
        var started = false
        var stopping = false
        private var stopRetries = 0
        private val refresh = object : Runnable {
            override fun run() {
                if (!isCurrent()) return
                // Some DNS-SD stacks coalesce an unregister/register pair.
                for ((name, info) in services) {
                    if (resolution?.info !== info) pending.putIfAbsent(name, info)
                }
                resolveNext()
                handler.postDelayed(this, REFRESH_INTERVAL_MS)
            }
        }

        fun isCurrent() = !destroyed && scan === this && requestedScan == id

        fun emit(event: Map<String, Any>) {
            if (isCurrent()) sink?.success(event + ("scanId" to id))
        }

        fun invalidate() {
            handler.removeCallbacks(refresh)
            services.clear()
            pending.clear()
            listings.clear()
            resolution?.takeIf { it.owner === this }?.cancel()
            releaseMulticastLock()
        }

        fun failed(message: String) {
            if (scan !== this) return
            emit(mapOf("event" to "error", "fatal" to true, "message" to message))
            if (requestedScan == id) requestedScan = null
            stopped()
        }

        override fun onDiscoveryStarted(type: String) = runOnUiThread {
            if (scan !== this) return@runOnUiThread
            started = true
            if (isCurrent()) {
                handler.postDelayed(refresh, REFRESH_INTERVAL_MS)
            } else {
                reconcileScan()
            }
        }

        override fun onStartDiscoveryFailed(type: String, code: Int) =
            runOnUiThread { failed("无法扫描附近 Lanlet Host ($code)。") }

        fun stop() {
            stopping = true
            try {
                nsd.stopServiceDiscovery(this)
            } catch (_: IllegalArgumentException) {
                stopped()
            } catch (_: Exception) {
                stopFailed()
            }
        }

        private fun stopped() {
            if (scan !== this) return
            invalidate()
            scan = null
            reconcileScan()
        }

        private fun stopFailed() {
            if (scan !== this) return
            stopping = false
            if (stopRetries++ < STOP_RETRIES) {
                handler.postDelayed({
                    if (scan === this && !stopping && requestedScan != id) stop()
                }, 1000)
            } else {
                requestedScan?.let {
                    sink?.success(mapOf(
                        "scanId" to it, "event" to "error", "fatal" to true,
                        "message" to "无法重启附近扫描，请重试。",
                    ))
                }
                requestedScan = null
            }
        }

        override fun onDiscoveryStopped(type: String) = runOnUiThread {
            if (requestedScan == id) failed("附近扫描已停止，请重试。") else stopped()
        }

        override fun onStopDiscoveryFailed(type: String, code: Int) =
            runOnUiThread { stopFailed() }

        override fun onServiceFound(info: NsdServiceInfo) = runOnUiThread {
            if (!isCurrent()) return@runOnUiThread
            val name = info.serviceName
            if (name.isNullOrEmpty() || name.length > 128) return@runOnUiThread
            if (services.size >= MAX_SERVICES && name !in services) return@runOnUiThread
            services[name] = info
            pending[name] = info
            resolveNext()
        }

        override fun onServiceLost(info: NsdServiceInfo) = runOnUiThread {
            if (!isCurrent()) return@runOnUiThread
            val name = info.serviceName
            services.remove(name)
            pending.remove(name)
            lost(name)
            resolution?.takeIf { it.owner === this && it.info.serviceName == name }?.cancel()
        }

        fun lost(name: String) {
            if (listings.remove(name) != null) emit(mapOf("event" to "lost", "name" to name))
        }
    }

    private fun resolveNext() {
        val owner = scan?.takeIf { it.isCurrent() } ?: return
        if (resolution != null) return
        val entry = owner.pending.entries.firstOrNull() ?: return
        val (name, info) = entry
        owner.pending.remove(name)
        val listener = Resolution(owner, info)
        resolution = listener
        try {
            nsd.resolveService(info, listener)
            handler.postDelayed(listener.timeout, RESOLVE_TIMEOUT_MS)
        } catch (_: Exception) {
            listener.complete(error = "暂时无法获取附近 Lanlet Host地址。")
        }
    }

    private inner class Resolution(val owner: Scan, val info: NsdServiceInfo) : NsdManager.ResolveListener {
        private var cancelled = false
        val timeout = Runnable {
            if (resolution === this) {
                if (relevant()) failed("查找附近 Lanlet Host地址超时。")
                cancel()
            }
        }

        private fun relevant() =
            !cancelled && owner.isCurrent() && owner.services[info.serviceName] === info

        fun cancel() {
            if (cancelled) return
            cancelled = true
            handler.removeCallbacks(timeout)
            if (Build.VERSION.SDK_INT >= 34) {
                try {
                    nsd.stopServiceResolution(this)
                } catch (_: Exception) {
                    complete()
                }
            }
            // Prior Android releases complete resolver cleanup through their callback.
        }

        private fun failed(message: String) {
            owner.lost(info.serviceName)
            owner.emit(mapOf("event" to "error", "fatal" to false, "message" to message))
        }

        fun complete(service: NsdServiceInfo? = null, error: String? = null) {
            if (resolution !== this) return
            handler.removeCallbacks(timeout)
            resolution = null
            if (relevant()) {
                if (error != null) {
                    failed(error)
                } else if (service != null) {
                    val name = info.serviceName
                    val listing = roomListing(name, service)
                    if (listing == null) {
                        owner.lost(name)
                    } else if (owner.listings.put(name, listing) != listing) {
                        owner.emit(listing)
                    }
                }
            }
            handler.post { resolveNext() }
        }

        override fun onServiceResolved(service: NsdServiceInfo) =
            runOnUiThread { complete(service) }

        override fun onResolveFailed(service: NsdServiceInfo, code: Int) =
            runOnUiThread { complete(error = "暂时无法获取附近 Lanlet Host地址 ($code)。") }

        override fun onResolutionStopped(service: NsdServiceInfo) =
            runOnUiThread { complete() }

        override fun onStopResolutionFailed(service: NsdServiceInfo, code: Int) =
            runOnUiThread { complete() }
    }

    override fun onDestroy() {
        if (::files.isInitialized) files.close()
        stopService(android.content.Intent(this, HostService::class.java))
        destroyed = true
        requestedAd = null
        requestedScan = null
        sink = null
        finishAdvertisement()
        reconcileScan()
        reconcileAdvertisement()
        super.onDestroy()
    }
}

private data class Advertisement(val port: Int, val label: String, val nodeId: String?, val securePort: Int?) {
    fun service() = NsdServiceInfo().apply {
        serviceName = label
        serviceType = SERVICE_TYPE
        setPort(this@Advertisement.port)
        setAttribute("version", "1")
        nodeId?.let { setAttribute("nodeId", it) }
        securePort?.let { setAttribute("securePort", it.toString()) }
        setAttribute("name", label)
    }
    companion object {
        fun from(call: MethodCall): Advertisement {
            val port = requireNotNull(call.argument<Int>("port"))
            require(port in 1..65535)
            val nodeId = call.argument<String>("nodeId")
            require(nodeId == null || nodeId.matches(Regex("[a-f0-9]{64}")))
            val securePort = call.argument<Int>("securePort")
            require(securePort == null || securePort in 1..65535)
            val label = (call.argument<String>("nodeName") ?: "Lanlet-" + android.os.Build.MODEL).take(30)
            return Advertisement(port, label, nodeId, securePort)
        }
    }
}
@Suppress("DEPRECATION")
private fun roomListing(name: String, info: NsdServiceInfo): Map<String, Any>? {
    if (info.port !in 1..65535) return null
    val addresses = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
    val host = addresses.firstOrNull { it is Inet4Address }?.hostAddress ?: return null
    val attributes = info.attributes
    val nodeId = attributes["nodeId"]?.toString(Charsets.UTF_8)?.takeIf { it.matches(Regex("[a-f0-9]{64}")) }
    return buildMap {
        put("event", "found"); put("name", name); put("host", host); put("port", info.port)
        if (nodeId != null) put("nodeId", nodeId)
        attributes["securePort"]?.toString(Charsets.UTF_8)?.toIntOrNull()?.takeIf { it in 1..65535 }?.let { put("securePort", it) }
    }
}
