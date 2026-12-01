package contracts.reject

import example.reservation.core.AdmissionLookup
import example.reservation.core.ReservationAdmissionProof

fun asCurrent(record: ReservationAdmissionProof) = AdmissionLookup.Valid(record) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
