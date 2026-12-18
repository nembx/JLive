import SwiftUI
import WebKit
import CoreImage.CIFilterBuiltins
import JLiveCore

/// Signs in to Douyin inside the app: confirm a code in the Douyin app, with Douyin's standalone web login page as a fallback.
struct DouyinLoginView: View {
    let service: LiveService
    var onSignedIn: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var login: DouyinQRLoginModel
    @State private var attempt = 0
    @State private var qrImage: UIImage?
    @State private var appMessage: String?

    init(service: LiveService, onSignedIn: (() -> Void)? = nil) {
        self.service = service
        self.onSignedIn = onSignedIn
        _login = State(initialValue: DouyinQRLoginModel(service: service))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Group {
                    if verticalSizeClass == .compact {
                        HStack(alignment: .center, spacing: 28) {
                            codeCard
                            VStack(spacing: 18) { heading; actions }
                        }
                    } else {
                        VStack(spacing: 22) { heading; codeCard; actions }
                    }
                }
                .padding(24).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
            .background(JLiveTheme.background)
            .background {
                if let webView = login.hostWebView {
                    HiddenDouyinWebHost(webView: webView)
                        .frame(width: 1, height: 1)
                        .clipped()
                        .opacity(0.001)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle("登录抖音").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(login.phase == .confirming)
                        .accessibilityIdentifier("cancelDouyinLogin")
                }
            }
            .task(id: attempt) {
                login.start()
                defer { login.stop() }
                try? await Task.sleep(for: .seconds(86_400))
            }
            .onChange(of: login.code, initial: true) { _, code in
                qrImage = code.flatMap(Self.qrImage(for:))
            }
            .onChange(of: login.phase) { _, phase in
                if phase == .signedIn { finish() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { login.handleForegroundReturn() }
            }
        }
        .tint(JLiveTheme.accent)
        .interactiveDismissDisabled(login.phase == .confirming)
    }

    private var heading: some View {
        Text("用抖音 App 确认登录").font(.title3.bold()).multilineTextAlignment(.center)
    }

    private var codeCard: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 22).fill(.white)
                if let qrImage {
                    Image(uiImage: qrImage).interpolation(.none).resizable().scaledToFit().padding(16)
                        .opacity(login.canConfirm ? 1 : 0.06)
                        .accessibilityLabel("抖音登录二维码").accessibilityIdentifier("douyinLoginCode")
                }
                Group {
                    switch login.phase {
                    case .loading, .confirming, .signedIn:
                        ProgressView().tint(.gray)
                    case .expired:
                        cardNotice("二维码已过期", action: "刷新二维码")
                    case .refused:
                        cardNotice("已在抖音取消登录", action: "刷新二维码")
                    case .failed(let message):
                        cardNotice(message, action: "重试")
                    case .waiting, .scanned:
                        EmptyView()
                    }
                }
                .padding(18)
            }
            .frame(width: 216, height: 216)
            .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
            Label(status.text, systemImage: status.symbol).font(.subheadline.weight(.medium))
                .foregroundStyle(login.phase == .scanned ? JLiveTheme.accent : Color.secondary)
                .accessibilityIdentifier("douyinLoginStatus")
        }
    }

    private func cardNotice(_ message: String, action: String) -> some View {
        VStack(spacing: 12) {
            Text(message).font(.subheadline.weight(.medium)).foregroundStyle(.black)
                .multilineTextAlignment(.center).lineLimit(4).minimumScaleFactor(0.8)
            Button(action) {
                appMessage = nil
                attempt += 1
            }
            .buttonStyle(.borderedProminent).tint(JLiveTheme.color(.douyin))
        }
    }

    private var status: (text: String, symbol: String) {
        switch login.phase {
        case .loading: ("正在获取二维码…", "qrcode")
        case .waiting: ("等待确认", "qrcode.viewfinder")
        case .scanned: ("已扫码，请在抖音 App 中确认", "checkmark.circle.fill")
        case .confirming, .signedIn: ("正在确认登录…", "person.crop.circle.badge.checkmark")
        case .expired: ("二维码已过期", "clock.arrow.circlepath")
        case .refused: ("已取消登录", "xmark.circle")
        case .failed: ("暂时无法获取登录状态", "exclamationmark.triangle")
        }
    }

    private var actions: some View {
        VStack(spacing: 14) {
            Button(action: openDouyinApp) {
                Label("打开抖音 App 确认", systemImage: "arrow.up.forward.app")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 34)
            }
            .buttonStyle(.borderedProminent).tint(JLiveTheme.color(.douyin)).disabled(!login.canConfirm)
            .accessibilityIdentifier("douyinLoginOpenApp")
            if let appMessage {
                Text(appMessage).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("douyinLoginAppMessage")
            }
            Text("确认后回到 JLive 即可完成登录。也可以用另一台设备上的抖音 App 扫描二维码。")
                .font(.footnote).foregroundStyle(.secondary)
            NavigationLink("改用网页登录（短信或密码）") {
                DouyinWebLoginView(service: service, onSignedIn: finish)
            }
            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
            .accessibilityIdentifier("douyinLoginWebFallback")
            Text("登录信息只保存在本机，可在“我的”页面退出。").font(.caption).foregroundStyle(.tertiary)
        }
        .multilineTextAlignment(.center)
    }

    private func openDouyinApp() {
        let target = login.code?.appURL ?? DouyinQRLogin.douyinAppURL
        appMessage = nil
        Task {
            if await !UIApplication.shared.open(target) {
                appMessage = "没有找到抖音 App。可以用另一台设备扫码，或改用网页登录。"
            }
        }
    }

    private func finish() {
        onSignedIn?()
        dismiss()
    }

    private static func qrImage(for code: DouyinQRLogin.Code) -> UIImage? {
        if let raw = code.imageBase64 {
            let cleaned = raw.components(separatedBy: ",").last ?? raw
            if let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
               let image = UIImage(data: data) {
                return image
            }
        }
        if let url = code.url, let rendered = generateQRImage(url.absoluteString) {
            return rendered
        }
        return nil
    }

    private static func generateQRImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

