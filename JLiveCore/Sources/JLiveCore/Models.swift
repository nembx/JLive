import Foundation

public enum LivePlatform: String, CaseIterable, Codable, Identifiable, Sendable {
    case bilibili, huya, douyu, douyin

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .bilibili: "哔哩哔哩"
        case .huya: "虎牙"
        case .douyu: "斗鱼"
        case .douyin: "抖音"
        }
    }
    public var shortName: String {
        switch self {
        case .bilibili: "B站"
        default: name
        }
    }
    public var homeURL: URL {
        switch self {
        case .bilibili: URL(string: "https://live.bilibili.com")!
        case .huya: URL(string: "https://www.huya.com")!
        case .douyu: URL(string: "https://www.douyu.com")!
        case .douyin: URL(string: "https://live.douyin.com")!
        }
    }
    public var supportsDiscovery: Bool { true }
    public var supportsSearch: Bool { true }
    public var supportsNativePlayback: Bool { true }
    public var supportsChat: Bool { true }

    public func roomURL(_ roomID: String) -> URL {
        homeURL.appendingPathComponent(roomID)
    }
}

public struct LiveRoom: Identifiable, Codable, Hashable, Sendable {
    public let platform: LivePlatform
    public let roomID: String
    public var title: String
    public var streamer: String
    public var coverURL: URL?
    public var avatarURL: URL?
    public var viewerCount: Int
    public var category: String
    public var isLive: Bool?

    public var id: String { "\(platform.rawValue):\(roomID)" }
    public var webURL: URL { platform.roomURL(roomID) }
    public var popularity: String {
        if viewerCount >= 10_000 {
            return String(format: "%.1f万", Double(viewerCount) / 10_000)
        }
        return viewerCount.formatted()
    }

    public init(
        platform: LivePlatform, roomID: String, title: String, streamer: String,
        coverURL: URL? = nil, avatarURL: URL? = nil, viewerCount: Int = 0,
        category: String = "", isLive: Bool? = nil
    ) {
        self.platform = platform
        self.roomID = roomID
        self.title = title
        self.streamer = streamer
        self.coverURL = coverURL
        self.avatarURL = avatarURL
        self.viewerCount = viewerCount
        self.category = category
        self.isLive = isLive
    }
}

public struct RoomPage: Sendable {
    public let rooms: [LiveRoom]
    public let hasMore: Bool
    public init(rooms: [LiveRoom], hasMore: Bool) {
        self.rooms = rooms
        self.hasMore = hasMore
    }
}

public struct StreamQuality: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public init(id: Int, name: String) { self.id = id; self.name = name }
}

public struct StreamLine: Identifiable, Equatable, Sendable {
    public let url: URL
    public var id: String { url.absoluteString }
    public init(url: URL) { self.url = url }
}

public struct PlaybackInfo: Sendable {
    public let lines: [StreamLine]
    public let qualities: [StreamQuality]
    public let currentQuality: Int
    public let headers: [String: String]
    public let qualityNotice: String?
    public init(lines: [StreamLine], qualities: [StreamQuality], currentQuality: Int, headers: [String: String], qualityNotice: String? = nil) {
        self.lines = lines
        self.qualities = qualities
        self.currentQuality = currentQuality
        self.headers = headers
        self.qualityNotice = qualityNotice
    }
}

public enum LiveError: LocalizedError, Sendable {
    case invalidResponse
    case http(Int)
    case platform(String)
    case loginRequired(LivePlatform)
    case offline
    case noPlayableStream
    case unsupported
    case invalidRoomLink

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "平台返回的数据格式发生变化，请稍后重试。"
        case .http(let status): "网络请求失败（\(status)），请稍后重试。"
        case .platform(let message): "平台暂时无法访问：\(message)"
        case .loginRequired(let platform): "请先登录\(platform.name)，再继续搜索。"
        case .offline: "主播还未开播，收藏后下次再来看看。"
        case .noPlayableStream: "暂时没有可播放的线路，可以前往平台观看。"
        case .unsupported: "这个功能暂未接入，可以前往平台官网使用。"
        case .invalidRoomLink: "请输入 B站、虎牙、斗鱼或抖音的直播间链接、分享口令或房间号。"
        }
    }
}

