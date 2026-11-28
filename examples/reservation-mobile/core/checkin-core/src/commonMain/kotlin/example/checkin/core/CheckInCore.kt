package example.checkin.core

import example.kernel.Clock
import example.kernel.EpochMillis
import example.kernel.observeWithTimeout
import example.reservation.core.AdmissionLookup
import example.reservation.core.AdmissionSource
import example.reservation.core.ReservationAdmissionProof
import dca.foundation.Admission
import dca.foundation.ConflictPolicy
import dca.foundation.Coordinator
import dca.foundation.Decision
import dca.foundation.Interruption
import dca.foundation.Refusal
import dca.foundation.Running
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.StateFlow
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration

private const val OPENS_BEFORE_START_MILLIS = 30L * 60 * 1000
private const val CLOSES_AFTER_START_MILLIS = 15L * 60 * 1000

// 受付時間と受付済みの状態は、ここだけが判断する。予約が現在も有効かは予約 Core の確認結果に従い、
// 結果は理由を保ったまま受付の拒否として画面へ渡す。参加者ごとに独立して進行し、受付の記録は参加者単位で一件。
class CheckInCore internal constructor(
    private val source: AdmissionSource,
    private val port: CheckInPort,
    private val clock: Clock,
    private val newAttemptId: () -> CheckInAttemptId,
    private val scope: CoroutineScope,
    private val operationTimeout: Duration,
) {
    private val coordinator = Coordinator<Map<CheckInKey, ParticipantCheckIn>, Operation, CheckInRejection>(
        emptyMap(),
        scope,
        ::policyOf,
        ::interruptionOf,
    )

    val snapshot: StateFlow<CheckInSnapshot> = coordinator.project(::CheckInSnapshot)

    fun checkIn(admission: ReservationAdmissionProof): CheckInAcceptance {
        val key = CheckInKey(admission.reservation, admission.participant)
        return begin(key, admission) { current ->
            when (current) {
                null, is ParticipantCheckIn.NotAdmitted -> null
                is ParticipantCheckIn.Processing -> CheckInRejection.Busy
                ParticipantCheckIn.CheckedIn -> CheckInRejection.AlreadyCheckedIn
                is ParticipantCheckIn.Unknown, is ParticipantCheckIn.NotCreated -> CheckInRejection.Unresolved
            }
        }
    }

    fun retry(capability: RetryCheckInCapability): CheckInAcceptance {
        val admission = capability.admission
        val key = CheckInKey(admission.reservation, admission.participant)
        return begin(key, admission) { current ->
            when (current) {
                is ParticipantCheckIn.NotCreated -> if (current.retry === capability) null else CheckInRejection.Stale
                is ParticipantCheckIn.Processing -> CheckInRejection.Busy
                null, ParticipantCheckIn.CheckedIn, is ParticipantCheckIn.Unknown, is ParticipantCheckIn.NotAdmitted ->
                    CheckInRejection.Stale
            }
        }
    }

    // 結果不明の間は元の試行を照会する。新しい受付は作らず、受付時間が過ぎた後も続けられる。
    fun checkStatus(capability: LookUpCheckInCapability): CheckInAcceptance {
        val admission = capability.admission
        val key = CheckInKey(admission.reservation, admission.participant)
        return transact { entries ->
            val current = entries[key]
            if (current !is ParticipantCheckIn.Unknown || current.check !== capability) {
                val duplicate = current is ParticipantCheckIn.Processing
                return@transact Decision.Reject(if (duplicate) CheckInRejection.Busy else CheckInRejection.Stale)
            }
            Decision.Start(
                kind = Operation.CheckStatus,
                key = key,
                accepted = entries + (key to ParticipantCheckIn.Processing(ProcessingStage.LookingUp)),
                interrupted = { now, _ -> now + (key to current) },
            ) {
                val next = when (observe(CheckInLookupObservation.Failed) { port.lookup(capability.attempt) }) {
                    CheckInLookupObservation.Found -> ParticipantCheckIn.CheckedIn
                    CheckInLookupObservation.NotCreated -> ParticipantCheckIn.NotCreated(RetryCheckInCapability.issue(admission))
                    CheckInLookupObservation.NotFound, CheckInLookupObservation.Failed ->
                        ParticipantCheckIn.Unknown(LookUpCheckInCapability(capability.attempt, admission))
                }
                finish { it + (key to next) }
            }
        }
    }

    private fun begin(
        key: CheckInKey,
        admission: ReservationAdmissionProof,
        precondition: (ParticipantCheckIn?) -> CheckInRejection?,
    ): CheckInAcceptance = transact { entries ->
        val current = entries[key]
        precondition(current)?.let { return@transact Decision.Reject(it) }
        when (windowAt(admission.start)) {
            Window.NotYetOpen -> return@transact Decision.Reject(CheckInRejection.NotYetOpen)
            Window.Closed -> return@transact Decision.Reject(CheckInRejection.Closed)
            Window.Open -> Unit
        }
        var sent: LookUpCheckInCapability? = null
        Decision.Start(
            kind = Operation.CheckIn,
            key = key,
            accepted = entries + (key to ParticipantCheckIn.Processing(ProcessingStage.ConfirmingReservation)),
            interrupted = { now, _ ->
                val next = sent?.let { ParticipantCheckIn.Unknown(it) }
                    ?: (current as? ParticipantCheckIn.NotCreated)
                    ?: ParticipantCheckIn.NotAdmitted(Denial.ReservationUnconfirmed, admission)
                now + (key to next)
            },
        ) {
            proceed(key, admission) {
                markSent()
                sent = it
            }
        }
    }

    private fun transact(
        decide: (Map<CheckInKey, ParticipantCheckIn>) -> Decision<Map<CheckInKey, ParticipantCheckIn>, Operation, Unit, CheckInRejection>,
    ): CheckInAcceptance = when (val admission = coordinator.transact(decide)) {
        is Admission.Accepted, is Admission.Joined, is Admission.Queued -> CheckInAcceptance.Accepted
        is Admission.Rejected -> CheckInAcceptance.Rejected(admission.reason)
        is Admission.Refused -> CheckInAcceptance.Rejected(
            when (admission.reason) {
                Refusal.Busy -> CheckInRejection.Busy
                Refusal.ScopeEnded -> CheckInRejection.ScopeEnded
                Refusal.Stale -> CheckInRejection.Stale
            },
        )
    }

    // 照会中に受付時間が終わる場合があるため、受付作成前に時刻を確認し直す。
    private suspend fun Running<Map<CheckInKey, ParticipantCheckIn>>.proceed(
        key: CheckInKey,
        requested: ReservationAdmissionProof,
        onSending: (LookUpCheckInCapability) -> Unit,
    ) {
        val askedAt = clock.now()
        val lookup = try {
            source.admission(key.reservation, key.participant)
        } catch (e: CancellationException) {
            currentCoroutineContext().ensureActive()
            AdmissionLookup.Unconfirmed
        } catch (@Suppress("TooGenericExceptionCaught") e: Exception) {
            AdmissionLookup.Unconfirmed
        }
        currentCoroutineContext().ensureActive()
        val answeredAt = clock.now()
        val current = when (lookup) {
            is AdmissionLookup.Valid -> lookup.admission
            is AdmissionLookup.Unavailable ->
                return deny(key, requested, Denial.ReservationUnavailable(lookup.reason))
            AdmissionLookup.Unconfirmed -> return deny(key, requested, Denial.ReservationUnconfirmed)
        }
        val admission = current.record
        if (!admission.isFor(key, requested)) return deny(key, requested, Denial.WrongTarget)
        if (current.observedAt < askedAt || current.observedAt > answeredAt) {
            return deny(key, requested, Denial.ReservationUnconfirmed)
        }
        when (windowAt(admission.start)) {
            Window.NotYetOpen -> return deny(key, admission, Denial.NotYetOpen)
            Window.Closed -> return deny(key, admission, Denial.Closed)
            Window.Open -> Unit
        }
        if (!settle { it + (key to ParticipantCheckIn.Processing(ProcessingStage.Recording)) }) return
        val attempt = newAttemptId()
        val lookUpCapability = LookUpCheckInCapability(attempt, admission)
        val next: ParticipantCheckIn = when (
            observe(CheckInCreateObservation.NoResponse) {
                currentCoroutineContext().ensureActive()
                onSending(lookUpCapability)
                port.create(attempt, key.reservation, key.participant)
            }
        ) {
            CheckInCreateObservation.Recorded, CheckInCreateObservation.AlreadyRecorded -> ParticipantCheckIn.CheckedIn
            CheckInCreateObservation.NotCreated -> ParticipantCheckIn.NotCreated(RetryCheckInCapability.issue(admission))
            CheckInCreateObservation.NoResponse -> ParticipantCheckIn.Unknown(lookUpCapability)
        }
        finish { it + (key to next) }
    }

    private fun ReservationAdmissionProof.isFor(key: CheckInKey, requested: ReservationAdmissionProof): Boolean =
        reservation == key.reservation && participant == key.participant && session == requested.session

    private fun Running<Map<CheckInKey, ParticipantCheckIn>>.deny(key: CheckInKey, admission: ReservationAdmissionProof, denial: Denial) {
        finish { it + (key to ParticipantCheckIn.NotAdmitted(denial, admission)) }
    }

    // 受付開始は含み、受付終了は含まない。
    private fun windowAt(start: EpochMillis): Window {
        val now = clock.now().value
        return when {
            now < start.value - OPENS_BEFORE_START_MILLIS -> Window.NotYetOpen
            now >= start.value + CLOSES_AFTER_START_MILLIS -> Window.Closed
            else -> Window.Open
        }
    }

    private enum class Window { NotYetOpen, Open, Closed }

    private suspend fun <T> observe(unconfirmed: T, call: suspend () -> T): T =
        observeWithTimeout(operationTimeout, unconfirmed, call)

    // 予約と参加者の組ごとに独立して進める。同じ組の重複は受付の判断が Busy として断る。
    private fun policyOf(held: Operation, incoming: Operation): ConflictPolicy = when (held) {
        Operation.CheckIn, Operation.CheckStatus -> when (incoming) {
            Operation.CheckIn, Operation.CheckStatus -> ConflictPolicy.Both
        }
    }

    private fun interruptionOf(operation: Operation): Interruption = when (operation) {
        Operation.CheckIn -> Interruption.KeepUnknown
        Operation.CheckStatus -> Interruption.Release
    }

    private enum class Operation { CheckIn, CheckStatus }
}

fun createCheckInCore(
    source: AdmissionSource,
    port: CheckInPort,
    clock: Clock,
    scope: CoroutineScope,
    newAttemptId: () -> CheckInAttemptId,
    operationTimeout: Duration,
): CheckInCore = CheckInCore(source, port, clock, newAttemptId, scope, operationTimeout)
