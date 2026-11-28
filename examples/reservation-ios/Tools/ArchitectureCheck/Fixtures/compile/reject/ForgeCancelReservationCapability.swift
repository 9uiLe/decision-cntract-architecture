// EXPECT: is inaccessible due to 'internal' protection level
import ReservationCore

func forge() -> CancelReservationCapability {
    CancelReservationCapability(reservation: ReservationId("r"))
}
