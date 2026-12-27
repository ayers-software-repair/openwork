// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class CommandTest {
    private fun parse(text: String) = Command.parse(Json.read(text))
    private fun refusal(text: String) = assertThrows(BadCommand::class.java) { parse(text) }.reason

    @Test
    fun readsEveryCommand() {
        assertEquals(Command.Status, parse("""{"do": "status"}"""))
        assertEquals(Command.Apps, parse("""{"do": "apps"}"""))
        assertEquals(Command.Open("com.example.player"), parse("""{"do": "open", "app": "com.example.player"}"""))
        assertEquals(Command.Press("home"), parse("""{"do": "key",  "key": "home"}"""))
        assertEquals(Command.Say("Dinner is ready"), parse("""{"do": "say",  "text": "Dinner is ready"}"""))
    }

    @Test
    fun refusesEverythingElse() {
        assertEquals("not_supported", refusal("""{"do": "install", "app": "com.example.player"}"""))
        assertEquals("not_supported", refusal("""{"do": "shell", "text": "reboot"}"""))
        for (text in listOf(
            "null", "[]", "\"status\"", "{}", """{"do": 1}""", """{"do": "status", "x": 1}""", """{"do": "open"}""",
            """{"do": "open", "app": 5}""", """{"do": "open", "app": "a.b", "address": "x"}""",
            """{"do": "open", "app": "player"}""",
            """{"do": "open", "app": "a.b/.Main"}""", """{"do": "open", "app": "https://a.b"}""",
            """{"do": "key", "key": "HOME"}""",
            """{"do": "key", "key": ""}""", """{"do": "say", "text": " \n "}""",
        )) assertEquals(text, "bad_request", refusal(text))
    }

    @Test
    fun limitsAMessage() {
        val longest = "é".repeat(199) + "\uD83D\uDE00"
        assertEquals(Command.Say(longest), Command.parse(mapOf("do" to "say", "text" to longest)))
        assertEquals("bad_request", refusal("""{"do": "say", "text": "${"a".repeat(201)}"}"""))
        // Line breaks and marks that turn text around must not disguise a message.
        assertEquals(Command.Say("one two"), parse("""{"do": "say", "text": "one\n\u202etwo\u0007"}"""))
    }

    @Test
    fun readsJsonStrictly() {
        assertEquals(mapOf("a" to listOf(1L, -2.5, true, null, "\u00e9\n/")), Json.read("""{"a":[1,-2.5,true,null,"\u00E9\n\/"]} """))
        val text = "quote \" back \\ line \n é"
        assertEquals(text, Json.read(Json.write(text)))
        for (wrong in listOf(
            "", "{", "{} {}", "{a:1}", "{'a':1}", """{"a":1,}""", """{"a":1,"a":2}""", "[1 2]", "01", "+1", "tru",
            "\"\n\"", "\"\\u12\"", "\"\\x\"", "\"open", "[".repeat(10) + "]".repeat(10),
        )) assertThrows(wrong, BadJson::class.java) { Json.read(wrong) }
        assertThrows(BadJson::class.java) { Json.read(byteArrayOf(0x22, 0xC3.toByte(), 0x22)) }
    }

    @Test
    fun takesOnlyAddressesInsideTheHome() {
        for (text in listOf("192.168.1.20:41234", "10.0.0.1:1", "172.31.255.255:65535", "100.64.0.1:443")) {
            assertEquals(text, Address.parse(text).toString())
        }
        for (text in listOf(
            "", "192.168.1.20", "192.168.1.20:", "192.168.1.20:0", "192.168.1.20:65536", "192.168.1.20:080", "192.168.01.20:80",
            "192.168.1:80", "8.8.8.8:443", "172.32.0.1:80", "100.128.0.1:80", "127.0.0.1:80", "home.example:80", "[fe80::1]:80",
            "192.168.1.20:80:80", " 192.168.1.20:80", "+10.0.0.1:80",
        )) assertNull(text, Address.parse(text))
    }

    @Test
    fun cleansANameToOneLine() {
        assertEquals("Living room", cleanLine("  Living\nroom\u200B ", 64))
        assertEquals("ab", cleanLine("abc", 2))
        assertEquals("", cleanLine("\uD800\n", 64))
    }
}
