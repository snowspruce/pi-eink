import XCTest
@testable import PiKit

final class APIClientTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func queryItems(of request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var result: [String: String] = [:]
        for item in items {
            result[item.name] = item.value ?? ""
        }
        return result
    }

    private func bodyObject(_ index: Int = 0) throws -> [String: Any] {
        try TestEnv.jsonObject(from: MockURLProtocol.body(at: index))
    }

    func testHealthUsesNoAuth() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.healthJSON) }
        let (client, _) = TestEnv.makeClient()

        let health = try await client.health()
        XCTAssertEqual(health, HealthResponse(ok: true, version: "1"))

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/health")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testPairSavesTokenAndMeUsesBearer() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/pair":
                return MockURLProtocol.Response(json: Fixtures.pairJSON)
            case "/api/v1/me":
                return MockURLProtocol.Response(json: Fixtures.meJSON)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, store) = TestEnv.makeClient(token: nil)

        let pair = try await client.pair(token: "master-token", name: "iPhone")
        XCTAssertEqual(pair.deviceToken, "dev-token-1")
        XCTAssertEqual(pair.deviceId, "dev-1")
        XCTAssertEqual(pair.caps, "full")
        XCTAssertEqual(try store.loadToken(), "dev-token-1")

        let pairRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(pairRequest.httpMethod, "POST")
        XCTAssertEqual(pairRequest.url?.path, "/api/v1/pair")
        XCTAssertNil(pairRequest.value(forHTTPHeaderField: "Authorization"))
        let pairBody = try bodyObject(0)
        XCTAssertEqual(pairBody["token"] as? String, "master-token")
        XCTAssertEqual(pairBody["name"] as? String, "iPhone")

        let me = try await client.me()
        XCTAssertEqual(me.id, "dev-1")
        XCTAssertEqual(me.caps, "full")

        let meRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(meRequest.url?.path, "/api/v1/me")
        XCTAssertEqual(meRequest.value(forHTTPHeaderField: "Authorization"), "Bearer dev-token-1")
    }

    func testPairReadonlyFlagIncludedOnlyWhenRequested() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.pairJSON) }
        let (client, _) = TestEnv.makeClient(token: nil)

        _ = try await client.pair(token: "master-token", name: "iPhone", readonly: true)
        let readonlyBody = try bodyObject(0)
        XCTAssertEqual(readonlyBody["token"] as? String, "master-token")
        XCTAssertEqual(readonlyBody["name"] as? String, "iPhone")
        XCTAssertEqual(readonlyBody["readonly"] as? Bool, true)

        _ = try await client.pair(token: "master-token", name: "iPhone")
        let defaultBody = try bodyObject(1)
        XCTAssertEqual(defaultBody["token"] as? String, "master-token")
        XCTAssertEqual(defaultBody["name"] as? String, "iPhone")
        XCTAssertNil(defaultBody["readonly"])
        XCTAssertEqual(Set(defaultBody.keys), ["token", "name"])
    }

    // MARK: - Devices

    func testDevicesRequestAndDecode() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.devicesJSON) }
        let (client, _) = TestEnv.makeClient()

        let devices = try await client.devices()
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(
            devices[0],
            DeviceInfo(id: "dev-1", name: "iPhone", caps: "full", createdAt: 1700000000000, current: true)
        )
        XCTAssertEqual(devices[1].id, "dev-2")
        XCTAssertEqual(devices[1].caps, "readonly")
        XCTAssertEqual(devices[1].createdAt, 1700000001000)
        XCTAssertFalse(devices[1].current)

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/devices")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        XCTAssertTrue(try XCTUnwrap(MockURLProtocol.body(at: 0)).isEmpty)
    }

    func testRevokeDeviceSendsDeleteWithEscapedPath() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: #"{"ok":true}"#) }
        let (client, _) = TestEnv.makeClient()

        let result = try await client.revokeDevice(id: "dev/one two")
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.msg, "")

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "DELETE")
        XCTAssertEqual(request.url?.absoluteString, "http://pi.test:8000/api/v1/devices/dev%2Fone%20two")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        XCTAssertTrue(try XCTUnwrap(MockURLProtocol.body(at: 0)).isEmpty)
    }

    func testRevokeDevicePlainIDAndErrorMapping() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: #"{"ok":true}"#) }
        let (client, _) = TestEnv.makeClient()

        _ = try await client.revokeDevice(id: "fixture-other")
        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.url?.path, "/api/v1/devices/fixture-other")

        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 404, json: #"{"ok":false,"error":"not_found"}"#)
        }
        do {
            _ = try await client.revokeDevice(id: "gone")
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 404)
            XCTAssertEqual(error.code, "not_found")
        }
    }

    func testSetDeviceCapsBodyAndResponse() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.deviceCapsJSON) }
        let (client, _) = TestEnv.makeClient()

        let device = try await client.setDeviceCaps(id: "dev-2", caps: "readonly")
        XCTAssertEqual(device, DeviceInfo(
            id: "dev-2",
            name: "iPad",
            caps: "readonly",
            createdAt: 1700000001000,
            current: false
        ))
        XCTAssertFalse(device.canWrite)

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/devices/dev-2/caps")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let body = try bodyObject(0)
        XCTAssertEqual(body.count, 1)
        XCTAssertEqual(body["caps"] as? String, "readonly")
    }

    func testSetSessionTitlePostsBodyAndDecodesShownTitle() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"title":"自定义标题","name":"自定义标题"}"#)
        }
        let (client, _) = TestEnv.makeClient()

        let result = try await client.setSessionTitle(sessionId: "s-1", title: "  自定义标题 ")
        XCTAssertEqual(result, SessionTitleResult(ok: true, title: "自定义标题", name: "自定义标题"))

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/sessions/s-1/title")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let body = try bodyObject(0)
        XCTAssertEqual(body.count, 1)
        XCTAssertEqual(body["title"] as? String, "  自定义标题 ")

        // clearing sends an empty title; the response carries the fallback shown title
        MockURLProtocol.reset()
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"title":"last question","name":""}"#)
        }
        let cleared = try await client.setSessionTitle(sessionId: "s-1", title: "")
        XCTAssertEqual(cleared.title, "last question")
        XCTAssertEqual(cleared.name, "")
    }

    func testSetDeviceCapsMissingDeviceThrowsDecodingError() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: #"{"ok":true}"#) }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.setDeviceCaps(id: "dev-2", caps: "full")
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .decoding)
        }
    }

    func testMeOmitsAuthorizationWhenNoToken() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.meJSON) }
        let (client, _) = TestEnv.makeClient(token: nil)

        _ = try await client.me()
        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    func testBaseURLWithAPIV1IsNotDoubled() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.healthJSON) }
        let (client, _) = TestEnv.makeClient(baseURL: URL(string: "http://pi.test:8000/api/v1/")!)

        _ = try await client.health()
        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.url?.path, "/api/v1/health")
    }

    func testProjectsAndSessionsPathsAndQueries() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/projects":
                return MockURLProtocol.Response(json: Fixtures.projectsJSON)
            case "/api/v1/sessions":
                return MockURLProtocol.Response(json: Fixtures.sessionsJSON)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let projects = try await client.projects()
        XCTAssertEqual(projects.count, 2)
        XCTAssertEqual(projects[0].sessionId, "sess-1")

        let sessions = try await client.sessions(project: "/Users/demo/proj")
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].id, "sess-1")

        let projectsRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(projectsRequest.httpMethod, "GET")
        XCTAssertEqual(projectsRequest.url?.path, "/api/v1/projects")
        XCTAssertEqual(projectsRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")

        let sessionsRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(sessionsRequest.url?.path, "/api/v1/sessions")
        XCTAssertEqual(queryItems(of: sessionsRequest)["project"], "/Users/demo/proj")
        XCTAssertEqual(sessionsRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
    }

    func testProjectsPageQueryAndSetProjectRoots() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/projects":
                return MockURLProtocol.Response(json: Fixtures.projectsPageJSON)
            case "/api/v1/projects/roots":
                return MockURLProtocol.Response(json: #"{"ok":true,"roots":["/Users/demo","/Users/demo/extra"]}"#)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let page = try await client.projectsPage(query: "  alp  ", limit: 1, offset: 2)
        XCTAssertEqual(page.projects.count, 2)
        XCTAssertEqual(page.total, 12)
        XCTAssertEqual(page.hidden, 10)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.nextOffset, 2)
        XCTAssertEqual(page.roots, ["/Users/demo", "/Users/demo/extra"])
        XCTAssertEqual(page.tempSessions.first?.id, "temp-1")

        let pageRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(pageRequest.httpMethod, "GET")
        XCTAssertEqual(pageRequest.url?.path, "/api/v1/projects")
        let query = queryItems(of: pageRequest)
        XCTAssertEqual(query["q"], "alp")
        XCTAssertEqual(query["limit"], "1")
        XCTAssertEqual(query["offset"], "2")
        XCTAssertEqual(pageRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")

        let roots = try await client.setProjectRoots(["/Users/demo", "/Users/demo/extra"])
        XCTAssertEqual(roots, ["/Users/demo", "/Users/demo/extra"])

        let rootsRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(rootsRequest.httpMethod, "POST")
        XCTAssertEqual(rootsRequest.url?.path, "/api/v1/projects/roots")
        XCTAssertEqual(rootsRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(rootsRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let rootsBody = try bodyObject(1)
        XCTAssertEqual(rootsBody["roots"] as? [String], ["/Users/demo", "/Users/demo/extra"])

        _ = try await client.projects()
        let defaultRequest = try XCTUnwrap(MockURLProtocol.request(at: 2))
        let defaultQuery = queryItems(of: defaultRequest)
        XCTAssertEqual(defaultQuery["limit"], "40")
        XCTAssertEqual(defaultQuery["offset"], "0")
        XCTAssertNil(defaultQuery["q"])
    }

    func testSetProjectRootsErrorBecomesAPIError() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(
                statusCode: 400,
                json: #"{"ok":false,"error":"not a directory: /missing"}"#
            )
        }
        let (client, _) = TestEnv.makeClient()

        do {
            _ = try await client.setProjectRoots(["/missing"])
            XCTFail("expected setProjectRoots to throw")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .http)
            XCTAssertEqual(error.statusCode, 400)
            XCTAssertEqual(error.message, "not a directory: /missing")
            XCTAssertEqual(error.code, "not a directory: /missing")
        }
    }

    func testSnapshotAndMessagesPaginationQueries() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/sessions/sess-1/snapshot":
                return MockURLProtocol.Response(json: Fixtures.snapshotJSON)
            case "/api/v1/sessions/sess-1/messages":
                return MockURLProtocol.Response(json: Fixtures.messagePageJSON)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let snapshot = try await client.snapshot(sessionId: "sess-1", limit: 25)
        XCTAssertEqual(snapshot.cursor, "12")
        XCTAssertEqual(snapshot.messages.count, 5)

        let snapshotRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(snapshotRequest.url?.path, "/api/v1/sessions/sess-1/snapshot")
        XCTAssertEqual(queryItems(of: snapshotRequest)["limit"], "25")
        XCTAssertEqual(snapshotRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")

        let page = try await client.messages(sessionId: "sess-1", before: "m9", limit: 20)
        XCTAssertEqual(page.messages.map(\.id), ["m1", "m2"])
        XCTAssertEqual(page.nextBefore, "m1")
        XCTAssertEqual(page.total, 42)

        let beforeRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(beforeRequest.url?.path, "/api/v1/sessions/sess-1/messages")
        let beforeQuery = queryItems(of: beforeRequest)
        XCTAssertEqual(beforeQuery["limit"], "20")
        XCTAssertEqual(beforeQuery["before"], "m9")

        let tailPage = try await client.messages(sessionId: "sess-1")
        XCTAssertEqual(tailPage.messages.count, 2)

        let tailRequest = try XCTUnwrap(MockURLProtocol.request(at: 2))
        let tailQuery = queryItems(of: tailRequest)
        XCTAssertEqual(tailQuery["limit"], "50")
        XCTAssertNil(tailQuery["before"])
    }

    func testSendMessageBodyWithAndWithoutImage() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"msg":"sent"}"#)
        }
        let (client, _) = TestEnv.makeClient()

        let plain = try await client.sendMessage(sessionId: "sess-1", text: "hello")
        XCTAssertTrue(plain.ok)
        XCTAssertEqual(plain.msg, "sent")

        let request0 = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request0.httpMethod, "POST")
        XCTAssertEqual(request0.url?.path, "/api/v1/sessions/sess-1/messages")
        XCTAssertEqual(request0.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request0.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let body0 = try bodyObject(0)
        XCTAssertEqual(body0["text"] as? String, "hello")
        XCTAssertNil(body0["image"])
        XCTAssertNil(body0["mime"])

        let withImage = try await client.sendMessage(
            sessionId: "sess-1",
            text: "",
            imageBase64: "aGVsbG8=",
            mime: "image/jpeg"
        )
        XCTAssertTrue(withImage.ok)

        let body1 = try bodyObject(1)
        XCTAssertEqual(body1["text"] as? String, "")
        XCTAssertEqual(body1["image"] as? String, "aGVsbG8=")
        XCTAssertEqual(body1["mime"] as? String, "image/jpeg")
        XCTAssertNil(body1["deliverAs"], "legacy payloads must not gain a deliverAs key")

        let steer = try await client.sendMessage(sessionId: "sess-1", text: "steer now", deliverAs: "steer")
        XCTAssertTrue(steer.ok)
        let body2 = try bodyObject(2)
        XCTAssertEqual(body2["text"] as? String, "steer now")
        XCTAssertEqual(body2["deliverAs"] as? String, "steer")

        let multi = try await client.sendMessage(
            sessionId: "sess-1",
            text: "two",
            images: [
                OutgoingImage(data: "aGVsbG8=", mime: "image/png"),
                OutgoingImage(data: "d29ybGQ=", mime: "image/jpeg"),
            ]
        )
        XCTAssertTrue(multi.ok)
        let body3 = try bodyObject(3)
        let encoded = try XCTUnwrap(body3["images"] as? [[String: Any]])
        XCTAssertEqual(encoded.count, 2)
        XCTAssertEqual(encoded[0]["data"] as? String, "aGVsbG8=")
        XCTAssertEqual(encoded[0]["mime"] as? String, "image/png")
        XCTAssertEqual(encoded[1]["data"] as? String, "d29ybGQ=")
        XCTAssertEqual(encoded[1]["mime"] as? String, "image/jpeg")
        XCTAssertEqual(body3["image"] as? String, "aGVsbG8=", "legacy fallback keeps first image")
        XCTAssertEqual(body3["mime"] as? String, "image/png")
        XCTAssertEqual(OutgoingImage.maxCount, 4)
    }

    func testActionAnswerBody() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"msg":"answered"}"#)
        }
        let (client, _) = TestEnv.makeClient()

        let result = try await client.action(
            sessionId: "sess-1",
            action: "answer",
            payload: .answer(
                toolCallId: "call-1",
                cancel: false,
                answers: [AskAnswer(questionIndex: 0, optionIndexes: [1], text: "custom")]
            )
        )
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.msg, "answered")

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/sessions/sess-1/actions/answer")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try bodyObject(0)
        XCTAssertEqual(body["toolCallId"] as? String, "call-1")
        XCTAssertEqual(body["cancel"] as? Bool, false)
        let answers = try XCTUnwrap(body["answers"] as? [[String: Any]])
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0]["questionIndex"] as? Int, 0)
        XCTAssertEqual(answers[0]["optionIndexes"] as? [Int], [1])
        XCTAssertEqual(answers[0]["text"] as? String, "custom")
        XCTAssertEqual(body.count, 3)
    }

    func testActionBgkillAndQueueBodies() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"msg":"ok"}"#)
        }
        let (client, _) = TestEnv.makeClient()

        _ = try await client.action(sessionId: "sess-1", action: "bgkill", payload: .bgkill(id: "task-1"))
        _ = try await client.action(sessionId: "sess-1", action: "qadd", payload: .text("later"))
        _ = try await client.action(sessionId: "sess-1", action: "qdel", payload: .index(2))
        _ = try await client.action(sessionId: "sess-1", action: "qmove", payload: .move(i: 1, d: -1))
        _ = try await client.action(sessionId: "sess-1", action: "qclear")
        _ = try await client.action(sessionId: "sess-1", action: "stop")

        let request0 = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request0.url?.path, "/api/v1/sessions/sess-1/actions/bgkill")
        XCTAssertEqual(try bodyObject(0)["id"] as? String, "task-1")
        XCTAssertEqual(try bodyObject(0).count, 1)

        let request1 = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(request1.url?.path, "/api/v1/sessions/sess-1/actions/qadd")
        XCTAssertEqual(try bodyObject(1)["text"] as? String, "later")
        XCTAssertEqual(try bodyObject(1).count, 1)

        let request2 = try XCTUnwrap(MockURLProtocol.request(at: 2))
        XCTAssertEqual(request2.url?.path, "/api/v1/sessions/sess-1/actions/qdel")
        XCTAssertEqual(try bodyObject(2)["i"] as? Int, 2)
        XCTAssertEqual(try bodyObject(2).count, 1)

        let request3 = try XCTUnwrap(MockURLProtocol.request(at: 3))
        XCTAssertEqual(request3.url?.path, "/api/v1/sessions/sess-1/actions/qmove")
        let moveBody = try bodyObject(3)
        XCTAssertEqual(moveBody["i"] as? Int, 1)
        XCTAssertEqual(moveBody["d"] as? Int, -1)
        XCTAssertEqual(moveBody.count, 2)

        let request4 = try XCTUnwrap(MockURLProtocol.request(at: 4))
        XCTAssertEqual(request4.url?.path, "/api/v1/sessions/sess-1/actions/qclear")
        XCTAssertEqual(request4.httpBody, nil)
        XCTAssertNil(request4.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertEqual(try XCTUnwrap(MockURLProtocol.body(at: 4)).count, 0)

        let request5 = try XCTUnwrap(MockURLProtocol.request(at: 5))
        XCTAssertEqual(request5.url?.path, "/api/v1/sessions/sess-1/actions/stop")
        XCTAssertEqual(try XCTUnwrap(MockURLProtocol.body(at: 5)).count, 0)
        XCTAssertNil(request5.value(forHTTPHeaderField: "Content-Type"))
    }

    func testForkPostsEntryIdAndDecodesSessionId() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"ok":true,"msg":"已在新分叉打开","sessionId":"new-sid-1"}"#)
        }
        let (client, _) = TestEnv.makeClient()

        let result = try await client.fork(sessionId: "sess-1", entryId: "a1b2c3d4", position: "at")
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.msg, "已在新分叉打开")
        XCTAssertEqual(result.sessionId, "new-sid-1")

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/sessions/sess-1/actions/fork")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try bodyObject(0)
        XCTAssertEqual(body["entryId"] as? String, "a1b2c3d4")
        XCTAssertEqual(body["position"] as? String, "at")
        XCTAssertEqual(body.count, 2)
    }

    func testActionEmptySuccessfulBodyBecomesOK() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 200, headers: [:], body: Data())
        }
        let (client, _) = TestEnv.makeClient()

        let result = try await client.action(sessionId: "sess-1", action: "status")
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.msg, "")
    }

    func testQueueBgLogSuggestHistory() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/sessions/sess-1/queue":
                return MockURLProtocol.Response(json: Fixtures.queueJSON)
            case "/api/v1/sessions/sess-1/bglog":
                return MockURLProtocol.Response(json: Fixtures.bgLogJSON)
            case "/api/v1/sessions/sess-1/suggest":
                return MockURLProtocol.Response(json: Fixtures.suggestionsJSON)
            case "/api/v1/sessions/sess-1/history":
                return MockURLProtocol.Response(json: Fixtures.historyJSON)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let queue = try await client.queue(sessionId: "sess-1")
        XCTAssertEqual(queue.items.map(\.text), ["queued one", "image one"])
        XCTAssertTrue(queue.pending)
        XCTAssertFalse(queue.armed)

        let log = try await client.bgLog(sessionId: "sess-1", id: "task-1", max: 4000)
        XCTAssertEqual(log.text, "line one\nline two\n")

        let suggestions = try await client.suggest(sessionId: "sess-1", q: "/mo")
        XCTAssertEqual(suggestions.count, 2)
        XCTAssertEqual(suggestions[0].text, "/model")
        XCTAssertTrue(suggestions[0].current)
        XCTAssertEqual(suggestions[1].text, "/help")

        let history = try await client.history(sessionId: "sess-1")
        XCTAssertEqual(history.items, ["first prompt", "second prompt", "42"])

        let queueRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(queueRequest.url?.path, "/api/v1/sessions/sess-1/queue")
        XCTAssertEqual(queueRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")

        let bglogRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(bglogRequest.url?.path, "/api/v1/sessions/sess-1/bglog")
        let bglogQuery = queryItems(of: bglogRequest)
        XCTAssertEqual(bglogQuery["id"], "task-1")
        XCTAssertEqual(bglogQuery["max"], "4000")

        let suggestRequest = try XCTUnwrap(MockURLProtocol.request(at: 2))
        XCTAssertEqual(suggestRequest.url?.path, "/api/v1/sessions/sess-1/suggest")
        XCTAssertEqual(queryItems(of: suggestRequest)["q"], "/mo")

        let historyRequest = try XCTUnwrap(MockURLProtocol.request(at: 3))
        XCTAssertEqual(historyRequest.url?.path, "/api/v1/sessions/sess-1/history")
    }

    func testImageDataReturnsBytesAndMimeType() async throws {
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xE0])
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(
                statusCode: 200,
                headers: ["Content-Type": "image/jpeg; charset=binary"],
                body: bytes
            )
        }
        let (client, _) = TestEnv.makeClient()

        let image = try await client.imageData(sessionId: "sess-1", entryId: "m2", blockIndex: 3)
        XCTAssertEqual(image.data, bytes)
        XCTAssertEqual(image.mimeType, "image/jpeg")

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/sessions/sess-1/images/m2/3")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        let accept = try XCTUnwrap(request.value(forHTTPHeaderField: "Accept"))
        XCTAssertTrue(accept.contains("image/"))
    }

    func testImageDataFallsBackToOctetStreamWhenHeaderMissing() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 200, headers: [:], body: Data([1, 2, 3]))
        }
        let (client, _) = TestEnv.makeClient()
        let image = try await client.imageData(sessionId: "sess-1", entryId: "m2", blockIndex: 0)
        XCTAssertEqual(image.mimeType, "application/octet-stream")
        XCTAssertEqual(image.data, Data([1, 2, 3]))
    }

    func testImageDataErrorUsesServerMessage() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 404, json: #"{"ok":false,"msg":"image gone"}"#)
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.imageData(sessionId: "sess-1", entryId: "m2", blockIndex: 0)
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 404)
            XCTAssertEqual(error.message, "image gone")
        }
    }

    func testEnterProjectAndResumeSession() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/projects/enter":
                return MockURLProtocol.Response(json: #"{"ok":true,"sessionId":"sess-2"}"#)
            case "/api/v1/sessions/sess-1/resume":
                return MockURLProtocol.Response(json: #"{"ok":true,"sessionId":"sess-1"}"#)
            default:
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let entered = try await client.enterProject(path: "/Users/demo/proj")
        XCTAssertTrue(entered.ok)
        XCTAssertEqual(entered.sessionId, "sess-2")
        let forced = try await client.enterProject(path: "/Users/demo/proj", forceNew: true)
        XCTAssertTrue(forced.ok)
        XCTAssertEqual(forced.sessionId, "sess-2")

        let resumed = try await client.resumeSession(sessionId: "sess-1")
        XCTAssertTrue(resumed.ok)
        XCTAssertEqual(resumed.sessionId, "sess-1")

        let enterRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(enterRequest.httpMethod, "POST")
        XCTAssertEqual(enterRequest.url?.path, "/api/v1/projects/enter")
        XCTAssertEqual(try bodyObject(0)["path"] as? String, "/Users/demo/proj")
        XCTAssertNil(try bodyObject(0)["forceNew"])

        let forcedRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(forcedRequest.url?.path, "/api/v1/projects/enter")
        XCTAssertEqual(try bodyObject(1)["forceNew"] as? Bool, true)

        let resumeRequest = try XCTUnwrap(MockURLProtocol.request(at: 2))
        XCTAssertEqual(resumeRequest.httpMethod, "POST")
        XCTAssertEqual(resumeRequest.url?.path, "/api/v1/sessions/sess-1/resume")
        XCTAssertEqual(try XCTUnwrap(MockURLProtocol.body(at: 2)).count, 0)
        XCTAssertNil(resumeRequest.value(forHTTPHeaderField: "Content-Type"))
    }

    func testSuggestPageSendsPagingAndDecodesMetadata() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(json: #"{"items":[{"text":"/model a","desc":"prov","current":false}],"total":25,"offset":20,"limit":20,"hasMore":true}"#)
        }
        let (client, _) = TestEnv.makeClient()
        let page = try await client.suggestPage(sessionId: "sess-1", q: "/model ", offset: 20, limit: 20)
        XCTAssertEqual(page.items.first?.text, "/model a")
        XCTAssertEqual(page.total, 25)
        XCTAssertEqual(page.offset, 20)
        XCTAssertEqual(page.limit, 20)
        XCTAssertTrue(page.hasMore)
        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        let query = queryItems(of: request)
        XCTAssertEqual(query["q"], "/model ")
        XCTAssertEqual(query["offset"], "20")
        XCTAssertEqual(query["limit"], "20")
    }

    func testHTTPErrorMapsStatusAndServerMessage() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 403, json: #"{"error":"invalid_token"}"#)
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.me()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .http)
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.code, "invalid_token")
            XCTAssertEqual(error.message, "invalid_token")
            XCTAssertTrue(error.isUnauthorized)
            XCTAssertEqual(error.errorDescription, "invalid_token")
        }

        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 413, json: #"{"ok":false,"msg":"image too large"}"#)
        }
        do {
            _ = try await client.sendMessage(sessionId: "sess-1", text: "hi", imageBase64: "abc", mime: "image/jpeg")
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 413)
            XCTAssertEqual(error.message, "image too large")
            XCTAssertNil(error.code)
        }
    }

    func testErrorWithPlainTextBody() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 502, headers: ["Content-Type": "text/plain"], body: Data("bad gateway".utf8))
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.projects()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 502)
            XCTAssertEqual(error.message, "bad gateway")
        }
    }

    func testDecodingErrorMapsToAPIError() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 200, json: "not json")
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.me()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .decoding)
            XCTAssertEqual(error.statusCode, 200)
            XCTAssertTrue(error.message.contains("Failed to decode"))
        }
    }

    func testTransportErrorMapsToAPIError() async throws {
        MockURLProtocol.setHandler { _ in
            throw URLError(.notConnectedToInternet)
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.me()
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .transport)
            XCTAssertNil(error.statusCode)
            XCTAssertFalse(error.message.isEmpty)
        }
    }
    func testSessionRequestsEscapeSessionIdPathComponent() async throws {
        MockURLProtocol.setHandler { _ in MockURLProtocol.Response(json: Fixtures.snapshotJSON) }
        let (client, _) = TestEnv.makeClient()
        _ = try await client.snapshot(sessionId: "a/b?c")
        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        let urlString = request.url?.absoluteString ?? ""
        XCTAssertTrue(urlString.contains("/api/v1/sessions/a%2Fb%3Fc/snapshot"), urlString)
        XCTAssertEqual(request.url?.query, "limit=50")
    }

}
