import Foundation

/// Douyin's web QR sign-in contract: JLive displays the code and follows it until confirmed in the Douyin app.
public enum DouyinQRLogin {
    public struct Code: Sendable, Equatable {
        public let url: URL?
        public let token: String
        public let imageBase64: String?

        public init(url: URL?, token: String, imageBase64: String? = nil) {
            self.url = url
            self.token = token
            self.imageBase64 = imageBase64
        }

        /// Opens the confirmation URL inside the Douyin iOS app when installed on the same phone.
        public var appURL: URL? {
            guard let url else { return nil }
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            guard let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return URL(string: "snssdk1128://webview?url=" + encoded)
        }
    }

    public enum State: Sendable, Equatable {
        case waiting
        case scanned
        case expired
        case refused
        case confirmed(redirectURL: URL?)
    }

    public static let loginPageURL = URL(string: "https://www.douyin.com/login_page?service=https%3A%2F%2Fwww.douyin.com")!
    public static let douyinAppURL = URL(string: "snssdk1128://")!

    private static let trustedDomains = ["douyin.com", "snssdk.com", "iesdouyin.com", "amemv.com", "bytedance.com"]

    public static func code(from response: JSONValue) throws -> Code {
        try validateEnvelope(response)
        let data = response["data"]
        let token = data["token"].string
        guard !token.isEmpty else { throw LiveError.invalidResponse }

        let indexURLString = data["qrcode_index_url"].string
        var parsedURL: URL?
        if !indexURLString.isEmpty {
            guard let candidate = URL(string: indexURLString), isTrustedURL(candidate) else {
                throw LiveError.invalidResponse
            }
            parsedURL = candidate
        }

        let imageBase64 = data["qrcode"].string.isEmpty ? nil : data["qrcode"].string
        guard parsedURL != nil || imageBase64 != nil else { throw LiveError.invalidResponse }
        return Code(url: parsedURL, token: token, imageBase64: imageBase64)
    }

    public static func state(from response: JSONValue) throws -> State {
        try validateEnvelope(response)
        let data = response["data"]
        let status = data["status"].string.lowercased()
        switch status {
        case "1", "new":
            return .waiting
        case "2", "scanned":
            return .scanned
        case "3", "confirmed":
            let redirectString = data["redirect_url"].string
            let redirectURL = URL(string: redirectString).flatMap { isTrustedURL($0) ? $0 : nil }
            return .confirmed(redirectURL: redirectURL)
        case "4", "refused", "cancel", "canceled", "cancelled":
            return .refused
        case "5", "expired":
            return .expired
        default:
            throw LiveError.invalidResponse
        }
    }

    public static func isTrustedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return trustedDomains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func validateEnvelope(_ response: JSONValue) throws {
        let data = response["data"]
        let fallbackMessage = "抖音登录暂时不可用，请稍后重试"
        let desc = !data["description"].string.isEmpty ? data["description"].string : response["description"].string
        let errorCode = response["error_code"].int
        let message = response["message"].string.lowercased()
        if errorCode != 0 {
            throw LiveError.platform(desc.isEmpty ? fallbackMessage : desc)
        }
        if !message.isEmpty && message != "success" && message != "ok" {
            throw LiveError.platform(desc.isEmpty ? fallbackMessage : desc)
        }
        guard !data.isNull else { throw LiveError.invalidResponse }
        if data["error_code"].int != 0 {
            throw LiveError.platform(desc.isEmpty ? fallbackMessage : desc)
        }
    }
}
