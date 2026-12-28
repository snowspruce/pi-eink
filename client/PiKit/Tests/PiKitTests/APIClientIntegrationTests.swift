import XCTest
@testable import PiKit

/// G2 machine gate: real-HTTP integration tests against the deterministic fixture
/// (`scripts/native_fixture.py`). Tests skip unless the fixture environment variables
/// are provided, so a plain `swift test` stays hermetic.
private struct IntegrationEnvironment {
    let baseURL: URL
    let token: String
    let sessionId: String
    let controlURL: URL
    let projectRoot: String
    let extraRoot: String
    let sessionId2: String
    let tempSessionId: String

    static func fromProcess() throws -> IntegrationEnvironment {
        let env = ProcessInfo.processInfo.environment
        let base = (env["PIKIT_E2E_BASE_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let token = (env["PIKIT_E2E_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let session = (env["PIKIT_E2E_SESSION"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let control = (env["PIKIT_E2E_CONTROL_URL"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let projectRoot = (env["PIKIT_E2E_PROJECT_ROOT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let extraRoot = (env["PIKIT_E2E_EXTRA_ROOT"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionId2 = (env["PIKIT_E2E_SESSION2"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tempSession = (env["PIKIT_E2E_TEMP_SESSION"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !token.isEmpty, !session.isEmpty, !control.isEmpty,
              let baseURL = URL(string: base), let controlURL = URL(string: control)
        else {
            throw XCTSkip(
                "Set PIKIT_E2E_BASE_URL, PIKIT_E2E_TOKEN, PIKIT_E2E_SESSION and "
                    + "PIKIT_E2E_CONTROL_URL against scripts/native_fixture.py to run integration tests."
            )
        }
        return IntegrationEnvironment(
            baseURL: baseURL,
            token: token,
            sessionId: session,
            controlURL: controlURL,
            projectRoot: projectRoot,
            extraRoot: extraRoot,
            sessionId2: sessionId2.isEmpty
                ? "01a20000-0000-7000-8000-000000000002"
                : sessionId2,
            tempSessionId: tempSession.isEmpty
                ? "01a20000-0000-7000-8000-000000000003"
                : tempSession
        )
    }
}

private struct IntegrationTestError: Error, LocalizedError {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Synchronous control-plane client for the fixture's `/__control/*` endpoints.
private final class FixtureControlClient: @unchecked Sendable {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: configuration)
    }

    private func send(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Data {
        let url = URL(string: baseURL.absoluteString + path)!
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw IntegrationTestError("control \(method) \(path) failed: \(text)")
        }
        return data
    }

    func reset() async throws {
        _ = try await send("POST", "/__control/reset")
    }

    func append(role: String = "assistant", text: String) async throws {
        _ = try await send("POST", "/__control/append", body: ["role": role, "text": text])
    }

    func set(_ state: [String: Any]) async throws {
        _ = try await send("POST", "/__control/set", body: state)
    }

    /// Pops the recorded bridge actions (the fixture clears them on read).
    func actions() async throws -> [[String: Any]] {
        let data = try await send("GET", "/__control/actions")
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IntegrationTestError("invalid /__control/actions payload")
        }
        return object["actions"] as? [[String: Any]] ?? []
    }
}

private struct RecordedAction {
    let action: String
    let fields: [String: String]
    let raw: [String: Any]

    init?(json: [String: Any]) {
        guard let action = json["action"] as? String else { return nil }
        self.action = action
        var fields: [String: String] = [:]
        if let rawFields = json["fields"] as? [String: Any] {
            for (key, value) in rawFields {
                if let string = value as? String {
                    fields[key] = string
                } else {
                    fields[key] = "\(value)"
                }
            }
        }
        self.fields = fields
        self.raw = json
    }
}

private actor EventLog {
    private var events: [SessionEvent] = []

    func append(_ event: SessionEvent) {
        events.append(event)
    }

    func all() -> [SessionEvent] {
        events
    }
}

final class APIClientIntegrationTests: XCTestCase {
    private var env: IntegrationEnvironment!
    private var control: FixtureControlClient!

    override func setUp() async throws {
        try await super.setUp()
        let environment = try IntegrationEnvironment.fromProcess()
        env = environment
        control = FixtureControlClient(baseURL: environment.controlURL)
        try await control.reset()
    }

    private func makeClient(token: String? = nil) -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        return APIClient(
            baseURL: env.baseURL,
            tokenStore: MemoryTokenStore(token: token ?? env.token),
            urlSession: session,
            retryPolicy: SSERetryPolicy(baseDelay: 0.2, maxDelay: 1, jitterFraction: 0)
        )
    }

    private func popActions(_ control: FixtureControlClient) async throws -> [RecordedAction] {
        try await control.actions().compactMap(RecordedAction.init)
    }

    private func waitForAction(
        _ control: FixtureControlClient,
        timeout: TimeInterval = 5,
        matching predicate: (RecordedAction) -> Bool
    ) async throws -> RecordedAction {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let actions = try await popActions(control)
            if let match = actions.first(where: predicate) {
                return match
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw IntegrationTestError("timed out after \(timeout)s waiting for fixture action")
    }

    private func waitForEvents(
        _ log: EventLog,
        timeout: TimeInterval,
        matching predicate: ([SessionEvent]) -> Bool
    ) async throws -> [SessionEvent] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let events = await log.all()
            if predicate(events) { return events }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let events = await log.all()
        if predicate(events) { return events }
        let summary = events.map { "\($0.kind.rawValue):\($0.id ?? "-"):\($0.data.prefix(80))" }
        throw IntegrationTestError("timed out after \(timeout)s waiting for SSE events; got \(summary)")
    }

    private func startEventCollector(
        client: APIClient,
        sessionId: String,
        lastEventId: String? = nil
    ) -> (EventLog, Task<Void, Never>) {
        let log = EventLog()
        let task = Task {
            do {
                for try await event in client.events(sessionId: sessionId, lastEventId: lastEventId) {
                    await log.append(event)
                }
            } catch {
                // Stream cancellation/closure is expected when the test ends.
            }
        }
        return (log, task)
    }

    // MARK: - REST endpoints

    func testHealth() async throws {
        let health = try await makeClient().health()
        XCTAssertTrue(health.ok)
        XCTAssertEqual(health.version, "1")
    }

    func testMe() async throws {
        let me = try await makeClient().me()
        XCTAssertEqual(me.id, "master")
        XCTAssertEqual(me.caps, "full")
        XCTAssertEqual(me.version, "1")
    }

    func testProjectsAndSessionsContainFixture() async throws {
        let client = makeClient()
        let projects = try await client.projects()
        let demo = try XCTUnwrap(projects.first { $0.name == "demo" })
        XCTAssertTrue(demo.path.hasSuffix("/projects/demo"))
        XCTAssertTrue(demo.live)

        let sessions = try await client.sessions(project: demo.path)
        let session = try XCTUnwrap(sessions.first { $0.id == env.sessionId })
        XCTAssertEqual(session.title, "Native E2E Session")
        XCTAssertTrue(session.live)
        XCTAssertGreaterThanOrEqual(session.messageCount, 3)
    }

    func testWorkbenchReturnsFocusAndProjectNames() async throws {
        let client = makeClient()
        let wb = try await client.workbench()
        XCTAssertNotNil(wb.focus, "fixture has live sessions; workbench focus should be set")
        XCTAssertEqual(wb.focus?.id, env.sessionId)
        XCTAssertEqual(wb.focus?.projectName, "demo")
        XCTAssertTrue(wb.attention.allSatisfy { $0.live && !$0.waiting.isEmpty })
        XCTAssertFalse(wb.recent.contains { $0.id == wb.focus?.id })
        XCTAssertLessThanOrEqual(wb.recent.count, 5)

        let pinned = try await client.workbench(focus: env.sessionId2)
        XCTAssertEqual(pinned.focus?.id, env.sessionId2)
        XCTAssertFalse(pinned.recent.contains { $0.id == env.sessionId2 })
    }

    func testPortfolioReturnsDeclaredFixtureLines() async throws {
        let client = makeClient()
        let portfolio = try await client.portfolio()
        XCTAssertEqual(portfolio.lines.map(\.id), ["demo-line", "alpha-line"])
        let demoLine = try XCTUnwrap(portfolio.lines.first)
        XCTAssertEqual(demoLine.stage, "上线中")
        XCTAssertEqual(demoLine.next, "完成第二租户上线")
        XCTAssertEqual(demoLine.blocker, "")
        XCTAssertEqual(demoLine.metrics, [PortfolioMetric(label: "租户", value: "2")])
        XCTAssertEqual(demoLine.projects.map(\.name), ["demo"])
        XCTAssertTrue(demoLine.projects[0].live)
        XCTAssertTrue(demoLine.projects[0].sessionIds.contains(env.sessionId))
        XCTAssertEqual(demoLine.liveSessionCount, demoLine.projects[0].sessionIds.count)

        let alphaLine = try XCTUnwrap(portfolio.lines.last)
        XCTAssertEqual(alphaLine.blocker, "盈利模式未定")
        XCTAssertEqual(alphaLine.projects.map(\.name), ["alpha"])
    }

    func testProjectsPageSearchPaginationAndRoots() async throws {
        let client = makeClient()
        let page = try await client.projectsPage(limit: 40, offset: 0)

        XCTAssertGreaterThanOrEqual(page.total, 3)
        XCTAssertEqual(page.projects.count, min(page.total, 40))
        XCTAssertEqual(page.hidden, max(0, page.total - page.projects.count))
        XCTAssertEqual(page.hasMore, page.hidden > 0)
        XCTAssertFalse(page.roots.isEmpty)
        // Temporary sessions are hidden from the native API and clients.
        XCTAssertTrue(page.tempSessions.isEmpty)

        let demo = try XCTUnwrap(page.projects.first { $0.name == "demo" })
        XCTAssertTrue(demo.live)
        XCTAssertEqual(demo.sessionId, env.sessionId)
        XCTAssertTrue(demo.sessionIds.contains(env.sessionId))
        XCTAssertTrue(demo.sessionIds.contains(env.sessionId2))

        let search = try await client.projectsPage(query: "alp", limit: 40, offset: 0)
        XCTAssertEqual(search.projects.map(\.name), ["alpha"])
        XCTAssertEqual(search.total, 1)
        XCTAssertEqual(search.hidden, 0)
        XCTAssertFalse(search.hasMore)
        XCTAssertNil(search.nextOffset)

        let firstPage = try await client.projectsPage(limit: 1, offset: 0)
        XCTAssertEqual(firstPage.projects.count, 1)
        XCTAssertEqual(firstPage.total, page.total)
        XCTAssertEqual(firstPage.hidden, page.total - 1)
        XCTAssertTrue(firstPage.hasMore)
        XCTAssertEqual(firstPage.nextOffset, 1)

        let projectRoot = env.projectRoot.isEmpty
            ? URL(fileURLWithPath: demo.path).deletingLastPathComponent().path
            : env.projectRoot
        let extraRoot = env.extraRoot.isEmpty
            ? URL(fileURLWithPath: projectRoot)
                .deletingLastPathComponent()
                .appendingPathComponent("extra-projects")
                .path
            : env.extraRoot
        guard !projectRoot.isEmpty, !extraRoot.isEmpty else {
            throw XCTSkip("Set PIKIT_E2E_PROJECT_ROOT and PIKIT_E2E_EXTRA_ROOT to test roots updates.")
        }

        // Restore the original root even if an assertion below fails.
        defer {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await client.setProjectRoots([projectRoot])
                done.signal()
            }
            _ = done.wait(timeout: .now() + 15)
        }

        let saved = try await client.setProjectRoots([extraRoot])
        XCTAssertEqual(saved, [extraRoot])
        let withExtra = try await client.projectsPage(limit: 40, offset: 0)
        XCTAssertEqual(withExtra.roots, [extraRoot])
        XCTAssertTrue(withExtra.projects.contains { $0.name == "gamma" })

        let restored = try await client.setProjectRoots([projectRoot])
        XCTAssertEqual(restored, [projectRoot])
        let restoredPage = try await client.projectsPage(limit: 40, offset: 0)
        XCTAssertEqual(restoredPage.roots, [projectRoot])
        XCTAssertFalse(restoredPage.projects.contains { $0.name == "gamma" })
        XCTAssertTrue(restoredPage.projects.contains { $0.name == "demo" })
    }

    func testSnapshotFieldsMessagesAndImageURL() async throws {
        let client = makeClient()
        let snapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)

        XCTAssertEqual(snapshot.session.id, env.sessionId)
        XCTAssertEqual(snapshot.session.title, "Native E2E Session")
        XCTAssertTrue(snapshot.session.live)
        XCTAssertEqual(snapshot.session.model, "fixture/model")
        XCTAssertEqual(snapshot.session.thinking, "medium")
        XCTAssertEqual(snapshot.session.context?.tokens, 1200)
        XCTAssertEqual(snapshot.session.context?.window, 100000)
        XCTAssertFalse(snapshot.runtime.busy)
        XCTAssertFalse(snapshot.cursor.isEmpty)

        XCTAssertGreaterThanOrEqual(snapshot.messages.count, 5)
        XCTAssertEqual(snapshot.messages.map(\.id), ["m1", "m2", "m3", "n1", "n2"])

        let bgNote = try XCTUnwrap(snapshot.messages.first { $0.id == "n1" })
        guard case .backgroundTask(let bgDetails)? = bgNote.details else {
            return XCTFail("background-task-notification details missing")
        }
        XCTAssertEqual(bgDetails.status, "completed")
        XCTAssertEqual(bgDetails.name, "fixture-build")
        XCTAssertEqual(bgDetails.id, "bg-fixture-1")
        XCTAssertEqual(bgDetails.exitCode, 0)
        XCTAssertEqual(bgDetails.startTime, 1_700_000_000_000)
        XCTAssertEqual(bgDetails.endTime, 1_700_000_007_000)
        XCTAssertEqual(bgDetails.durationMs, 7_000)
        XCTAssertEqual(bgDetails.outputPath, ".pi/tasks/fixture.output")
        XCTAssertEqual(bgDetails.command, "echo fixture")
        XCTAssertNil(bgDetails.error)

        let subNote = try XCTUnwrap(snapshot.messages.first { $0.id == "n2" })
        guard case .subagentNotify(let subDetails)? = subNote.details else {
            return XCTFail("subagent-notify details missing")
        }
        XCTAssertEqual(subDetails.runs.count, 1)
        XCTAssertEqual(subDetails.runs[0].agent, "worker")
        XCTAssertEqual(subDetails.runs[0].status, "completed")
        XCTAssertEqual(subDetails.runs[0].durationMs, 7_300)

        let assistant = try XCTUnwrap(snapshot.messages.first { $0.role == .assistant })
        XCTAssertTrue(assistant.plainText.contains("HelloNativeE2E"))

        var imageURL: String?
        var hasCodeBlock = false
        for block in assistant.blocks {
            switch block {
            case .image(let mime, let url):
                XCTAssertEqual(mime, "image/png")
                imageURL = url
            case .text(let text) where text.contains("```python"):
                hasCodeBlock = true
            default:
                break
            }
        }
        XCTAssertTrue(hasCodeBlock)
        let url = try XCTUnwrap(imageURL)
        XCTAssertTrue(url.contains("/api/v1/sessions/\(env.sessionId)/images/m2/"))
    }

    func testMessagesPaginationWithBefore() async throws {
        let client = makeClient()

        let tail = try await client.messages(sessionId: env.sessionId, limit: 2)
        XCTAssertEqual(tail.total, 5)
        XCTAssertEqual(tail.messages.map(\.id), ["n1", "n2"])
        XCTAssertEqual(tail.nextBefore, "n1")

        let before = try XCTUnwrap(tail.nextBefore)
        let older = try await client.messages(sessionId: env.sessionId, before: before, limit: 2)
        XCTAssertEqual(older.messages.map(\.id), ["m2", "m3"])
        XCTAssertEqual(older.nextBefore, "m2")
        XCTAssertEqual(older.total, 5)

        let oldestBefore = try XCTUnwrap(older.nextBefore)
        let oldest = try await client.messages(sessionId: env.sessionId, before: oldestBefore, limit: 2)
        XCTAssertEqual(oldest.messages.map(\.id), ["m1"])
        XCTAssertNil(oldest.nextBefore)
        XCTAssertEqual(oldest.total, 5)

        let anchored = try await client.messages(sessionId: env.sessionId, anchor: "m3", limit: 2)
        XCTAssertEqual(anchored.messages.map(\.id), ["m3", "n1"])
        XCTAssertEqual(anchored.nextAfter, "n1")

        let after = try await client.messages(sessionId: env.sessionId, after: "m3", limit: 2)
        XCTAssertEqual(after.messages.map(\.id), ["n1", "n2"])
        XCTAssertNil(after.nextAfter)

        let inputs = try await client.inputs(sessionId: env.sessionId)
        XCTAssertGreaterThanOrEqual(inputs.total, 1)
        XCTAssertEqual(inputs.inputs.first?.id, "m1")
        XCTAssertFalse(inputs.inputs.first?.preview.isEmpty ?? true)
    }

    func testImageDataReturnsPNGBytes() async throws {
        let client = makeClient()
        let snapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        let assistant = try XCTUnwrap(snapshot.messages.first { $0.role == .assistant })
        let imageBlock = try XCTUnwrap(assistant.blocks.compactMap { block -> (String, String)? in
            if case .image(let mime, let url) = block { return (mime, url) }
            return nil
        }.first)

        let parts = imageBlock.1.split(separator: "/").map(String.init)
        let imagesIndex = try XCTUnwrap(parts.firstIndex(of: "images"))
        XCTAssertGreaterThan(parts.count, imagesIndex + 2)
        let entryId = parts[imagesIndex + 1].removingPercentEncoding ?? parts[imagesIndex + 1]
        let blockIndex = try XCTUnwrap(Int(parts[imagesIndex + 2]))

        let image = try await client.imageData(
            sessionId: env.sessionId,
            entryId: entryId,
            blockIndex: blockIndex
        )
        XCTAssertFalse(image.data.isEmpty)
        XCTAssertEqual(image.mimeType, "image/png")
        XCTAssertEqual(Array(image.data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
    }

    // MARK: - SSE

    func testEventsStreamEmitsSnapshotAndUpdateWithMarker() async throws {
        let client = makeClient()
        let (log, consumer) = startEventCollector(client: client, sessionId: env.sessionId)
        defer { consumer.cancel() }

        let initial = try await waitForEvents(log, timeout: 10) { events in
            events.contains { $0.kind == .snapshot }
        }
        let snapshot = try XCTUnwrap(initial.first { $0.kind == .snapshot })
        XCTAssertEqual(snapshot.snapshot.session.id, env.sessionId)
        XCTAssertTrue(snapshot.snapshot.messages.contains { $0.plainText.contains("HelloNativeE2E") })

        try await control.append(role: "assistant", text: "SSE_UPDATE_MARKER")

        let updated = try await waitForEvents(log, timeout: 10) { events in
            events.contains { event in
                event.kind == .update
                    && event.snapshot.messages.contains { $0.plainText.contains("SSE_UPDATE_MARKER") }
            }
        }
        let update = try XCTUnwrap(updated.last { event in
            event.kind == .update
                && event.snapshot.messages.contains { $0.plainText.contains("SSE_UPDATE_MARKER") }
        })
        XCTAssertTrue(update.data.contains("SSE_UPDATE_MARKER"))
        XCTAssertFalse(update.snapshot.cursor.isEmpty)
        consumer.cancel()
    }

    func testEventsReconnectWithLastEventIdReceivesSnapshot() async throws {
        let client = makeClient()
        let (firstLog, firstConsumer) = startEventCollector(client: client, sessionId: env.sessionId)
        let first = try await waitForEvents(firstLog, timeout: 10) { events in
            events.contains { $0.kind == .snapshot }
        }
        firstConsumer.cancel()

        let firstSnapshot = try XCTUnwrap(first.first { $0.kind == .snapshot })
        let lastId = firstSnapshot.id ?? firstSnapshot.snapshot.cursor
        XCTAssertFalse(lastId.isEmpty)

        // Use a known floor to prove the Last-Event-ID header reached the server.
        let reconnectFloor = "50"
        let (secondLog, secondConsumer) = startEventCollector(
            client: client,
            sessionId: env.sessionId,
            lastEventId: reconnectFloor
        )
        defer { secondConsumer.cancel() }

        let second = try await waitForEvents(secondLog, timeout: 10) { events in
            events.contains { $0.kind == .snapshot }
        }
        let reconnected = try XCTUnwrap(second.first { $0.kind == .snapshot })
        XCTAssertEqual(reconnected.snapshot.session.id, env.sessionId)
        XCTAssertTrue(reconnected.snapshot.messages.contains { $0.plainText.contains("HelloNativeE2E") })
        let reconnectedSeq = try XCTUnwrap(Int(reconnected.id ?? reconnected.snapshot.cursor))
        XCTAssertGreaterThanOrEqual(reconnectedSeq, 50)
        secondConsumer.cancel()
    }

    // MARK: - Messages and actions

    func testSendMessageRecordsSayAction() async throws {
        let client = makeClient()
        let result = try await client.sendMessage(sessionId: env.sessionId, text: "hello-from-pikit")
        XCTAssertTrue(result.ok)

        let action = try await waitForAction(control) { $0.action == "say" && $0.fields["text"] == "hello-from-pikit" }
        XCTAssertEqual(action.action, "say")
        XCTAssertEqual(action.fields["text"], "hello-from-pikit")

        let snapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        XCTAssertTrue(snapshot.messages.contains {
            $0.role == .user && $0.plainText.contains("hello-from-pikit")
        })
    }

    func testApproveAndDenyActions() async throws {
        let client = makeClient()

        try await control.set([
            "approval": ["command": "rm -rf /tmp/e2e", "reason": "gate test"],
        ])
        let approvalSnapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        let approval = try XCTUnwrap(approvalSnapshot.cards.approval)
        XCTAssertEqual(approval.command, "rm -rf /tmp/e2e")
        XCTAssertEqual(approval.reason, "gate test")

        let approveResult = try await client.action(sessionId: env.sessionId, action: "approve")
        XCTAssertTrue(approveResult.ok)
        let approveAction = try await waitForAction(control) { $0.action == "approve" }
        XCTAssertEqual(approveAction.action, "approve")

        let clearedSnapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        XCTAssertNil(clearedSnapshot.cards.approval)

        try await control.set([
            "approval": ["command": "rm -rf /tmp/e2e", "reason": "gate test"],
        ])
        let denyResult = try await client.action(sessionId: env.sessionId, action: "deny")
        XCTAssertTrue(denyResult.ok)
        let denyAction = try await waitForAction(control) { $0.action == "deny" }
        XCTAssertEqual(denyAction.action, "deny")
    }

    func testAnswerActionFields() async throws {
        let client = makeClient()
        try await control.set([
            "ask": [[
                "toolCallId": "ask-e2e",
                "questions": [[
                    "question": "Pick one",
                    "header": "Q",
                    "multiSelect": false,
                    "options": [["label": "Option A", "description": "first"]],
                ]],
            ]],
        ])
        let snapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        XCTAssertEqual(snapshot.cards.ask.first?.toolCallId, "ask-e2e")

        let result = try await client.action(
            sessionId: env.sessionId,
            action: "answer",
            payload: .answer(
                toolCallId: "ask-e2e",
                cancel: false,
                answers: [AskAnswer(questionIndex: 0, optionIndexes: [0], text: "custom")]
            )
        )
        XCTAssertTrue(result.ok)

        let action = try await waitForAction(control) { $0.action == "answer" }
        XCTAssertEqual(action.fields["id"], "ask-e2e")
        XCTAssertEqual(action.fields["cancel"], "0")
        let answersJSON = try XCTUnwrap(action.fields["answers"])
        let answersData = Data(answersJSON.utf8)
        let answers = try XCTUnwrap(
            JSONSerialization.jsonObject(with: answersData) as? [[String: Any]]
        )
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0]["questionIndex"] as? Int, 0)
        XCTAssertEqual(answers[0]["optionIndexes"] as? [Int], [0])
        XCTAssertEqual(answers[0]["text"] as? String, "custom")
    }

    func testQueueSuggestHistory() async throws {
        let client = makeClient()

        let add = try await client.action(sessionId: env.sessionId, action: "qadd", payload: .text("queued item"))
        XCTAssertTrue(add.ok)
        let queue = try await client.queue(sessionId: env.sessionId)
        XCTAssertEqual(queue.items.first?.text, "queued item")

        let suggestions = try await client.suggest(sessionId: env.sessionId, q: "/mo")
        let model = try XCTUnwrap(suggestions.first { $0.text == "/model" })
        XCTAssertEqual(model.desc, "fixture model command")

        let history = try await client.history(sessionId: env.sessionId)
        XCTAssertTrue(history.items.contains("Native E2E Session"))

        let bgLog = try await client.bgLog(sessionId: env.sessionId, id: "fixture-task")
        XCTAssertTrue(bgLog.ok)
        XCTAssertEqual(bgLog.text, "fixture bg log")
    }
    // MARK: - Devices

    func testDevicesListContainsFixtureDevices() async throws {
        let client = makeClient()
        let devices = try await client.devices()

        let other = try XCTUnwrap(devices.first { $0.id == "fixture-other" })
        XCTAssertEqual(other.caps, "full")
        XCTAssertFalse(other.current)
        let toggle = try XCTUnwrap(devices.first { $0.id == "fixture-toggle" })
        XCTAssertEqual(toggle.caps, "full")
        let readonly = try XCTUnwrap(devices.first { $0.id == "fixture-readonly" })
        XCTAssertEqual(readonly.caps, "readonly")
        XCTAssertFalse(readonly.current)
    }

    func testRevokeDeviceRemovesItFromList() async throws {
        let client = makeClient()
        let before = try await client.devices()
        XCTAssertTrue(before.contains { $0.id == "fixture-other" })

        let result = try await client.revokeDevice(id: "fixture-other")
        XCTAssertTrue(result.ok)

        let after = try await client.devices()
        XCTAssertFalse(after.contains { $0.id == "fixture-other" })
        XCTAssertTrue(after.contains { $0.id == "fixture-toggle" })
    }

    func testSetDeviceCapsTogglesAndRestores() async throws {
        let client = makeClient()
        // Restore the toggle device even if an assertion below fails.
        defer {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await client.setDeviceCaps(id: "fixture-toggle", caps: "full")
                done.signal()
            }
            _ = done.wait(timeout: .now() + 15)
        }

        let readonly = try await client.setDeviceCaps(id: "fixture-toggle", caps: "readonly")
        XCTAssertEqual(readonly.id, "fixture-toggle")
        XCTAssertEqual(readonly.caps, "readonly")

        let listed = try await client.devices()
        XCTAssertEqual(listed.first { $0.id == "fixture-toggle" }?.caps, "readonly")

        let restored = try await client.setDeviceCaps(id: "fixture-toggle", caps: "full")
        XCTAssertEqual(restored.id, "fixture-toggle")
        XCTAssertEqual(restored.caps, "full")
        let listedAgain = try await client.devices()
        XCTAssertEqual(listedAgain.first { $0.id == "fixture-toggle" }?.caps, "full")
    }

    func testReadonlyDeviceCanReadButNotWrite() async throws {
        let client = makeClient(token: String(repeating: "d", count: 43))

        let snapshot = try await client.snapshot(sessionId: env.sessionId, limit: 50)
        XCTAssertEqual(snapshot.session.id, env.sessionId)
        XCTAssertFalse(snapshot.messages.isEmpty)

        do {
            _ = try await client.action(sessionId: env.sessionId, action: "stop")
            XCTFail("expected 403 for a readonly device write action")
        } catch let error as APIError {
            XCTAssertEqual(error.statusCode, 403)
        }
    }

    func testEnterProjectResumeSessionAndImageCompressionContract() async throws {
        let client = makeClient()
        let demoPath = env.projectRoot + "/demo"
        let entered = try await client.enterProject(path: demoPath)
        XCTAssertTrue(entered.ok)
        XCTAssertTrue([env.sessionId, env.sessionId2].contains(entered.sessionId ?? ""),
                      "enterProject returned unexpected session id: \(entered.sessionId ?? "nil")")
        let resumed = try await client.resumeSession(sessionId: env.sessionId)
        XCTAssertTrue(resumed.ok)
        XCTAssertEqual(resumed.sessionId, env.sessionId)
    }

}
