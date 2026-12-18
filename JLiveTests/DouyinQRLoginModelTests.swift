import XCTest
import JLiveCore
@testable import JLive

@MainActor
final class DouyinQRLoginModelTests: XCTestCase {
    private let account = DouyinCredentials(cookie: "sessionid=douyin-test; ttwid=guest-ttwid")
    private let sampleCode = DouyinQRLogin.Code(
        url: URL(string: "https://api.amemv.com/ucenter_web/scan?token=tok1")!,
        token: "tok1"
    )
    private var signedIn: [DouyinCredentials] = []

    func testConfirmedFlowFollowsRedirectAndSignsInWhenCredentialsArrive() async throws {
        let transport = ManualDouyinQRTransport()
        let model = makeModel(transport: transport)
        let redirectURL = URL(string: "https://www.douyin.com/passport/redirect")!

        model.start()
        XCTAssertEqual(model.phase, .loading)
        XCTAssertFalse(model.canConfirm)

        transport.emit(.code(sampleCode))
        XCTAssertEqual(model.phase, .waiting)
        XCTAssertTrue(model.canConfirm)

        transport.emit(.state(.scanned))
        XCTAssertEqual(model.phase, .scanned)
        XCTAssertTrue(model.canConfirm)

        transport.emit(.state(.confirmed(redirectURL: redirectURL)))
        XCTAssertEqual(model.phase, .confirming)
        XCTAssertFalse(model.canConfirm)
        XCTAssertEqual(transport.cookieChecks, 1)

        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(transport.followedRedirects, [redirectURL])

        transport.emit(.credentials(account))
        try await waitUntil { model.phase == .signedIn }
        XCTAssertEqual(signedIn, [account])
        XCTAssertTrue(transport.isStopped)
    }

    func testExpiredAndRefusedCodesStopTransportAndDisableConfirmation() {
        let transport = ManualDouyinQRTransport()
        let model = makeModel(transport: transport)

        model.start()
        XCTAssertFalse(transport.isStopped)
        transport.emit(.code(sampleCode))
        transport.emit(.state(.expired))
        XCTAssertEqual(model.phase, .expired)
        XCTAssertFalse(model.canConfirm)
        XCTAssertTrue(transport.isStopped)

        model.start()
        XCTAssertFalse(transport.isStopped)
        transport.emit(.code(sampleCode))
        transport.emit(.state(.refused))
        XCTAssertEqual(model.phase, .refused)
        XCTAssertFalse(model.canConfirm)
        XCTAssertTrue(transport.isStopped)
    }

    func testConfirmationWithoutCredentialsTimesOutToFailure() async throws {
        let transport = ManualDouyinQRTransport()
        let model = makeModel(transport: transport, redirectDelay: .milliseconds(5), timeout: .milliseconds(25))

        model.start()
        transport.emit(.code(sampleCode))
        transport.emit(.state(.confirmed(redirectURL: nil)))
        XCTAssertEqual(model.phase, .confirming)

        try await waitUntil {
            if case .failed = model.phase { return true }
            return false
        }
        XCTAssertEqual(model.phase, .failed(LiveError.platform("未能读取抖音登录信息，请重试").localizedDescription))
        XCTAssertTrue(signedIn.isEmpty)
        XCTAssertTrue(transport.isStopped)
    }

    func testRejectedCredentialsTransitionToFailed() async throws {
        let transport = ManualDouyinQRTransport()
        let model = DouyinQRLoginModel(
            service: LiveService(providers: []),
            transport: transport,
            confirmationRedirectDelay: .milliseconds(10),
            confirmationTimeout: .milliseconds(50)
        ) { _ in
            throw LiveError.platform("抖音登录校验失败")
        }

        model.start()
        transport.emit(.code(sampleCode))
        transport.emit(.credentials(account))

        try await waitUntil {
            if case .failed = model.phase { return true }
            return false
        }
        XCTAssertEqual(model.phase, .failed(LiveError.platform("抖音登录校验失败").localizedDescription))
        XCTAssertTrue(transport.isStopped)
    }

    func testForegroundReturnChecksCookiesOnlyWhileActive() {
        let transport = ManualDouyinQRTransport()
        let model = makeModel(transport: transport)

        model.start()
        model.handleForegroundReturn()
        XCTAssertEqual(transport.cookieChecks, 0)

        transport.emit(.code(sampleCode))
        model.handleForegroundReturn()
        XCTAssertEqual(transport.cookieChecks, 1)

        transport.emit(.state(.expired))
        model.handleForegroundReturn()
        XCTAssertEqual(transport.cookieChecks, 1)
    }

    func testRestartIgnoresLateEventsFromPreviousSession() {
        let transport = ManualDouyinQRTransport()
        let model = makeModel(transport: transport)

        model.start()
        let staleHandler = transport.onEvent
        model.start()
        staleHandler?(.failed("旧会话错误"))
        XCTAssertEqual(model.phase, .loading)
    }

    private func makeModel(
        transport: ManualDouyinQRTransport,
        redirectDelay: Duration = .milliseconds(10),
        timeout: Duration = .milliseconds(200)
    ) -> DouyinQRLoginModel {
        DouyinQRLoginModel(
            service: LiveService(providers: []),
            transport: transport,
            confirmationRedirectDelay: redirectDelay,
            confirmationTimeout: timeout
        ) { [weak self] credentials in
            self?.signedIn.append(credentials)
        }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<60 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for expected login state")
    }
}

@MainActor
private final class ManualDouyinQRTransport: DouyinQRTransport {
    var onEvent: (@MainActor (DouyinQREvent) -> Void)?
    var followedRedirects: [URL] = []
    var cookieChecks = 0
    var isStopped = false

    func start(onEvent: @escaping @MainActor (DouyinQREvent) -> Void) {
        isStopped = false
        self.onEvent = onEvent
    }

    func followRedirect(_ url: URL) {
        followedRedirects.append(url)
    }

    func checkCookiesNow() {
        cookieChecks += 1
    }

    func stop() {
        isStopped = true
        onEvent = nil
    }

    func emit(_ event: DouyinQREvent) {
        onEvent?(event)
    }
}
