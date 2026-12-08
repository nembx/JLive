import XCTest
import JLiveCore
@testable import JLive

@MainActor
final class DouyinSessionTests: XCTestCase {
    func testExtractsValidDouyinCookiesAndPrefersWWWDomain() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cookies = try [
            makeCookie(domain: ".douyin.com", name: "sessionid", value: "root-session", expires: now.addingTimeInterval(3600)),
            makeCookie(domain: "www.douyin.com", name: "sessionid", value: "www-session", expires: now.addingTimeInterval(3600)),
            makeCookie(domain: ".douyin.com", name: "ttwid", value: "guest-ttwid", expires: now.addingTimeInterval(3600)),
            makeCookie(domain: ".douyin.com", name: "expired", value: "old", expires: now.addingTimeInterval(-10)),
            makeCookie(domain: "fakedouyin.com", name: "evil", value: "bad", expires: now.addingTimeInterval(3600))
        ]
        let credentials = try XCTUnwrap(DouyinSession.credentials(from: cookies, now: now))
        XCTAssertTrue(credentials.cookie.contains("sessionid=www-session"))
        XCTAssertFalse(credentials.cookie.contains("root-session"))
        XCTAssertTrue(credentials.cookie.contains("ttwid=guest-ttwid"))
        XCTAssertFalse(credentials.cookie.contains("expired="))
        XCTAssertFalse(credentials.cookie.contains("evil="))
    }

    func testAcceptsSessionIDSSAndRejectsMissingOrForeignSessions() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let validSS = try [
            makeCookie(domain: "douyin.com", name: "sessionid_ss", value: "ss-token", expires: now.addingTimeInterval(3600))
        ]
        XCTAssertEqual(DouyinSession.credentials(from: validSS, now: now)?.cookie, "sessionid_ss=ss-token")

        let guestOnly = try [
            makeCookie(domain: ".douyin.com", name: "ttwid", value: "guest", expires: now.addingTimeInterval(3600))
        ]
        XCTAssertNil(DouyinSession.credentials(from: guestOnly, now: now))

        let expiredSession = try [
            makeCookie(domain: ".douyin.com", name: "sessionid", value: "old", expires: now.addingTimeInterval(-1))
        ]
        XCTAssertNil(DouyinSession.credentials(from: expiredSession, now: now))

        let foreign = try [
            makeCookie(domain: "fakedouyin.com", name: "sessionid", value: "bad", expires: now.addingTimeInterval(3600))
        ]
        XCTAssertNil(DouyinSession.credentials(from: foreign, now: now))
    }

    private func makeCookie(domain: String, name: String, value: String, expires: Date) throws -> HTTPCookie {
        try XCTUnwrap(HTTPCookie(properties: [
            .domain: domain, .path: "/", .name: name, .value: value, .expires: expires
        ]))
    }
}
