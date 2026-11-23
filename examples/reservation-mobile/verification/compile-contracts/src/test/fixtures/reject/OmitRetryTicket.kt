package contracts.reject

import example.reservation.core.ReservationCore

fun retry(core: ReservationCore) = core.retry() // VIOLATION [NO_VALUE_FOR_PARAMETER]
