public import ReservationCore

// 予約状況カードの操作。投影は Capability だけを保持し、画面の接続点で実行先と束ねて作る。
// 同じ case が実行先と Capability の両方を保持し、比較にも実行にも同じ値を使う。
public enum RequestAction: Equatable, Sendable {
    case lookUp(ByIdentity<ReservationViewModel>, ByIdentity<LookUpReservationCapability>)
    case retry(ByIdentity<ReservationViewModel>, ByIdentity<RetryReservationCapability>)

    public static func lookingUp(_ capability: LookUpReservationCapability, on endpoint: ReservationViewModel) -> RequestAction {
        .lookUp(ByIdentity(endpoint), ByIdentity(capability))
    }

    public static func retrying(_ capability: RetryReservationCapability, on endpoint: ReservationViewModel) -> RequestAction {
        .retry(ByIdentity(endpoint), ByIdentity(capability))
    }

    @MainActor
    @discardableResult
    public func execute() -> Acceptance {
        switch self {
        case .lookUp(let endpoint, let capability): return endpoint.object.checkStatus(capability.object)
        case .retry(let endpoint, let capability): return endpoint.object.retry(capability.object)
        }
    }
}
