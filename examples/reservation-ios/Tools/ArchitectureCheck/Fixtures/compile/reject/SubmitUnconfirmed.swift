// EXPECT: cannot convert value of type 'Workshop' to expected argument type 'ConfirmedDraftProof'
import ReservationCore

func submit(_ core: ReservationCore, workshop: Workshop) {
    _ = core.submit(workshop)
}
