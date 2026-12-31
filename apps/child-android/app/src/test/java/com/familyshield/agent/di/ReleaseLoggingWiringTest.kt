package com.familyshield.agent.di

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * osra-security#8 F4: the HTTP logging interceptor writes every request line, child and device ids included, to
 * logcat. A release build must not attach it. Source row: the one place it is attached is under
 * `BuildConfig.DEBUG`, and nothing else in the app attaches one.
 */
class ReleaseLoggingWiringTest {

    @Test
    fun `the logging interceptor is attached only in debug builds`() {
        val module = sourceFile("app/src/main/java/com/familyshield/agent/di/NetworkModule.kt")
        val uses = module.lines().filter { it.contains("HttpLoggingInterceptor()") }
        assertEquals("one place attaches it", 1, uses.size)
        assertTrue("only when BuildConfig.DEBUG", uses.single().contains("if (BuildConfig.DEBUG) addInterceptor(HttpLoggingInterceptor()"))
        val others = File(root(), "app/src/main/java").walk()
            .filter { it.isFile && it.extension == "kt" && it.name != "NetworkModule.kt" }
            .filter { it.readText().contains("HttpLoggingInterceptor") }
            .map { it.name }.toList()
        assertEquals("no other file uses it", emptyList<String>(), others)
    }

    /**
     * Release builds must not write blocked or rewritten site names into the device log; debug builds keep them for
     * on-device testing.
     *
     * Mutants:
     * 1. Remove `if (BuildConfig.DEBUG)` around `sink ${q.name}` or `rewrite host=$host` in `FilterVpnService.kt` ->
     *    caught by `unguardedVpnSiteLogs`.
     * 2. Add a new unguarded `Log.*` call interpolating a site/host/domain/url/target anywhere in `vpn/` -> caught.
     * 3. Delete either debug log line completely -> caught by the debug-retention assertions below.
     */
    @Test
    fun `web filter logs site names only in debug builds`() {
        val vpnDir = File(root(), "app/src/main/java/com/familyshield/agent/vpn")
        val offenders = vpnDir.walk()
            .filter { it.isFile && it.extension == "kt" }
            .flatMap { file ->
                unguardedVpnSiteLogs(file.readText()).map { "${file.name}: $it" }.asSequence()
            }
            .toList()
        assertEquals("release web-filter logs must not include site names", emptyList<String>(), offenders)

        val vpn = sourceFile("app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt")
        val guarded = guardedVpnSiteLogs(vpn)
        assertTrue(
            "debug builds keep the sink diagnostic",
            guarded.any { it.contains("sink \${q.name}") },
        )
        assertTrue(
            "debug builds keep the SafeSearch rewrite diagnostic",
            guarded.any { it.contains("rewrite host=\$host decision=REWRITE") },
        )
    }

    @Test
    fun `site-name log detector catches unguarded site logs and allows BuildConfig DEBUG guards`() {
        val unguardedSink = """
            if (config.pausedInternet) x else {
                Log.i(TAG, "sink ${'$'}{q.name} (${'$'}{d.reason})")
            }
        """.trimIndent()
        assertEquals(1, unguardedVpnSiteLogs(unguardedSink).size)

        val unguardedRewrite = """
            if (d.reason == "safesearch") {
                val host = DnsFilterPolicy.normalize(q.name)
                Log.i(TAG, "rewrite host=${'$'}host decision=REWRITE")
            }
        """.trimIndent()
        assertEquals(1, unguardedVpnSiteLogs(unguardedRewrite).size)

        val unguardedNew = """Log.w(TAG, "forward ${'$'}domain")"""
        assertEquals(1, unguardedVpnSiteLogs(unguardedNew).size)

        val guardedBlock = """
            if (BuildConfig.DEBUG) {
                Log.i(TAG, "sink ${'$'}{q.name} (${'$'}{d.reason})")
            }
        """.trimIndent()
        assertEquals(emptyList<String>(), unguardedVpnSiteLogs(guardedBlock))
        assertEquals(1, guardedVpnSiteLogs(guardedBlock).size)

        val guardedInline = """if (BuildConfig.DEBUG) Log.i(TAG, "forward ${'$'}host")"""
        assertEquals(emptyList<String>(), unguardedVpnSiteLogs(guardedInline))

        val negatedGuard = """
            if (!BuildConfig.DEBUG) {
                Log.i(TAG, "sink ${'$'}{q.name}")
            }
        """.trimIndent()
        assertEquals(1, unguardedVpnSiteLogs(negatedGuard).size)

        val elseBranch = """
            if (BuildConfig.DEBUG) {
                Log.i(TAG, "sink ${'$'}{q.name}")
            } else {
                Log.i(TAG, "sink ${'$'}{q.name}")
            }
        """.trimIndent()
        assertEquals(1, unguardedVpnSiteLogs(elseBranch).size)
        assertEquals(1, guardedVpnSiteLogs(elseBranch).size)

        val orGuard = """
            if (BuildConfig.DEBUG || true) {
                Log.i(TAG, "sink ${'$'}{q.name}")
            }
        """.trimIndent()
        assertEquals(1, unguardedVpnSiteLogs(orGuard).size)
    }

