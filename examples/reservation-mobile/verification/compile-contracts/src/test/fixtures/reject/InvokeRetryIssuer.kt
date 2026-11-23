package contracts.reject

import example.reservation.core.ConfirmedDraft
import example.reservation.core.RetryTicket

fun forge(draft: ConfirmedDraft) = RetryTicket.issue(draft) // VIOLATION [INVISIBLE_REFERENCE]
