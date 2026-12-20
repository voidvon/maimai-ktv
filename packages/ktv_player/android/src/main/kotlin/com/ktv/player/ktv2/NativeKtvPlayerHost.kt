package com.ktv.player.ktv2

import android.app.Activity
import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import android.view.Surface
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.interfaces.IMedia
import org.videolan.libvlc.interfaces.IVLCVout
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.CancellationException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

class NativeKtvPlayerHost(
    context: Context,
    messenger: BinaryMessenger,
    private val textureRegistry: TextureRegistry,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler, MediaPlayer.EventListener {
    private companion object {
        const val tag = "KtvNative"
        const val libVlcAudioChannelStereo = 1
        const val libVlcAudioChannelLeft = 3
        const val libVlcAudioChannelRight = 4
        const val lowLatencyCachingMs = 120
        const val audioOutputSwitchApplyDelayMs = 30L
        const val audioOutputSwitchMuteDurationMs = lowLatencyCachingMs.toLong()
        const val nativeSingleTrackRoutingEnabled = true
        const val minPitchShiftSemitones = -6
        const val maxPitchShiftSemitones = 6
        const val pitchAppliedToPlayer = 1 shl 0
        const val pitchAppliedToAudioOutput = 1 shl 1
        const val pitchReapplyDelayMs = 120L
        const val maxPitchReapplyAttempts = 12
        const val positionUpdateIntervalMs = 300L
        const val defaultSurfaceWidth = 1280
        const val defaultSurfaceHeight = 720
        const val maxSurfaceDimension = 1920
        const val pickedMediaCacheDirName = "picked_media"
        const val maxPickedMediaCacheBytes = 2L * 1024L * 1024L * 1024L
        const val maxPickedMediaCacheFiles = 12
        const val maxSanitizedFileNameBytes = 120
        const val maxSanitizedExtensionBytes = 16
        const val cacheCopyBufferBytes = 64 * 1024
        val illegalFileNameCharsRegex = Regex("[<>:\"/\\\\|?*\u0000-\u001F]")
        val safeExtensionRegex = Regex("""^\.[A-Za-z0-9]+$""")

        val libVlcBridgeLoaded =
            if (!nativeSingleTrackRoutingEnabled) {
                false
            } else {
                runCatching { System.loadLibrary("ktv_vlc_bridge") }
                    .onFailure {
                        Log.w(
                            tag,
                            "Unable to load ktv_vlc_bridge, single-track audio routing is unavailable.",
                            it,
                        )
                    }.isSuccess
            }
    }

    private enum class AudioOutputMode {
        ORIGINAL,
        ACCOMPANIMENT,
    }

    private data class AudioTrackCandidate(
        val id: Int,
        val title: String,
        val channelCount: Int?,
    )

    private data class PendingPlaybackRequest(
        val path: String,
        val preservePositionMs: Long,
        val shouldResume: Boolean,
    )

    private data class MediaTrackCounts(
        val video: Int,
        val audio: Int,
    )

    private data class ContentMetadata(
        val displayName: String?,
        val sizeBytes: Long?,
        val lastModifiedMs: Long?,
    )

    private data class CacheEntry(
        val file: File,
        val canonicalPath: String,
        val length: Long,
        val lastModified: Long,
    )

    private val applicationContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, "ktv/native_player")
    private val eventChannel = EventChannel(messenger, "ktv/native_player_events")
    private val openGeneration = AtomicLong(0L)
    private val mediaCacheExecutor: ExecutorService =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "ktv-media-cache").apply {
                isDaemon = true
            }
        }

    @Volatile
    private var isDisposed = false
    private var libVlcInstance: LibVLC? = null
    private var mediaPlayer: MediaPlayer? = null
    private var eventSink: EventChannel.EventSink? = null
    private var currentActivity: Activity? = null
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var textureId: Long? = null
    private var surfaceAvailable = false
    private var attachedSurface: Surface? = null
    private var surfaceWidth = defaultSurfaceWidth
    private var surfaceHeight = defaultSurfaceHeight
    private var videoWidth = 0
    private var videoHeight = 0
    private var currentMediaPath: String? = null
    @Volatile
    private var currentPlaybackPath: String? = null
    private var pendingCacheFuture: Future<*>? = null
    private var pendingOpenResult: MethodChannel.Result? = null
    private var pendingOpenGeneration: Long? = null
    private var isPositionUpdatesRunning = false
    private var playbackCompleted = false
    private var playbackError: String? = null
    private var requestedAudioOutputMode = AudioOutputMode.ORIGINAL
    private var pitchShiftSemitones = 0
    private var selectedAudioTrackTitle: String? = null
    private var selectedAudioChannelCount: Int? = null
    private var lastKnownPositionMs = 0L
    private var lastKnownDurationMs = 0L
    private var lastKnownVoutCount = 0
    private var isApplyingAudioOutputMode = false
    private var hasPendingAudioOutputModeApply = false
    private var appliedSingleTrackAudioOutputMode: AudioOutputMode? = null
    private var mutedForAudioOutputSwitch = false
    private var volumeBeforeAudioOutputSwitchMute = 100
    private var pendingAudioOutputModeApplyRunnable: Runnable? = null
    private var pendingAudioOutputSwitchUnmuteRunnable: Runnable? = null
    private var pendingPitchShiftReapplyRunnable: Runnable? = null
    private var pendingPlaybackRequest: PendingPlaybackRequest? = null
    private var keepScreenOnRequested = false
    private var keepScreenOnApplied = false
    private var singleTrackNativeChannelRoutingAvailable: Boolean? =
        if (libVlcBridgeLoaded) {
            null
        } else {
            false
        }

    private val positionUpdateRunnable =
        object : Runnable {
            override fun run() {
                if (isDisposed || !isPositionUpdatesRunning) {
                    return
                }
                pushProgressUpdate()
                if (isPositionUpdatesRunning && !isDisposed) {
                    mainHandler.postDelayed(this, positionUpdateIntervalMs)
                }
            }
        }

    private val surfaceProducerCallback =
        object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                handleSurfaceAvailable("surface:available")
            }

            @Suppress("OVERRIDE_DEPRECATION")
            override fun onSurfaceCreated() {
                handleSurfaceAvailable("surface:created")
            }

            override fun onSurfaceCleanup() {
                handleSurfaceUnavailable("surface:cleanup")
            }

            @Suppress("OVERRIDE_DEPRECATION")
            override fun onSurfaceDestroyed() {
                handleSurfaceUnavailable("surface:destroyed")
            }
        }

    private val videoLayoutListener =
        IVLCVout.OnNewVideoLayoutListener {
                vlcVout,
                width,
                height,
                visibleWidth,
                visibleHeight,
                sarNum,
                sarDen,
            ->
            mainHandler.post {
                if (isDisposed || width <= 0 || height <= 0) {
                    return@post
                }
                val activePlayer = playerOrNull ?: return@post
                if (activePlayer.getVLCVout() !== vlcVout) {
                    return@post
                }
                val rawWidth = if (visibleWidth > 0) visibleWidth else width
                val rawHeight = if (visibleHeight > 0) visibleHeight else height
                if (rawWidth <= 0 || rawHeight <= 0) {
                    return@post
                }
                val targetWidth: Int
                val targetHeight: Int
                if (sarNum > 0 && sarDen > 0 && sarNum != sarDen) {
                    if (sarNum > sarDen) {
                        targetWidth =
                            (rawWidth.toDouble() * sarNum.toDouble() / sarDen.toDouble())
                                .roundToInt()
                                .coerceAtLeast(1)
                        targetHeight = rawHeight
                    } else {
                        targetWidth = rawWidth
                        targetHeight =
                            (rawHeight.toDouble() * sarDen.toDouble() / sarNum.toDouble())
                                .roundToInt()
                                .coerceAtLeast(1)
                    }
                } else {
                    targetWidth = rawWidth
                    targetHeight = rawHeight
                }
                val dimensionsChanged = targetWidth != videoWidth || targetHeight != videoHeight
                val (clampedSurfaceWidth, clampedSurfaceHeight) =
                    clampSurfaceDimensions(targetWidth, targetHeight)
                val surfaceSizeChanged =
                    clampedSurfaceWidth != surfaceWidth || clampedSurfaceHeight != surfaceHeight
                videoWidth = targetWidth
                videoHeight = targetHeight
                if (surfaceSizeChanged) {
                    attachVoutIfReady(
                        reason = "onNewVideoLayout:${clampedSurfaceWidth}x$clampedSurfaceHeight",
                    )
                } else if (dimensionsChanged) {
                    activePlayer.getVLCVout().setWindowSize(
                        clampedSurfaceWidth,
                        clampedSurfaceHeight,
                    )
                }
                if (dimensionsChanged || surfaceSizeChanged) {
                    Log.i(
                        tag,
                        "onNewVideoLayout buffer=${width}x$height visible=${visibleWidth}x$visibleHeight sar=$sarNum/$sarDen target=${targetWidth}x$targetHeight surface=${clampedSurfaceWidth}x$clampedSurfaceHeight",
                    )
                    pushSnapshot()
                }
            }
        }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        initializeSurfaceProducer()
    }

    private val libVlc: LibVLC
        get() =
            libVlcInstance ?: LibVLC(applicationContext, buildLibVlcOptions()).also {
                libVlcInstance = it
            }

    private val player: MediaPlayer
        get() =
            mediaPlayer ?: MediaPlayer(libVlc).also { createdPlayer ->
                mediaPlayer = createdPlayer
                createdPlayer.setEventListener(this)
                configureStereoPcmOutput(createdPlayer, "player:create")
            }

    private val playerOrNull: MediaPlayer?
        get() = mediaPlayer

    private external fun nativeSetAudioChannel(
        playerInstance: Long,
        channel: Int,
    ): Boolean

    private external fun nativeSetPitchShift(
        playerInstance: Long,
        semitones: Float,
    ): Int

    private fun applyPitchShiftToPlayer(
        player: MediaPlayer,
        semitones: Int,
    ): Int {
        if (!libVlcBridgeLoaded || player.instance == 0L) {
            return 0
        }
        return nativeSetPitchShift(player.instance, semitones.toFloat())
    }

    private fun configureStereoPcmOutput(
        player: MediaPlayer,
        reason: String,
    ): Boolean {
        val applied = player.setAudioOutputDevice("stereo")
        Log.i(tag, "configure PCM audio output reason=$reason applied=$applied")
        return applied
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "open" -> {
                    val path =
                        call.argument<String>("path")
                            ?: throw IllegalArgumentException("Missing media path")
                    val mode = parseAudioOutputMode(call.argument("audioOutputMode"))
                    val pitchShift = call.argument<Number>("pitchShiftSemitones")?.toInt() ?: 0
                    open(path, mode, pitchShift, result)
                }
                "play" -> {
                    playbackCompleted = false
                    flushPendingPlaybackRequestIfPossible()
                    if (pendingPlaybackRequest == null) {
                        player.play()
                        setKeepScreenOnRequested(true)
                        startPositionUpdates()
                    }
                    result.success(snapshot())
                }
                "pause" -> {
                    player.pause()
                    setKeepScreenOnRequested(false)
                    stopPositionUpdates()
                    result.success(snapshot())
                }
                "seekToProgress" -> {
                    val progress = (call.argument<Double>("progress") ?: 0.0).coerceIn(0.0, 1.0)
                    seekToProgress(progress)
                    result.success(snapshot())
                }
                "setAudioOutputMode" -> {
                    requestedAudioOutputMode = parseAudioOutputMode(call.argument("mode"))
                    playbackError = null
                    hasPendingAudioOutputModeApply = true
                    requestAudioOutputModeApply()
                    result.success(snapshot())
                }
                "setPitchShift" -> {
                    val semitones =
                        call.argument<Number>("semitones")?.toInt()
                            ?: throw IllegalArgumentException("Missing pitch shift semitones")
                    setPitchShiftSemitones(semitones)
                    result.success(snapshot())
                }
                "clearMedia" -> {
                    clearMedia()
                    result.success(snapshot())
                }
                "dispose" -> {
                    dispose()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: Throwable) {
            result.error("native_player_error", handlePlaybackFailure(error), null)
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        pushSnapshot()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onEvent(event: MediaPlayer.Event) {
        val eventType = event.type
        val timeChanged = event.timeChanged
        val lengthChanged = event.lengthChanged
        val voutCount = event.voutCount
        mainHandler.post {
            if (isDisposed) {
                return@post
            }
            var shouldPushFullSnapshot = true
            when (eventType) {
                MediaPlayer.Event.Opening -> {
                    playbackCompleted = false
                    playbackError = null
                    startPositionUpdates()
                }
                MediaPlayer.Event.Buffering -> {
                    playbackCompleted = false
                    startPositionUpdates()
                }
                MediaPlayer.Event.Playing -> {
                    playbackCompleted = false
                    playbackError = null
                    startPositionUpdates()
                    updateSelectedAudioTrackInfo()
                    applyRequestedAudioOutputModeIfPending()
                    reapplyPitchShiftAfterAudioOutputChange("event:Playing")
                    attachVoutIfReady(reason = "event:Playing")
                }
                MediaPlayer.Event.Paused -> {
                    setKeepScreenOnRequested(false)
                    stopPositionUpdates()
                    updateSelectedAudioTrackInfo()
                }
                MediaPlayer.Event.Stopped -> {
                    setKeepScreenOnRequested(false)
                    stopPositionUpdates()
                    playbackCompleted = currentPlaybackPath != null && isNearMediaEnd
                }
                MediaPlayer.Event.EndReached -> {
                    setKeepScreenOnRequested(false)
                    stopPositionUpdates()
                    if (currentPlaybackPath != null) {
                        playbackCompleted = true
                        lastKnownPositionMs = currentDurationMs
                    }
                }
                MediaPlayer.Event.EncounteredError -> {
                    setKeepScreenOnRequested(false)
                    stopPositionUpdates()
                    playbackError = "Android libVLC 无法识别当前文件。"
                }
                MediaPlayer.Event.TimeChanged -> {
                    lastKnownPositionMs = timeChanged.coerceAtLeast(0L)
                    shouldPushFullSnapshot = false
                }
                MediaPlayer.Event.LengthChanged -> {
                    lastKnownDurationMs = lengthChanged.coerceAtLeast(0L)
                    shouldPushFullSnapshot = false
                }
                MediaPlayer.Event.Vout -> {
                    lastKnownVoutCount = voutCount
                    attachVoutIfReady(reason = "event:Vout")
                }
                MediaPlayer.Event.ESAdded,
                MediaPlayer.Event.ESDeleted,
                MediaPlayer.Event.ESSelected,
                MediaPlayer.Event.MediaChanged,
                -> {
                    updateSelectedAudioTrackInfo()
                    applyRequestedAudioOutputModeIfPending()
                    if (
                        eventType == MediaPlayer.Event.ESSelected ||
                        eventType == MediaPlayer.Event.MediaChanged
                    ) {
                        reapplyPitchShiftAfterAudioOutputChange(
                            "event:${eventName(eventType)}",
                        )
                    }
                }
            }
            if (
                eventType == MediaPlayer.Event.Opening ||
                eventType == MediaPlayer.Event.Playing ||
                eventType == MediaPlayer.Event.Buffering ||
                eventType == MediaPlayer.Event.Vout ||
                eventType == MediaPlayer.Event.EncounteredError ||
                eventType == MediaPlayer.Event.ESAdded ||
                eventType == MediaPlayer.Event.ESSelected ||
                eventType == MediaPlayer.Event.LengthChanged
            ) {
                Log.i(
                    tag,
                    "event type=${eventName(eventType)} time=$timeChanged length=$lengthChanged vout=$voutCount error=$playbackError playbackPath=$currentPlaybackPath",
                )
            }
            if (shouldPushFullSnapshot) {
                pushSnapshot()
            }
        }
    }

    fun attachActivity(activity: Activity) {
        runOnMainThread {
            if (isDisposed) {
                return@runOnMainThread
            }
            val previous = currentActivity
            if (previous !== activity && previous != null && keepScreenOnApplied) {
                previous.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                keepScreenOnApplied = false
            }
            currentActivity = activity
            syncKeepScreenOnState(force = true)
        }
    }

    fun detachActivity() {
        runOnMainThread {
            applyDetachActivity()
        }
    }

    fun dispose() {
        isDisposed = true
        openGeneration.incrementAndGet()
        cancelPendingOpen()
        mediaCacheExecutor.shutdownNow()
        stopPositionUpdates()
        eventChannel.setStreamHandler(null)
        methodChannel.setMethodCallHandler(null)
        runOnMainThread {
            keepScreenOnRequested = false
            applyDetachActivity()
        }
        releasePlaybackBackend()
        releaseSurfaceProducer()
    }

    private fun startPositionUpdates() {
        if (isDisposed || isPositionUpdatesRunning) {
            return
        }
        isPositionUpdatesRunning = true
        mainHandler.removeCallbacks(positionUpdateRunnable)
        mainHandler.postDelayed(positionUpdateRunnable, positionUpdateIntervalMs)
    }

    private fun stopPositionUpdates() {
        isPositionUpdatesRunning = false
        mainHandler.removeCallbacks(positionUpdateRunnable)
    }

    private fun cancelPendingOpen() {
        pendingCacheFuture?.cancel(true)
        pendingCacheFuture = null
        pendingOpenGeneration = null
        val staleResult = pendingOpenResult
        pendingOpenResult = null
        staleResult?.success(null)
    }

    private fun releasePlaybackBackend() {
        stopPositionUpdates()
        cancelPendingAudioOutputModeApply()
        cancelPendingAudioOutputSwitchUnmute()
        cancelPendingPitchShiftReapply()
        restoreVolumeAfterAudioOutputSwitchMasking()
        val player = playerOrNull
        player?.setEventListener(null)
        detachVout(player)
        player?.stop()
        player?.release()
        mediaPlayer = null
        libVlcInstance?.release()
        libVlcInstance = null
    }

    private fun initializeSurfaceProducer() {
        val producer = textureRegistry.createSurfaceProducer()
        producer.setSize(defaultSurfaceWidth, defaultSurfaceHeight)
        producer.setCallback(surfaceProducerCallback)
        surfaceProducer = producer
        textureId = producer.id()
        surfaceWidth = defaultSurfaceWidth
        surfaceHeight = defaultSurfaceHeight
        surfaceAvailable = true
    }

    private fun releaseSurfaceProducer() {
        val producer = surfaceProducer ?: return
        surfaceProducer = null
        textureId = null
        surfaceAvailable = false
        attachedSurface = null
        producer.setCallback(null)
        producer.release()
    }

    private fun detachVout(targetPlayer: MediaPlayer? = playerOrNull) {
        val vout = targetPlayer?.getVLCVout()
        if (vout != null && vout.areViewsAttached()) {
            vout.detachViews()
        }
        if (targetPlayer == null || targetPlayer === playerOrNull) {
            attachedSurface = null
        }
    }

    private fun handleSurfaceUnavailable(reason: String) {
        runOnMainThread {
            if (!surfaceAvailable && attachedSurface == null) {
                return@runOnMainThread
            }
            surfaceAvailable = false
            detachVout()
            Log.i(tag, "surface unavailable reason=$reason")
        }
    }

    private fun handleSurfaceAvailable(reason: String) {
        runOnMainThread {
            if (isDisposed) {
                return@runOnMainThread
            }
            val wasAvailable = surfaceAvailable
            surfaceAvailable = true
            if (wasAvailable && attachedSurface != null) {
                return@runOnMainThread
            }
            Log.i(tag, "surface available reason=$reason")
            if (playerOrNull != null && currentPlaybackPath != null) {
                attachVoutIfReady(reason = reason, forceReattach = true)
                pushSnapshot()
            }
        }
    }

    private fun attachVoutIfReady(
        reason: String,
        forceReattach: Boolean = false,
    ) {
        if (isDisposed) {
            return
        }
        val producer = surfaceProducer ?: return
        if (!surfaceAvailable) {
            Log.i(tag, "attachVout skipped reason=$reason surfaceAvailable=false")
            return
        }
        val activePlayer = playerOrNull ?: return
        try {
            val (targetWidth, targetHeight) =
                if (videoWidth > 0 && videoHeight > 0) {
                    clampSurfaceDimensions(videoWidth, videoHeight)
                } else {
                    surfaceWidth.coerceAtLeast(1) to surfaceHeight.coerceAtLeast(1)
                }
            val sizeChanged = targetWidth != surfaceWidth || targetHeight != surfaceHeight
            if (sizeChanged) {
                producer.setSize(targetWidth, targetHeight)
                surfaceWidth = targetWidth
                surfaceHeight = targetHeight
            }

            val vout = activePlayer.getVLCVout()
            val surface = producer.surface
            if (!surface.isValid) {
                Log.w(tag, "attachVout skipped reason=$reason surface invalid")
                return
            }

            val needsAttach =
                forceReattach ||
                    !vout.areViewsAttached() ||
                    attachedSurface !== surface
            if (needsAttach) {
                if (vout.areViewsAttached()) {
                    vout.detachViews()
                }
                vout.setVideoSurface(surface, null)
                vout.attachViews(videoLayoutListener)
                attachedSurface = surface
                applyDefaultVideoScale(activePlayer)
            }
            if (needsAttach || sizeChanged) {
                vout.setWindowSize(targetWidth, targetHeight)
                Log.i(
                    tag,
                    "attachVout reason=$reason size=${targetWidth}x$targetHeight forceReattach=$forceReattach viewsAttached=${vout.areViewsAttached()}",
                )
            }
        } catch (error: Throwable) {
            handlePlaybackFailure(error, "Android libVLC 纹理输出初始化失败。")
        }
    }

    private fun applyDetachActivity() {
        val activity = currentActivity ?: return
        if (keepScreenOnApplied) {
            activity.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            keepScreenOnApplied = false
        }
        currentActivity = null
    }

    private fun setKeepScreenOnRequested(keepScreenOn: Boolean) {
        if (keepScreenOnRequested == keepScreenOn) {
            return
        }
        keepScreenOnRequested = keepScreenOn
        syncKeepScreenOnState()
    }

    private fun syncKeepScreenOnState(force: Boolean = false) {
        val activity = currentActivity
        if (activity == null) {
            keepScreenOnApplied = false
            return
        }
        val shouldApply = keepScreenOnRequested && !isDisposed
        if (!force && keepScreenOnApplied == shouldApply) {
            return
        }
        val window = activity.window ?: return
        if (shouldApply) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        keepScreenOnApplied = shouldApply
    }

    private fun runOnMainThread(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }

    private fun clampSurfaceDimensions(
        width: Int,
        height: Int,
    ): Pair<Int, Int> {
        val safeWidth = width.coerceAtLeast(1)
        val safeHeight = height.coerceAtLeast(1)
        val longestSide = maxOf(safeWidth, safeHeight)
        if (longestSide <= maxSurfaceDimension) {
            return safeWidth to safeHeight
        }
        val scale = maxSurfaceDimension.toDouble() / longestSide.toDouble()
        return (safeWidth * scale).roundToInt().coerceAtLeast(1) to
            (safeHeight * scale).roundToInt().coerceAtLeast(1)
    }

    private fun applyDefaultVideoScale(player: MediaPlayer) {
        // Keep libVLC in aspect-preserving mode during container resizes.
        player.setAspectRatio(null)
        player.setScale(0f)
    }

    private fun open(
        path: String,
        mode: AudioOutputMode,
        pitchShift: Int,
        result: MethodChannel.Result,
    ) {
        val generation = openGeneration.incrementAndGet()
        cancelPendingOpen()
        ensurePlayablePath(path)
        currentMediaPath = path
        requestedAudioOutputMode = mode
        val normalizedPitchShift = normalizePitchShift(pitchShift)
        if (pitchShiftSemitones != normalizedPitchShift) {
            pitchShiftSemitones = normalizedPitchShift
            releasePlaybackBackend()
        }
        playbackError = null
        playbackCompleted = false
        lastKnownPositionMs = 0L
        lastKnownDurationMs = 0L
        lastKnownVoutCount = 0
        videoWidth = 0
        videoHeight = 0
        hasPendingAudioOutputModeApply = true
        appliedSingleTrackAudioOutputMode = null
        selectedAudioTrackTitle = null
        selectedAudioChannelCount = null

        if (!path.startsWith("content://")) {
            currentPlaybackPath = path
            Log.i(
                tag,
                "open sourcePath=$path playbackPath=$currentPlaybackPath mode=$mode pitch=$pitchShiftSemitones",
            )
            queueOrOpenPlaybackMedia(path, 0L, shouldResume = true)
            result.success(snapshot())
            return
        }

        if (isDisposed || mediaCacheExecutor.isShutdown) {
            result.success(null)
            return
        }

        stopPositionUpdates()
        cancelPendingAudioOutputModeApply()
        cancelPendingAudioOutputSwitchUnmute()
        cancelPendingPitchShiftReapply()
        restoreVolumeAfterAudioOutputSwitchMasking()
        pendingPlaybackRequest = null
        setKeepScreenOnRequested(false)
        currentPlaybackPath = null
        playerOrNull?.stop()

        pendingOpenGeneration = generation
        pendingOpenResult = result
        val future =
            try {
                mediaCacheExecutor.submit {
                    if (isDisposed || openGeneration.get() != generation) {
                        return@submit
                    }
                    val resolvedPath =
                        try {
                            cacheContentUri(path, generation)
                        } catch (_: CancellationException) {
                            Log.i(
                                tag,
                                "content cache cancelled for $path generation=$generation",
                            )
                            return@submit
                        } catch (error: Throwable) {
                            if (isDisposed || openGeneration.get() != generation) {
                                return@submit
                            }
                            Log.w(tag, "resolvePlaybackPath failed for $path", error)
                            path
                        }
                    if (isDisposed || openGeneration.get() != generation) {
                        return@submit
                    }
                    mainHandler.post {
                        completeAsyncOpen(generation, path, resolvedPath)
                    }
                }
            } catch (error: Throwable) {
                pendingOpenGeneration = null
                pendingOpenResult = null
                result.error("native_player_error", handlePlaybackFailure(error), null)
                return
            }
        pendingCacheFuture = future
    }

    private fun completeAsyncOpen(
        generation: Long,
        sourcePath: String,
        resolvedPath: String,
    ) {
        if (
            isDisposed ||
            openGeneration.get() != generation ||
            pendingOpenGeneration != generation
        ) {
            return
        }
        val result = pendingOpenResult
        pendingOpenResult = null
        pendingOpenGeneration = null
        pendingCacheFuture = null
        try {
            currentPlaybackPath = resolvedPath
            Log.i(
                tag,
                "open sourcePath=$sourcePath playbackPath=$resolvedPath mode=$requestedAudioOutputMode pitch=$pitchShiftSemitones",
            )
            queueOrOpenPlaybackMedia(resolvedPath, 0L, shouldResume = true)
            result?.success(snapshot())
        } catch (error: Throwable) {
            stopPositionUpdates()
            result?.error("native_player_error", handlePlaybackFailure(error), null)
        }
    }

    private fun queueOrOpenPlaybackMedia(
        path: String,
        preservePositionMs: Long,
        shouldResume: Boolean,
    ) {
        ensurePlayablePath(path)
        pendingPlaybackRequest = null
        openPlaybackMedia(path, preservePositionMs, shouldResume)
    }

    private fun flushPendingPlaybackRequestIfPossible() {
        val pendingRequest = pendingPlaybackRequest ?: return
        pendingPlaybackRequest = null
        openPlaybackMedia(
            pendingRequest.path,
            preservePositionMs = pendingRequest.preservePositionMs,
            shouldResume = pendingRequest.shouldResume,
        )
    }

    private fun openPlaybackMedia(
        path: String,
        preservePositionMs: Long,
        shouldResume: Boolean,
    ) {
        ensurePlayablePath(path)
        cancelPendingAudioOutputModeApply()
        cancelPendingAudioOutputSwitchUnmute()
        restoreVolumeAfterAudioOutputSwitchMasking()
        val activePlayer = player
        activePlayer.stop()
        configureStereoPcmOutput(activePlayer, "openPlaybackMedia:afterStop")
        if (pitchShiftSemitones != 0) {
            val applyResult = applyPitchShiftToPlayer(activePlayer, pitchShiftSemitones)
            check(applyResult and pitchAppliedToPlayer != 0) {
                "Android libVLC 播放器无法配置变调。"
            }
        }
        lastKnownVoutCount = 0
        playbackCompleted = false
        playbackError = null
        hasPendingAudioOutputModeApply = true
        appliedSingleTrackAudioOutputMode = null
        selectedAudioTrackTitle = null
        selectedAudioChannelCount = null

        val media = buildMedia(path)
        try {
            activePlayer.setMedia(media)
        } finally {
            media.release()
        }

        currentPlaybackPath = path
        setKeepScreenOnRequested(shouldResume)
        attachVoutIfReady(reason = "openPlaybackMedia")
        activePlayer.play()
        if (pitchShiftSemitones != 0) {
            schedulePitchShiftReapply("openPlaybackMedia")
        }
        if (preservePositionMs > 0L) {
            activePlayer.setTime(preservePositionMs.coerceAtLeast(0L))
        }
        if (!shouldResume) {
            activePlayer.pause()
            stopPositionUpdates()
        } else {
            startPositionUpdates()
        }
        updateSelectedAudioTrackInfo()
        Log.i(
            tag,
            "openPlaybackMedia path=$path shouldResume=$shouldResume positionMs=$preservePositionMs",
        )
    }

    private fun seekToProgress(progress: Double) {
        val durationMs = currentDurationMs
        if (durationMs <= 0L) {
            return
        }
        val targetPositionMs = (durationMs * progress).toLong().coerceAtLeast(0L)
        playbackCompleted = false
        playbackError = null
        lastKnownPositionMs = targetPositionMs
        player.setTime(targetPositionMs)
    }

    private fun setPitchShiftSemitones(semitones: Int) {
        val normalized = normalizePitchShift(semitones)
        if (pitchShiftSemitones == normalized) {
            return
        }

        val path = currentPlaybackPath
        val preservePositionMs = if (path != null) currentPositionMs else 0L
        val shouldResume = path != null && (playerOrNull?.isPlaying ?: false)
        if (path == null) {
            pitchShiftSemitones = normalized
            playbackError = null
            return
        }
        Log.i(
            tag,
            "set pitch=$normalized positionMs=$preservePositionMs shouldResume=$shouldResume",
        )
        val activePlayer = playerOrNull
        val applyResult =
            if (activePlayer == null) {
                0
            } else {
                configureStereoPcmOutput(activePlayer, "setPitchShift")
                applyPitchShiftToPlayer(activePlayer, normalized)
            }
        check(applyResult and pitchAppliedToPlayer != 0) {
            "Android libVLC 播放器无法配置变调。"
        }
        pitchShiftSemitones = normalized
        playbackError = null
        val appliedToAudioOutput = applyResult and pitchAppliedToAudioOutput != 0
        Log.i(
            tag,
            "configured pitch=$normalized audioOutputApplied=$appliedToAudioOutput",
        )
        schedulePitchShiftReapply("setPitchShift")
    }

    private fun clearMedia() {
        openGeneration.incrementAndGet()
        cancelPendingOpen()
        stopPositionUpdates()
        cancelPendingAudioOutputModeApply()
        cancelPendingAudioOutputSwitchUnmute()
        cancelPendingPitchShiftReapply()
        restoreVolumeAfterAudioOutputSwitchMasking()
        pendingPlaybackRequest = null
        setKeepScreenOnRequested(false)
        player.stop()
        playbackCompleted = false
        playbackError = null
        currentMediaPath = null
        currentPlaybackPath = null
        lastKnownPositionMs = 0L
        lastKnownDurationMs = 0L
        lastKnownVoutCount = 0
        videoWidth = 0
        videoHeight = 0
        appliedSingleTrackAudioOutputMode = null
        selectedAudioTrackTitle = null
        selectedAudioChannelCount = null
    }

    private fun snapshot(): Map<String, Any?> {
        val player = playerOrNull
        updateSelectedAudioTrackInfo()
        val mediaTrackCounts = resolvedMediaTrackCounts()
        val audioTracks = availableAudioTracks()
        return mapOf(
            "isPlaying" to (player?.isPlaying ?: false),
            "isPlaybackCompleted" to playbackCompleted,
            "hasVideoOutput" to (player != null && lastKnownVoutCount > 0),
            "playbackPositionMs" to currentPositionMs,
            "playbackDurationMs" to currentDurationMs,
            "videoTrackCount" to mediaTrackCounts.video,
            "audioTrackCount" to maxOf(mediaTrackCounts.audio, resolvedAudioTrackCount(audioTracks)),
            "pitchShiftSemitones" to pitchShiftSemitones,
            "playbackError" to playbackError,
            "selectedAudioTrackTitle" to selectedAudioTrackTitle,
            "selectedAudioChannelCount" to selectedAudioChannelCount,
            "textureId" to textureId,
            "videoWidth" to videoWidth,
            "videoHeight" to videoHeight,
        )
    }

    private fun pushSnapshot() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(snapshot())
        } else {
            mainHandler.post { eventSink?.success(snapshot()) }
        }
    }

    private fun pushProgressUpdate() {
        val event =
            mapOf(
                "eventKind" to "progress",
                "playbackPositionMs" to currentPositionMs,
                "playbackDurationMs" to currentDurationMs,
            )
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(event)
        } else {
            mainHandler.post { eventSink?.success(event) }
        }
    }

    private fun updateSelectedAudioTrackInfo() {
        val player = playerOrNull
        val audioTracks = availableAudioTracks()
        if (audioTracks.isEmpty()) {
            selectedAudioChannelCount = null
            selectedAudioTrackTitle =
                if ((player?.getAudioTrack() ?: -1) >= 0) {
                    "音轨 1"
                } else {
                    null
                }
            return
        }
        val selectedTrack =
            audioTracks.firstOrNull { it.id == player?.getAudioTrack() }
                ?: audioTracks.firstOrNull()
        selectedAudioTrackTitle = selectedTrack?.title
        selectedAudioChannelCount = selectedTrack?.channelCount
    }

    private fun resolvedAudioTrackCount(audioTracks: List<AudioTrackCandidate>): Int {
        if (audioTracks.isNotEmpty()) {
            return audioTracks.size
        }
        return if (playerOrNull?.getAudioTrack() ?: -1 >= 0) 1 else 0
    }

    private fun availableAudioTracks(): List<AudioTrackCandidate> {
        val player = playerOrNull ?: return emptyList()
        val trackDescriptions = player.getAudioTracks()
        if (trackDescriptions != null) {
            val candidates =
                trackDescriptions
                    .filter { it.id >= 0 }
                    .mapIndexed { index, track ->
                        val title = track.name.takeIf { it.isNotBlank() } ?: "音轨 ${index + 1}"
                        AudioTrackCandidate(
                            id = track.id,
                            title = title,
                            channelCount = resolveAudioTrackChannelCount(track.id),
                        )
                    }
            if (candidates.isNotEmpty()) {
                return candidates
            }
        }

        val media = player.getMedia() ?: return emptyList()
        val candidates = mutableListOf<AudioTrackCandidate>()
        val trackCount = media.getTrackCount()
        for (index in 0 until trackCount) {
            val track = media.getTrack(index) as? IMedia.AudioTrack ?: continue
            val title =
                track.description?.takeIf { it.isNotBlank() }
                    ?: track.language?.takeIf { it.isNotBlank() }
                    ?: "音轨 ${candidates.size + 1}"
            candidates +=
                AudioTrackCandidate(
                    id = track.id,
                    title = title,
                    channelCount = track.channels,
                )
        }
        return candidates
    }

    private fun resolvedMediaTrackCounts(): MediaTrackCounts {
        val player = playerOrNull ?: return MediaTrackCounts(0, 0)
        val media = player.getMedia() ?: return MediaTrackCounts(0, 0)
        var videoTracks = 0
        var audioTracks = 0
        val trackCount = media.getTrackCount()
        for (index in 0 until trackCount) {
            when (media.getTrack(index).type) {
                IMedia.Track.Type.Video -> videoTracks += 1
                IMedia.Track.Type.Audio -> audioTracks += 1
            }
        }
        return MediaTrackCounts(
            video = videoTracks,
            audio = audioTracks,
        )
    }

    private fun resolveAudioTrackChannelCount(trackId: Int): Int? {
        val player = playerOrNull ?: return null
        val media = player.getMedia() ?: return null
        val trackCount = media.getTrackCount()
        for (index in 0 until trackCount) {
            val track = media.getTrack(index)
            if (track.type != IMedia.Track.Type.Audio || track.id != trackId) {
                continue
            }
            return (track as? IMedia.AudioTrack)?.channels
        }
        return null
    }

    private fun preferredAudioTrackForMode(
        mode: AudioOutputMode,
        candidates: List<AudioTrackCandidate>,
    ): AudioTrackCandidate {
        val originalKeywords = listOf("原唱", "人声", "vocal", "original", "lead")
        val accompanimentKeywords = listOf("伴唱", "伴奏", "karaoke", "instrumental", "music", "bgm")
        val keywords = if (mode == AudioOutputMode.ORIGINAL) originalKeywords else accompanimentKeywords
        return candidates.firstOrNull { candidate ->
            val text = candidate.title.lowercase()
            keywords.any(text::contains)
        }
            ?: if (mode == AudioOutputMode.ACCOMPANIMENT && candidates.size > 1) {
                candidates[1]
            } else {
                candidates.first()
            }
    }

    private fun applyRequestedAudioOutputModeIfPossible() {
        val mediaPath = currentMediaPath ?: return
        if (isApplyingAudioOutputMode) {
            return
        }

        val audioTracks = availableAudioTracks()
        Log.i(
            tag,
            "applyAudioOutputMode requested=$requestedAudioOutputMode source=$mediaPath playback=$currentPlaybackPath audioTracks=${audioTracks.size}",
        )
        isApplyingAudioOutputMode = true
        try {
            if (audioTracks.size > 1) {
                playbackError = null
                if (appliedSingleTrackAudioOutputMode != null) {
                    restoreStereoAudioChannelRouting()
                }
                val targetTrack = preferredAudioTrackForMode(requestedAudioOutputMode, audioTracks)
                if (player.getAudioTrack() != targetTrack.id) {
                    player.setAudioTrack(targetTrack.id)
                }
                selectedAudioTrackTitle = targetTrack.title
                selectedAudioChannelCount = targetTrack.channelCount
                hasPendingAudioOutputModeApply = false
                scheduleVolumeRestoreAfterAudioOutputSwitchMasking()
                return
            }

            if (libVlcBridgeLoaded && singleTrackNativeChannelRoutingAvailable != false) {
                if (appliedSingleTrackAudioOutputMode == requestedAudioOutputMode) {
                    hasPendingAudioOutputModeApply = false
                    return
                }
                if (applySingleTrackAudioChannelRouting(requestedAudioOutputMode)) {
                    playbackError = null
                    updateSelectedAudioTrackInfo()
                    hasPendingAudioOutputModeApply = false
                    scheduleVolumeRestoreAfterAudioOutputSwitchMasking()
                    return
                }
                Log.w(tag, "single-track audio routing not applied for $mediaPath")
                restoreVolumeAfterAudioOutputSwitchMasking()
                return
            }

            if (player.instance == 0L || player.getMedia() == null) {
                restoreVolumeAfterAudioOutputSwitchMasking()
                return
            }

            Log.i(tag, "audio track metadata not ready for $mediaPath")
            restoreVolumeAfterAudioOutputSwitchMasking()
        } catch (error: Exception) {
            playbackError = "${localizedModeName(requestedAudioOutputMode)}切换失败：${error.message ?: error}"
            restoreVolumeAfterAudioOutputSwitchMasking()
            Log.e(tag, "applyRequestedAudioOutputMode failed", error)
        } finally {
            isApplyingAudioOutputMode = false
        }
    }

    private fun applyRequestedAudioOutputModeIfPending() {
        if (!hasPendingAudioOutputModeApply) {
            return
        }
        if (pendingAudioOutputModeApplyRunnable != null) {
            return
        }
        applyRequestedAudioOutputModeIfPossible()
    }

    private fun requestAudioOutputModeApply() {
        cancelPendingAudioOutputModeApply()
        beginAudioOutputSwitchMasking()
        if (!mutedForAudioOutputSwitch) {
            applyRequestedAudioOutputModeIfPossible()
            return
        }
        val runnable =
            Runnable {
                pendingAudioOutputModeApplyRunnable = null
                applyRequestedAudioOutputModeIfPossible()
            }
        pendingAudioOutputModeApplyRunnable = runnable
        mainHandler.postDelayed(runnable, audioOutputSwitchApplyDelayMs)
    }

    private fun applySingleTrackAudioChannelRouting(mode: AudioOutputMode): Boolean {
        if (!libVlcBridgeLoaded || singleTrackNativeChannelRoutingAvailable == false) {
            return false
        }
        val playerInstance = player.instance
        if (playerInstance == 0L) {
            return false
        }
        val targetChannel =
            if (mode == AudioOutputMode.ACCOMPANIMENT) {
                libVlcAudioChannelLeft
            } else {
                libVlcAudioChannelRight
            }
        return try {
            val applied = nativeSetAudioChannel(playerInstance, targetChannel)
            if (applied) {
                singleTrackNativeChannelRoutingAvailable = true
                appliedSingleTrackAudioOutputMode = mode
            }
            applied
        } catch (error: UnsatisfiedLinkError) {
            singleTrackNativeChannelRoutingAvailable = false
            Log.e(tag, "nativeSetAudioChannel missing", error)
            false
        }
    }

    private fun restoreStereoAudioChannelRouting() {
        if (!libVlcBridgeLoaded || singleTrackNativeChannelRoutingAvailable == false) {
            appliedSingleTrackAudioOutputMode = null
            return
        }
        try {
            if (player.instance != 0L) {
                nativeSetAudioChannel(player.instance, libVlcAudioChannelStereo)
            }
        } catch (_: UnsatisfiedLinkError) {
            singleTrackNativeChannelRoutingAvailable = false
        } finally {
            appliedSingleTrackAudioOutputMode = null
        }
    }

    private fun beginAudioOutputSwitchMasking() {
        val player = playerOrNull ?: return
        if (!player.isPlaying) {
            return
        }
        cancelPendingAudioOutputSwitchUnmute()
        val currentVolume = player.getVolume()
        if (currentVolume <= 0) {
            mutedForAudioOutputSwitch = false
            return
        }
        volumeBeforeAudioOutputSwitchMute = currentVolume
        if (player.setVolume(0) == 0) {
            mutedForAudioOutputSwitch = true
            Log.i(tag, "mute audio during output switch volume=$currentVolume")
        }
    }

    private fun scheduleVolumeRestoreAfterAudioOutputSwitchMasking() {
        if (!mutedForAudioOutputSwitch) {
            return
        }
        cancelPendingAudioOutputSwitchUnmute()
        val runnable =
            Runnable {
                pendingAudioOutputSwitchUnmuteRunnable = null
                restoreVolumeAfterAudioOutputSwitchMasking()
            }
        pendingAudioOutputSwitchUnmuteRunnable = runnable
        mainHandler.postDelayed(runnable, audioOutputSwitchMuteDurationMs)
    }

    private fun cancelPendingAudioOutputSwitchUnmute() {
        pendingAudioOutputSwitchUnmuteRunnable?.let {
            mainHandler.removeCallbacks(it)
            pendingAudioOutputSwitchUnmuteRunnable = null
        }
    }

    private fun cancelPendingAudioOutputModeApply() {
        pendingAudioOutputModeApplyRunnable?.let {
            mainHandler.removeCallbacks(it)
            pendingAudioOutputModeApplyRunnable = null
        }
    }

    private fun reapplyPitchShiftAfterAudioOutputChange(
        reason: String,
        retryAttempt: Int = 0,
    ) {
        if (pitchShiftSemitones == 0 || currentPlaybackPath == null) {
            return
        }
        val activePlayer = playerOrNull ?: return
        val applyResult = applyPitchShiftToPlayer(activePlayer, pitchShiftSemitones)
        val playerConfigured = applyResult and pitchAppliedToPlayer != 0
        val audioOutputApplied = applyResult and pitchAppliedToAudioOutput != 0
        Log.i(
            tag,
            "reapply pitch=$pitchShiftSemitones reason=$reason " +
                "attempt=$retryAttempt playerConfigured=$playerConfigured " +
                "audioOutputApplied=$audioOutputApplied",
        )
        if (!playerConfigured) {
            playbackError = "Android libVLC 播放器无法配置变调。"
            return
        }
        if (audioOutputApplied) {
            cancelPendingPitchShiftReapply()
        } else if (retryAttempt < maxPitchReapplyAttempts) {
            schedulePitchShiftReapply(reason, retryAttempt + 1)
        } else {
            playbackError = "Android libVLC 音频输出未就绪，变调暂未生效。"
            Log.w(tag, "pitch audio output unavailable after $retryAttempt attempts")
        }
    }

    private fun schedulePitchShiftReapply(
        reason: String,
        retryAttempt: Int = 1,
    ) {
        if (pitchShiftSemitones == 0 || currentPlaybackPath == null) {
            cancelPendingPitchShiftReapply()
            return
        }
        cancelPendingPitchShiftReapply()
        val runnable =
            Runnable {
                pendingPitchShiftReapplyRunnable = null
                reapplyPitchShiftAfterAudioOutputChange(reason, retryAttempt)
            }
        pendingPitchShiftReapplyRunnable = runnable
        mainHandler.postDelayed(runnable, pitchReapplyDelayMs)
    }

    private fun cancelPendingPitchShiftReapply() {
        pendingPitchShiftReapplyRunnable?.let {
            mainHandler.removeCallbacks(it)
            pendingPitchShiftReapplyRunnable = null
        }
    }

    private fun restoreVolumeAfterAudioOutputSwitchMasking() {
        if (!mutedForAudioOutputSwitch) {
            return
        }
        val player = playerOrNull
        mutedForAudioOutputSwitch = false
        if (player == null || player.instance == 0L) {
            return
        }
        player.setVolume(volumeBeforeAudioOutputSwitchMute)
        Log.i(tag, "restore audio after output switch volume=$volumeBeforeAudioOutputSwitchMute")
    }

    private val currentPositionMs: Long
        get() =
            playerOrNull?.time?.takeIf { it >= 0L }
                ?: lastKnownPositionMs

    private val currentDurationMs: Long
        get() =
            playerOrNull?.length?.takeIf { it > 0L }
                ?: lastKnownDurationMs

    private val isNearMediaEnd: Boolean
        get() {
            val durationMs = maxOf(currentDurationMs, lastKnownDurationMs)
            if (durationMs <= 0L) {
                return false
            }
            val positionMs = maxOf(currentPositionMs, lastKnownPositionMs)
            return positionMs >= maxOf(durationMs - 1500L, 0L)
        }

    private fun buildMedia(path: String): Media {
        val media =
            if (path.startsWith("content://")) {
                Media(libVlc, Uri.parse(path))
            } else {
                Media(libVlc, path)
            }
        applyLowLatencyMediaOptions(media)
        return media
    }

    private fun normalizePitchShift(semitones: Int): Int {
        return semitones.coerceIn(minPitchShiftSemitones, maxPitchShiftSemitones)
    }

    private fun buildLibVlcOptions(): ArrayList<String> {
        val isDebuggable =
            (applicationContext.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        val verbosityOption = if (isDebuggable) "--verbose=2" else "--verbose=0"
        return arrayListOf(
            verbosityOption,
            "--file-caching=$lowLatencyCachingMs",
            "--disc-caching=$lowLatencyCachingMs",
            "--network-caching=$lowLatencyCachingMs",
            "--live-caching=$lowLatencyCachingMs",
            "--clock-jitter=0",
            "--clock-synchro=0",
            "--no-spdif",
        )
    }

    private fun applyLowLatencyMediaOptions(media: Media) {
        media.addOption(":file-caching=$lowLatencyCachingMs")
        media.addOption(":disc-caching=$lowLatencyCachingMs")
        media.addOption(":network-caching=$lowLatencyCachingMs")
        media.addOption(":live-caching=$lowLatencyCachingMs")
        media.addOption(":clock-jitter=0")
        media.addOption(":clock-synchro=0")
    }

    private fun ensurePlayablePath(path: String) {
        if (path.startsWith("content://")) {
            return
        }
        val file = File(path)
        require(file.exists()) { "本地视频文件不存在：$path" }
    }

    private fun ensureNotCancelled(generation: Long) {
        if (isDisposed || openGeneration.get() != generation || Thread.currentThread().isInterrupted) {
            throw CancellationException("open generation $generation cancelled")
        }
    }

    private fun cacheContentUri(
        path: String,
        generation: Long,
    ): String {
        ensureNotCancelled(generation)
        val uri = Uri.parse(path)
        val cacheDir =
            File(applicationContext.cacheDir, pickedMediaCacheDirName).also { dir ->
                if (!dir.exists() && !dir.mkdirs() && !dir.exists()) {
                    throw IOException("无法创建缓存目录：${dir.absolutePath}")
                }
            }
        val canonicalCacheDir = cacheDir.canonicalFile
        val metadata = resolveContentMetadata(uri)
        val cacheFileName = buildCacheFileName(path, metadata)
        val outputFile = File(cacheDir, cacheFileName)
        val outputCanonical = outputFile.canonicalFile
        check(outputCanonical.parentFile == canonicalCacheDir) {
            "非法缓存文件路径：$cacheFileName"
        }
        val tempFile = File(cacheDir, "$cacheFileName.part")
        val tempCanonical = tempFile.canonicalFile
        check(tempCanonical.parentFile == canonicalCacheDir) {
            "非法临时缓存文件路径：$cacheFileName.part"
        }

        val activePath = currentPlaybackPath?.let { runCatching { File(it).canonicalPath }.getOrNull() }
        val protectedPaths =
            buildSet {
                add(outputCanonical.path)
                if (activePath != null) {
                    add(activePath)
                }
            }

        val cachedSizeMatches =
            outputFile.isFile &&
                outputFile.length() > 0L &&
                (metadata.sizeBytes == null || outputFile.length() == metadata.sizeBytes)
        if (cachedSizeMatches) {
            outputFile.setLastModified(System.currentTimeMillis())
            prunePickedMediaCache(cacheDir, protectedPaths)
            Log.i(
                tag,
                "content cache hit name=${outputFile.name} bytes=${outputFile.length()}",
            )
            return outputFile.absolutePath
        }

        if (tempFile.exists()) {
            tempFile.delete()
        }
        val writeProtectedPaths =
            buildSet {
                addAll(protectedPaths)
                add(tempCanonical.path)
            }
        var renamed = false
        try {
            ensureNotCancelled(generation)
            applicationContext.contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(tempFile).use { output ->
                    val buffer = ByteArray(cacheCopyBufferBytes)
                    while (true) {
                        ensureNotCancelled(generation)
                        val bytesRead = input.read(buffer)
                        if (bytesRead < 0) {
                            break
                        }
                        if (bytesRead > 0) {
                            output.write(buffer, 0, bytesRead)
                        }
                    }
                    output.flush()
                }
            } ?: error("无法读取所选视频")

            ensureNotCancelled(generation)
            if (!tempFile.renameTo(outputFile)) {
                if (outputFile.exists()) {
                    outputFile.delete()
                }
                if (!tempFile.renameTo(outputFile)) {
                    throw IOException("无法提交缓存文件：${outputFile.absolutePath}")
                }
            }
            renamed = true
            outputFile.setLastModified(System.currentTimeMillis())
            prunePickedMediaCache(cacheDir, writeProtectedPaths)
            Log.i(
                tag,
                "content cache write name=${outputFile.name} bytes=${outputFile.length()}",
            )
            return outputFile.absolutePath
        } finally {
            if (!renamed && tempFile.exists()) {
                tempFile.delete()
            }
        }
    }

    private fun prunePickedMediaCache(
        cacheDir: File,
        protectedCanonicalPaths: Set<String>,
    ) {
        val files = cacheDir.listFiles()?.filter { it.isFile } ?: return
        val entries = mutableListOf<CacheEntry>()
        for (file in files) {
            val canonicalPath = runCatching { file.canonicalPath }.getOrNull() ?: continue
            if (file.name.endsWith(".part")) {
                if (canonicalPath !in protectedCanonicalPaths) {
                    file.delete()
                }
                continue
            }
            entries +=
                CacheEntry(
                    file = file,
                    canonicalPath = canonicalPath,
                    length = file.length().coerceAtLeast(0L),
                    lastModified = file.lastModified(),
                )
        }

        var totalBytes = entries.sumOf { it.length }
        var totalFiles = entries.size
        if (totalBytes <= maxPickedMediaCacheBytes && totalFiles <= maxPickedMediaCacheFiles) {
            return
        }

        val sortedOldestFirst =
            entries.sortedWith(compareBy<CacheEntry>({ it.lastModified }, { it.canonicalPath }))
        var evictedFiles = 0
        var evictedBytes = 0L
        for (entry in sortedOldestFirst) {
            if (totalBytes <= maxPickedMediaCacheBytes && totalFiles <= maxPickedMediaCacheFiles) {
                break
            }
            if (entry.canonicalPath in protectedCanonicalPaths) {
                continue
            }
            if (entry.file.delete() || !entry.file.exists()) {
                totalBytes -= entry.length
                totalFiles -= 1
                evictedFiles += 1
                evictedBytes += entry.length
            }
        }
        if (evictedFiles > 0) {
            Log.i(
                tag,
                "pruned picked_media cache evictedFiles=$evictedFiles evictedBytes=$evictedBytes remainingFiles=$totalFiles remainingBytes=$totalBytes",
            )
        }
    }

    private fun resolveContentMetadata(uri: Uri): ContentMetadata {
        var displayName: String? = null
        var sizeBytes: Long? = null
        runCatching {
            val projection = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            applicationContext.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIndex >= 0 && !cursor.isNull(nameIndex)) {
                        displayName = cursor.getString(nameIndex)
                    }
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                        sizeBytes = cursor.getLong(sizeIndex).takeIf { it >= 0L }
                    }
                }
            }
        }.onFailure { error ->
            Log.w(tag, "Unable to query openable metadata for $uri", error)
        }

        val lastModifiedMs =
            runCatching {
                val projection = arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                applicationContext.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                    if (!cursor.moveToFirst()) {
                        return@use null
                    }
                    val index = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                    if (index >= 0 && !cursor.isNull(index)) {
                        cursor.getLong(index).takeIf { it >= 0L }
                    } else {
                        null
                    }
                }
            }.getOrNull()

        return ContentMetadata(
            displayName = displayName,
            sizeBytes = sizeBytes,
            lastModifiedMs = lastModifiedMs,
        )
    }

    private fun buildCacheFileName(
        path: String,
        metadata: ContentMetadata,
    ): String {
        val keyMaterial =
            buildString {
                append(path)
                append('\n')
                append(metadata.sizeBytes ?: -1L)
                append('\n')
                append(metadata.lastModifiedMs ?: -1L)
            }
        val digest = sha256Hex(keyMaterial)
        val safeName = sanitizeDisplayName(metadata.displayName)
        return "${digest}_$safeName"
    }

    private fun sha256Hex(value: String): String {
        val bytes = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
        val hex = StringBuilder(bytes.size * 2)
        for (byte in bytes) {
            val unsigned = byte.toInt() and 0xFF
            hex.append("0123456789abcdef"[unsigned ushr 4])
            hex.append("0123456789abcdef"[unsigned and 0x0F])
        }
        return hex.toString()
    }

    private fun sanitizeDisplayName(rawName: String?): String {
        if (rawName.isNullOrBlank()) {
            return "picked_video"
        }
        val baseName = rawName.substringAfterLast('/').substringAfterLast('\\')
        var cleaned = baseName.replace(illegalFileNameCharsRegex, "_")
        while (cleaned.contains("..")) {
            cleaned = cleaned.replace("..", "_")
        }
        cleaned = cleaned.trim { it == '.' || it.isWhitespace() }
        if (cleaned.isEmpty()) {
            return "picked_video"
        }
        return truncateUtf8FileName(cleaned, maxSanitizedFileNameBytes)
    }

    private fun truncateUtf8FileName(
        fileName: String,
        maxBytes: Int,
    ): String {
        if (fileName.toByteArray(Charsets.UTF_8).size <= maxBytes) {
            return fileName
        }
        val dotIndex = fileName.lastIndexOf('.')
        val extension =
            if (dotIndex > 0) {
                val candidate = fileName.substring(dotIndex)
                if (
                    safeExtensionRegex.matches(candidate) &&
                    candidate.toByteArray(Charsets.UTF_8).size <= maxSanitizedExtensionBytes
                ) {
                    candidate
                } else {
                    ""
                }
            } else {
                ""
            }
        val stem = if (extension.isNotEmpty()) fileName.substring(0, dotIndex) else fileName
        val maxStemBytes = maxBytes - extension.toByteArray(Charsets.UTF_8).size
        val builder = StringBuilder()
        var usedBytes = 0
        for (ch in stem) {
            val charBytes = ch.toString().toByteArray(Charsets.UTF_8).size
            if (usedBytes + charBytes > maxStemBytes) {
                break
            }
            builder.append(ch)
            usedBytes += charBytes
        }
        val truncatedStem = builder.toString().trim { it == '.' || it.isWhitespace() }
        if (truncatedStem.isEmpty()) {
            return "picked_video$extension"
        }
        return "$truncatedStem$extension"
    }

    private fun parseAudioOutputMode(mode: String?): AudioOutputMode {
        return when (mode?.lowercase()) {
            "accompaniment" -> AudioOutputMode.ACCOMPANIMENT
            else -> AudioOutputMode.ORIGINAL
        }
    }

    private fun localizedModeName(mode: AudioOutputMode): String {
        return if (mode == AudioOutputMode.ACCOMPANIMENT) {
            "伴唱"
        } else {
            "原唱"
        }
    }

    private fun handlePlaybackFailure(
        error: Throwable,
        message: String = "Android libVLC 播放失败。",
    ): String {
        playbackError = "$message ${error.message ?: error}"
        Log.e(tag, playbackError, error)
        pushSnapshot()
        return playbackError ?: message
    }

    private fun eventName(eventType: Int): String {
        return when (eventType) {
            MediaPlayer.Event.Opening -> "Opening"
            MediaPlayer.Event.Buffering -> "Buffering"
            MediaPlayer.Event.Playing -> "Playing"
            MediaPlayer.Event.Paused -> "Paused"
            MediaPlayer.Event.Stopped -> "Stopped"
            MediaPlayer.Event.EndReached -> "EndReached"
            MediaPlayer.Event.EncounteredError -> "EncounteredError"
            MediaPlayer.Event.TimeChanged -> "TimeChanged"
            MediaPlayer.Event.LengthChanged -> "LengthChanged"
            MediaPlayer.Event.Vout -> "Vout"
            MediaPlayer.Event.ESAdded -> "ESAdded"
            MediaPlayer.Event.ESDeleted -> "ESDeleted"
            MediaPlayer.Event.ESSelected -> "ESSelected"
            MediaPlayer.Event.MediaChanged -> "MediaChanged"
            else -> eventType.toString()
        }
    }
}