    /**
     * Release builds must not write which app a child opened, used, installed, or called into the device log;
     * debug builds keep the package names for on-device testing, and release builds keep the surrounding wording.
     *
     * Mutants:
     * 1. Remove `if (BuildConfig.DEBUG)` around any `$pkg` / `$eventPkg` / `$foreground` / `$packageId` /
     *    `formatGuardTransitionSkipLog` / `formatElidedProbe` / `formatSkipped` log in the 8 audited files -> caught.
     * 2. Put `$pkg` in the `else` branch of `if (BuildConfig.DEBUG) ... else ...` -> caught.
     * 3. Remove `if (!BuildConfig.DEBUG) return` from `MediaEnforcer.logSweep` -> caught.
     */
    @Test
    fun `audited app-name logs omit package names in release builds`() {
        val audited = listOf(
            "app/src/main/java/com/familyshield/agent/services/AccessibilityMonitorService.kt",
            "app/src/main/java/com/familyshield/agent/services/MediaEnforcer.kt",
            "app/src/main/java/com/familyshield/agent/social/SearchCapture.kt",
            "app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt",
            "app/src/main/java/com/familyshield/agent/enforcement/LockAppCloser.kt",
            "app/src/main/java/com/familyshield/agent/receivers/InstallAlertDelivery.kt",
            "app/src/main/java/com/familyshield/agent/receivers/PackageAddedReceiver.kt",
            "app/src/main/java/com/familyshield/agent/services/CallEnforcer.kt",
        )
        val offenders = audited.flatMap { rel ->
            unguardedAppNameLogs(sourceFile(rel)).map { "$rel: $it" }
        }
        assertEquals("release logs must not include child app package names", emptyList<String>(), offenders)
    }

    @Test
    fun `app-name log detector catches unguarded and else-branch leaks`() {
        val unguardedPkg = """Log.w(TAG, "first-use alert failed for ${'$'}packageId")"""
        assertEquals(1, unguardedAppNameLogs(unguardedPkg).size)

        val inlineGuarded = """
            Log.w(
                TAG,
                if (BuildConfig.DEBUG) "first-use alert failed for ${'$'}packageId" else "first-use alert failed",
            )
        """.trimIndent()
        assertEquals(emptyList<String>(), unguardedAppNameLogs(inlineGuarded))

        val elseLeak = """
            Log.w(
                TAG,
                if (BuildConfig.DEBUG) {
                    "first-use alert failed for ${'$'}packageId"
                } else {
                    "still leaked ${'$'}packageId"
                },
            )
        """.trimIndent()
        assertEquals(1, unguardedAppNameLogs(elseLeak).size)

        val negatedInline = """
            Log.w(TAG, if (!BuildConfig.DEBUG) "leaked ${'$'}pkg" else "safe")
        """.trimIndent()
        assertEquals(1, unguardedAppNameLogs(negatedInline).size)

        val unguardedSweep = """
            private fun logSweep(trigger: String) {
                val detail = policy.storedPackages().joinToString()
                Log.d(TAG, "sweep (${'$'}trigger) [${'$'}detail]")
            }
        """.trimIndent()
        assertEquals(1, unguardedAppNameLogs(unguardedSweep).size)

        val guardedSweep = """
            private fun logSweep(trigger: String) {
                if (!BuildConfig.DEBUG) return
                val detail = policy.storedPackages().joinToString()
                Log.d(TAG, "sweep (${'$'}trigger) [${'$'}detail]")
            }
        """.trimIndent()
        assertEquals(emptyList<String>(), unguardedAppNameLogs(guardedSweep))
    }

