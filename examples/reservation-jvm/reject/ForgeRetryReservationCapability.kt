// EXPECT: INVISIBLE_REFERENCE
package dca.reject

import dca.core.ConfirmedDraftProof
import dca.core.RetryReservationCapability

fun forgeRetryReservationCapability(draft: ConfirmedDraftProof): RetryReservationCapability =
    RetryReservationCapability(draft) // VIOLATION
