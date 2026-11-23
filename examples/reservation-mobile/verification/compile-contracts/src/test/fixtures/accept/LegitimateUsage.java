package contracts.accept;

import example.checkin.core.CheckInCore;
import example.checkin.core.CheckInRetryTicket;
import example.reservation.core.ConfirmedDraft;
import example.reservation.core.ReservationCore;
import example.reservation.core.RetryTicket;

final class LegitimateUsage {
    void use(ReservationCore reservation, CheckInCore checkIn, ConfirmedDraft draft, RetryTicket retry, CheckInRetryTicket checkInRetry) {
        reservation.submit(draft);
        reservation.retry(retry);
        checkIn.retry(checkInRetry);
    }
}