    /**
     * Network and worker failure logs must emit only the exception class name (`javaClass.simpleName`), never a
     * raw `Throwable` or `e.message` (which can include URLs or host strings).
     *
     * Mutants:
     * 1. Pass `, e)` or `, it)` as a third argument to `Log.w` in any of the 10 audited files -> caught.
     * 2. Log `${'$'}{e.message}` in `FilterVpnService.kt` -> caught.
     */
    @Test
    fun `audited failure logs emit exception class names instead of raw throwables`() {
        val audited = listOf(
            "app/src/main/java/com/familyshield/agent/vpn/FilterVpnService.kt",
            "app/src/main/java/com/familyshield/agent/commands/CommandPollWorker.kt",
            "app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt",
            "app/src/main/java/com/familyshield/agent/telemetry/UsageReporter.kt",
            "app/src/main/java/com/familyshield/agent/apps/InstalledAppsReporter.kt",
            "app/src/main/java/com/familyshield/agent/services/LocationFixFetcher.kt",
            "app/src/main/java/com/familyshield/agent/receivers/InstallAlertDelivery.kt",
            "app/src/main/java/com/familyshield/agent/enforcement/LockAppCloser.kt",
            "app/src/main/java/com/familyshield/agent/services/MediaEnforcer.kt",
            "app/src/main/java/com/familyshield/agent/services/CallEnforcer.kt",
        )
        val offenders = audited.flatMap { rel ->
            rawThrowableLogs(sourceFile(rel)).map { "$rel: $it" }
        }
        assertEquals("audited failure logs must not pass raw throwables or e.message", emptyList<String>(), offenders)
    }

    @Test
    fun `raw-throwable log detector catches third-arg throwables and e message`() {
        val rawArg = """Log.w(TAG, "command poll failed", e)"""
        assertEquals(1, rawThrowableLogs(rawArg).size)

        val rawMessage = """Log.w(TAG, "tun read: ${'$'}{e.message}")"""
        assertEquals(1, rawThrowableLogs(rawMessage).size)

        val classNameOnly = """Log.w(TAG, "command poll failed: ${'$'}{e.javaClass.simpleName}")"""
        assertEquals(emptyList<String>(), rawThrowableLogs(classNameOnly))

        val commaInsideString = """Log.w(TAG, "failed, retrying: ${'$'}{e.javaClass.simpleName}")"""
        assertEquals(emptyList<String>(), rawThrowableLogs(commaInsideString))

        val commaInsideNestedCall = """
            Log.w(
                TAG,
                if (BuildConfig.DEBUG) format(a, b) else "safe: ${'$'}{e.javaClass.simpleName}",
            )
        """.trimIndent()
        assertEquals(emptyList<String>(), rawThrowableLogs(commaInsideNestedCall))
    }

