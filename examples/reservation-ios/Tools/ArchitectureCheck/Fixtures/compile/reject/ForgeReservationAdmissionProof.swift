// EXPECT: is inaccessible due to 'internal' protection level
import Kernel
import ReservationCore

func forge() -> ReservationAdmissionProof {
    ReservationAdmissionProof(
        reservation: ReservationId("r"), participant: ParticipantId("alice"), session: SessionId("s"),
        start: EpochMillis(0), basis: .withoutQualification
    )
}
