// EXPECT: cannot convert value of type 'LookUpCheckInCapability' to expected argument type 'LookUpReservationCapability'
import CheckInCore
import ReservationCore

func mix(core: ReservationCore, capability: LookUpCheckInCapability) {
    _ = core.checkStatus(capability)
}
