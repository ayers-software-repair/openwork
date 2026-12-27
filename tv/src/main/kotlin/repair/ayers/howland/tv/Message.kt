// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.content.Context
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.WindowManager.LayoutParams
import android.widget.TextView
import android.widget.Toast

/**
 * A short message over what is on screen. It takes no focus and no key presses, so the remote keeps
 * working, and it always carries Howland's name, so it cannot pass for the TV or another app.
 * Only for the main thread.
 */
class Message(private val context: Context) {
    private val windows = context.getSystemService(WindowManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val hide = Runnable { remove() }
    private var shown: View? = null

    fun showOverApps(text: String) {
        main.removeCallbacks(hide)
        remove()
        val view = TextView(context, null, 0, R.style.Message)
        view.text = context.getString(R.string.message, text)
        view.maxWidth = context.resources.getDimensionPixelSize(R.dimen.message_width)
        view.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        val place = LayoutParams(
            LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT, LayoutParams.TYPE_APPLICATION_OVERLAY,
            LayoutParams.FLAG_NOT_FOCUSABLE or LayoutParams.FLAG_NOT_TOUCHABLE, PixelFormat.TRANSLUCENT,
        )
        place.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        place.y = context.resources.getDimensionPixelSize(R.dimen.screen_vertical)
        windows.addView(view, place)
        shown = view
        main.postDelayed(hide, SHOWN_MS)
    }

    fun showToast(text: String) = Toast.makeText(context, context.getString(R.string.message, text), Toast.LENGTH_LONG).show()

    private fun remove() {
        shown?.let(windows::removeView)
        shown = null
    }

    private companion object {
        const val SHOWN_MS = 7_000L
    }
}
