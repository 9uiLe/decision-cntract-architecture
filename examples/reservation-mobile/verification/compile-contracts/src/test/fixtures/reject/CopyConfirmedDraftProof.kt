package contracts.reject

import example.reservation.core.ConfirmedDraftProof

fun copyIt(draft: ConfirmedDraftProof.Open) = draft.copy() // VIOLATION [UNRESOLVED_REFERENCE]
