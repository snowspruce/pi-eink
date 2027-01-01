import XCTest
@testable import PiKit

/// agent-autoloop models / API / deep link / push payload coverage.
final class AutoloopTests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    // MARK: - Models

    func testOverviewDecodeFullPayload() throws {
        let json = """
        {"enabled":true,"ok":true,"error":null,
         "cards":[{"id":56,"version":2,"kind":"ask","state":"open","title":"选一个颜色",
                   "text":"试跑","options":["蓝色","绿色"],"recommend":1,"rule":"试跑规则",
                   "lane":"","tags":["demo"],"createdAt":"2026-12-30T06:00:00.000Z",
                   "decidedAt":null,"closedAt":null,"choice":null,"answer":null,"by":null}],
         "recent":[{"id":26,"kind":"ask","state":"done","title":"群里回复草稿","rule":"苏河汇钉钉群",
                    "by":"wangke","choice":0,"decidedAt":"2026-12-30T05:00:00Z","closedAt":null}],
         "status":{"running":1,"queued":2,"doneToday":3,"openCards":4,"costToday":null,
                   "costMissing":7,"updatedAt":1798600000}}
        """
        let overview = try decode(AutoloopOverview.self, json)
        XCTAssertTrue(overview.enabled)
        XCTAssertEqual(overview.ok, true)
        XCTAssertNil(overview.error)
        XCTAssertEqual(overview.cards.count, 1)
        let card = overview.cards[0]
        XCTAssertEqual(card.id, 56)
        XCTAssertEqual(card.options, ["蓝色", "绿色"])
        XCTAssertEqual(card.recommend, 1)
        XCTAssertNil(card.choice)
        XCTAssertEqual(overview.recent.first?.choice, 0)
        XCTAssertEqual(overview.recent.first?.by, "wangke")
        XCTAssertEqual(overview.recent.first?.decidedAtOrClosedAt, "2026-12-30T05:00:00Z")
        XCTAssertEqual(overview.status?.openCards, 4)
        XCTAssertNil(overview.status?.costToday)
        XCTAssertEqual(overview.status?.costMissing, 7)
        XCTAssertEqual(overview.status?.updatedAt, 1798600000)
    }

    /// Step 2 (CONTROL_PLANE_STEP2_SPEC §5): outcome summary + line attribution on both
    /// views, defaulting for servers that predate the fields.
    func testOverviewDecodeStep2FieldsAndDefaultsForOldServers() throws {
        let json = """
        {"enabled":true,"ok":true,"error":null,
         "cards":[{"id":56,"kind":"ask","state":"open","title":"选一个颜色",
                   "result":"已按推荐执行","lineId":"ai-crm","lineName":"AI CRM"}],
         "recent":[{"id":26,"kind":"ask","state":"done","title":"群里回复草稿",
                    "result":"已发到群里","lineId":"","lineName":""}],
         "status":null,
         "mappingErrors":[{"rule":"e2e","lines":["alpha-line","demo-line"]},
                          {"lines":["no-rule"]}]}
        """
        let overview = try decode(AutoloopOverview.self, json)
        XCTAssertEqual(overview.mappingErrors, [AutoloopMappingError(rule: "e2e",
                                                                     lines: ["alpha-line", "demo-line"])],
                       "an entry without a rule is dropped on its own")
        XCTAssertEqual(overview.cards[0].result, "已按推荐执行")
        XCTAssertEqual(overview.cards[0].lineId, "ai-crm")
        XCTAssertEqual(overview.cards[0].lineName, "AI CRM")
        XCTAssertEqual(overview.recent[0].result, "已发到群里")
        XCTAssertEqual(overview.recent[0].lineName, "")

        let legacy = try decode(AutoloopOverview.self, """
            {"enabled":true,"ok":true,"error":null,
             "cards":[{"id":56,"kind":"ask","state":"open","title":"t","result":null}],
             "recent":[{"id":26,"kind":"ask","state":"done","title":"r"}],
             "status":null}
            """)
        XCTAssertEqual(legacy.cards[0].result, "")
        XCTAssertEqual(legacy.cards[0].lineId, "")
        XCTAssertEqual(legacy.cards[0].lineName, "")
        XCTAssertEqual(legacy.recent[0].result, "")
        XCTAssertEqual(legacy.recent[0].lineName, "")
        XCTAssertTrue(legacy.mappingErrors.isEmpty, "old servers send no mappingErrors")
    }

    func testOverviewDisabledShapeAndMinimalPayloadDecode() throws {
        let disabled = try decode(
            AutoloopOverview.self,
            #"{"enabled":false,"ok":false,"error":"disabled","cards":[],"recent":[],"status":null}"#
        )
        XCTAssertFalse(disabled.enabled)
        XCTAssertEqual(disabled.ok, false)
        XCTAssertEqual(disabled.error, "disabled")
        XCTAssertTrue(disabled.cards.isEmpty)
        XCTAssertNil(disabled.status)

        let pending = try decode(
            AutoloopOverview.self,
            #"{"enabled":true,"ok":null,"error":null,"cards":[],"recent":[],"status":null}"#
        )
        XCTAssertTrue(pending.enabled)
        XCTAssertNil(pending.ok)

        let minimal = try decode(AutoloopOverview.self, #"{"enabled":true}"#)
        XCTAssertNil(minimal.ok)
        XCTAssertTrue(minimal.cards.isEmpty)
        XCTAssertTrue(minimal.recent.isEmpty)
    }

    func testOverviewDropsOnlyBadCards() throws {
        let json = """
        {"enabled":true,"ok":true,"error":null,
         "cards":[{"id":1,"kind":"ask","state":"open","title":"ok"},
                  {"title":"missing id","kind":"ask","state":"open"},
                  {"id":2,"kind":"notice","state":"open","title":"also ok"}],
         "recent":[{"id":0,"kind":"ask","state":"done","title":"bad"},
                   {"id":3,"kind":"notice","state":"closed","title":"good",
                    "closedAt":"2026-12-30T05:00:00Z"}],
         "status":null}
        """
        let overview = try decode(AutoloopOverview.self, json)
        XCTAssertEqual(overview.cards.map(\.id), [1, 2])
        XCTAssertEqual(overview.recent.map(\.id), [3])
        XCTAssertEqual(overview.recent.first?.decidedAtOrClosedAt, "2026-12-30T05:00:00Z")
    }

    func testActionResponseDecode() throws {
        let ok = try decode(
            AutoloopActionResponse.self,
            #"{"ok":true,"changed":true,"state":"decided"}"#
        )
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.changed, true)
        XCTAssertEqual(ok.state, "decided")
        XCTAssertNil(ok.error)

        let already = try decode(
            AutoloopActionResponse.self,
            #"{"ok":false,"error":"already_answered"}"#
        )
        XCTAssertFalse(already.ok)
        XCTAssertEqual(already.error, "already_answered")
        XCTAssertNil(already.changed)
    }

    // MARK: - APIClient

    func testApiclientAutoloopRequestsAndBodies() async throws {
        MockURLProtocol.setHandler { request in
            switch request.url?.path {
            case "/api/v1/autoloop":
                return MockURLProtocol.Response(
                    json: #"{"enabled":true,"ok":true,"error":null,"cards":[],"recent":[],"status":null}"#)
            case "/api/v1/autoloop/cards/56/answer":
                return MockURLProtocol.Response(
                    json: #"{"ok":true,"changed":true,"state":"decided"}"#)
            case "/api/v1/autoloop/cards/56/resolve":
                return MockURLProtocol.Response(
                    json: #"{"ok":true,"changed":true,"state":null}"#)
            default:
                return MockURLProtocol.Response(statusCode: 404,
                                                json: #"{"ok":false,"error":"not_found"}"#)
            }
        }
        let (client, _) = TestEnv.makeClient()

        let overview = try await client.autoloopOverview()
        XCTAssertTrue(overview.enabled)
        let get = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(get.httpMethod, "GET")
        XCTAssertEqual(get.url?.path, "/api/v1/autoloop")

        let answer = try await client.autoloopAnswer(cardId: 56, choice: 0)
        XCTAssertEqual(answer, AutoloopActionResponse(ok: true, changed: true, state: "decided"))
        let post = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(post.httpMethod, "POST")
        XCTAssertEqual(post.url?.path, "/api/v1/autoloop/cards/56/answer")
        let answerBody = try TestEnv.jsonObject(from: MockURLProtocol.body(at: 1))
        XCTAssertEqual(answerBody["choice"] as? Int, 0)
        XCTAssertNil(answerBody["text"])

        _ = try await client.autoloopAnswer(cardId: 56, text: "改绿色")
        let textBody = try TestEnv.jsonObject(from: MockURLProtocol.body(at: 2))
        XCTAssertEqual(textBody["text"] as? String, "改绿色")
        XCTAssertNil(textBody["choice"])

        let resolved = try await client.autoloopResolve(cardId: 56, reason: "done")
        XCTAssertTrue(resolved.ok)
        let resolveRequest = try XCTUnwrap(MockURLProtocol.request(at: 3))
        XCTAssertEqual(resolveRequest.url?.path, "/api/v1/autoloop/cards/56/resolve")
        let resolveBody = try TestEnv.jsonObject(from: MockURLProtocol.body(at: 3))
        XCTAssertEqual(resolveBody["reason"] as? String, "done")
    }

    func testApiclientAutoloop404KeepsStatusCodeForUnavailableDetection() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
        }
        let (client, _) = TestEnv.makeClient()
        do {
            _ = try await client.autoloopOverview()
            XCTFail("expected 404 to throw")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 404)
        }
    }

    // MARK: - DeepLink

    func testAutoloopDeepLinkForms() {
        XCTAssertEqual(DeepLink.parse(URL(string: "piapp://autoloop")!), .autoloop)
        XCTAssertEqual(DeepLink.parse(URL(string: "piapp:///autoloop")!), .autoloop)
        XCTAssertEqual(DeepLink.parse(URL(string: "piapp://autoloop?card=56")!), .autoloop)
        XCTAssertEqual(DeepLink.parse(URL(string: "PIAPP://AUTOLOOP")!), .autoloop)
        XCTAssertNil(DeepLink.parse(URL(string: "piapp://autoloop/abc")!))
    }

    // MARK: - Push payload

    func testPushPayloadParsesAutoloop() throws {
        let userInfo: [AnyHashable: Any] = [
            "aps": [
                "alert": ["title": "等你拍板", "subtitle": "试跑规则", "body": "选一个颜色"],
                "sound": "default",
                "category": "PI_AUTOLOOP",
                "thread-id": "pi-autoloop",
            ],
            "kind": "autoloop",
            "cardId": "56",
            "rule": "试跑规则",
            "action": ["type": "autoloop", "id": "56"],
        ]
        let payload = try XCTUnwrap(PushPayload.parse(userInfo: userInfo))
        XCTAssertEqual(payload.kind, .autoloop)
        XCTAssertEqual(payload.cardId, "56")
        XCTAssertEqual(payload.category, PushCategory.autoloop)
        XCTAssertEqual(payload.action, PushAction(type: "autoloop", id: "56"))
        XCTAssertNil(payload.sessionId)
        XCTAssertNil(payload.pendingId)
        XCTAssertFalse(payload.isSilent)
    }

    func testPushPayloadAcceptsNumericAutoloopIdAndCategoryFallback() throws {
        let userInfo: [AnyHashable: Any] = [
            "aps": ["alert": ["title": "等你拍板", "body": "x"], "category": "PI_AUTOLOOP"],
            "cardId": 56,
            "action": ["type": "autoloop", "id": 56],
        ]
        let payload = try XCTUnwrap(PushPayload.parse(userInfo: userInfo))
        XCTAssertEqual(payload.kind, .autoloop)
        XCTAssertEqual(payload.cardId, "56")
        XCTAssertEqual(payload.action?.id, "56")
    }
}
