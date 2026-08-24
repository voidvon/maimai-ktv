package com.virjay.ktv.cast

import android.app.Activity
import android.content.Context
import android.graphics.Typeface
import android.os.Handler
import android.os.Looper
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.BaseAdapter
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ListView
import android.widget.ProgressBar
import android.widget.TextView
import androidx.appcompat.app.AlertDialog
import androidx.mediarouter.app.MediaRouteChooserDialog
import com.virjay.ktv.R

/** Application-owned chooser that discovers DLNA receivers without depending on Google Cast. */
internal class KtvCastDevicePicker(
    private val activity: Activity,
    private val discovery: DlnaDeviceDiscovery,
    private val onDlnaDeviceSelected: (DlnaDevice) -> Unit,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val themedContext = ContextThemeWrapper(activity, R.style.KtvCastChooserTheme)
    private val devicesById = linkedMapOf<String, DlnaDevice>()
    private val deviceAdapter = DeviceAdapter()

    private var dialog: AlertDialog? = null
    private var googleCastDialog: MediaRouteChooserDialog? = null
    private var statusText: TextView? = null
    private var progressBar: ProgressBar? = null
    private var retryButton: Button? = null
    private var deviceList: ListView? = null
    private var discoveryGeneration = 0L
    private var disposed = false

    private val discoveryTimeoutRunnable =
        Runnable {
            if (disposed || dialog?.isShowing != true) {
                return@Runnable
            }
            discovery.stop()
            showSearchFinishedMessage()
        }

    val isShowing: Boolean
        get() = dialog?.isShowing == true || googleCastDialog?.isShowing == true

    fun show() {
        check(Looper.myLooper() == Looper.getMainLooper()) {
            "Device picker must be shown on the main thread"
        }
        check(!disposed) { "Device picker has been disposed" }
        if (dialog?.isShowing == true) {
            return
        }

        val content = buildContentView()
        val chooser =
            AlertDialog.Builder(themedContext)
                .setTitle("选择投屏设备")
                .setView(content)
                .setNegativeButton("取消", null)
                .create()
        dialog = chooser
        chooser.setOnShowListener { startDiscovery() }
        chooser.setOnDismissListener {
            stopDiscovery()
            if (dialog === chooser) {
                dialog = null
            }
        }
        chooser.show()
    }

    fun dispose() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(::dispose)
            return
        }
        if (disposed) {
            return
        }
        disposed = true
        stopDiscovery()
        dialog?.setOnDismissListener(null)
        dialog?.dismiss()
        dialog = null
        googleCastDialog?.dismiss()
        googleCastDialog = null
        statusText = null
        progressBar = null
        retryButton = null
        deviceList = null
    }

    private fun buildContentView(): View {
        val horizontalPadding = themedContext.dp(24)
        val container =
            LinearLayout(themedContext).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(
                    horizontalPadding,
                    themedContext.dp(4),
                    horizontalPadding,
                    themedContext.dp(8),
                )
            }

        val googleCastButton =
            Button(themedContext).apply {
                text = "Google Cast 设备"
                isAllCaps = false
                contentDescription = "打开 Google Cast 设备列表"
                setOnClickListener { openGoogleCastPicker() }
            }
        container.addView(
            googleCastButton,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )

        container.addView(
            TextView(themedContext).apply {
                text = "乐播 / DLNA 设备"
                setTypeface(typeface, Typeface.BOLD)
                setPadding(0, themedContext.dp(16), 0, themedContext.dp(8))
            },
        )

        val loadingRow =
            LinearLayout(themedContext).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
        progressBar =
            ProgressBar(themedContext).also { progress ->
                loadingRow.addView(
                    progress,
                    LinearLayout.LayoutParams(themedContext.dp(24), themedContext.dp(24)).apply {
                        marginEnd = themedContext.dp(12)
                    },
                )
            }
        statusText =
            TextView(themedContext).also { status ->
                status.setTextIsSelectable(false)
                status.setLineSpacing(0f, 1.08f)
                loadingRow.addView(
                    status,
                    LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f),
                )
            }
        container.addView(
            loadingRow,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            ),
        )

        deviceList =
            ListView(themedContext).apply {
                adapter = deviceAdapter
                dividerHeight = 0
                visibility = View.GONE
                setOnItemClickListener { _, _, position, _ ->
                    selectDlnaDevice(deviceAdapter.getItem(position))
                }
            }
        container.addView(
            deviceList,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                (activity.resources.displayMetrics.heightPixels / 3)
                    .coerceIn(themedContext.dp(128), themedContext.dp(240)),
            ).apply {
                topMargin = themedContext.dp(8)
            },
        )

        retryButton =
            Button(themedContext).also { button ->
                button.text = "重新搜索"
                button.isAllCaps = false
                button.setOnClickListener { startDiscovery() }
                container.addView(
                    button,
                    LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                    ).apply {
                        topMargin = themedContext.dp(8)
                    },
                )
            }
        return container
    }

    private fun startDiscovery() {
        if (disposed) {
            return
        }
        stopDiscovery()
        devicesById.clear()
        deviceAdapter.notifyDataSetChanged()
        deviceList?.visibility = View.GONE
        statusText?.text = "正在搜索同一网络中的乐播和 DLNA 设备..."
        progressBar?.visibility = View.VISIBLE
        retryButton?.isEnabled = false

        val generation = ++discoveryGeneration
        try {
            discovery.start(
                object : DlnaDeviceDiscovery.Listener {
                    override fun onDeviceFound(device: DlnaDevice) {
                        mainHandler.post {
                            if (!isCurrentDiscovery(generation)) {
                                return@post
                            }
                            devicesById[device.id] = device
                            deviceAdapter.notifyDataSetChanged()
                            deviceList?.visibility = View.VISIBLE
                            statusText?.text = "已发现 ${devicesById.size} 台设备，点击即可投屏"
                        }
                    }

                    override fun onCompleted(error: Throwable?) {
                        mainHandler.post {
                            if (!isCurrentDiscovery(generation)) {
                                return@post
                            }
                            mainHandler.removeCallbacks(discoveryTimeoutRunnable)
                            if (error != null && devicesById.isEmpty()) {
                                progressBar?.visibility = View.GONE
                                retryButton?.isEnabled = true
                                statusText?.text =
                                    "搜索失败：${error.message ?: "网络发现不可用"}\n${troubleshootingMessage()}"
                            } else {
                                showSearchFinishedMessage()
                            }
                        }
                    }
                },
            )
            mainHandler.postDelayed(discoveryTimeoutRunnable, discoveryTimeoutMs)
        } catch (error: Throwable) {
            statusText?.text =
                "无法开始搜索：${error.message ?: "网络发现不可用"}\n${troubleshootingMessage()}"
            progressBar?.visibility = View.GONE
            retryButton?.isEnabled = true
        }
    }

    private fun stopDiscovery() {
        discoveryGeneration += 1
        mainHandler.removeCallbacks(discoveryTimeoutRunnable)
        runCatching { discovery.stop() }
    }

    private fun showSearchFinishedMessage() {
        progressBar?.visibility = View.GONE
        retryButton?.isEnabled = true
        statusText?.text =
            if (devicesById.isEmpty()) {
                "未发现乐播或 DLNA 设备。\n${troubleshootingMessage()}"
            } else {
                "已发现 ${devicesById.size} 台设备，点击即可投屏"
            }
    }

    private fun troubleshootingMessage(): String =
        "请确认电视端乐播已开启接收、手机和电视连接同一 Wi-Fi，并关闭访客网络隔离或 VPN。"

    private fun isCurrentDiscovery(generation: Long): Boolean =
        !disposed && generation == discoveryGeneration && dialog?.isShowing == true

    private fun selectDlnaDevice(device: DlnaDevice) {
        try {
            onDlnaDeviceSelected(device)
            dialog?.dismiss()
        } catch (error: Throwable) {
            statusText?.text = "连接失败：${error.message ?: "无法连接此设备"}"
            progressBar?.visibility = View.GONE
            retryButton?.isEnabled = true
        }
    }

    private fun openGoogleCastPicker() {
        val selector = KtvCastRuntime.currentCastContext?.mergedSelector
        if (selector == null) {
            statusText?.text =
                "Google Cast 尚未准备好，仍可选择已发现的乐播 / DLNA 设备。"
            return
        }
        stopDiscovery()
        dialog?.dismiss()
        try {
            googleCastDialog =
                MediaRouteChooserDialog(activity, R.style.KtvCastChooserTheme).apply {
                    routeSelector = selector
                    setOnDismissListener {
                        googleCastDialog = null
                    }
                    // MediaRouter initializes its title view during show(). Do not call setTitle here.
                    show()
                }
        } catch (error: Throwable) {
            googleCastDialog = null
            if (!disposed) {
                show()
                statusText?.text = "无法打开 Google Cast 设备列表：${error.message ?: "未知错误"}"
                progressBar?.visibility = View.GONE
                retryButton?.isEnabled = true
            }
        }
    }

    private inner class DeviceAdapter : BaseAdapter() {
        override fun getCount(): Int = devicesById.size

        override fun getItem(position: Int): DlnaDevice = devicesById.values.elementAt(position)

        override fun getItemId(position: Int): Long = getItem(position).id.hashCode().toLong()

        override fun getView(
            position: Int,
            convertView: View?,
            parent: ViewGroup,
        ): View {
            val row =
                (convertView as? LinearLayout) ?: createDeviceRow(parent).also { created ->
                    created.tag =
                        DeviceRowHolder(
                            created.getChildAt(0) as TextView,
                            created.getChildAt(1) as TextView,
                        )
                }
            val holder = row.tag as DeviceRowHolder
            val device = getItem(position)
            holder.title.text = device.friendlyName.ifBlank { "未命名投屏设备" }
            holder.subtitle.text = device.modelName.ifBlank { "乐播 / DLNA" }
            row.contentDescription = "${holder.title.text}，${holder.subtitle.text}"
            return row
        }

        private fun createDeviceRow(parent: ViewGroup): LinearLayout =
            LinearLayout(parent.context).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_VERTICAL
                minimumHeight = themedContext.dp(64)
                setPadding(
                    themedContext.dp(12),
                    themedContext.dp(8),
                    themedContext.dp(12),
                    themedContext.dp(8),
                )
                isClickable = false
                isFocusable = false
                addView(
                    TextView(context).apply {
                        textSize = 16f
                        setTypeface(typeface, Typeface.BOLD)
                    },
                )
                addView(
                    TextView(context).apply {
                        textSize = 13f
                    },
                )
            }
    }

    private data class DeviceRowHolder(
        val title: TextView,
        val subtitle: TextView,
    )

    private fun Context.dp(value: Int): Int =
        (value * resources.displayMetrics.density).toInt()

    private companion object {
        const val discoveryTimeoutMs = 10_000L
    }
}
