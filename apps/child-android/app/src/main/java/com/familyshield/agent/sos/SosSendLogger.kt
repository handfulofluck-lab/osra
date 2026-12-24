package com.familyshield.agent.sos

import retrofit2.HttpException

/**
 * #1305 Item 27 (Ahmed 7287938936 item 5): status-only SOS send logging so a failed SOS can be
 * diagnosed from logcat without ever writing coordinates, names, device ids, or tokens.
 */
object SosSendLogger {
    fun startedLine(hasFix: Boolean): String =
        "sos send started hasFix=$hasFix"

    fun successLine(): String =
        "sos send result=ok"

    fun failureLine(error: Throwable): String {
        val http = (error as? HttpException)?.code()
        return if (http != null) {
            "sos send result=failed http=$http"
        } else {
            "sos send result=failed error=${error.javaClass.simpleName}"
        }
    }
}
