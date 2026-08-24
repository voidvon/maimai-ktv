package com.virjay.ktv.cast

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.MediaMetadata
import com.google.android.gms.cast.MediaSeekOptions
import com.google.android.gms.cast.MediaStatus
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastSession
import com.google.android.gms.cast.framework.SessionManagerListener
import com.google.android.gms.cast.framework.media.RemoteMediaClient
import com.google.android.gms.common.api.PendingResult
import java.net.URI
import java.util.concurrent.atomic.AtomicLong

internal sealed interface CastRuntimeOutcome {
    data object Success : CastRuntimeOutcome

    data class Failure(
        val code: String,
        val message: String,
    ) : CastRuntimeOutcome
}

internal class CastRuntimeException(
    val code: String,
    override val message: String,
    cause: Throwable? = null,
) : IllegalStateException(message, cause)

internal class CastRuntimeOperation internal constructor(
    private var observer: ((CastRuntimeOutcome) -> Unit)?,
) {
    private var isCompleted = false

    fun detach() {
        observer = null
    }

    internal fun complete(outcome: CastRuntimeOutcome) {
        if (isCompleted) {
            return
        }
        isCompleted = true
        val completion = observer
        observer = null
        runCatching { completion?.invoke(outcome) }
    }
}

/**
 * Process-scoped owner for Cast state and locally hosted media.
 *
 * A Flutter engine can be detached while a receiver is still reading a media URL. Keeping this
 * state outside [KtvCastHost] prevents an Activity recreation from closing the HTTP server or
 * deleting the files underneath the receiver.
 */
internal object KtvCastRuntime : SessionManagerListener<CastSession> {
    private const val listenerDetachGraceMs = 15_000L
    private const val clearRemoteMediaTimeoutMs = 10_000L
    private const val remoteTerminalSettleMs = 3_000L

    private enum class RemoteOperationKind {
        OTHER,
        LOAD,
        CLEAR,
    }

    private enum class ActiveTransport {
        GOOGLE_CAST,
        DLNA,
    }

    interface Listener {
        fun onCastRuntimeChanged()

        fun onCastSessionEnded()
    }

    private class HostedMedia(
        val preparedMedia: PreparedCastMedia,
        val registration: CastMediaRegistration,
        val title: String,
        val sourcePath: String,
    ) {
        var isReleased = false
    }

