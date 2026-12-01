package contracts.reject

import example.reservation.core.ReservationCore

fun retry(core: ReservationCore, capability: Any) = core.retry(capability) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
