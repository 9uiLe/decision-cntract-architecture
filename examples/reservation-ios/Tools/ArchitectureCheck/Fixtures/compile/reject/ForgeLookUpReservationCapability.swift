// EXPECT: is inaccessible due to 'internal' protection level
import ReservationCore

func forge(draft: ConfirmedDraftProof) -> LookUpReservationCapability {
    LookUpReservationCapability(request: RequestId("r"), draft: draft)
}
