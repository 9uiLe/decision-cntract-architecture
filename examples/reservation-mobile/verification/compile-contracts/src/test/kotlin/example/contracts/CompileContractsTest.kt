package example.contracts

import example.checkin.core.RetryCheckInCapability
import example.reservation.core.ConfirmedDraftProof
import example.reservation.core.RetryReservationCapability
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.PrintStream
import java.lang.reflect.Modifier
import java.nio.file.Files
import javax.tools.DiagnosticCollector
import javax.tools.JavaFileObject
import javax.tools.ToolProvider
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory
import org.jetbrains.kotlin.cli.common.ExitCode
import org.jetbrains.kotlin.cli.jvm.K2JVMCompiler

private val fixtures = File(checkNotNull(System.getProperty("contracts.fixtures")))
private val classpath = checkNotNull(System.getProperty("contracts.classpath"))

private class Compilation(val exit: ExitCode, val errors: List<Diagnostic>, val log: String)

private data class Diagnostic(val file: String, val line: Int, val id: String)

// 利用側の fixture を、各 Core の JVM ジャーだけを classpath にして、別々にコンパイルする。
private fun compile(source: File): Compilation {
    val out = Files.createTempDirectory("dca-contract").toFile()
    val buffer = ByteArrayOutputStream()
    val exit = PrintStream(buffer, true, "UTF-8").use { stream ->
        K2JVMCompiler().exec(
            stream,
            "-Xrender-internal-diagnostic-names", "-no-stdlib", "-no-reflect",
            "-cp", classpath, "-module-name", "dca-contract", "-d", out.absolutePath, source.absolutePath,
        )
    }
    out.deleteRecursively()
    val log = buffer.toString("UTF-8")
    val errors = Regex("(?m)^(?:.*/)?([\\w.]+\\.kt):(\\d+):\\d+: error: \\[(\\w+)] ").findAll(log)
        .map { Diagnostic(it.groupValues[1], it.groupValues[2].toInt(), it.groupValues[3]) }.toList()
    return Compilation(exit, errors, log)
}

private fun fixtureFiles(kind: String, extension: String = "kt"): List<File> =
    File(fixtures, kind).listFiles { file -> file.extension == extension }.orEmpty().sortedBy { it.name }

private fun compileJava(source: File): Compilation {
    val compiler = checkNotNull(ToolProvider.getSystemJavaCompiler())
    val out = Files.createTempDirectory("dca-java-contract").toFile()
    val diagnostics = DiagnosticCollector<JavaFileObject>()
    try {
        compiler.getStandardFileManager(diagnostics, null, Charsets.UTF_8).use { fileManager ->
            val compiled = compiler.getTask(
                null, fileManager, diagnostics,
                listOf("-proc:none", "-classpath", classpath, "-d", out.absolutePath),
                null, fileManager.getJavaFileObjects(source),
            ).call()
            val errors = diagnostics.diagnostics.filter { it.kind == javax.tools.Diagnostic.Kind.ERROR }
            return Compilation(
                if (compiled) ExitCode.OK else ExitCode.COMPILATION_ERROR,
                errors.map { Diagnostic(source.name, it.lineNumber.toInt(), it.code) },
                diagnostics.diagnostics.joinToString("\n"),
            )
        }
    } finally {
        out.deleteRecursively()
    }
}

// fixture ごとに別のテストにする。弱化で想定外にコンパイルできた fixture を、失敗したテスト名で特定するため。
class CompileContractsTest {
    @Test
    fun `発行口は Java ソースから呼び出せない`() {
        val issuers = listOf(
            ConfirmedDraftProof.Open.Companion::class.java,
            ConfirmedDraftProof.Qualified.Companion::class.java,
            RetryReservationCapability.Companion::class.java,
            RetryCheckInCapability.Companion::class.java,
        )
        for (issuer in issuers) {
            val exposed = issuer.declaredMethods.filter { Modifier.isPublic(it.modifiers) && !it.isSynthetic }
            assertEquals(emptyList(), exposed, issuer.name)
        }
    }

    @TestFactory
    fun `Java の利用側も Proof や Capability を直接作れない`(): List<DynamicTest> {
        val accepted = fixtureFiles("accept", "java")
        val rejected = fixtureFiles("reject", "java")
        assertTrue(accepted.isNotEmpty() && rejected.isNotEmpty())
        return accepted.map { file ->
            DynamicTest.dynamicTest("accept/${file.name}") {
                val result = compileJava(file)
                assertEquals(ExitCode.OK, result.exit, result.log)
                assertEquals(emptyList(), result.errors, file.name)
            }
        } + rejected.map { file ->
            DynamicTest.dynamicTest("reject/${file.name}") {
                val expected = file.readLines().mapIndexedNotNull { index, line ->
                    Regex("// VIOLATION \\[([\\w.]+)]").find(line)?.let { Diagnostic(file.name, index + 1, it.groupValues[1]) }
                }
                assertTrue(expected.isNotEmpty(), file.name)
                val result = compileJava(file)
                assertEquals(ExitCode.COMPILATION_ERROR, result.exit, "${file.name}\n${result.log}")
                assertEquals(expected, result.errors.sortedBy { it.line }, result.log)
            }
        }
    }

    @TestFactory
    fun `正規の公開契約だけを使う利用側は、Core ごとのジャーだけでコンパイルできる`(): List<DynamicTest> {
        val accepted = fixtureFiles("accept")
        assertTrue(accepted.isNotEmpty())
        return accepted.map { file ->
            DynamicTest.dynamicTest("accept/${file.name}") {
                val result = compile(file)
                assertEquals(ExitCode.OK, result.exit, "${file.name}\n${result.log}")
                assertEquals(emptyList(), result.errors, file.name)
            }
        }
    }

    @TestFactory
    fun `Proof・操作権限・Capability の偽造、未確認の入力、取り違えた試行は、期待した診断一件で拒否される`(): List<DynamicTest> {
        val rejected = fixtureFiles("reject")
        assertTrue(rejected.size >= 10)
        return rejected.map { file ->
            DynamicTest.dynamicTest("reject/${file.name}") {
                val marked = file.readLines().withIndex().mapNotNull { (index, line) ->
                    Regex("// VIOLATION \\[(\\w+)]").find(line)?.let { index + 1 to it.groupValues[1] }
                }
                assertEquals(1, marked.size, "${file.name} には // VIOLATION [診断 ID] が一行だけ必要です")
                val (line, id) = marked.single()
                val result = compile(file)
                assertEquals(ExitCode.COMPILATION_ERROR, result.exit, "${file.name}\n${result.log}")
                assertEquals(listOf(Diagnostic(file.name, line, id)), result.errors, "${file.name}\n${result.log}")
            }
        }
    }
}
