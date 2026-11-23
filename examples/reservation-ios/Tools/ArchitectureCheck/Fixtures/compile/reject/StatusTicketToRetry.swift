// EXPECT: cannot convert value of type 'StatusCheckTicket' to expected argument type 'RetryTicket'
import ReservationCore

func retry(_ core: ReservationCore, ticket: StatusCheckTicket) {
    _ = core.retry(ticket)
}
