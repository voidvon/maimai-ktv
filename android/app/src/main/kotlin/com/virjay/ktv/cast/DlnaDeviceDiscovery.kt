package com.virjay.ktv.cast

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.SocketException
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal data class DlnaDevice(
    val id: String,
    val friendlyName: String,
    val modelName: String,
    val descriptionUrl: String,
    val avTransportServiceType: String,
    val avTransportControlUrl: String,
)

internal class DlnaDeviceDiscovery(context: Context) {
    internal interface Listener {
        fun onDeviceFound(device: DlnaDevice)

        fun onCompleted(error: Throwable?)
    }

    private class Session(
        val listener: Listener,
    ) {
        val cancelled = AtomicBoolean(false)
        val finished = AtomicBoolean(false)
        val socket = AtomicReference<DatagramSocket?>()
        val multicastLock = AtomicReference<WifiManager.MulticastLock?>()
        val visitedLocations = ConcurrentHashMap.newKeySet<String>()
        val callbackLock = Any()
        val deliveredIds = mutableSetOf<String>()
        val deliveredControlUrls = mutableSetOf<String>()
        val descriptionExecutor: ExecutorService =
            Executors.newFixedThreadPool(descriptionThreadCount) { runnable ->
                Thread(runnable, "ktv-dlna-description").apply { isDaemon = true }
            }

        @Volatile
        var searchThread: Thread? = null
    }

    private data class ServiceDescription(
        var serviceType: String = "",
        var controlUrl: String = "",
    )

    private data class DeviceDescription(
        var deviceType: String = "",
        var friendlyName: String = "",
        var modelName: String = "",
        var udn: String = "",
        val services: MutableList<ServiceDescription> = mutableListOf(),
    )

    private data class ParsedRenderer(
        val deviceType: String,
        val friendlyName: String,
        val modelName: String,
        val udn: String,
        val serviceType: String,
        val controlUrl: String,
        val urlBase: String,
    )

    private val applicationContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sessionLock = Any()

    @Volatile
    private var currentSession: Session? = null

    fun start(listener: Listener) {
        val session = Session(listener)
        synchronized(sessionLock) {
            stopLocked()
            currentSession = session
        }
        Thread(
            { discover(session) },
            "ktv-dlna-discovery",
        ).apply {
            isDaemon = true
            session.searchThread = this
            start()
        }
    }

    fun stop() {
        synchronized(sessionLock) {
            stopLocked()
        }
    }

    private fun stopLocked() {
        val session = currentSession ?: return
        currentSession = null
        session.cancelled.set(true)
        session.socket.getAndSet(null)?.close()
        session.descriptionExecutor.shutdownNow()
        session.searchThread?.interrupt()
        releaseMulticastLock(session)
    }

