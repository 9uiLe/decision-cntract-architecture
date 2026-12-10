package dca.foundation

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.fail

class CoordinatorQueueTest {
    @Test
    fun `順番待ちのジョブを起動する前に実行スコープが終わっても、ScopeEnded で完了する`() = runBlocking {
        val scope = CoroutineScope(coroutineContext + Job(coroutineContext[Job]))
        val coordinator = Coordinator<Unit, Unit, Nothing>(
            initial = Unit,
            scope = scope,
            policyOf = { _, _ ->
                scope.cancel()
                ConflictPolicy.Enqueue
            },
            interruptionOf = { Interruption.Release },
        )
        try {
            assertIs<Admission.Accepted<Unit, Nothing>>(coordinator.start { awaitCancellation() })

            val queued = assertIs<Admission.Queued<Unit, Nothing>>(coordinator.start { fail("順番待ちの操作が実行された") })

            assertEquals(Completion.Refused(Refusal.ScopeEnded), withTimeout(5_000L) { queued.completion.await() })
        } finally {
            scope.cancel()
        }
    }

    private fun Coordinator<Unit, Unit, Nothing>.start(run: suspend Running<Unit>.() -> Unit): Admission<Unit, Nothing> =
        transact {
            Decision.Start(kind = Unit, key = null, accepted = Unit, interrupted = { _, _ -> Unit }, run = run)
        }
}
