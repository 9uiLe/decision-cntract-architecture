// EXPECT: is inaccessible due to 'internal' protection level
import CheckInCore
import ReservationCore

func forge(admission: ReservationAdmissionProof) -> LookUpCheckInCapability {
    LookUpCheckInCapability(attempt: CheckInAttemptId("a"), admission: admission)
}
