// EXPECT: is inaccessible due to 'internal' protection level
import EligibilityCore

func expiry(of proof: EligibilityProof) -> Int64 {
    proof.expiresAt.value
}
