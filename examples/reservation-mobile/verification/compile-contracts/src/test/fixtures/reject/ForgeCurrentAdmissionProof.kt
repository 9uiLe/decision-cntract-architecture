package contracts.reject

import example.kernel.EpochMillis
import example.reservation.core.CurrentAdmissionProof
import example.reservation.core.ReservationAdmissionProof

fun forge(record: ReservationAdmissionProof) = CurrentAdmissionProof(record, EpochMillis(0)) // VIOLATION [INVISIBLE_REFERENCE]
