// EXPECT: is inaccessible due to 'internal' protection level
import ReservationCore

func forge(draft: ConfirmedDraftProof) -> RetryReservationCapability {
    RetryReservationCapability(draft: draft)
}
