package com.virjay.ktv.cast

import android.os.Handler
import android.os.Looper
import android.util.Xml
import org.xmlpull.v1.XmlPullParser
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.max

internal data class DlnaPlaybackStatus(
    val isPlaying: Boolean,
    val isBuffering: Boolean,
    val isCompleted: Boolean,
    val positionMs: Long,
    val durationMs: Long,
    val hasMedia: Boolean,
)

internal class DlnaAvTransportClient(
    controlUrl: String,
    private val serviceType: String,
) : Closeable {
    constructor(device: DlnaDevice) : this(
        controlUrl = device.avTransportControlUrl,
        serviceType = device.avTransportServiceType,
    )

    private class SoapException(message: String) : IOException(message)

    private val endpoint = validateEndpoint(controlUrl)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val closed = AtomicBoolean(false)
    private val activeConnection = AtomicReference<HttpURLConnection?>()
    private val executor: ExecutorService =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "ktv-dlna-avtransport").apply { isDaemon = true }
        }

    init {
        require(avTransportServiceType.matches(serviceType)) {
            "Invalid AVTransport service type"
        }
    }

    fun setMedia(
        uri: String,
        title: String,
        positionMs: Long,
        autoplay: Boolean,
        callback: (Result<Unit>) -> Unit,
    ) {
        submit(callback) {
            val mediaUri = validateMediaUri(uri)
            val metadata = buildDidlMetadata(mediaUri, title)
            soapRequest(
                action = "SetAVTransportURI",
                arguments =
                    linkedMapOf(
                        "InstanceID" to "0",
                        "CurrentURI" to mediaUri,
                        "CurrentURIMetaData" to metadata,
                    ),
            )
            if (positionMs > 0L) {
                val directSeekFailure = runCatching { seekWithFallback(positionMs) }.exceptionOrNull()
                if (directSeekFailure != null) {
                    // Some renderers only accept Seek after playback has entered PLAYING.
                    playNow()
                    try {
                        seekWithFallback(positionMs)
                    } catch (error: Throwable) {
                        error.addSuppressed(directSeekFailure)
                        throw error
                    }
                    if (!autoplay) {
                        pauseNow()
                    }
                } else if (autoplay) {
                    playNow()
                }
            } else if (autoplay) {
                playNow()
            }
        }
    }

    fun play(callback: (Result<Unit>) -> Unit) {
        submit(callback) { playNow() }
    }

    fun pause(callback: (Result<Unit>) -> Unit) {
        submit(callback) { pauseNow() }
    }

    fun seek(
        positionMs: Long,
        callback: (Result<Unit>) -> Unit,
    ) {
        submit(callback) {
            require(positionMs >= 0L) { "positionMs must not be negative" }
            seekWithFallback(positionMs)
        }
    }

    fun stop(callback: (Result<Unit>) -> Unit) {
        submit(callback) {
            soapRequest(
                action = "Stop",
                arguments = linkedMapOf("InstanceID" to "0"),
            )
        }
    }

    fun getStatus(callback: (Result<DlnaPlaybackStatus>) -> Unit) {
        submit(callback) {
            val transportInfo =
                soapRequest(
                    action = "GetTransportInfo",
                    arguments = linkedMapOf("InstanceID" to "0"),
                )
            val positionInfo =
                soapRequest(
                    action = "GetPositionInfo",
                    arguments = linkedMapOf("InstanceID" to "0"),
                )

            val state =
                transportInfo["currenttransportstate"]
                    ?.trim()
                    ?.uppercase(Locale.US)
                    .orEmpty()
            val positionMs = parseUpnpTime(positionInfo["reltime"])
            val durationMs = parseUpnpTime(positionInfo["trackduration"])
            val trackUri = positionInfo["trackuri"].orEmpty().trim()
            val playing = state == "PLAYING"
            val buffering = state == "TRANSITIONING" || state == "BUFFERING"
            val hasMedia =
                state != "NO_MEDIA_PRESENT" &&
                    (trackUri.isNotEmpty() ||
                        durationMs > 0L ||
                        playing ||
                        buffering ||
                        state == "PAUSED_PLAYBACK" ||
                        state == "PAUSED_RECORDING")
            val completed =
                state == "STOPPED" &&
                    durationMs > 0L &&
                    positionMs >= max(0L, durationMs - completionToleranceMs)
            DlnaPlaybackStatus(
                isPlaying = playing,
                isBuffering = buffering,
                isCompleted = completed,
                positionMs = positionMs,
                durationMs = durationMs,
                hasMedia = hasMedia,
            )
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) {
            return
        }
        activeConnection.getAndSet(null)?.disconnect()
        executor.shutdownNow()
    }

    private fun playNow() {
        soapRequest(
            action = "Play",
            arguments =
                linkedMapOf(
                    "InstanceID" to "0",
                    "Speed" to "1",
                ),
        )
    }

    private fun pauseNow() {
        soapRequest(
            action = "Pause",
            arguments = linkedMapOf("InstanceID" to "0"),
        )
    }

    private fun seekWithFallback(positionMs: Long) {
        val target = formatUpnpTime(positionMs)
        val relativeFailure =
            runCatching {
                sendSeek(unit = "REL_TIME", target = target)
            }.exceptionOrNull()
        if (relativeFailure == null) {
            return
        }

        try {
            sendSeek(unit = "ABS_TIME", target = target)
        } catch (absoluteFailure: Throwable) {
            absoluteFailure.addSuppressed(relativeFailure)
            throw IOException(
                "电视不支持跳转到 ${target}（REL_TIME 和 ABS_TIME 均失败）",
                absoluteFailure,
            )
        }
    }

    private fun sendSeek(
        unit: String,
        target: String,
    ) {
        soapRequest(
            action = "Seek",
            arguments =
                linkedMapOf(
                    "InstanceID" to "0",
                    "Unit" to unit,
                    "Target" to target,
                ),
        )
    }

    private fun soapRequest(
        action: String,
        arguments: LinkedHashMap<String, String>,
    ): Map<String, String> {
        check(!closed.get()) { "DLNA client is closed" }
        val requestBody = buildSoapEnvelope(action, arguments)
        val requestBytes = requestBody.toByteArray(StandardCharsets.UTF_8)
        val connection = endpoint.openConnection() as HttpURLConnection
        if (!activeConnection.compareAndSet(null, connection)) {
            connection.disconnect()
            throw IllegalStateException("Another DLNA request is already active")
        }

        try {
            connection.requestMethod = "POST"
            connection.instanceFollowRedirects = false
            connection.connectTimeout = connectTimeoutMs
            connection.readTimeout = readTimeoutMs
            connection.doOutput = true
            connection.useCaches = false
            connection.setRequestProperty("Content-Type", "text/xml; charset=\"utf-8\"")
            connection.setRequestProperty("SOAPACTION", "\"$serviceType#$action\"")
            connection.setRequestProperty("Connection", "close")
            connection.setFixedLengthStreamingMode(requestBytes.size)
            connection.outputStream.use { output ->
                output.write(requestBytes)
            }

            val statusCode = connection.responseCode
            val responseBytes =
                (if (statusCode in 200..299) {
                    connection.inputStream
                } else {
                    connection.errorStream
                })?.use { input -> readLimited(input, maxSoapResponseBytes) } ?: ByteArray(0)
            val fields =
                if (responseBytes.isEmpty()) {
                    emptyMap()
                } else {
                    parseSoapFields(responseBytes)
                }
            val fault = buildSoapFault(action, statusCode, fields, connection.responseMessage)
            if (fault != null) {
                throw fault
            }
            return fields
        } finally {
            activeConnection.compareAndSet(connection, null)
            connection.disconnect()
        }
    }

    private fun buildSoapFault(
        action: String,
        statusCode: Int,
        fields: Map<String, String>,
        responseMessage: String?,
    ): Throwable? {
        val upnpCode = fields["errorcode"].orEmpty().trim()
        val upnpDescription = fields["errordescription"].orEmpty().trim()
        val faultString = fields["faultstring"].orEmpty().trim()
        val hasFault = upnpCode.isNotEmpty() || upnpDescription.isNotEmpty() || faultString.isNotEmpty()
        if (statusCode in 200..299 && !hasFault) {
            return null
        }

        val detail =
            when {
                upnpDescription.isNotEmpty() && upnpCode.isNotEmpty() -> {
                    "$upnpDescription (UPnP $upnpCode)"
                }
                upnpDescription.isNotEmpty() -> upnpDescription
                faultString.isNotEmpty() && upnpCode.isNotEmpty() -> {
                    "$faultString (UPnP $upnpCode)"
                }
                faultString.isNotEmpty() -> faultString
                upnpCode.isNotEmpty() -> "UPnP error $upnpCode"
                else -> {
                    val reason = responseMessage?.takeIf { it.isNotBlank() }
                    "HTTP $statusCode${reason?.let { " $it" }.orEmpty()}"
                }
            }
        return SoapException("AVTransport $action failed: $detail")
    }

    private fun buildSoapEnvelope(
        action: String,
        arguments: LinkedHashMap<String, String>,
    ): String =
        buildString {
            append("<?xml version=\"1.0\" encoding=\"utf-8\"?>")
            append(
                "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
                    "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">",
            )
            append("<s:Body><u:")
            append(action)
            append(" xmlns:u=\"")
            append(xmlEscape(serviceType))
            append("\">")
            arguments.forEach { (name, value) ->
                append('<').append(name).append('>')
                append(xmlEscape(value))
                append("</").append(name).append('>')
            }
            append("</u:").append(action).append("></s:Body></s:Envelope>")
        }

    private fun buildDidlMetadata(
        mediaUri: String,
        title: String,
    ): String =
        buildString {
            append(
                "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
                    "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
                    "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">",
            )
            append("<item id=\"0\" parentID=\"-1\" restricted=\"1\">")
            append("<dc:title>").append(xmlEscape(title.ifBlank { "麦麦KTV" }))
            append("</dc:title>")
            append("<upnp:class>object.item.videoItem</upnp:class>")
            append("<res protocolInfo=\"http-get:*:video/mp4:")
            append(xmlEscape(dlnaContentFeatures))
            append("\">")
            append(xmlEscape(mediaUri))
            append("</res></item></DIDL-Lite>")
        }

    private fun parseSoapFields(xml: ByteArray): Map<String, String> {
        rejectUnsafeXml(xml)
        val parser = Xml.newPullParser().apply {
            setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, true)
            setInput(ByteArrayInputStream(xml), null)
        }
        val names = ArrayDeque<String>()
        val values = ArrayDeque<StringBuilder>()
        val fields = linkedMapOf<String, String>()

        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            when (event) {
                XmlPullParser.DOCDECL -> throw IOException("SOAP XML must not contain a DTD")
                XmlPullParser.START_TAG -> {
                    names.addLast(parser.name.orEmpty().lowercase(Locale.US))
                    values.addLast(StringBuilder())
                }
                XmlPullParser.TEXT, XmlPullParser.CDSECT -> {
                    values.lastOrNull()?.append(parser.text.orEmpty())
                }
                XmlPullParser.END_TAG -> {
                    val name = names.removeLastOrNull().orEmpty()
                    val value = values.removeLastOrNull()?.toString()?.trim().orEmpty()
                    if (name.isNotEmpty() && value.isNotEmpty()) {
                        fields[name] = value
                    }
                }
            }
            event = parser.next()
        }
        return fields
    }

    private fun <T> submit(
        callback: (Result<T>) -> Unit,
        operation: () -> T,
    ) {
        if (closed.get()) {
            mainHandler.post {
                callback(Result.failure(IllegalStateException("DLNA client is closed")))
            }
            return
        }

        try {
            executor.execute {
                val result =
                    runCatching {
                        check(!closed.get()) { "DLNA client is closed" }
                        operation()
                    }
                mainHandler.post {
                    if (!closed.get()) {
                        callback(result)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            mainHandler.post {
                callback(Result.failure(IllegalStateException("DLNA client is closed")))
            }
        }
    }

    private fun validateEndpoint(rawUrl: String): URL {
        val uri =
            runCatching { URI(rawUrl.trim()).normalize() }.getOrElse {
                throw IllegalArgumentException("Invalid AVTransport control URL", it)
            }
        require(
            (uri.scheme.equals("http", ignoreCase = true) ||
                uri.scheme.equals("https", ignoreCase = true)) &&
                !uri.host.isNullOrBlank(),
        ) {
            "AVTransport control URL must be an absolute HTTP(S) URL"
        }
        return uri.toURL()
    }

    private fun validateMediaUri(rawUri: String): String {
        val uri =
            runCatching { URI(rawUri.trim()) }.getOrElse {
                throw IllegalArgumentException("Invalid media URI", it)
            }
        require(
            (uri.scheme.equals("http", ignoreCase = true) ||
                uri.scheme.equals("https", ignoreCase = true)) &&
                !uri.host.isNullOrBlank(),
        ) {
            "Media URI must be an absolute HTTP(S) URL"
        }
        return uri.toASCIIString()
    }

    private fun parseUpnpTime(rawValue: String?): Long {
        val value = rawValue?.trim().orEmpty()
        if (value.isEmpty() || value.equals("NOT_IMPLEMENTED", ignoreCase = true)) {
            return 0L
        }
        val parts = value.split(':')
        if (parts.size < 2) {
            return 0L
        }
        val secondsParts = parts.last().split('.', limit = 2)
        val wholeSeconds = secondsParts[0].toLongOrNull() ?: return 0L
        if (wholeSeconds !in 0..59) {
            return 0L
        }
        var totalSeconds = 0L
        parts.dropLast(1).forEachIndexed { index, component ->
            val number = component.toLongOrNull() ?: return 0L
            if (number < 0L || (index > 0 && number > 59L)) {
                return 0L
            }
            if (totalSeconds > (Long.MAX_VALUE - number) / 60L) {
                return Long.MAX_VALUE
            }
            totalSeconds = totalSeconds * 60L + number
        }
        if (totalSeconds > (Long.MAX_VALUE - wholeSeconds) / 60L) {
            return Long.MAX_VALUE
        }
        totalSeconds = totalSeconds * 60L + wholeSeconds
        val fractionMs =
            secondsParts.getOrNull(1)
                ?.take(3)
                ?.padEnd(3, '0')
                ?.toLongOrNull()
                ?: 0L
        return if (totalSeconds > (Long.MAX_VALUE - fractionMs) / 1000L) {
            Long.MAX_VALUE
        } else {
            totalSeconds * 1000L + fractionMs
        }
    }

    private fun formatUpnpTime(positionMs: Long): String {
        val clampedMs = positionMs.coerceAtLeast(0L)
        val totalSeconds = clampedMs / 1000L
        val hours = totalSeconds / 3600L
        val minutes = (totalSeconds % 3600L) / 60L
        val seconds = totalSeconds % 60L
        return String.format(Locale.US, "%02d:%02d:%02d", hours, minutes, seconds)
    }

    private fun xmlEscape(value: String): String =
        buildString(value.length) {
            var offset = 0
            while (offset < value.length) {
                val codePoint = value.codePointAt(offset)
                offset += Character.charCount(codePoint)
                when (codePoint) {
                    '&'.code -> append("&amp;")
                    '<'.code -> append("&lt;")
                    '>'.code -> append("&gt;")
                    '"'.code -> append("&quot;")
                    '\''.code -> append("&apos;")
                    0x9, 0xA, 0xD -> appendCodePoint(codePoint)
                    in 0x20..0xD7FF, in 0xE000..0xFFFD, in 0x10000..0x10FFFF -> {
                        appendCodePoint(codePoint)
                    }
                    else -> append('\uFFFD')
                }
            }
        }

    private fun rejectUnsafeXml(xml: ByteArray) {
        val preview = String(xml, StandardCharsets.ISO_8859_1).uppercase(Locale.US)
        if ("<!DOCTYPE" in preview || "<!ENTITY" in preview) {
            throw IOException("SOAP XML contains a prohibited DTD or entity declaration")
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
                throw IOException("SOAP response is larger than $maximumBytes bytes")
            }
            output.write(buffer, 0, count)
        }
    }

    private companion object {
        const val connectTimeoutMs = 3_000
        const val readTimeoutMs = 5_000
        const val maxSoapResponseBytes = 512 * 1024
        const val completionToleranceMs = 1_500L
        const val dlnaContentFeatures =
            "DLNA.ORG_OP=01;DLNA.ORG_CI=0;" +
                "DLNA.ORG_FLAGS=01700000000000000000000000000000"

        val avTransportServiceType =
            Regex(
                "urn:schemas-upnp-org:service:AVTransport:[0-9]+",
                RegexOption.IGNORE_CASE,
            )
    }
}
