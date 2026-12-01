import Kernel

public enum ReservationOperation<Result: Sendable>: Sendable {
    case accepted(OperationReceipt<Result>)
    case rejected(Rejection)

    public var acceptance: Acceptance {
        switch self {
        case .accepted: return .accepted
        case .rejected(let reason): return .rejected(reason)
        }
    }
}

public enum ReservationCreation: Sendable {
    case reserved(ReservedRecord)
    case unknown(LookUpReservationCapability)
    case notCreated(RetryReservationCapability)
    case soldOut
    case denied(CreateDenial)
}

public enum ReservationLookup: Sendable {
    case reserved(ReservedRecord)
    case unknown(LookUpReservationCapability)
    case notCreated(RetryReservationCapability)
}

public final class OperationReceipt<Result: Sendable>: Sendable {
    private enum Completion: Sendable {
        case settled(Result?)
    }

    private let completion = Store<Completion?, Completion?>(nil) { $0 }

    init() {}

    func complete(_ result: Result?) {
        completion.mutate { state in
            if state == nil { state = .settled(result) }
        }
    }

    /// 待機のキャンセルは、この待機だけを終える。操作は Core が続ける。
    public func result() async -> Result? {
        for await value in completion.updates() {
            if Task.isCancelled { return nil }
            if case .settled(let result)? = value { return result }
        }
        return nil
    }
}
