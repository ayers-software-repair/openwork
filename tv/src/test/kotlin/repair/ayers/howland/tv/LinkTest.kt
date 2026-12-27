// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.ServerSocket
import java.net.SocketTimeoutException
import kotlin.concurrent.thread

class LinkTest {
    private val credential = "A".repeat(22) + "." + "A".repeat(43)
    private val hostNonce = "PP_CueVg8NyCrJRrrMWUwgXQ_xsrtzsH2OmweeoCCbM"
    private val performed = mutableListOf<Command>()

    private fun work(computer: FakeComputer, pin: String = computer.pin) =
        Work(Paired(computer.address, pin, credential, "Computer")) {
            performed += it
            mapOf("done" to true)
        }

    private fun job(body: String, kind: String = "home") =
        Reply(200, """{"job":{"id":"JOB1","kind":"$kind","body":$body}}""" + "\n")

    @Test
    fun pairsAndShowsTheComputersNumber() {
        val computer = FakeComputer {
            if (it.path == "/pair/v1/match") Reply(200, """{"id":"one","nonce":"$hostNonce"}""", chunked = true)
            else Reply(200, """{"v":1,"device_id":"${credential.substringBefore('.')}","credential":"$credential"}""")
        }
        computer.use {
            val pairing = Pairing(computer.address, "Living room")
            val number = pairing.begin()
            val paired = pairing.finish("Computer")

            val (match, open) = computer.requests.map { Json.read(it.body) as Map<*, *> }
            assertEquals(setOf("v", "name", "platform", "promise"), match.keys)
            assertEquals(listOf(1L, "Living room", "tv"), listOf(match["v"], match["name"], match["platform"]))
            assertEquals(setOf("id", "nonce"), open.keys)
            // The computer checks the promise and works out the number from its own side.
            val nonce = open["nonce"] as String
            assertEquals(match["promise"], Match.promise(nonce, "Living room", "tv"))
            assertEquals(Match.number(computer.pin, nonce, hostNonce, "Living room", "tv"), number)
            assertEquals(computer.pin, paired.pin)
            val kept = Paired.read(Paired(Address("10.0.0.2", 443), paired.pin, paired.credential, "x").write())
            assertEquals(credential, kept.credential)
            assertTrue(computer.requests.none { "authorization" in it.fields })
        }
    }

    @Test
    fun keepsNothingWhenTheComputerSaysNo() {
        val computer = FakeComputer {
            if (it.path == "/pair/v1/match") Reply(200, """{"id":"one","nonce":"$hostNonce"}""")
            else Reply(403, """{"error":"denied"}""")
        }
        computer.use {
            val pairing = Pairing(computer.address, "TV")
            pairing.begin()
            assertEquals("denied", assertThrows(Refused::class.java) { pairing.finish("Computer") }.reason)
        }
    }

    @Test
    fun sendsNothingToAnotherCertificate() {
        FakeComputer { Reply(200, "{}") }.use { computer ->
            PinnedLink(computer.address, "A".repeat(43)).use { link ->
                assertThrows(WrongComputer::class.java) { work(computer).ask(link) }
            }
            assertEquals(0, computer.requests.size)
        }
    }

    @Test
    fun keepsOneCertificateForTheWholeAttempt() {
        val link = FakeComputer { Reply(200, "{}") }.use { first ->
            PinnedLink(first.address).also {
                it.post("/pair/v1/match", emptyMap())
                assertEquals(first.pin, it.pin)
            }
        }
        FakeComputer { Reply(200, "{}") }.use { second ->
            assertNotEquals(second.pin, link.pin)
            assertThrows(WrongComputer::class.java) { PinnedLink(second.address, link.pin).post("/pair/v1/open", emptyMap()) }
            assertEquals(0, second.requests.size)
        }
    }

    @Test
    fun speaksNothingOlderThanTls13() {
        FakeComputer("TLSv1.2") { Reply(200, "{}") }.use {
            assertThrows(IOException::class.java) { PinnedLink(it.address, it.pin).post("/x", emptyMap()) }
            assertEquals(0, it.requests.size)
        }
    }

    @Test
    fun knowsItsComputerAgainAndCanLeaveIt() {
        val old = Address("10.0.0.2", 443)
        val computer = FakeComputer { Reply(200, "{}") }
        computer.use {
            assertNull(Paired(old, "A".repeat(43), credential, "x").at(computer.address))
            val found = Paired(old, computer.pin, credential, "x").at(computer.address)!!
            assertEquals(0, computer.requests.size) // looking says nothing
            assertTrue(found.leave())
            assertEquals("/pair/v1/leave", computer.requests.single().path)
            assertEquals("Bearer $credential", computer.requests.single().fields["authorization"])
        }
        FakeComputer { Reply(401, """{"error":"device_unknown"}""") }.use {
            assertTrue(Paired(it.address, it.pin, credential, "x").leave())
        }
        val nobody = ServerSocket(0).use { Address("127.0.0.1", it.localPort) }
        assertFalse(Paired(nobody, computer.pin, credential, "x").leave())
    }

