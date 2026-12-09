package app.alextran.immich

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address

internal class LanDiscoveryChannel(context: Context, messenger: BinaryMessenger) {
  private val nsd = context.getSystemService(NsdManager::class.java)
  private val connectivity = context.getSystemService(ConnectivityManager::class.java)
  private val main = Handler(Looper.getMainLooper())
  private var search: Search? = null

  init {
    MethodChannel(messenger, "app.immich/lan_discovery").setMethodCallHandler { call, result ->
      when (call.method) {
        "discover" -> {
          if (search != null) {
            result.success(emptyList<Any>())
          } else {
            val network = connectivity?.activeNetwork
            val capabilities = connectivity?.getNetworkCapabilities(network)
            if (nsd == null || capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) != true &&
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) != true) {
              result.success(emptyList<Any>())
            } else {
              val requested = Search(result)
              search = requested
              requested.start()
            }
          }
        }
        "stop" -> {
          search?.finish()
          result.success(null)
        }
        else -> result.notImplemented()
      }
    }
  }

  @Suppress("DEPRECATION")
  private inner class Search(private val result: MethodChannel.Result) : NsdManager.DiscoveryListener {
    private val services = linkedMapOf<String, Map<String, String>>()
    private val pending = ArrayDeque<NsdServiceInfo>()
    private val seen = mutableSetOf<String>()
    private val deadline = Runnable { finish() }
    private var resolving = false
    private var discovering = false

    fun start() {
      try {
        requireNotNull(nsd).discoverServices("_immich._tcp.", NsdManager.PROTOCOL_DNS_SD, this)
        discovering = true
        main.postDelayed(deadline, 3_500)
      } catch (error: Exception) {
        finish(error)
      }
    }

    fun finish(error: Exception? = null) {
      if (search !== this) return
      search = null
      main.removeCallbacks(deadline)
      if (discovering) runCatching { nsd?.stopServiceDiscovery(this) }
      if (error == null) {
        result.success(services.values.toList())
      } else {
        result.error("lan_discovery", "Could not search the local network", null)
      }
    }

    override fun onDiscoveryStarted(serviceType: String) = Unit
    override fun onDiscoveryStopped(serviceType: String) = Unit
    override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
    override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
      main.post {
        discovering = false
        finish(IllegalStateException("DNS-SD start failed"))
      }
    }

    override fun onServiceLost(service: NsdServiceInfo) = Unit

    override fun onServiceFound(service: NsdServiceInfo) {
      main.post {
        if (search !== this || !seen.add(service.serviceName)) return@post
        pending.addLast(service)
        resolveNext()
      }
    }

    private fun resolveNext() {
      if (resolving || pending.isEmpty() || search !== this) return
      resolving = true
      val target = pending.removeFirst()
      try {
        requireNotNull(nsd).resolveService(target, object : NsdManager.ResolveListener {
          override fun onResolveFailed(service: NsdServiceInfo, errorCode: Int) {
            main.post { resolved(null) }
          }
          override fun onServiceResolved(service: NsdServiceInfo) {
            main.post { resolved(service) }
          }
        })
      } catch (_: Exception) {
        resolved(null)
      }
    }

    private fun resolved(service: NsdServiceInfo?) {
      resolving = false
      if (search !== this) return
      if (service != null) {
        val addresses = if (Build.VERSION.SDK_INT >= 34) service.hostAddresses else listOfNotNull(service.host)
        val address = (addresses.firstOrNull { it is Inet4Address } ?: addresses.firstOrNull())
          ?.takeUnless { it.isAnyLocalAddress || it.isLoopbackAddress || it.isMulticastAddress || it.isLinkLocalAddress }
          ?.hostAddress
        if (address != null && service.port in 1..65535) {
          val host = if (address.contains(':')) "[$address]" else address
          val url = "http://$host:${service.port}"
          services[url] = mapOf("name" to service.serviceName, "url" to url)
        }
      }
      resolveNext()
    }
  }
}
