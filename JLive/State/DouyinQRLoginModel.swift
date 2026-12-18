import Foundation
import Observation
import WebKit
import JLiveCore

enum DouyinQREvent: Sendable, Equatable {
    case code(DouyinQRLogin.Code)
    case state(DouyinQRLogin.State)
    case credentials(DouyinCredentials)
    case failed(String)
}

@MainActor
protocol DouyinQRTransport: AnyObject {
    func start(onEvent: @escaping @MainActor (DouyinQREvent) -> Void)
    func followRedirect(_ url: URL)
    func checkCookiesNow()
    func stop()
}

extension DouyinQRTransport {
    func checkCookiesNow() {}
}

/// Drives the in-app Douyin QR sign-in page until the viewer confirms in the Douyin app.
@MainActor @Observable
final class DouyinQRLoginModel {
    enum Phase: Equatable {
        case loading
        case waiting
        case scanned
        case confirming
        case expired
        case refused
        case failed(String)
        case signedIn
    }

    private(set) var phase = Phase.loading
    private(set) var code: DouyinQRLogin.Code?
    private(set) var hostWebView: WKWebView?
    /// False while there is no active code the viewer could still confirm.
    var canConfirm: Bool { code != nil && (phase == .waiting || phase == .scanned) }

    @ObservationIgnored private let transport: any DouyinQRTransport
    @ObservationIgnored private let confirmationRedirectDelay: Duration
    @ObservationIgnored private let confirmationTimeout: Duration
    @ObservationIgnored private let signIn: @MainActor (DouyinCredentials) async throws -> Void
    @ObservationIgnored private var confirmTask: Task<Void, Never>?
    @ObservationIgnored private var verifyTask: Task<Void, Never>?
    @ObservationIgnored private var lastVerifiedCookie: String?
    @ObservationIgnored private var sessionID = UUID()

    init(
        service: LiveService,
        transport: (any DouyinQRTransport)? = nil,
        confirmationRedirectDelay: Duration = .seconds(2),
        confirmationTimeout: Duration = .seconds(12),
        signIn: (@MainActor (DouyinCredentials) async throws -> Void)? = nil
    ) {
        self.transport = transport ?? Self.standardTransport()
        self.confirmationRedirectDelay = confirmationRedirectDelay
        self.confirmationTimeout = confirmationTimeout
        self.signIn = signIn ?? { credentials in
            try await DouyinSession.shared.signIn(credentials, service: service)
        }
    }

    private static func standardTransport() -> any DouyinQRTransport {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-fixtures"), !CommandLine.arguments.contains("--live-douyin-login") {
            return UIFixtures.douyinQRTransport
        }
        #endif
        return DouyinWebQRTransport()
    }

    func start() {
        stop()
        let currentSession = UUID()
        sessionID = currentSession
        phase = .loading
        code = nil
        lastVerifiedCookie = nil
        transport.start { [weak self] event in
            guard let self, self.sessionID == currentSession else { return }
            self.handle(event, session: currentSession)
        }
        hostWebView = (transport as? DouyinWebQRTransport)?.webView
    }

    func handleForegroundReturn() {
        guard phase == .waiting || phase == .scanned || phase == .confirming else { return }
        transport.checkCookiesNow()
    }

    func stop() {
        sessionID = UUID()
        confirmTask?.cancel()
        confirmTask = nil
        verifyTask?.cancel()
        verifyTask = nil
        stopTransport()
    }

    private func stopTransport() {
        transport.stop()
        hostWebView = nil
    }

    private func handle(_ event: DouyinQREvent, session: UUID) {
        guard session == sessionID else { return }
        switch event {
        case .code(let newCode):
            guard phase != .confirming, phase != .signedIn else { return }
            code = newCode
            phase = .waiting
        case .state(let state):
            guard phase != .confirming, phase != .signedIn else { return }
            switch state {
            case .waiting:
                if code != nil { phase = .waiting }
            case .scanned:
                if code != nil { phase = .scanned }
            case .expired:
                phase = .expired
                stopTransport()
            case .refused:
                phase = .refused
                stopTransport()
            case .confirmed(let redirectURL):
                phase = .confirming
                transport.checkCookiesNow()
                startConfirmationWatchdog(redirectURL: redirectURL, session: session)
            }
        case .credentials(let credentials):
            guard phase != .signedIn, verifyTask == nil, credentials.cookie != lastVerifiedCookie else { return }
            lastVerifiedCookie = credentials.cookie
            confirmTask?.cancel()
            confirmTask = nil
            phase = .confirming
            verifyTask = Task { [weak self] in
                guard let self else { return }
                defer { if self.sessionID == session { self.verifyTask = nil } }
                do {
                    do {
                        try await self.signIn(credentials)
                    } catch is URLError {
                        try await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, self.sessionID == session else { return }
                        try await self.signIn(credentials)
                    }
                    guard !Task.isCancelled, self.sessionID == session else { return }
                    self.stopTransport()
                    self.phase = .signedIn
                } catch {
                    guard !Task.isCancelled, self.sessionID == session else { return }
                    self.stopTransport()
                    self.phase = .failed(error.localizedDescription)
                }
            }
        case .failed(let message):
            guard phase != .confirming, phase != .signedIn else { return }
            stop()
            phase = .failed(message)
        }
    }

    private func startConfirmationWatchdog(redirectURL: URL?, session: UUID) {
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            guard let self else { return }
            if let redirectURL {
                try? await Task.sleep(for: self.confirmationRedirectDelay)
                guard !Task.isCancelled, self.sessionID == session, self.phase == .confirming, self.verifyTask == nil else { return }
                self.transport.followRedirect(redirectURL)
            }
            try? await Task.sleep(for: self.confirmationTimeout)
            guard !Task.isCancelled, self.sessionID == session, self.phase == .confirming, self.verifyTask == nil else { return }
            self.stopTransport()
            self.phase = .failed(LiveError.platform("未能读取抖音登录信息，请重试").localizedDescription)
        }
    }
}

