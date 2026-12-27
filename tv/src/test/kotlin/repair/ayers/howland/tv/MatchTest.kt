// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class MatchTest {
    /** The same file every other product's tests read. */
    @Test
    fun agreesWithTheSharedVectors() {
        val file = Json.read(javaClass.getResourceAsStream("/match-vectors.json")!!.readBytes()) as Map<*, *>
        val cases = file["cases"] as List<*>
        assertTrue(cases.size >= 3)
        for (case in cases) {
            fun field(name: String) = (case as Map<*, *>)[name] as String
            assertEquals(field("promise"), Match.promise(field("deviceNonce"), field("name"), field("platform")))
            assertEquals(
                field("number"),
                Match.number(field("pin"), field("deviceNonce"), field("hostNonce"), field("name"), field("platform")),
            )
        }
    }

    @Test
    fun refusesANonceThatIsNotWrittenExactly() {
        val nonce = Match.nonce()
        assertEquals(43, nonce.length)
        assertNotEquals(nonce, Match.nonce())
        for (wrong in listOf("", nonce.dropLast(1), "$nonce=", "$nonce ", "+" + nonce.drop(1), nonce.dropLast(1) + "B")) {
            assertThrows(BadJson::class.java) { Match.promise(wrong, "TV", "tv") }
        }
    }

    @Test
    fun knowsACredential() {
        val id = "A".repeat(22)
        val secret = "A".repeat(43)
        assertTrue(Match.isCredential("$id.$secret"))
        for (wrong in listOf("", id, "$id.", "$id.$secret.", "$secret.$id", "$id.$secret\r\nX: y")) {
            assertFalse(Match.isCredential(wrong))
        }
    }
}
