import XCTest
import JLiveCore
@testable import JLive

@MainActor
final class BrowseModelTests: XCTestCase {
    func testDouyinRecommendationsAndPaginationAppearInBrowse() async {
        let provider = BrowseProvider(platform: .douyin)
        let model = BrowseModel(service: LiveService(providers: [provider]))
        model.selectedPlatform = .douyin
        await model.load(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["1"])
        XCTAssertTrue(model.hasMore)
        await model.loadMore(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["1", "2"])
        XCTAssertFalse(model.hasMore)
        XCTAssertTrue(model.issues.isEmpty)
    }

    func testCombinedSearchIncludesDouyin() async {
        let bili = BrowseProvider(platform: .bilibili)
        let douyin = BrowseProvider(platform: .douyin)
        let model = BrowseModel(service: LiveService(providers: [bili, douyin]), platform: nil)
        model.keyword = "主播"
        await model.load(isSearch: true)
        XCTAssertEqual(model.rooms.map(\.platform), [.bilibili, .douyin])
        let calls = await douyin.searches
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(model.issues.isEmpty)
    }

    func testSelectingDouyinSearchReplacesEarlierResults() async {
        let bili = BrowseProvider(platform: .bilibili)
        let douyin = BrowseProvider(platform: .douyin)
        let model = BrowseModel(service: LiveService(providers: [bili, douyin]), platform: nil)
        model.keyword = "主播"
        await model.loadIfNeeded(isSearch: true)
        XCTAssertFalse(model.rooms.isEmpty)
        model.selectedPlatform = .douyin
        await model.loadIfNeeded(isSearch: true)
        XCTAssertEqual(model.rooms.map(\.platform), [.douyin])
        XCTAssertFalse(model.isLoading)
        let calls = await douyin.searches
        XCTAssertEqual(calls, 2)
    }

    func testLoginRequiredPreservesOtherPlatformsResultsAndClearCacheReloads() async {
        let bili = BrowseProvider(platform: .bilibili)
        let douyin = LoginRequiredProvider()
        let model = BrowseModel(service: LiveService(providers: [bili, douyin]), platform: nil)
        model.keyword = "游戏"
        await model.loadIfNeeded(isSearch: true)
        XCTAssertEqual(model.rooms.map(\.platform), [.bilibili])
        XCTAssertEqual(model.issues.first?.platform, .douyin)
        XCTAssertEqual(model.issues.first?.requiresLogin, true)

        // Switching platforms and returning after login must not serve the stale login-required snapshot.
        await douyin.setLoggedIn(true)
        model.clearCache()
        await model.loadIfNeeded(isSearch: true)
        XCTAssertEqual(model.rooms.map(\.platform), [.bilibili, .douyin])
        XCTAssertTrue(model.issues.isEmpty)

        model.keyword = ""
        await model.load(isSearch: true)
        XCTAssertTrue(model.issues.isEmpty)
        XCTAssertTrue(model.rooms.isEmpty)
    }

