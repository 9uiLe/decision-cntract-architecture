// EXPECT: cannot convert value of type 'Any' to expected argument type 'RetryTicket'
import ReservationCore

func retry(_ core: ReservationCore, ticket: Any) {
    _ = core.retry(ticket)
}
