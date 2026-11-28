package example.reservation.ui

import example.kernel.BoundAction
import example.kernel.DecisionResult
import example.reservation.core.Acceptance
import example.reservation.core.RetryReservationCapability
import example.reservation.core.LookUpReservationCapability

// 予約状況カードの操作。投影は Capability だけを保持し、画面の接続点で実行先と束ねて action にする。
// data class の等価性は endpoint と Capability の同一性の両方を含むので、キャッシュのキーに使っても片方の変更を落とさない。
@DecisionResult
@BoundAction
sealed interface RequestAction {
    val endpoint: ReservationViewModel

    fun execute(): Acceptance

    @BoundAction
    data class CheckStatus(override val endpoint: ReservationViewModel, val capability: LookUpReservationCapability) : RequestAction {
        override fun execute(): Acceptance = endpoint.checkStatus(capability)
    }

    @BoundAction
    data class Retry(override val endpoint: ReservationViewModel, val capability: RetryReservationCapability) : RequestAction {
        override fun execute(): Acceptance = endpoint.retry(capability)
    }
}

fun RequestCard.Unknown.boundTo(endpoint: ReservationViewModel): RequestAction.CheckStatus =
    RequestAction.CheckStatus(endpoint, check)

fun RequestCard.NotCreated.boundTo(endpoint: ReservationViewModel): RequestAction.Retry =
    RequestAction.Retry(endpoint, retry)
