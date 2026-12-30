import Foundation
import XCTest
@testable import PiKit

final class MockURLProtocol: URLProtocol {
    struct Response {
        var statusCode: Int
        var headers: [String: String]
        var chunks: [Data]
        var error: Error?

        init(
            statusCode: Int = 200,
            headers: [String: String] = ["Content-Type": "application/json"],
            body: Data = Data(),
            chunks: [Data]? = nil,
            error: Error? = nil
        ) {
            self.statusCode = statusCode
            self.headers = headers
            self.chunks = chunks ?? [body]
            self.error = error
        }

        init(statusCode: Int = 200, headers: [String: String] = ["Content-Type": "application/json"], json: String, error: Error? = nil) {
            self.init(statusCode: statusCode, headers: headers, body: Data(json.utf8), error: error)
        }
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> Response)?
    private static var bodyHandler: ((URLRequest, Data) throws -> Response)?
    private static var recordedRequests: [URLRequest] = []
    private static var recordedBodies: [Data] = []

    static func setHandler(_ handler: @escaping (URLRequest) throws -> Response) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        self.bodyHandler = nil
        recordedRequests = []
        recordedBodies = []
    }

    /// Same as `setHandler`, but also hands the extracted request body to the handler
    /// (needed by E2EE tests that must decrypt/parse POST bodies without relying on
    /// global recorded-request indices, which are racy under concurrency).
    static func setBodyHandler(_ handler: @escaping (URLRequest, Data) throws -> Response) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = nil
        self.bodyHandler = handler
        recordedRequests = []
        recordedBodies = []
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        handler = nil
        bodyHandler = nil
        recordedRequests = []
        recordedBodies = []
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static var bodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return recordedBodies
    }

    static func request(at index: Int) -> URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        guard recordedRequests.indices.contains(index) else { return nil }
        return recordedRequests[index]
    }

    static func body(at index: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard recordedBodies.indices.contains(index) else { return nil }
        return recordedBodies[index]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let request = self.request
        let body = Self.extractBody(from: request)
        let handler: ((URLRequest) throws -> Response)?
        let bodyHandler: ((URLRequest, Data) throws -> Response)?
        Self.lock.lock()
        Self.recordedRequests.append(request)
        Self.recordedBodies.append(body)
        handler = Self.handler
        bodyHandler = Self.bodyHandler
        Self.lock.unlock()

        guard handler != nil || bodyHandler != nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let response: Response
            if let bodyHandler {
                response = try bodyHandler(request, body)
            } else if let handler {
                response = try handler(request)
            } else {
                throw URLError(.badServerResponse)
            }
            if let error = response.error {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
            guard let url = request.url,
                  let http = HTTPURLResponse(
                    url: url,
                    statusCode: response.statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: response.headers
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            for chunk in response.chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

    private static func extractBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }
}

enum TestEnv {
    static let baseURL = URL(string: "http://pi.test:8000")!

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    static func makeClient(
        token: String? = "device-token",
        baseURL: URL = TestEnv.baseURL,
        retryPolicy: SSERetryPolicy = SSERetryPolicy(baseDelay: 0.01, maxDelay: 0.05, jitterFraction: 0)
    ) -> (APIClient, MemoryTokenStore) {
        let store = MemoryTokenStore(token: token)
        let client = APIClient(
            baseURL: baseURL,
            tokenStore: store,
            urlSession: makeSession(),
            retryPolicy: retryPolicy
        )
        return (client, store)
    }

    static func jsonObject(from data: Data?) throws -> [String: Any] {
        guard let data, !data.isEmpty else { return [:] }
        let object = try JSONSerialization.jsonObject(with: data)
        return object as? [String: Any] ?? [:]
    }

    static func decodeJSON(_ json: String) throws -> Data {
        Data(json.utf8)
    }
}

enum Fixtures {
    static let healthJSON = #"{"ok":true,"version":"1"}"#

    static let pairJSON = #"{"deviceToken":"dev-token-1","deviceId":"dev-1","name":"iPhone","caps":"full"}"#

    static let meJSON = #"{"id":"dev-1","name":"iPhone","caps":"full","version":"1","pushEnabled":true}"#

    static let devicesJSON = #"""
    {
      "devices": [
        {"id": "dev-1", "name": "iPhone", "caps": "full", "createdAt": 1700000000000, "current": true, "extra": 1},
        {"deviceId": "dev-2", "name": "", "caps": "readonly", "createdAt": "1700000001000", "current": "false"},
        "not-an-object"
      ]
    }
    """#

    static let deviceCapsJSON = #"""
    {"ok": true, "device": {"id": "dev-2", "name": "iPad", "caps": "readonly", "createdAt": 1700000001000, "current": false}}
    """#

    static let projectsJSON = #"""
    {
      "projects": [
        {"path": "/Users/demo/proj", "name": "proj", "shortPath": "~/proj", "live": true, "sessionId": "sess-1", "extra": 1},
        {"path": "/Users/demo/idle", "name": "", "shortPath": "", "live": false, "sessionId": null},
        "not-an-object"
      ]
    }
    """#

    static let projectsPageJSON = #"""
    {
      "projects": [
        {"path": "/Users/demo/proj", "name": "proj", "shortPath": "~/proj", "live": true, "sessionId": "sess-1", "sessionIds": ["sess-1", "sess-1b"]},
        {"path": "/Users/demo/idle", "name": "idle", "shortPath": "~/idle", "live": false, "sessionIds": ["sess-2"]},
        "not-an-object"
      ],
      "total": 12,
      "hidden": 10,
      "hasMore": true,
      "nextOffset": 2,
      "roots": ["/Users/demo", "/Users/demo/extra"],
      "tempSessions": [
        {"id": "temp-1", "cwd": "/tmp/pi-temp", "project": "/tmp/pi-temp", "shortPath": "tmp/pi-temp", "title": "Temp work"},
        "bad-item"
      ],
      "unknown": {"ignored": true}
    }
    """#

    static let sessionsJSON = #"""
    {
      "sessions": [
        {"id": "sess-1", "project": "/Users/demo/proj", "cwd": "/Users/demo/proj", "title": "Demo", "live": true, "port": 8012, "updatedAt": "2025-01-01T00:00:00Z", "messageCount": 12},
        {"id": "sess-2", "project": "", "cwd": "", "title": "", "live": "false", "port": null, "updatedAt": 1700000000, "messageCount": "3"}
      ]
    }
    """#

    static let snapshotJSON = #"""
    {
      "session": {
        "id": "sess-1",
        "cwd": "/Users/demo/proj",
        "project": "/Users/demo/proj",
        "title": "Demo session",
        "live": true,
        "port": 8012,
        "busy": false,
        "activity": "",
        "model": "provider/model",
        "thinking": "medium",
        "context": {"tokens": 1200, "window": 100000, "percent": 12},
        "queued": 2,
        "pending": false,
        "caps": "full",
        "usage": {"input": 1200, "output": 345}
      },
      "messages": [
        {"id": "m1", "role": "user", "timestamp": 1700000000000, "isError": false, "blocks": [{"type": "text", "text": "hello"}]},
        {"id": "m2", "role": "assistant", "timestamp": "1700000001000", "name": "agent", "blocks": [
          {"type": "thinking", "text": "thinking..."},
          {"type": "tool_call", "name": "bash", "arguments": "{\"command\":\"ls\"}"},
          {"type": "text", "text": "**done**"},
          {"type": "image", "mime": "image/jpeg", "url": "/api/v1/sessions/sess-1/images/m2/3"},
          {"type": "mystery", "foo": 1}
        ]},
        {"id": "m3", "role": "note", "customType": "subagent-notify", "text": "subagent done", "blocks": []},
        {"id": "m4", "role": "compaction", "blocks": []},
        {"id": "m5", "role": "futureRole", "blocks": []}
      ],
      "runtime": {"seq": 12, "busy": true, "activity": "bash ls", "usage": {"input": 10, "output": 20}},
      "cards": {
        "ask": [
          {
            "toolCallId": "call-1",
            "at": 1700000002000,
            "questions": [
              {
                "question": "Pick one",
                "header": "Choice",
                "multiSelect": false,
                "options": [
                  {"label": "A", "description": "first", "hasPreview": false},
                  {"label": "B", "description": "", "hasPreview": true}
                ]
              }
            ]
          }
        ],
        "approval": {"id": "pend-1", "pid": 1234, "reason": "risky", "command": "rm -rf build", "at": 1700000000000, "timeoutMs": 120000},
        "queue": [
          {"i": 0, "text": "next task", "at": 1700000003000},
          {"i": 1, "text": "with image", "at": "1700000004000", "image": true}
        ],
        "todos": [
          {"id": 1, "subject": "Write tests", "status": "in_progress", "activeForm": "Writing tests", "blockedBy": []},
          {"id": 2, "subject": "Ship it", "status": "completed", "active": "Shipping", "blocked": [1]},
          {"id": 3, "subject": "Tombstone", "status": "deleted"}
        ],
        "bg": [
          {"id": "task-1", "name": "build", "status": "running", "command": "swift build", "outputPath": "/tmp/out.log", "startTime": 1700000000000, "endTime": 0, "exitCode": null, "error": "", "isAgent": false}
        ],
        "workflows": [
          {
            "name": "release",
            "state": "running",
            "phase": "test",
            "history": [{"phase": "build", "after": 0}, {"phase": "test", "after": 1}],
            "agents": [
              {"label": "builder", "state": "completed", "model": {"model": "gpt", "thinking": "high"}, "accounting": {"input": 100, "output": 50, "cost": 0.02}, "durationMs": 5000},
              {"label": "tester", "state": "running", "model": "provider/m", "tokens": 200, "cost": 0.005, "ms": 2500}
            ],
            "usage": {"tokens": 350, "costUsd": 0.025, "durationMs": 7500}
          }
        ],
        "subagents": [
          {"id": "run-1", "active": true, "state": "running", "agent": "worker", "task": "fix bug", "lastTool": "bash ls", "tokens": 500, "cost": 0.01, "turns": 3, "tools": 4, "step": 1, "stepCount": 2, "startTime": 1700000000000, "endTime": 0, "ms": 10000},
          {"runId": "run-2", "state": "completed", "agent": "reviewer", "tokens": 100}
        ]
      },
      "cursor": "12",
      "unknownTopLevel": {"ignored": true}
    }
    """#

    static let messagePageJSON = #"""
    {
      "messages": [
        {"id": "m1", "role": "user", "timestamp": 1, "blocks": [{"type": "text", "text": "older"}]},
        {"id": "m2", "role": "assistant", "timestamp": 2, "blocks": [{"type": "text", "text": "newer"}]}
      ],
      "nextBefore": "m1",
      "total": 42
    }
    """#

    static let snapshotEventJSON = #"{"session":{"id":"sess-1","live":true,"busy":true,"caps":"full","usage":{"input":1,"output":2}},"messages":[],"runtime":{"seq":1,"busy":true,"activity":"","usage":{"input":1,"output":2}},"cards":{"ask":[],"approval":null,"queue":[],"todos":[],"bg":[],"workflows":[],"subagents":[]},"cursor":"1"}"#

    static let updateEventJSON = #"{"session":{"id":"sess-1","live":true,"busy":false,"caps":"full","usage":{"input":3,"output":4}},"messages":[],"runtime":{"seq":2,"busy":false,"activity":"","usage":{"input":3,"output":4}},"cards":{"ask":[],"approval":null,"queue":[],"todos":[],"bg":[],"workflows":[],"subagents":[]},"cursor":"2"}"#

    static let queueJSON = #"""
    {"items": [{"i": 0, "text": "queued one", "at": 1700000000000}, {"i": 2, "text": "image one", "at": 1700000001000, "image": true}], "pending": true, "armed": false}
    """#

    static let suggestionsJSON = #"""
    {"items": [{"text": "/model", "desc": "provider/model", "current": true}, {"label": "/help", "desc": "help", "current": false}]}
    """#

    static let historyJSON = #"""
    {"items": ["first prompt", "second prompt", 42]}
    """#

    static let bgLogJSON = #"""
    {"ok": true, "id": "task-1", "text": "line one\nline two\n"}
    """#
}
