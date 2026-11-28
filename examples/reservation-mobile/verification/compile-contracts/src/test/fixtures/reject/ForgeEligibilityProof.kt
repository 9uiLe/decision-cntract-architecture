package contracts.reject

import example.eligibility.core.EligibilityProof
import example.eligibility.core.QualificationKind
import example.kernel.EpochMillis
import example.kernel.ParticipantId

fun forge() = EligibilityProof(ParticipantId("a"), QualificationKind("k"), EpochMillis(0), EpochMillis(1)) // VIOLATION [INVISIBLE_REFERENCE]
