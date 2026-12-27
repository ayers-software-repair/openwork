// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.IBinder
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import android.util.Log
import java.io.IOException
import kotlin.concurrent.thread

/**
 * Keeps one request for work open at the paired computer.
 *
 * It is a foreground service because Android stops a background one after about a minute and freezes
 * its connection. It holds no wake lock: when the TV sleeps, it sleeps. Five minutes after the
 * screen goes dark it stops asking, unless something is still playing, and it asks again as soon as
 * the screen is on.
 */
class LinkService : Service() {
    enum class State { CONNECTING, CONNECTED, NO_ANSWER, OTHER_COMPUTER, OLD_TV, REMOVED }

    private val bell = Object()
    private lateinit var power: PowerManager
    private lateinit var audio: AudioManager
    private var loop: Thread? = null
    @Volatile private var stopped = false
    @Volatile private var darkSince = 0L
    @Volatile private var askedAt = 0L
    @Volatile private var link: PinnedLink? = null

    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == Intent.ACTION_SCREEN_OFF) darkSince = SystemClock.elapsedRealtime() else wake()
        }
    }
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = wake()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        power = getSystemService(PowerManager::class.java)
        audio = getSystemService(AudioManager::class.java)
        darkSince = SystemClock.elapsedRealtime()
        registerReceiver(screen, IntentFilter(Intent.ACTION_SCREEN_ON).apply { addAction(Intent.ACTION_SCREEN_OFF) })
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            startForeground(1, notification())
        } catch (e: IllegalStateException) {
            // Android 12 can refuse a restart from the background. Opening the app or a restart of
            // the TV starts it again.
            Log.w("Howland", "The service may not start now: ${e.javaClass.simpleName}")
            stopSelf()
            return START_NOT_STICKY
        }
        if (loop == null) loop = thread(name = "howland-link") { serve() }
        return START_STICKY
    }

    override fun onDestroy() {
        stopped = true
        unregisterReceiver(screen)
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network)
        ring()
        hangUp()
        super.onDestroy()
    }

    private fun serve() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
        state = State.CONNECTING
        val vault = Vault(this)
        val computer = vault.load() ?: return stopSelf()
        val work = Work(computer, Tv(this)::perform)
        var failures = 0
        while (!stopped) {
            if (isAsleep()) {
                sleep()
                failures = 0
                continue
            }
            try {
                PinnedLink(computer.address, computer.pin).use {
                    link = it
                    while (!stopped && !isAsleep()) {
                        askedAt = SystemClock.elapsedRealtime()
                        val worked = work.ask(it)
                        failures = 0
                        state = State.CONNECTED
                        // A computer that does not hold the request open must not make this TV spin.
                        if (!worked && SystemClock.elapsedRealtime() - askedAt < 1_000) rest(1_000)
                    }
                }
            } catch (_: Forgotten) {
                vault.forget()
                state = State.REMOVED
                return stopSelf()
            } catch (e: IOException) {
                if (stopped) return
                state = when (e) {
                    is WrongComputer -> State.OTHER_COMPUTER
                    is OldTv -> State.OLD_TV
                    else -> State.NO_ANSWER
                }
                rest(Work.pause(failures++))
            }
        }
    }

    private fun isAsleep() = !power.isInteractive && !audio.isMusicActive &&
        SystemClock.elapsedRealtime() - darkSince > AWAKE_AFTER_DARK_MS

    /** Waits for the screen. The check is inside the lock, so a wake just before it is not missed. */
    private fun sleep() = synchronized(bell) { while (!stopped && isAsleep()) bell.wait() }

    /** Waits until the time is over or something wakes the TV. */
    private fun rest(milliseconds: Long) = synchronized(bell) { if (!stopped) bell.wait(milliseconds) }

    private fun ring() = synchronized(bell) { bell.notifyAll() }

    private fun wake() {
        // A request that is older than any answer belongs to a connection that died in the TV's sleep.
        if (SystemClock.elapsedRealtime() - askedAt > (Work.WAIT_SECONDS + 15) * 1000L) hangUp()
        ring()
    }

    private fun hangUp() {
        link?.let { thread { it.close() } }
    }

    private fun notification(): Notification {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("link", getString(R.string.link_channel), NotificationManager.IMPORTANCE_LOW),
        )
        return Notification.Builder(this, "link")
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle(getString(R.string.link_notification))
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val AWAKE_AFTER_DARK_MS = 5 * 60_000L

        @Volatile
        var state = State.CONNECTING
            private set

        fun start(context: Context) {
            context.startForegroundService(Intent(context, LinkService::class.java))
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, LinkService::class.java))
            state = State.CONNECTING
        }
    }
}
