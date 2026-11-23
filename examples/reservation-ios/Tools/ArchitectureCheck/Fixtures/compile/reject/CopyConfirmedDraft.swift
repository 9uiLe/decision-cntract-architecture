// EXPECT: has no member 'copy'
import ReservationCore

func copy(_ draft: ConfirmedDraft) {
    _ = draft.copy()
}
