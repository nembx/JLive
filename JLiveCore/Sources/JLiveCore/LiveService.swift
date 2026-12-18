import Foundation

public protocol LiveProvider: Sendable {
    var platform: LivePlatform { get }
    func recommendations(page: Int) async throws -> RoomPage
    func search(keyword: String, page: Int) async throws -> RoomPage
    func categories() async throws -> [LiveCategoryGroup]
    func categoryRooms(category: LiveCategory, page: Int) async throws -> RoomPage
    func detail(room: LiveRoom) async throws -> LiveRoom
    func playback(roomID: String, quality: Int?) async throws -> PlaybackInfo
    func chat(roomID: String) async throws -> LiveChatEndpoint
}

public extension LiveProvider {
    func categories() async throws -> [LiveCategoryGroup] { throw LiveError.unsupported }
    func categoryRooms(category: LiveCategory, page: Int) async throws -> RoomPage { throw LiveError.unsupported }
    func detail(room: LiveRoom) async throws -> LiveRoom { room }
    func playback(roomID: String, quality: Int?) async throws -> PlaybackInfo { throw LiveError.unsupported }
    func chat(roomID: String) async throws -> LiveChatEndpoint { throw LiveError.unsupported }
}

public struct PlatformIssue: Identifiable, Sendable {
    public let platform: LivePlatform
    public let message: String
    public let requiresLogin: Bool
    public var id: String { platform.id }
}

public struct DiscoveryResult: Sendable {
    public let rooms: [LiveRoom]
    public let platformsWithMore: Set<LivePlatform>
    public let issues: [PlatformIssue]
}

public struct LiveService: Sendable {
    public typealias LinkResolver = @Sendable (URL) async throws -> URL
    private let providers: [LivePlatform: any LiveProvider]
    private let categoryCache = CategoryCache()
    private let linkResolver: LinkResolver

    public init(providers: [any LiveProvider], linkResolver: @escaping LinkResolver = { try await HTTPClient().resolveRedirect($0) }) {
        self.providers = Dictionary(providers.map { ($0.platform, $0) }, uniquingKeysWith: { first, _ in first })
        self.linkResolver = linkResolver
    }

    public static func standard() -> LiveService {
        let client = HTTPClient()
        return LiveService(
            providers: [BilibiliProvider(client: client), HuyaProvider(client: client), DouyuProvider(client: client), DouyinProvider(client: client)],
            linkResolver: { try await client.resolveRedirect($0) }
        )
    }

    /// Parses a room link, share text, or room ID, expanding supported short links (e.g. v.douyin.com, b23.tv) when needed.
    public func resolveRoomLink(_ text: String, platform: LivePlatform? = nil) async throws -> LiveRoom {
        do {
            return try RoomLinkParser.parse(text, platform: platform)
        } catch LiveError.invalidRoomLink {
            guard let shortURL = RoomLinkParser.shortLinkURL(from: text) else {
                throw LiveError.invalidRoomLink
            }
            let resolved = try await linkResolver(shortURL)
            try Task.checkCancellation()
            return try RoomLinkParser.parse(resolved.absoluteString, platform: platform)
        }
    }

    public func categories(platform: LivePlatform, refreshing: Bool = false) async throws -> [LiveCategoryGroup] {
        guard let provider = providers[platform] else { throw LiveError.unsupported }
        return try await categoryCache.groups(for: provider, refreshing: refreshing)
    }

    public func discover(platforms: Set<LivePlatform>, page: Int = 1, keyword: String = "", category: LiveCategory? = nil) async throws -> DiscoveryResult {
        if let category, platforms != [category.platform] { throw LiveError.invalidResponse }
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let results = await withTaskGroup(of: ProviderResult.self) { group in
            for platform in LivePlatform.allCases where platforms.contains(platform) {
                guard let provider = providers[platform] else { continue }
                group.addTask {
                    do {
                        let result: RoomPage
                        if !keyword.isEmpty { result = try await provider.search(keyword: keyword, page: page) }
                        else if let category { result = try await provider.categoryRooms(category: category, page: page) }
                        else { result = try await provider.recommendations(page: page) }
                        return ProviderResult(platform: platform, page: result, error: nil, requiresLogin: false)
                    } catch {
                        let requiresLogin: Bool
                        if case LiveError.loginRequired = error { requiresLogin = true }
                        else { requiresLogin = false }
                        return ProviderResult(platform: platform, page: nil, error: error.localizedDescription, requiresLogin: requiresLogin)
                    }
                }
            }
            var results: [ProviderResult] = []
            for await result in group { results.append(result) }
            return results
        }
        try Task.checkCancellation()
        let sorted = results.sorted {
            LivePlatform.allCases.firstIndex(of: $0.platform)! < LivePlatform.allCases.firstIndex(of: $1.platform)!
        }
        // Interleave providers; popularity metrics have different meanings on each platform.
        let largestPage = sorted.map { $0.page?.rooms.count ?? 0 }.max() ?? 0
        var rooms: [LiveRoom] = []
        var seen: Set<String> = []
        for index in 0..<largestPage {
            for result in sorted {
                if let page = result.page, index < page.rooms.count, seen.insert(page.rooms[index].id).inserted {
                    rooms.append(page.rooms[index])
                }
            }
        }
        return DiscoveryResult(
            rooms: rooms,
            platformsWithMore: Set(results.filter { $0.page?.hasMore == true }.map(\.platform)),
            issues: sorted.compactMap { result in
                result.error.map { PlatformIssue(platform: result.platform, message: $0, requiresLogin: result.requiresLogin) }
            }
        )
    }

    public func detail(_ room: LiveRoom) async throws -> LiveRoom {
        guard let provider = providers[room.platform] else { return room }
        return try await provider.detail(room: room)
    }

    public func playback(_ room: LiveRoom, quality: Int? = nil) async throws -> PlaybackInfo {
        guard let provider = providers[room.platform] else { throw LiveError.unsupported }
        return try await provider.playback(roomID: room.roomID, quality: quality)
    }

    public func chat(_ room: LiveRoom) async throws -> LiveChatEndpoint {
        guard let provider = providers[room.platform] else { throw LiveError.unsupported }
        return try await provider.chat(roomID: room.roomID)
    }

    public func setBilibiliCredentials(_ credentials: BilibiliCredentials?) async {
        await (providers[.bilibili] as? BilibiliProvider)?.setCredentials(credentials)
    }

    public func setDouyinCredentials(_ credentials: DouyinCredentials?) async {
        await (providers[.douyin] as? DouyinProvider)?.setCredentials(credentials)
    }

    public func validateDouyinCredentials(_ credentials: DouyinCredentials) async throws {
        guard let provider = providers[.douyin] as? DouyinProvider else { throw LiveError.unsupported }
        try await provider.validateCredentials(credentials)
    }

    public func sendChat(_ text: String, room: LiveRoom) async throws {
        guard room.platform == .bilibili, let provider = providers[.bilibili] as? BilibiliProvider else { throw LiveError.unsupported }
        try await provider.sendChat(roomID: room.roomID, text: text)
    }

    private struct ProviderResult: Sendable {
        let platform: LivePlatform
        let page: RoomPage?
        let error: String?
        let requiresLogin: Bool
    }
}
