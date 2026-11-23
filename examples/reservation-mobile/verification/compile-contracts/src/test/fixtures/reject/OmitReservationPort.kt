package contracts.reject

import example.eligibility.core.EligibilityAuthority
import example.kernel.Clock
import example.reservation.core.Catalog
import example.reservation.core.RequestId
import example.reservation.core.createReservationCore
import kotlin.time.Duration
import kotlinx.coroutines.CoroutineScope

fun build(catalog: Catalog, eligibility: EligibilityAuthority, clock: Clock, scope: CoroutineScope, timeout: Duration) =
    createReservationCore(catalog = catalog, eligibility = eligibility, clock = clock, scope = scope, newRequestId = { RequestId("r") }, operationTimeout = timeout) // VIOLATION [NO_VALUE_FOR_PARAMETER]
