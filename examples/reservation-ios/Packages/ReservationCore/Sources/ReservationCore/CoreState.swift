struct CoreState: Sendable {
    var draft = Draft(workshop: nil, participants: [], confirmation: .unconfirmed)
    var request: Pending?
    var reservations: [ReservationRecord] = []

    func changed(_ change: (inout CoreState) -> Void) -> CoreState {
        var next = self
        change(&next)
        return next
    }
}
