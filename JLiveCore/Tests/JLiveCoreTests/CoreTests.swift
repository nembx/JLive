import Foundation
import Testing
@testable import JLiveCore

struct CoreTests {
    @Test func wbiKnownSignature() throws {
        let query = try WBISigner.sign(
            ["foo": "114", "bar": "514", "baz": "1919810"],
            imageKey: "7cd084941338484aae1ad9425b84077c",
            subKey: "4932caff0ff746eab6f01bf08b70ac45", timestamp: 1_702_204_169
        )
        // Independently calculated with Python hashlib + urllib.parse.urlencode.
        #expect(query["w_rid"] == "6149fdadf571698ca7e6a567265cd0ee")
        #expect(query["wts"] == "1702204169")
    }

    @Test func wbiFiltersSpecialCharactersAndRejectsBadKeys() throws {
        let query = try WBISigner.sign(
            ["keyword": "hello!'()* world"], imageKey: String(repeating: "a", count: 32),
            subKey: String(repeating: "b", count: 32), timestamp: 100
        )
        #expect(query["keyword"] == "hello world")
        #expect(throws: LiveError.self) {
            try WBISigner.sign([:], imageKey: "bad", subKey: "bad", timestamp: 1)
        }
    }

    @Test func aggregateKeepsWorkingPlatformAndSeparatesRoomIDs() async throws {
        let bili = room(.bilibili, "100")
        let huya = room(.huya, "100")
        let service = LiveService(providers: [
            StubProvider(platform: .bilibili, rooms: [bili, bili], hasMore: true),
            StubProvider(platform: .huya, rooms: [huya]),
            StubProvider(platform: .douyu, fails: true)
        ])
        let result = try await service.discover(platforms: [.bilibili, .huya, .douyu])
        #expect(result.rooms.map(\.id) == ["bilibili:100", "huya:100"])
        #expect(result.issues.map(\.platform) == [.douyu])
        #expect(result.platformsWithMore == [.bilibili])
    }

    @Test func cancelledAggregationDoesNotPublishResults() async {
        let service = LiveService(providers: [StubProvider(platform: .huya)])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.discover(platforms: [.huya])
        }
        do {
            _ = try await task.value
            Issue.record("A cancelled request must not publish results")
        } catch { #expect(error is CancellationError) }
    }

    @Test func hlsParserSkipsFLVAndHEVCAndPrefersNormalCDNs() throws {
        let data = try json("""
        {"playurl_info":{"playurl":{
          "g_qn_desc":[{"qn":10000,"desc":"原画"},{"qn":400,"desc":"蓝光"},{"qn":80,"desc":"流畅"}],
          "stream":[
            {"protocol_name":"http_stream","format":[{"codec":[{"codec_name":"avc","base_url":"/live.flv","url_info":[{"host":"https://flv.example.com","extra":""}]}]}]},
            {"protocol_name":"http_hls","format":[{"codec":[
              {"codec_name":"hevc","base_url":"/hevc.m3u8","url_info":[{"host":"https://hevc.example.com","extra":""}]},
              {"codec_name":"avc","current_qn":400,"accept_qn":[400,80],"base_url":"/live.m3u8","url_info":[
                {"host":"https://mcdn.example.com","extra":"?token=abc"},
                {"host":"https://normal.example.com","extra":"?token=xyz"},
                {"host":"https://normal.example.com","extra":"?token=xyz"}
              ]}
            ]}]}
          ]
        }}}
        """)
        let info = try BilibiliProvider.parsePlayback(data, headers: [:])
        #expect(info.lines.count == 2)
        #expect(info.lines.first?.url.absoluteString == "https://normal.example.com/live.m3u8?token=xyz")
        #expect(info.qualities.map(\.id) == [400, 80])
        #expect(info.currentQuality == 400)
    }

    @Test func hlsParserRejectsEmptyOrFLVOnlyPayload() throws {
        #expect(throws: LiveError.self) { try BilibiliProvider.parsePlayback(try json("{}"), headers: [:]) }
    }

    @Test func nativePlaybackPrefersFMP4OverTS() throws {
        let data = try json("""
        {"playurl_info":{"playurl":{"stream":[{"protocol_name":"http_hls","format":[
          {"format_name":"ts","codec":[{"codec_name":"avc","base_url":"/live.m3u8","url_info":[{"host":"https://ts.example.com","extra":""}]}]},
          {"format_name":"fmp4","codec":[{"codec_name":"avc","base_url":"/index.m3u8","url_info":[{"host":"https://fmp4.example.com","extra":""}]}]}
        ]}]}}}
        """)
        let result = try BilibiliProvider.parsePlayback(data, headers: [:])
        #expect(result.lines.first?.url.host == "fmp4.example.com")
        #expect(result.lines.count == 2)
    }

    @Test func currentQualityMatchesThePreferredStreamAndFallbackLines() throws {
        let data = try json("""
        {"playurl_info":{"playurl":{
          "g_qn_desc":[{"qn":10000,"desc":"原画"},{"qn":400,"desc":"蓝光"},{"qn":250,"desc":"超清"}],
          "stream":[{"protocol_name":"http_hls","format":[
            {"format_name":"fmp4","codec":[{"codec_name":"avc","current_qn":10000,"accept_qn":[10000,400,250],"base_url":"/original.m3u8","url_info":[{"host":"https://fmp4.example.com","extra":""}]}]},
            {"format_name":"ts","codec":[{"codec_name":"avc","current_qn":250,"accept_qn":[250],"base_url":"/ultra.m3u8","url_info":[{"host":"https://ts.example.com","extra":""}]}]}
          ]}]
        }}}
        """)
        let info = try BilibiliProvider.parsePlayback(data, headers: [:])
        #expect(info.lines.first?.url.path == "/original.m3u8")
        #expect(info.currentQuality == 10000, "标签必须对应实际选择的首条播放线路")
        #expect(info.lines.allSatisfy { $0.url.path == "/original.m3u8" }, "备用线路也必须保持同一画质")
        let requested = try BilibiliProvider.parsePlayback(data, headers: [:], requestedQuality: 250)
        #expect(requested.currentQuality == 250, "存在请求画质的格式时应选择对应流")
        #expect(requested.lines.map(\.url.path) == ["/ultra.m3u8"])
        #expect(requested.qualities.map(\.id) == [250])
    }

    @Test func bilibiliGuestQualityNoticeMatchesTheReturnedStream() throws {
        let data = try json(#"{"playurl_info":{"playurl":{"g_qn_desc":[{"qn":400,"desc":"蓝光"},{"qn":250,"desc":"超清"}],"stream":[{"protocol_name":"http_hls","format":[{"format_name":"fmp4","codec":[{"codec_name":"avc","current_qn":250,"accept_qn":[400,250],"base_url":"/ultra.m3u8","url_info":[{"host":"https://cdn.example.com","extra":""}]}]}]}]}}}"#)
        let info = try BilibiliProvider.parsePlayback(data, headers: [:], requestedQuality: 400, isGuest: true)
        #expect(info.currentQuality == 250)
        #expect(info.qualityNotice?.contains("本次返回超清") == true)
        #expect(info.qualityNotice?.contains("登录") == true)
        let signedIn = try BilibiliProvider.parsePlayback(data, headers: [:], requestedQuality: 400)
        #expect(signedIn.qualityNotice?.contains("未提供所选画质") == true)
        #expect(signedIn.qualityNotice?.contains("登录") == false)
    }

    @Test func bilibiliKeepsHighQualityHEVCAndFLVWhenThePlayerSupportsThem() throws {
        let data = try json(#"{"playurl_info":{"playurl":{"g_qn_desc":[{"qn":10000,"desc":"原画"},{"qn":400,"desc":"蓝光"},{"qn":250,"desc":"超清"}],"stream":[{"protocol_name":"http_hls","format":[{"format_name":"fmp4","codec":[{"codec_name":"avc","current_qn":250,"accept_qn":[400,250],"base_url":"/ultra.m3u8","url_info":[{"host":"https://cdn.example.com","extra":""}]},{"codec_name":"hevc","current_qn":10000,"accept_qn":[10000,400,250],"base_url":"/original.m3u8","url_info":[{"host":"https://cdn.example.com","extra":""}]}]}]},{"protocol_name":"http_stream","format":[{"format_name":"flv","codec":[{"codec_name":"avc","current_qn":10000,"accept_qn":[10000,400,250],"base_url":"/original.flv","url_info":[{"host":"https://cdn.example.com","extra":""}]}]}]}]}}}"#)
        let info = try BilibiliProvider.parsePlayback(data, headers: [:], requestedQuality: 10000, allowsAlternativeFormats: true)
        #expect(info.currentQuality == 10000)
        #expect(info.lines.map(\.url.path) == ["/original.m3u8", "/original.flv"])
        #expect(info.qualities.map(\.id) == [10000, 400, 250])
        let fallback = try BilibiliProvider.parsePlayback(data, headers: [:], requestedQuality: 400, allowsAlternativeFormats: true)
        #expect(fallback.currentQuality == 250)
        #expect(fallback.lines.map(\.url.path) == ["/ultra.m3u8"])
    }

    @Test func douyuListExcludesPromotionsAndMapsNumericID() async throws {
        let client = StubClient(response: try json("""
        {"error":0,"data":{"pgcnt":3,"rl":[
          {"type":2,"rid":999,"rn":"广告"},
          {"type":1,"rid":36252,"rn":"游戏直播","nn":"主播","ol":49697,"rs16":"//images.example.com/cover.jpg","c2name":"游戏"}
        ]}}
        """))
        let result = try await DouyuProvider(client: client).recommendations(page: 1)
        #expect(result.rooms.count == 1)
        #expect(result.rooms.first?.roomID == "36252")
        #expect(result.rooms.first?.coverURL?.scheme == "https")
        #expect(result.hasMore)
    }

    @Test func huyaListNormalizesHTTPArtworkAndHandlesLastPage() async throws {
        let client = StubClient(response: try json("""
        {"status":200,"data":{"page":2,"totalPage":2,"datas":[
          {"profileRoom":"998","introduction":"","roomName":"直播标题","nick":"楚河","totalCount":"5500797","screenshot":"http://images.example.com/cover.jpg"}
        ]}}
        """))
        let result = try await HuyaProvider(client: client).recommendations(page: 2)
        #expect(result.rooms.first?.title == "直播标题")
        #expect(result.rooms.first?.coverURL?.scheme == "https")
        #expect(!result.hasMore)
    }

    @Test func changedPlatformPayloadIsReportedInsteadOfEmptySuccess() async throws {
        let client = StubClient(response: try json("{\"error\":0,\"data\":{\"new_list\":[]}}"))
        do {
            _ = try await DouyuProvider(client: client).recommendations(page: 1)
            Issue.record("A missing list must be reported as an API format change")
        } catch { #expect(error is LiveError) }
    }

    @Test func roomLinksHandleCanonicalAndMobileURLs() throws {
        #expect(try RoomLinkParser.parse("https://live.bilibili.com/blanc/123?from=share").roomID == "123")
        #expect(try RoomLinkParser.parse("https://live.bilibili.com/h5/456").roomID == "456")
        #expect(try RoomLinkParser.parse("https://m.huya.com/chuhe").platform == .huya)
        #expect(try RoomLinkParser.parse("https://www.huya.com/chuhe.html").roomID == "chuhe")
        #expect(try RoomLinkParser.parse("36252", platform: .douyu).webURL.absoluteString == "https://www.douyu.com/36252")
        #expect(try RoomLinkParser.parse("https://www.douyu.com/topic/LOL?rid=36252").roomID == "36252")
        #expect(try RoomLinkParser.parse("https://m.douyu.com/room/36252").roomID == "36252")
        #expect(try RoomLinkParser.parse("https://live.douyin.com/80017709309").platform == .douyin)
        #expect(try RoomLinkParser.parse("https://www.douyin.com/follow/live/80017709309").roomID == "80017709309")
        #expect(try RoomLinkParser.parse("https://webcast.amemv.com/douyin/webcast/reflow/7376429659866598196?u_code=abc").roomID == "7376429659866598196")
        #expect(try RoomLinkParser.parse("live.douyin.com/80017709309").roomID == "80017709309")
        #expect(try RoomLinkParser.parse("jlive://douyin/80017709309").platform == .douyin)
    }

    @Test func roomLinksExtractURLsFromShareTextAndZeroWidthCharacters() throws {
        let douyinShare = "\u{200B}【主播正在直播】https://live.douyin.com/80017709309?enter_from=share，点击链接直接看！"
        let douyin = try RoomLinkParser.parse(douyinShare)
        #expect(douyin.platform == .douyin)
        #expect(douyin.roomID == "80017709309")

        let bilibiliShare = "快来看这个直播间 https://live.bilibili.com/123456\n超好看"
        let bili = try RoomLinkParser.parse(bilibiliShare)
        #expect(bili.platform == .bilibili)
        #expect(bili.roomID == "123456")

        let douyinShort = "8- 长按复制此条消息，打开抖音搜索 https://v.douyin.com/iYxxxxxx/复制此链接"
        #expect(RoomLinkParser.shortLinkURL(from: douyinShort)?.absoluteString == "https://v.douyin.com/iYxxxxxx/")
        #expect(RoomLinkParser.shortLinkURL(from: "http://b23.tv/abc123")?.absoluteString == "https://b23.tv/abc123")
        #expect(RoomLinkParser.shortLinkURL(from: "https://evil.example/abc") == nil)
    }

    @Test func resolveRoomLinkExpandsShortLinksAndRejectsUnknownDestinations() async throws {
        let service = LiveService(providers: []) { url in
            if url.host == "v.douyin.com" {
                return URL(string: "https://webcast.amemv.com/douyin/webcast/reflow/7376429659866598196?sec_user_id=1")!
            }
            if url.host == "b23.tv" {
                return URL(string: "https://live.bilibili.com/778899?share_source=copy_link")!
            }
            return URL(string: "https://www.douyin.com/user/not_a_live")!
        }

        let douyin = try await service.resolveRoomLink("打开抖音看直播 https://v.douyin.com/iYxxxxxx/ 复制此链接")
        #expect(douyin.platform == .douyin)
        #expect(douyin.roomID == "7376429659866598196")

        let bili = try await service.resolveRoomLink("【直播间】https://b23.tv/abc123")
        #expect(bili.platform == .bilibili)
        #expect(bili.roomID == "778899")

        await #expect(throws: LiveError.self) {
            _ = try await service.resolveRoomLink("https://v.douyu.com/unknown")
        }
    }

    @Test(arguments: [
        "https://www.huya.com.evil.example/123", "https://evilhuya.com/123",
        "https://www.douyu.com/directory", "https://live.bilibili.com/not_a_room",
        "https://www.huya.com/", "ftp://www.huya.com/123", "https://www.huya.com/a/b",
        "https://www.douyin.com/user/MS4wLjABAAAA123"
    ]) func invalidRoomLinksAreRejected(input: String) {
        #expect(throws: LiveError.self) { try RoomLinkParser.parse(input) }
    }

    private func room(_ platform: LivePlatform, _ id: String) -> LiveRoom {
        LiveRoom(platform: platform, roomID: id, title: "标题", streamer: "主播")
    }

    private func json(_ source: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(source.utf8))
    }
}

private struct StubClient: HTTPRequesting {
    let response: JSONValue
    func get(_ url: URL, headers: [String: String]) async throws -> JSONValue { response }
}

private struct StubProvider: LiveProvider {
    let platform: LivePlatform
    var rooms: [LiveRoom] = []
    var hasMore = false
    var fails = false
    func recommendations(page: Int) async throws -> RoomPage {
        if fails { throw LiveError.http(503) }
        return RoomPage(rooms: rooms, hasMore: hasMore)
    }
    func search(keyword: String, page: Int) async throws -> RoomPage { try await recommendations(page: page) }
}
