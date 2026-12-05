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
 * Every class passed to `.adapter(...)` in production sources must sit under a kept package or have its
 * own keep rule in proguard-rules.pro. Mutant: drop the FullUpdateManifest keep line and this turns red.
 */
class ReflectiveMoshiKeepRulesTest {

    private val keptPackages = listOf("com.familyshield.agent.network.dto")

    @Test fun everyReflectiveMoshiModelIsKeptForR8() {
        val rules = sourceFile("app/proguard-rules.pro")
        val srcRoots = listOf("app/src/main/java", "app/src/full/java", "app/src/play/java")
            .map { File(root(), it) }.filter { it.isDirectory }
        val adapterCall = Regex("""\.adapter\(\s*([A-Z][A-Za-z0-9_]*)::class\.java""")
        val missing = mutableListOf<String>()
        srcRoots.flatMap { it.walkTopDown().filter { f -> f.isFile && f.extension == "kt" }.toList() }.forEach { file ->
            val text = file.readText()
            adapterCall.findAll(text).forEach { match ->
                val simple = match.groupValues[1]
                val fqcn = resolve(simple, text, srcRoots) ?: return@forEach
                val kept = keptPackages.any { fqcn.startsWith("$it.") } ||
                    Regex("""-keep class ${Regex.escape(fqcn)} \{""").containsMatchIn(rules)
                if (!kept) missing += "$fqcn (from ${file.name})"
            }
        }
        assertTrue("Moshi reflective models with no R8 keep rule: $missing", missing.isEmpty())
    }

    @Test fun updaterManifestKeepRuleIsPresent() {
        val rules = sourceFile("app/proguard-rules.pro")
        assertTrue(rules.contains("-keep class com.familyshield.agent.update.FullUpdateManifest { *; }"))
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