    private fun discover(session: Session) {
        val startedAtNs = System.nanoTime()
        var completionError: Throwable? = null
        try {
            acquireMulticastLock(session)
            if (!isActive(session)) {
                return
            }

            val socket = DatagramSocket(null).apply {
                reuseAddress = true
                soTimeout = receivePollMs
                bind(InetSocketAddress(0))
            }
            if (!session.socket.compareAndSet(null, socket)) {
                socket.close()
                return
            }

            val destination =
                InetSocketAddress(
                    InetAddress.getByName(ssdpMulticastAddress),
                    ssdpPort,
                )
            sendSearchWave(socket, destination)
            var nextSearchWaveAtNs =
                System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(searchRepeatDelayMs)
            val searchDeadlineNs =
                startedAtNs + TimeUnit.MILLISECONDS.toNanos(searchWindowMs)
            val responseBuffer = ByteArray(maxSsdpPacketBytes)

            while (isActive(session) && System.nanoTime() < searchDeadlineNs) {
                val nowNs = System.nanoTime()
                if (nowNs >= nextSearchWaveAtNs) {
                    sendSearchWave(socket, destination)
                    nextSearchWaveAtNs = Long.MAX_VALUE
                }

                val packet = DatagramPacket(responseBuffer, responseBuffer.size)
                try {
                    socket.receive(packet)
                    handleSsdpResponse(session, packet)
                } catch (error: SocketException) {
                    if (isActive(session)) {
                        throw error
                    }
                } catch (_: java.net.SocketTimeoutException) {
                    // Poll cancellation and the discovery deadline.
                }
            }
        } catch (error: Throwable) {
            if (isActive(session)) {
                completionError =
                    if (error is InterruptedException) {
                        IOException("DLNA device discovery was interrupted", error)
                    } else {
                        error
                    }
            }
        } finally {
            session.socket.getAndSet(null)?.close()
            releaseMulticastLock(session)

            session.descriptionExecutor.shutdown()
            val elapsedMs =
                TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - startedAtNs)
            val remainingMs = (overallTimeoutMs - elapsedMs).coerceAtLeast(0L)
            try {
                if (!session.descriptionExecutor.awaitTermination(
                        remainingMs,
                        TimeUnit.MILLISECONDS,
                    )
                ) {
                    session.descriptionExecutor.shutdownNow()
                }
            } catch (_: InterruptedException) {
                session.descriptionExecutor.shutdownNow()
                Thread.currentThread().interrupt()
            }
            finish(session, completionError)
        }
    }

    private fun acquireMulticastLock(session: Session) {
        val wifiManager =
            applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                ?: throw IOException("Wi-Fi service is unavailable")
        val lock = wifiManager.createMulticastLock(multicastLockTag).apply {
            setReferenceCounted(false)
            acquire()
        }
        if (!session.multicastLock.compareAndSet(null, lock)) {
            if (lock.isHeld) {
                lock.release()
            }
        }
    }

    private fun releaseMulticastLock(session: Session) {
        session.multicastLock.getAndSet(null)?.let { lock ->
            runCatching {
                if (lock.isHeld) {
                    lock.release()
                }
            }
        }
    }

    private fun sendSearchWave(
        socket: DatagramSocket,
        destination: InetSocketAddress,
    ) {
        searchTargets.forEach { target ->
            val request =
                buildString {
                    append("M-SEARCH * HTTP/1.1\r\n")
                    append("HOST: $ssdpMulticastAddress:$ssdpPort\r\n")
                    append("MAN: \"ssdp:discover\"\r\n")
                    append("MX: 2\r\n")
                    append("ST: $target\r\n")
                    append("USER-AGENT: Android UPnP/1.1 Ktv/1.0\r\n")
                    append("\r\n")
                }.toByteArray(StandardCharsets.US_ASCII)
            socket.send(DatagramPacket(request, request.size, destination))
        }
    }

    private fun handleSsdpResponse(
        session: Session,
        packet: DatagramPacket,
    ) {
        val response =
            String(
                packet.data,
                packet.offset,
                packet.length,
                StandardCharsets.ISO_8859_1,
            )
        val headers = parseSsdpHeaders(response) ?: return
        val rawLocation = headers["location"]?.trim().orEmpty()
        val location = rawLocation.trim('"', '<', '>').trim()
        if (location.isBlank()) {
            return
        }

        val normalizedLocation = normalizeHttpUrl(location) ?: return
        if (session.visitedLocations.size >= maxDescriptionLocations ||
            !session.visitedLocations.add(normalizedLocation)
        ) {
            return
        }
        val usn = headers["usn"].orEmpty().trim()
        try {
            session.descriptionExecutor.execute {
                fetchAndReportDevice(session, normalizedLocation, usn)
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            // Discovery has already stopped or reached its deadline.
        }
    }

    private fun parseSsdpHeaders(response: String): Map<String, String>? {
        val lines = response.split(Regex("\\r?\\n"))
        val statusLine = lines.firstOrNull()?.trim().orEmpty()
        if (!statusLine.startsWith("HTTP/", ignoreCase = true) ||
            !Regex("\\s200(?:\\s|$)").containsMatchIn(statusLine)
        ) {
            return null
        }

        val headers = linkedMapOf<String, String>()
        lines.drop(1).forEach { line ->
            val separator = line.indexOf(':')
            if (separator <= 0) {
                return@forEach
            }
            val name = line.substring(0, separator).trim().lowercase(Locale.US)
            val value = line.substring(separator + 1).trim()
            if (name.isNotEmpty() && value.isNotEmpty() && name !in headers) {
                headers[name] = value
            }
        }
        return headers
    }

    private fun fetchAndReportDevice(
        session: Session,
        descriptionUrl: String,
        usn: String,
    ) {
        if (!isActive(session) || session.finished.get()) {
            return
        }
        runCatching {
            val xml = downloadDescription(descriptionUrl)
            val renderer = parseRendererDescription(xml) ?: return
            val serviceUrl = resolveServiceUrl(descriptionUrl, renderer)
            val id = renderer.udn.ifBlank { usn.substringBefore("::") }
                .ifBlank { descriptionUrl }
            val modelName = renderer.modelName.trim()
            val friendlyName =
                renderer.friendlyName.trim().ifBlank {
                    modelName.ifBlank { URL(descriptionUrl).host }
                }
            DlnaDevice(
                id = id,
                friendlyName = friendlyName,
                modelName = modelName,
                descriptionUrl = descriptionUrl,
                avTransportServiceType = renderer.serviceType,
                avTransportControlUrl = serviceUrl,
            )
        }.onSuccess { device ->
            reportDevice(session, device)
        }
    }

    private fun downloadDescription(location: String): ByteArray {
        val connection = URL(location).openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = true
            connection.connectTimeout = descriptionConnectTimeoutMs
            connection.readTimeout = descriptionReadTimeoutMs
            connection.requestMethod = "GET"
            connection.setRequestProperty("Accept", "text/xml, application/xml, */*")
            connection.setRequestProperty("Connection", "close")
            val status = connection.responseCode
            if (status !in 200..299) {
                throw IOException("Device description returned HTTP $status")
            }
            return connection.inputStream.use { input ->
                readLimited(input, maxDescriptionBytes)
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun parseRendererDescription(xml: ByteArray): ParsedRenderer? {
        rejectUnsafeXml(xml)
        val parser = Xml.newPullParser().apply {
            setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
            setInput(ByteArrayInputStream(xml), null)
        }
        val devices = ArrayDeque<DeviceDescription>()
        var service: ServiceDescription? = null
        var urlBase = ""
        var currentTag = ""
        var text = StringBuilder()
        var selected: DeviceDescription? = null

        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            when (event) {
                XmlPullParser.DOCDECL -> throw IOException("Device XML must not contain a DTD")
                XmlPullParser.START_TAG -> {
                    currentTag = parser.name.orEmpty()
                    text = StringBuilder()
                    when (currentTag.lowercase(Locale.US)) {
                        "device" -> devices.addLast(DeviceDescription())
                        "service" -> service = ServiceDescription()
                    }
                }
                XmlPullParser.TEXT, XmlPullParser.CDSECT -> text.append(parser.text.orEmpty())
                XmlPullParser.END_TAG -> {
                    val tag = parser.name.orEmpty().lowercase(Locale.US)
                    val value = text.toString().trim()
                    val currentDevice = devices.lastOrNull()
                    when {
                        service != null && tag == "servicetype" -> service?.serviceType = value
                        service != null && tag == "controlurl" -> service?.controlUrl = value
                        tag == "service" -> {
                            service?.let { currentDevice?.services?.add(it) }
                            service = null
                        }
                        service == null && currentDevice != null && tag == "devicetype" -> {
                            currentDevice.deviceType = value
                        }
                        service == null && currentDevice != null && tag == "friendlyname" -> {
                            currentDevice.friendlyName = value
                        }
                        service == null && currentDevice != null && tag == "modelname" -> {
                            currentDevice.modelName = value
                        }
                        service == null && currentDevice != null && tag == "udn" -> {
                            currentDevice.udn = value
                        }
                        devices.isEmpty() && tag == "urlbase" -> urlBase = value
                        tag == "device" -> {
                            val completed = devices.removeLastOrNull()
                            if (completed != null &&
                                isMediaRenderer(completed.deviceType) &&
                                completed.services.any {
                                    isAvTransportService(it.serviceType) &&
                                        it.controlUrl.isNotBlank()
                                }
                            ) {
                                selected = completed
                            }
                        }
                    }
                    currentTag = ""
                    text = StringBuilder()
                }
            }
            event = parser.next()
        }

        val device = selected ?: return null
        val avTransport =
            device.services.firstOrNull {
                isAvTransportService(it.serviceType) && it.controlUrl.isNotBlank()
            } ?: return null
        return ParsedRenderer(
            deviceType = device.deviceType,
            friendlyName = device.friendlyName,
            modelName = device.modelName,
            udn = device.udn,
            serviceType = avTransport.serviceType,
            controlUrl = avTransport.controlUrl,
            urlBase = urlBase,
        )
    }

    private fun resolveServiceUrl(
        descriptionUrl: String,
        renderer: ParsedRenderer,
    ): String {
        val description = URL(descriptionUrl)
        val base =
            renderer.urlBase.trim().takeIf { it.isNotEmpty() }?.let { candidate ->
                runCatching { URL(description, candidate) }.getOrNull()
            } ?: description
        val resolved = URL(base, renderer.controlUrl.trim())
        return normalizeHttpUrl(resolved.toExternalForm())
            ?: throw IOException("AVTransport control URL is not HTTP(S)")
    }

    private fun reportDevice(
        session: Session,
        device: DlnaDevice,
    ) {
        synchronized(session.callbackLock) {
            if (!isActive(session) || session.finished.get()) {
                return
            }
            val normalizedId = device.id.trim().lowercase(Locale.US)
            val normalizedControlUrl =
                normalizeHttpUrl(device.avTransportControlUrl)
                    ?.lowercase(Locale.US)
                    ?: device.avTransportControlUrl.lowercase(Locale.US)
            synchronized(session.deliveredIds) {
                if (normalizedId in session.deliveredIds ||
                    normalizedControlUrl in session.deliveredControlUrls
                ) {
                    return
                }
                session.deliveredIds += normalizedId
                session.deliveredControlUrls += normalizedControlUrl
            }
            mainHandler.post {
                if (isActive(session)) {
                    session.listener.onDeviceFound(device)
                }
            }
        }
    }

    private fun finish(
        session: Session,
        error: Throwable?,
    ) {
        synchronized(session.callbackLock) {
            if (session.cancelled.get() || !session.finished.compareAndSet(false, true)) {
                return
            }
            mainHandler.post {
                val shouldNotify =
                    synchronized(sessionLock) {
                        if (currentSession !== session || session.cancelled.get()) {
                            false
                        } else {
                            currentSession = null
                            true
                        }
                    }
                if (shouldNotify) {
                    session.listener.onCompleted(error)
                }
            }
        }
    }

    private fun isActive(session: Session): Boolean =
        !session.cancelled.get() && currentSession === session

    private fun isMediaRenderer(deviceType: String): Boolean =
        deviceType.trim().startsWith(mediaRendererTypePrefix, ignoreCase = true)

    private fun isAvTransportService(serviceType: String): Boolean =
        serviceType.trim().startsWith(avTransportTypePrefix, ignoreCase = true)

    private fun normalizeHttpUrl(rawUrl: String): String? =
        runCatching {
            val uri = URI(rawUrl.trim()).normalize()
            val scheme = uri.scheme?.lowercase(Locale.US)
            if ((scheme != "http" && scheme != "https") || uri.host.isNullOrBlank()) {
                return null
            }
            URI(
                scheme,
                uri.userInfo,
                uri.host,
                uri.port,
                uri.path.ifBlank { "/" },
                uri.query,
                null,
            ).toASCIIString()
        }.getOrNull()

    private fun rejectUnsafeXml(xml: ByteArray) {
        val preview = String(xml, StandardCharsets.ISO_8859_1).uppercase(Locale.US)
        if ("<!DOCTYPE" in preview || "<!ENTITY" in preview) {
            throw IOException("Device XML contains a prohibited DTD or entity declaration")
        }
    }

    private fun readLimited(
        input: java.io.InputStream,
        maximumBytes: Int,
    ): ByteArray {
        val output = ByteArrayOutputStream(minOf(maximumBytes, 16 * 1024))
        val buffer = ByteArray(8 * 1024)
        var total = 0
        while (true) {
            val count = input.read(buffer)
            if (count < 0) {
                return output.toByteArray()
            }
            total += count
            if (total > maximumBytes) {
                throw IOException("Device description is larger than $maximumBytes bytes")
            }
            output.write(buffer, 0, count)
        }
    }

    private companion object {
        const val ssdpMulticastAddress = "239.255.255.250"
        const val ssdpPort = 1900
        const val multicastLockTag = "ktv-dlna-discovery"
        const val searchWindowMs = 5_200L
        const val overallTimeoutMs = 7_000L
        const val searchRepeatDelayMs = 1_500L
        const val receivePollMs = 250
        const val descriptionConnectTimeoutMs = 1_800
        const val descriptionReadTimeoutMs = 2_200
        const val descriptionThreadCount = 4
        const val maxSsdpPacketBytes = 16 * 1024
        const val maxDescriptionBytes = 1024 * 1024
        const val maxDescriptionLocations = 48
        const val mediaRendererTypePrefix = "urn:schemas-upnp-org:device:MediaRenderer:"
        const val avTransportTypePrefix = "urn:schemas-upnp-org:service:AVTransport:"

        val searchTargets =
            listOf(
                "urn:schemas-upnp-org:device:MediaRenderer:1",
                "urn:schemas-upnp-org:service:AVTransport:1",
                "ssdp:all",
            )
    }
}
