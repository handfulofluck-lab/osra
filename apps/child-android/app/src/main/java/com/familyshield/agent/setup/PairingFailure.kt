package com.familyshield.agent.setup

import java.io.IOException

/**
 * Which sentence a family reads when a pairing breaks off for a technical reason. A code that is wrong, used
 * or expired, a missing consent and a parent's "no" have sentences of their own in [PairingActivity] and never
 * come here.
 */
enum class PairingFailure {
    /** OSRA's server answered, but with an error. */
    SERVER_ERROR,

    /** The phone reached no server. */
    NO_CONNECTION,

    /** The answer can't be used, or the pairing stopped for another reason. */
    UNFINISHED;

    /** The server answered the claim with [status], which is none of the answers that this app knows. */
    class ServerAnswer(val status: Int) : Exception("server returned HTTP $status")

    companion object {
        fun of(e: Throwable): PairingFailure = when (e) {
            is ServerAnswer -> SERVER_ERROR
            is IOException -> NO_CONNECTION
            else -> UNFINISHED
        }

        /** For the log. The text of any other failure stays out: a JSON error quotes the answer, a lost connection names the server. */
        fun logLine(e: Throwable): String = when (e) {
            is ServerAnswer, is Unfinished -> "pairing failed: ${e.javaClass.simpleName}: ${e.message}"
            else -> "pairing failed: ${e.javaClass.simpleName}"
        }
    }

    /** The pairing ended without a usable answer; [message] is written by this app, for the log only. */
    class Unfinished(message: String) : Exception(message)
}
