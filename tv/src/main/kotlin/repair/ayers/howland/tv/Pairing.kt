// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.io.Closeable

/**
 * One attempt to belong to a computer. [begin] gives the number for the screen; [finish] waits for
 * the person's answer at the computer. Neither saves anything: the caller does that, and only after
 * the person also said yes on the TV. Without that yes, another computer could take this TV.
 */
class Pairing(private val address: Address, private val device: String, private val link: PinnedLink = PinnedLink(address)) :
    Closeable by link {
    private val nonce = Match.nonce()
    private var id = ""

    fun begin(): String {
        val promise = Match.promise(nonce, device, PLATFORM)
        val answer = link.post("/pair/v1/match", mapOf("v" to 1, "name" to device, "platform" to PLATFORM, "promise" to promise))
        id = answer["id"] as? String ?: throw BadJson()
        val computerNonce = answer["nonce"] as? String ?: throw BadJson()
        return Match.number(link.pin ?: throw BadJson(), nonce, computerNonce, device, PLATFORM)
    }

    fun finish(computer: String): Paired {
        val answer = link.post("/pair/v1/open", mapOf("id" to id, "nonce" to nonce), within = LIFETIME_MS + PinnedLink.ANSWER_MS)
        val credential = (answer["credential"] as? String)?.takeIf(Match::isCredential) ?: throw BadJson()
        if (answer["device_id"] != credential.substringBefore('.')) throw BadJson()
        return Paired(address, link.pin ?: throw BadJson(), credential, computer)
    }

    companion object {
        const val PLATFORM = "tv"
        const val LIFETIME_MS = 120_000
    }
}
