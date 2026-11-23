// EXPECT: cannot convert value of type 'ReservationAdmission' to expected argument type 'CurrentAdmission'
import ReservationCore

func asCurrent(_ record: ReservationAdmission) -> AdmissionLookup {
    .valid(record)
}
