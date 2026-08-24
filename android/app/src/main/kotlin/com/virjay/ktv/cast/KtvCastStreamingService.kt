package com.virjay.ktv.cast

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.virjay.ktv.MainActivity
import com.virjay.ktv.R
import java.util.concurrent.atomic.AtomicReference

class KtvCastStreamingService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onCreate() {
        super.onCreate()
        val notificationManager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notificationManager.createNotificationChannel(
                NotificationChannel(
                    notificationChannelId,
                    "KTV 投屏",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val activityIntent = Intent(this, MainActivity::class.java)
        val pendingIntent =
            PendingIntent.getActivity(
                this,
                0,
                activityIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val notification =
            NotificationCompat.Builder(this, notificationChannelId)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("麦麦KTV 正在投屏")
                .setContentText("保持本地媒体流可供电视播放")
                .setContentIntent(pendingIntent)
                .setOngoing(true)
                .setSilent(true)
                .build()
        startForeground(notificationId, notification)
        acquireStreamingLocks()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_NOT_STICKY

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onTimeout(startId: Int, fgsType: Int) {
        terminationCallback.getAndSet(null)?.invoke("投屏后台服务已达到系统运行时限")
        releaseStreamingLocks()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf(startId)
    }

    override fun onDestroy() {
        terminationCallback.getAndSet(null)?.invoke("投屏后台服务已停止")
        releaseStreamingLocks()
        super.onDestroy()
    }

    private fun acquireStreamingLocks() {
        wakeLock =
            runCatching {
                val powerManager = getSystemService(PowerManager::class.java)
                powerManager
                    .newWakeLock(
                        PowerManager.PARTIAL_WAKE_LOCK,
                        "$packageName:ktv-cast-streaming",
                    ).apply {
                        setReferenceCounted(false)
                        acquire()
                    }
            }.getOrNull()
        wifiLock =
            runCatching {
                val wifiManager =
                    applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                wifiManager
                    .createWifiLock(
                        WifiManager.WIFI_MODE_FULL_HIGH_PERF,
                        "$packageName:ktv-cast-streaming",
                    ).apply {
                        setReferenceCounted(false)
                        acquire()
                    }
            }.getOrNull()
    }

    private fun releaseStreamingLocks() {
        wifiLock?.let { lock ->
            if (lock.isHeld) {
                runCatching { lock.release() }
            }
        }
        wifiLock = null
        wakeLock?.let { lock ->
            if (lock.isHeld) {
                runCatching { lock.release() }
            }
        }
        wakeLock = null
    }

    companion object {
        private const val notificationChannelId = "ktv_cast_streaming"
        private const val notificationId = 19021
        private val terminationCallback = AtomicReference<((String) -> Unit)?>(null)

        fun start(
            context: Context,
            onTerminated: (String) -> Unit,
        ) {
            terminationCallback.set(onTerminated)
            try {
                ContextCompat.startForegroundService(
                    context,
                    Intent(context, KtvCastStreamingService::class.java),
                )
            } catch (error: Throwable) {
                terminationCallback.compareAndSet(onTerminated, null)
                throw error
            }
        }

        fun stop(context: Context) {
            terminationCallback.set(null)
            context.stopService(Intent(context, KtvCastStreamingService::class.java))
        }
    }
}