    private class PendingRemoteOperation(
        val operationName: String,
        val operation: CastRuntimeOperation,
        val onSuccess: () -> Unit,
        val onFinished: () -> Unit,
        val kind: RemoteOperationKind,
        val hostedMedia: HostedMedia?,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val snapshotRevision = AtomicLong(0L)
    private val listeners = linkedSetOf<Listener>()
    private val loadingMedia = mutableMapOf<HostedMedia, Int>()
    private val clearingMedia = mutableSetOf<HostedMedia>()
    private val pendingRemoteOperations = mutableSetOf<PendingRemoteOperation>()
    private val remoteCallback =
        object : RemoteMediaClient.Callback() {
            override fun onStatusUpdated() {
                val playerState = remoteMediaClient?.mediaStatus?.playerState
                if (
                    playerState == MediaStatus.PLAYER_STATE_PLAYING ||
                    playerState == MediaStatus.PLAYER_STATE_BUFFERING ||
                    playerState == MediaStatus.PLAYER_STATE_LOADING
                ) {
                    hasTerminalRemoteError = false
                }
                notifyChanged()
            }

            override fun onMetadataUpdated() {
                notifyChanged()
            }

            override fun onMediaError(error: com.google.android.gms.cast.MediaError) {
                hasTerminalRemoteError = true
                lastError = error.reason.orEmpty().ifBlank { "电视无法播放当前媒体" }
                notifyChanged()
            }
        }
    private val progressListener =
        RemoteMediaClient.ProgressListener { _, _ -> notifyChanged() }

    private var applicationContext: Context? = null
    private var mediaPreparer: CastMediaPreparer? = null
    private var castInitializationStarted = false
    private var castContext: CastContext? = null
    private var remoteMediaClient: RemoteMediaClient? = null
    private var activeTransport: ActiveTransport? = null
    private var dlnaDevice: DlnaDevice? = null
    private var dlnaClient: DlnaAvTransportClient? = null
    private var dlnaStatusRequestInFlight = false
    private var dlnaConsecutiveStatusFailures = 0
    private var dlnaHasRemoteMedia = false
    private var dlnaIsPlaying = false
    private var dlnaIsBuffering = false
    private var dlnaIsPlaybackCompleted = false
    private var dlnaPlaybackPositionMs = 0L
    private var dlnaPlaybackDurationMs = 0L
    private var mediaServer: CastMediaHttpServer? = null
    private var preparedMedia: HostedMedia? = null
    private var activeMedia: HostedMedia? = null
    private var activeMediaUrl: String? = null
    private var activePreparation: CastRuntimeOperation? = null
    private var activeClearRemoteOperation: PendingRemoteOperation? = null
    private var streamingServiceStarted = false
    private var isSupported = false
    private var isPreparing = false
    private var preparationProgress = 0
    private var activeAudioMode = CastAudioMode.ORIGINAL
    private var lastError: String? = null
    private var mediaGeneration = 0L
    private var isClearingRemoteMedia = false
    private var detachedCleanupDeadlineMs: Long? = null
    private var terminalCleanupSuppressedUntilMs = 0L
    private var hasTerminalRemoteError = false
    private var isRunningDetachedCleanup = false
    private var isDlnaDisconnecting = false
    private val dlnaDisconnectTimeoutRunnable =
        Runnable {
            if (!isDlnaDisconnecting || activeTransport != ActiveTransport.DLNA) {
                return@Runnable
            }
            teardownDlnaSession("cast_disconnected", "投屏设备连接已断开")
            notifySessionEnded()
        }
    private val clearRemoteMediaTimeoutRunnable =
        Runnable {
            val pending = activeClearRemoteOperation ?: return@Runnable
            activeClearRemoteOperation = null
            if (!pendingRemoteOperations.remove(pending)) {
                return@Runnable
            }
            val message = "等待电视停止媒体超时"
            lastError = message
            runCatching(pending.onFinished)
            notifyChanged()
            pending.operation.complete(
                CastRuntimeOutcome.Failure("cast_clear_remote_timeout", message),
            )
        }
    private val detachedCleanupRunnable = Runnable(::maybeCleanupDetachedRuntime)
    private val dlnaStatusPollRunnable = Runnable(::pollDlnaStatus)

    val currentCastContext: CastContext?
        get() = castContext

    val supported: Boolean
        get() = isSupported

    val unavailableMessage: String
        get() = lastError ?: "投屏服务尚未准备好"

    val connected: Boolean
        get() =
            if (activeTransport == ActiveTransport.DLNA) {
                dlnaDevice != null && dlnaClient != null && !isDlnaDisconnecting
            } else {
                castContext?.sessionManager?.currentCastSession?.isConnected == true
            }

    fun attach(
        context: Context,
        listener: Listener,
    ) {
        checkMainThread()
        listeners += listener
        detachedCleanupDeadlineMs = null
        mainHandler.removeCallbacks(detachedCleanupRunnable)
        initialize(context.applicationContext)
    }

    fun detach(listener: Listener) {
        checkMainThread()
        if (listeners.remove(listener) && listeners.isEmpty()) {
            scheduleDetachedCleanup()
        }
    }

    fun connectDlna(device: DlnaDevice) {
        checkMainThread()
        if (castContext?.sessionManager?.currentCastSession?.isConnected == true) {
            throw CastRuntimeException(
                "cast_already_connected",
                "请先断开当前 Google Cast 设备",
            )
        }
        if (activeTransport == ActiveTransport.DLNA && dlnaDevice?.id == device.id) {
            notifyChanged()
            return
        }

        failPendingRemoteOperations("cast_device_changed", "已切换投屏设备")
        cancelPreparation("cast_device_changed", "已切换投屏设备", notify = false)
        cleanupHostedMedia()
        closeDlnaClient()

        dlnaDevice = device
        dlnaClient = DlnaAvTransportClient(device)
        activeTransport = ActiveTransport.DLNA
        isDlnaDisconnecting = false
        resetDlnaPlaybackState()
        lastError = null
        notifyChanged()
        scheduleDlnaStatusPoll(dlnaInitialStatusDelayMs)
    }

    fun snapshot(): Map<String, Any?> {
        checkMainThread()
        val session = castContext?.sessionManager?.currentCastSession
        val remote = remoteMediaClient
        val mediaStatus = remote?.mediaStatus
        val playerState = mediaStatus?.playerState ?: MediaStatus.PLAYER_STATE_UNKNOWN
        val isDlna = activeTransport == ActiveTransport.DLNA && dlnaDevice != null
        val isConnected =
            if (isDlna) {
                dlnaClient != null && !isDlnaDisconnecting
            } else {
                session?.isConnected == true
            }
        return mapOf(
            "snapshotRevision" to snapshotRevision.incrementAndGet(),
            "isSupported" to isSupported,
            "isConnected" to isConnected,
            "deviceName" to
                if (isDlna) {
                    dlnaDevice?.friendlyName
                } else {
                    session?.castDevice?.friendlyName
                },
            "transportType" to if (isDlna) "dlna" else "googleCast",
            "activeSourcePath" to activeMedia?.sourcePath,
            "isPreparing" to isPreparing,
            "preparationProgress" to preparationProgress,
            "isPrepared" to (preparedMedia?.isReleased == false),
            "hasRemoteMedia" to
                if (isDlna) {
                    dlnaHasRemoteMedia || activeMedia != null
                } else {
                    remote?.hasMediaSession() == true
                },
            "isPlaying" to
                if (isDlna) {
                    dlnaIsPlaying
                } else {
                    playerState == MediaStatus.PLAYER_STATE_PLAYING
                },
            "isBuffering" to
                if (isDlna) {
                    dlnaIsBuffering
                } else {
                    playerState == MediaStatus.PLAYER_STATE_BUFFERING ||
                        playerState == MediaStatus.PLAYER_STATE_LOADING
                },
            "isPlaybackCompleted" to
                if (isDlna) {
                    dlnaIsPlaybackCompleted
                } else {
                    playerState == MediaStatus.PLAYER_STATE_IDLE &&
                        mediaStatus?.idleReason == MediaStatus.IDLE_REASON_FINISHED
                },
            "playbackPositionMs" to
                if (isDlna) {
                    dlnaPlaybackPositionMs
                } else {
                    remote?.approximateStreamPosition ?: 0L
                },
            "playbackDurationMs" to
                if (isDlna) {
                    dlnaPlaybackDurationMs
                } else {
                    remote?.streamDuration ?: 0L
                },
            "audioOutputMode" to
                if (activeAudioMode == CastAudioMode.ACCOMPANIMENT) {
                    "accompaniment"
                } else {
                    "original"
                },
            "error" to lastError,
        )
    }

    fun prepare(
        sourcePath: String,
        title: String,
        pitchShiftSemitones: Int,
        observer: (CastRuntimeOutcome) -> Unit,
    ): CastRuntimeOperation {
        checkMainThread()
        if (isClearingRemoteMedia) {
            throw CastRuntimeException("cast_media_clearing", "正在清理电视媒体")
        }
        if (!connected) {
            throw CastRuntimeException("cast_not_connected", "请先连接投屏设备")
        }

        replaceActivePreparation()
        isPreparing = true
        preparationProgress = 0
        lastError = null
        notifyChanged()

        try {
            ensureStreamingServiceStarted()
        } catch (error: Throwable) {
            failPreparationBeforeStart(error)
            throw CastRuntimeException(
                "cast_prepare_failed",
                lastError ?: "准备投屏媒体失败",
                error,
            )
        }

        val operation = CastRuntimeOperation(observer)
        activePreparation = operation
        try {
            requireNotNull(mediaPreparer).prepare(
                sourcePath = sourcePath,
                pitchShiftSemitones = pitchShiftSemitones,
                onSuccess = success@{ media ->
                    if (activePreparation !== operation) {
                        media.delete()
                        return@success
                    }
                    registerPreparedMedia(operation, media, title, sourcePath)
                },
                onError = { error -> failPreparation(operation, error) },
            )
        } catch (error: Throwable) {
            operation.detach()
            activePreparation = null
            mediaPreparer?.cancel()
            failPreparationBeforeStart(error)
            throw CastRuntimeException(
                "cast_prepare_failed",
                lastError ?: "准备投屏媒体失败",
                error,
            )
        }
        return operation
    }

    fun load(
        mode: CastAudioMode,
        positionMs: Long,
        autoplay: Boolean,
        observer: (CastRuntimeOutcome) -> Unit,
    ): CastRuntimeOperation {
        checkMainThread()
        if (isClearingRemoteMedia) {
            throw CastRuntimeException("cast_media_clearing", "正在清理电视媒体")
        }
        val mediaToLoad = preparedMedia
        if (mediaToLoad == null || mediaToLoad.isReleased) {
            throw CastRuntimeException("cast_not_prepared", "当前歌曲尚未准备完成")
        }
        if (activeTransport == ActiveTransport.DLNA) {
            return loadDlnaMedia(
                mediaToLoad = mediaToLoad,
                mode = mode,
                positionMs = positionMs,
                autoplay = autoplay,
                observer = observer,
            )
        }
        val remoteClient = requireRemoteClient()
        try {
            ensureStreamingServiceStarted()
        } catch (error: Throwable) {
            val message = "启动投屏服务失败：${error.message ?: error}"
            lastError = message
            notifyChanged()
            throw CastRuntimeException("cast_streaming_start_failed", message, error)
        }

        val urls = mediaToLoad.registration.urls
        val url = if (mode == CastAudioMode.ACCOMPANIMENT) urls.accompaniment else urls.original
        val metadata =
            MediaMetadata(MediaMetadata.MEDIA_TYPE_MOVIE).apply {
                putString(MediaMetadata.KEY_TITLE, mediaToLoad.title)
                putString(
                    MediaMetadata.KEY_SUBTITLE,
                    if (mode == CastAudioMode.ACCOMPANIMENT) "伴唱" else "原唱",
                )
            }
        val mediaInfo =
            MediaInfo.Builder(url)
                .setContentUrl(url)
                .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
                .setContentType("video/mp4")
                .setMetadata(metadata)
                .build()
        val loadRequest =
            MediaLoadRequestData.Builder()
                .setMediaInfo(mediaInfo)
                .setAutoplay(autoplay)
                .setCurrentTime(positionMs.coerceAtLeast(0L))
                .build()

        val loadGeneration = mediaGeneration
        retainForLoad(mediaToLoad)
        return startRemoteOperation(
            operationName = "加载投屏媒体",
            observer = observer,
            command = { remoteClient.load(loadRequest) },
            onSuccess = {
                if (loadGeneration != mediaGeneration || isClearingRemoteMedia) {
                    return@startRemoteOperation
                }
                val previousActive = activeMedia
                activeMedia = mediaToLoad
                activeMediaUrl = url
                activeAudioMode = mode
                hasTerminalRemoteError = false
                terminalCleanupSuppressedUntilMs =
                    SystemClock.uptimeMillis() + remoteTerminalSettleMs
                releaseIfUnused(previousActive)
            },
            onFinished = {
                releaseLoadReference(mediaToLoad)
                releaseIfUnused(mediaToLoad)
                closeServerIfUnused()
            },
            kind = RemoteOperationKind.LOAD,
            hostedMedia = mediaToLoad,
        )
    }

    private fun loadDlnaMedia(
        mediaToLoad: HostedMedia,
        mode: CastAudioMode,
        positionMs: Long,
        autoplay: Boolean,
        observer: (CastRuntimeOutcome) -> Unit,
    ): CastRuntimeOperation {
        val client = requireDlnaClient()
        try {
            ensureStreamingServiceStarted()
        } catch (error: Throwable) {
            val message = "启动投屏服务失败：${error.message ?: error}"
            lastError = message
            notifyChanged()
            throw CastRuntimeException("cast_streaming_start_failed", message, error)
        }

        val urls = mediaToLoad.registration.urls
        val url = if (mode == CastAudioMode.ACCOMPANIMENT) urls.accompaniment else urls.original
        val modeName = if (mode == CastAudioMode.ACCOMPANIMENT) "伴唱" else "原唱"
        val loadGeneration = mediaGeneration
        retainForLoad(mediaToLoad)
        dlnaIsBuffering = true
        dlnaIsPlaybackCompleted = false
        notifyChanged()

        return startDlnaRemoteOperation(
            operationName = "加载投屏媒体",
            observer = observer,
            command = { callback ->
                client.setMedia(
                    uri = url,
                    title = "${mediaToLoad.title} - $modeName",
                    positionMs = positionMs.coerceAtLeast(0L),
                    autoplay = autoplay,
                    callback = callback,
                )
            },
            onSuccess = {
                if (loadGeneration != mediaGeneration || isClearingRemoteMedia) {
                    return@startDlnaRemoteOperation
                }
                val previousActive = activeMedia
                activeMedia = mediaToLoad
                activeMediaUrl = url
                activeAudioMode = mode
                dlnaHasRemoteMedia = true
                dlnaIsPlaying = autoplay
                dlnaIsBuffering = false
                dlnaIsPlaybackCompleted = false
                dlnaPlaybackPositionMs = positionMs.coerceAtLeast(0L)
                hasTerminalRemoteError = false
                terminalCleanupSuppressedUntilMs =
                    SystemClock.uptimeMillis() + remoteTerminalSettleMs
                releaseIfUnused(previousActive)
                scheduleDlnaStatusPoll(dlnaCommandStatusDelayMs)
            },
            onFinished = {
                dlnaIsBuffering = false
                releaseLoadReference(mediaToLoad)
                releaseIfUnused(mediaToLoad)
                closeServerIfUnused()
            },
            kind = RemoteOperationKind.LOAD,
            hostedMedia = mediaToLoad,
        )
    }

    fun play(observer: (CastRuntimeOutcome) -> Unit): CastRuntimeOperation =
        if (activeTransport == ActiveTransport.DLNA) {
            startSimpleDlnaOperation(
                operationName = "播放",
                observer = observer,
                command = { client, callback -> client.play(callback) },
                onSuccess = {
                    dlnaIsPlaying = true
                    dlnaIsPlaybackCompleted = false
                },
            )
        } else {
            startSimpleRemoteOperation("播放", observer) { it.play() }
        }

    fun pause(observer: (CastRuntimeOutcome) -> Unit): CastRuntimeOperation =
        if (activeTransport == ActiveTransport.DLNA) {
            startSimpleDlnaOperation(
                operationName = "暂停",
                observer = observer,
                command = { client, callback -> client.pause(callback) },
                onSuccess = { dlnaIsPlaying = false },
            )
        } else {
            startSimpleRemoteOperation("暂停", observer) { it.pause() }
        }

    fun seek(
        positionMs: Long,
        observer: (CastRuntimeOutcome) -> Unit,
    ): CastRuntimeOperation {
        if (activeTransport == ActiveTransport.DLNA) {
            val targetPositionMs = positionMs.coerceAtLeast(0L)
            return startSimpleDlnaOperation(
                operationName = "拖动进度",
                observer = observer,
                command = { client, callback -> client.seek(targetPositionMs, callback) },
                onSuccess = {
                    dlnaPlaybackPositionMs = targetPositionMs
                    dlnaIsPlaybackCompleted = false
                },
            )
        }
        val options =
            MediaSeekOptions.Builder()
                .setPosition(positionMs.coerceAtLeast(0L))
                .build()
        return startSimpleRemoteOperation("拖动进度", observer) { it.seek(options) }
    }

    fun stop(observer: (CastRuntimeOutcome) -> Unit): CastRuntimeOperation {
        checkMainThread()
        failPendingRemoteOperations("cast_stopped", "投屏已停止")
        cancelPreparation("cast_stopped", "投屏已停止", notify = false)
        stopStreamingServiceIfNoActiveMedia()
        return if (activeTransport == ActiveTransport.DLNA) {
            startSimpleDlnaOperation(
                operationName = "停止",
                observer = observer,
                onSuccess = ::cleanupHostedMedia,
                command = { client, callback -> client.stop(callback) },
            )
        } else {
            startSimpleRemoteOperation(
                operationName = "停止",
                observer = observer,
                onSuccess = ::cleanupHostedMedia,
            ) { it.stop() }
        }
    }

    fun cancelPrepare() {
        checkMainThread()
        cancelPreparation("prepare_cancelled", "已取消准备投屏媒体", notify = false)
        val previousPrepared = preparedMedia
        preparedMedia = activeMedia
        releaseIfUnused(previousPrepared)
        closeServerIfUnused()
        notifyChanged()
    }

    fun clearRemoteMedia(observer: (CastRuntimeOutcome) -> Unit): CastRuntimeOperation {
        checkMainThread()
        if (isClearingRemoteMedia) {
            throw CastRuntimeException("cast_media_clearing", "正在清理电视媒体")
        }

        isClearingRemoteMedia = true
        mediaGeneration += 1
        invalidatePendingLoadOperations()
        cancelPreparation("cast_media_cleared", "投屏媒体已清理", notify = false)

        if (activeTransport == ActiveTransport.DLNA) {
            val client = dlnaClient.takeIf { connected }
            if (client == null || (activeMedia == null && !dlnaHasRemoteMedia)) {
                val operation = CastRuntimeOperation(observer)
                finishClearRemoteMedia()
                lastError = null
                notifyChanged()
                operation.complete(CastRuntimeOutcome.Success)
                return operation
            }
            notifyChanged()
            return startDlnaRemoteOperation(
                operationName = "清理电视媒体",
                observer = observer,
                command = { callback -> client.stop(callback) },
                onFinished = ::finishClearRemoteMedia,
                kind = RemoteOperationKind.CLEAR,
            )
        }

        val remoteClient = remoteMediaClient.takeIf { connected }
        if (remoteClient == null) {
            val operation = CastRuntimeOperation(observer)
            finishClearRemoteMedia()
            lastError = null
            notifyChanged()
            operation.complete(CastRuntimeOutcome.Success)
            return operation
        }

        notifyChanged()
        return startRemoteOperation(
            operationName = "清理电视媒体",
            observer = observer,
            command = { remoteClient.stop() },
            onFinished = ::finishClearRemoteMedia,
            kind = RemoteOperationKind.CLEAR,
        )
    }

    /** Returns true when the caller should wait for [Listener.onCastSessionEnded]. */
    fun requestDisconnect(): Boolean {
        checkMainThread()
        if (activeTransport == ActiveTransport.DLNA) {
            return requestDlnaDisconnect()
        }
        val manager = castContext?.sessionManager
        if (manager?.currentCastSession == null) {
            teardownDisconnectedSession("cast_disconnected", "投屏设备连接已断开")
            return false
        }
        try {
            manager.endCurrentSession(true)
        } catch (error: Throwable) {
            throw CastRuntimeException(
                "cast_disconnect_failed",
                error.message ?: "无法断开投屏设备",
                error,
            )
        }
        return true
    }

    private fun initialize(context: Context) {
        if (applicationContext == null) {
            applicationContext = context
            isSupported = true
            mediaPreparer =
                CastMediaPreparer(context) { progress ->
                    preparationProgress = progress
                    notifyChanged()
                }
        }
        if (castInitializationStarted) {
            return
        }
        castInitializationStarted = true
        CastContext.getSharedInstance(
            context,
            ContextCompat.getMainExecutor(context),
        ).addOnSuccessListener { initializedContext ->
            castContext = initializedContext
            isSupported = true
            initializedContext.sessionManager.addSessionManagerListener(
                this,
                CastSession::class.java,
            )
            attachRemoteClient(
                initializedContext.sessionManager.currentCastSession?.remoteMediaClient,
            )
            lastError = null
            notifyChanged()
        }.addOnFailureListener { error ->
            // DLNA remains available even when Google Play services cannot provide Cast.
            isSupported = true
            notifyChanged()
        }
    }

    private fun registerPreparedMedia(
        operation: CastRuntimeOperation,
        media: PreparedCastMedia,
        title: String,
        sourcePath: String,
    ) {
        val server =
            try {
                mediaServer ?: CastMediaHttpServer().also { mediaServer = it }
            } catch (error: Throwable) {
                media.delete()
                failPreparation(operation, error)
                return
            }
        val registration =
            try {
                val remoteHost =
                    if (activeTransport == ActiveTransport.DLNA) {
                        dlnaDevice?.avTransportControlUrl?.let { controlUrl ->
                            runCatching { URI(controlUrl).host }.getOrNull()
                        }
                    } else {
                        null
                    }
                server.register(media, remoteHost = remoteHost)
            } catch (error: Throwable) {
                media.delete()
                closeServerIfUnused()
                failPreparation(operation, error)
                return
            }
        val hostedMedia = HostedMedia(media, registration, title, sourcePath)
        val previousPrepared = preparedMedia
        preparedMedia = hostedMedia
        activePreparation = null
        isPreparing = false
        preparationProgress = 100
        lastError = null
        runCatching { releaseIfUnused(previousPrepared) }.onFailure { error ->
            lastError = "释放旧投屏媒体失败：${error.message ?: error}"
        }
        notifyChanged()
        operation.complete(CastRuntimeOutcome.Success)
    }

    private fun replaceActivePreparation() {
        val previous = activePreparation ?: return
        activePreparation = null
        mediaPreparer?.cancel()
        previous.complete(
            CastRuntimeOutcome.Failure(
                "prepare_replaced",
                "已开始准备另一首歌曲",
            ),
        )
    }

    private fun failPreparation(
        operation: CastRuntimeOperation,
        error: Throwable,
    ) {
        if (activePreparation !== operation) {
            return
        }
        activePreparation = null
        isPreparing = false
        preparationProgress = 0
        lastError = "准备投屏媒体失败：${error.message ?: error}"
        stopStreamingServiceIfNoActiveMedia()
        notifyChanged()
        operation.complete(
            CastRuntimeOutcome.Failure(
                "cast_prepare_failed",
                requireNotNull(lastError),
            ),
        )
    }

    private fun failPreparationBeforeStart(error: Throwable) {
        isPreparing = false
        preparationProgress = 0
        lastError = "准备投屏媒体失败：${error.message ?: error}"
        stopStreamingServiceIfNoActiveMedia()
        notifyChanged()
    }

    private fun cancelPreparation(
        code: String,
        message: String,
        notify: Boolean,
    ) {
        val operation = activePreparation
        activePreparation = null
        mediaPreparer?.cancel()
        isPreparing = false
        preparationProgress = 0
        operation?.complete(CastRuntimeOutcome.Failure(code, message))
        if (notify) {
            notifyChanged()
        }
    }

    private fun startSimpleRemoteOperation(
        operationName: String,
        observer: (CastRuntimeOutcome) -> Unit,
        onSuccess: () -> Unit = {},
        command: (RemoteMediaClient) -> PendingResult<RemoteMediaClient.MediaChannelResult>,
    ): CastRuntimeOperation {
        checkMainThread()
        val remoteClient = requireRemoteClient()
        return startRemoteOperation(
            operationName = operationName,
            observer = observer,
            command = { command(remoteClient) },
            onSuccess = onSuccess,
        )
    }

    private fun startRemoteOperation(
        operationName: String,
        observer: (CastRuntimeOutcome) -> Unit,
        command: () -> PendingResult<RemoteMediaClient.MediaChannelResult>,
        onSuccess: () -> Unit = {},
        onFinished: () -> Unit = {},
        kind: RemoteOperationKind = RemoteOperationKind.OTHER,
        hostedMedia: HostedMedia? = null,
    ): CastRuntimeOperation {
        val operation = CastRuntimeOperation(observer)
        val pending =
            PendingRemoteOperation(
                operationName,
                operation,
                onSuccess,
                onFinished,
                kind,
                hostedMedia,
            )
        val pendingResult =
            try {
                command()
            } catch (error: Throwable) {
                operation.detach()
                runCatching(onFinished)
                val message = error.message ?: "$operationName 失败"
                lastError = message
                notifyChanged()
                throw CastRuntimeException("cast_command_failed", message, error)
            }
        pendingRemoteOperations += pending
        if (kind == RemoteOperationKind.CLEAR) {
            activeClearRemoteOperation = pending
            mainHandler.postDelayed(clearRemoteMediaTimeoutRunnable, clearRemoteMediaTimeoutMs)
        }
        try {
            pendingResult.setResultCallback { commandResult ->
                mainHandler.post {
                    finishRemoteOperation(pending, commandResult)
                }
            }
        } catch (error: Throwable) {
            pendingRemoteOperations -= pending
            clearPendingOperationBookkeeping(pending)
            operation.detach()
            runCatching(onFinished)
            val message = error.message ?: "$operationName 失败"
            lastError = message
            notifyChanged()
            throw CastRuntimeException("cast_command_failed", message, error)
        }
        return operation
    }

    private fun startSimpleDlnaOperation(
        operationName: String,
        observer: (CastRuntimeOutcome) -> Unit,
        onSuccess: () -> Unit = {},
        command: (DlnaAvTransportClient, (Result<Unit>) -> Unit) -> Unit,
    ): CastRuntimeOperation {
        checkMainThread()
        val client = requireDlnaClient()
        return startDlnaRemoteOperation(
            operationName = operationName,
            observer = observer,
            command = { callback -> command(client, callback) },
            onSuccess = {
                onSuccess()
                scheduleDlnaStatusPoll(dlnaCommandStatusDelayMs)
            },
        )
    }

    private fun startDlnaRemoteOperation(
        operationName: String,
        observer: (CastRuntimeOutcome) -> Unit,
        command: ((Result<Unit>) -> Unit) -> Unit,
        onSuccess: () -> Unit = {},
        onFinished: () -> Unit = {},
        kind: RemoteOperationKind = RemoteOperationKind.OTHER,
        hostedMedia: HostedMedia? = null,
    ): CastRuntimeOperation {
        checkMainThread()
        requireDlnaClient()
        val operation = CastRuntimeOperation(observer)
        val pending =
            PendingRemoteOperation(
                operationName = operationName,
                operation = operation,
                onSuccess = onSuccess,
                onFinished = onFinished,
                kind = kind,
                hostedMedia = hostedMedia,
            )
        pendingRemoteOperations += pending
        if (kind == RemoteOperationKind.CLEAR) {
            activeClearRemoteOperation = pending
            mainHandler.postDelayed(clearRemoteMediaTimeoutRunnable, clearRemoteMediaTimeoutMs)
        }
        try {
            command { result ->
                mainHandler.post { finishDlnaRemoteOperation(pending, result) }
            }
        } catch (error: Throwable) {
            pendingRemoteOperations -= pending
            clearPendingOperationBookkeeping(pending)
            operation.detach()
            runCatching(onFinished)
            val message = error.message ?: "$operationName 失败"
            lastError = message
            notifyChanged()
            throw CastRuntimeException("cast_command_failed", message, error)
        }
        return operation
    }

    private fun finishDlnaRemoteOperation(
        pending: PendingRemoteOperation,
        result: Result<Unit>,
    ) {
        if (!pendingRemoteOperations.remove(pending)) {
            return
        }
        clearPendingOperationBookkeeping(pending)
        val outcome =
            try {
                result.fold(
                    onSuccess = {
                        pending.onSuccess()
                        lastError = null
                        CastRuntimeOutcome.Success
                    },
                    onFailure = { error ->
                        val message = error.message ?: "${pending.operationName} 失败"
                        lastError = message
                        CastRuntimeOutcome.Failure("cast_command_failed", message)
                    },
                )
            } catch (error: Throwable) {
                val message = error.message ?: "${pending.operationName} 失败"
                lastError = message
                CastRuntimeOutcome.Failure("cast_command_failed", message)
            } finally {
                runCatching(pending.onFinished)
            }
        notifyChanged()
        pending.operation.complete(outcome)
    }

    private fun finishRemoteOperation(
        pending: PendingRemoteOperation,
        result: RemoteMediaClient.MediaChannelResult,
    ) {
        if (!pendingRemoteOperations.remove(pending)) {
            return
        }
        clearPendingOperationBookkeeping(pending)
        val outcome =
            try {
                if (result.status.isSuccess) {
                    pending.onSuccess()
                    lastError = null
                    CastRuntimeOutcome.Success
                } else {
                    val message =
                        result.status.statusMessage.orEmpty().ifBlank {
                            "${pending.operationName} 失败（${result.status.statusCode}）"
                        }
                    lastError = message
                    CastRuntimeOutcome.Failure("cast_command_failed", message)
                }
            } catch (error: Throwable) {
                val message = error.message ?: "${pending.operationName} 失败"
                lastError = message
                CastRuntimeOutcome.Failure("cast_command_failed", message)
            } finally {
                runCatching(pending.onFinished)
            }
        notifyChanged()
        pending.operation.complete(outcome)
    }

    private fun failPendingRemoteOperations(
        code: String,
        message: String,
    ) {
        val operations = pendingRemoteOperations.toList()
        pendingRemoteOperations.clear()
        operations.forEach { pending ->
            clearPendingOperationBookkeeping(pending)
            runCatching(pending.onFinished)
            pending.operation.complete(CastRuntimeOutcome.Failure(code, message))
        }
    }

    private fun invalidatePendingLoadOperations() {
        val pendingLoads =
            pendingRemoteOperations.filter { pending ->
                pending.kind == RemoteOperationKind.LOAD
            }
        pendingLoads.forEach { pending ->
            if (!pendingRemoteOperations.remove(pending)) {
                return@forEach
            }
            pending.hostedMedia?.let(clearingMedia::add)
            runCatching(pending.onFinished)
            pending.operation.complete(
                CastRuntimeOutcome.Failure("cast_media_cleared", "投屏媒体已清理"),
            )
        }
    }

    private fun finishClearRemoteMedia() {
        activeClearRemoteOperation = null
        mainHandler.removeCallbacks(clearRemoteMediaTimeoutRunnable)
        isClearingRemoteMedia = false
        cleanupHostedMedia()
    }

    private fun clearPendingOperationBookkeeping(pending: PendingRemoteOperation) {
        if (activeClearRemoteOperation === pending) {
            activeClearRemoteOperation = null
            mainHandler.removeCallbacks(clearRemoteMediaTimeoutRunnable)
        }
    }

    private fun requireRemoteClient(): RemoteMediaClient {
        if (!connected) {
            throw CastRuntimeException("cast_not_connected", "投屏设备连接已断开")
        }
        return remoteMediaClient
            ?: throw CastRuntimeException("cast_not_connected", "投屏设备连接已断开")
    }

    private fun requireDlnaClient(): DlnaAvTransportClient {
        if (!connected || activeTransport != ActiveTransport.DLNA) {
            throw CastRuntimeException("cast_not_connected", "投屏设备连接已断开")
        }
        return dlnaClient
            ?: throw CastRuntimeException("cast_not_connected", "投屏设备连接已断开")
    }

    private fun attachRemoteClient(client: RemoteMediaClient?) {
        if (remoteMediaClient === client) {
            notifyChanged()
            return
        }
        detachRemoteClient()
        remoteMediaClient = client
        client?.registerCallback(remoteCallback)
        client?.addProgressListener(progressListener, 500L)
        notifyChanged()
    }

    private fun detachRemoteClient() {
        remoteMediaClient?.unregisterCallback(remoteCallback)
        remoteMediaClient?.removeProgressListener(progressListener)
        remoteMediaClient = null
    }

    private fun requestDlnaDisconnect(): Boolean {
        val client = dlnaClient
        if (client == null) {
            teardownDlnaSession("cast_disconnected", "投屏设备连接已断开")
            return false
        }
        isDlnaDisconnecting = true
        mainHandler.removeCallbacks(dlnaStatusPollRunnable)
        notifyChanged()
        if (activeMedia == null && !dlnaHasRemoteMedia) {
            teardownDlnaSession("cast_disconnected", "投屏设备连接已断开")
            notifySessionEnded()
            return false
        }
        client.stop {
            mainHandler.removeCallbacks(dlnaDisconnectTimeoutRunnable)
            teardownDlnaSession("cast_disconnected", "投屏设备连接已断开")
            notifySessionEnded()
        }
        mainHandler.postDelayed(dlnaDisconnectTimeoutRunnable, dlnaDisconnectTimeoutMs)
        return true
    }

    private fun closeDlnaClient() {
        mainHandler.removeCallbacks(dlnaStatusPollRunnable)
        mainHandler.removeCallbacks(dlnaDisconnectTimeoutRunnable)
        dlnaStatusRequestInFlight = false
        dlnaClient?.close()
        dlnaClient = null
        dlnaDevice = null
        isDlnaDisconnecting = false
        if (activeTransport == ActiveTransport.DLNA) {
            activeTransport = null
        }
        resetDlnaPlaybackState()
    }

    private fun resetDlnaPlaybackState() {
        dlnaConsecutiveStatusFailures = 0
        dlnaHasRemoteMedia = false
        dlnaIsPlaying = false
        dlnaIsBuffering = false
        dlnaIsPlaybackCompleted = false
        dlnaPlaybackPositionMs = 0L
        dlnaPlaybackDurationMs = 0L
    }

    private fun scheduleDlnaStatusPoll(delayMs: Long = dlnaStatusPollIntervalMs) {
        if (activeTransport != ActiveTransport.DLNA || dlnaClient == null || isDlnaDisconnecting) {
            return
        }
        mainHandler.removeCallbacks(dlnaStatusPollRunnable)
        mainHandler.postDelayed(dlnaStatusPollRunnable, delayMs)
    }

    private fun pollDlnaStatus() {
        val client = dlnaClient
        if (activeTransport != ActiveTransport.DLNA || client == null || isDlnaDisconnecting) {
            return
        }
        if (dlnaStatusRequestInFlight) {
            scheduleDlnaStatusPoll()
            return
        }
        if (activeMedia == null && !dlnaHasRemoteMedia) {
            return
        }
        dlnaStatusRequestInFlight = true
        client.getStatus { result ->
            if (dlnaClient !== client || activeTransport != ActiveTransport.DLNA) {
                return@getStatus
            }
            dlnaStatusRequestInFlight = false
            result.onSuccess { status ->
                dlnaConsecutiveStatusFailures = 0
                dlnaHasRemoteMedia = status.hasMedia
                dlnaIsPlaying = status.isPlaying
                dlnaIsBuffering = status.isBuffering
                dlnaIsPlaybackCompleted = status.isCompleted
                dlnaPlaybackPositionMs = status.positionMs.coerceAtLeast(0L)
                dlnaPlaybackDurationMs = status.durationMs.coerceAtLeast(0L)
                if (status.isPlaying || status.isBuffering) {
                    hasTerminalRemoteError = false
                }
                notifyChanged()
            }.onFailure { error ->
                dlnaConsecutiveStatusFailures += 1
                if (dlnaConsecutiveStatusFailures >= dlnaMaxStatusFailures) {
                    lastError = "与投屏设备通信失败：${error.message ?: error}"
                    teardownDlnaSession("cast_disconnected", requireNotNull(lastError))
                    notifySessionEnded()
                    return@getStatus
                }
            }
            scheduleDlnaStatusPoll()
        }
    }

    private fun teardownDlnaSession(
        code: String,
        message: String,
    ) {
        closeDlnaClient()
        failPendingRemoteOperations(code, message)
        cancelPreparation(code, message, notify = false)
        cleanupHostedMedia()
        notifyChanged()
    }

    private fun retainForLoad(media: HostedMedia) {
        loadingMedia[media] = (loadingMedia[media] ?: 0) + 1
    }

    private fun releaseLoadReference(media: HostedMedia) {
        val references = loadingMedia[media] ?: return
        if (references <= 1) {
            loadingMedia.remove(media)
        } else {
            loadingMedia[media] = references - 1
        }
    }

    private fun releaseIfUnused(media: HostedMedia?) {
        if (
            media == null ||
            media === preparedMedia ||
            media === activeMedia ||
            loadingMedia.containsKey(media) ||
            clearingMedia.contains(media)
        ) {
            return
        }
        releaseHostedMedia(media)
    }

    private fun releaseHostedMedia(media: HostedMedia) {
        if (media.isReleased) {
            return
        }
        media.isReleased = true
        val server = mediaServer
        if (server == null) {
            media.preparedMedia.delete()
        } else {
            server.unregister(media.registration, media.preparedMedia::delete)
        }
    }

    private fun cleanupHostedMedia() {
        val mediaToRelease =
            buildSet {
                preparedMedia?.let(::add)
                activeMedia?.let(::add)
                addAll(loadingMedia.keys)
                addAll(clearingMedia)
            }
        preparedMedia = null
        activeMedia = null
        activeMediaUrl = null
        terminalCleanupSuppressedUntilMs = 0L
        hasTerminalRemoteError = false
        resetDlnaPlaybackState()
        loadingMedia.clear()
        clearingMedia.clear()
        mediaToRelease.forEach(::releaseHostedMedia)
        closeServerIfUnused(force = true)
    }

    private fun ensureStreamingServiceStarted() {
        if (streamingServiceStarted) {
            return
        }
        val context = requireNotNull(applicationContext)
        KtvCastStreamingService.start(context) { reason ->
            mainHandler.post { handleStreamingServiceTermination(reason) }
        }
        streamingServiceStarted = true
    }

    private fun handleStreamingServiceTermination(reason: String) {
        if (!streamingServiceStarted) {
            return
        }
        streamingServiceStarted = false
        lastError = reason
        failPendingRemoteOperations("cast_streaming_stopped", reason)
        cancelPreparation("cast_streaming_stopped", reason, notify = false)
        runCatching { remoteMediaClient?.stop() }
        if (activeTransport == ActiveTransport.DLNA) {
            dlnaClient?.stop {}
        }
        cleanupHostedMedia()
        notifyChanged()
    }

    private fun stopStreamingServiceIfNoActiveMedia() {
        if (activeMedia != null || loadingMedia.isNotEmpty() || !streamingServiceStarted) {
            return
        }
        stopStreamingService()
    }

    private fun stopStreamingService() {
        if (!streamingServiceStarted) {
            return
        }
        streamingServiceStarted = false
        KtvCastStreamingService.stop(requireNotNull(applicationContext))
    }

    private fun closeServerIfUnused(force: Boolean = false) {
        if (
            !force &&
            (preparedMedia != null ||
                activeMedia != null ||
                loadingMedia.isNotEmpty() ||
                clearingMedia.isNotEmpty())
        ) {
            return
        }
        mediaServer?.close()
        mediaServer = null
        stopStreamingService()
    }

    private fun teardownDisconnectedSession(
        code: String,
        message: String,
    ) {
        detachRemoteClient()
        if (activeTransport == ActiveTransport.GOOGLE_CAST) {
            activeTransport = null
        }
        failPendingRemoteOperations(code, message)
        cancelPreparation(code, message, notify = false)
        cleanupHostedMedia()
        notifyChanged()
    }

    private fun scheduleDetachedCleanup() {
        if (!hasRuntimeResources()) {
            detachedCleanupDeadlineMs = null
            return
        }
        detachedCleanupDeadlineMs = SystemClock.uptimeMillis() + listenerDetachGraceMs
        mainHandler.removeCallbacks(detachedCleanupRunnable)
        mainHandler.postDelayed(detachedCleanupRunnable, listenerDetachGraceMs)
        maybeCleanupDetachedRuntime()
    }

    private fun maybeCleanupDetachedRuntime() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(::maybeCleanupDetachedRuntime)
            return
        }
        if (listeners.isNotEmpty() || isRunningDetachedCleanup) {
            return
        }
        if (!hasRuntimeResources()) {
            detachedCleanupDeadlineMs = null
            mainHandler.removeCallbacks(detachedCleanupRunnable)
            return
        }

