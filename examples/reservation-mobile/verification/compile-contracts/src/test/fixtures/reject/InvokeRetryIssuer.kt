package contracts.reject

import example.reservation.core.ConfirmedDraftProof
import example.reservation.core.RetryReservationCapability

fun forge(draft: ConfirmedDraftProof) = RetryReservationCapability.issue(draft) // VIOLATION [INVISIBLE_REFERENCE]
