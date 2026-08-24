package com.virjay.ktv.cast

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.interfaces.IMedia
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.util.UUID
import java.util.concurrent.CancellationException
import kotlin.math.abs

internal enum class CastAudioMode {
    ORIGINAL,
    ACCOMPANIMENT,
}

internal data class PreparedCastMedia(
    val directory: File,
    val originalFile: File,
    val accompanimentFile: File,
) {
    fun delete() {
        directory.deleteRecursively()
    }
}

private data class VlcMediaProfile(
    val audioTrackCount: Int,
    val resolvedSourcePath: String,
    val materializedSourceFile: File?,
    val videoPlan: CastVideoPlan,
)

private data class CastVideoPlan(
    val transcode: Boolean,
    val targetWidth: Int,
    val targetHeight: Int,
)

private enum class VlcExportKind {
    MULTI_TRACK,
    LEFT_CHANNEL,
    RIGHT_CHANNEL,
}

private data class VlcExportSpec(
    val sourcePath: String,
    val tempFile: File,
    val finalFile: File,
    val kind: VlcExportKind,
    val mode: CastAudioMode,
    val pitchSemitones: Int,
    val expectedAudioTrackCount: Int,
    val videoPlan: CastVideoPlan,
)

private interface CancellableVlcJob {
    fun cancel(onStopped: () -> Unit)
}

internal class CastMediaPreparer(
    private val context: Context,
    private val onProgress: (Int) -> Unit,
) {
    private var activeJob: CancellableVlcJob? = null
    private var activeDirectory: File? = null
    private var requestGeneration = 0

    fun prepare(
        sourcePath: String,
        pitchShiftSemitones: Int,
        onSuccess: (PreparedCastMedia) -> Unit,
        onError: (Throwable) -> Unit,
    ) {
        check(Looper.myLooper() == Looper.getMainLooper()) {
            "Cast media preparation must start on the main thread"
        }
        cancel()
        val generation = ++requestGeneration
        val outputDirectory =
            File(context.cacheDir, "cast_media/${UUID.randomUUID()}").apply {
                check(mkdirs()) { "无法创建投屏媒体缓存目录" }
            }
        activeDirectory = outputDirectory
        onProgress(0)
        lateinit var probe: VlcMediaProbe
        probe =
            VlcMediaProbe(
                context = context,
                sourcePath = sourcePath,
                outputDirectory = outputDirectory,
                callback =
                    object : VlcMediaProbe.Callback {
                        override fun onComplete(profile: VlcMediaProfile) {
                            if (generation != requestGeneration) {
                                outputDirectory.deleteRecursively()
                                return
                            }
                            activeJob = null
                            exportVariants(
                                generation = generation,
                                profile = profile,
                                pitchShiftSemitones = pitchShiftSemitones,
                                outputDirectory = outputDirectory,
                                onSuccess = onSuccess,
                                onError = onError,
                            )
                        }

                        override fun onError(message: String) {
                            fail(
                                generation,
                                outputDirectory,
                                IllegalStateException(message),
                                onError,
                            )
                        }
                    },
            )
        activeJob = probe
        probe.start()
    }

    fun cancel() {
        requestGeneration += 1
        val job = activeJob
        val directory = activeDirectory
        activeJob = null
        activeDirectory = null
        if (job == null) {
            directory?.deleteRecursively()
        } else {
            job.cancel {
                directory?.deleteRecursively()
            }
        }
    }

    private fun exportVariants(
        generation: Int,
        profile: VlcMediaProfile,
        pitchShiftSemitones: Int,
        outputDirectory: File,
        onSuccess: (PreparedCastMedia) -> Unit,
        onError: (Throwable) -> Unit,
    ) {
        val originalFile = File(outputDirectory, "original.mp4")
        val accompanimentFile = File(outputDirectory, "accompaniment.mp4")
        exportVariant(
            generation = generation,
            spec =
                buildExportSpec(
                    sourcePath = profile.resolvedSourcePath,
                    outputFile = originalFile,
                    profile = profile,
                    mode = CastAudioMode.ORIGINAL,
                    pitchShiftSemitones = pitchShiftSemitones,
                ),
            progressStart = 0,
            progressSpan = 50,
            onComplete = {
                exportVariant(
                    generation = generation,
                    spec =
                        buildExportSpec(
                            sourcePath = profile.resolvedSourcePath,
                            outputFile = accompanimentFile,
                            profile = profile,
                            mode = CastAudioMode.ACCOMPANIMENT,
                            pitchShiftSemitones = pitchShiftSemitones,
                        ),
                    progressStart = 50,
                    progressSpan = 50,
                    onComplete = innerComplete@{
                        if (generation != requestGeneration) {
                            outputDirectory.deleteRecursively()
                            return@innerComplete
                        }
                        activeJob = null
                        activeDirectory = null
                        profile.materializedSourceFile?.delete()
                        onProgress(100)
                        onSuccess(
                            PreparedCastMedia(
                                directory = outputDirectory,
                                originalFile = originalFile,
                                accompanimentFile = accompanimentFile,
                            ),
                        )
                    },
                    onError = { message ->
                        fail(
                            generation,
                            outputDirectory,
                            IllegalStateException(message),
                            onError,
                        )
                    },
                )
            },
            onError = { message ->
                fail(
                    generation,
                    outputDirectory,
                    IllegalStateException(message),
                    onError,
                )
            },
        )
    }

    private fun exportVariant(
        generation: Int,
        spec: VlcExportSpec,
        progressStart: Int,
        progressSpan: Int,
        onComplete: () -> Unit,
        onError: (String) -> Unit,
    ) {
        if (generation != requestGeneration) {
            return
        }
        lateinit var exporter: VlcFinalMediaExporter
        exporter =
            VlcFinalMediaExporter(
                context = context,
                spec = spec,
                callback =
                    object : VlcFinalMediaExporter.Callback {
                        override fun onProgress(positionMs: Long, durationMs: Long) {
                            if (generation != requestGeneration || durationMs <= 0L) {
                                return
                            }
                            val variantProgress =
                                (positionMs.coerceIn(0L, durationMs) * progressSpan / durationMs).toInt()
                            onProgress((progressStart + variantProgress).coerceIn(0, 100))
                        }

                        override fun onComplete(file: File) {
                            if (generation != requestGeneration) {
                                file.delete()
                                return
                            }
                            activeJob = null
                            onProgress(progressStart + progressSpan)
                            onComplete()
                        }

                        override fun onError(message: String) {
                            if (generation == requestGeneration) {
                                onError(message)
                            }
                        }
                    },
            )
        activeJob = exporter
        exporter.start()
    }

    private fun buildExportSpec(
        sourcePath: String,
        outputFile: File,
        profile: VlcMediaProfile,
        mode: CastAudioMode,
        pitchShiftSemitones: Int,
    ): VlcExportSpec {
        val kind =
            if (profile.audioTrackCount > 1) {
                VlcExportKind.MULTI_TRACK
            } else if (mode == CastAudioMode.ACCOMPANIMENT) {
                VlcExportKind.LEFT_CHANNEL
            } else {
                VlcExportKind.RIGHT_CHANNEL
            }
        return VlcExportSpec(
            sourcePath = sourcePath,
            tempFile = File(outputFile.parentFile, ".${outputFile.name}.part"),
            finalFile = outputFile,
            kind = kind,
            mode = mode,
            pitchSemitones = pitchShiftSemitones.coerceIn(-6, 6),
            expectedAudioTrackCount = profile.audioTrackCount,
            videoPlan = profile.videoPlan,
        )
    }

    private fun fail(
        generation: Int,
        directory: File,
        error: Throwable,
        onError: (Throwable) -> Unit,
    ) {
        directory.deleteRecursively()
        if (generation != requestGeneration) {
            return
        }
        activeJob = null
        activeDirectory = null
        onError(error)
    }
}

