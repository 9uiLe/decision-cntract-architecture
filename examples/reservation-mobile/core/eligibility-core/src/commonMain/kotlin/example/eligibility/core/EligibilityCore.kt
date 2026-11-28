package example.eligibility.core

import example.kernel.Clock
import example.kernel.EpochMillis
import example.kernel.ParticipantId
import example.kernel.observeWithTimeout
import dca.foundation.Admission
import dca.foundation.ConflictPolicy
import dca.foundation.Coordinator
import dca.foundation.Decision
import dca.foundation.Interruption
import dca.foundation.Refusal
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.StateFlow
import kotlin.time.Duration

// 資格の有無・期限・確認の進行は、(参加者, 資格の種別) ごとにここだけが持つ。
// 期限の判定は status と verify の二か所に限り、利用する Core には複製させない。
class EligibilityCore internal constructor(
    private val port: EligibilityPort,
    private val clock: Clock,
    private val scope: CoroutineScope,
    private val operationTimeout: Duration,
) : EligibilityAuthority {
    private val coordinator = Coordinator<Map<EligibilityKey, Entry>, Operation, EligibilityRequestRejection>(
        emptyMap(),
        scope,
        ::policyOf,
        ::interruptionOf,
    )

    // 期限切れの判定は公開する時点の時刻で行う。そのため記録そのものではなく、記録から作った状態を公開する。
    override val snapshot: StateFlow<EligibilitySnapshot> =
        coordinator.project { entries -> EligibilitySnapshot(entries.mapValues { it.value.toStatus() }) }

    override fun status(participant: ParticipantId, kind: QualificationKind): EligibilityStatus =
        coordinator.state.value[EligibilityKey(participant, kind)].toStatus()

    override fun request(participant: ParticipantId, kind: QualificationKind): EligibilityRequestAcceptance {
        val key = EligibilityKey(participant, kind)
        val admission = coordinator.transact { entries ->
            if (entries[key] is Entry.Checking) return@transact Decision.Reject(EligibilityRequestRejection.Busy)
            Decision.Start(
                kind = Operation.Check,
                key = key,
                accepted = entries + (key to Entry.Checking),
                interrupted = { now, _ -> now.settled(key, QualificationObservation.Unavailable) },
            ) {
                val observation = observe(QualificationObservation.Unavailable) { port.fetch(participant, kind) }
                settle { it.settled(key, observation) }
            }
        }
        return when (admission) {
            is Admission.Accepted, is Admission.Joined, is Admission.Queued -> EligibilityRequestAcceptance.Accepted
            is Admission.Rejected -> EligibilityRequestAcceptance.Rejected(admission.reason)
            is Admission.Refused -> EligibilityRequestAcceptance.Rejected(
                when (admission.reason) {
                    Refusal.Busy, Refusal.Stale -> EligibilityRequestRejection.Busy
                    Refusal.ScopeEnded -> EligibilityRequestRejection.ScopeEnded
                },
            )
        }
    }

    override suspend fun verify(certificates: List<EligibilityCertificate>): Reverification {
        val keys = certificates.map { EligibilityKey(it.participant, it.kind) }
        if (keys.toSet().size != keys.size) return Reverification.Failed(ReverificationFailure.TargetMismatch)
        val previous = coordinator.state.value.let { entries -> keys.map(entries::get) }
        val observations = keys.map { key -> observe(QualificationObservation.Unavailable) { port.fetch(key.participant, key.kind) } }
        val decidedAt = clock.now()
        coordinator.update { entries ->
            val replaced = keys.withIndex().filter { (index, key) ->
                val before = previous[index]
                entries[key] === before && before !is Entry.Checking
            }
            if (replaced.isEmpty()) return@update entries to Unit
            entries + replaced.map { (index, key) -> key to Entry.Settled(outcomeOf(key, observations[index], decidedAt)) } to Unit
        }
        val refreshed = mutableListOf<EligibilityCertificate>()
        for ((index, certificate) in certificates.withIndex()) {
            if (decidedAt >= certificate.expiresAt) return Reverification.Failed(ReverificationFailure.Expired)
            when (val observation = observations[index]) {
                is QualificationObservation.Held -> {
                    if (decidedAt >= observation.expiresAt) return Reverification.Failed(ReverificationFailure.Expired)
                    refreshed += EligibilityCertificate(certificate.participant, certificate.kind, decidedAt, observation.expiresAt)
                }
                QualificationObservation.NotHeld -> return Reverification.Failed(ReverificationFailure.NotHeld)
                QualificationObservation.Unavailable -> return Reverification.Failed(ReverificationFailure.Unconfirmed)
            }
        }
        return Reverification.Verified(refreshed)
    }

    private fun Map<EligibilityKey, Entry>.settled(key: EligibilityKey, observation: QualificationObservation) =
        this + (key to Entry.Settled(outcomeOf(key, observation)))

    private fun outcomeOf(
        key: EligibilityKey,
        observation: QualificationObservation,
        checkedAt: EpochMillis = clock.now(),
    ): EligibilityOutcome =
        when (observation) {
            is QualificationObservation.Held ->
                if (checkedAt < observation.expiresAt) {
                    EligibilityOutcome.Eligible(EligibilityCertificate(key.participant, key.kind, checkedAt, observation.expiresAt))
                } else {
                    EligibilityOutcome.Expired
                }
            QualificationObservation.NotHeld -> EligibilityOutcome.NotHeld
            QualificationObservation.Unavailable -> EligibilityOutcome.Unknown
        }

    // 資格の有効性は now < expiresAt。期限ちょうどから無効。
    private fun isCurrent(expiresAt: EpochMillis): Boolean = clock.now() < expiresAt

    private fun Entry?.toStatus(): EligibilityStatus = when (this) {
        null -> EligibilityStatus.NotChecked
        is Entry.Checking -> EligibilityStatus.Checking
        is Entry.Settled -> EligibilityStatus.Settled(
            if (outcome is EligibilityOutcome.Eligible && !isCurrent(outcome.certificate.expiresAt)) {
                EligibilityOutcome.Expired
            } else {
                outcome
            },
        )
    }

    private suspend fun <T> observe(unconfirmed: T, call: suspend () -> T): T =
        observeWithTimeout(operationTimeout, unconfirmed, call)

    // 参加者と資格の種別の組ごとに独立して確認する。同じ組の重複は受付の判断が Busy として断る。
    private fun policyOf(held: Operation, incoming: Operation): ConflictPolicy = when (held) {
        Operation.Check -> when (incoming) {
            Operation.Check -> ConflictPolicy.Both
        }
    }

    private fun interruptionOf(operation: Operation): Interruption = when (operation) {
        Operation.Check -> Interruption.Release
    }

    private enum class Operation { Check }

    private sealed interface Entry {
        data object Checking : Entry
        class Settled(val outcome: EligibilityOutcome) : Entry
    }
}

fun createEligibilityCore(
    port: EligibilityPort,
    clock: Clock,
    scope: CoroutineScope,
    operationTimeout: Duration,
): EligibilityCore = EligibilityCore(port, clock, scope, operationTimeout)
