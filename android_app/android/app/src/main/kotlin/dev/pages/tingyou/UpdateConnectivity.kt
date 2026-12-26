package dev.pages.tingyou

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel

/** 仅通知是否连网，不读取 Wi-Fi 名称、地址或其他网络标识。 */
internal class UpdateConnectivity : FlutterPlugin, EventChannel.StreamHandler {
    private lateinit var manager: ConnectivityManager
    private lateinit var channel: EventChannel
    private val main = Handler(Looper.getMainLooper())
    private var sink: EventChannel.EventSink? = null
    private var last: Boolean? = null
    private var registered = false
    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = notifyChanged()
        override fun onLost(network: Network) = notifyChanged()
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = notifyChanged()
    }

    // 音频服务会跨 Activity 重建保留 FlutterEngine，监听应绑定到引擎。
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        manager = binding.applicationContext
            .getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        channel = EventChannel(binding.binaryMessenger, "tingyou/update_network")
        channel.setStreamHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        onCancel(null)
        channel.setStreamHandler(null)
    }

    @Suppress("DEPRECATION")
    private fun notifyChanged() {
        main.post {
            val events = sink ?: return@post
            val online = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    manager.getNetworkCapabilities(manager.activeNetwork)
                        ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
                } else {
                    manager.activeNetworkInfo?.isConnected == true
                }
            } catch (_: SecurityException) {
                return@post
            }
            if (online != last) {
                last = online
                events.success(online)
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        last = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                manager.registerDefaultNetworkCallback(callback)
            } else {
                val request = NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).build()
                manager.registerNetworkCallback(request, callback)
            }
            registered = true
            notifyChanged()
        } catch (_: RuntimeException) {
            // 监听不可用时保留启动、前台、手动检查。
            events.endOfStream()
            sink = null
        }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        if (registered) {
            runCatching { manager.unregisterNetworkCallback(callback) }
            registered = false
        }
    }
}
