// EXPECT: cannot convert value of type 'CurrentAdmission' to expected argument type 'ReservationAdmission'
import CheckInCore
import ReservationCore

func checkIn(_ core: CheckInCore, current: CurrentAdmission) {
    _ = core.checkIn(current)
}