    private fun unguardedAppNameLogs(source: String): List<String> {
        val logCall = Regex("""\bLog\.[dviwe]\s*\(""")
        val debugIf = Regex("""\bif\s*\((?:[^()|]*&&\s*)?(?<!!)\bBuildConfig\.DEBUG\b(?:\s*&&[^()|]*)?\)""")
        val earlyDebugReturn = Regex("""\bif\s*\(\s*!\s*BuildConfig\.DEBUG\s*\)\s*return\b""")
        val appNamePattern = Regex(
            """\${'$'}pkg\b|\${'$'}\{[^}]*\.pkg\}|\${'$'}eventPkg\b|\${'$'}foreground\b|\${'$'}packageId\b|""" +
                """formatGuardTransitionSkipLog|formatElidedProbe|formatSkipped\s*\(\s*(?!"upload"\s*,)|\${'$'}detail\b|\${'$'}trigger\b""",
        )
        val offenders = mutableListOf<String>()
        val debugBlockDepths = mutableListOf<Int>()
        var depth = 0
        var nextLineDebug = false

        fun applyBraces(code: String) {
            var inString = false
            var escaped = false
            for (ch in code) {
                if (inString) {
                    if (escaped) escaped = false
                    else if (ch == '\\') escaped = true
                    else if (ch == '"') inString = false
                } else {
                    when (ch) {
                        '"' -> inString = true
                        '{' -> depth += 1
                        '}' -> {
                            depth -= 1
                            while (debugBlockDepths.isNotEmpty() && depth < debugBlockDepths.last()) {
                                debugBlockDepths.removeAt(debugBlockDepths.lastIndex)
                            }
                        }
                    }
                }
            }
        }

        val lines = source.lines()
        var i = 0
        while (i < lines.size) {
            val code = stripLineComment(lines[i])
            val trimmed = code.trim()
            val leadingCloses = trimmed.takeWhile { it == '}' }.length
            if (leadingCloses > 0) {
                repeat(leadingCloses) {
                    depth -= 1
                    while (debugBlockDepths.isNotEmpty() && depth < debugBlockDepths.last()) {
                        debugBlockDepths.removeAt(debugBlockDepths.lastIndex)
                    }
                }
            }
            val rest = trimmed.drop(leadingCloses)
            val depthBefore = depth
            if (earlyDebugReturn.containsMatchIn(rest)) {
                // Rest of the enclosing block is debug-only.
                debugBlockDepths.add(depthBefore)
                applyBraces(rest)
                nextLineDebug = false
                i += 1
                continue
            }

            val logMatch = logCall.find(rest)
            val lineDebugBeforeLog = if (logMatch != null) {
                debugIf.containsMatchIn(rest.substring(0, logMatch.range.first))
            } else {
                debugIf.containsMatchIn(rest)
            }
            val inDebug = debugBlockDepths.isNotEmpty() || nextLineDebug || lineDebugBeforeLog

            if (logMatch != null) {
                val stmt = StringBuilder(rest.trim())
                var parens = countCodeChar(rest, '(') - countCodeChar(rest, ')')
                var j = i
                while (parens > 0 && j + 1 < lines.size) {
                    j += 1
                    val nextCode = stripLineComment(lines[j])
                    stmt.append(' ').append(nextCode.trim())
                    parens += countCodeChar(nextCode, '(') - countCodeChar(nextCode, ')')
                }
                if (!inDebug) {
                    val releaseView = stripDebugThenBranches(stmt.toString())
                    if (appNamePattern.containsMatchIn(releaseView)) {
                        offenders.add(stmt.toString())
                    }
                }
                applyBraces(rest)
                for (k in (i + 1)..j) {
                    applyBraces(stripLineComment(lines[k]))
                }
                nextLineDebug = false
                i = j + 1
                continue
            }

            applyBraces(rest)
            if (lineDebugBeforeLog) {
                if (depth > depthBefore) {
                    debugBlockDepths.add(depthBefore + 1)
                    nextLineDebug = false
                } else {
                    nextLineDebug = true
                }
            } else if (rest.trim().isNotEmpty()) {
                nextLineDebug = false
            }
            i += 1
        }
        return offenders
    }

    /** Replaces the `then` branch of `if (BuildConfig.DEBUG) ... else` inside a `Log.*` call so only release code remains. */
    private fun stripDebugThenBranches(stmt: String): String {
        val debugIf = Regex("""\bif\s*\(\s*(?<!!)\bBuildConfig\.DEBUG\b\s*\)""")
        val out = StringBuilder()
        var pos = 0
        while (pos < stmt.length) {
            val m = debugIf.find(stmt, pos) ?: break
            out.append(stmt, pos, m.range.first)
            var cur = m.range.last + 1
            while (cur < stmt.length && stmt[cur].isWhitespace()) cur += 1
            var braceDepth = 0
            var parenDepth = 0
            var inString = false
            var escaped = false
            var elseIdx = -1
            while (cur < stmt.length) {
                val ch = stmt[cur]
                if (inString) {
                    if (escaped) escaped = false
                    else if (ch == '\\') escaped = true
                    else if (ch == '"') inString = false
                } else {
                    when (ch) {
                        '"' -> inString = true
                        '{' -> braceDepth += 1
                        '}' -> braceDepth -= 1
                        '(' -> parenDepth += 1
                        ')' -> parenDepth -= 1
                    }
                    if (braceDepth == 0 && parenDepth == 0 && stmt.startsWith("else", cur) &&
                        (cur == 0 || !stmt[cur - 1].isLetterOrDigit()) &&
                        (cur + 4 >= stmt.length || !stmt[cur + 4].isLetterOrDigit())
                    ) {
                        elseIdx = cur
                        break
                    }
                }
                cur += 1
            }
            if (elseIdx == -1) {
                // No `else`: keep remaining text unstripped so malformed patterns are not hidden.
                out.append(stmt, m.range.first, stmt.length)
                return out.toString()
            }
            pos = elseIdx + 4
        }
        out.append(stmt, pos, stmt.length)
        return out.toString()
    }

