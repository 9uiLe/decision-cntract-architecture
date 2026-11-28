package contracts.reject

import example.checkin.core.LookUpCheckInCapability
import example.reservation.core.ReservationCore

fun lookUpReservationWithCheckInCapability(core: ReservationCore, checkInCapability: LookUpCheckInCapability) =
    core.checkStatus(checkInCapability) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