private class VlcMediaProbe(
    context: Context,
    private val sourcePath: String,
    private val outputDirectory: File,
    private val callback: Callback,
) : CancellableVlcJob,
    MediaPlayer.EventListener {
    interface Callback {
        fun onComplete(profile: VlcMediaProfile)

        fun onError(message: String)
    }

    private val appContext = context.applicationContext
    private val thread = HandlerThread("KtvVlcProbe").apply { start() }
    private val worker = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private var vlc: LibVLC? = null
    private var player: MediaPlayer? = null
    private var finished = false
    private var pausedObserved = false
    private var resolvedSourcePath: String? = null
    private var materializedSourceFile: File? = null
    private var videoPlan: CastVideoPlan? = null

    @Volatile
    private var cancelRequested = false

    @Volatile
    private var stopped = false

    @Volatile
    private var activeSourceInput: InputStream? = null

    private val trackSettleTask = Runnable { tryComplete() }
    private val mediaInfoTimeoutTask =
        Runnable {
            if (!finished) {
                fail("等待音轨信息超时")
            }
        }

    fun start() {
        worker.post {
            try {
                throwIfCancellationRequested()
                val (localSourcePath, localSourceFile) = resolveSource()
                throwIfCancellationRequested()
                resolvedSourcePath = localSourcePath
                materializedSourceFile = localSourceFile
                videoPlan = runCatching { buildCastVideoPlan(localSourcePath) }.getOrNull()
                val localVlc =
                    LibVLC(
                        appContext,
                        arrayListOf(
                            "--verbose=1",
                            "--start-paused",
                            "--no-video-title-show",
                            "--no-spdif",
                        ),
                    )
                val localPlayer = MediaPlayer(localVlc)
                vlc = localVlc
                player = localPlayer
                localPlayer.setEventListener(this)
                val media = buildMedia(localVlc, localSourcePath)
                try {
                    localPlayer.setMedia(media)
                } finally {
                    media.release()
                }
                localPlayer.play()
                worker.postDelayed(mediaInfoTimeoutTask, mediaInfoTimeoutMs)
            } catch (error: Throwable) {
                if (!cancelRequested) {
                    fail(error.message ?: "无法解析投屏媒体")
                }
            }
        }
    }

    override fun onEvent(event: MediaPlayer.Event) {
        val eventType = event.type
        worker.post {
            if (finished) {
                return@post
            }
            when (eventType) {
                MediaPlayer.Event.ESAdded,
                MediaPlayer.Event.ESDeleted,
                MediaPlayer.Event.ESSelected,
                -> scheduleTrackSettle()
                MediaPlayer.Event.MediaChanged -> {
                    scheduleTrackSettle()
                }
                MediaPlayer.Event.Paused -> {
                    pausedObserved = true
                    scheduleTrackSettle()
                }
                MediaPlayer.Event.EncounteredError -> fail("libVLC 无法解析当前媒体")
            }
        }
    }

    override fun cancel(onStopped: () -> Unit) {
        cancelRequested = true
        if (stopped) {
            onStopped()
            return
        }
        val posted = worker.post { stopForCancellation(onStopped) }
        runCatching { activeSourceInput?.close() }
        if (!posted) {
            onStopped()
        }
    }

    private fun scheduleTrackSettle() {
        worker.removeCallbacks(trackSettleTask)
        if (pausedObserved) {
            worker.postDelayed(trackSettleTask, trackSettleDelayMs)
        }
    }

    private fun tryComplete() {
        if (!pausedObserved || cancelRequested) {
            return
        }
        val tracks = player?.getAudioTracks()?.filter { it.id >= 0 }.orEmpty()
        if (tracks.isEmpty()) {
            worker.postDelayed(trackSettleTask, trackSettleDelayMs)
            return
        }
        val localSourcePath = resolvedSourcePath ?: return
        val localVideoPlan =
            videoPlan ?: buildFallbackCastVideoPlan(player?.currentVideoTrack) ?: run {
                worker.postDelayed(trackSettleTask, trackSettleDelayMs)
                return
            }
        finished = true
        clearScheduledCallbacks()
        releaseNative()
        stopped = true
        if (!cancelRequested) {
            main.post {
                callback.onComplete(
                    VlcMediaProfile(
                        audioTrackCount = tracks.size,
                        resolvedSourcePath = localSourcePath,
                        materializedSourceFile = materializedSourceFile,
                        videoPlan = localVideoPlan,
                    ),
                )
            }
        }
        thread.quitSafely()
    }

    private fun fail(message: String) {
        if (finished) {
            return
        }
        finished = true
        clearScheduledCallbacks()
        releaseNative()
        stopped = true
        if (!cancelRequested) {
            main.post { callback.onError(message) }
        }
        thread.quitSafely()
    }

    private fun stopForCancellation(onStopped: () -> Unit) {
        if (!finished) {
            finished = true
            clearScheduledCallbacks()
            releaseNative()
        }
        stopped = true
        onStopped()
        thread.quitSafely()
    }

    private fun resolveSource(): Pair<String, File?> {
        if (Uri.parse(sourcePath).scheme.equals("content", ignoreCase = true)) {
            return materializeContentSource()
        }
        val sourceFile = File(sourcePath)
        check(sourceFile.isFile) { "本地视频文件不存在" }
        return sourceFile.absolutePath to null
    }

    private fun materializeContentSource(): Pair<String, File> {
        check(outputDirectory.mkdirs() || outputDirectory.isDirectory) {
            "无法创建投屏媒体缓存目录"
        }
        val tempFile = File(outputDirectory, "source.media.part")
        val finalFile = File(outputDirectory, "source.media")
        check(!tempFile.exists() || tempFile.delete()) { "无法清理媒体复制缓存" }
        check(!finalFile.exists() || finalFile.delete()) { "无法清理媒体复制缓存" }

        val input =
            appContext.contentResolver.openInputStream(Uri.parse(sourcePath))
                ?: error("无法读取所选视频")
        activeSourceInput = input
        try {
            input.use { source ->
                FileOutputStream(tempFile).use { destination ->
                    val buffer = ByteArray(copyBufferSize)
                    while (true) {
                        throwIfCancellationRequested()
                        val byteCount = source.read(buffer)
                        if (byteCount < 0) {
                            break
                        }
                        if (byteCount > 0) {
                            destination.write(buffer, 0, byteCount)
                        }
                    }
                }
            }
        } finally {
            activeSourceInput = null
        }
        throwIfCancellationRequested()
        check(tempFile.isFile && tempFile.length() > 0L) { "所选视频内容为空" }
        check(tempFile.renameTo(finalFile)) { "无法提交媒体复制缓存" }
        throwIfCancellationRequested()
        return finalFile.absolutePath to finalFile
    }

    private fun throwIfCancellationRequested() {
        if (cancelRequested) {
            throw CancellationException("媒体准备已取消")
        }
    }

    private fun clearScheduledCallbacks() {
        worker.removeCallbacks(trackSettleTask)
        worker.removeCallbacks(mediaInfoTimeoutTask)
    }

    private fun releaseNative() {
        player?.setEventListener(null)
        runCatching { player?.stop() }
        runCatching { player?.release() }
        player = null
        runCatching { vlc?.release() }
        vlc = null
    }

    companion object {
        private const val mediaInfoTimeoutMs = 10_000L
        private const val trackSettleDelayMs = 300L
        private const val copyBufferSize = 256 * 1024
    }
}

