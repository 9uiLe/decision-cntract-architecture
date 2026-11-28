// EXPECT: cannot convert value of type 'Any' to expected argument type 'RetryReservationCapability'
import ReservationCore

func retry(_ core: ReservationCore, capability: Any) {
    _ = core.retry(capability)
}
