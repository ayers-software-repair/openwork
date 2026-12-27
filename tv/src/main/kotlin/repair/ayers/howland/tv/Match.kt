// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64

/**
 * The six digits that the TV and the computer both show. Every product works them out the same way;
 * match-vectors.json in the tests holds the exact form.
 */
object Match {
    /** 32 random bytes as base64url. Used for one attempt, once. */
    fun nonce(): String = encode(ByteArray(32).also { SecureRandom().nextBytes(it) })

    /** A certificate's fingerprint, over exactly the bytes the computer presents. */
    fun pin(certificate: ByteArray): String = encode(MessageDigest.getInstance("SHA-256").digest(certificate))

    /** Sent first. It fixes this TV's nonce without showing it, so nobody in between can choose numbers. */
    fun promise(nonce: String, name: String, platform: String): String =
        encode(hash("ayers-match-promise-v1", bytes(nonce, 32), name.toByteArray(), platform.toByteArray()))

    fun number(pin: String, deviceNonce: String, hostNonce: String, name: String, platform: String): String {
        val sum = hash(
            "ayers-match-number-v1", bytes(pin, 32), bytes(deviceNonce, 32), bytes(hostNonce, 32),
            name.toByteArray(), platform.toByteArray(),
        )
        return java.lang.Long.remainderUnsigned(ByteBuffer.wrap(sum).long, 1_000_000).toString().padStart(6, '0')
    }

    /** A credential is a 16-byte id and a 32-byte secret, both base64url, with a dot between. */
    fun isCredential(text: String): Boolean {
        val parts = text.split('.')
        return parts.size == 2 && canonical(parts[0], 16) != null && canonical(parts[1], 32) != null
    }

    private fun bytes(text: String, size: Int) = canonical(text, size) ?: throw BadJson()

    private fun canonical(text: String, size: Int): ByteArray? {
        val raw = try {
            Base64.getUrlDecoder().decode(text)
        } catch (_: IllegalArgumentException) {
            return null
        }
        return raw.takeIf { it.size == size && encode(it) == text }
    }

    private fun encode(raw: ByteArray) = Base64.getUrlEncoder().withoutPadding().encodeToString(raw)

    /** Each field goes in with its length, so no two inputs read as the same bytes. */
    private fun hash(label: String, vararg fields: ByteArray): ByteArray {
        val sum = MessageDigest.getInstance("SHA-256")
        for (field in listOf(label.toByteArray(), *fields)) {
            sum.update(ByteBuffer.allocate(4).putInt(field.size).array())
            sum.update(field)
        }
        return sum.digest()
    }
}