    private fun rawThrowableLogs(source: String): List<String> {
        val logCall = Regex("""\bLog\.[dviwe]\s*\(""")
        val messageInterpolation = Regex("""\.(?:message|localizedMessage)\b""")
        val offenders = mutableListOf<String>()
        val lines = source.lines()
        var i = 0
        while (i < lines.size) {
            val code = stripLineComment(lines[i])
            val m = logCall.find(code)
            if (m == null) {
                i += 1
                continue
            }
            val startInLine = m.range.first
            val slice = code.substring(startInLine)
            val stmt = StringBuilder(slice.trim())
            var parens = countCodeChar(slice, '(') - countCodeChar(slice, ')')
            var j = i
            while (parens > 0 && j + 1 < lines.size) {
                j += 1
                val nextCode = stripLineComment(lines[j])
                stmt.append(' ').append(nextCode.trim())
                parens += countCodeChar(nextCode, '(') - countCodeChar(nextCode, ')')
            }
            val full = stmt.toString()
            val argText = extractFirstCallArgs(full)
            if (countTopLevelArgs(argText) >= 3 || messageInterpolation.containsMatchIn(argText)) {
                offenders.add(full)
            }
            i = j + 1
        }
        return offenders
    }

    private fun extractFirstCallArgs(call: String): String {
        val open = call.indexOf('(')
        if (open < 0) return ""
        var depth = 0
        var inString = false
        var escaped = false
        for (idx in open until call.length) {
            val ch = call[idx]
            if (inString) {
                if (escaped) escaped = false
                else if (ch == '\\') escaped = true
                else if (ch == '"') inString = false
            } else {
                when (ch) {
                    '"' -> inString = true
                    '(' -> depth += 1
                    ')' -> {
                        depth -= 1
                        if (depth == 0) return call.substring(open + 1, idx)
                    }
                }
            }
        }
        return call.substring(open + 1)
    }

    private fun countTopLevelArgs(args: String): Int {
        if (args.isBlank()) return 0
        var count = 0
        var segmentHasNonWhitespace = false
        var paren = 0
        var brace = 0
        var bracket = 0
        var inString = false
        var escaped = false
        for (ch in args) {
            if (inString) {
                segmentHasNonWhitespace = true
                if (escaped) escaped = false
                else if (ch == '\\') escaped = true
                else if (ch == '"') inString = false
            } else {
                when (ch) {
                    '"' -> {
                        inString = true
                        segmentHasNonWhitespace = true
                    }
                    '(' -> {
                        paren += 1
                        segmentHasNonWhitespace = true
                    }
                    ')' -> {
                        paren -= 1
                        segmentHasNonWhitespace = true
                    }
                    '{' -> {
                        brace += 1
                        segmentHasNonWhitespace = true
                    }
                    '}' -> {
                        brace -= 1
                        segmentHasNonWhitespace = true
                    }
                    '[' -> {
                        bracket += 1
                        segmentHasNonWhitespace = true
                    }
                    ']' -> {
                        bracket -= 1
                        segmentHasNonWhitespace = true
                    }
                    ',' -> if (paren == 0 && brace == 0 && bracket == 0) {
                        if (segmentHasNonWhitespace) count += 1
                        segmentHasNonWhitespace = false
                    }
                    else -> if (!ch.isWhitespace()) segmentHasNonWhitespace = true
                }
            }
        }
        if (segmentHasNonWhitespace) count += 1
        return count
    }

    private fun unguardedVpnSiteLogs(source: String): List<String> =
        scanVpnSiteLogs(source).filterNot { it.second }.map { it.first }

    private fun guardedVpnSiteLogs(source: String): List<String> =
        scanVpnSiteLogs(source).filter { it.second }.map { it.first }

