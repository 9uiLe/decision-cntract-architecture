// EXPECT: is inaccessible due to 'internal' protection level
import EligibilityCore
import Kernel
import ReservationCore

func forge(workshop: Workshop) -> ConfirmedDraftProof {
    ConfirmedDraftProof(workshop: workshop, participants: [ParticipantId("alice")], basis: .withoutQualification, proofs: [])
}
