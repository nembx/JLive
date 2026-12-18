import Foundation
import Testing
@testable import JLiveCore

struct DouyinQRLoginTests {
    @Test func codeKeepsConfirmationURLAndBuildsDouyinAppURL() throws {
        let response = try json(#"""
        {
            "message": "success",
            "data": {
                "error_code": 0,
                "token": "tok-123",
                "qrcode": "aGVsbG8=",
                "qrcode_index_url": "https://api.amemv.com/ucenter_web/app/aweme/scan_login/index?token=tok-123&next=1"
            }
        }
        """#)
        let code = try DouyinQRLogin.code(from: response)
        #expect(code.token == "tok-123")
        #expect(code.imageBase64 == "aGVsbG8=")
        #expect(code.url?.host == "api.amemv.com")
        #expect(code.appURL?.absoluteString == "snssdk1128://webview?url=https%3A%2F%2Fapi.amemv.com%2Fucenter_web%2Fapp%2Faweme%2Fscan_login%2Findex%3Ftoken%3Dtok-123%26next%3D1")
    }

    @Test func codeAllowsBase64ImageWithoutIndexURL() throws {
        let response = try json(#"{"message":"success","data":{"error_code":0,"token":"tok-img","qrcode":"aGVsbG8="}}"#)
        let code = try DouyinQRLogin.code(from: response)
        #expect(code.token == "tok-img")
        #expect(code.url == nil)
        #expect(code.appURL == nil)
        #expect(code.imageBase64 == "aGVsbG8=")
    }

    @Test func codeRejectsErrorsAndUntrustedURLs() throws {
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"error","data":{"error_code":1105,"description":"请完成安全验证"}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"success","data":{"error_code":1105,"description":"操作过于频繁","token":"tok","qrcode":"aGVsbG8="}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"error_code":1001,"description":"服务异常","data":{}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"success","data":{"token":"tok","qrcode_index_url":"https://fakedouyin.com/scan"}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"success","data":{"token":"tok","qrcode_index_url":"http://www.douyin.com/scan"}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"success","data":{"token":"","qrcode":"aGVsbG8="}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.code(from: try json(#"{"message":"success","data":{"token":"tok"}}"#))
        }
    }

    @Test func stateParsesStringAndNumericStatusesAndFiltersRedirects() throws {
        func state(_ status: String, redirect: String = "") throws -> DouyinQRLogin.State {
            try DouyinQRLogin.state(from: try json(#"{"message":"success","data":{"error_code":0,"status":\#(status),"redirect_url":"\#(redirect)"}}"#))
        }
        #expect(try state(#""new""#) == .waiting)
        #expect(try state("1") == .waiting)
        #expect(try state(#""scanned""#) == .scanned)
        #expect(try state("2") == .scanned)
        #expect(try state(#""refused""#) == .refused)
        #expect(try state(#""cancel""#) == .refused)
        #expect(try state("4") == .refused)
        #expect(try state(#""expired""#) == .expired)
        #expect(try state("5") == .expired)

        let trustedRedirect = URL(string: "https://www.douyin.com/passport/web/login_redirect/?ticket=abc")!
        #expect(try state(#""confirmed""#, redirect: trustedRedirect.absoluteString) == .confirmed(redirectURL: trustedRedirect))
        #expect(try state("3", redirect: "https://evil.example.com/steal") == .confirmed(redirectURL: nil))
        #expect(try state(#""confirmed""#, redirect: "http://www.douyin.com/insecure") == .confirmed(redirectURL: nil))
    }

    @Test func stateSurfacesPlatformDescriptionsAndRejectsInvalidPayloads() throws {
        do {
            _ = try DouyinQRLogin.state(from: try json(#"{"message":"error","data":{"error_code":2003,"description":"登录请求异常，请重试"}}"#))
            Issue.record("Expected platform error")
        } catch let error as LiveError {
            #expect(error.localizedDescription == LiveError.platform("登录请求异常，请重试").localizedDescription)
        }

        #expect(throws: LiveError.self) {
            try DouyinQRLogin.state(from: try json(#"{"message":"success","data":{"error_code":0,"status":"unknown"}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.state(from: try json(#"{"message":"success","data":{}}"#))
        }
        #expect(throws: LiveError.self) {
            try DouyinQRLogin.state(from: try json(#"{"message":"success"}"#))
        }
    }

    @Test func trustedURLAllowsKnownByteDanceDomainsOverHTTPSOnly() {
        #expect(DouyinQRLogin.isTrustedURL(URL(string: "https://www.douyin.com/login_page")!))
        #expect(DouyinQRLogin.isTrustedURL(URL(string: "https://api.amemv.com/ucenter_web/scan")!))
        #expect(DouyinQRLogin.isTrustedURL(URL(string: "https://sso.douyin.com/check_qrconnect/")!))
        #expect(DouyinQRLogin.isTrustedURL(URL(string: "https://iesdouyin.com/share")!))
        #expect(!DouyinQRLogin.isTrustedURL(URL(string: "http://www.douyin.com/login_page")!))
        #expect(!DouyinQRLogin.isTrustedURL(URL(string: "https://fakedouyin.com/login_page")!))
        #expect(!DouyinQRLogin.isTrustedURL(URL(string: "snssdk1128://webview?url=https://www.douyin.com")!))
    }

    private func json(_ source: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(source.utf8))
    }
}
