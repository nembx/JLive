import Foundation
import Observation
import Security
import WebKit
import JLiveCore

@MainActor @Observable
final class DouyinSession {
    static let shared = DouyinSession()
    private static let keychainService = "com.nembx.JLive.douyin.search"
    private var credentials: DouyinCredentials?
    var isLoggedIn: Bool { credentials != nil }
    private(set) var revision = UUID()

    private init() {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-fixtures") { return }
        #endif
        var query = Self.keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            credentials = try? JSONDecoder().decode(DouyinCredentials.self, from: data)
        }
    }

    func apply(to service: LiveService) async {
        await service.setDouyinCredentials(credentials)
    }

    func signIn(_ credentials: DouyinCredentials, service: LiveService) async throws {
        try await service.validateDouyinCredentials(credentials)
        let data = try JSONEncoder().encode(credentials)
        let status = SecItemUpdate(Self.keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = Self.keychainQuery
            query[kSecValueData as String] = data
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
                throw LiveError.platform("未能保存登录，请重试")
            }
        } else if status != errSecSuccess {
            throw LiveError.platform("未能保存登录，请重试")
        }
        self.credentials = credentials
        await service.setDouyinCredentials(credentials)
        revision = UUID()
    }

    func signOut(from service: LiveService? = nil) async {
        SecItemDelete(Self.keychainQuery as CFDictionary)
        credentials = nil
        if let service { await service.setDouyinCredentials(nil) }
        revision = UUID()
    }

    nonisolated static func credentials(from cookies: [HTTPCookie], now: Date = Date()) -> DouyinCredentials? {
        let valid = cookies
            .filter { cookie in
                let domain = cookie.domain.lowercased()
                return (domain == "douyin.com" || domain.hasSuffix(".douyin.com"))
                    && (cookie.expiresDate ?? .distantFuture) > now
                    && !cookie.name.isEmpty
            }
            .sorted { a, b in
                let aDomain = a.domain.lowercased(), bDomain = b.domain.lowercased()
                if (aDomain == "www.douyin.com") != (bDomain == "www.douyin.com") { return aDomain == "www.douyin.com" }
                if aDomain.count != bDomain.count { return aDomain.count > bDomain.count }
                return aDomain < bDomain
            }
        guard valid.contains(where: { ["sessionid", "sessionid_ss"].contains($0.name) && !$0.value.isEmpty }) else {
            return nil
        }
        var seen = Set<String>()
        let header = valid
            .filter { seen.insert($0.name).inserted }
            .map { "\($0.name)=\($0.value)" }
            .joined(separator: "; ")
        return DouyinCredentials(cookie: header)
    }

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: "search"]
    }
}
