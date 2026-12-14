package com.artifact.facsimile

import android.content.Context
import android.graphics.Bitmap
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.graphics.BitmapFactory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URLEncoder
import java.net.UnknownHostException
import java.util.UUID

/** Setting up the reader failed; [message] is for the sheet, in its capitals. */
class ReaderFailure(message: String) : Exception(message)

/**
 * A CrossPoint e-reader that shows this machine's newest fax as its sleep
 * screen (docs/plans/2026-12-13-crosspoint.md). The phone installs the
 * reader's plugin over its file-transfer server, then uploads a page to the
 * server after each fax; the reader downloads it each time it sleeps.
 * One reader per machine.
 */
class Reader private constructor(private val app: Context) {
    private val prefs = app.getSharedPreferences("reader", Context.MODE_PRIVATE)

    private val _isSetUp = MutableStateFlow(prefs.getBoolean(KEY_ON, false))
    val isSetUp: StateFlow<Boolean> = _isSetUp.asStateFlow()

    /** The host the reader was last installed at, for the sheet's field. */
    val host: String get() = prefs.getString(KEY_HOST, null) ?: DEFAULT_HOST

    private fun setUp(on: Boolean, host: String? = null) {
        prefs.edit().apply {
            putBoolean(KEY_ON, on)
            if (host != null) putString(KEY_HOST, host)
        }.apply()
        _isSetUp.value = on
    }

    // Setup

    /**
     * Gets a reader token from the server and installs the plugin on the
     * reader at [rawHost], which is in File Transfer on this Wi-Fi network:
     * `/plugins/facsimile/` with device.json, README.md and config.json. Then
     * sends the newest saved fax, if there is one, so the next sleep shows it.
     * [rawHost] is a private or link-local address or a `.local` name, with
     * or without a port.
     */
    suspend fun install(rawHost: String) {
        val config = Machine.get(app).config.value
        val id = config?.machineId
        if (config == null || id == null || !config.isRegistered) throw ReaderFailure("SET UP THE MACHINE FIRST.")
        val endpoint = ReaderNet.parse(rawHost) ?: throw ReaderFailure("WRITE THE READER'S ADDRESS.")
        if (!ReaderNet.isAllowedHost(endpoint.host)) throw ReaderFailure(NOT_LOCAL)
        if (!LocalNetwork.isGranted(app)) throw ReaderFailure(LocalNetwork.DENIED)
        val target = resolve(endpoint)
        val token = try {
            ApiClient(config.server, config.token).addReader(id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Reader token failed: ${e.message}")
            throw ReaderFailure("THE SERVER DID NOT ANSWER. TRY AGAIN.")
        }
        val host = endpoint.text
        try {
            mkdir(target, "plugins", "/")
            mkdir(target, "facsimile", "/plugins")
            val files = listOf(
                "device.json" to asset("device.json"),
                "README.md" to asset("README.md"),
                "config.json" to ReaderPage.configJson(config.server.trimEnd('/'), token).toByteArray(),
            )
            for ((name, bytes) in files) upload(target, "/plugins/facsimile", name, bytes)
        } catch (e: CancellationException) {
            throw e
        } catch (e: ReaderFailure) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Install failed at $host: ${e.message ?: e.javaClass.simpleName}")
            throw ReaderFailure("NO READER AT ${host.uppercase()}. IS FILE TRANSFER OPEN, ON THIS WI-FI NETWORK?")
        }
        setUp(true, host)
        logInfo(Tag.READER, "Installed the plugin at $host")
        Machine.get(app).store.latest()?.let { sendSaved(it) }
    }

    /** A reader that answered discovery and `GET /api/status`. */
    data class Found(val host: String, val name: String?)

