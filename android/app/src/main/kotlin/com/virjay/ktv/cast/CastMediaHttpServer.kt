package com.virjay.ktv.cast

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import kotlin.concurrent.thread

internal data class CastMediaUrls(
    val original: String,
    val accompaniment: String,
)

internal class CastMediaRegistration internal constructor(
    val urls: CastMediaUrls,
    internal val routePaths: Set<String>,
) {
    internal val lock = Any()
    internal var activeRequests = 0
    internal var isUnregistered = false
    internal var releaseAction: (() -> Unit)? = null
}

internal class CastMediaHttpServer {
    private data class Route(
        val file: File,
        val registration: CastMediaRegistration,
    )

    private val routes = ConcurrentHashMap<String, Route>()
    private val activeSockets = ConcurrentHashMap.newKeySet<Socket>()
    private val clientSlots = Semaphore(maxConcurrentClients)
    private val clientExecutor = Executors.newFixedThreadPool(maxConcurrentClients)
    private val serverSocket = ServerSocket(0)

    @Volatile
    private var running = true

    init {
        thread(name = "ktv-cast-http", isDaemon = true) {
            while (running) {
                try {
                    val socket = serverSocket.accept()
                    if (!clientSlots.tryAcquire()) {
                        socket.close()
                        continue
                    }
                    activeSockets += socket
                    try {
                        clientExecutor.execute {
                            try {
                                handle(socket)
                            } finally {
                                activeSockets -= socket
                                clientSlots.release()
                            }
                        }
                    } catch (error: Exception) {
                        activeSockets -= socket
                        clientSlots.release()
                        runCatching { socket.close() }
                        throw error
                    }
                } catch (_: Exception) {
                    if (running) {
                        continue
                    }
                }
            }
        }
    }

    fun register(
        media: PreparedCastMedia,
        remoteHost: String? = null,
    ): CastMediaRegistration {
        val token = UUID.randomUUID().toString().replace("-", "")
        val originalPath = "/$token/original.mp4"
        val accompanimentPath = "/$token/accompaniment.mp4"
        val host = findLanAddress(remoteHost).hostAddress ?: error("无法确定手机的局域网地址")
        val baseUrl = "http://$host:${serverSocket.localPort}"
        val registration =
            CastMediaRegistration(
                urls =
                    CastMediaUrls(
                        original = "$baseUrl$originalPath",
                        accompaniment = "$baseUrl$accompanimentPath",
                    ),
                routePaths = setOf(originalPath, accompanimentPath),
            )
        routes[originalPath] = Route(media.originalFile, registration)
        routes[accompanimentPath] = Route(media.accompanimentFile, registration)
        return registration
    }

    fun unregister(
        registration: CastMediaRegistration,
        onReleased: () -> Unit,
    ) {
        registration.routePaths.forEach { path ->
            routes.computeIfPresent(path) { _, route ->
                if (route.registration === registration) null else route
            }
        }
        var releaseNow = false
        synchronized(registration.lock) {
            if (registration.isUnregistered) {
                return
            }
            registration.isUnregistered = true
            if (registration.activeRequests == 0) {
                releaseNow = true
            } else {
                registration.releaseAction = onReleased
            }
        }
        if (releaseNow) {
            onReleased()
        }
    }

    fun hasRoutes(): Boolean = routes.isNotEmpty()

    private fun acquireRoute(path: String): Route? {
        val route = routes[path] ?: return null
        synchronized(route.registration.lock) {
            if (route.registration.isUnregistered || routes[path] !== route) {
                return null
            }
            route.registration.activeRequests += 1
        }
        return route
    }

    private fun releaseRoute(route: Route) {
        var releaseAction: (() -> Unit)? = null
        synchronized(route.registration.lock) {
            route.registration.activeRequests -= 1
            check(route.registration.activeRequests >= 0)
            if (route.registration.isUnregistered && route.registration.activeRequests == 0) {
                releaseAction = route.registration.releaseAction
                route.registration.releaseAction = null
            }
        }
        releaseAction?.invoke()
    }

    private inline fun <T> withRoute(
        path: String,
        block: (Route) -> T,
    ): T? {
        val route = acquireRoute(path) ?: return null
        return try {
            block(route)
        } finally {
            releaseRoute(route)
        }
    }

    private fun writeNotFound(output: BufferedOutputStream) {
        writeError(output, 404, "Not Found")
    }

