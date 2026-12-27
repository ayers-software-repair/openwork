// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

import java.io.IOException

/** The computer no longer knows this TV. Its credential is worth nothing now. */
class Forgotten : IOException("The computer removed this TV")

/** Asks the paired computer for commands and answers them, one at a time. */
class Work(private val computer: Paired, private val perform: (Command) -> Map<String, Any?>) {
    /** One request that the computer holds open until it has a command or [WAIT_SECONDS] pass. */
    fun ask(link: PinnedLink): Boolean = try {
        val offer = mapOf("offer" to mapOf("kinds" to listOf(KIND)), "wait_seconds" to WAIT_SECONDS)
        val answer = link.post("/work/v1/next", offer, computer.credential, WAIT_SECONDS * 1000 + PinnedLink.ANSWER_MS)
        if ("job" !in answer) throw BadJson()
        answer["job"]?.let { carryOut(link, it as? Map<*, *> ?: throw BadJson()) } != null
    } catch (e: Refused) {
        throw if (e.status == 401) Forgotten() else e
    }

    private fun carryOut(link: PinnedLink, job: Map<*, *>) {
        val id = (job["id"] as? String)?.takeIf(jobId::matches) ?: throw BadJson()
        val path = "/work/v1/result/$id"
        try {
            val command = try {
                if (job["kind"] != KIND) throw BadCommand("not_supported")
                Command.parse(job["body"])
            } catch (e: BadCommand) {
                link.post(path, mapOf("error" to e.reason), computer.credential)
                return
            }
            link.answer(path, computer.credential) { Json.write(perform(command)) }
        } catch (e: Refused) {
            if (e.status != GONE) throw e // the caller stopped waiting, which is no fault
        }
    }

    companion object {
        const val WAIT_SECONDS = 25
        private const val KIND = "home"
        private const val GONE = 410
        private val jobId = Regex("[A-Za-z0-9_-]{1,64}")

        /** One second after the first failure, then twice as long each time, at most a minute. */
        fun pause(failures: Int): Long = minOf(60_000L, 1_000L shl failures.coerceIn(0, 6))
    }
}