    /**
     * Looks for readers in File Transfer on this Wi-Fi network: `hello` to
     * UDP 8134 at the broadcast addresses and at every address of the /24,
     * replies collected for two seconds, each reply's sender asked
     * `GET /api/status`. When none answers, crosspoint.local is tried.
     * Throws [ReaderFailure] with no Wi-Fi or no local network access.
     */
    suspend fun discover(): List<Found> = withContext(Dispatchers.IO) {
        if (!LocalNetwork.isGranted(app)) throw ReaderFailure(LocalNetwork.DENIED)
        val wifi = wifi() ?: throw ReaderFailure("CONNECT TO WI-FI TO FIND THE READER.")
        val replies = LinkedHashMap<String, String?>()
        DatagramSocket().use { socket ->
            bindToWifi(wifi.network) { wifi.network.bindSocket(socket) }
            socket.broadcast = true
            val targets = listOfNotNull("255.255.255.255", ReaderNet.broadcast(wifi.address, wifi.prefix)) + ReaderNet.subnetHosts(wifi.address)
            var sent = 0
            for (t in targets) {
                try {
                    socket.send(DatagramPacket(ReaderNet.HELLO, ReaderNet.HELLO.size, InetAddress.getByName(t), ReaderNet.DISCOVERY_PORT))
                    sent++
                } catch (e: IOException) {
                    if (e.message?.contains("EPERM") == true) {
                        logError(Tag.READER, "Discovery refused: ${e.message}")
                        throw ReaderFailure(LocalNetwork.DENIED)
                    }
                }
            }
            logInfo(Tag.READER, "Discovery: hello to $sent of ${targets.size} addresses from ${wifi.address}/${wifi.prefix}")
            val deadline = System.currentTimeMillis() + ReaderNet.DISCOVERY_MS
            val buf = ByteArray(256)
            while (true) {
                val left = deadline - System.currentTimeMillis()
                if (left <= 0) break
                socket.soTimeout = left.toInt().coerceAtLeast(1)
                val packet = DatagramPacket(buf, buf.size)
                try {
                    socket.receive(packet)
                } catch (_: SocketTimeoutException) {
                    break
                }
                val from = packet.address ?: continue
                val name = ReaderNet.parseReply(String(packet.data, 0, packet.length, Charsets.UTF_8)) ?: continue
                if (!ReaderNet.isLocal(from)) continue
                replies[from.hostAddress ?: continue] = name
            }
        }
        val found = replies.mapNotNull { (host, name) -> if (isReader(wifi.network, ReaderNet.Endpoint(host))) Found(host, name) else null }
        if (found.isNotEmpty()) {
            logInfo(Tag.READER, "Discovery found ${found.joinToString { "${it.host} (${it.name})" }}")
            return@withContext found
        }
        logInfo(Tag.READER, "Discovery: ${replies.size} replies, none a reader; trying $DEFAULT_HOST")
        val named = ReaderNet.Endpoint(DEFAULT_HOST)
        val byName = runCatching { resolve(named) }.getOrNull()
        if (byName != null && isReader(wifi.network, named, byName)) {
            logInfo(Tag.READER, "Discovery found $DEFAULT_HOST at ${byName.address.address?.hostAddress}")
            listOf(Found(DEFAULT_HOST, null))
        } else {
            logInfo(Tag.READER, "Discovery found no reader")
            emptyList()
        }
    }

    /** True when [endpoint] answers `GET /api/status` as a CrossPoint reader. */
    private fun isReader(network: Network, endpoint: ReaderNet.Endpoint, target: Target? = null): Boolean = try {
        val t = target ?: Target(endpoint, InetSocketAddress(InetAddress.getByName(endpoint.host), endpoint.port), network)
        val r = ReaderNet.send(t.socket(), t.address, endpoint, "GET", "/api/status", connectMs = 2_000, readMs = 3_000, limit = 64 * 1024)
        r.status == 200 && ReaderNet.isReaderStatus(r.text)
    } catch (e: Exception) {
        logInfo(Tag.READER, "No status from ${endpoint.text}: ${e.message ?: e.javaClass.simpleName}")
        false
    }

