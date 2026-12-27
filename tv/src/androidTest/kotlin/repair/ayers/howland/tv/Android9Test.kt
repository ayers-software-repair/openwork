// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import android.os.Build
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

/** Runs on an Android 9 emulator against computer.py, which speaks TLS 1.3 and nothing older. */
class Android9Test {
    @Test
    fun speaksTls13WithItsOwnComputerOnly() {
        assertEquals(Build.VERSION_CODES.P, Build.VERSION.SDK_INT)
        val given = InstrumentationRegistry.getArguments()
        val address = Address.parse(given.getString("address")!!)!!
        PinnedLink(address, given.getString("pin")).use { assertEquals("TLSv1.3", it.post("/x", emptyMap())["spoken"]) }
        PinnedLink(address, "A".repeat(43)).use { assertThrows(WrongComputer::class.java) { it.post("/x", emptyMap()) } }
    }
}
