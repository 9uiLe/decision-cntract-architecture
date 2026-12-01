// EXPECT: has no member 'copy'
import ReservationCore

func copy(_ draft: ConfirmedDraftProof) {
    _ = draft.copy()
}
