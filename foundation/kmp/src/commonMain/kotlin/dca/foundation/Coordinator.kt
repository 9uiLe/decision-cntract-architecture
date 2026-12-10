package dca.foundation

import kotlinx.atomicfu.locks.SynchronizedObject
import kotlinx.atomicfu.locks.synchronized
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// 前提の照合、競合の解決、進行状態の確保を一つの同期区間で行う。Core の状態はこの型からだけ変える。
// Core が個別にロックや atomic な操作を使うと、照合と確保の間に別の操作が入る書き方を許してしまう。
class Coordinator<S, K : Any, E>(
    initial: S,
    private val scope: CoroutineScope,
    private val policyOf: (held: K, incoming: K) -> ConflictPolicy,
    private val interruptionOf: (K) -> Interruption,
) {
    private val lock = SynchronizedObject()
    private val mutableState = MutableStateFlow(initial)
    val state: StateFlow<S> = mutableState.asStateFlow()
    private val entries = mutableListOf<Entry<K>>()

    private class Entry<K>(
        val kind: K,
        val key: Any?,
        val job: Job?,
        val completion: CompletableDeferred<*>?,
        val hold: Hold?,
    )

    private val projections = mutableListOf<(S) -> Unit>()

    // 公開する状態を、状態の変更と同じ同期区間で作り直す。区間の外で作ると、別の変更と順序が入れ替わる。
    fun <V> project(view: (S) -> V): StateFlow<V> = synchronized(lock) {
        val flow = MutableStateFlow(view(mutableState.value))
        projections += { flow.value = view(it) }
        flow.asStateFlow()
    }

    private fun setState(next: S) {
        if (next === mutableState.value) return
        mutableState.value = next
        projections.forEach { it(next) }
    }

    fun isHeld(hold: Hold): Boolean = synchronized(lock) { !hold.revoked && entries.any { it.hold === hold } }

    fun release(hold: Hold, next: (S) -> S): Boolean = synchronized(lock) {
        val entry = entries.firstOrNull { it.hold === hold } ?: return false
        entries.remove(entry)
        setState(next(mutableState.value))
        true
    }

    // 操作を始めずに状態だけを変える。照合と更新を、操作の受理と同じ同期区間で行う。
    fun <R> update(change: (S) -> Pair<S, R>): R = synchronized(lock) {
        val (next, result) = change(mutableState.value)
        setState(next)
        result
    }

    fun <R> transact(decide: (S) -> Decision<S, K, R, E>): Admission<R, E> {
        val superseded = mutableListOf<Entry<K>>()
        var started: Job? = null
        val admission = synchronized(lock) {
            if (!scope.isActive) return Admission.Refused(Refusal.ScopeEnded)
            val decision = decide(mutableState.value)
            if (decision is Decision.Reject) {
                setState(decision.change(mutableState.value))
                return Admission.Rejected(decision.reason)
            }
            val consumed = when (decision) {
                is Decision.Start -> decision.consumes
                is Decision.Keep -> decision.consumes
                is Decision.Reject -> null
            }
            val consumedEntry = consumed?.let { hold ->
                entries.firstOrNull { it.hold === hold && !hold.revoked } ?: return Admission.Refused(Refusal.Stale)
            }
            resolveConflicts(decision, decide, consumedEntry, superseded)?.let { return it }
            when (decision) {
                is Decision.Keep -> keep(decision, consumedEntry, superseded)
                is Decision.Start -> {
                    val (job, accepted) = start(decision, consumedEntry, superseded)
                        ?: return Admission.Refused(Refusal.ScopeEnded)
                    started = job
                    accepted
                }
                is Decision.Reject -> return Admission.Rejected(decision.reason)
            }
        }
        superseded.forEach { it.job?.cancel() }
        started?.start()
        return admission
    }

    private fun <R> resolveConflicts(
        decision: Decision<S, K, R, E>,
        decide: (S) -> Decision<S, K, R, E>,
        consumed: Entry<K>?,
        superseded: MutableList<Entry<K>>,
    ): Admission<R, E>? {
        val kind = when (decision) {
            is Decision.Start -> decision.kind
            is Decision.Keep -> decision.kind
            is Decision.Reject -> return Admission.Rejected(decision.reason)
        }
        val key = (decision as? Decision.Start)?.key
        for (held in entries) {
            if (held === consumed) continue
            when (policyOf(held.kind, kind)) {
                ConflictPolicy.RejectNew -> return Admission.Refused(Refusal.Busy)
                ConflictPolicy.Join -> {
                    @Suppress("UNCHECKED_CAST")
                    val shared = held.completion as? CompletableDeferred<Completion<R, E>>
                    return if (held.kind == kind && held.key == key && shared != null) {
                        Admission.Joined(shared)
                    } else {
                        Admission.Refused(Refusal.Busy)
                    }
                }
                ConflictPolicy.Enqueue -> return enqueue(held, decide)
                ConflictPolicy.PreferNew -> superseded += held
                ConflictPolicy.Both -> Unit
            }
        }
        return null
    }

    // 保持の消費と置き換えは、受理が確定した時点で、新しい操作の登録と同じ同期区間で行う。
    // 競合の判定中に確定すると、Busy や順番待ちで操作が始まらなくても、保持と置き換え対象が失われる。
    private fun registerAccepted(entry: Entry<K>, consumed: Entry<K>?, superseded: List<Entry<K>>) {
        if (consumed != null) entries.remove(consumed)
        superseded.forEach { held ->
            entries.remove(held)
            held.hold?.revoked = true
            @Suppress("UNCHECKED_CAST")
            (held.completion as? CompletableDeferred<Completion<Any?, E>>)?.complete(Completion.Interrupted)
        }
        entries += entry
    }

    private fun <R> keep(
        decision: Decision.Keep<S, K, R, E>,
        consumed: Entry<K>?,
        superseded: List<Entry<K>>,
    ): Admission<R, E> {
        val hold = Hold()
        registerAccepted(Entry(decision.kind, null, null, null, hold), consumed, superseded)
        setState(decision.accepted(hold))
        return Admission.Accepted(CompletableDeferred(Completion.Done(decision.result(hold))))
    }

    private fun <R> start(
        decision: Decision.Start<S, K, R, E>,
        consumed: Entry<K>?,
        superseded: List<Entry<K>>,
    ): Pair<Job, Admission<R, E>>? {
        val completion = CompletableDeferred<Completion<R, E>>()
        val running = Running(this, completion)
        val interruption = interruptionOf(decision.kind)
        var produced: Completion.Done<R>? = null
        val job = scope.launch(start = CoroutineStart.LAZY) {
            val value = if (interruption == Interruption.RunToCompletion) {
                withContext(NonCancellable) { decision.run(running) }
            } else {
                decision.run(running)
            }
            produced = Completion.Done(value)
        }
        if (job.isCancelled) return null
        val entry = Entry(decision.kind, decision.key, job, completion, null)
        registerAccepted(entry, consumed, superseded)
        setState(decision.accepted)
        // 保持を外してから完了を知らせる。先に知らせると、直後の操作が終わった操作と競合する。
        job.invokeOnCompletion {
            synchronized(lock) {
                val stillHeld = entries.remove(entry)
                val done = produced
                if (done != null) {
                    completion.complete(done)
                } else {
                    completion.complete(Completion.Interrupted)
                    if (stillHeld && interruption != Interruption.RunToCompletion) {
                        val sent = interruption == Interruption.KeepUnknown && running.sent
                        setState(decision.interrupted(mutableState.value, sent))
                    }
                }
            }
        }
        return job to Admission.Accepted(completion)
    }

    // 順に実行する操作は、先の操作が終わってから前提を照合し直す。待つ間に前提が古くなるため。
    // 待機のジョブはスコープに属するので、照合し直す前に終わったら ScopeEnded で完了させる。
    // 照合し直した後の待機は取り消せないようにする。取り消せると、受理した操作が完了しても結果が呼び出し元に届かない。
    private fun <R> enqueue(held: Entry<K>, decide: (S) -> Decision<S, K, R, E>): Admission<R, E> {
        val waitFor = held.job ?: return Admission.Refused(Refusal.Busy)
        val completion = CompletableDeferred<Completion<R, E>>()
        scope.launch {
            waitFor.join()
            withContext(NonCancellable) {
                completion.complete(
                    when (val retried = transact(decide)) {
                        is Admission.Refused -> Completion.Refused(retried.reason)
                        is Admission.Rejected -> Completion.Rejected(retried.reason)
                        is Admission.Accepted -> retried.completion.await()
                        is Admission.Joined -> retried.completion.await()
                        is Admission.Queued -> retried.completion.await()
                    },
                )
            }
        }.invokeOnCompletion { cause ->
            if (cause is CancellationException) completion.complete(Completion.Refused(Refusal.ScopeEnded))
        }
        return Admission.Queued(completion)
    }

    internal fun finish(marker: Any, next: (S) -> S): Boolean = synchronized(lock) {
        val entry = entries.firstOrNull { it.completion === marker } ?: return false
        entries.remove(entry)
        setState(next(mutableState.value))
        true
    }

    internal fun settle(marker: Any, next: (S) -> S): Boolean = synchronized(lock) {
        if (entries.none { it.completion === marker }) return false
        setState(next(mutableState.value))
        true
    }
}
