package com.virjay.ktv.cast

import android.app.Activity
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class KtvCastHost(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    KtvCastRuntime.Listener {
    private class PendingHostOperation(
        val flutterResult: MethodChannel.Result,
    ) {
        var runtimeOperation: CastRuntimeOperation? = null
    }

    private val methodChannel = MethodChannel(messenger, methodChannelName)
    private val eventChannel = EventChannel(messenger, eventChannelName)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingRemoteOperations = mutableSetOf<PendingHostOperation>()

    private var eventSink: EventChannel.EventSink? = null
    private var pendingPreparation: PendingHostOperation? = null
    private var pendingDisconnectResult: MethodChannel.Result? = null
    private var devicePicker: KtvCastDevicePicker? = null
    private var disposed = false
    private val disconnectTimeoutRunnable =
        Runnable {
            val result = pendingDisconnectResult ?: return@Runnable
            pendingDisconnectResult = null
            result.error(
                "cast_disconnect_timeout",
                "等待投屏设备断开超时",
                null,
            )
        }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        KtvCastRuntime.attach(activity.applicationContext, this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "snapshot" -> result.success(KtvCastRuntime.snapshot())
            "showDevicePicker" -> showDevicePicker(result)
            "prepare" -> prepare(call, result)
            "cancelPrepare" -> cancelPrepare(result)
            "clearRemoteMedia" ->
                runRuntimeOperation(result, KtvCastRuntime::clearRemoteMedia)
            "load" -> load(call, result)
            "play" -> runRuntimeOperation(result, KtvCastRuntime::play)
            "pause" -> runRuntimeOperation(result, KtvCastRuntime::pause)
            "seek" -> {
                val positionMs = call.argument<Number>("positionMs")?.toLong()
                if (positionMs == null) {
                    result.error("invalid_args", "Missing positionMs", null)
                } else {
                    runRuntimeOperation(result) { observer ->
                        KtvCastRuntime.seek(positionMs, observer)
                    }
                }
            }
            "stop" -> runRuntimeOperation(result, KtvCastRuntime::stop)
            "disconnect" -> disconnect(result)
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        eventSink = events
        pushSnapshot()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    /** Detaches this Flutter engine without stopping the process-scoped Cast stream. */
    fun dispose() {
        if (disposed) {
            return
        }
        disposed = true
        KtvCastRuntime.detach(this)
        mainHandler.removeCallbacks(disconnectTimeoutRunnable)
        devicePicker?.dispose()
        devicePicker = null

        pendingPreparation?.let { pending ->
            pending.runtimeOperation?.detach()
            runCatching {
                pending.flutterResult.error("cast_disposed", "投屏控制器已关闭", null)
            }
        }
        pendingPreparation = null

        pendingDisconnectResult?.let { result ->
            runCatching { result.error("cast_disposed", "投屏控制器已关闭", null) }
        }
        pendingDisconnectResult = null

        val remoteOperations = pendingRemoteOperations.toList()
        pendingRemoteOperations.clear()
        remoteOperations.forEach { pending ->
            pending.runtimeOperation?.detach()
            runCatching {
                pending.flutterResult.error("cast_disposed", "投屏控制器已关闭", null)
            }
        }

        eventSink = null
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }

    private fun showDevicePicker(result: MethodChannel.Result) {
        if (KtvCastRuntime.connected) {
            result.success(KtvCastRuntime.snapshot())
            return
        }
        activity.runOnUiThread {
            if (disposed) {
                result.error("cast_disposed", "投屏控制器已关闭", null)
                return@runOnUiThread
            }
            try {
                val existingPicker = devicePicker
                if (existingPicker?.isShowing == true) {
                    result.success(KtvCastRuntime.snapshot())
                    return@runOnUiThread
                }
                existingPicker?.dispose()
                devicePicker =
                    KtvCastDevicePicker(
                        activity = activity,
                        discovery = DlnaDeviceDiscovery(activity.applicationContext),
                        onDlnaDeviceSelected = KtvCastRuntime::connectDlna,
                    ).also(KtvCastDevicePicker::show)
                result.success(KtvCastRuntime.snapshot())
            } catch (error: Throwable) {
                result.error(
                    "cast_picker_failed",
                    error.message ?: "无法打开投屏设备列表",
                    null,
                )
            }
        }
    }

    private fun prepare(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("path")
        val title = call.argument<String>("title").orEmpty().ifBlank { "麦麦KTV" }
        val pitchShift = call.argument<Number>("pitchShiftSemitones")?.toInt() ?: 0
        if (sourcePath.isNullOrBlank()) {
            result.error("invalid_args", "Missing media path", null)
            return
        }

        pendingPreparation?.let { pending ->
            pending.runtimeOperation?.detach()
            pending.flutterResult.error("prepare_replaced", "已开始准备另一首歌曲", null)
        }

        val pending = PendingHostOperation(result)
        pendingPreparation = pending
        try {
            pending.runtimeOperation =
                KtvCastRuntime.prepare(
                    sourcePath = sourcePath,
                    title = title,
                    pitchShiftSemitones = pitchShift,
                    observer = preparation@{ outcome ->
                        if (disposed || pendingPreparation !== pending) {
                            return@preparation
                        }
                        pendingPreparation = null
                        completeFlutterResult(result, outcome)
                    },
                )
        } catch (error: Throwable) {
            if (pendingPreparation === pending) {
                pendingPreparation = null
                completeFlutterError(result, error, "cast_prepare_failed")
            }
        }
    }

    private fun load(call: MethodCall, result: MethodChannel.Result) {
        val mode = parseAudioMode(call.argument("audioOutputMode"))
        val positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L
        val autoplay = call.argument<Boolean>("autoplay") ?: true
        runRuntimeOperation(result) { observer ->
            KtvCastRuntime.load(
                mode = mode,
                positionMs = positionMs,
                autoplay = autoplay,
                observer = observer,
            )
        }
    }

    private fun cancelPrepare(result: MethodChannel.Result) {
        try {
            KtvCastRuntime.cancelPrepare()
            result.success(KtvCastRuntime.snapshot())
        } catch (error: Throwable) {
            completeFlutterError(result, error, "cast_cancel_prepare_failed")
        }
    }

    private fun runRuntimeOperation(
        result: MethodChannel.Result,
        start: ((CastRuntimeOutcome) -> Unit) -> CastRuntimeOperation,
    ) {
        val pending = PendingHostOperation(result)
        pendingRemoteOperations += pending
        try {
            pending.runtimeOperation =
                start(
                    operation@{ outcome ->
                        if (disposed || !pendingRemoteOperations.remove(pending)) {
                            return@operation
                        }
                        completeFlutterResult(result, outcome)
                    },
                )
        } catch (error: Throwable) {
            if (pendingRemoteOperations.remove(pending)) {
                completeFlutterError(result, error, "cast_command_failed")
            }
        }
    }

    private fun disconnect(result: MethodChannel.Result) {
        pendingDisconnectResult?.error(
            "disconnect_replaced",
            "已提交新的断开投屏请求",
            null,
        )
        pendingDisconnectResult = result
        mainHandler.removeCallbacks(disconnectTimeoutRunnable)
        mainHandler.postDelayed(disconnectTimeoutRunnable, disconnectTimeoutMs)
        try {
            if (!KtvCastRuntime.requestDisconnect()) {
                completePendingDisconnect()
            }
        } catch (error: Throwable) {
            if (pendingDisconnectResult === result) {
                pendingDisconnectResult = null
                mainHandler.removeCallbacks(disconnectTimeoutRunnable)
                completeFlutterError(result, error, "cast_disconnect_failed")
            }
        }
    }

    private fun completeFlutterResult(
        result: MethodChannel.Result,
        outcome: CastRuntimeOutcome,
    ) {
        when (outcome) {
            CastRuntimeOutcome.Success -> result.success(KtvCastRuntime.snapshot())
            is CastRuntimeOutcome.Failure ->
                result.error(outcome.code, outcome.message, null)
        }
    }

    private fun completeFlutterError(
        result: MethodChannel.Result,
        error: Throwable,
        fallbackCode: String,
    ) {
        val runtimeError = error as? CastRuntimeException
        result.error(
            runtimeError?.code ?: fallbackCode,
            runtimeError?.message ?: error.message ?: error.toString(),
            null,
        )
    }

    private fun completePendingDisconnect() {
        val result = pendingDisconnectResult ?: return
        pendingDisconnectResult = null
        mainHandler.removeCallbacks(disconnectTimeoutRunnable)
        result.success(KtvCastRuntime.snapshot())
    }

    private fun parseAudioMode(value: String?): CastAudioMode =
        if (value == "accompaniment") CastAudioMode.ACCOMPANIMENT else CastAudioMode.ORIGINAL

    private fun pushSnapshot() {
        if (disposed) {
            return
        }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(::pushSnapshot)
            return
        }
        eventSink?.success(KtvCastRuntime.snapshot())
    }

    override fun onCastRuntimeChanged() {
        pushSnapshot()
    }

    override fun onCastSessionEnded() {
        completePendingDisconnect()
    }

    companion object {
        const val methodChannelName = "com.app0122.maimai.app/cast"
        const val eventChannelName = "com.app0122.maimai.app/cast_events"
        private const val disconnectTimeoutMs = 10_000L
    }
}
