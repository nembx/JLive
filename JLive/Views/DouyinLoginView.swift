import SwiftUI
import WebKit
import JLiveCore

/// Signs in to Douyin inside the app so keyword live search can run with the viewer's session.
struct DouyinLoginView: View {
    let service: LiveService
    var onSignedIn: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var controller = DouyinWebLoginController()
    @State private var isChecking = false
    @State private var errorMessage: String?
    @State private var lastAutoCookie: String?

    var body: some View {
        NavigationStack {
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
            .navigationTitle("登录抖音").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isChecking)
                        .accessibilityIdentifier("cancelDouyinLogin")
                }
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
        .tint(JLiveTheme.accent)
        .interactiveDismissDisabled(isChecking)
    }

    private var statusText: String {
        if isChecking { return "正在验证抖音登录…" }
        if let errorMessage { return errorMessage }
        return "在抖音网页完成登录即可搜索直播间。登录信息只保存在本机，可在“我的”页面退出。"
    }

    private func acceptManualLogin() async {
        guard !isChecking else { return }
        guard let credentials = await controller.currentCredentials() else {
            errorMessage = "请在抖音网页完成登录，再点击完成。"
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
            onSignedIn?()
            dismiss()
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
            web.load(URLRequest(url: URL(string: "https://www.douyin.com/")!))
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
