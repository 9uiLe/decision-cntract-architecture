// EXPECT: missing argument for parameter 'port' in call
import EligibilityCore
import Kernel
import ReservationCore

func build(catalog: Catalog, eligibility: any EligibilityAuthority, clock: any Clock, timeout: any OperationTimeout) -> ReservationCore {
    makeReservationCore(catalog: catalog, eligibility: eligibility, clock: clock, newRequestId: { RequestId("r") }, timeout: timeout)
}
