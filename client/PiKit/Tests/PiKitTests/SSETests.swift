import XCTest
@testable import PiKit

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SessionEvent] = []

    func append(_ event: SessionEvent) {
        lock.lock()
        defer { lock.unlock() }
        events.append(event)
    }

    func snapshot() -> [SessionEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

final class SSETests: XCTestCase {
    override func tearDown() {
        MockURLProtocol.reset()
        super.tearDown()
    }

    private func chunks(of text: String, size: Int = 19) -> [Data] {
        let data = Data(text.utf8)
        guard !data.isEmpty else { return [] }
        return stride(from: 0, to: data.count, by: size).map { start in
            data.subdata(in: start..<min(start + size, data.count))
        }
    }

    private func sseResponse(_ text: String, chunked: Bool = false) -> MockURLProtocol.Response {
        MockURLProtocol.Response(
            statusCode: 200,
            headers: ["Content-Type": "text/event-stream"],
            chunks: chunked ? chunks(of: text) : [Data(text.utf8)]
        )
    }

    private func snapshotEventStream(splitData: Bool = false) -> String {
        let body: String
        if splitData {
            let json = Fixtures.snapshotEventJSON
            let splitIndex = json.range(of: "\"messages\"")?.lowerBound ?? json.index(json.startIndex, offsetBy: json.count / 2)
            let first = String(json[..<splitIndex])
            let second = String(json[splitIndex...])
            body = "data: \(first)\ndata: \(second)\n"
        } else {
            body = "data: \(Fixtures.snapshotEventJSON)\n"
        }
        return ": ping\n\n" + "event: snapshot\nid: 1\n" + body + "\n"
    }

    private func updateEventStream() -> String {
        "event: update\nid: 2\ndata: \(Fixtures.updateEventJSON)\n\n"
    }

    // MARK: - Parser

    func testParserJoinsMultiLineDataAndParsesEventAndId() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: ": ping"))
        XCTAssertNil(parser.consume(line: ""))
        XCTAssertNil(parser.consume(line: "event: update"))
        XCTAssertNil(parser.consume(line: "id: 7"))
        XCTAssertNil(parser.consume(line: "data: {\"a\":"))
        XCTAssertNil(parser.consume(line: "data: 1}"))
        let event = parser.consume(line: "")
        XCTAssertEqual(event?.event, "update")
        XCTAssertEqual(event?.id, "7")
        XCTAssertEqual(event?.data, "{\"a\":\n1}")
        XCTAssertEqual(parser.lastEventId, "7")
    }

    func testParserStripsOneLeadingSpaceAndHandlesCRLFAndComments() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: "\u{FEFF}event: snapshot\r"))
        XCTAssertNil(parser.consume(line: "data:  two spaces\r"))
        XCTAssertNil(parser.consume(line: ": heartbeat during event"))
        XCTAssertNil(parser.consume(line: "data: tail\r"))
        let event = parser.consume(line: "\r")
        XCTAssertEqual(event?.event, "snapshot")
        XCTAssertEqual(event?.data, " two spaces\ntail")
    }

    func testParserPersistsLastEventId() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: "id: 3"))
        XCTAssertNil(parser.consume(line: "data: one"))
        let first = parser.consume(line: "")
        XCTAssertEqual(first?.id, "3")
        XCTAssertNil(parser.consume(line: "data: two"))
        let second = parser.consume(line: "")
        XCTAssertEqual(second?.id, "3")
        XCTAssertEqual(second?.event, "message")
        XCTAssertNil(parser.consume(line: "id: 4"))
        XCTAssertNil(parser.consume(line: "data: three"))
        let third = parser.consume(line: "")
        XCTAssertEqual(third?.id, "4")
        XCTAssertEqual(parser.lastEventId, "4")
    }

    func testParserDoesNotDispatchWithoutData() {
        var parser = SSEParser()
        XCTAssertNil(parser.consume(line: "event: update"))
        XCTAssertNil(parser.consume(line: "id: 9"))
        XCTAssertNil(parser.consume(line: ""))
        XCTAssertNil(parser.consume(line: "event: snapshot"))
        XCTAssertNil(parser.consume(line: "data: partial"))
        let dispatched = parser.consume(line: "")
        XCTAssertEqual(dispatched?.event, "snapshot")
        XCTAssertEqual(dispatched?.data, "partial")
        XCTAssertNil(parser.consume(line: ""))
    }

    func testRetryPolicyBackoffAndJitter() {
        let policy = SSERetryPolicy(baseDelay: 0.5, maxDelay: 4, jitterFraction: 0.25)
        XCTAssertEqual(policy.delay(forAttempt: 0, jitterUnit: 0), 0.5, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 0, jitterUnit: 1), 0.375, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 1, jitterUnit: 0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 2, jitterUnit: 0), 2.0, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 3, jitterUnit: 0), 4.0, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 10, jitterUnit: 0), 4.0, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 10, jitterUnit: 1), 3.0, accuracy: 1e-9)
        XCTAssertEqual(policy.delay(forAttempt: 0, jitterUnit: 0.5), 0.4375, accuracy: 1e-9)

        for attempt in 0..<6 {
            let delay = policy.delay(forAttempt: attempt)
            let maximum = min(4, 0.5 * pow(2, Double(attempt)))
            XCTAssertGreaterThanOrEqual(delay, maximum * 0.75 - 1e-9)
            XCTAssertLessThanOrEqual(delay, maximum + 1e-9)
        }
    }

    // MARK: - Client stream

    func testEventsStreamsMultilineSnapshotThenReconnectsWithLastEventId() async throws {
        let firstEvents = snapshotEventStream(splitData: true)
        let secondEvents = updateEventStream()
        MockURLProtocol.setHandler { request in
            let count = MockURLProtocol.requests.count
            // Recorded request count already includes this one.
            if request.url?.path != "/api/v1/sessions/sess-1/events" {
                return MockURLProtocol.Response(statusCode: 404, json: #"{"error":"not_found"}"#)
            }
            if count <= 1 {
                return self.sseResponse(firstEvents, chunked: true)
            }
            if count == 2 {
                return self.sseResponse(secondEvents)
            }
            return self.sseResponse("")
        }

        let (client, _) = TestEnv.makeClient()
        let expectation = expectation(description: "received snapshot and update")
        let collector = EventCollector()
        let task = Task {
            do {
                for try await event in client.events(sessionId: "sess-1") {
                    collector.append(event)
                    if collector.snapshot().count >= 2 {
                        expectation.fulfill()
                        break
                    }
                }
            } catch {
                XCTFail("stream failed: \(error)")
                expectation.fulfill()
            }
        }
        await fulfillment(of: [expectation], timeout: 5)
        task.cancel()

        let events = collector.snapshot()
        XCTAssertGreaterThanOrEqual(events.count, 2)
        guard events.count >= 2 else { return }
        XCTAssertEqual(events[0].kind, .snapshot)
        XCTAssertEqual(events[0].event, "snapshot")
        XCTAssertEqual(events[0].id, "1")
        XCTAssertEqual(events[0].snapshot.cursor, "1")
        XCTAssertTrue(events[0].snapshot.session.busy)
        XCTAssertEqual(events[1].kind, .update)
        XCTAssertEqual(events[1].event, "update")
        XCTAssertEqual(events[1].id, "2")
        XCTAssertEqual(events[1].snapshot.cursor, "2")
        XCTAssertFalse(events[1].snapshot.session.busy)

        let firstRequest = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(firstRequest.httpMethod, "GET")
        XCTAssertEqual(firstRequest.url?.path, "/api/v1/sessions/sess-1/events")
        XCTAssertEqual(firstRequest.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(firstRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
        XCTAssertNil(firstRequest.value(forHTTPHeaderField: "Last-Event-ID"))

        let secondRequest = try XCTUnwrap(MockURLProtocol.request(at: 1))
        XCTAssertEqual(secondRequest.url?.path, "/api/v1/sessions/sess-1/events")
        XCTAssertEqual(secondRequest.value(forHTTPHeaderField: "Last-Event-ID"), "1")
        XCTAssertEqual(secondRequest.value(forHTTPHeaderField: "Authorization"), "Bearer device-token")
    }

    func testEventsSendsProvidedLastEventIdOnFirstRequest() async throws {
        MockURLProtocol.setHandler { _ in
            self.sseResponse(self.snapshotEventStream())
        }
        let (client, _) = TestEnv.makeClient()
        let expectation = expectation(description: "received event")
        let collector = EventCollector()
        let task = Task {
            do {
                for try await event in client.events(sessionId: "sess-1", lastEventId: "4") {
                    collector.append(event)
                    expectation.fulfill()
                    break
                }
            } catch {
                XCTFail("stream failed: \(error)")
                expectation.fulfill()
            }
        }
        await fulfillment(of: [expectation], timeout: 5)
        task.cancel()

        let request = try XCTUnwrap(MockURLProtocol.request(at: 0))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Last-Event-ID"), "4")
        XCTAssertEqual(collector.snapshot().first?.snapshot.cursor, "1")
    }

    func testEventsRetriesAfterServerError() async throws {
        MockURLProtocol.setHandler { _ in
            let count = MockURLProtocol.requests.count
            if count <= 1 {
                return MockURLProtocol.Response(statusCode: 503, json: #"{"error":"busy"}"#)
            }
            return self.sseResponse(self.snapshotEventStream())
        }
        let retry = SSERetryPolicy(baseDelay: 0.01, maxDelay: 0.05, jitterFraction: 0)
        let (client, _) = TestEnv.makeClient(retryPolicy: retry)
        let expectation = expectation(description: "received event after retry")
        let collector = EventCollector()
        let task = Task {
            do {
                for try await event in client.events(sessionId: "sess-1") {
                    collector.append(event)
                    expectation.fulfill()
                    break
                }
            } catch {
                XCTFail("stream failed: \(error)")
                expectation.fulfill()
            }
        }
        await fulfillment(of: [expectation], timeout: 5)
        task.cancel()

        XCTAssertEqual(collector.snapshot().count, 1)
        XCTAssertGreaterThanOrEqual(MockURLProtocol.requests.count, 2)
        XCTAssertNil(MockURLProtocol.request(at: 1)?.value(forHTTPHeaderField: "Last-Event-ID"))
    }

    func testEventsFailsFastOnUnauthorized() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 403, json: #"{"error":"invalid_token"}"#)
        }
        let (client, _) = TestEnv.makeClient()
        do {
            for try await _ in client.events(sessionId: "sess-1") {
                XCTFail("should not emit events")
            }
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .http)
            XCTAssertEqual(error.statusCode, 403)
            XCTAssertEqual(error.code, "invalid_token")
            XCTAssertEqual(MockURLProtocol.requests.count, 1)
        }
    }

    func testEventsFailsOnMalformedSnapshotPayload() async throws {
        MockURLProtocol.setHandler { _ in
            self.sseResponse("event: snapshot\nid: 1\ndata: not-json\n\n")
        }
        let (client, _) = TestEnv.makeClient()
        do {
            for try await _ in client.events(sessionId: "sess-1") {
                XCTFail("should not emit events")
            }
            XCTFail("expected error")
        } catch let error as APIError {
            XCTAssertEqual(error.kind, .decoding)
            XCTAssertEqual(MockURLProtocol.requests.count, 1)
        }
    }

    func testTaskCancellationStopsReconnectLoop() async throws {
        MockURLProtocol.setHandler { _ in
            MockURLProtocol.Response(statusCode: 503, json: #"{"error":"busy"}"#)
        }
        let retry = SSERetryPolicy(baseDelay: 5, maxDelay: 5, jitterFraction: 0)
        let (client, _) = TestEnv.makeClient(retryPolicy: retry)

        let task = Task {
            do {
                for try await _ in client.events(sessionId: "sess-1") {}
            } catch {
                // Cancellation surfaces here or as stream completion.
            }
        }
        // Give the first attempt time to fail and enter the 5 s backoff sleep.
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)

        let start = Date()
        task.cancel()
        await task.value
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 1.5)
        XCTAssertEqual(MockURLProtocol.requests.count, 1)
    }
}