    private fun scanVpnSiteLogs(source: String): List<Pair<String, Boolean>> {
        val logCall = Regex("""\bLog\.[dviwe]\s*\(""")
        val debugIf = Regex("""\bif\s*\((?:[^()|]*&&\s*)?(?<!!)\bBuildConfig\.DEBUG\b(?:\s*&&[^()|]*)?\)""")
        val siteInterpolation = Regex("""\${'$'}\{?(?:[a-zA-Z_]\w*\.)?(?:name|host|domain|site|url|target)\b""")
        val results = mutableListOf<Pair<String, Boolean>>()
        val debugBlockDepths = mutableListOf<Int>()
        var depth = 0
        var nextLineDebug = false

        fun applyBraces(code: String) {
            var inString = false
            var escaped = false
            for (ch in code) {
                if (inString) {
                    if (escaped) escaped = false
                    else if (ch == '\\') escaped = true
                    else if (ch == '"') inString = false
                } else {
                    when (ch) {
                        '"' -> inString = true
                        '{' -> depth += 1
                        '}' -> {
                            depth -= 1
                            while (debugBlockDepths.isNotEmpty() && depth < debugBlockDepths.last()) {
                                debugBlockDepths.removeAt(debugBlockDepths.lastIndex)
                            }
                        }
                    }
                }
            }
        }

        val lines = source.lines()
        var i = 0
        while (i < lines.size) {
            val code = stripLineComment(lines[i])
            val trimmed = code.trim()
            val leadingCloses = trimmed.takeWhile { it == '}' }.length
            if (leadingCloses > 0) {
                // Close any block ending before statements on this line (e.g. `} else {`).
                repeat(leadingCloses) {
                    depth -= 1
                    while (debugBlockDepths.isNotEmpty() && depth < debugBlockDepths.last()) {
                        debugBlockDepths.removeAt(debugBlockDepths.lastIndex)
                    }
                }
            }
            val rest = trimmed.drop(leadingCloses)
            val depthBefore = depth
            val lineHasDebugIf = debugIf.containsMatchIn(rest)
            val inDebug = debugBlockDepths.isNotEmpty() || nextLineDebug || lineHasDebugIf

            if (logCall.containsMatchIn(rest)) {
                val stmt = StringBuilder(rest.trim())
                var parens = countCodeChar(rest, '(') - countCodeChar(rest, ')')
                var j = i
                while (parens > 0 && j + 1 < lines.size) {
                    j += 1
                    val nextCode = stripLineComment(lines[j])
                    stmt.append(' ').append(nextCode.trim())
                    parens += countCodeChar(nextCode, '(') - countCodeChar(nextCode, ')')
                }
                val full = stmt.toString()
                if (siteInterpolation.containsMatchIn(full)) {
                    results.add(full to inDebug)
                }
                applyBraces(rest)
                for (k in (i + 1)..j) {
                    applyBraces(stripLineComment(lines[k]))
                }
                nextLineDebug = false
                i = j + 1
                continue
            }

            applyBraces(rest)
            if (lineHasDebugIf) {
                if (depth > depthBefore) {
                    debugBlockDepths.add(depthBefore + 1)
                    nextLineDebug = false
                } else {
                    nextLineDebug = true
                }
            } else if (rest.trim().isNotEmpty()) {
                nextLineDebug = false
            }
            i += 1
        }
        return results
    }

    private fun stripLineComment(line: String): String {
        var inString = false
        var escaped = false
        for (idx in line.indices) {
            val ch = line[idx]
            if (inString) {
                if (escaped) escaped = false
                else if (ch == '\\') escaped = true
                else if (ch == '"') inString = false
            } else {
                if (ch == '"') inString = true
                else if (ch == '/' && idx + 1 < line.length && line[idx + 1] == '/') {
                    return line.substring(0, idx)
                }
            }
        }
        return line
    }

    private fun countCodeChar(line: String, target: Char): Int {
        var count = 0
        var inString = false
        var escaped = false
        for (ch in line) {
            if (inString) {
                if (escaped) escaped = false
                else if (ch == '\\') escaped = true
                else if (ch == '"') inString = false
            } else {
                if (ch == '"') inString = true
                else if (ch == target) count += 1
            }
        }
        return count
    }

    private fun root(): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            if (File(dir, "app/src/main/java").isDirectory) return dir
            dir = dir.parentFile
        }
        throw AssertionError("could not find app/src/main/java from ${System.getProperty("user.dir")}")
    }

    private fun sourceFile(relative: String): String = File(root(), relative).readText()
}
