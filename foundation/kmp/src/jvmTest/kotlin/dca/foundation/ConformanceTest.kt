package dca.foundation

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File
import java.util.concurrent.atomic.AtomicInteger
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.fail

class ConformanceTest {
    private val scenarios = Json.parseToJsonElement(File(System.getProperty("dca.conformance")).readText()).jsonArray

    @Test
    fun `言語に依存しない適合シナリオをすべて満たす`() {
        val failures = scenarios.map { it.jsonObject }.mapNotNull { scenario ->
            runCatching { Harness(scenario).run() }.exceptionOrNull()?.let { "${scenario.text("name")}: ${it.message}" }
        }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    private class Harness(private val scenario: JsonObject) {
        private val policies = scenario.getValue("policies").jsonObject.mapValues { ConflictPolicy.valueOf(it.value.text()) }
        private val interruptions = scenario.getValue("interruption").jsonObject.mapValues { Interruption.valueOf(it.value.text()) }
        private var scope = newScope()
        private var coordinator = newCoordinator()
        private val gates = HashMap<String, CompletableDeferred<Unit>>()
        private val afterGates = HashMap<String, CompletableDeferred<Unit>>()
        private val completions = HashMap<String, Deferred<Completion<String, String>>>()
        private val holds = HashMap<String, Hold>()
        private val portCalls = AtomicInteger()

        private fun newScope() = CoroutineScope(SupervisorJob() + Dispatchers.Default)

        private fun newCoordinator() = Coordinator<List<String>, String, String>(
            emptyList(),
            scope,
            { held, incoming -> policies["$held>$incoming"] ?: error("方針が宣言されていない組: $held>$incoming") },
            { interruptions.getValue(it) },
        )

        fun run() = runBlocking {
            try {
                scenario["parallel"]?.jsonObject?.let { parallel(it) }
                repeat(scenario["repeat"]?.jsonPrimitive?.int ?: 1) {
                    reset()
                    scenario["steps"]?.jsonArray?.forEach { step(it.jsonObject) }
                }
            } finally {
                scope.cancel()
            }
        }

        private fun start(
            id: String,
            kind: String,
            key: String?,
            gate: CompletableDeferred<Unit>,
            sentFirst: Boolean,
            consumes: Hold?,
            finishing: Boolean = false,
            after: CompletableDeferred<Unit> = CompletableDeferred(Unit),
        ) =
            coordinator.transact { log ->
                Decision.Start<List<String>, String, String, String>(
                    kind = kind,
                    key = key,
                    accepted = log,
                    interrupted = { now, sent -> now + "$id:${if (sent) "unknown" else "released"}" },
                    consumes = consumes,
                    run = {
                        portCalls.incrementAndGet()
                        if (sentFirst) markSent()
                        gate.await()
                        if (finishing) finish { it + id } else settle { it + id }
                        after.await()
                        id
                    },
                )
            }

        private fun keep(id: String, kind: String, consumes: Hold? = null) = coordinator.transact { log ->
            Decision.Keep<List<String>, String, Hold, String>(
                kind, accepted = { hold -> holds[id] = hold; log }, result = { it }, consumes = consumes,
            )
        }

        private suspend fun step(step: JsonObject) {
            when {
                "start" in step -> {
                    val id = step.text("start")
                    val gate = CompletableDeferred<Unit>().also { gates[id] = it }
                    if (step.flag("hold") != true) gate.complete(Unit)
                    val consumes = step.textOrNull("consumes")?.let(holds::getValue)
                    val after = CompletableDeferred<Unit>().also { afterGates[id] = it }
                    if (step.flag("hold_after") != true) after.complete(Unit)
                    val admission = start(
                        id, step.text("kind"), step.textOrNull("key"), gate, step.flag("sent_before_hold") == true, consumes,
                        finishing = step.flag("finish") == true, after = after,
                    )
                    assertEquals(step.text("expect"), admission.label(), "start $id")
                    admission.completion()?.let { completions[id] = it }
                }
                "keep" in step -> assertEquals(
                    step.text("expect"),
                    keep(step.text("keep"), step.text("kind"), step.textOrNull("consumes")?.let(holds::getValue)).label(),
                    "keep ${step.text("keep")}",
                )
                "release" in step -> gates.getValue(step.text("release")).complete(Unit)
                "release_after" in step -> afterGates.getValue(step.text("release_after")).complete(Unit)
                "end_scope" in step -> scope.cancel()
                "await" in step -> {
                    val id = step.text("await")
                    val expected = step.text("expect")
                    val label = when (val completion = withTimeout(TIMEOUT) { completions.getValue(id).await() }) {
                        is Completion.Done -> if (expected.startsWith("done:")) "done:${completion.value}" else "done"
                        Completion.Interrupted -> "interrupted"
                        is Completion.Refused -> "refused:${completion.reason.label()}"
                        is Completion.Rejected -> "rejected:${completion.reason}"
                    }
                    assertEquals(expected, label, "await $id")
                }
                "expect_log" in step -> {
                    val expected = step.getValue("expect_log").jsonArray.map { it.text() }
                    runCatching { withTimeout(TIMEOUT) { while (coordinator.state.value != expected) delay(POLL) } }
                    assertEquals(expected, coordinator.state.value, "log")
                }
                "expect_port_calls" in step -> {
                    val expected = step.getValue("expect_port_calls").jsonPrimitive.int
                    runCatching { withTimeout(TIMEOUT) { while (portCalls.get() < expected) delay(POLL) } }
                    delay(SETTLE)
                    assertEquals(expected, portCalls.get(), "port calls")
                }
            }
        }

        private fun reset() {
            scope.cancel()
            scope = newScope()
            coordinator = newCoordinator()
            portCalls.set(0)
            gates.clear()
            afterGates.clear()
            completions.clear()
            holds.clear()
        }

        private suspend fun parallel(spec: JsonObject) {
            val expected = spec.getValue("expect").jsonObject.mapValues { it.value.jsonPrimitive.int }
            repeat(spec.getValue("rounds").jsonPrimitive.int) { round ->
                reset()
                val gate = CompletableDeferred<Unit>()
                if (spec.flag("hold") != true) gate.complete(Unit)
                val admissions = coroutineScope {
                    (1..spec.getValue("callers").jsonPrimitive.int).map { caller ->
                        async(Dispatchers.Default) {
                            when (spec.text("operation")) {
                                "start" -> start("p$caller", spec.text("kind"), spec.textOrNull("key"), gate, false, null).label()
                                "update" -> coordinator.update { log -> (log + "p$caller") to "updated" }
                                else -> keep("p$caller", spec.text("kind")).label()
                            }
                        }
                    }.awaitAll()
                }
                gate.complete(Unit)
                val counts = admissions.groupingBy { it }.eachCount()
                expected["log_size"]?.let { size -> assertEquals(size, coordinator.state.value.size, "round $round: log size") }
                expected.filterKeys { it != "port_calls" && it != "log_size" }.forEach { (label, count) ->
                    assertEquals(count, counts[label] ?: 0, "round $round: $label ($counts)")
                }
                expected["port_calls"]?.let { calls ->
                    delay(SETTLE)
                    assertEquals(calls, portCalls.get(), "round $round: port calls")
                }
            }
        }
    }

    private companion object {
        const val TIMEOUT = 5_000L
        const val POLL = 10L
        const val SETTLE = 50L

        fun kotlinx.serialization.json.JsonElement.text() = jsonPrimitive.content
        fun JsonObject.text(key: String) = getValue(key).text()
        fun JsonObject.textOrNull(key: String) = get(key)?.text()
        fun JsonObject.flag(key: String) = get(key)?.jsonPrimitive?.boolean

        fun Admission<*, *>.label() = when (this) {
            is Admission.Accepted -> "accepted"
            is Admission.Joined -> "joined"
            is Admission.Queued -> "queued"
            is Admission.Rejected -> "rejected:$reason"
            is Admission.Refused -> reason.label()
        }

        fun Refusal.label() = when (this) {
            Refusal.Busy -> "busy"
            Refusal.ScopeEnded -> "scope_ended"
            Refusal.Stale -> "stale"
        }

        @Suppress("UNCHECKED_CAST")
        fun Admission<*, *>.completion(): Deferred<Completion<String, String>>? = when (this) {
            is Admission.Accepted -> completion
            is Admission.Joined -> completion
            is Admission.Queued -> completion
            is Admission.Refused, is Admission.Rejected -> null
        } as Deferred<Completion<String, String>>?
    }
}
