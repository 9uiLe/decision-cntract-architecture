// EXPECT: INVISIBLE_REFERENCE
package dca.reject

import dca.core.ConfirmedDraftProof
import dca.core.Workshop

fun forgeConfirmedDraftProof(workshop: Workshop): ConfirmedDraftProof =
    ConfirmedDraftProof(workshop, emptyList()) // VIOLATION
