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
