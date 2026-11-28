package dca.foundation

import kotlinx.coroutines.Deferred

enum class ConflictPolicy { RejectNew, PreferNew, Both, Join, Enqueue }

enum class Interruption { Release, KeepUnknown, RunToCompletion }

enum class Refusal { Busy, ScopeEnded, Stale }

sealed interface Completion<out R, out E> {
    data class Done<R>(val value: R) : Completion<R, Nothing>
    data object Interrupted : Completion<Nothing, Nothing>
    data class Refused(val reason: Refusal) : Completion<Nothing, Nothing>
    data class Rejected<E>(val reason: E) : Completion<Nothing, E>
}

sealed interface Admission<out R, out E> {
    data class Accepted<R, E>(val completion: Deferred<Completion<R, E>>) : Admission<R, E>
    data class Joined<R, E>(val completion: Deferred<Completion<R, E>>) : Admission<R, E>
    data class Queued<R, E>(val completion: Deferred<Completion<R, E>>) : Admission<R, E>
    data class Refused(val reason: Refusal) : Admission<Nothing, Nothing>
    data class Rejected<E>(val reason: E) : Admission<Nothing, E>
}

class Hold internal constructor() {
    @kotlin.concurrent.Volatile
    internal var revoked = false
}

sealed interface Decision<S, K, R, E> {
    class Reject<S, K, R, E>(val reason: E, val change: (S) -> S = { it }) : Decision<S, K, R, E>

    class Start<S, K, R, E>(
        val kind: K,
        val key: Any?,
        val accepted: S,
        val interrupted: (current: S, sent: Boolean) -> S,
        val consumes: Hold? = null,
        val run: suspend Running<S>.() -> R,
    ) : Decision<S, K, R, E>

    class Keep<S, K, R, E>(
        val kind: K,
        val accepted: (Hold) -> S,
        val result: (Hold) -> R,
        val consumes: Hold? = null,
    ) : Decision<S, K, R, E>
}

class Running<S> internal constructor(private val coordinator: Coordinator<S, *, *>, internal val marker: Any) {
    @kotlin.concurrent.Volatile
    internal var sent = false

    fun markSent() {
        sent = true
    }

    fun settle(next: (S) -> S): Boolean = coordinator.settle(marker, next)

    // 最後の反映は finish で行う。反映と保持の解除を同じ同期区間で行うので、反映された状態を見て始めた
    // 次の操作が、終わったはずのこの操作と競合しない。
    fun finish(next: (S) -> S): Boolean = coordinator.finish(marker, next)
}
