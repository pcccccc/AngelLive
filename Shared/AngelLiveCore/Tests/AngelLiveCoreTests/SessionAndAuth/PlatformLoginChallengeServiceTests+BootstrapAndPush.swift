import Foundation
import Testing
@testable import AngelLiveCore

extension PlatformLoginChallengeServiceTests {
    @Test("bootstrap completes before create and a same-transaction refresh is marked skipped")
    func bootstrapRunsOnceBeforeCreate() async {
        let completed = LoginChallengeBootstrapResult(
            state: .ok,
            cookieNames: ["anonymous_device", "ready"],
            navigations: 2,
            elapsedMs: 250
        )
        let driver = ChallengeDriver(
            creates: [.fixture(id: "first"), .fixture(id: "second")],
            polls: [.init(state: .expired), .init(state: .confirmed)],
            bootstrapResult: completed
        )
        let bootstrap = ManifestLoginChallengeBootstrap(
            kind: .webview,
            url: "https://login.example.invalid/bootstrap",
            userAgent: "Fixture Agent",
            cookieDomains: ["example.invalid"],
            readyCookies: ["ready"],
            reportCookies: ["ready", "anonymous_device"]
        )
        let challenge = ManifestLoginChallenge(
            kind: .qrcode,
            minLoginChallengeProtocol: 2,
            pollIntervalMs: 1_000,
            timeoutSeconds: 180,
            maxRefreshes: 1,
            bootstrap: bootstrap
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: challenge), platform: .iOS)
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected refreshed challenge to succeed")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.bootstrapCount == 1)
        #expect(snapshot.createBootstrapResults == [completed, .skipped])
        #expect(Array(snapshot.events.prefix(3)) == ["begin", "bootstrap", "create"])
    }

    @Test("bootstrap errors degrade to failed metadata and do not fail QR login")
    func bootstrapFailureFallsBackToCreate() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .confirmed)],
            rejectBootstrap: true
        )
        let bootstrap = ManifestLoginChallengeBootstrap(
            kind: .webview,
            url: "https://login.example.invalid/bootstrap",
            userAgent: "Fixture Agent",
            cookieDomains: ["example.invalid"],
            readyCookies: ["ready"]
        )
        let challenge = ManifestLoginChallenge(kind: .qrcode, bootstrap: bootstrap)
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: challenge), platform: .iOS)
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected QR login to continue after bootstrap failure")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.createBootstrapResults == [.init(state: .failed)])
        #expect(Array(snapshot.events.prefix(3)) == ["begin", "bootstrap", "create"])
    }

    @Test("a host without WebKit omits bootstrap and keeps QR login available")
    func unsupportedHostFallsBackWithoutBootstrap() async {
        let bootstrap = ManifestLoginChallengeBootstrap(
            kind: .webview,
            url: "https://login.example.invalid/bootstrap",
            userAgent: "Fixture Agent",
            cookieDomains: ["example.invalid"],
            readyCookies: ["ready"]
        )
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .confirmed)]
        )
        let service = makeService(driver: driver, supportsBootstrap: false)

        service.start(
            entry: .fixture(challenge: .fixture(minProtocol: 2, bootstrap: bootstrap)),
            platform: .tvOS
        )
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected ordinary QR login to remain available")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.bootstrapCount == 0)
        #expect(snapshot.createBootstrapResults == [nil])
    }

    @Test("WebSocket push can preempt the HTTP timer and closes before promotion")
    func pushSignalTriggersImmediatePoll() async {
        let plan = LoginChallengePushPlan(
            kind: .websocket,
            url: "wss://push.example.invalid/login?token=redacted",
            frameType: .binary,
            pingIntervalMs: 15_000
        )
        let created = LoginChallengeCreateResponse(
            kind: .qrcode,
            challengeId: "challenge-push",
            qrContent: "qr-content",
            pollIntervalMs: 5_000,
            initialPollDelayMs: 1_000,
            push: plan
        )
        let driver = ChallengeDriver(
            creates: [created],
            polls: [.init(state: .confirmed)],
            suspendedSleeps: [1]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .tvOS)
        #expect(await eventually {
            let snapshot = await driver.snapshot()
            let sleeping = await driver.hasSuspendedSleep(1)
            return snapshot.pushOpenCount == 1 && sleeping
        })
        await driver.emitPushPollSignal()
        await service.waitForCurrentOperation()
        await driver.resumeSleep(1)

        guard case .succeeded = service.state else {
            Issue.record("Expected push-triggered poll to complete login")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.sleepDurations.first == .milliseconds(1_000))
        #expect(snapshot.pushFunctions == ["onLoginChallengePush"])
        #expect(snapshot.pushCloseCount == 1)
        #expect(snapshot.pollFunctions == ["pollLoginChallenge"])
    }

    @Test("push setup failure falls back to ordinary HTTP polling")
    func pushFailureFallsBackToPolling() async {
        let created = LoginChallengeCreateResponse(
            kind: .qrcode,
            challengeId: "challenge-push-fallback",
            qrContent: "qr-content",
            pollIntervalMs: 1_000,
            push: .init(
                kind: .websocket,
                url: "wss://push.example.invalid/login",
                frameType: .text
            )
        )
        let driver = ChallengeDriver(
            creates: [created],
            polls: [.init(state: .confirmed)],
            rejectPushOpen: true
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .iOS)
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected HTTP polling fallback to succeed")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.pushOpenCount == 1)
        #expect(snapshot.pushCloseCount == 0)
        #expect(snapshot.pollFunctions == ["pollLoginChallenge"])
    }

    @Test("cancelling a challenge closes its push connection")
    func cancellationClosesPush() async {
        let created = LoginChallengeCreateResponse(
            kind: .qrcode,
            challengeId: "challenge-cancel-push",
            qrContent: "qr-content",
            pollIntervalMs: 5_000,
            push: .init(
                kind: .websocket,
                url: "wss://push.example.invalid/login",
                frameType: .binary
            )
        )
        let driver = ChallengeDriver(
            creates: [created],
            polls: [],
            suspendedSleeps: [1]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .macOS)
        #expect(await eventually {
            let snapshot = await driver.snapshot()
            return snapshot.pushOpenCount == 1
        })
        service.cancel()
        #expect(await eventually { (await driver.snapshot()).pushCloseCount == 1 })
        await driver.resumeSleep(1)
        #expect(await eventually { (await driver.snapshot()).discardCount == 1 })

        #expect(service.state == .idle)
        #expect((await driver.snapshot()).discardCount == 1)
    }
}
