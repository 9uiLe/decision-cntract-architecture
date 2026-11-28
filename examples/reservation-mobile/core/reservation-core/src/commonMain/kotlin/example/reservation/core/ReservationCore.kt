package example.reservation.core

import example.eligibility.core.EligibilityAuthority
import example.eligibility.core.EligibilityProof
import example.eligibility.core.EligibilityOutcome
import example.eligibility.core.EligibilityRequestAcceptance
import example.eligibility.core.EligibilityRequestRejection
import example.eligibility.core.EligibilityStatus
import example.eligibility.core.QualificationKind
import example.eligibility.core.Reverification
import example.eligibility.core.ReverificationFailure
import example.kernel.Clock
import example.kernel.EpochMillis
import example.kernel.ParticipantId
import example.kernel.SessionId
import example.kernel.frozen
import example.kernel.observeWithTimeout
import dca.foundation.Admission
import dca.foundation.ConflictPolicy
import dca.foundation.Coordinator
import dca.foundation.Decision
import dca.foundation.Interruption
import dca.foundation.Refusal
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.StateFlow
import kotlin.time.Duration

private const val CANCELLATION_WINDOW_MILLIS = 24L * 60 * 60 * 1000

// 外部要求は呼び出し元ではなく scope（Application の寿命）で実行する。画面や ViewModel が破棄されても
// 要求を途中で捨てず、結果は snapshot にだけ反映する。状態は Coordinator からだけ変え、操作の受付は
// その同期区間で状態を進める短い処理にとどめ、Port の呼び出しは区間の外で行う。
class ReservationCore internal constructor(
    private val catalog: Catalog,
    private val port: ReservationPort,
    private val eligibility: EligibilityAuthority,
    private val clock: Clock,
    private val newRequestId: () -> RequestId,
    private val scope: CoroutineScope,
    private val operationTimeout: Duration,
) : AdmissionSource {
    private var lastOperation = 0L
    private val coordinator = Coordinator<CoreSnapshot, Operation, Rejection>(
        CoreSnapshot(
            draft = Draft(workshop = null, participants = emptyList(), confirmation = Confirmation.Unconfirmed),
            request = null,
            reservations = emptyList(),
        ),
        scope,
        ::policyOf,
        ::interruptionOf,
    )

    val snapshot: StateFlow<CoreSnapshot> = coordinator.state

    fun selectWorkshop(session: SessionId): Acceptance = coordinator.update { current ->
        val workshop = catalog.workshops.firstOrNull { it.id == session }
            ?: return@update current to Acceptance.Rejected(Rejection.UnknownWorkshop)
        if (current.draft.workshop?.id == session) return@update current to Acceptance.Accepted
        current.copy(
            draft = Draft(workshop, emptyList(), Confirmation.Unconfirmed),
            request = current.request.withoutFinishedResult(),
        ) to Acceptance.Accepted
    }

    fun toggleParticipant(participant: ParticipantId): Acceptance = coordinator.update { current ->
        val workshop = current.draft.workshop
            ?: return@update current to Acceptance.Rejected(Rejection.UnknownWorkshop)
        if (catalog.participants.none { it.id == participant }) {
            return@update current to Acceptance.Rejected(Rejection.UnknownParticipant)
        }
        val toggled = if (participant in current.draft.participants) {
            current.draft.participants - participant
        } else {
            current.draft.participants + participant
        }
        current.copy(
            draft = Draft(workshop, toggled.frozen(), Confirmation.Unconfirmed),
            request = current.request.withoutFinishedResult(),
        ) to Acceptance.Accepted
    }

    // 現在の参加者と必要資格に対応する確認を、資格 Core へ求める。予約の作成は開始しない。
    fun requestEligibility(): Acceptance {
        if (!scope.isActive) return Acceptance.Rejected(Rejection.ScopeEnded)
        val draft = coordinator.state.value.draft
        val workshop = draft.workshop ?: return Acceptance.Rejected(Rejection.UnknownWorkshop)
        val kind = when (val requirement = workshop.requirement) {
            NewBookingRequirement.NotRequired -> return Acceptance.Rejected(Rejection.QualificationNotRequired)
            is NewBookingRequirement.Required -> requirement.kind
        }
        if (draft.participants.isEmpty()) return Acceptance.Rejected(Rejection.NoParticipants)
        val participants = draft.participants.filterNot { readinessOf(eligibility.status(it, kind), it, kind) is Readiness.Ready }
        if (participants.isEmpty()) return Acceptance.Accepted
        val received = participants.count { participant ->
            when (val result = eligibility.request(participant, kind)) {
                EligibilityRequestAcceptance.Accepted -> true
                is EligibilityRequestAcceptance.Rejected -> result.reason == EligibilityRequestRejection.Busy
            }
        }
        return if (received == 0) Acceptance.Rejected(Rejection.ScopeEnded) else Acceptance.Accepted
    }

    fun confirmWithoutQualification(): ConfirmOutcome = coordinator.update { current ->
        val workshop = current.draft.workshop ?: return@update current to ConfirmOutcome.NoWorkshop
        when (workshop.requirement) {
            is NewBookingRequirement.Required -> return@update current to ConfirmOutcome.QualificationRequired
            NewBookingRequirement.NotRequired -> Unit
        }
        if (current.draft.participants.isEmpty()) return@update current to ConfirmOutcome.EmptyParticipants
        commit(current, ConfirmedDraftProof.Open.issue(workshop, current.draft.participants))
    }

    fun confirmQualified(): ConfirmOutcome = coordinator.update { current ->
        val workshop = current.draft.workshop ?: return@update current to ConfirmOutcome.NoWorkshop
        val kind = when (val requirement = workshop.requirement) {
            NewBookingRequirement.NotRequired -> return@update current to ConfirmOutcome.QualificationNotRequired
            is NewBookingRequirement.Required -> requirement.kind
        }
        val participants = current.draft.participants
        if (participants.isEmpty()) return@update current to ConfirmOutcome.EmptyParticipants
        val readiness = participants.map { it to readinessOf(eligibility.status(it, kind), it, kind) }
        val notReady = readiness.filter { it.second is Readiness.NotReady }.map { it.first }
        if (notReady.isNotEmpty()) return@update current to ConfirmOutcome.EligibilityNotMet(notReady)
        val proofs = readiness.map { (it.second as Readiness.Ready).proof }
        commit(current, ConfirmedDraftProof.Qualified.issue(workshop, participants, kind, proofs))
    }

    private fun commit(current: CoreSnapshot, confirmed: ConfirmedDraftProof): Pair<CoreSnapshot, ConfirmOutcome> =
        current.copy(draft = current.draft.copy(confirmation = Confirmation.Confirmed(confirmed))) to
            ConfirmOutcome.Confirmed(confirmed)

    fun submit(confirmed: ConfirmedDraftProof): Acceptance = transact { current ->
        val confirmation = current.draft.confirmation
        if (confirmation !is Confirmation.Confirmed || confirmation.draft !== confirmed) {
            return@transact Decision.Reject(current.rejectionForUnmatched(confirmed))
        }
        if (current.request.blocksNewCreate()) return@transact Decision.Reject(Rejection.Busy)
        if (isRegistrationClosed(confirmed.workshop)) {
            return@transact Decision.Reject(Rejection.RegistrationClosed) {
                it.copy(request = it.request.withClosedResult(confirmed))
            }
        }
        val creating = ActiveRequest.Creating(nextOperation(), newRequestId(), confirmed, trigger = confirmed)
        val next = current.copy(
            draft = current.draft.copy(confirmation = Confirmation.Unconfirmed),
            request = creating,
        )
        create(creating, next)
    }

    fun checkStatus(capability: LookUpReservationCapability): Acceptance = transact { current ->
        val request = current.request
        if (request !is ActiveRequest.Unknown || request.check !== capability) {
            return@transact Decision.Reject(current.rejectionForUnmatched(capability))
        }
        val checking = ActiveRequest.CheckingStatus(nextOperation(), capability)
        Decision.Start(
            kind = Operation.CheckStatus,
            key = null,
            accepted = current.copy(request = checking),
            interrupted = { now, _ -> now.copy(request = request) },
        ) {
            val observation = observe(LookupObservation.Failed) { port.lookup(capability.request) }
            finish { it.afterLookup(checking, observation) }
        }
    }

    fun retry(capability: RetryReservationCapability): Acceptance = transact { current ->
        val request = current.request
        if (request !is ActiveRequest.NotCreated || request.retry !== capability) {
            return@transact Decision.Reject(current.rejectionForUnmatched(capability))
        }
        if (isRegistrationClosed(capability.draft.workshop)) return@transact Decision.Reject(Rejection.RegistrationClosed)
        val creating = ActiveRequest.Creating(nextOperation(), newRequestId(), capability.draft, trigger = capability, resting = request)
        create(creating, current.copy(request = creating))
    }

    fun cancel(capability: CancelReservationCapability): Acceptance = transact { current ->
        val record = current.reservations
            .filterIsInstance<ReservationRecord.Reserved>()
            .firstOrNull { it.cancel === capability }
            ?: return@transact Decision.Reject(current.rejectionForUnmatched(capability))
        if (current.request.blocksCancel()) return@transact Decision.Reject(Rejection.Busy)
        if (isCancellationClosed(record.booking.workshop)) return@transact Decision.Reject(Rejection.CancellationClosed)
        val cancelling = ActiveRequest.Cancelling(nextOperation(), record, capability, resting = current.request)
        Decision.Start(
            kind = Operation.Cancel,
            key = null,
            accepted = current.copy(request = cancelling),
            interrupted = { now, sent ->
                if (sent) now.afterCancel(cancelling, CancelObservation.NoResponse) else now.copy(request = cancelling.resting)
            },
        ) {
            val observation = observe(CancelObservation.NoResponse) {
                currentCoroutineContext().ensureActive()
                markSent()
                port.cancel(cancelling.reservation)
            }
            finish { it.afterCancel(cancelling, observation) }
        }
    }

    // 成立が確認された予約に含まれる参加者だけを有効とする。取消の応答が失われた場合も判断できるよう、
    // 記録だけでなくサービスの現在の状態を照会して確かめる。結果不明の予約は記録が無く、有効にならない。
    override suspend fun admission(reservation: ReservationId, participant: ParticipantId): AdmissionLookup {
        val record = coordinator.state.value.reservations.firstOrNull { it.reservation == reservation }
        val reserved = when (record) {
            null -> return AdmissionLookup.Unavailable(AdmissionUnavailableReason.NotReserved)
            is ReservationRecord.Cancelled -> return AdmissionLookup.Unavailable(AdmissionUnavailableReason.Cancelled)
            is ReservationRecord.Reserved -> record
        }
        val admission = reserved.admissions.firstOrNull { it.participant == participant }
            ?: return AdmissionLookup.Unavailable(AdmissionUnavailableReason.NotIncluded)
        return when (observe(UsageObservation.Failed) { port.usage(reservation) }) {
            UsageObservation.Active -> recheckedAdmission(admission)
            UsageObservation.Cancelled -> AdmissionLookup.Unavailable(AdmissionUnavailableReason.Cancelled)
            UsageObservation.NotFound -> AdmissionLookup.Unavailable(AdmissionUnavailableReason.NotReserved)
            UsageObservation.Failed -> AdmissionLookup.Unconfirmed
        }
    }

    private fun recheckedAdmission(admission: ReservationAdmissionProof): AdmissionLookup {
        val reservation = admission.reservation
        val observedAt = clock.now()
        return coordinator.update { current ->
            current to when (current.reservations.firstOrNull { it.reservation == reservation }) {
                null -> AdmissionLookup.Unavailable(AdmissionUnavailableReason.NotReserved)
                is ReservationRecord.Cancelled -> AdmissionLookup.Unavailable(AdmissionUnavailableReason.Cancelled)
                is ReservationRecord.Reserved -> {
                    val cancelling = current.request as? ActiveRequest.Cancelling
                    if (cancelling?.reservation == reservation) {
                        AdmissionLookup.Unconfirmed
                    } else {
                        AdmissionLookup.Valid(CurrentAdmissionProof(admission, observedAt))
                    }
                }
            }
        }
    }

    private fun transact(decide: (CoreSnapshot) -> Decision<CoreSnapshot, Operation, Unit, Rejection>): Acceptance =
        when (val admission = coordinator.transact(decide)) {
            is Admission.Accepted, is Admission.Joined, is Admission.Queued -> Acceptance.Accepted
            is Admission.Rejected -> Acceptance.Rejected(admission.reason)
            is Admission.Refused -> Acceptance.Rejected(
                when (admission.reason) {
                    Refusal.Busy -> Rejection.Busy
                    Refusal.ScopeEnded -> Rejection.ScopeEnded
                    Refusal.Stale -> Rejection.Stale
                },
            )
        }

    // 新規作成を許す判断は、送信と再試行のどちらもここを通る。処理中の操作を確保した後で、資格を全員分まとめて
    // 再確認し、戻ってから受付終了を取り直す。許されなかったときは作成要求を送らない。
    private fun create(request: ActiveRequest.Creating, accepted: CoreSnapshot): Decision<CoreSnapshot, Operation, Unit, Rejection> =
        Decision.Start(
            kind = Operation.Create,
            key = null,
            accepted = accepted,
            interrupted = { now, sent ->
                when {
                    sent -> now.afterCreate(request, CreateObservation.NoResponse)
                    request.resting != null -> now.copy(request = request.resting)
                    else -> now.afterCreate(request, CreateObservation.NotCreated)
                }
            },
        ) {
            when (val permission = permitCreate(request.draft)) {
                is CreatePermission.Denied -> finish { it.copy(request = request.deniedBy(permission.denial)) }
                CreatePermission.Granted -> {
                    val observation = observe(CreateObservation.NoResponse) {
                        currentCoroutineContext().ensureActive()
                        markSent()
                        port.create(request.request, request.draft.workshop.id, request.draft.participants)
                    }
                    finish { it.afterCreate(request, observation) }
                }
            }
        }

    private suspend fun permitCreate(draft: ConfirmedDraftProof): CreatePermission {
        val proofs = draft.proofs
        var checkedAt: EpochMillis? = null
        if (proofs.isNotEmpty()) {
            val startedAt = clock.now()
            when (val verification = eligibility.verify(proofs)) {
                is Reverification.Verified -> {
                    val finishedAt = clock.now()
                    if (!verification.proofs.coverExactly(draft)) {
                        return CreatePermission.Denied(CreateDenial.EligibilityLost(ReverificationFailure.TargetMismatch))
                    }
                    checkedAt = verification.proofs.commonCheckedAt(startedAt, finishedAt)
                        ?: return CreatePermission.Denied(CreateDenial.EligibilityLost(ReverificationFailure.Unconfirmed))
                }
                is Reverification.Failed ->
                    return CreatePermission.Denied(CreateDenial.EligibilityLost(verification.reason))
            }
        }
        val closedAtCheck = checkedAt?.let { it >= draft.workshop.start } ?: false
        return if (closedAtCheck || isRegistrationClosed(draft.workshop)) {
            CreatePermission.Denied(CreateDenial.RegistrationClosed)
        } else {
            CreatePermission.Granted
        }
    }

    // 今回の再確認で得た資格の Proof だけを使う。全員の判定時刻が一つに揃い、再確認の呼び出し区間に入らない値
    // （過去の Proof の再生や、別の判定の混在）は、資格を確認できなかったものとして扱う。
    private fun List<EligibilityProof>.commonCheckedAt(startedAt: EpochMillis, finishedAt: EpochMillis): EpochMillis? {
        val checkedAt = map { it.checkedAt }.distinct().singleOrNull() ?: return null
        return checkedAt.takeIf { it >= startedAt && it <= finishedAt }
    }

    // 再確認で返った資格の Proof が、下書きの参加者と必要資格に過不足なく対応することを確かめる。
    private fun List<EligibilityProof>.coverExactly(draft: ConfirmedDraftProof): Boolean {
        val kind = (draft.workshop.requirement as? NewBookingRequirement.Required)?.kind
        return size == draft.participants.size &&
            map { it.participant }.toSet() == draft.participants.toSet() &&
            all { it.kind == kind }
    }

    private fun ActiveRequest.Creating.deniedBy(denial: CreateDenial): ActiveRequest =
        resting?.let { ActiveRequest.NotCreated(it.retry, denial) }
            ?: when (denial) {
                CreateDenial.RegistrationClosed -> ActiveRequest.RegistrationClosed(draft)
                is CreateDenial.EligibilityLost -> ActiveRequest.EligibilityLost(draft, denial.reason)
            }

    private suspend fun <T> observe(unconfirmed: T, call: suspend () -> T): T =
        observeWithTimeout(operationTimeout, unconfirmed, call)

    private fun CoreSnapshot.afterCreate(request: ActiveRequest.Creating, observation: CreateObservation) =
        when (observation) {
            is CreateObservation.Created -> withReserved(observation.reservation, request.draft.booking)
            CreateObservation.Full -> copy(request = ActiveRequest.SoldOut(request.draft))
            CreateObservation.NotCreated -> copy(request = ActiveRequest.NotCreated(RetryReservationCapability.issue(request.draft)))
            CreateObservation.NoResponse ->
                copy(request = ActiveRequest.Unknown(LookUpReservationCapability(request.request, request.draft)))
        }

    private fun CoreSnapshot.afterLookup(request: ActiveRequest.CheckingStatus, observation: LookupObservation) =
        when (observation) {
            is LookupObservation.Found -> withReserved(observation.reservation, request.capability.draft.booking)
            LookupObservation.NotCreated -> copy(request = ActiveRequest.NotCreated(RetryReservationCapability.issue(request.capability.draft)))
            LookupObservation.NotFound, LookupObservation.Failed ->
                copy(request = ActiveRequest.Unknown(LookUpReservationCapability(request.capability.request, request.capability.draft)))
        }

    private fun CoreSnapshot.afterCancel(request: ActiveRequest.Cancelling, observation: CancelObservation) =
        when (observation) {
            CancelObservation.Cancelled -> copy(
                request = request.resting,
                reservations = reservations.replace(request.reservation) {
                    ReservationRecord.Cancelled(request.reservation, request.booking)
                },
            )
            CancelObservation.Declined -> withCancelFailure(request, CancelFailure.Declined)
            CancelObservation.NoResponse -> withCancelFailure(request, CancelFailure.NoResponse)
        }

    private fun CoreSnapshot.withReserved(reservation: ReservationId, booking: Booking) = copy(
        request = null,
        reservations = (
            reservations + ReservationRecord.Reserved(
                reservation, booking, CancelReservationCapability(reservation), null, admissionsFor(reservation, booking),
            )
        ).frozen(),
    )

    private fun admissionsFor(reservation: ReservationId, booking: Booking): List<ReservationAdmissionProof> =
        booking.participants.map { participant ->
            when (val basis = booking.basis) {
                BookedBasis.WithoutQualification ->
                    ReservationAdmissionProof.Open(reservation, participant, booking.workshop.id, booking.workshop.start)
                is BookedBasis.WithQualification ->
                    ReservationAdmissionProof.Qualified(reservation, participant, booking.workshop.id, booking.workshop.start, basis.kind)
            }
        }

    private fun CoreSnapshot.withCancelFailure(request: ActiveRequest.Cancelling, failure: CancelFailure) = copy(
        request = request.resting,
        reservations = reservations.replace(request.reservation) {
            ReservationRecord.Reserved(
                request.reservation, request.booking, CancelReservationCapability(request.reservation), failure, request.record.admissions,
            )
        },
    )

    private fun List<ReservationRecord>.replace(
        reservation: ReservationId,
        replacement: () -> ReservationRecord,
    ): List<ReservationRecord> = map { if (it.reservation == reservation) replacement() else it }.frozen()

    // 実行中の操作と同じ入力が再び届いたものは Busy、現在の状態に対応しないものは Stale として区別する。
    private fun CoreSnapshot.rejectionForUnmatched(trigger: Any): Rejection {
        val duplicate = when (val running = request) {
            is ActiveRequest.Creating -> running.trigger === trigger
            is ActiveRequest.CheckingStatus -> running.capability === trigger
            is ActiveRequest.Cancelling -> running.trigger === trigger || running.resting.holdsCapability(trigger)
            is ActiveRequest.Unknown, is ActiveRequest.NotCreated, is ActiveRequest.SoldOut,
            is ActiveRequest.RegistrationClosed, is ActiveRequest.EligibilityLost, null -> false
        }
        return if (duplicate) Rejection.Busy else Rejection.Stale
    }

    private fun ActiveRequest?.holdsCapability(capability: Any): Boolean = when (this) {
        is ActiveRequest.Unknown -> check === capability
        is ActiveRequest.NotCreated -> retry === capability
        is ActiveRequest.Creating, is ActiveRequest.CheckingStatus, is ActiveRequest.Cancelling,
        is ActiveRequest.SoldOut, is ActiveRequest.RegistrationClosed, is ActiveRequest.EligibilityLost, null -> false
    }

    // 期限で拒否した送信は、対象の下書きに結び付けて結果を残す。未成立の再試行の Capability は失わせない。
    private fun ActiveRequest?.withClosedResult(draft: ConfirmedDraftProof): ActiveRequest? = when (this) {
        null, is ActiveRequest.SoldOut, is ActiveRequest.RegistrationClosed, is ActiveRequest.EligibilityLost ->
            ActiveRequest.RegistrationClosed(draft)
        is ActiveRequest.NotCreated, is ActiveRequest.Creating, is ActiveRequest.CheckingStatus,
        is ActiveRequest.Cancelling, is ActiveRequest.Unknown -> this
    }

    private fun ActiveRequest?.blocksNewCreate(): Boolean = when (this) {
        is ActiveRequest.Creating, is ActiveRequest.CheckingStatus, is ActiveRequest.Cancelling,
        is ActiveRequest.Unknown -> true
        is ActiveRequest.NotCreated, is ActiveRequest.SoldOut, is ActiveRequest.RegistrationClosed,
        is ActiveRequest.EligibilityLost, null -> false
    }

    // 外部要求は同時に一つだけ。取消は、実行中の要求がなければ、未解決の結果を保持したまま受け付ける。
    private fun ActiveRequest?.blocksCancel(): Boolean = when (this) {
        is ActiveRequest.Creating, is ActiveRequest.CheckingStatus, is ActiveRequest.Cancelling -> true
        is ActiveRequest.Unknown, is ActiveRequest.NotCreated, is ActiveRequest.SoldOut,
        is ActiveRequest.RegistrationClosed, is ActiveRequest.EligibilityLost, null -> false
    }

    private fun ActiveRequest?.withoutFinishedResult(): ActiveRequest? = when (this) {
        is ActiveRequest.SoldOut, is ActiveRequest.RegistrationClosed, is ActiveRequest.EligibilityLost -> null
        is ActiveRequest.Creating, is ActiveRequest.CheckingStatus, is ActiveRequest.Cancelling,
        is ActiveRequest.Unknown, is ActiveRequest.NotCreated, null -> this
    }

    // 予約へ進めるかの判断。資格の結果が増えたときは、ここで進めてよいかを個別に決める。
    private fun readinessOf(status: EligibilityStatus, participant: ParticipantId, kind: QualificationKind): Readiness =
        when (status) {
            EligibilityStatus.NotChecked, EligibilityStatus.Checking -> Readiness.NotReady
            is EligibilityStatus.Settled -> readinessOfOutcome(status.outcome, participant, kind)
        }

    // 別人や別の種別の確認結果は、参加者と種別が一致しなければ受け取らない。
    private fun readinessOfOutcome(outcome: EligibilityOutcome, participant: ParticipantId, kind: QualificationKind): Readiness =
        when (outcome) {
            is EligibilityOutcome.Eligible ->
                if (outcome.proof.participant == participant && outcome.proof.kind == kind) {
                    Readiness.Ready(outcome.proof)
                } else {
                    Readiness.NotReady
                }
            EligibilityOutcome.NotHeld, EligibilityOutcome.Expired, EligibilityOutcome.Unknown -> Readiness.NotReady
        }

    private fun isRegistrationClosed(workshop: Workshop): Boolean = clock.now() >= workshop.start

    private fun isCancellationClosed(workshop: Workshop): Boolean =
        clock.now().value >= workshop.start.value - CANCELLATION_WINDOW_MILLIS

    private fun nextOperation(): OperationId = OperationId(++lastOperation)

    // 外部要求は Core 全体で同時に一つだけ。業務上の重複（Busy）と古い Capability（Stale）は、受付の判断が先に区別する。
    private fun policyOf(held: Operation, incoming: Operation): ConflictPolicy = when (held) {
        Operation.Create, Operation.CheckStatus, Operation.Cancel -> when (incoming) {
            Operation.Create, Operation.CheckStatus, Operation.Cancel -> ConflictPolicy.RejectNew
        }
    }

    private fun interruptionOf(operation: Operation): Interruption = when (operation) {
        Operation.Create, Operation.Cancel -> Interruption.KeepUnknown
        Operation.CheckStatus -> Interruption.Release
    }

    private enum class Operation { Create, CheckStatus, Cancel }

    private sealed interface Readiness {
        class Ready(val proof: EligibilityProof) : Readiness
        data object NotReady : Readiness
    }

    private sealed interface CreatePermission {
        data object Granted : CreatePermission
        class Denied(val denial: CreateDenial) : CreatePermission
    }
}

fun createReservationCore(
    catalog: Catalog,
    port: ReservationPort,
    eligibility: EligibilityAuthority,
    clock: Clock,
    scope: CoroutineScope,
    newRequestId: () -> RequestId,
    operationTimeout: Duration,
): ReservationCore = ReservationCore(catalog, port, eligibility, clock, newRequestId, scope, operationTimeout)
