import XCTest

/// G3 machine gate: drives the real iOS app against the deterministic fixture
/// (`scripts/native_fixture.py`) using the test-only launch environment honored by
/// `AppModel`.
final class NativeE2ETests: XCTestCase {
    private enum Fixture {
        /// Simulator gates use loopback; a physical-device run passes the Mac's
        /// Bonjour hostname via the `PI_E2E_LAN_HOST` build setting / Info.plist key.
        static var lanHost: String {
            let raw = Bundle(for: NativeE2ETests.self)
                .object(forInfoDictionaryKey: "PI_E2E_LAN_HOST") as? String ?? ""
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        static var baseURL: String {
            lanHost.isEmpty ? "http://127.0.0.1:8137" : "http://\(lanHost):8137"
        }
        static var controlURL: String {
            lanHost.isEmpty ? "http://127.0.0.1:8138" : "http://\(lanHost):8138"
        }
        static let token = String(repeating: "a", count: 32)
        static let sessionId = "01a20000-0000-7000-8000-000000000001"
        static let tempSessionId = "01a20000-0000-7000-8000-000000000003"
        static let askToolCallId = "ask-e2e"
        static let updateMarker = "SSE_UPDATE_MARKER"
        static let sentText = "from-ui-test"
    }

    private var isDeviceFixtureMode: Bool { !Fixture.lanHost.isEmpty }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        if !isDeviceFixtureMode { resetFixture() }
    }

    override func tearDownWithError() throws {
        if !isDeviceFixtureMode { resetFixture() }
        try super.tearDownWithError()
    }

