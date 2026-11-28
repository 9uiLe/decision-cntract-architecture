// EXPECT: is inaccessible due to 'internal' protection level
import Kernel
import ReservationCore

func forge(record: ReservationAdmissionProof) -> CurrentAdmissionProof {
    CurrentAdmissionProof(record: record, observedAt: EpochMillis(0))
}
