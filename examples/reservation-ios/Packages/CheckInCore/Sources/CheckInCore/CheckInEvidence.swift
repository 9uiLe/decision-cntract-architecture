public import Kernel
import ReservationCore

// 構築は CheckInCore だけが行う。元の試行と予約の対象は公開せず、操作の受付時に現在の状態と照合する。
public final class LookUpCheckInCapability: IssuedEvidence {
    let attempt: CheckInAttemptId
    let admission: ReservationAdmissionProof

    init(attempt: CheckInAttemptId, admission: ReservationAdmissionProof) {
        self.attempt = attempt
        self.admission = admission
    }
}

public final class RetryCheckInCapability: IssuedEvidence {
    let admission: ReservationAdmissionProof

    init(admission: ReservationAdmissionProof) { self.admission = admission }
}
