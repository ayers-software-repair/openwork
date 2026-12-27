// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.KeyEvent
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.concurrent.thread

/**
 * Every screen of the app: find the computer, compare the numbers, and the settings once connected.
 * Each screen is one column that works with up, down, left, right and select.
 */
class MainActivity : Activity() {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var page: LinearLayout
    private var finder: Finder? = null
    private var pairing: Pairing? = null
    private var onBack: (() -> Unit)? = null
    private var onType: ((Char) -> Unit)? = null

    /** Counts the screens, so a late answer never changes a screen the person has left. */
    private var screen = 0

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        setContentView(R.layout.page)
        page = findViewById(R.id.page)
    }

    override fun onStart() {
        super.onStart()
        isOnScreen = true
        clear()
        away({ Vault(this).load() }) { computer -> computer.getOrNull()?.let { showConnected(it.name) } ?: showSearch() }
    }

    override fun onStop() {
        isOnScreen = false
        clear() // Leaving the app ends an attempt, and nothing is kept.
        super.onStop()
    }

    @Deprecated("The replacement needs Android 13, and this app starts at Android 9.")
    override fun onBackPressed() {
        onBack?.invoke() ?: finish()
    }

    /** Some remotes have number keys, and a keyboard can be plugged in. */
    override fun onKeyDown(code: Int, event: KeyEvent): Boolean {
        val type = onType ?: return super.onKeyDown(code, event)
        val typed = if (code == KeyEvent.KEYCODE_DEL) DELETE else event.unicodeChar.toChar()
        if (typed !in "0123456789.:$DELETE") return super.onKeyDown(code, event)
        type(typed)
        return true
    }

    private fun showSearch() {
        clear()
        title(R.string.search_title)
        text(R.string.search_text)
        val status = text(R.string.search_looking)
        val list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        page.addView(list)
        button(R.string.search_type) { showTyping("") }.requestFocus()
        val rows = HashMap<String, Button>()
        finder = Finder(this) { found ->
            val first = rows.isEmpty()
            rows.keys.filter { found[it] != rows[it]?.tag }.forEach { list.removeView(rows.remove(it)) }
            for ((name, address) in found - rows.keys) {
                rows[name] = button(getString(R.string.search_connect, name), list) { connect(address, name) }
                    .apply { tag = address }
            }
            status.setText(if (found.isEmpty()) R.string.search_looking else R.string.search_found)
            if (first) list.getChildAt(0)?.requestFocus()
        }.also { it.start() }
    }

    private fun showTyping(start: String, problem: Int = R.string.type_text) {
        clear()
        onBack = ::showSearch
        title(R.string.type_title)
        text(problem)
        var typed = start
        val field = text(typed, R.style.Address)
        fun show() {
            field.text = typed.ifEmpty { " " }
            field.contentDescription = getString(R.string.type_field, typed)
        }
        val type = { c: Char ->
            typed = if (c == DELETE) typed.dropLast(1) else (typed + c).take(LONGEST_ADDRESS)
            show()
        }
        show()
        onType = type
        for (line in listOf("123", "456", "789", ".0:")) {
            val row = LinearLayout(this)
            page.addView(row)
            for (c in line) {
                val key = button("$c", row, R.style.Key) { type(c) }
                if (c == '.') key.contentDescription = getString(R.string.type_dot)
                if (c == ':') key.contentDescription = getString(R.string.type_colon)
                if (c == '1') key.requestFocus()
            }
        }
        val row = LinearLayout(this)
        page.addView(row)
        button(getString(R.string.type_delete), row) { type(DELETE) }
        button(getString(R.string.type_connect), row) {
            val address = Address.parse(typed)
            if (address == null) showTyping(typed, R.string.type_wrong) else connect(address, address.host)
        }
    }

    private fun connect(address: Address, computer: String) {
        clear()
        onBack = ::showSearch
        title(getString(R.string.connecting, computer))
        button(R.string.cancel, ::showSearch).requestFocus()
        val attempt = Pairing(address, Tv.nameOf(this)).also { pairing = it }
        away({ attempt.begin() }) { number ->
            number.fold({ showNumber(attempt, it, computer) }, ::showFailure)
        }
    }

    /** The credential stays in memory until the person has said yes here and at the computer. */
    private fun showNumber(attempt: Pairing, number: String, computer: String) {
        pairing = null // so that clearing the last screen does not end the attempt
        clear()
        pairing = attempt
        onBack = ::showSearch
        val digits = text(number.chunked(3).joinToString(" "), R.style.Number)
        digits.contentDescription = number.toList().joinToString(" ")
        val question = text(getString(R.string.number_question), R.style.Title)
        val row = LinearLayout(this)
        page.addView(row)

        var agreed = false
        var answer: Paired? = null
        val shownAt = System.nanoTime()
        val yes = button(getString(R.string.yes), row) {
            // The press that chose the computer must not also answer the question.
            if (System.nanoTime() - shownAt < READING_NS) return@button
            agreed = true
            answer?.let { return@button keep(it) }
            row.removeAllViews()
            question.setText(R.string.number_waiting)
            button(getString(R.string.cancel), row, onPress = ::showSearch).requestFocus()
        }
        button(getString(R.string.no), row) { showResult(R.string.number_differs) }
        yes.requestFocus()

        away({ attempt.finish(computer) }) { result ->
            result.fold({ if (agreed) keep(it) else answer = it }, ::showFailure)
        }
        val mine = screen
        main.postDelayed({ if (mine == screen) showResult(R.string.failed_time) }, Pairing.LIFETIME_MS.toLong())
    }

    private fun keep(computer: Paired) {
        clear()
        title(getString(R.string.connecting, computer.name))
        away({ Vault(this).save(computer) }) { saved ->
            if (saved.isFailure) return@away showResult(R.string.failed_save)
            LinkService.stop(this)
            showConnected(computer.name)
        }
    }

    private fun showFailure(error: Throwable) = showResult(
        when {
            error is WrongComputer -> R.string.failed_changed
            error is Refused && error.reason == "denied" -> R.string.failed_denied
            error is Refused && error.reason == "approval_timed_out" -> R.string.failed_time
            error is Refused -> R.string.failed_closed
            else -> R.string.failed_unreachable
        },
    )

    private fun showResult(message: Int) {
        clear()
        onBack = ::showSearch
        title(R.string.failed_title)
        text(message)
        button(R.string.again, ::showSearch).requestFocus()
    }

    private fun showConnected(computer: String) {
        clear()
        LinkService.start(this)
        title(R.string.app_name)
        val status = text("")
        // Android 9 needs no permission for any command here, so the app asks for none there.
        val canAsk = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && !Settings.canDrawOverlays(this)
        if (canAsk) {
            val why = text(R.string.allow_text)
            button(R.string.allow_button) {
                try {
                    startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
                } catch (_: ActivityNotFoundException) {
                    why.setText(R.string.allow_missing)
                } catch (_: SecurityException) {
                    why.setText(R.string.allow_missing)
                }
            }
        }
        button(R.string.done) { finish() }.requestFocus()
        button(R.string.forget) { showForget(computer) }

        val mine = screen
        fun follow() {
            if (mine != screen) return
            if (LinkService.state == LinkService.State.REMOVED) return showResult(R.string.status_removed)
            val now = getString(
                when (LinkService.state) {
                    LinkService.State.CONNECTED -> R.string.status_connected
                    LinkService.State.NO_ANSWER -> R.string.status_no_answer
                    LinkService.State.OTHER_COMPUTER -> R.string.status_other
                    else -> R.string.connecting
                },
                computer,
            )
            if (status.text != now) status.text = now
            main.postDelayed(::follow, 1_000)
        }
        follow()
    }

    private fun showForget(computer: String) {
        clear()
        onBack = { showConnected(computer) }
        title(getString(R.string.forget_title, computer))
        text(R.string.forget_text)
        button(R.string.forget_no) { showConnected(computer) }.requestFocus()
        button(R.string.forget_yes) {
            LinkService.stop(this)
            away({
                val vault = Vault(this)
                vault.load().also { vault.forget() }?.leave() ?: true
            }) { told -> if (told.getOrDefault(false)) showSearch() else showResult(R.string.forget_alone) }
        }
    }

    /** Ends whatever the last screen had running and empties the page. */
    private fun clear() {
        screen++
        main.removeCallbacksAndMessages(null)
        finder?.stop()
        finder = null
        pairing?.let { thread { it.close() } } // closing talks to the network, so not on this thread
        pairing = null
        onBack = null
        onType = null
        page.removeAllViews()
    }

    /** Runs slow work off the screen's thread and drops its result when the screen has changed. */
    private fun <T> away(work: () -> T, then: (Result<T>) -> Unit) {
        val mine = screen
        thread {
            val result = runCatching(work)
            runOnUiThread { if (mine == screen) then(result) }
        }
    }

    private fun title(message: Int) = title(getString(message))
    private fun title(message: String) = text(message, R.style.Title).apply { isAccessibilityHeading = true }
    private fun text(message: Int) = text(getString(message))
    private fun text(message: String, style: Int = R.style.Text) = TextView(this, null, 0, style).also {
        it.text = message
        page.addView(it)
    }

    private fun button(label: Int, onPress: () -> Unit) = button(getString(label), onPress = onPress)
    private fun button(label: String, into: LinearLayout = page, style: Int = R.style.Row, onPress: () -> Unit) =
        Button(this, null, 0, style).also {
            it.text = label
            it.contentDescription = label
            it.setOnClickListener { onPress() }
            val gap = resources.getDimensionPixelSize(R.dimen.gap)
            val place = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            place.setMargins(0, gap, gap, 0)
            into.addView(it, place)
        }

    companion object {
        private const val DELETE = '\b'
        private const val LONGEST_ADDRESS = 21
        private const val READING_NS = 1_000_000_000L

        @Volatile
        var isOnScreen = false
            private set
    }
}
