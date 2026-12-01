// EXPECT: cannot convert value of type 'LookUpReservationCapability' to expected argument type 'RetryReservationCapability'
import ReservationCore

func retry(_ core: ReservationCore, capability: LookUpReservationCapability) {
    _ = core.retry(capability)
}
