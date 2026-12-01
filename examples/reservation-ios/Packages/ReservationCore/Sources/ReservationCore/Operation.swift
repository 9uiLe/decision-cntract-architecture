import DCAFoundation

extension ReservationCore {
    enum Operation: Hashable, Sendable { case create, checkStatus, cancel }

    // 外部要求は Core 全体で同時に一つだけ。業務上の重複（Busy）と古い Capability（Stale）は、受付の判断が先に区別する。
    static func policy(held: Operation, incoming: Operation) -> ConflictPolicy {
        switch held {
        case .create, .checkStatus, .cancel:
            switch incoming {
            case .create, .checkStatus, .cancel: return .rejectNew
            }
        }
    }

    static func interruption(of operation: Operation) -> Interruption {
        switch operation {
        case .create, .cancel: return .keepUnknown
        case .checkStatus: return .release
        }
    }

    // 実行スコープはアプリの寿命と同じで、終えるのはテストだけ。公開する拒否の理由を増やさず、受け付けないことを Busy で表す。
    static func rejection(of refusal: Refusal) -> Rejection {
        switch refusal {
        case .busy, .scopeEnded: return .busy
        case .stale: return .stale
        }
    }
}
