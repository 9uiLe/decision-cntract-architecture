package contracts.reject

import example.reservation.core.Booking
import example.reservation.core.CancelReservationCapability
import example.reservation.core.ReservationId
import example.reservation.core.ReservationRecord

fun forge(booking: Booking, capability: CancelReservationCapability) =
    ReservationRecord.Reserved(ReservationId("r"), booking, capability, null, emptyList()) // VIOLATION [INVISIBLE_REFERENCE]