    private fun writeTooManyHeaders(output: BufferedOutputStream) {
        writeError(output, 431, "Request Header Fields Too Large")
    }

    private fun writeMethodNotAllowed(output: BufferedOutputStream) {
        writeError(output, 405, "Method Not Allowed")
    }

    private fun writeOptions(output: BufferedOutputStream) {
        writeHeaders(
            output = output,
            statusCode = 204,
            reason = "No Content",
            contentLength = 0,
            contentRange = null,
            contentType = null,
        )
        output.flush()
    }

    fun close() {
        running = false
        routes.clear()
        runCatching { serverSocket.close() }
        activeSockets.forEach { socket -> runCatching { socket.close() } }
        activeSockets.clear()
        clientExecutor.shutdownNow()
    }

    private fun handle(socket: Socket) {
        socket.use { activeSocket ->
            activeSocket.soTimeout = 15_000
            val input = BufferedInputStream(activeSocket.getInputStream())
            val output = BufferedOutputStream(activeSocket.getOutputStream())
            val requestLine = readAsciiLine(input) ?: return
            val requestParts = requestLine.split(' ')
            if (requestParts.size < 2) {
                writeError(output, 400, "Bad Request")
                return
            }
            val method = requestParts[0].uppercase()
            val requestPath = requestParts[1].substringBefore('?')
            val headers = mutableMapOf<String, String>()
            var headerCount = 0
            while (true) {
                val line = readAsciiLine(input) ?: break
                if (line.isEmpty()) {
                    break
                }
                headerCount += 1
                if (headerCount > maxHeaderCount) {
                    writeTooManyHeaders(output)
                    return
                }
                val separator = line.indexOf(':')
                if (separator > 0) {
                    headers[line.substring(0, separator).trim().lowercase()] =
                        line.substring(separator + 1).trim()
                }
            }
            if (method == "OPTIONS") {
                writeOptions(output)
                return
            }
            if (method != "GET" && method != "HEAD") {
                writeMethodNotAllowed(output)
                return
            }
            val served =
                withRoute(requestPath) { route ->
                    if (!route.file.isFile) {
                        writeNotFound(output)
                        return@withRoute
                    }
                    serveFile(
                        file = route.file,
                        rangeHeader = headers["range"],
                        includeBody = method == "GET",
                        output = output,
                    )
                }
            if (served == null) {
                writeNotFound(output)
                return
            }
        }
    }

    private fun serveFile(
        file: File,
        rangeHeader: String?,
        includeBody: Boolean,
        output: BufferedOutputStream,
    ) {
        val fileLength = file.length()
        val range = parseRange(rangeHeader, fileLength)
        if (rangeHeader != null && range == null) {
            writeHeaders(
                output,
                statusCode = 416,
                reason = "Range Not Satisfiable",
                contentLength = 0,
                contentRange = "bytes */$fileLength",
                contentType = "video/mp4",
            )
            output.flush()
            return
        }
        val start = range?.first ?: 0L
        val end = range?.last ?: (fileLength - 1L)
        val responseLength = if (fileLength == 0L) 0L else end - start + 1L
        writeHeaders(
            output,
            statusCode = if (range == null) 200 else 206,
            reason = if (range == null) "OK" else "Partial Content",
            contentLength = responseLength,
            contentRange = range?.let { "bytes $start-$end/$fileLength" },
            contentType = "video/mp4",
        )
        if (includeBody && responseLength > 0L) {
            RandomAccessFile(file, "r").use { source ->
                source.seek(start)
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                var remaining = responseLength
                while (remaining > 0L) {
                    val count = source.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                    if (count <= 0) {
                        break
                    }
                    output.write(buffer, 0, count)
                    remaining -= count
                }
            }
        }
        output.flush()
    }

    private fun parseRange(value: String?, fileLength: Long): LongRange? {
        if (value == null || fileLength <= 0L) {
            return null
        }
        val match = rangePattern.matchEntire(value.trim()) ?: return null
        val startText = match.groupValues[1]
        val endText = match.groupValues[2]
        if (startText.isEmpty()) {
            val suffixLength = endText.toLongOrNull()?.coerceAtMost(fileLength) ?: return null
            if (suffixLength <= 0L) {
                return null
            }
            return (fileLength - suffixLength)..(fileLength - 1L)
        }
        val start = startText.toLongOrNull() ?: return null
        val end =
            if (endText.isEmpty()) {
                fileLength - 1L
            } else {
                endText.toLongOrNull()?.coerceAtMost(fileLength - 1L) ?: return null
            }
        return if (start in 0 until fileLength && end >= start) start..end else null
    }

