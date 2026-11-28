package example.reservation.core

import example.eligibility.core.EligibilityPort
import example.eligibility.core.QualificationKind
import example.eligibility.core.QualificationObservation
import example.eligibility.core.createEligibilityCore
import example.kernel.Clock
import example.kernel.EpochMillis
import example.kernel.ParticipantId
import example.kernel.SessionId
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds

class ReservationScopeRaceTest {
    @Test
    fun `同じ確認を別スレッドから同時に送ると受付と作成要求は一件だけ`() {
        val fixture = ScopeRaceFixture { RequestId("req") }
        val callersReady = CountDownLatch(2)
        val startCalling = CountDownLatch(1)
        val createStarted = CountDownLatch(1)
        val createResponse = CompletableDeferred<Unit>()
        fixture.port.onCreate = {
            createStarted.countDown()
            createResponse.await()
        }
        val threads = Executors.newFixedThreadPool(2)
        try {
            val responses = List(2) {
                threads.submit<Acceptance> {
                    callersReady.countDown()
                    check(startCalling.await(5, SECONDS))
                    fixture.core.submit(fixture.draft)
                }
            }
            assertTrue(callersReady.await(5, SECONDS))
            startCalling.countDown()

            assertEquals(
                setOf(Acceptance.Accepted, Acceptance.Rejected(Rejection.Busy)),
                responses.map { it.get(5, SECONDS) }.toSet(),
            )
            assertTrue(createStarted.await(5, SECONDS))
            createResponse.complete(Unit)
            fixture.lifetime.complete()
            runBlocking { withTimeout(5.seconds) { fixture.lifetime.join() } }
            assertEquals(1, fixture.port.createCalls.get())
            assertEquals(1, fixture.core.snapshot.value.reservations.size)
        } finally {
            createResponse.complete(Unit)
            fixture.lifetime.cancel()
            startCalling.countDown()
            threads.shutdownNow()
        }
    }

    @Test
    fun `別スレッドがJob登録前にScopeを止めたら下書きを消費しない`() {
        val requestedId = CountDownLatch(1)
        val continueRegistration = CountDownLatch(1)
        val fixture = ScopeRaceFixture {
            requestedId.countDown()
            check(continueRegistration.await(5, SECONDS))
            RequestId("req")
        }
        val thread = Executors.newSingleThreadExecutor()
        try {
            val response = thread.submit<Acceptance> { fixture.core.submit(fixture.draft) }
            assertTrue(requestedId.await(5, SECONDS))
            fixture.lifetime.cancel()
            continueRegistration.countDown()

            assertEquals(Acceptance.Rejected(Rejection.ScopeEnded), response.get(5, SECONDS))
            val confirmation = assertIs<Confirmation.Confirmed>(fixture.core.snapshot.value.draft.confirmation)
            assertSame(fixture.draft, confirmation.draft)
            assertEquals(null, fixture.core.snapshot.value.request)
            assertEquals(0, fixture.port.createCalls.get())
        } finally {
            continueRegistration.countDown()
            fixture.lifetime.cancel()
            thread.shutdownNow()
        }
    }

    @Test
    fun `作成中を観測した時点で子Jobが親に登録済みで停止を取りこぼさない`() = runBlocking {
        val fixture = ScopeRaceFixture { RequestId("req") }
        val registered = AtomicInteger()
        val watcher = launch(Dispatchers.Unconfined, start = CoroutineStart.UNDISPATCHED) {
            fixture.core.snapshot.first { it.request is ActiveRequest.Creating }
            registered.set(fixture.lifetime.children.count())
            fixture.lifetime.cancel()
        }
        val thread = Executors.newSingleThreadExecutor()
        try {
            val response = thread.submit<Acceptance> { fixture.core.submit(fixture.draft) }
            assertEquals(Acceptance.Accepted, response.get(5, SECONDS))
            assertEquals(1, registered.get())
            assertIs<ActiveRequest.NotCreated>(fixture.core.snapshot.value.request)
            assertEquals(0, fixture.port.createCalls.get())
        } finally {
            watcher.cancel()
            fixture.lifetime.cancel()
            thread.shutdownNow()
        }
    }
}

private class ScopeRaceFixture(newRequestId: () -> RequestId) {
    val lifetime = SupervisorJob()
    val port = ScopeRacePort()
    private val scope = CoroutineScope(lifetime + Dispatchers.Default)
    private val clock = Clock { EpochMillis(0) }
    private val workshop = Workshop(SessionId("test"), "Test", EpochMillis(60_000), 1, NewBookingRequirement.NotRequired)
    private val participant = Participant(ParticipantId("test"), "Test")
    val core = createReservationCore(
        Catalog(listOf(workshop), listOf(participant)), port,
        createEligibilityCore(ScopeRaceEligibilityPort, clock, scope, 30.seconds), clock,
        scope, newRequestId, 30.seconds,
    )
    val draft: ConfirmedDraftProof

    init {
        core.selectWorkshop(workshop.id)
        core.toggleParticipant(participant.id)
        draft = assertIs<ConfirmOutcome.Confirmed>(core.confirmWithoutQualification()).draft
    }
}

private object ScopeRaceEligibilityPort : EligibilityPort {
    override suspend fun fetch(participant: ParticipantId, kind: QualificationKind) = QualificationObservation.Unavailable
}

private class ScopeRacePort : ReservationPort {
    val createCalls = AtomicInteger()
    var onCreate: suspend () -> Unit = {}

    override suspend fun create(request: RequestId, session: SessionId, participants: List<ParticipantId>): CreateObservation {
        createCalls.incrementAndGet()
        onCreate()
        return CreateObservation.Created(ReservationId("created"))
    }

    override suspend fun lookup(request: RequestId) = LookupObservation.Failed
    override suspend fun cancel(reservation: ReservationId) = CancelObservation.NoResponse
    override suspend fun usage(reservation: ReservationId) = UsageObservation.Failed
}
