package dca.foundation

import kotlinx.coroutines.Deferred

enum class ConflictPolicy { RejectNew, PreferNew, Both, Join, Enqueue }

enum class Interruption { Release, KeepUnknown, RunToCompletion }

enum class Refusal { Busy, ScopeEnded, Stale }

sealed interface Completion<out R> {
    data class Done<R>(val value: R) : Completion<R>
    data object Interrupted : Completion<Nothing>
    data class Refused(val reason: Refusal) : Completion<Nothing>
}

sealed interface Admission<out R> {
    data class Accepted<R>(val completion: Deferred<Completion<R>>) : Admission<R>
    data class Joined<R>(val completion: Deferred<Completion<R>>) : Admission<R>
    data class Queued<R>(val completion: Deferred<Completion<R>>) : Admission<R>
    data class Refused(val reason: Refusal) : Admission<Nothing>
}

class Hold internal constructor() {
    @kotlin.concurrent.Volatile
    internal var revoked = false
}

sealed interface Decision<S, K, R> {
    class Refuse<S, K, R>(val reason: Refusal) : Decision<S, K, R>

    class Start<S, K, R>(
        val kind: K,
        val key: Any?,
        val accepted: S,
        val interrupted: (current: S, sent: Boolean) -> S,
        val consumes: Hold? = null,
        val run: suspend Running<S>.() -> R,
    ) : Decision<S, K, R>

    class Keep<S, K, R>(
        val kind: K,
        val accepted: (Hold) -> S,
        val result: (Hold) -> R,
    ) : Decision<S, K, R>
}

class Running<S> internal constructor(private val coordinator: Coordinator<S, *>, internal val marker: Any) {
    @kotlin.concurrent.Volatile
    internal var sent = false

    fun markSent() {
        sent = true
    }

    fun settle(next: (S) -> S): Boolean = coordinator.settle(marker, next)
}