    /** Forgets the reader here and on the server, which deletes its page. */
    suspend fun remove() {
        val config = Machine.get(app).config.value
        val id = config?.machineId
        if (config != null && id != null) {
            try {
                ApiClient(config.server, config.token).removeReader(id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                logError(Tag.READER, "Remove failed: ${e.message}")
                throw ReaderFailure("THE SERVER DID NOT ANSWER. TRY AGAIN.")
            }
        }
        setUp(false)
        logInfo(Tag.READER, "Removed the reader")
    }

    /** Forgets the reader here only (debug reset: the machine is gone). */
    fun forget() = setUp(false)

    // Pages

    /**
     * After a fax is saved: renders it again at the reader's width and sends
     * the page. Never throws; a failure is logged and printing goes on.
     */
    suspend fun received(transmission: JSONObject, photos: List<String>) {
        if (!_isSetUp.value) return
        try {
            val result = FaxRenderer.render(app, transmission, photos, ReaderPage.WIDTH)
            send(withContext(Dispatchers.Default) { ReaderPage.encode(result.bitmap) })
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Page not sent: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    /**
     * A fax saved before the reader was set up, from its saved PNG (rendered
     * at the machine's width, so scaled to the reader's). Never throws.
     */
    private suspend fun sendSaved(fax: SavedFax) {
        try {
            val page = withContext(Dispatchers.Default) {
                val png = BitmapFactory.decodeFile(Machine.get(app).store.imageFile(fax).path, BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.ARGB_8888 }) ?: throw IOException("no image for ${fax.id}")
                ReaderPage.encode(scaled(png))
            }
            send(page)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logError(Tag.READER, "Saved page not sent: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    private suspend fun send(bmp: ByteArray) {
        val config = Machine.get(app).config.value ?: return
        val id = config.machineId ?: return
        try {
            ApiClient(config.server, config.token).putReaderScreen(id, bmp)
            logInfo(Tag.READER, "Sent a page of ${bmp.size} bytes")
        } catch (e: ApiError) {
            if (e.status == 404 && e.body == "no-reader") {
                // Removed elsewhere, or set up again on another phone: stop sending.
                setUp(false)
                logInfo(Tag.READER, "The server has no reader; forgot it")
            } else throw e
        }
    }

    /** [png] at the reader's width, only the rows the page shows, thresholded. */
    private fun scaled(png: Bitmap): Threshold.Bitmap {
        val w = ReaderPage.WIDTH
        val h = maxOf(1, minOf(ReaderPage.HEIGHT, Math.round(png.height * w.toFloat() / png.width)))
        val source = png.height.coerceAtMost(maxOf(1, Math.round(h * png.width.toFloat() / w)))
        val top = Bitmap.createBitmap(png, 0, 0, png.width, source)
        val sized = Bitmap.createScaledBitmap(top, w, h, true)
        val argb = IntArray(w * h)
        sized.getPixels(argb, 0, w, 0, 0, w, h)
        return Threshold.bitmap(argb, w, h)
    }

    // The reader's file-transfer server (CrossPoint docs/webserver-endpoints.md)

    // The plugin's files in the APK's assets, bundled at build time from
    // /crosspoint/plugin (the canonical copy; see bundleCrossPoint in
    // app/build.gradle.kts).
    private fun asset(name: String): ByteArray = app.assets.open("crosspoint/plugin/$name").use { it.readBytes() }

    /** Where the reader is: its address, looked up, and the Wi-Fi network to reach it on. */
    private class Target(val endpoint: ReaderNet.Endpoint, val address: InetSocketAddress, val network: Network?) {
        /** A socket on Wi-Fi when the phone allows it, so a VPN's routes don't take the reader's traffic. */
        fun socket(): Socket = Socket().also { s -> network?.let { n -> bindToWifi(n) { n.bindSocket(s) } } }
    }

    /** This phone's Wi-Fi network, its IPv4 address and prefix length. */
    private class Wifi(val network: Network, val address: String, val prefix: Int)

    private fun wifi(): Wifi? {
        val cm = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        val networks = listOfNotNull(cm.activeNetwork) + cm.allNetworks.toList()
        for (n in networks.distinct()) {
            val caps = cm.getNetworkCapabilities(n) ?: continue
            // A VPN (Tailscale) reports its underlying Wi-Fi's transport: skip it.
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)) continue
            if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) continue
            val link = cm.getLinkProperties(n)?.linkAddresses?.firstOrNull { it.address is Inet4Address && ReaderNet.isLocal(it.address) } ?: continue
            return Wifi(n, link.address.hostAddress ?: continue, link.prefixLength)
        }
        return null
    }

    /**
     * Looks [endpoint] up on Wi-Fi and keeps it to this network: a private,
     * link-local or unique-local address, never one past the router.
     */
    private suspend fun resolve(endpoint: ReaderNet.Endpoint): Target = withContext(Dispatchers.IO) {
        val network = wifi()?.network
        val all = try {
            ReaderNet.ipv4(endpoint.host)?.let { listOf(InetAddress.getByName(endpoint.host)) }
                ?: network?.let { n -> runCatching { n.getAllByName(endpoint.host).toList() }.getOrNull() }
                ?: InetAddress.getAllByName(endpoint.host).toList()
        } catch (e: UnknownHostException) {
            logError(Tag.READER, "Could not look up ${endpoint.host}: ${e.message}")
            throw ReaderFailure("NO READER AT ${endpoint.text.uppercase()}. WRITE THE ADDRESS ON THE READER'S SCREEN.")
        }
        val local = all.firstOrNull { ReaderNet.isLocal(it) } ?: run {
            logError(Tag.READER, "${endpoint.host} is not on this network: ${all.joinToString { it.hostAddress ?: "?" }}")
            throw ReaderFailure(NOT_LOCAL)
        }
        Target(endpoint, InetSocketAddress(local, endpoint.port), network)
    }

    /** `POST /mkdir`; a 400 is the folder being there already. */
    private suspend fun mkdir(target: Target, name: String, path: String) {
        val form = "name=${URLEncoder.encode(name, "UTF-8")}&path=${URLEncoder.encode(path, "UTF-8")}"
        val status = post(target, "/mkdir", form.toByteArray(), "application/x-www-form-urlencoded")
        if (status !in 200..299 && status != 400) throw IOException("mkdir $path/$name: $status")
    }

    /** `POST /upload`, multipart, the file in the field `file`. */
    private suspend fun upload(target: Target, path: String, name: String, bytes: ByteArray) {
        val boundary = "facsimile-" + UUID.randomUUID().toString()
        val body = ByteArrayOutputStream().apply {
            write("--$boundary\r\nContent-Disposition: form-data; name=\"file\"; filename=\"$name\"\r\nContent-Type: application/octet-stream\r\n\r\n".toByteArray())
            write(bytes)
            write("\r\n--$boundary--\r\n".toByteArray())
        }.toByteArray()
        val status = post(target, "/upload?path=$path&overwrite=1", body, "multipart/form-data; boundary=$boundary")
        if (status !in 200..299) throw IOException("upload $name: $status")
    }

    /** One POST on its own connection; the status. */
    private suspend fun post(target: Target, path: String, body: ByteArray, contentType: String): Int = withContext(Dispatchers.IO) {
        ReaderNet.send(target.socket(), target.address, target.endpoint, "POST", path, contentType, body).status
    }

    companion object {
        /** The reader's name on the network, where mDNS works. */
        const val DEFAULT_HOST = "crosspoint.local"
        /** An address past this Wi-Fi network. */
        const val NOT_LOCAL = "THE READER IS ON THIS WI-FI NETWORK: USE THE ADDRESS ON ITS SCREEN."
        private const val KEY_ON = "on"
        private const val KEY_HOST = "host"

        @Volatile private var instance: Reader? = null

        fun get(context: Context): Reader = instance ?: synchronized(this) {
            instance ?: Reader(context.applicationContext).also { instance = it }
        }
    }
}

/**
 * Binds to Wi-Fi, or leaves the socket on the default routes when a VPN
 * that can't be bypassed (Tailscale, always-on) refuses with EPERM: its
 * routes leave the Wi-Fi's own subnet on Wi-Fi anyway.
 */
private fun bindToWifi(network: Network, bind: () -> Unit) {
    try {
        bind()
    } catch (e: IOException) {
        logInfo(Tag.READER, "Not bound to Wi-Fi ($network): ${e.message}")
    }
}