private class VlcFinalMediaExporter(
    context: Context,
    private val spec: VlcExportSpec,
    private val callback: Callback,
) : CancellableVlcJob,
    MediaPlayer.EventListener {
    interface Callback {
        fun onProgress(positionMs: Long, durationMs: Long)

        fun onComplete(file: File)

        fun onError(message: String)
    }

    private val appContext = context.applicationContext
    private val thread = HandlerThread("KtvVlcExport").apply { start() }
    private val worker = Handler(thread.looper)
    private val main = Handler(Looper.getMainLooper())
    private var vlc: LibVLC? = null
    private var player: MediaPlayer? = null
    private var durationMs = 0L
    private var exportStarted = false
    private var finished = false
    private var pausedObserved = false
    private var exportStartedAtMs = 0L
    private var lastProgressAtMs = 0L
    private var lastProgressPositionMs = -1L

    @Volatile
    private var cancelRequested = false

    @Volatile
    private var stopped = false

    private val mediaInfoTimeoutTask =
        Runnable {
            if (!exportStarted && !finished) {
                fail("等待音轨信息超时")
            }
        }
    private val exportWatchdogTask = Runnable { checkExportTimeouts() }

    fun start() {
        worker.post {
            try {
                if (cancelRequested) {
                    return@post
                }
                check(!spec.tempFile.exists() || spec.tempFile.delete()) {
                    "无法清理旧的投屏临时文件"
                }
                val outputDirectory = spec.tempFile.parentFile
                check(outputDirectory != null && (outputDirectory.mkdirs() || outputDirectory.isDirectory)) {
                    "无法创建投屏缓存目录"
                }
                val localVlc = LibVLC(appContext, buildLibVlcArgs(spec))
                val localPlayer = MediaPlayer(localVlc)
                vlc = localVlc
                player = localPlayer
                localPlayer.setEventListener(this)
                val media = buildMedia(localVlc, spec.sourcePath)
                try {
                    media.addOption(buildSoutOption(spec))
                    localPlayer.setMedia(media)
                } finally {
                    media.release()
                }
                localPlayer.play()
                worker.postDelayed(mediaInfoTimeoutTask, mediaInfoTimeoutMs)
            } catch (error: Throwable) {
                if (!cancelRequested) {
                    fail(error.message ?: "准备投屏媒体失败")
                }
            }
        }
    }

    override fun onEvent(event: MediaPlayer.Event) {
        val eventType = event.type
        val timeChanged = event.timeChanged
        val lengthChanged = event.lengthChanged
        worker.post {
            if (finished) {
                return@post
            }
            when (eventType) {
                MediaPlayer.Event.ESAdded,
                MediaPlayer.Event.ESDeleted,
                MediaPlayer.Event.ESSelected,
                MediaPlayer.Event.Playing,
                -> tryStartExport()
                MediaPlayer.Event.MediaChanged -> {
                    tryStartExport()
                }
                MediaPlayer.Event.Paused -> {
                    pausedObserved = true
                    tryStartExport()
                }
                MediaPlayer.Event.LengthChanged -> {
                    durationMs = lengthChanged.coerceAtLeast(0L)
                }
                MediaPlayer.Event.TimeChanged -> {
                    handleTimeChanged(timeChanged)
                }
                MediaPlayer.Event.EndReached -> {
                    if (exportStarted) {
                        succeedAfterTeardown()
                    }
                }
                MediaPlayer.Event.EncounteredError -> fail("libVLC 转换失败")
            }
        }
    }

    override fun cancel(onStopped: () -> Unit) {
        cancelRequested = true
        if (stopped) {
            onStopped()
            return
        }
        if (!worker.post { stopForCancellation(onStopped) }) {
            onStopped()
        }
    }

    private fun tryStartExport() {
        if (exportStarted || finished || cancelRequested || !pausedObserved) {
            return
        }
        val activePlayer = player ?: return
        val tracks = activePlayer.getAudioTracks()?.filter { it.id >= 0 }.orEmpty()
        if (tracks.size < spec.expectedAudioTrackCount) {
            return
        }
        val videoTracks = activePlayer.getVideoTracks()?.filter { it.id >= 0 }.orEmpty()
        if (videoTracks.isEmpty()) {
            return
        }
        activePlayer.setVideoTrackEnabled(true)
        val targetVideo = videoTracks.first()
        if (
            activePlayer.getVideoTrack() != targetVideo.id &&
            !activePlayer.setVideoTrack(targetVideo.id)
        ) {
            fail("无法选择视频轨道")
            return
        }
        if (spec.kind == VlcExportKind.MULTI_TRACK) {
            val target = preferredAudioTrack(spec.mode, tracks)
            if (activePlayer.getAudioTrack() != target.id && !activePlayer.setAudioTrack(target.id)) {
                fail("无法选择${localizedModeName(spec.mode)}音轨")
                return
            }
        }
        activePlayer.setTime(0L)
        exportStarted = true
        worker.removeCallbacks(mediaInfoTimeoutTask)
        val now = SystemClock.elapsedRealtime()
        exportStartedAtMs = now
        lastProgressAtMs = now
        lastProgressPositionMs = -1L
        worker.postDelayed(exportWatchdogTask, watchdogIntervalMs)
        activePlayer.play()
    }

    private fun handleTimeChanged(positionMs: Long) {
        if (!exportStarted || cancelRequested) {
            return
        }
        val position = positionMs.coerceAtLeast(0L)
        if (position > lastProgressPositionMs) {
            lastProgressPositionMs = position
            lastProgressAtMs = SystemClock.elapsedRealtime()
        }
        val duration = durationMs
        main.post { callback.onProgress(position, duration) }
    }

    private fun checkExportTimeouts() {
        if (!exportStarted || finished) {
            return
        }
        val now = SystemClock.elapsedRealtime()
        when {
            now - exportStartedAtMs >= totalExportTimeoutMs ->
                fail("投屏媒体转换总时长超时")
            now - lastProgressAtMs >= exportStallTimeoutMs ->
                fail("投屏媒体转换长时间无进展")
            else -> worker.postDelayed(exportWatchdogTask, watchdogIntervalMs)
        }
    }

    private fun succeedAfterTeardown() {
        if (finished) {
            return
        }
        finished = true
        clearScheduledCallbacks()
        releaseNative()
        try {
            if (cancelRequested) {
                throw CancellationException("媒体准备已取消")
            }
            check(spec.tempFile.isFile && spec.tempFile.length() > 0L) { "转换输出为空" }
            validateCastOutputWithRetry(spec.tempFile, spec.videoPlan)
            if (cancelRequested) {
                throw CancellationException("媒体准备已取消")
            }
            check(!spec.finalFile.exists() || spec.finalFile.delete()) { "无法替换投屏缓存" }
            check(spec.tempFile.renameTo(spec.finalFile)) { "无法提交投屏缓存" }
        } catch (error: Throwable) {
            spec.tempFile.delete()
            completeFailureAfterTeardown(error.message ?: "投屏媒体校验失败")
            return
        }
        stopped = true
        if (!cancelRequested) {
            main.post { callback.onComplete(spec.finalFile) }
        }
        thread.quitSafely()
    }

    private fun fail(message: String) {
        if (finished) {
            return
        }
        finished = true
        clearScheduledCallbacks()
        releaseNative()
        spec.tempFile.delete()
        completeFailureAfterTeardown(message)
    }

    private fun completeFailureAfterTeardown(message: String) {
        stopped = true
        if (!cancelRequested) {
            main.post { callback.onError(message) }
        }
        thread.quitSafely()
    }

    private fun stopForCancellation(onStopped: () -> Unit) {
        if (!finished) {
            finished = true
            clearScheduledCallbacks()
            releaseNative()
            spec.tempFile.delete()
        }
        stopped = true
        onStopped()
        thread.quitSafely()
    }

    private fun clearScheduledCallbacks() {
        worker.removeCallbacks(mediaInfoTimeoutTask)
        worker.removeCallbacks(exportWatchdogTask)
    }

    private fun releaseNative() {
        player?.setEventListener(null)
        runCatching { player?.stop() }
        runCatching { player?.release() }
        player = null
        runCatching { vlc?.release() }
        vlc = null
    }

    companion object {
        private const val mediaInfoTimeoutMs = 10_000L
        private const val exportStallTimeoutMs = 60_000L
        private const val totalExportTimeoutMs = 30 * 60_000L
        private const val watchdogIntervalMs = 5_000L
    }
}

