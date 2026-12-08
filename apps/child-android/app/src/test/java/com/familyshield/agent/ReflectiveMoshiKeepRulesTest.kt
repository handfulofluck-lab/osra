package com.familyshield.agent

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * Issue #1537: release builds are minified, and Moshi's `KotlinJsonAdapterFactory` builds adapters by
 * reflection. A class handed to `adapter(X::class.java)` that R8 does not keep is made abstract, and the
 * adapter throws "Cannot serialize abstract class" at runtime. Debug builds and JVM tests are not
 * minified, so only this check catches it before a phone does (build 1517's self-update check crashed).
 *
 * Every class passed to `.adapter(...)` in production sources must be covered by a real `-keep class` rule
 * in proguard-rules.pro: either its own name or a `package.**` wildcard. Coverage is read from the rules
 * file, never from a list in this test, and an adapter whose class can't be resolved fails too.
 * Mutants: drop the FullUpdateManifest keep line, or the network.dto wildcard, and this turns red.
 */
class ReflectiveMoshiKeepRulesTest {

    @Test fun everyReflectiveMoshiModelIsKeptForR8() {
        val rules = sourceFile("app/proguard-rules.pro")
        val srcRoots = listOf("main", "full", "play", "debug", "release").map { "app/src/$it/java" }
            .map { File(root(), it) }.filter { it.isDirectory }
        val adapterCall = Regex("""\.adapter\(\s*([A-Z][A-Za-z0-9_]*)::class\.java""")
        val keeps = keepClassPatterns(rules)
        val missing = mutableListOf<String>()
        var seen = 0
        srcRoots.flatMap { it.walkTopDown().filter { f -> f.isFile && f.extension == "kt" }.toList() }.forEach { file ->
            val text = file.readText()
            adapterCall.findAll(text).forEach { match ->
                val simple = match.groupValues[1]
                seen++
                val fqcn = resolve(simple, text, srcRoots)
                if (fqcn == null) {
                    missing += "$simple (unresolved, from ${file.name})"
                    return@forEach
                }
                if (!covered(fqcn, keeps)) missing += "$fqcn (from ${file.name})"
            }
        }
        assertTrue("found no reflective Moshi adapters; the scan is broken", seen > 0)
        assertTrue("Moshi reflective models with no R8 keep rule: $missing", missing.isEmpty())
    }

    @Test fun updaterManifestKeepRuleIsPresent() {
        val rules = sourceFile("app/proguard-rules.pro")
        assertTrue(rules.contains("-keep class com.familyshield.agent.update.FullUpdateManifest { *; }"))
    }

    /** The class patterns of every `-keep class X { ... }` line, comments ignored. */
    private fun keepClassPatterns(rules: String): List<String> =
        rules.lines().map { it.substringBefore('#').trim() }
            .mapNotNull { Regex("""^-keep class ([\w.*]+)\s*\{""").find(it)?.groupValues?.get(1) }

    private fun covered(fqcn: String, keeps: List<String>): Boolean = keeps.any { pattern ->
        when {
            pattern.endsWith(".**") -> fqcn.startsWith(pattern.removeSuffix("**"))
            pattern.endsWith(".*") -> fqcn.substringBeforeLast('.') == pattern.removeSuffix(".*")
            else -> pattern == fqcn
        }
    }

    /** Finds the package that declares [simple]: an explicit import, else the file that declares the class. */
    private fun resolve(simple: String, text: String, roots: List<File>): String? {
        Regex("""import ([\w.]+\.$simple)\b""").find(text)?.let { return it.groupValues[1] }
        val decl = Regex("""\bclass $simple\b""")
        roots.forEach { root ->
            root.walkTopDown().filter { it.isFile && it.extension == "kt" }.forEach { f ->
                val body = f.readText()
                if (decl.containsMatchIn(body)) {
                    val pkg = Regex("""^package ([\w.]+)""", RegexOption.MULTILINE).find(body)?.groupValues?.get(1)
                    if (pkg != null) return "$pkg.$simple"
                }
            }
        }
        return null
    }

    private fun root(): File {
        var dir: File? = File(System.getProperty("user.dir")).absoluteFile
        while (dir != null) {
            if (File(dir, "app/proguard-rules.pro").isFile) return dir
            dir = dir.parentFile
        }
        fail("could not find app/proguard-rules.pro from ${System.getProperty("user.dir")}")
        throw IllegalStateException()
    }

    private fun sourceFile(relative: String): String = File(root(), relative).readText()
}