/// Runs Douyin's standalone login page in a hidden WebKit context so ByteDance's own browser SDK
/// signs QR generation and status requests while the viewer interacts only with native SwiftUI.
@MainActor
final class DouyinWebQRTransport: NSObject, DouyinQRTransport, WKNavigationDelegate, WKScriptMessageHandler {
    private static let handlerName = "jliveDouyinQR"
    private(set) var webView: WKWebView?
    private var onEvent: (@MainActor (DouyinQREvent) -> Void)?
    private var cookieTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var receivedCode = false
    private var lastCookieHeader: String?
    private var consecutivePollErrors = 0

    func start(onEvent: @escaping @MainActor (DouyinQREvent) -> Void) {
        stop()
        self.onEvent = onEvent
        receivedCode = false
        lastCookieHeader = nil
        consecutivePollErrors = 0

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.allowsInlineMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.hookScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        configuration.userContentController.add(WeakScriptMessageHandler(target: self), name: Self.handlerName)

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        web.navigationDelegate = self
        web.customUserAgent = DouyinCredentials.userAgent
        webView = web
        web.load(URLRequest(url: DouyinQRLogin.loginPageURL))

        cookieTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { break }
                await self.inspectCookies()
            }
        }

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, let self, !self.receivedCode else { return }
            self.onEvent?(.failed("暂时无法获取抖音登录二维码，请重试或改用网页登录"))
        }
    }

    func followRedirect(_ url: URL) {
        guard DouyinQRLogin.isTrustedURL(url), let webView else { return }
        webView.load(URLRequest(url: url))
    }

    func checkCookiesNow() {
        Task { [weak self] in
            await self?.inspectCookies()
        }
    }

    private func inspectCookies() async {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return }
        let cookies = await store.allCookies()
        if let credentials = DouyinSession.credentials(from: cookies), credentials.cookie != lastCookieHeader {
            lastCookieHeader = credentials.cookie
            onEvent?(.credentials(credentials))
        }
    }

    func stop() {
        cookieTask?.cancel()
        cookieTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        }
        webView = nil
        onEvent = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let payload = message.body as? [String: String],
              let kind = payload["kind"],
              let body = payload["body"],
              let data = body.data(using: .utf8),
              let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return
        }
        switch kind {
        case "get_qrcode":
            do {
                let code = try DouyinQRLogin.code(from: json)
                receivedCode = true
                consecutivePollErrors = 0
                timeoutTask?.cancel()
                timeoutTask = nil
                onEvent?(.code(code))
            } catch {
                if !receivedCode {
                    onEvent?(.failed(error.localizedDescription))
                }
            }
        case "check_qrconnect":
            do {
                let state = try DouyinQRLogin.state(from: json)
                consecutivePollErrors = 0
                onEvent?(.state(state))
            } catch let error as LiveError {
                guard case .platform = error else { return }
                consecutivePollErrors += 1
                if consecutivePollErrors >= 5 {
                    onEvent?(.failed(error.localizedDescription))
                }
            } catch {}
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if navigationAction.targetFrame == nil, ["https", "http"].contains(scheme) {
            webView.load(navigationAction.request)
            return .cancel
        }
        return ["https", "http", "about"].contains(scheme) ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        handleNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onEvent?(.failed("登录状态已中断，请重试"))
    }

    private func handleNavigationError(_ error: any Error) {
        let nsError = error as NSError
        if nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        if !receivedCode {
            onEvent?(.failed(error.localizedDescription))
        }
    }

    private static let hookScript = """
    (function() {
        if (window.__jliveDouyinQRHooked) return;
        window.__jliveDouyinQRHooked = true;
        function post(kind, body) {
            try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName)) {
                    window.webkit.messageHandlers.\(handlerName).postMessage({ kind: kind, body: String(body || "") });
                }
            } catch (e) {}
        }
        function kindFor(url) {
            if (!url) return null;
            var text = String(url);
            if (text.indexOf("get_qrcode") !== -1) return "get_qrcode";
            if (text.indexOf("check_qrconnect") !== -1) return "check_qrconnect";
            return null;
        }
        var origOpen = XMLHttpRequest.prototype.open;
        var origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__jliveURL = String(url || "");
            return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function() {
            this.addEventListener("load", function() {
                var kind = kindFor(this.__jliveURL);
                if (!kind) return;
                try {
                    var body = (this.responseType === "" || this.responseType === "text")
                        ? this.responseText
                        : (this.responseType === "json" ? JSON.stringify(this.response) : "");
                    if (body) post(kind, body);
                } catch (e) {}
            });
            return origSend.apply(this, arguments);
        };
        if (typeof window.fetch === "function") {
            var origFetch = window.fetch;
            window.fetch = function() {
                var req = arguments[0];
                var url = typeof req === "string" ? req : (req && req.url ? req.url : "");
                var kind = kindFor(url);
                return origFetch.apply(this, arguments).then(function(resp) {
                    if (kind && resp && typeof resp.clone === "function") {
                        resp.clone().text().then(function(text) { post(kind, text); }).catch(function() {});
                    }
                    return resp;
                });
            };
        }
    })();
    """
}

@MainActor
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