    func testNativeE2EFlow() throws {
        if isDeviceFixtureMode {
            try runDeviceFixtureFlow()
            return
        }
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
        let otherDevice = waitForElement(app, "settings.device.fixture-other", timeout: 15)
        XCTAssertTrue(otherDevice.exists, "device management row is missing")
        // Caps toggle for another device: Full access -> Read-only -> Full access.
        let capsLabel = waitForElement(app, "settings.device.capsLabel.fixture-other", timeout: 15)
        let initialCaps = capsLabel.label
        let capsButton = app.buttons.matching(identifier: "settings.device.caps.fixture-other").firstMatch
        XCTAssertTrue(capsButton.waitForExistence(timeout: 10), "caps toggle missing")
        tap(capsButton, in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { capsLabel.label != initialCaps },
                      "caps label did not change after toggle")
        tap(capsButton, in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { capsLabel.label == initialCaps },
                      "caps label did not restore after second toggle")
        // Revoke another device after confirmation alert.
        let revokeButton = app.buttons.matching(identifier: "settings.device.revoke.fixture-other").firstMatch
        XCTAssertTrue(revokeButton.waitForExistence(timeout: 10), "revoke button missing")
        tap(revokeButton, in: app)
        let alertConfirm = app.alerts.buttons["Revoke"]
        XCTAssertTrue(alertConfirm.waitForExistence(timeout: 10), "revoke confirmation alert missing")
        alertConfirm.tap()
        XCTAssertTrue(waitUntil(timeout: 15) { !app.otherElements["settings.device.fixture-other"].exists
            && !app.buttons["settings.device.fixture-other"].exists },
            "revoked device row still present")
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
        XCTAssertTrue(waitForElement(app, "session.share", timeout: 10).exists,
                      "share link button is missing")
        XCTAssertTrue(waitForElement(app, "msg.share.m2", timeout: 10).exists,
                      "message share button is missing")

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

        // Queue edit UI: an image-only (empty text) queue item gets a caption -> qedit carries i + text.
        setFixtureState(["queue": [[
            "i": 7,
            "text": "",
            "image": true,
            "at": 1700000000000,
        ]]])
        let queueButton = app.buttons.matching(identifier: "session.queue").firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 15), "queue toolbar button missing")
        tap(queueButton, in: app)
        let editQueueButton = waitForElement(app, "queue.edit.7", timeout: 15)
        tap(editQueueButton, in: app)
        let editText = waitForElement(app, "queue.edit.text", timeout: 10)
        tap(editText, in: app)
        editText.typeText("edited caption")
        let saveQueueEdit = waitForElement(app, "queue.edit.save", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { saveQueueEdit.isEnabled }, "queue edit save never enabled")
        tap(saveQueueEdit, in: app)
        let qeditAction = waitForAction(timeout: 10) { $0["action"] as? String == "qedit" }
        let qeditFields = try XCTUnwrap(qeditAction?["fields"] as? [String: Any], "qedit action missing fields")
        XCTAssertEqual(qeditFields["i"] as? String, "7")
        XCTAssertEqual(qeditFields["text"] as? String, "edited caption")
        let queueDone = waitForElement(app, "queue.done", timeout: 10)
        tap(queueDone, in: app)

        resetFixture()
    }

    /// Deep link launch: `piapp://session/<sid>` routes straight to the session without
    /// any project/session taps, rendering the transcript and composer.
    func testNativeE2EDeepLink() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }

        waitForText(app, containing: "HelloNativeE2E", timeout: 20)
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 15).exists,
                      "composer is missing after deep link navigation")
    }

    /// Physical-device run: the test runner cannot reach the Mac over the local
    /// network (iOS Local Network permission applies to the app, not the runner), so
    /// every assertion is UI-driven; the fixture starts with approval/ask/queue/bg
    /// cards seeded (`--device-baseline`) and clears approval/ask on action.
    private func runDeviceFixtureFlow() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        allowLocalNetworkIfNeeded(app)

        let tempRow = waitForElement(app, "temp.session.\(Fixture.tempSessionId)", timeout: 30)
        XCTAssertTrue(tempRow.exists, "temporary session row missing on device")
        let projectRow = waitForElement(app, "project.demo", timeout: 30)
        tap(projectRow, in: app)
        let newSessionButton = waitForElement(app, "project.newSession", timeout: 20)
        XCTAssertTrue(newSessionButton.exists)
        let sessionRow = waitForElement(app, "session.\(Fixture.sessionId)", timeout: 20)
        tap(sessionRow, in: app)

        waitForText(app, containing: "HelloNativeE2E", timeout: 30)
        XCTAssertTrue(waitForElement(app, "session.share", timeout: 10).exists,
                      "share link button is missing")
        XCTAssertTrue(waitForElement(app, "msg.share.m2", timeout: 10).exists,
                      "message share button is missing")

        // Approval card was seeded by the fixture; approving must clear it via SSE.
        let approveButton = waitForElement(app, "approval.approve", timeout: 20)
        tap(approveButton, in: app)
        XCTAssertTrue(
            waitUntil(timeout: 15) { !app.buttons["approval.approve"].exists },
            "approval card did not disappear after approve"
        )

        // Ask card: select option 0.0, submit; fixture clears ask state.
        let option = waitForElement(app, "ask.option.0.0", timeout: 20)
        tap(option, in: app)
        let submit = waitForElement(app, "ask.submit", timeout: 10)
        tap(submit, in: app)
        XCTAssertTrue(
            waitUntil(timeout: 15) { !app.buttons["ask.submit"].exists },
            "ask card did not disappear after submit"
        )

        // Background task log sheet.
        let bgLogButton = waitForElement(app, "bg.log.bg-1", timeout: 20)
        tap(bgLogButton, in: app)
        let logText = waitForElement(app, "bglog.text", timeout: 20)
        XCTAssertTrue((logText.label + " " + (logText.value as? String ?? "")).contains("fixture bg log"))
        let closeLog = waitForElement(app, "bglog.close", timeout: 10)
        tap(closeLog, in: app)

        // Send a message: fake bridge appends it and SSE updates the transcript.
        let editor = waitForElement(app, "composer.editor", timeout: 15)
        tap(editor, in: app)
        editor.typeText(Fixture.sentText)
        let sendButton = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { sendButton.isEnabled }, "send never enabled")
        tap(sendButton, in: app)
        waitForText(app, containing: Fixture.sentText, timeout: 20)

        // Background -> foreground -> rotation keeps the session usable.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        app.activate()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 20).exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 15).exists)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 15).exists)
    }

    private func allowLocalNetworkIfNeeded(_ app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            for label in ["Allow", "允许"] where springboard.buttons[label].exists {
                springboard.buttons[label].tap()
                return
            }
            if app.buttons["project.demo"].exists || app.staticTexts["project.demo"].exists {
                return
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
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
        var attempts = 0
        while !element.isHittable && attempts < 4 {
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists {
                scrollView.swipeUp()
            }
            attempts += 1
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