private fun validateCastOutputWithRetry(
    file: File,
    videoPlan: CastVideoPlan,
) {
    var lastError: Throwable? = null
    repeat(outputValidationAttempts) { attempt ->
        try {
            validateCastOutput(file, videoPlan)
            return
        } catch (error: Throwable) {
            lastError = error
            if (attempt + 1 < outputValidationAttempts) {
                Thread.sleep(outputValidationRetryDelayMs)
            }
        }
    }
    throw requireNotNull(lastError)
}

private const val outputValidationAttempts = 5
private const val outputValidationRetryDelayMs = 150L

private data class ExtractedVideoInfo(
    val mime: String,
    val width: Int,
    val height: Int,
    val frameRate: Double?,
    val avcSps: AvcSpsInfo?,
)

private data class AvcSpsInfo(
    val profileIdc: Int,
    val levelIdc: Int,
    val chromaFormatIdc: Int,
    val bitDepthLuma: Int,
    val bitDepthChroma: Int,
)

private fun buildCastVideoPlan(sourcePath: String): CastVideoPlan {
    val videoTracks = extractVideoTracks(sourcePath)
    check(videoTracks.isNotEmpty()) { "所选媒体缺少视频轨道" }
    val primaryVideo =
        videoTracks.maxByOrNull { video ->
            video.width.toLong().coerceAtLeast(0L) * video.height.toLong().coerceAtLeast(0L)
        } ?: error("所选媒体缺少视频轨道")
    check(primaryVideo.width > 0 && primaryVideo.height > 0) { "无法读取视频尺寸" }
    val (targetWidth, targetHeight) = fitCastVideoSize(primaryVideo.width, primaryVideo.height)
    return CastVideoPlan(
        transcode = videoTracks.any { castVideoCompatibilityIssue(it) != null },
        targetWidth = targetWidth,
        targetHeight = targetHeight,
    )
}

