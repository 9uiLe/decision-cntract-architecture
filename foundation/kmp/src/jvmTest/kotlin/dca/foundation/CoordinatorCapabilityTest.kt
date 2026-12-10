package dca.foundation

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue

class CoordinatorCapabilityTest {
    @Test
    fun `受理に至らず ScopeEnded になった操作は、保持も置き換え対象も変えない`() = withFixture { fixture ->
        val consumed = fixture.keepHold(Kind.Holding)
        val replaceable = fixture.keepHold(Kind.Replaceable)
        fixture.onConflictCheck = fixture::endScope

        val admission = fixture.startIncoming(consumes = consumed)

        assertEquals(Admission.Refused(Refusal.ScopeEnded), admission)
        assertTrue(fixture.coordinator.isHeld(consumed))
        assertTrue(fixture.coordinator.isHeld(replaceable))
    }

    @Test
    fun `置き換えられた操作の完了を通知する時点で、消費する保持はすでに消費済みである`() = withFixture { fixture ->
        val consumed = fixture.keepHold(Kind.Holding)
        val active = assertIs<Admission.Accepted<Unit, Nothing>>(fixture.start(Kind.Active) { awaitCancellation() })
        val readmission = CompletableDeferred<Admission<Unit, Nothing>>()
        active.completion.invokeOnCompletion { readmission.complete(fixture.startIncoming(consumes = consumed)) }

        val accepted = assertIs<Admission.Accepted<Unit, Nothing>>(fixture.startIncoming(consumes = consumed))

        assertEquals(Completion.Interrupted, active.completion.await())
        assertEquals(Admission.Refused(Refusal.Stale), readmission.await())
        assertEquals(Completion.Done(Unit), accepted.completion.await())
    }

    private enum class Kind { Holding, Replaceable, Active, Incoming }

    private class Fixture(private val scope: CoroutineScope) {
        var onConflictCheck: () -> Unit = {}

        val coordinator = Coordinator<Unit, Kind, Nothing>(
            initial = Unit,
            scope = scope,
            policyOf = { held, incoming ->
                onConflictCheck()
                when {
                    incoming != Kind.Incoming -> ConflictPolicy.Both
                    held == Kind.Holding -> ConflictPolicy.RejectNew
                    else -> ConflictPolicy.PreferNew
                }
            },
            interruptionOf = { Interruption.Release },
        )

        fun endScope() = scope.cancel()

        suspend fun keepHold(kind: Kind): Hold {
            val admission = coordinator.transact {
                Decision.Keep<Unit, Kind, Hold, Nothing>(kind = kind, accepted = {}, result = { it })
            }
            val accepted = assertIs<Admission.Accepted<Hold, Nothing>>(admission)
            return assertIs<Completion.Done<Hold>>(accepted.completion.await()).value
        }

        fun startIncoming(consumes: Hold): Admission<Unit, Nothing> = start(Kind.Incoming, consumes)

        fun start(
            kind: Kind,
            consumes: Hold? = null,
            run: suspend Running<Unit>.() -> Unit = {},
        ): Admission<Unit, Nothing> = coordinator.transact {
            Decision.Start(
                kind = kind,
                key = null,
                accepted = Unit,
                interrupted = { _, _ -> Unit },
                consumes = consumes,
                run = run,
            )
        }
    }

    private fun withFixture(test: suspend (Fixture) -> Unit) = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job(coroutineContext[Job]))
        try {
            withTimeout(5_000L) { test(Fixture(scope)) }
        } finally {
            scope.cancel()
        }
    }
}
