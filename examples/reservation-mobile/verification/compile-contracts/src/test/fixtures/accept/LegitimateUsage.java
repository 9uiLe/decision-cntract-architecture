package contracts.accept;

import example.checkin.core.CheckInCore;
import example.checkin.core.RetryCheckInCapability;
import example.reservation.core.ConfirmedDraftProof;
import example.reservation.core.ReservationCore;
import example.reservation.core.RetryReservationCapability;

final class LegitimateUsage {
    void use(ReservationCore reservation, CheckInCore checkIn, ConfirmedDraftProof draft, RetryReservationCapability retry, RetryCheckInCapability checkInRetry) {
        reservation.submit(draft);
        reservation.retry(retry);
        checkIn.retry(checkInRetry);
    }
}