private fun buildFallbackCastVideoPlan(videoTrack: IMedia.VideoTrack?): CastVideoPlan? {
    val track = videoTrack ?: return null
    if (track.width <= 0 || track.height <= 0) {
        return null
    }
    val (targetWidth, targetHeight) = fitCastVideoSize(track.width, track.height)
    return CastVideoPlan(
        transcode = true,
        targetWidth = targetWidth,
        targetHeight = targetHeight,
    )
}

private fun extractVideoTracks(sourcePath: String): List<ExtractedVideoInfo> {
    val extractor = MediaExtractor()
    try {
        extractor.setDataSource(sourcePath)
        return buildList {
            for (index in 0 until extractor.trackCount) {
                val format = extractor.getTrackFormat(index)
                val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
                if (mime.startsWith("video/")) {
                    add(extractVideoInfo(format, mime))
                }
            }
        }
    } finally {
        extractor.release()
    }
}

private fun extractVideoInfo(
    format: MediaFormat,
    mime: String = format.getString(MediaFormat.KEY_MIME).orEmpty(),
): ExtractedVideoInfo =
    ExtractedVideoInfo(
        mime = mime,
        width = format.getIntegerOrNull(MediaFormat.KEY_WIDTH) ?: 0,
        height = format.getIntegerOrNull(MediaFormat.KEY_HEIGHT) ?: 0,
        frameRate = format.getDoubleOrNull(MediaFormat.KEY_FRAME_RATE),
        avcSps =
            parseAvcSps(
                if (format.containsKey(avcCsd0Key)) format.getByteBuffer(avcCsd0Key) else null,
            ),
    )

