package contracts.reject

import example.checkin.core.CheckInAttemptId
import example.checkin.core.LookUpCheckInCapability
import example.reservation.core.ReservationAdmissionProof

fun forge(admission: ReservationAdmissionProof) = LookUpCheckInCapability(CheckInAttemptId("a"), admission) // VIOLATION [INVISIBLE_REFERENCE]
