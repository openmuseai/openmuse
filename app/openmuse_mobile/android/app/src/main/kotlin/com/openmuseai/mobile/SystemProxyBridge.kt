package com.openmuseai.mobile

import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.util.concurrent.Executors
import android.os.Handler
import android.os.Looper

/** Read-only OS transport policy. It does not know service regions or providers. */
class SystemProxyBridge {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine) {
        // A background task queue keeps PAC resolution off the Android UI thread.
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "io.openmuse/system_proxy")
            .setMethodCallHandler { call, result ->
                if (call.method != "select") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val input = call.argument<String>("uri")
                executor.execute {
                    try {
                        val uri = URI(input ?: error("Missing URI"))
                        require(uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.userInfo == null)
                        val selected = ProxySelector.getDefault()?.select(uri) ?: listOf(Proxy.NO_PROXY)
                        require(selected.isNotEmpty() && selected.size <= 16)
                        val routes = selected.map { proxy ->
                            when (proxy.type()) {
                                Proxy.Type.DIRECT -> mapOf("type" to "DIRECT")
                                Proxy.Type.HTTP -> {
                                    val address = proxy.address() as? InetSocketAddress ?: error("Invalid route")
                                    mapOf("type" to "HTTP", "host" to address.hostString, "port" to address.port)
                                }
                                else -> error("Unsupported route")
                            }
                        }
                        main.post { result.success(routes) }
                    } catch (_: Exception) {
                        main.post { result.error("system_proxy", "System network route unavailable", null) }
                    }
                }
            }
    }

    fun close() { executor.shutdownNow() }
}