private fun MediaFormat.getIntegerOrNull(key: String): Int? =
    if (containsKey(key)) {
        runCatching { getInteger(key) }.getOrNull()
    } else {
        null
    }

private fun MediaFormat.getDoubleOrNull(key: String): Double? {
    if (!containsKey(key)) {
        return null
    }
    return runCatching { getInteger(key).toDouble() }.getOrNull()
        ?: runCatching { getFloat(key).toDouble() }.getOrNull()
}

private fun fitCastVideoSize(
    width: Int,
    height: Int,
): Pair<Int, Int> {
    val longEdge = maxOf(width, height).toDouble()
    val shortEdge = minOf(width, height).toDouble()
    val scale =
        minOf(
            1.0,
            castMaxLongEdge.toDouble() / longEdge,
            castMaxShortEdge.toDouble() / shortEdge,
        )

    fun scaledEven(value: Int): Int {
        val scaled = (value * scale).toInt().coerceAtLeast(2)
        return scaled - (scaled % 2)
    }

    return scaledEven(width) to scaledEven(height)
}

private fun castVideoCompatibilityIssue(video: ExtractedVideoInfo): String? {
    if (video.mime != MediaFormat.MIMETYPE_VIDEO_AVC) {
        return "视频编码不是 H.264/AVC"
    }
    if (video.width <= 0 || video.height <= 0) {
        return "视频尺寸无效"
    }
    val sps = video.avcSps ?: return "无法读取 H.264 SPS"
    if (sps.profileIdc !in castSupportedAvcProfiles) {
        return "H.264 Profile ${sps.profileIdc} 不兼容"
    }
    if (sps.levelIdc <= 0 || sps.levelIdc > castMaxAvcLevelIdc) {
        return "H.264 Level ${formatAvcLevel(sps.levelIdc)} 不兼容"
    }
    if (sps.chromaFormatIdc != avcChromaFormat420) {
        return "H.264 色度格式不是 4:2:0"
    }
    if (sps.bitDepthLuma != castVideoBitDepth || sps.bitDepthChroma != castVideoBitDepth) {
        return "H.264 位深不是 8-bit"
    }
    val longEdge = maxOf(video.width, video.height)
    val shortEdge = minOf(video.width, video.height)
    if (longEdge > castMaxLongEdge || shortEdge > castMaxShortEdge) {
        return "视频尺寸超过 Cast 1080p 限制"
    }
    val maxFrameRate =
        if (longEdge <= cast720pLongEdge && shortEdge <= cast720pShortEdge) {
            castMax720pFrameRate
        } else {
            castMax1080pFrameRate
        }
    if (video.frameRate != null && video.frameRate > maxFrameRate + frameRateTolerance) {
        return "视频帧率超过 Cast 限制"
    }
    return null
}

private fun formatAvcLevel(levelIdc: Int): String =
    if (levelIdc > 0) {
        "${levelIdc / 10}.${levelIdc % 10}"
    } else {
        "未知"
    }

// Android may expose AVC codec setup as either avcC or Annex-B csd-0 data.
private fun parseAvcSps(csdBuffer: ByteBuffer?): AvcSpsInfo? {
    val buffer = csdBuffer?.duplicate() ?: return null
    buffer.rewind()
    val codecSpecificData = ByteArray(buffer.remaining())
    buffer.get(codecSpecificData)
    val spsNal = findAvcSpsNal(codecSpecificData) ?: return null
    return runCatching { parseAvcSpsNal(spsNal) }.getOrNull()
}

private fun findAvcSpsNal(data: ByteArray): ByteArray? {
    if (data.size >= 7 && (data[0].toInt() and 0xff) == 1) {
        var offset = 6
        val spsCount = data[5].toInt() and 0x1f
        repeat(spsCount) {
            if (offset + 2 > data.size) {
                return null
            }
            val nalSize =
                ((data[offset].toInt() and 0xff) shl 8) or
                    (data[offset + 1].toInt() and 0xff)
            offset += 2
            if (nalSize <= 0 || offset + nalSize > data.size) {
                return null
            }
            if ((data[offset].toInt() and avcNalTypeMask) == avcSpsNalType) {
                return data.copyOfRange(offset, offset + nalSize)
            }
            offset += nalSize
        }
    }

    var offset = 0
    while (offset < data.size) {
        val startCodeSize = avcStartCodeSizeAt(data, offset)
        if (startCodeSize == 0) {
            offset += 1
            continue
        }
        val nalStart = offset + startCodeSize
        var nalEnd = nalStart
        while (nalEnd < data.size && avcStartCodeSizeAt(data, nalEnd) == 0) {
            nalEnd += 1
        }
        if (nalStart < nalEnd &&
            (data[nalStart].toInt() and avcNalTypeMask) == avcSpsNalType
        ) {
            return data.copyOfRange(nalStart, nalEnd)
        }
        offset = nalEnd
    }

    if (data.isNotEmpty() && (data[0].toInt() and avcNalTypeMask) == avcSpsNalType) {
        return data
    }
    if (data.size > 4) {
        val nalSize =
            ((data[0].toInt() and 0xff) shl 24) or
                ((data[1].toInt() and 0xff) shl 16) or
                ((data[2].toInt() and 0xff) shl 8) or
                (data[3].toInt() and 0xff)
        if (nalSize in 1..data.size - 4 &&
            (data[4].toInt() and avcNalTypeMask) == avcSpsNalType
        ) {
            return data.copyOfRange(4, 4 + nalSize)
        }
    }
    return null
}

