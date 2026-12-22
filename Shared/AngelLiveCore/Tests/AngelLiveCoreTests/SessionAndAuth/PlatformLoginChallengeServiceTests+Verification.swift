import Foundation
import Testing
@testable import AngelLiveCore

extension PlatformLoginChallengeServiceTests {
    @Test("verification state requires a v2 manifest declaration")
    func verificationRequiresV2Manifest() async {
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(
                state: .verificationRequired,
                verification: .init(kind: .smsCode, verificationId: "verify-1")
            )]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 1)), platform: .tvOS)
        await service.waitForCurrentOperation()

        guard case .failed(let failure) = service.state else {
            Issue.record("Expected a protocol version failure")
            return
        }
        #expect(failure.kind == .invalidResponse)
        #expect(failure.message.contains("manifest 未声明 v2"))
        #expect((await driver.snapshot()).verificationSubmitCount == 0)
    }

    @Test("SMS verification pauses polling then resumes the same challenge")
    func smsVerificationResumesPolling() async {
        let verification = LoginChallengeVerificationDescriptor(
            kind: .smsCode,
            verificationId: "verify-1",
            prompt: "请输入短信验证码",
            maskedDestination: "138****0000",
            codeLength: 6,
            canResend: true,
            resendAfterMs: 30_000
        )
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [
                .init(state: .verificationRequired, rawStatus: 1001, verification: verification),
                .init(state: .confirmed)
            ],
            verificationSubmits: [.init(state: .accepted)]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .tvOS)
        #expect(await eventually {
            guard case .awaitingVerification = service.state else { return false }
            return true
        })
        guard case .awaitingVerification(let presentation) = service.state else {
            Issue.record("Expected SMS verification input")
            return
        }
        #expect(presentation.maskedDestination == "138****0000")
        #expect(presentation.codeLength == 6)
        #expect(presentation.canResend)

        service.submitVerificationCode("123456")
        await service.waitForCurrentOperation()

        guard case .succeeded = service.state else {
            Issue.record("Expected polling to resume and finish")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.verificationSubmitCount == 1)
        #expect(snapshot.verificationSubmitFunctions == ["submitLoginChallengeVerification"])
        #expect(snapshot.promoteCount == 1)
    }

    @Test("a rejected SMS code remains in the verification step")
    func rejectedSMSCodeCanBeRetried() async {
        let verification = LoginChallengeVerificationDescriptor(
            kind: .smsCode,
            verificationId: "verify-1",
            maskedDestination: "138****0000"
        )
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [
                .init(state: .verificationRequired, verification: verification),
                .init(state: .confirmed)
            ],
            verificationSubmits: [
                .init(state: .rejected, message: "验证码错误"),
                .init(state: .accepted)
            ]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .iOS)
        #expect(await eventually {
            guard case .awaitingVerification = service.state else { return false }
            return true
        })
        service.submitVerificationCode("111111")
        #expect(await eventually {
            guard case .awaitingVerification(let prompt) = service.state else { return false }
            return prompt.errorMessage == "验证码错误"
        })

        service.submitVerificationCode("222222")
        await service.waitForCurrentOperation()
        guard case .succeeded = service.state else {
            Issue.record("Expected the corrected SMS code to succeed")
            return
        }
        #expect((await driver.snapshot()).verificationSubmitCount == 2)
    }

    @Test("SMS verification can request a new code before submission")
    func smsVerificationCanResend() async {
        let initial = LoginChallengeVerificationDescriptor(
            kind: .smsCode,
            verificationId: "verify-1",
            maskedDestination: "138****0000",
            canResend: true,
            resendAfterMs: 0
        )
        let refreshed = LoginChallengeVerificationDescriptor(
            kind: .smsCode,
            verificationId: "verify-2",
            maskedDestination: "138****0000",
            canResend: true,
            resendAfterMs: 60_000
        )
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [
                .init(state: .verificationRequired, verification: initial),
                .init(state: .confirmed)
            ],
            verificationSubmits: [.init(state: .accepted)],
            verificationResends: [refreshed]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .macOS)
        #expect(await eventually {
            guard case .awaitingVerification = service.state else { return false }
            return true
        })
        service.resendVerificationCode()
        #expect(await eventually {
            guard case .awaitingVerification(let prompt) = service.state else { return false }
            return prompt.errorMessage == "验证码已重新发送"
                && prompt.resendAvailableAt != nil
        })

        service.submitVerificationCode("123456")
        await service.waitForCurrentOperation()
        guard case .succeeded = service.state else {
            Issue.record("Expected resent SMS verification to finish")
            return
        }
        let snapshot = await driver.snapshot()
        #expect(snapshot.verificationResendCount == 1)
        #expect(snapshot.verificationResendFunctions == ["resendLoginChallengeVerification"])
    }

    @Test("cancelling while waiting for an SMS code discards the challenge")
    func cancelWhileAwaitingSMSCode() async {
        let verification = LoginChallengeVerificationDescriptor(
            kind: .smsCode,
            verificationId: "verify-1"
        )
        let driver = ChallengeDriver(
            creates: [.fixture()],
            polls: [.init(state: .verificationRequired, verification: verification)]
        )
        let service = makeService(driver: driver)

        service.start(entry: .fixture(challenge: .fixture(minProtocol: 2)), platform: .tvOS)
        #expect(await eventually {
            guard case .awaitingVerification = service.state else { return false }
            return true
        })
        service.cancel()
        await service.waitForCurrentOperation()

        #expect(service.state == .idle)
        let snapshot = await driver.snapshot()
        #expect(snapshot.discardCount == 1)
        #expect(snapshot.cancelledChallengeIds == ["challenge"])
        #expect(snapshot.verificationSubmitCount == 0)
    }
}