        val now = SystemClock.uptimeMillis()
        if (activeMedia != null && now < terminalCleanupSuppressedUntilMs) {
            mainHandler.removeCallbacks(detachedCleanupRunnable)
            mainHandler.postDelayed(
                detachedCleanupRunnable,
                terminalCleanupSuppressedUntilMs - now,
            )
            return
        }
        val remoteIsTerminal = loadingMedia.isEmpty() && hasTerminalRemoteStatus()
        val deadline = detachedCleanupDeadlineMs
        if (remoteIsTerminal) {
            performDetachedCleanup(clearActiveMedia = true)
            return
        }
        if (deadline == null) {
            scheduleDetachedCleanup()
            return
        }
        if (now < deadline) {
            mainHandler.removeCallbacks(detachedCleanupRunnable)
            mainHandler.postDelayed(detachedCleanupRunnable, deadline - now)
            return
        }
        if (activeMedia == null && loadingMedia.isEmpty()) {
            performDetachedCleanup(clearActiveMedia = false)
        }
    }

    private fun performDetachedCleanup(clearActiveMedia: Boolean) {
        isRunningDetachedCleanup = true
        try {
            detachedCleanupDeadlineMs = null
            mainHandler.removeCallbacks(detachedCleanupRunnable)
            cancelPreparation("cast_host_detached", "投屏控制界面已关闭", notify = false)
            if (clearActiveMedia) {
                cleanupHostedMedia()
            } else {
                val candidate = preparedMedia
                preparedMedia = null
                releaseIfUnused(candidate)
                closeServerIfUnused()
            }
        } finally {
            isRunningDetachedCleanup = false
        }
    }

    private fun hasTerminalRemoteStatus(): Boolean {
        if (hasTerminalRemoteError) {
            return true
        }
        if (activeTransport == ActiveTransport.DLNA) {
            return dlnaIsPlaybackCompleted ||
                (activeMedia != null && !dlnaHasRemoteMedia && !dlnaIsBuffering)
        }
        val status = remoteMediaClient?.mediaStatus ?: return false
        if (status.playerState != MediaStatus.PLAYER_STATE_IDLE) {
            return false
        }
        val isTerminal =
            status.idleReason == MediaStatus.IDLE_REASON_FINISHED ||
            status.idleReason == MediaStatus.IDLE_REASON_CANCELED ||
            status.idleReason == MediaStatus.IDLE_REASON_ERROR
        if (!isTerminal) {
            return false
        }
        activeMedia ?: return true
        val statusContentId = status.mediaInfo?.contentId ?: return false
        return statusContentId == activeMediaUrl
    }

    private fun hasRuntimeResources(): Boolean =
        isPreparing ||
            activePreparation != null ||
            preparedMedia != null ||
            activeMedia != null ||
            loadingMedia.isNotEmpty() ||
            clearingMedia.isNotEmpty() ||
            mediaServer != null ||
            streamingServiceStarted

    private fun notifyChanged() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(::notifyChanged)
            return
        }
        maybeCleanupDetachedRuntime()
        listeners.toList().forEach { listener ->
            runCatching { listener.onCastRuntimeChanged() }
        }
    }

    private fun notifySessionEnded() {
        listeners.toList().forEach { listener ->
            runCatching { listener.onCastSessionEnded() }
        }
    }

    private fun checkMainThread() {
        check(Looper.myLooper() == Looper.getMainLooper()) {
            "Cast runtime must be accessed on the main thread"
        }
    }

    override fun onSessionStarting(session: CastSession) {
        notifyChanged()
    }

    override fun onSessionStarted(session: CastSession, sessionId: String) {
        if (activeTransport == ActiveTransport.DLNA) {
            teardownDlnaSession("cast_device_changed", "已切换投屏设备")
        }
        activeTransport = ActiveTransport.GOOGLE_CAST
        attachRemoteClient(session.remoteMediaClient)
    }

    override fun onSessionStartFailed(session: CastSession, error: Int) {
        lastError = "连接投屏设备失败（$error）"
        notifyChanged()
    }

    override fun onSessionEnding(session: CastSession) {
        notifyChanged()
    }

    override fun onSessionEnded(session: CastSession, error: Int) {
        teardownDisconnectedSession("cast_disconnected", "投屏设备连接已断开")
        notifySessionEnded()
    }

    override fun onSessionResuming(session: CastSession, sessionId: String) {
        notifyChanged()
    }

    override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
        if (activeTransport == ActiveTransport.DLNA) {
            teardownDlnaSession("cast_device_changed", "已切换投屏设备")
        }
        activeTransport = ActiveTransport.GOOGLE_CAST
        attachRemoteClient(session.remoteMediaClient)
    }

    override fun onSessionResumeFailed(session: CastSession, error: Int) {
        lastError = "恢复投屏连接失败（$error）"
        teardownDisconnectedSession("cast_disconnected", requireNotNull(lastError))
        notifySessionEnded()
    }

    override fun onSessionSuspended(session: CastSession, reason: Int) {
        detachRemoteClient()
        failPendingRemoteOperations("cast_suspended", "投屏连接暂时中断")
        notifyChanged()
    }

    private const val dlnaInitialStatusDelayMs = 750L
    private const val dlnaCommandStatusDelayMs = 500L
    private const val dlnaStatusPollIntervalMs = 1_000L
    private const val dlnaMaxStatusFailures = 5
    private const val dlnaDisconnectTimeoutMs = 6_000L
}
