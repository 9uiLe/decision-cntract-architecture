// EXPECT: cannot convert value of type 'ReservationAdmissionProof' to expected argument type 'CurrentAdmissionProof'
import ReservationCore

func asCurrent(_ record: ReservationAdmissionProof) -> AdmissionLookup {
    .valid(record)
}
