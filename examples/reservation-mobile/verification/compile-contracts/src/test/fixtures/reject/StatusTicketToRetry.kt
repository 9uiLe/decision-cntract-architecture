package contracts.reject

import example.reservation.core.ReservationCore
import example.reservation.core.StatusCheckTicket

fun retry(core: ReservationCore, ticket: StatusCheckTicket) = core.retry(ticket) // VIOLATION [ARGUMENT_TYPE_MISMATCH]
