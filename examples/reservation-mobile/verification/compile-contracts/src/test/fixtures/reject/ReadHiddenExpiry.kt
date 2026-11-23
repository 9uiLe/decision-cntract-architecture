package contracts.reject

import example.eligibility.core.EligibilityCertificate

fun expiry(certificate: EligibilityCertificate) = certificate.expiresAt // VIOLATION [INVISIBLE_REFERENCE]
