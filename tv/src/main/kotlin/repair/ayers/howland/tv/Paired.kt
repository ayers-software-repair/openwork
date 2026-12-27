// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.io.IOException

/** A computer's address inside the home or the person's own private network. Never a public one. */
data class Address(val host: String, val port: Int) {
    override fun toString() = "$host:$port"

    companion object {
        /** Reads "192.168.1.20:41234". The form must be exact, so no other notation slips through. */
        fun parse(text: String): Address? {
            val host = text.substringBefore(':')
            val port = canonical(text.substringAfter(':', ""), 1..65535) ?: return null
            val parts = host.split('.').map { canonical(it, 0..255) ?: return null }
            if (parts.size != 4) return null
            val home = parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && parts[1] in 16..31
            val privateNetwork = parts[0] == 100 && parts[1] in 64..127
            return if (home || privateNetwork) Address(host, port) else null
        }

        private fun canonical(text: String, range: IntRange) =
            text.toIntOrNull()?.takeIf { it in range && it.toString() == text }
    }
}

/** The one computer this TV belongs to. The credential is a secret and stays out of toString. */
class Paired(val address: Address, val pin: String, val credential: String, val name: String) {
    fun write() = Json.write(mapOf("address" to "$address", "pin" to pin, "credential" to credential, "name" to name))

    /** The same computer at another address, when it is the one that answers there. */
    fun at(place: Address): Paired? =
        if (PinnedLink(place, pin).use { it.isThere() }) Paired(place, pin, credential, name) else null

    /** Has the computer take this TV off its list. False when it did not answer. */
    fun leave(): Boolean = try {
        PinnedLink(address, pin).use { it.post("/pair/v1/leave", emptyMap(), credential) }
        true
    } catch (e: IOException) {
        e is Refused && e.status == 401 // it had removed this TV already
    }

    companion object {
        fun read(text: String): Paired {
            val fields = Json.read(text) as? Map<*, *> ?: throw BadJson()
            return Paired(
                Address.parse(fields["address"] as? String ?: "") ?: throw BadJson(),
                fields["pin"] as? String ?: throw BadJson(),
                (fields["credential"] as? String)?.takeIf(Match::isCredential) ?: throw BadJson(),
                fields["name"] as? String ?: throw BadJson(),
            )
        }
    }
}

/** One safe line of text: no line breaks, control characters or invisible marks that reorder it. */
fun cleanLine(text: String, limit: Int): String {
    val out = StringBuilder()
    text.codePoints().forEach { c ->
        when (Character.getType(c).toByte()) {
            Character.CONTROL, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR -> out.append(' ')
            Character.FORMAT, Character.SURROGATE -> {}
            else -> out.appendCodePoint(c)
        }
    }
    val line = out.toString().trim()
    val end = if (line.codePoints().count() > limit) line.offsetByCodePoints(0, limit) else line.length
    return line.substring(0, end).trim()
}