    func testReturningToALoadedListDoesNotRequestItAgainUntilItExpires() async {
        var date = Date(timeIntervalSince1970: 0)
        let bili = BrowseProvider(platform: .bilibili)
        let huya = BrowseProvider(platform: .huya)
        let model = BrowseModel(service: LiveService(providers: [bili, huya]), now: { date })
        model.selectedPlatform = .bilibili
        await model.loadIfNeeded(isSearch: false)
        await model.loadMore(isSearch: false)
        // Coming back from another tab or a live room runs the page task again.
        await model.loadIfNeeded(isSearch: false)
        var calls = await bili.recommendationCalls
        XCTAssertEqual(calls, 2, "第一页和加载更多各一次")

        model.selectedPlatform = .huya
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.platform), [.huya])
        model.selectedPlatform = .bilibili
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["1", "2"], "切回平台时保留已加载的分页")
        XCTAssertFalse(model.hasMore)
        calls = await bili.recommendationCalls
        XCTAssertEqual(calls, 2)

        date += BrowseModel.cacheLifetime + 1
        await model.loadIfNeeded(isSearch: false)
        calls = await bili.recommendationCalls
        XCTAssertEqual(calls, 3, "过期后重新请求")
        XCTAssertEqual(model.rooms.first?.title, "直播3")
    }

    func testExpiredPlatformCacheStaysVisibleWhileItIsUpdated() async {
        var date = Date(timeIntervalSince1970: 0)
        let bili = BrowseProvider(platform: .bilibili)
        let huya = BrowseProvider(platform: .huya)
        let model = BrowseModel(service: LiveService(providers: [bili, huya]), now: { date })
        model.selectedPlatform = .bilibili
        await model.loadIfNeeded(isSearch: false)
        model.selectedPlatform = .huya
        await model.loadIfNeeded(isSearch: false)

        date += BrowseModel.cacheLifetime + 1
        await bili.hold()
        model.selectedPlatform = .bilibili
        let update = Task { await model.loadIfNeeded(isSearch: false) }
        while await !bili.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.rooms.map(\.platform), [.bilibili])
        XCTAssertEqual(model.rooms.first?.title, "直播1", "过期缓存先显示，更新期间不清空")
        await bili.release()
        await update.value
        XCTAssertEqual(model.rooms.first?.title, "直播2")
    }

    func testRefreshKeepsTheListOnScreenAndFinishesWhenTheGestureIsCancelled() async {
        let provider = BrowseProvider(platform: .bilibili)
        let model = BrowseModel(service: LiveService(providers: [provider]))
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.first?.title, "直播1")

        await provider.hold()
        let refresh = Task { await model.refresh(isSearch: false) }
        while await !provider.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.rooms.first?.title, "直播1", "刷新期间保留原列表")
        XCTAssertTrue(model.isRefreshing)
        // SwiftUI cancels the refresh action when the page re-renders during the pull.
        refresh.cancel()
        await provider.release()
        await refresh.value
        XCTAssertEqual(model.rooms.first?.title, "直播2")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isLoading)
    }

    func testFailedRefreshKeepsTheListAndFailuresAreNotCached() async {
        let provider = BrowseProvider(platform: .bilibili)
        let model = BrowseModel(service: LiveService(providers: [provider]))
        await model.loadIfNeeded(isSearch: false)
        await provider.setFailing(true)
        await model.refresh(isSearch: false)
        XCTAssertEqual(model.rooms.first?.title, "直播1")
        XCTAssertEqual(model.issues.map(\.platform), [.bilibili])

        let empty = BrowseModel(service: LiveService(providers: [provider]))
        await empty.loadIfNeeded(isSearch: false)
        XCTAssertTrue(empty.rooms.isEmpty)
        XCTAssertTrue(empty.hasLoaded)
        XCTAssertEqual(empty.issues.count, 1)
        await provider.setFailing(false)
        await empty.loadIfNeeded(isSearch: false)
        XCTAssertFalse(empty.rooms.isEmpty, "失败的结果不缓存，回到页面时重试")
        XCTAssertTrue(empty.issues.isEmpty)
    }

    func testCategorySelectionAndPaginationAreCachedSeparatelyForEachPlatform() async {
        let bili = BrowseProvider(platform: .bilibili)
        let huya = BrowseProvider(platform: .huya)
        let model = BrowseModel(service: LiveService(providers: [bili, huya]))
        let game = LiveCategory(platform: .bilibili, categoryID: "86", parentID: "2", name: "英雄联盟")
        let music = LiveCategory(platform: .bilibili, categoryID: "235", parentID: "3", name: "音乐")
        let huyaGame = LiveCategory(platform: .huya, categoryID: "1", parentID: "1", name: "英雄联盟")
        await model.loadIfNeeded(isSearch: false)
        model.selectedCategory = game
        await model.loadIfNeeded(isSearch: false)
        await model.loadMore(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["86-1", "86-2"])
        model.selectedCategory = music
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["235-1"])
        model.selectedPlatform = .huya
        XCTAssertNil(model.selectedCategory)
        model.selectedCategory = game
        XCTAssertNil(model.selectedCategory, "不能把其他平台的分区传给当前平台")
        model.selectedCategory = huyaGame
        await model.loadIfNeeded(isSearch: false)
        model.selectedPlatform = .bilibili
        XCTAssertEqual(model.selectedCategory, music)
        await model.loadIfNeeded(isSearch: false)
        model.selectedCategory = game
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["86-1", "86-2"])
        XCTAssertFalse(model.hasMore)
        let calls = await bili.categoryCalls
        XCTAssertEqual(calls, ["86:1", "86:2", "235:1"])
        model.selectedCategory = nil
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["1"])
        let recommendations = await bili.recommendationCalls
        XCTAssertEqual(recommendations, 1, "推荐列表也独立缓存")
    }

    func testCategoryRefreshKeepsItsListAndOldRequestsCannotReplaceANewSelection() async {
        let provider = BrowseProvider(platform: .bilibili)
        let model = BrowseModel(service: LiveService(providers: [provider]))
        let game = LiveCategory(platform: .bilibili, categoryID: "86", parentID: "2", name: "英雄联盟")
        model.selectedCategory = game
        await model.loadIfNeeded(isSearch: false)
        await provider.hold()
        let refresh = Task { await model.refresh(isSearch: false) }
        while await !provider.isWaiting { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.rooms.map(\.roomID), ["86-1"])
        model.selectedCategory = nil
        // Release only the provider's holding flag; the old response remains suspended.
        await provider.allowNewRequests()
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["1"])
        await provider.release()
        await refresh.value
        XCTAssertEqual(model.rooms.map(\.roomID), ["1"], "旧分区的刷新不能覆盖新选择")
        model.selectedCategory = game
        await model.loadIfNeeded(isSearch: false)
        XCTAssertEqual(model.rooms.map(\.roomID), ["86-1"])
        let calls = await provider.categoryCalls
        XCTAssertEqual(calls.count, 2, "旧请求不能删除已有分区缓存")
    }
}