public enum RoomLinkParser {
    private static let invisibleCharacters = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{FEFF}\u{2060}")
    private static let trailingURLPunctuation = CharacterSet(charactersIn: ",.;:!?)>]}\"'，。！？；：、）】》”’")
    private static let shortLinkHosts: Set<String> = ["v.douyin.com", "b23.tv", "bili2233.cn", "v.douyu.com", "hy.live"]
    private static let knownHostPrefixes = [
        "live.bilibili.com/", "www.huya.com/", "m.huya.com/", "huya.com/",
        "www.douyu.com/", "m.douyu.com/", "douyu.com/",
        "live.douyin.com/", "www.douyin.com/", "m.douyin.com/", "douyin.com/",
        "www.iesdouyin.com/", "iesdouyin.com/", "webcast.amemv.com/",
        "v.douyin.com/", "b23.tv/", "bili2233.cn/", "v.douyu.com/", "hy.live/"
    ]

    public static func parse(_ text: String, platform: LivePlatform? = nil) throws -> LiveRoom {
        let input = sanitize(text)
        guard !input.isEmpty else { throw LiveError.invalidRoomLink }

        let urls = extractURLs(from: input)
        for url in urls {
            if let room = parseURL(url) { return room }
        }

        // Inputs containing a URL scheme (e.g. ftp:// or an unsupported domain) must not fall back to room IDs.
        guard urls.isEmpty, !input.contains("://") else { throw LiveError.invalidRoomLink }

        if let platform, isValidRoomID(input, platform: platform) {
            return LiveRoom(platform: platform, roomID: input, title: "直播间 \(input)", streamer: platform.name)
        }
        throw LiveError.invalidRoomLink
    }

