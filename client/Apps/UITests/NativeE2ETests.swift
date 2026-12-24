import XCTest

/// G3 machine gate: drives the real iOS app against the deterministic fixture
/// (`scripts/native_fixture.py`) using the test-only launch environment honored by
/// `AppModel`.
final class NativeE2ETests: XCTestCase {
    private enum Fixture {
        static let baseURL = "http://127.0.0.1:8137"
        static let controlURL = "http://127.0.0.1:8138"
        static let token = String(repeating: "a", count: 32)
        static let sessionId = "01a20000-0000-7000-8000-000000000001"
        static let tempSessionId = "01a20000-0000-7000-8000-000000000003"
        static let askToolCallId = "ask-e2e"
        static let updateMarker = "SSE_UPDATE_MARKER"
        static let sentText = "from-ui-test"
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        resetFixture()
    }

    override func tearDownWithError() throws {
        resetFixture()
        try super.tearDownWithError()
    }

    func testNativeE2EFlow() throws {
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()

        // Home: temporary sessions render in their own section before any project is opened.
        let tempRow = waitForElement(app, "temp.session.\(Fixture.tempSessionId)", timeout: 20)
        XCTAssertTrue(tempRow.exists, "temporary session row is missing")

        // Settings exposes the project roots editor; dismissing it reloads Home.
        let settingsButton = waitForElement(app, "home.settings", timeout: 10)
        tap(settingsButton, in: app)
        let rootsEditor = waitForElement(app, "settings.roots.editor", timeout: 10)
        XCTAssertTrue(rootsEditor.exists, "project roots editor is missing")
        let doneButton = waitForElement(app, "settings.done", timeout: 10)
        tap(doneButton, in: app)

        // Home -> project.demo -> session.<sid>
        let projectRow = waitForElement(app, "project.demo", timeout: 20)
        tap(projectRow, in: app)
        let newSessionButton = waitForElement(app, "project.newSession", timeout: 20)
        XCTAssertTrue(newSessionButton.exists)
        let sessionRow = waitForElement(app, "session.\(Fixture.sessionId)", timeout: 20)
        tap(sessionRow, in: app)

        // Transcript renders the fixture assistant text.
        waitForText(app, containing: "HelloNativeE2E", timeout: 20)

        // SSE update from /__control/append reaches the transcript.
        appendMessage(role: "assistant", text: Fixture.updateMarker)
        waitForText(app, containing: Fixture.updateMarker, timeout: 15)

        // Composer send -> fake bridge records action=say with fields.text.
        let editor = waitForElement(app, "composer.editor", timeout: 15)
        tap(editor, in: app)
        editor.typeText(Fixture.sentText)
        let sendButton = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(
            waitUntil(timeout: 5) { sendButton.isEnabled },
            "composer.send never became enabled after typing"
        )
        tap(sendButton, in: app)
        let sayAction = waitForAction(timeout: 10) { $0["action"] as? String == "say" }
        let sayFields = try XCTUnwrap(sayAction?["fields"] as? [String: Any], "say action missing fields")
        XCTAssertEqual(sayFields["text"] as? String, Fixture.sentText)
        waitForText(app, containing: Fixture.sentText, timeout: 15)

        // Approval card -> approve -> action approve.
        setFixtureState([
            "approval": [
                "command": "rm -rf /tmp/e2e",
                "reason": "gate test",
            ],
        ])
        let approveButton = waitForElement(app, "approval.approve", timeout: 15)
        tap(approveButton, in: app)
        let approveAction = waitForAction(timeout: 10) { $0["action"] as? String == "approve" }
        XCTAssertNotNil(approveAction, "approve action was not recorded")

        // Ask card -> select option 0.0 -> submit -> action answer.
        setFixtureState([
            "ask": [[
                "toolCallId": Fixture.askToolCallId,
                "questions": [[
                    "question": "Pick one",
                    "header": "Q",
                    "multiSelect": false,
                    "options": [["label": "Option A", "description": "first"]],
                ]],
            ]],
        ])
        let option = waitForElement(app, "ask.option.0.0", timeout: 15)
        tap(option, in: app)
        let submit = waitForElement(app, "ask.submit", timeout: 10)
        tap(submit, in: app)
        let answerAction = waitForAction(timeout: 10) { $0["action"] as? String == "answer" }
        let answerFields = try XCTUnwrap(answerAction?["fields"] as? [String: Any], "answer action missing fields")
        XCTAssertEqual(answerFields["id"] as? String, Fixture.askToolCallId)
        XCTAssertEqual(answerFields["cancel"] as? String, "0")
        let answersJSON = try XCTUnwrap(answerFields["answers"] as? String, "answer action missing answers")
        let answersData = Data(answersJSON.utf8)
        let answers = try XCTUnwrap(
            JSONSerialization.jsonObject(with: answersData) as? [[String: Any]],
            "answers is not a JSON array"
        )
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0]["questionIndex"] as? Int, 0)
        XCTAssertEqual(answers[0]["optionIndexes"] as? [Int], [0])

        resetFixture()
    }

    // MARK: - UI helpers

    private func waitForElement(
        _ app: XCUIApplication,
        _ identifier: String,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if element.waitForExistence(timeout: timeout) {
            return element
        }
        XCTFail("Timed out waiting for element \(identifier)\n\(app.debugDescription)", file: file, line: line)
        return element
    }

    private func waitForText(
        _ app: XCUIApplication,
        containing needle: String,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let predicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", needle, needle)
        let element = app.staticTexts.matching(predicate).firstMatch
        if element.waitForExistence(timeout: timeout) {
            return
        }
        let textPredicate = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", needle, needle)
        let other = app.descendants(matching: .any).matching(textPredicate).firstMatch
        if other.waitForExistence(timeout: 2) {
            return
        }
        XCTFail("Timed out waiting for text containing \(needle)\n\(app.debugDescription)", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        if !element.isHittable {
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists {
                scrollView.swipeUp()
            }
        }
        element.tap()
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return condition()
    }

    // MARK: - Fixture control helpers (synchronous HTTP)

    @discardableResult
    private func controlRequest(
        method: String,
        path: String,
        json: [String: Any]? = nil,
        timeout: TimeInterval = 10
    ) -> (status: Int, data: Data) {
        var request = URLRequest(url: URL(string: Fixture.controlURL + path)!)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let json {
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResponseBox()
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            box.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            box.data = data ?? Data()
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 5)
        return (box.status, box.data)
    }

    private final class ResponseBox: @unchecked Sendable {
        var status: Int = 0
        var data: Data = Data()
    }

    private func resetFixture() {
        let response = controlRequest(method: "POST", path: "/__control/reset")
        XCTAssertEqual(response.status, 200, "fixture reset failed")
    }

    private func appendMessage(role: String, text: String) {
        let response = controlRequest(
            method: "POST",
            path: "/__control/append",
            json: ["role": role, "text": text]
        )
        XCTAssertEqual(response.status, 200, "fixture append failed")
    }

    private func setFixtureState(_ state: [String: Any]) {
        let response = controlRequest(method: "POST", path: "/__control/set", json: state)
        XCTAssertEqual(response.status, 200, "fixture set failed")
    }

    private func popActions() -> [[String: Any]] {
        let response = controlRequest(method: "GET", path: "/__control/actions")
        guard response.status == 200,
              let object = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
              let actions = object["actions"] as? [[String: Any]]
        else {
            return []
        }
        return actions
    }

    private func waitForAction(
        timeout: TimeInterval,
        matching predicate: ([String: Any]) -> Bool
    ) -> [String: Any]? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let match = popActions().first(where: predicate) {
                return match
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        return popActions().first(where: predicate)
    }
}
