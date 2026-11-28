package contracts.reject

import example.eligibility.core.EligibilityProof

fun expiry(proof: EligibilityProof) = proof.expiresAt // VIOLATION [INVISIBLE_REFERENCE]
