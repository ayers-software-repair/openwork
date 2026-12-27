// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.app.ActivityManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.ResolveInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

/**
 * Carries out the commands on this TV, with the least power that works.
 *
 * Android 9 lets a background app open another app and show a short system message. From Android 10
 * opening an app needs "Display over other apps", and from Android 12 so does a full message. Media
 * and volume keys need no permission. Back, the arrows, select and power would need an accessibility
 * service or a system app, so this version does not have them and says so.
 */
class Tv(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private val audio = context.getSystemService(AudioManager::class.java)
    private val power = context.getSystemService(PowerManager::class.java)
    private val message = Message(context)

    private val mediaKeys = mapOf(
        "play_pause" to KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
        "stop" to KeyEvent.KEYCODE_MEDIA_STOP,
        "rewind" to KeyEvent.KEYCODE_MEDIA_REWIND,
        "forward" to KeyEvent.KEYCODE_MEDIA_FAST_FORWARD,
    )
    private val volumeKeys = mapOf(
        "volume_up" to AudioManager.ADJUST_RAISE,
        "volume_down" to AudioManager.ADJUST_LOWER,
        "mute" to AudioManager.ADJUST_TOGGLE_MUTE,
    )

    private val opensApps get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || Settings.canDrawOverlays(context)
    private val showsToasts
        get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.S &&
            context.getSystemService(NotificationManager::class.java).areNotificationsEnabled()

    fun perform(command: Command): Map<String, Any?> = try {
        when (command) {
            Command.Status -> status()
            Command.Apps -> mapOf("apps" to apps())
            is Command.Open -> open(command.app)
            is Command.Press -> press(command.key)
            is Command.Say -> say(command.text)
        }
    } catch (e: Exception) {
        Log.w("Howland", "A command failed: ${e.javaClass.simpleName}")
        done("failed")
    }

    private fun done(reason: String? = null) =
        if (reason == null) mapOf("done" to true) else mapOf("done" to false, "reason" to reason)

    private fun status(): Map<String, Any?> {
        val memory = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
        return mapOf(
            "name" to nameOf(context),
            "system" to if (Build.MANUFACTURER.equals("Amazon", ignoreCase = true)) "Fire TV" else "Android TV",
            "version" to Build.VERSION.RELEASE,
            "app_version" to version(context.packageName),
            "memory_mb" to megabytes(memory.totalMem),
            "free_memory_mb" to megabytes(memory.availMem),
            "free_storage_mb" to megabytes(StatFs(context.filesDir.path).availableBytes),
            "screen_on" to power.isInteractive,
            // Seeing other apps needs the permission to read everything the person uses. Empty is honest.
            "front" to if (MainActivity.isOnScreen) context.packageName else "",
            "can" to can(),
        )
    }

    private fun can(): List<String> = buildList {
        add("status")
        add("apps")
        if (opensApps) add("open")
        if (Settings.canDrawOverlays(context) || showsToasts) add("say")
        if (opensApps) add("home")
        addAll(mediaKeys.keys)
        if (!audio.isVolumeFixed) addAll(volumeKeys.keys)
    }

    private fun apps(): List<Map<String, String>> {
        val packages = context.packageManager
        return listOf(Intent.CATEGORY_LEANBACK_LAUNCHER, Intent.CATEGORY_LAUNCHER)
            .flatMap { packages.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(it), 0) }
            .distinctBy { it.activityInfo.packageName }
            .map(::app)
            .sortedBy { it.getValue("name").lowercase() }
    }

    private fun app(info: ResolveInfo): Map<String, String> {
        val id = info.activityInfo.packageName
        val name = info.activityInfo.applicationInfo.loadLabel(context.packageManager).toString()
        return mapOf("id" to id, "name" to cleanLine(name, 100).ifEmpty { id }, "version" to version(id))
    }

    private fun version(id: String) = cleanLine(context.packageManager.getPackageInfo(id, 0).versionName.orEmpty(), 100)

    private fun open(app: String): Map<String, Any?> {
        val packages = context.packageManager
        val intent = packages.getLeanbackLaunchIntentForPackage(app) ?: packages.getLaunchIntentForPackage(app)
        return if (intent == null) done("not_installed") else start(intent)
    }

    /** Android blocks a background start without an error, so the permission is checked first. */
    private fun start(intent: Intent): Map<String, Any?> {
        if (!opensApps) return done("not_allowed")
        // Behind a dark screen an app could begin to play without anyone seeing it.
        if (!power.isInteractive) return done("failed")
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return done()
    }

    private fun press(key: String): Map<String, Any?> {
        mediaKeys[key]?.let { code ->
            val now = SystemClock.uptimeMillis()
            audio.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0))
            audio.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0))
            return done()
        }
        volumeKeys[key]?.let { direction ->
            if (audio.isVolumeFixed) return done("not_supported")
            audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
            return done()
        }
        if (key == "home") return start(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME))
        return done("not_supported")
    }

    private fun say(text: String): Map<String, Any?> {
        val overApps = Settings.canDrawOverlays(context)
        if (!overApps && !showsToasts) return done("not_allowed")
        if (!power.isInteractive) return done("failed")
        val shown = FutureTask { if (overApps) message.showOverApps(text) else message.showToast(text) }
        main.post(shown)
        shown.get(3, TimeUnit.SECONDS)
        return done()
    }

    private fun megabytes(bytes: Long) = bytes shr 20

    companion object {
        /** The name the person gave this TV. Both sides of a pairing work with this exact text. */
        fun nameOf(context: Context): String {
            val given = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
            return cleanLine(given.orEmpty(), 64).ifEmpty { cleanLine(Build.MODEL, 64) }.ifEmpty { "TV" }
        }
    }
}
