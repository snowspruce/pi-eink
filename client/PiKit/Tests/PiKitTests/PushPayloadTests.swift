import XCTest
@testable import PiKit

/// APNs push protocol coverage (DeviceInfo.pushEnabled / PushPayload.parse /
/// APIClient /devices/push). The class name contains `ModelsTests` so
/// `swift test --filter ModelsTests` also runs it.
final class ModelsTestsPush: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func bodyObject(_ index: Int = 0) throws -> [String: Any] {
        try TestEnv.jsonObject(from: MockURLProtocol.body(at: index))
    }

    // MARK: - DeviceInfo.pushEnabled

    func testModelsTestsPushDevicePushEnabledDecodesLeniently() throws {
        let enabled = try decode(DeviceInfo.self, #"{"id":"d","pushEnabled":true}"#)
        XCTAssertEqual(enabled.pushEnabled, true)
        let disabled = try decode(DeviceInfo.self, #"{"id":"d","pushEnabled":false}"#)
        XCTAssertEqual(disabled.pushEnabled, false)
        let missing = try decode(DeviceInfo.self, #"{"id":"d"}"#)
        XCTAssertNil(missing.pushEnabled)
        let junk = try decode(DeviceInfo.self, #"{"id":"d","pushEnabled":"maybe"}"#)
        XCTAssertNil(junk.pushEnabled)
        XCTAssertNil(DeviceInfo(id: "d").pushEnabled)
        XCTAssertEqual(missing, DeviceInfo(id: "d", name: "", caps: "", createdAt: nil, current: false))
    }

    // MARK: - PushPayload.parse

    func testModelsTestsPushParsesApproval() throws {
        let userInfo: [AnyHashable: Any] = [
            "aps": [
                "alert": ["title": "需要审批", "body": "rm -rf"],
                "sound": "default",
                "category": "PI_APPROVAL",
                "thread-id": "pi-session-s1",
            ],
            "kind": "approval",
            "sessionId": "01a20000-0000-7000-8000-000000000001",
            "sessionTitle": "Demo",
            "pendingId": "call-1",
            "action": ["type": "approval", "id": "call-1", "approve": "approve", "deny": "deny"],
        ]
        let payload = try XCTUnwrap(PushPayload.parse(userInfo: userInfo))
        XCTAssertEqual(payload.kind, .approval)
        XCTAssertEqual(payload.sessionId, "01a20000-0000-7000-8000-000000000001")
        XCTAssertEqual(payload.sessionTitle, "Demo")
        XCTAssertEqual(payload.pendingId, "call-1")
        XCTAssertEqual(
            payload.action,
            PushAction(type: "approval", id: "call-1", approve: "approve", deny: "deny")
        )
        XCTAssertEqual(payload.category, "PI_APPROVAL")
        XCTAssertFalse(payload.isSilent)
        XCTAssertFalse(payload.isContentAvailable)
    }

    func testModelsTestsPushParsesAskAndBackground() throws {
        let ask = try XCTUnwrap(PushPayload.parse(userInfo: [
            "aps": ["alert": ["title": "等你选择", "body": "Q"], "category": "PI_ASK"],
            "kind": "ask",
            "sessionId": "sess-1",
            "pendingId": "tool-1",
            "questionCount": 2,
            "action": ["type": "ask", "id": "tool-1"],
        ]))
        XCTAssertEqual(ask.kind, .ask)
        XCTAssertEqual(ask.category, "PI_ASK")
        XCTAssertEqual(ask.pendingId, "tool-1")
        XCTAssertEqual(ask.action, PushAction(type: "ask", id: "tool-1"))
        XCTAssertNil(ask.action?.approve)

        let bg = try XCTUnwrap(PushPayload.parse(userInfo: [
            "aps": ["alert": ["title": "后台任务完成", "body": "job completed"]],
            "kind": "bg",
            "sessionId": "sess-1",
            "taskId": "t1",
            "status": "completed",
            "action": ["type": "bg", "id": "t1"],
        ]))
        XCTAssertEqual(bg.kind, .background)
        XCTAssertEqual(bg.sessionId, "sess-1")
        XCTAssertNil(bg.category)
        XCTAssertFalse(bg.isSilent)
    }

    func testModelsTestsPushParsesSilentSync() throws {
        let payload = try XCTUnwrap(PushPayload.parse(userInfo: [
            "aps": ["content-available": 1],
            "kind": "sync",
            "sessionId": "sess-1",
        ]))
        XCTAssertEqual(payload.kind, .sync)
        XCTAssertTrue(payload.isSilent)
        XCTAssertTrue(payload.isContentAvailable)
        XCTAssertEqual(payload.sessionId, "sess-1")
        XCTAssertNil(payload.action)

        let bare = try XCTUnwrap(PushPayload.parse(userInfo: ["aps": ["content-available": 1]]))
        XCTAssertEqual(bare.kind, .sync)
        XCTAssertTrue(bare.isSilent)
        XCTAssertNil(bare.sessionId)
    }

    func testModelsTestsPushParsesCategoryFallbackAndValidatesSessionId() throws {
        let fromCategory = try XCTUnwrap(PushPayload.parse(userInfo: [
            "aps": ["alert": "需要审批", "category": "PI_APPROVAL"],
            "sessionId": "sess-1",
        ]))
        XCTAssertEqual(fromCategory.kind, .approval)

        for bad in ["../x", "a/b", " padded", "s one", ".", "..", String(repeating: "a", count: 129)] {
            let payload = try XCTUnwrap(PushPayload.parse(userInfo: [
                "aps": ["alert": "hi", "category": "PI_APPROVAL"],
                "kind": "approval",
                "sessionId": bad,
            ]))
            XCTAssertNil(payload.sessionId, "expected invalid session id to be rejected: \(bad)")
        }
        XCTAssertNil(PushPayload.parse(userInfo: [:]))
        XCTAssertNil(PushPayload.parse(userInfo: ["notAPushField": "x"]))

        XCTAssertEqual(SessionID.validated("01a20000-0000-7000-8000-000000000001"), "01a20000-0000-7000-8000-000000000001")
        XCTAssertNil(SessionID.validated("a/b"))
        XCTAssertNil(SessionID.validated(".."))
    }

    // MARK: - APIClient /devices/push

    func testModelsTestsPushRegisterPostsTokenAndPlatform() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"device":{"id":"dev-1","name":"iPhone","caps":"full","createdAt":1700000000000,"current":true,"pushEnabled":true}}"#)
        }
        let (client, _) = TestEnv.makeClient()
        let token = String(repeating: "ab", count: 32)

        let device = try await client.registerPushToken(token: token, platform: "ios")
        XCTAssertEqual(device.id, "dev-1")
        XCTAssertEqual(device.pushEnabled, true)

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/devices/push")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let body = try bodyObject(0)
        XCTAssertEqual(body.count, 2)
        XCTAssertEqual(body["token"] as? String, token)
        XCTAssertEqual(body["platform"] as? String, "ios")
    }

    func testModelsTestsPushUnregisterDeletesAndMapsErrors() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"device":{"id":"dev-1","name":"iPhone","caps":"full","current":true,"pushEnabled":false}}"#)
        }
        let (client, _) = TestEnv.makeClient()

        let device = try await client.unregisterPushToken()
        XCTAssertEqual(device.pushEnabled, false)

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.path, "/api/v1/devices/push")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        XCTAssertTrue(try XCTUnwrap(MockURLProtocol.body(at: 0)).isEmpty)

        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 403, json: #"{"ok":false,"error":"readonly"}"#)
        }
        do {
            _ = try await client.registerPushToken(token: String(repeating: "cd", count: 32))
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.code, "readonly")
        }
    }

    func testModelsTestsPushRegisterMissingDeviceThrowsDecodingError() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: #"{"ok":true}"#) }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.registerPushToken(token: String(repeating: "ab", count: 32))
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .decoding)
        }
    }
}
