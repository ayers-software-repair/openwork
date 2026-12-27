// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.net.Inet4Address

/**
 * Lists the computers that have "Add a device" open: for the setup screen, and for a TV whose own
 * computer no longer answers at its address. A name on the list is a hint and never trust: the
 * numbers must still match, or the certificate of the computer that is already paired.
 */
class Finder(context: Context, private val changed: (Map<String, Address>) -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private val nsd = context.getSystemService(NsdManager::class.java)
    private val multicast = context.applicationContext.getSystemService(WifiManager::class.java)
        ?.createMulticastLock("howland")?.apply { setReferenceCounted(false) }

    // Only touched on the main thread. Older Android looks up one computer at a time.
    private val found = LinkedHashMap<String, Address>()
    private val waiting = ArrayDeque<NsdServiceInfo>()
    private var looking = false
    @Volatile private var stopped = false

    private val listener = object : NsdManager.DiscoveryListener {
        override fun onServiceFound(service: NsdServiceInfo) = onMain {
            if (waiting.size < MOST) waiting += service
            lookUp()
        }

        override fun onServiceLost(service: NsdServiceInfo) = onMain {
            if (found.remove(nameOf(service)) != null) changed(found.toMap())
        }

        override fun onStartDiscoveryFailed(type: String, error: Int) {
            Log.w("Howland", "Searching for computers failed: $error")
        }

        override fun onStopDiscoveryFailed(type: String, error: Int) = Unit
        override fun onDiscoveryStarted(type: String) = Unit
        override fun onDiscoveryStopped(type: String) = Unit
    }

    fun start() {
        multicast?.acquire()
        nsd?.discoverServices(SERVICE, NsdManager.PROTOCOL_DNS_SD, listener)
    }

    fun stop() {
        stopped = true
        multicast?.release()
        try {
            nsd?.stopServiceDiscovery(listener)
        } catch (_: IllegalArgumentException) {
            // The search never started.
        }
    }

    private fun onMain(work: () -> Unit) {
        main.post { if (!stopped) work() }
    }

    // The replacement needs Android 14, and this still works there.
    @Suppress("DEPRECATION")
    private fun lookUp() {
        if (looking) return
        val next = waiting.removeFirstOrNull() ?: return
        looking = true
        nsd?.resolveService(next, object : NsdManager.ResolveListener {
            override fun onServiceResolved(service: NsdServiceInfo) = onMain {
                val version = service.attributes["v"]?.let { String(it) }
                val address = addressOf(service)
                if (address != null && (version == null || version == "1") && found.size < MOST) {
                    found[nameOf(service)] = address
                    changed(found.toMap())
                }
                looking = false
                lookUp()
            }

            override fun onResolveFailed(service: NsdServiceInfo, error: Int) = onMain {
                looking = false
                lookUp()
            }
        })
    }

    @Suppress("DEPRECATION")
    private fun addressOf(service: NsdServiceInfo): Address? {
        val hosts = if (Build.VERSION.SDK_INT >= 34) service.hostAddresses else listOfNotNull(service.host)
        return hosts.filterIsInstance<Inet4Address>().firstNotNullOfOrNull { Address.parse("${it.hostAddress}:${service.port}") }
    }

    private fun nameOf(service: NsdServiceInfo) = cleanLine(service.serviceName.orEmpty(), 40).ifEmpty { "Computer" }

    private companion object {
        const val SERVICE = "_howland-pair._tcp"
        const val MOST = 8
    }
}
