package com.familyshield.agent.escape

import android.app.Instrumentation
import org.junit.rules.TestRule
import org.junit.runner.Description
import org.junit.runners.model.Statement
import java.util.Locale

/**
 * #741 AB01/AB05/AS11 (#1879): when a block-screen test fails, append the order in which Android started,
 * resumed, stopped and finished the screens involved.
 *
 * The failure to explain is "launcher in front, BlockActivity finishing=true". That flag alone cannot say
 * whether OSRA closed its own screen or Home covered it and Android then removed the task. Android's own
 * event log records both the order and the finish reason, so nothing in the app has to change.
 *
 * The log is read only after a test has already failed: a passing test does no extra work, and no wait,
 * launch or assertion changes. Only fixed labels, times and Android's reason codes are kept, never raw lines.
 *
 * `service home` and `service raise` are our own decisions; `start home` and `start block` are when Android
 * acted on them. Not recorded: the accessibility events the service saw.
 */
class BlockEventOrder(
    private val instrumentation: Instrumentation,
    private val targetPackages: () -> Set<String>,
) : TestRule {
    private var startMs = 0L
    private var endMs = Long.MAX_VALUE
    private var targetsAtEnd: Set<String>? = null

    /** Call first in `tearDown`, so the clean-up's own Home and finish() are not read as part of the test. */
    fun endOfTest() {
        endMs = System.currentTimeMillis()
        targetsAtEnd = targetPackages().toSet() // tearDown may clear the test's own list
    }

    override fun apply(base: Statement, description: Description): Statement = object : Statement() {
        override fun evaluate() {
            startMs = System.currentTimeMillis()
            endMs = Long.MAX_VALUE
            targetsAtEnd = null
            try {
                base.evaluate()
                // Repeat branch only, never merged: report the order of passing attempts too, for comparison.
                instrumentation.sendStatus(0, android.os.Bundle().apply { putString("passOrder", read()) })
            } catch (failure: AssertionError) {
                throw AssertionError("${failure.message} blockOrder=[${read()}]", failure)
            }
        }
    }

    fun read(): String = runCatching {
        val since = String.format(Locale.US, "%d.%03d", startMs / 1000, startMs % 1000)
        val log = EscapeTestSupport.runShell(instrumentation, "logcat -d -b events,system,main -v epoch -T $since")
        summarize(log.lineSequence(), targetsAtEnd ?: targetPackages(), startMs, endMs)
    }.getOrElse { "unavailable: ${it.javaClass.simpleName}" }

    companion object {
        private const val MAX_ENTRIES = 80
        private val LINE = Regex("""^\s*(\d+)\.(\d{3})\d*\s+\d+\s+\d+\s+[A-Z]\s+(\w+)\s*:\s(.*)$""")
        private val UID = Regex("""from uid (\d+)""")
        private val COMPONENT = Regex("""cmp=([^\s}]+)""")

        /**
         * Android 14's own codes for why a screen was finished, destroyed or its task removed. Only an exact
         * match is printed; anything else becomes [OTHER], because some codes carry component names.
         */
        private val FINISH_REASONS = setOf(
            "app-request", "recent-task-trimmed", "remove-task", "remove-root-task", "remove-package-task",
            "clear-task-all", "clear-task-stack", "clear-task-top", "stop-no-history", "resume-no-history",
            "force-stop", "proc died without state saved",
        )
        private val DESTROY_REASONS = setOf(
            "app-req", "finish-imm:idle", "finish-imm:finishIfPossible", "finish-imm:activityPausedLocked",
            "removeImmediately", "stop-config", "stop-except",
        )
        private val TASK_REASONS = setOf("recent-task-trimmed", "remove-task", "remove-root-task", "removeTask")
        private const val OTHER = "other"

        /** The service's own lines (AccessibilityMonitorService.BLOCK_TRACE_TAG); any other text is dropped. */
        private const val SERVICE_TAG = "OsraBlockTrace"
        private val SERVICE_LINE = Regex("""home seq=\d+ (source=(window|event) pending|accepted)=(true|false)|raise( again)?|check (late|after=\d+|start=\d+ reads=\d+)|hold (start|end=(named|own|launcher|other|unreadable|replaced|cancelled) reads=\d+ after=\d+)""")

        /** Where each event keeps its activity token, task id, component and reason; -1 when it has none. */
        private class Fields(
            val token: Int,
            val task: Int,
            val component: Int,
            val reason: Int = -1,
            val knownReasons: Set<String> = emptySet(),
        )

        private val EVENTS = mapOf(
            "wm_create_activity" to Fields(1, 2, 3),
            "wm_new_intent" to Fields(1, 2, 3),
            "wm_restart_activity" to Fields(1, 2, 3),
            "wm_resume_activity" to Fields(1, 2, 3),
            "wm_pause_activity" to Fields(1, -1, 2),
            "wm_stop_activity" to Fields(1, -1, 2),
            "wm_finish_activity" to Fields(1, 2, 3, 4, FINISH_REASONS),
            "wm_destroy_activity" to Fields(1, 2, 3, 4, DESTROY_REASONS),
            "wm_on_create_called" to Fields(0, -1, 1),
            "wm_on_resume_called" to Fields(0, -1, 1),
            "wm_on_paused_called" to Fields(0, -1, 1),
            "wm_on_stop_called" to Fields(0, -1, 1),
            "wm_on_destroy_called" to Fields(0, -1, 1),
            "wm_task_removed" to Fields(-1, 0, -1, 3, TASK_REASONS),
        )

        private fun label(component: String, targets: Set<String>): String? = when {
            component.endsWith(".BlockActivity") -> "block"
            component.endsWith(".LockActivity") -> "lock"
            component.endsWith(".RingActivity") -> "ring"
            component.contains("launcher", ignoreCase = true) -> "launcher"
            targets.any { component.startsWith("$it/") || component.startsWith("$it.") } -> "target"
            else -> null
        }

        /** Pure, so the control test can pin it against fixed lines. */
        fun summarize(lines: Sequence<String>, targets: Set<String>, startMs: Long, endMs: Long): String {
            class Entry(val atMs: Long, val tag: String, val text: String, val parts: List<String>)

            val entries = lines.mapNotNull { line ->
                val (seconds, millis, tag, text) = LINE.find(line)?.destructured ?: return@mapNotNull null
                val atMs = seconds.toLong() * 1000 + millis.toLong()
                if (atMs !in startMs..endMs) return@mapNotNull null
                Entry(atMs, tag, text, text.trim().removeSurrounding("[", "]").split(","))
            }.sortedBy { it.atMs }.toList()

            // The app-side events name only the class, and a task removal only the task id, so first learn
            // which screen each token and task belongs to.
            val byToken = LinkedHashMap<String, String>()
            val byTask = HashMap<String, String>()
            val perLabel = HashMap<String, Int>()
            for (entry in entries) {
                val fields = EVENTS[entry.tag] ?: continue
                val name = label(entry.parts.getOrNull(fields.component).orEmpty(), targets) ?: continue
                val token = entry.parts.getOrNull(fields.token) ?: continue
                val instance = byToken.getOrPut(token) {
                    val number = (perLabel[name] ?: 0) + 1
                    perLabel[name] = number
                    "$name#$number"
                }
                entry.parts.getOrNull(fields.task)?.let { byTask[it] = instance }
            }

            val out = entries.mapNotNull { entry ->
                val at = "+${entry.atMs - startMs}"
                if (entry.tag == "ActivityTaskManager" && entry.text.startsWith("START u")) {
                    val isHome = entry.text.contains("android.intent.category.HOME")
                    val started = COMPONENT.find(entry.text)?.groupValues?.get(1).orEmpty()
                    val what = (if (isHome) "home" else label(started, targets)) ?: return@mapNotNull null
                    return@mapNotNull "$at start $what uid=${UID.find(entry.text)?.groupValues?.get(1)}"
                }
                if (entry.tag == SERVICE_TAG) {
                    val said = entry.text.trim().takeIf { SERVICE_LINE.matches(it) } ?: return@mapNotNull null
                    return@mapNotNull "$at service $said"
                }
                val fields = EVENTS[entry.tag] ?: return@mapNotNull null
                val who = entry.parts.getOrNull(fields.token)?.let { byToken[it] }
                    ?: entry.parts.getOrNull(fields.task)?.takeIf { fields.token == -1 }?.let { byTask[it] }
                    ?: return@mapNotNull null
                val reason = when {
                    fields.reason < 0 -> ""
                    entry.parts.getOrNull(fields.reason).orEmpty() in fields.knownReasons -> entry.parts[fields.reason]
                    else -> OTHER
                }
                "$at ${entry.tag.removePrefix("wm_")} $who $reason".trim()
            }
            if (out.isEmpty()) return "no matching events"
            val dropped = out.size - MAX_ENTRIES
            return (if (dropped > 0) "($dropped earlier dropped) | " else "") + out.takeLast(MAX_ENTRIES).joinToString(" | ")
        }
    }
}
