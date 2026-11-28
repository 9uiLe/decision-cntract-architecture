package contracts.reject

import example.checkin.core.CheckInCore
import example.reservation.core.CurrentAdmissionProof

fun checkIn(core: CheckInCore, current: CurrentAdmissionProof) = core.checkIn(current) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