    @Test
    fun asksForWorkAndAnswersOnOneConnection() {
        val computer = FakeComputer {
            if (it.path == "/work/v1/next") job("""{"do":"key","key":"home"}""") else Reply(200, "{}\n")
        }
        computer.use {
            PinnedLink(computer.address, computer.pin).use { link ->
                assertTrue(work(computer).ask(link))
                assertTrue(work(computer).ask(link))
            }
            assertEquals(listOf(Command.Press("home"), Command.Press("home")), performed)
            assertEquals(1, computer.connections)
            val (next, result) = computer.requests
            assertEquals("""{"offer":{"kinds":["home"]},"wait_seconds":25}""", next.body)
            assertEquals("/work/v1/result/JOB1", result.path)
            assertEquals("application/octet-stream", result.fields["content-type"])
            assertEquals("""{"done":true}""", result.body)
            assertTrue(computer.requests.all { it.fields["authorization"] == "Bearer $credential" })
        }
    }

    @Test
    fun doesNotCarryOutACommandNobodyWaitsFor() {
        FakeComputer { job("""{"do":"key","key":"home"}""") }.use { computer ->
            computer.wantsAnswers = false
            PinnedLink(computer.address, computer.pin).use { link ->
                assertTrue(work(computer).ask(link))
                assertTrue(work(computer).ask(link)) // and it goes on with a new connection
            }
            assertEquals(emptyList<Command>(), performed)
        }
    }

    @Test
    fun refusesOtherWork() {
        for ((body, kind, reason) in listOf(
            Triple("""{"do":"shell","text":"x"}""", "home", "not_supported"),
            Triple("""{"do":"status"}""", "ai", "not_supported"),
            Triple("""{"do":"status","x":1}""", "home", "bad_request"),
        )) {
            FakeComputer { if (it.path == "/work/v1/next") job(body, kind) else Reply(200, "{}") }.use { computer ->
                PinnedLink(computer.address, computer.pin).use { work(computer).ask(it) }
                assertEquals("""{"error":"$reason"}""", computer.requests.last().body)
                assertEquals("application/json", computer.requests.last().fields["content-type"])
            }
        }
        assertEquals(emptyList<Command>(), performed)
    }

    @Test
    fun noticesNoWorkAndARemovedTv() {
        FakeComputer { Reply(200, """{"job":null}""") }.use { computer ->
            PinnedLink(computer.address, computer.pin).use { assertFalse(work(computer).ask(it)) }
        }
        FakeComputer { Reply(401, """{"error":"device_unknown"}""") }.use { computer ->
            PinnedLink(computer.address, computer.pin).use { link ->
                assertThrows(Forgotten::class.java) { work(computer).ask(link) }
            }
        }
    }

    @Test
    fun refusesAnswersItCannotTrust() {
        val outside = """{"job":{"id":"../x","kind":"home","body":{}}}"""
        for (body in listOf("[]", "{", "{}", """{"job":5}""", outside, "x".repeat(70_000))) {
            FakeComputer { Reply(200, body) }.use { computer ->
                PinnedLink(computer.address, computer.pin).use { link ->
                    assertThrows(BadJson::class.java) { work(computer).ask(link) }
                }
                assertEquals(1, computer.requests.size)
            }
        }
    }

    @Test
    fun stopsWhenClosedAndWhenNobodyAnswers() {
        FakeComputer { Thread.sleep(30_000); Reply(200, "{}") }.use { computer ->
            assertThrows(SocketTimeoutException::class.java) {
                PinnedLink(computer.address, computer.pin).use { it.post("/x", emptyMap(), within = 200) }
            }
            val link = PinnedLink(computer.address, computer.pin)
            thread {
                while (computer.requests.size < 2) Thread.sleep(10)
                link.close()
            }
            val started = System.nanoTime()
            assertThrows(IOException::class.java) { link.post("/x", emptyMap()) }
            assertTrue(System.nanoTime() - started < 5_000_000_000L)
            assertThrows(IOException::class.java) { link.post("/x", emptyMap()) } // a closed link stays closed
        }
    }

    @Test
    fun waitsLongerAfterEachFailureUpToAMinute() {
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 32_000L, 60_000L, 60_000L), listOf(0, 1, 2, 5, 6, 1_000).map { Work.pause(it) })
        assertNull(Address.parse("127.0.0.1:1"))
    }
}
