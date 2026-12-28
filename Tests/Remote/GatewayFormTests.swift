import XCTest
@testable import VenusSyncCore

final class GatewayFormTests: XCTestCase {
    let origin = URL(string: "https://reader.example")!

    func testOnlyGatewayAuthorizationRoutesAreFollowed() {
        for path in ["/oauth2/login/qwe45", "/oauth2/authorize?state=abc", "/oauth2/authorize/a_b-4", "/oauth2/reset", "/oauth2/callback?code=test"] {
            XCTAssertTrue(GatewayForm.allowed(URL(string: path, relativeTo: origin)!.absoluteURL, origin: origin))
        }
        for url in ["https://elsewhere.example/oauth2/login/abc", "http://reader.example/oauth2/reset",
                    "https://reader.example:8888/oauth2/reset", "https://x@reader.example/oauth2/reset",
                    "https://reader.example/oauth2/account", "https://reader.example/oauth2/login/a/b",
                    "https://reader.example/oauth2/reset#fragment"] {
            XCTAssertFalse(GatewayForm.allowed(URL(string: url)!, origin: origin))
        }
    }

    func testFormStatusAndVerificationSteps() throws {
        let path = origin.appendingPathComponent("oauth2/login/mock")
        let login = try GatewayForm(html: """
        <h1>登录</h1><input name="csrf" value="fixture">
        <p role="alert">登录失败</p><button name="intent" value="register">申请注册</button>
        """, url: path)
        XCTAssertTrue(login.registration)
        XCTAssertEqual(login.error, "登录失败")
        XCTAssertEqual(login.csrf, "fixture")
        for mode in [GatewayForm.Mode.bind, .reset, .register] {
            let form = try GatewayForm(html: """
            <h1>\(mode.rawValue)</h1><input name="csrf" value="fixture">
            <input name="email" type="email" value="test@example.org" readonly>
            <input name="code"><button data-mail-wait="59">重新发送</button>
            """, url: mode == .reset ? origin.appendingPathComponent("oauth2/reset") : path)
            XCTAssertTrue(form.sent)
            XCTAssertTrue(form.fixed)
            XCTAssertEqual(form.mode, mode)
            XCTAssertEqual(form.email, "test@example.org")
            XCTAssertGreaterThan(form.wait.timeIntervalSinceNow, 55)
        }
        XCTAssertThrowsError(try GatewayForm(html: "<h1>登录</h1>", url: path))
        XCTAssertThrowsError(try GatewayForm(html: "<h1>登录</h1><input name=\"csrf\" value=\"fixture\">", url: origin))
        XCTAssertEqual(try GatewayForm(html: "<h1>密码已重置</h1>", url: path).mode, .changed)
        XCTAssertEqual(try GatewayForm(html: "<h1>申请已提交</h1>", url: path).mode, .registered)
    }

    func testFormEncodingKeepsPlusAndFieldSeparators() {
        let data = GatewayForm.encode(["field":"a+ &=%#中","value":"2"])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "field=a%2B%20%26%3D%25%23%E4%B8%AD&value=2")
    }
}
