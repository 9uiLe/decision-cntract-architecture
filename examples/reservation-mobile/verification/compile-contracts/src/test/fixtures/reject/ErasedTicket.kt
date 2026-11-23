package contracts.reject

import example.reservation.core.ReservationCore

fun retry(core: ReservationCore, ticket: Any) = core.retry(ticket) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