    /// Returns a supported platform short-link URL found inside share text, if any.
    public static func shortLinkURL(from text: String) -> URL? {
        let input = sanitize(text)
        for url in extractURLs(from: input) {
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = url.host?.lowercased(), shortLinkHosts.contains(host) else { continue }
            if scheme == "http", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                components.scheme = "https"
                if let secure = components.url { return secure }
            }
            return url
        }
        return nil
    }

    private static func sanitize(_ text: String) -> String {
        String(text.unicodeScalars.filter { !invisibleCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractURLs(from input: String) -> [URL] {
        var urls: [URL] = []
        if let direct = URL(string: input), let scheme = direct.scheme?.lowercased(),
           ["http", "https", "jlive"].contains(scheme), direct.host != nil {
            urls.append(direct)
        }
        if let regex = try? NSRegularExpression(pattern: #"(?:https?|jlive)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#, options: .caseInsensitive) {
            let range = NSRange(input.startIndex..., in: input)
            for match in regex.matches(in: input, range: range) {
                guard let swiftRange = Range(match.range, in: input) else { continue }
                let token = String(input[swiftRange]).trimmingCharacters(in: trailingURLPunctuation)
                if let url = URL(string: token), url.host != nil, !urls.contains(url) {
                    urls.append(url)
                }
            }
        }
        if urls.isEmpty, !input.contains("://") {
            let lowered = input.lowercased()
            if knownHostPrefixes.contains(where: { lowered.hasPrefix($0) }),
               let url = URL(string: "https://" + input.trimmingCharacters(in: trailingURLPunctuation)) {
                urls.append(url)
            }
        }
        return urls
    }

    private static func parseURL(_ url: URL) -> LiveRoom? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let components = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        if scheme == "jlive" {
            guard let site = LivePlatform(rawValue: host), components.count == 1,
                  isValidRoomID(components[0], platform: site) else { return nil }
            return LiveRoom(platform: site, roomID: components[0], title: "直播间 \(components[0])", streamer: site.name)
        }
        guard ["http", "https"].contains(scheme) else { return nil }

        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name.lowercased(), $0) } },
            uniquingKeysWith: { first, _ in first }
        )

        let resolved: (LivePlatform, String)?
        if matchesDomain(host, "live.bilibili.com") {
            resolved = parseBilibili(components: components, query: query).map { (.bilibili, $0) }
        } else if matchesDomain(host, "huya.com") {
            resolved = parseHuya(components: components, query: query).map { (.huya, $0) }
        } else if matchesDomain(host, "douyu.com") {
            resolved = parseDouyu(components: components, query: query).map { (.douyu, $0) }
        } else if matchesDomain(host, "live.douyin.com") {
            resolved = parseDouyinLive(components: components, query: query).map { (.douyin, $0) }
        } else if matchesDomain(host, "douyin.com") || matchesDomain(host, "iesdouyin.com") || matchesDomain(host, "amemv.com") {
            resolved = parseDouyinShare(components: components, query: query).map { (.douyin, $0) }
        } else {
            resolved = nil
        }

        guard let (site, roomID) = resolved, isValidRoomID(roomID, platform: site) else { return nil }
        return LiveRoom(platform: site, roomID: roomID, title: "直播间 \(roomID)", streamer: site.name)
    }

    private static func parseBilibili(components: [String], query: [String: String]) -> String? {
        if components.count == 1 { return components[0] }
        if components.count == 2, ["blanc", "h5", "newh5"].contains(components[0].lowercased()) {
            return components[1]
        }
        if components.isEmpty || ["blanc", "h5", "newh5"].contains(components[0].lowercased()) {
            return query["room_id"] ?? query["roomid"]
        }
        return nil
    }

    private static func parseHuya(components: [String], query: [String: String]) -> String? {
        if components.isEmpty {
            return query["roomid"] ?? query["room_id"]
        }
        if components.count == 1 {
            let raw = components[0]
            let stripped = raw.lowercased().hasSuffix(".html") ? String(raw.dropLast(5)) : raw
            let lower = stripped.lowercased()
            if lower == "l" { return query["roomid"] ?? query["room_id"] }
            guard !["g", "v", "video", "index", "cache.php"].contains(lower) else { return nil }
            return stripped
        }
        return nil
    }

    private static func parseDouyu(components: [String], query: [String: String]) -> String? {
        if let rid = query["rid"] ?? query["room_id"], !rid.isEmpty { return rid }
        if components.count == 1 { return components[0] }
        if components.count == 2, ["room", "beta"].contains(components[0].lowercased()) {
            return components[1]
        }
        return nil
    }

    private static func parseDouyinLive(components: [String], query: [String: String]) -> String? {
        if components.count == 1 { return components[0] }
        if let reflow = parseDouyinReflow(components: components) { return reflow }
        return query["web_rid"] ?? query["room_id"]
    }

    private static func parseDouyinShare(components: [String], query: [String: String]) -> String? {
        if let reflow = parseDouyinReflow(components: components) { return reflow }
        if components.count == 2, components[0].lowercased() == "live" { return components[1] }
        if components.count == 3, ["follow", "share"].contains(components[0].lowercased()), components[1].lowercased() == "live" {
            return components[2]
        }
        return query["web_rid"] ?? query["room_id"]
    }

    private static func parseDouyinReflow(components: [String]) -> String? {
        let lower = components.map { $0.lowercased() }
        if lower.count == 3, lower[0] == "webcast", lower[1] == "reflow" { return components[2] }
        if lower.count == 4, lower[0] == "douyin", lower[1] == "webcast", lower[2] == "reflow" { return components[3] }
        return nil
    }

    private static func matchesDomain(_ host: String, _ domain: String) -> Bool {
        host == domain || host.hasSuffix("." + domain)
    }

    private static func isValidRoomID(_ roomID: String, platform: LivePlatform) -> Bool {
        guard !roomID.isEmpty,
              roomID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              !["directory", "search", "category", "all"].contains(roomID.lowercased()) else {
            return false
        }
        return platform == .huya || roomID.allSatisfy { $0.isASCII && $0.isNumber }
    }
}
