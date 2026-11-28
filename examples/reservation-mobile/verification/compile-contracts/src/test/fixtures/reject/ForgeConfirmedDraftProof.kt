package contracts.reject

import example.kernel.ParticipantId
import example.reservation.core.ConfirmedDraftProof
import example.reservation.core.Workshop

fun forge(workshop: Workshop) = ConfirmedDraftProof.Open(workshop, listOf(ParticipantId("p"))) // VIOLATION [INVISIBLE_REFERENCE]
