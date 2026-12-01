// EXPECT: cannot convert value of type 'CurrentAdmissionProof' to expected argument type 'ReservationAdmissionProof'
import CheckInCore
import ReservationCore

func checkIn(_ core: CheckInCore, current: CurrentAdmissionProof) {
    _ = core.checkIn(current)
}