private fun avcStartCodeSizeAt(
    data: ByteArray,
    offset: Int,
): Int =
    when {
        offset + 3 <= data.size &&
            data[offset] == 0.toByte() &&
            data[offset + 1] == 0.toByte() &&
            data[offset + 2] == 1.toByte() -> 3
        offset + 4 <= data.size &&
            data[offset] == 0.toByte() &&
            data[offset + 1] == 0.toByte() &&
            data[offset + 2] == 0.toByte() &&
            data[offset + 3] == 1.toByte() -> 4
        else -> 0
    }

private fun parseAvcSpsNal(spsNal: ByteArray): AvcSpsInfo {
    check(
        spsNal.isNotEmpty() &&
            (spsNal[0].toInt() and avcNalTypeMask) == avcSpsNalType,
    ) {
        "无效的 H.264 SPS"
    }
    val rbsp = ByteArray(spsNal.size - 1)
    var rbspSize = 0
    var consecutiveZeros = 0
    for (index in 1 until spsNal.size) {
        val value = spsNal[index].toInt() and 0xff
        if (consecutiveZeros == 2 && value == avcEmulationPreventionByte) {
            consecutiveZeros = 0
            continue
        }
        rbsp[rbspSize++] = value.toByte()
        consecutiveZeros = if (value == 0) consecutiveZeros + 1 else 0
    }

    val bits = AvcBitReader(rbsp.copyOf(rbspSize))
    val profileIdc = bits.readBits(8)
    bits.readBits(8)
    val levelIdc = bits.readBits(8)
    bits.readUnsignedExpGolomb()

    var chromaFormatIdc = avcChromaFormat420
    var bitDepthLuma = 8
    var bitDepthChroma = 8
    if (profileIdc in avcProfilesWithExtendedSps) {
        chromaFormatIdc = bits.readUnsignedExpGolomb()
        if (chromaFormatIdc == 3) {
            bits.readBits(1)
        }
        bitDepthLuma = bits.readUnsignedExpGolomb() + 8
        bitDepthChroma = bits.readUnsignedExpGolomb() + 8
    }
    return AvcSpsInfo(
        profileIdc = profileIdc,
        levelIdc = levelIdc,
        chromaFormatIdc = chromaFormatIdc,
        bitDepthLuma = bitDepthLuma,
        bitDepthChroma = bitDepthChroma,
    )
}

private class AvcBitReader(
    private val data: ByteArray,
) {
    private var bitOffset = 0

    fun readBits(bitCount: Int): Int {
        require(bitCount in 0..31)
        check(bitOffset + bitCount <= data.size * 8) { "H.264 SPS 数据不完整" }
        var result = 0
        repeat(bitCount) {
            val byteValue = data[bitOffset / 8].toInt() and 0xff
            result = (result shl 1) or ((byteValue shr (7 - bitOffset % 8)) and 1)
            bitOffset += 1
        }
        return result
    }

    fun readUnsignedExpGolomb(): Int {
        var leadingZeros = 0
        while (readBits(1) == 0) {
            leadingZeros += 1
            check(leadingZeros <= 30) { "H.264 SPS 指数哥伦布码无效" }
        }
        val suffix = if (leadingZeros == 0) 0 else readBits(leadingZeros)
        return ((1L shl leadingZeros) - 1L + suffix).toInt()
    }
}

private fun validateCastOutput(
    file: File,
    videoPlan: CastVideoPlan,
) {
    val extractor = MediaExtractor()
    try {
        extractor.setDataSource(file.absolutePath)
        var videoTrackFound = false
        var aacTrackFound = false
        var videoDurationUs = 0L
        var audioDurationUs = 0L

        for (index in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(index)
            val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
            val durationUs =
                if (format.containsKey(MediaFormat.KEY_DURATION)) {
                    format.getLong(MediaFormat.KEY_DURATION).coerceAtLeast(0L)
                } else {
                    0L
                }
            when {
                mime.startsWith("video/") -> {
                    videoTrackFound = true
                    val video = extractVideoInfo(format, mime)
                    val compatibilityIssue = castVideoCompatibilityIssue(video)
                    check(compatibilityIssue == null) {
                        "转换输出的视频不兼容：$compatibilityIssue"
                    }
                    if (videoPlan.transcode) {
                        val sps = requireNotNull(video.avcSps)
                        check(sps.profileIdc == castTranscodeAvcProfileIdc) {
                            "转换输出未使用 H.264 High Profile"
                        }
                        check(sps.levelIdc == castMaxAvcLevelIdc) {
                            "转换输出未使用 H.264 Level 4.1"
                        }
                        check(
                            maxOf(video.width, video.height) ==
                                maxOf(videoPlan.targetWidth, videoPlan.targetHeight) &&
                                minOf(video.width, video.height) ==
                                minOf(videoPlan.targetWidth, videoPlan.targetHeight),
                        ) {
                            "转换输出的视频尺寸不符合目标尺寸"
                        }
                    }
                    videoDurationUs = maxOf(videoDurationUs, durationUs)
                }
                mime == MediaFormat.MIMETYPE_AUDIO_AAC -> {
                    aacTrackFound = true
                    audioDurationUs = maxOf(audioDurationUs, durationUs)
                }
            }
        }

        check(videoTrackFound) { "转换输出缺少视频轨道" }
        check(aacTrackFound) { "转换输出缺少 AAC 音轨" }
        check(videoDurationUs > 0L) { "转换输出的视频时长无效" }
        check(audioDurationUs > 0L) { "转换输出的音频时长无效" }
        val longestDurationUs = maxOf(videoDurationUs, audioDurationUs)
        val durationToleranceUs = maxOf(minimumDurationToleranceUs, longestDurationUs / 100L)
        check(abs(videoDurationUs - audioDurationUs) <= durationToleranceUs) {
            "转换输出的音视频时长不一致"
        }
    } finally {
        extractor.release()
    }
}