    private fun writeError(output: BufferedOutputStream, statusCode: Int, reason: String) {
        writeHeaders(output, statusCode, reason, 0, null, "text/plain")
        output.flush()
    }

    private fun writeHeaders(
        output: BufferedOutputStream,
        statusCode: Int,
        reason: String,
        contentLength: Long,
        contentRange: String?,
        contentType: String?,
    ) {
        val headers = buildString {
            append("HTTP/1.1 $statusCode $reason\r\n")
            append("Content-Length: $contentLength\r\n")
            append("Accept-Ranges: bytes\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            append("Access-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n")
            append(
                "Access-Control-Allow-Headers: Range, Content-Type, " +
                    "transferMode.dlna.org, contentFeatures.dlna.org\r\n",
            )
            append(
                "Access-Control-Expose-Headers: Accept-Ranges, Content-Length, Content-Range, " +
                    "transferMode.dlna.org, contentFeatures.dlna.org\r\n",
            )
            append("Connection: close\r\n")
            if (contentType != null) {
                append("Content-Type: $contentType\r\n")
            }
            if (contentType == "video/mp4") {
                append("transferMode.dlna.org: Streaming\r\n")
                append("contentFeatures.dlna.org: $dlnaContentFeatures\r\n")
            }
            if (contentRange != null) {
                append("Content-Range: $contentRange\r\n")
            }
            append("\r\n")
        }
        output.write(headers.toByteArray(StandardCharsets.US_ASCII))
    }

    private fun readAsciiLine(input: BufferedInputStream): String? {
        val bytes = ArrayList<Byte>()
        while (bytes.size < maxHeaderLineLength) {
            val value = input.read()
            if (value == -1) {
                return if (bytes.isEmpty()) null else bytes.toByteArray().toString(StandardCharsets.US_ASCII)
            }
            if (value == '\n'.code) {
                break
            }
            if (value != '\r'.code) {
                bytes += value.toByte()
            }
        }
        return bytes.toByteArray().toString(StandardCharsets.US_ASCII)
    }

    private fun findLanAddress(remoteHost: String?): InetAddress {
        findRoutedLanAddress(remoteHost)?.let { return it }
        val candidates =
            NetworkInterface.getNetworkInterfaces().toList()
                .filter { it.isUp && !it.isLoopback }
                .flatMap { network ->
                    network.inetAddresses.toList().map { address -> network.name to address }
                }.filter { (_, address) ->
                    address is Inet4Address && !address.isLoopbackAddress && address.isSiteLocalAddress
                }.sortedBy { (name, _) ->
                    when {
                        name.startsWith("wlan") -> 0
                        name.startsWith("eth") -> 1
                        else -> 2
                    }
                }
        return candidates.firstOrNull()?.second
            ?: error("未找到可供电视访问的局域网 IPv4 地址")
    }

    private fun findRoutedLanAddress(remoteHost: String?): Inet4Address? {
        val normalizedHost = remoteHost?.trim()?.takeIf(String::isNotEmpty) ?: return null
        val remoteAddresses =
            runCatching { InetAddress.getAllByName(normalizedHost) }.getOrNull() ?: return null
        return remoteAddresses.asSequence()
            .filterIsInstance<Inet4Address>()
            .mapNotNull { remoteAddress ->
                runCatching {
                    DatagramSocket().use { socket ->
                        socket.connect(remoteAddress, routeProbePort)
                        socket.localAddress as? Inet4Address
                    }
                }.getOrNull()
            }.firstOrNull { localAddress ->
                !localAddress.isAnyLocalAddress &&
                    !localAddress.isLoopbackAddress &&
                    localAddress.isSiteLocalAddress
            }
    }

    companion object {
        private const val maxHeaderLineLength = 8192
        private const val maxHeaderCount = 64
        private const val maxConcurrentClients = 8
        private const val routeProbePort = 9
        private const val dlnaContentFeatures =
            "DLNA.ORG_OP=01;DLNA.ORG_CI=0;" +
                "DLNA.ORG_FLAGS=01700000000000000000000000000000"
        private val rangePattern = Regex("bytes=(\\d*)-(\\d*)", RegexOption.IGNORE_CASE)
    }
}
