// Copyright Ayers Electronics Inc. All rights reserved.
package repair.ayers.howland.tv

/**
 * NOT BUILT. Nothing uses this yet, and this version takes no spoken or typed sentences.
 *
 * This is the place for a small model that runs on the TV and turns a sentence such as "open the
 * weather app" into one [Command]. The rules for whoever builds it:
 * - It answers with a Command or null, never with text that something else runs.
 * - The sentence comes from the person at this TV, not from an app's name, a message or a web page.
 * - It runs on the TV or on the paired computer, and loads only while it is needed: some TVs have
 *   about 300 MB of free memory.
 */
interface Sentences {
    fun command(sentence: String): Command?
}
