package contracts.reject

import example.reservation.core.ReservationCore
import example.reservation.core.LookUpReservationCapability

fun retry(core: ReservationCore, capability: LookUpReservationCapability) = core.retry(capability) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
