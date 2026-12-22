import Foundation
import Testing
@testable import AngelLiveCore

@Suite("Platform login challenge state machine", .serialized)
@MainActor
struct PlatformLoginChallengeServiceTests {
    @Test("confirmed means credential ready when compatibility flag is absent")
    func confirmedWithoutCompatibilityFlagSucceeds() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .confirmed, uid: "poll-user")]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .tvOS)
        await service.waitForCurrentOperation()

        #expect(service.state == .succeeded(.init(userId: "status-user", userName: "Fixture User")))
        let snapshot = await driver.snapshot()
        #expect(snapshot.promoteCount == 1)
        #expect(snapshot.loginCount == 1)
        #expect(snapshot.didLoginCount == 1)
        #expect(snapshot.createFunctions == ["createLoginChallenge"])
        #expect(snapshot.pollFunctions == ["pollLoginChallenge"])
        #expect(snapshot.cancelledChallengeIds.isEmpty)
        #expect(snapshot.discardCount == 0)
    }

    @Test("contradictory credentialReady is rejected before promotion")
    func contradictoryCredentialReadinessFails() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .confirmed, credentialReady: false)]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .macOS)
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected protocol failure")
            return
        }
        #expect(failure.kind == .invalidResponse)
        #expect(failure.message.contains("矛盾"))
        let snapshot = await driver.snapshot()
        #expect(snapshot.promoteCount == 0)
        #expect(snapshot.loginCount == 0)
    }

    @Test("waiting and scanned states remain observable between polls")
    func waitingAndScannedStatesAreObservable() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [
                .init(state: .waiting),
                .init(state: .scanned),
                .init(state: .confirmed)
            ],
            suspendedSleeps: [2, 3]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .tvOS)
        #expect(await eventually { await driver.hasSuspendedSleep(2) })
        guard case .presenting = service.state else {
            Issue.record("Expected waiting to keep the presenting state")
            return
        }

        await driver.resumeSleep(2)
        #expect(await eventually { await driver.hasSuspendedSleep(3) })
        guard case .scanned = service.state else {
            Issue.record("Expected scanned state")
            return
        }

        await driver.resumeSleep(3)
        await service.waitForCurrentOperation()
        guard case .succeeded = service.state else {
            Issue.record("Expected the final confirmed response to succeed")
            return
        }
    }

    @Test("plugin-provided PNG is shown instead of encoding qrContent")
    func pluginPNGIsPresented() async throws {
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let created = try JSONDecoder().decode(
            LoginChallengeCreateResponse.self,
            from: Data(#"""
            {
              "kind": "qrcode",
              "challengeId": "challenge-png",
              "qrContent": "https://example.invalid/long-qr-url",
              "qrImage": "data:image/png;base64,\#(pngBase64)",
              "pollIntervalMs": 1000
            }
            """#.utf8)
        )
        let driver = ChallengeDriver(
            creates: [created],
            polls: [.init(state: .waiting)],
            suspendedSleeps: [1]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .iOS)
        #expect(await eventually { await driver.hasSuspendedSleep(1) })
        guard case .presenting(let presentation) = service.state else {
            Issue.record("Expected presenting state")
            return
        }
        #expect(presentation.qrContent == "https://example.invalid/long-qr-url")
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(presentation.qrImageData?.prefix(pngMagic.count) == pngMagic)

        service.cancel()
        await service.waitForCurrentOperation()
    }

    @Test("plugin failed state stops without promoting credentials")
    func pluginFailedStateStops() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .failed, message: "risk control")]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected plugin failure")
            return
        }
        #expect(failure.kind == .plugin)
        #expect(failure.message == "risk control")
        #expect((await driver.snapshot()).promoteCount == 0)
    }

    @Test("oversized QR content is rejected before presentation")
    func oversizedQRContentFails() async {
        let driver = ChallengeDriver(
            creates: [.fixture(qr: String(repeating: "x", count: 2_332))],
            polls: []
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected oversized QR content to fail")
            return
        }
        #expect(failure.kind == .invalidResponse)
        #expect(failure.message.contains("二维码内容过长"))
        let snapshot = await driver.snapshot()
        #expect(snapshot.pollFunctions.isEmpty)
        #expect(snapshot.promoteCount == 0)
    }

    @Test("unsupported start clears a prior retry request")
    func unsupportedStartClearsRetry() async {
        let driver = ChallengeDriver(creates: [.fixture()], polls: [])
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: nil), platform: .tvOS)
        service.retry()
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected unsupported failure")
            return
        }
        #expect(failure.kind == .unsupported)
        #expect((await driver.snapshot()).createCount == 0)
    }

    @Test("expired challenge refreshes within the manifest budget")
    func expiredChallengeRefreshes() async {
        let driver = ChallengeDriver(
            creates: [.fixture(id: "first"), .fixture(id: "second", qr: "qr-2")],
            polls: [.init(state: .expired), .init(state: .confirmed)]
        )
        let service = makeService(driver: driver)
        let entry = LoginPlatformEntry.fixture(challenge: .fixture(maxRefreshes: 1))

        service.start(entry: entry, platform: .iOS)
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected refreshed challenge to succeed")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.createCount == 2)
        #expect(snapshot.cancelledChallengeIds.contains("first"))
        #expect(snapshot.promoteCount == 1)
    }

    @Test("a timed-out refresh cancel discards the transaction and retry starts a new one")
    func timedOutRefreshCancelRequiresNewTransaction() async {
        let driver = ChallengeDriver(
            creates: [.fixture(id: "first"), .fixture(id: "second", qr: "qr-2")],
            polls: [.init(state: .expired), .init(state: .confirmed)],
            suspendFirstCancel: true
        )
        let service = makeService(driver: driver)
        let entry = LoginPlatformEntry.fixture(challenge: .fixture(maxRefreshes: 1))

        service.start(entry: entry, platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed(let firstFailure) = service.state else {
            Issue.record("Expected the unconfirmed cancel to stop this transaction")
            return
        }
        #expect(firstFailure.kind == .timedOut)
        let firstSnapshot = await driver.snapshot()
        #expect(firstSnapshot.beginCount == 1)
        #expect(firstSnapshot.discardCount == 1)
        #expect(firstSnapshot.cancelledChallengeIds == ["first"])

        service.retry()
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected retry to succeed with a new transaction")
            return
        }
        let finalSnapshot = await driver.snapshot()
        #expect(finalSnapshot.beginCount == 2)
        #expect(finalSnapshot.promoteCount == 1)
        #expect(finalSnapshot.cancelledChallengeIds == ["first"])
    }

    @Test("a rejected refresh cancel discards the transaction before retry")
    func rejectedRefreshCancelRequiresNewTransaction() async {
        let driver = ChallengeDriver(
            creates: [.fixture(id: "first"), .fixture(id: "second", qr: "qr-2")],
            polls: [.init(state: .expired), .init(state: .confirmed)],
            rejectFirstCancel: true
        )
        let service = makeService(driver: driver)
        let entry = LoginPlatformEntry.fixture(challenge: .fixture(maxRefreshes: 1))

        service.start(entry: entry, platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed = service.state else {
            Issue.record("Expected the rejected cancel to stop this transaction")
            return
        }
        let firstSnapshot = await driver.snapshot()
        #expect(firstSnapshot.beginCount == 1)
        #expect(firstSnapshot.createCount == 1)
        #expect(firstSnapshot.discardCount == 1)
        #expect(firstSnapshot.cancelledChallengeIds == ["first"])

        service.retry()
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected retry to succeed with a fresh transaction")
            return
        }
        let finalSnapshot = await driver.snapshot()
        #expect(finalSnapshot.beginCount == 2)
        #expect(finalSnapshot.promoteCount == 1)
    }

    @Test("refresh budget exhaustion produces an expired failure")
    func refreshBudgetExhaustion() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .expired)]
        )
        let service = makeService(driver: driver)
        let entry = LoginPlatformEntry.fixture(challenge: .fixture(maxRefreshes: 0))

        service.start(entry: entry, platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected expired failure")
            return
        }
        #expect(failure.kind == .expired)
        #expect(failure.canRetry)
        #expect((await driver.snapshot()).createCount == 1)
    }

    @Test("cancel invalidates a suspended create and discards its transaction")
    func cancellationRejectsLateCreate() async {
        let driver = ChallengeDriver(creates: [], polls: [], suspendFirstCreate: true)
        let service = makeService(driver: driver)

        service.start(entry: .fixture(), platform: .tvOS)
        let didSuspend = await eventually { await driver.hasSuspendedCreate() }
        #expect(didSuspend)

        service.cancel()
        await driver.resumeSuspendedCreate(with: .fixture())
        let didDiscard = await eventually { (await driver.snapshot()).discardCount > 0 }

        #expect(didDiscard)
        #expect(service.state == .idle)
        let snapshot = await driver.snapshot()
        #expect(snapshot.promoteCount == 0)
        #expect(snapshot.loginCount == 0)
    }
}