private actor LoginRequiredProvider: LiveProvider {
    nonisolated let platform = LivePlatform.douyin
    private var loggedIn = false
    func setLoggedIn(_ value: Bool) { loggedIn = value }
    func recommendations(page: Int) async throws -> RoomPage { RoomPage(rooms: [], hasMore: false) }
    func search(keyword: String, page: Int) async throws -> RoomPage {
        guard loggedIn else { throw LiveError.loginRequired(.douyin) }
        return RoomPage(rooms: [LiveRoom(platform: .douyin, roomID: "99", title: "抖音直播", streamer: "抖音主播", isLive: true)], hasMore: false)
    }
}

private actor BrowseProvider: LiveProvider {
    nonisolated let platform: LivePlatform
    var searches = 0
    var recommendationCalls = 0
    var categoryCalls: [String] = []
    private var failing = false
    private var holding = false
    private var gate: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { gate != nil }

    init(platform: LivePlatform) { self.platform = platform }

    func setFailing(_ value: Bool) { failing = value }
    func hold() { holding = true }
    func allowNewRequests() { holding = false }
    func release() {
        holding = false
        gate?.resume()
        gate = nil
    }

    func recommendations(page: Int) async throws -> RoomPage {
        recommendationCalls += 1
        let call = recommendationCalls
        if holding { await withCheckedContinuation { gate = $0 } }
        if failing { throw LiveError.http(503) }
        return RoomPage(rooms: [LiveRoom(platform: platform, roomID: String(page), title: "直播\(call)", streamer: "主播", isLive: true)], hasMore: page < 2)
    }
    func search(keyword: String, page: Int) async throws -> RoomPage {
        searches += 1
        return try await recommendations(page: page)
    }
    func categoryRooms(category: LiveCategory, page: Int) async throws -> RoomPage {
        categoryCalls.append("\(category.categoryID):\(page)")
        if holding { await withCheckedContinuation { gate = $0 } }
        if failing { throw LiveError.http(503) }
        return RoomPage(rooms: [LiveRoom(platform: platform, roomID: "\(category.categoryID)-\(page)", title: category.name, streamer: "主播", isLive: true)], hasMore: page < 2)
    }
}
