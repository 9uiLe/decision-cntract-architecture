import Combine
import SwiftUI

final class LookUpReservationCapability: Sendable {}

struct StatusInput {
    let message: String
    let capability: LookUpReservationCapability
    let check: (LookUpReservationCapability) -> Void
}

func screenInputs(_ updates: AnyPublisher<StatusInput, Never>) -> AnyPublisher<StatusInput, Never> {
    updates.removeDuplicates { $0.message == $1.message }.eraseToAnyPublisher()
}

struct StatusCard: View {
    let input: StatusInput

    var body: some View {
        VStack {
            Text(input.message)
            Button("状況を照会する") { input.check(input.capability) }
        }
    }
}