private struct HiddenDouyinWebHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: .zero)
        container.isUserInteractionEnabled = false
        attach(webView, to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        attach(webView, to: container)
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }

    private func attach(_ webView: WKWebView, to container: UIView) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
        container.addSubview(webView)
    }
}

/// Douyin's standalone web sign-in page, for viewers who prefer SMS or password login.
private struct DouyinWebLoginView: View {
    let service: LiveService
    let onSignedIn: () -> Void
    @State private var controller = DouyinWebLoginController()
    @State private var isChecking = false
    @State private var errorMessage: String?
    @State private var lastAutoCookie: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if isChecking { ProgressView().controlSize(.small) }
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(errorMessage == nil ? Color.secondary : .red)
            }
            .padding(JLiveLayout.cardInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            DouyinLoginWebView(controller: controller)
        }
        .navigationTitle("网页登录").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(isChecking ? "验证中…" : "完成") {
                    Task { await acceptManualLogin() }
                }
                .disabled(isChecking)
                .accessibilityIdentifier("confirmDouyinLogin")
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, !isChecking,
                      let credentials = await controller.currentCredentials(),
                      credentials.cookie != lastAutoCookie else { continue }
                lastAutoCookie = credentials.cookie
                await verify(credentials)
            }
        }
    }

    private var statusText: String {
        if isChecking { return "正在验证抖音登录…" }
        if let errorMessage { return errorMessage }
        return "完成短信或密码登录即可自动生效，也可点右上角完成。"
    }

    private func acceptManualLogin() async {
        guard !isChecking else { return }
        guard let credentials = await controller.currentCredentials() else {
            errorMessage = "请在页面中完成登录，再点击完成。"
            return
        }
        lastAutoCookie = credentials.cookie
        await verify(credentials)
    }

    private func verify(_ credentials: DouyinCredentials) async {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil
        defer { isChecking = false }
        do {
            try await DouyinSession.shared.signIn(credentials, service: service)
            onSignedIn()
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

@MainActor
private final class DouyinWebLoginController {
    weak var webView: WKWebView?

    func currentCredentials() async -> DouyinCredentials? {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else { return nil }
        let cookies = await store.allCookies()
        return DouyinSession.credentials(from: cookies)
    }
}

private struct DouyinLoginWebView: UIViewRepresentable {
    let controller: DouyinWebLoginController

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.allowsInlineMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.customUserAgent = DouyinCredentials.userAgent
        controller.webView = web
        if Self.shouldLoadRemotePage {
            web.load(URLRequest(url: DouyinQRLogin.loginPageURL))
        }
        return web
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.stopLoading()
    }

    private static var shouldLoadRemotePage: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-fixtures"), !CommandLine.arguments.contains("--live-douyin-login") {
            return false
        }
        #endif
        return true
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            if navigationAction.targetFrame == nil, ["https", "http"].contains(url.scheme ?? "") {
                webView.load(navigationAction.request)
                return .cancel
            }
            return ["https", "http", "about"].contains(url.scheme ?? "") ? .allow : .cancel
        }
    }
}