private fun buildMedia(vlc: LibVLC, sourcePath: String): Media =
    if (sourcePath.startsWith("content://")) {
        Media(vlc, Uri.parse(sourcePath))
    } else {
        Media(vlc, sourcePath)
    }

private const val minimumDurationToleranceUs = 3_000_000L
private const val castMaxLongEdge = 1920
private const val castMaxShortEdge = 1080
private const val cast720pLongEdge = 1280
private const val cast720pShortEdge = 720
private const val castMax1080pFrameRate = 30.0
private const val castMax720pFrameRate = 60.0
private const val frameRateTolerance = 0.5
private const val castMaxAvcLevelIdc = 41
private const val castTranscodeAvcProfileIdc = 100
private const val castVideoBitDepth = 8
private const val avcChromaFormat420 = 1
private const val avcNalTypeMask = 0x1f
private const val avcSpsNalType = 7
private const val avcEmulationPreventionByte = 3
private const val avcCsd0Key = "csd-0"
private val castSupportedAvcProfiles = setOf(66, 77, 100)
private val avcProfilesWithExtendedSps =
    setOf(44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244)

private fun preferredAudioTrack(
    mode: CastAudioMode,
    tracks: List<MediaPlayer.TrackDescription>,
): MediaPlayer.TrackDescription {
    val keywords =
        if (mode == CastAudioMode.ACCOMPANIMENT) {
            listOf("伴唱", "伴奏", "karaoke", "instrumental", "music", "bgm")
        } else {
            listOf("原唱", "人声", "vocal", "original", "lead")
        }
    return tracks.firstOrNull { track ->
        val title = track.name.lowercase()
        keywords.any(title::contains)
    } ?: if (mode == CastAudioMode.ACCOMPANIMENT && tracks.size > 1) {
        tracks[1]
    } else {
        tracks.first()
    }
}

private fun localizedModeName(mode: CastAudioMode): String =
    if (mode == CastAudioMode.ACCOMPANIMENT) "伴唱" else "原唱"

private fun buildLibVlcArgs(spec: VlcExportSpec): ArrayList<String> =
    arrayListOf(
        "--verbose=2",
        "--start-paused",
        "--no-sout-all",
        "--no-sout-display",
        "--no-sout-spu",
        "--no-spdif",
    ).apply {
        if (spec.kind == VlcExportKind.LEFT_CHANNEL) {
            add("--aout-remap-channel-left=0")
            add("--aout-remap-channel-right=-1")
            add("--no-aout-remap-normalize")
        } else if (spec.kind == VlcExportKind.RIGHT_CHANNEL) {
            add("--aout-remap-channel-left=-1")
            add("--aout-remap-channel-right=0")
            add("--no-aout-remap-normalize")
        }
        if (spec.pitchSemitones != 0) {
            add("--pitch-shift=${spec.pitchSemitones}")
        }
    }

private fun buildSoutOption(spec: VlcExportSpec): String {
    val audioFilter =
        when {
            spec.kind != VlcExportKind.MULTI_TRACK && spec.pitchSemitones != 0 ->
                "afilter='remap:scaletempo_pitch'"
            spec.kind != VlcExportKind.MULTI_TRACK -> "afilter=remap"
            spec.pitchSemitones != 0 -> "afilter=scaletempo_pitch"
            else -> null
        }
    val transcodeOptions =
        mutableListOf(
            "acodec=mp4a",
            "ab=192",
            "channels=2",
            "samplerate=48000",
        )
    audioFilter?.let(transcodeOptions::add)
    if (spec.videoPlan.transcode) {
        transcodeOptions +=
            listOf(
                "vcodec=h264",
                "venc=x264{profile=high,level=4.1,preset=veryfast,keyint=60," +
                    "min-keyint=30,vbv-maxrate=10000,vbv-bufsize=10000}",
                "vb=8000",
                "width=${spec.videoPlan.targetWidth}",
                "height=${spec.videoPlan.targetHeight}",
                "fps=30",
            )
    }
    return ":sout=#transcode{${transcodeOptions.joinToString(",")}}:" +
        "std{access=file,mux=mp4,dst=${quoteSoutValue(spec.tempFile.absolutePath)}}"
}

private fun quoteSoutValue(value: String): String {
    require('\u0000' !in value && '\n' !in value && '\r' !in value)
    return buildString(value.length + 2) {
        append('\'')
        value.forEach { character ->
            if (character == '\\' || character == '\'' || character == '"') {
                append('\\')
            }
            append(character)
        }
        append('\'')
    }
}
