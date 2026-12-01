package contracts.reject

import example.checkin.core.CheckInCore
import example.reservation.core.LookUpReservationCapability

fun lookUpCheckInWithReservationCapability(core: CheckInCore, reservationCapability: LookUpReservationCapability) =
    core.checkStatus(reservationCapability) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
