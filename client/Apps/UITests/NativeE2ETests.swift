import XCTest
import UIKit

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
        static let readonlyToken = String(repeating: "d", count: 43)
        static let sessionId = "01a20000-0000-7000-8000-000000000001"
        static let sessionId2 = "01a20000-0000-7000-8000-000000000002"
        static let tempSessionId = "01a20000-0000-7000-8000-000000000003"
        static let historySessionId = "01a20000-0000-7000-8000-0000000000f1"
        static let branchedSessionId = "01a20000-0000-7000-8000-0000000000b1"
        static let askToolCallId = "ask-e2e"
        static let updateMarker = "SSE_UPDATE_MARKER"
        static let sentText = "from-ui-test"
        /// Workflow card fixture injected through `PI_E2E_WORKFLOWS_JSON` (DEBUG only).
        /// `release` covers phase slicing/collapse, the last-4 agent expansion, the
        /// hidden-agent count, raw head duration and the 5 s running-agent bucket;
        /// `nightly` covers an empty `phaseHistory` fallback and a completed workflow;
        /// `hotfix` covers a non-last running phase; `paused`/`awaiting` cover active
        /// non-running run states (pi-extensible-workflows paused/awaiting_input).
        static let workflowCardsJSON = """
        [
          {
            "name": "release",
            "state": "running",
            "phase": "review",
            "history": [
              {"phase": "build", "after": 0},
              {"phase": "test", "after": 2},
              {"phase": "review", "after": 4}
            ],
            "agents": [
              {"label": "planner", "state": "completed", "model": "prov/planner:high", "tokens": 100, "cost": 0.001, "ms": 10000},
              {"label": "builder-A", "state": "completed", "model": "prov/builder", "tokens": 500, "cost": 0.02, "ms": 30000},
              {"label": "tester-1", "state": "completed", "model": "prov/tester", "tokens": 200, "cost": 0.004, "ms": 5000},
              {"label": "tester-2", "state": "failed", "model": "prov/tester", "tokens": 300, "cost": 0.006, "ms": 15000},
              {"label": "reviewer-1", "state": "queued", "model": "prov/reviewer", "tokens": 0, "cost": 0, "ms": 0},
              {"label": "reviewer-2", "state": "queued", "model": "prov/reviewer", "tokens": 0, "cost": 0, "ms": 0},
              {"label": "reviewer-3", "state": "running", "model": "prov/reviewer", "tokens": 400, "cost": 0.02, "ms": 7300},
              {"label": "reviewer-4", "state": "queued", "model": "prov/reviewer", "tokens": 0, "cost": 0, "ms": 0},
              {"label": "reviewer-5", "state": "queued", "model": "prov/reviewer", "tokens": 0, "cost": 0, "ms": 0}
            ],
            "tokens": 1500,
            "cost": 0.42,
            "ms": 7500
          },
          {
            "name": "nightly",
            "state": "completed",
            "phase": "ship",
            "history": [],
            "agents": [
              {"label": "deployer", "state": "completed", "model": "prov/deployer", "tokens": 50, "cost": 0.001, "ms": 7300}
            ],
            "tokens": 50,
            "cost": 0.001,
            "ms": 7500
          },
          {
            "name": "hotfix",
            "state": "running",
            "phase": "fix",
            "history": [
              {"phase": "diag", "after": 0},
              {"phase": "fix", "after": 1}
            ],
            "agents": [
              {"label": "debugger", "state": "running", "model": "prov/debugger", "tokens": 100, "cost": 0.002, "ms": 7300},
              {"label": "patcher", "state": "queued", "model": "prov/patcher", "tokens": 0, "cost": 0, "ms": 0}
            ],
            "tokens": 100,
            "cost": 0.002,
            "ms": 7300
          },
          {
            "name": "paused-flow",
            "state": "paused",
            "phase": "wait",
            "history": [{"phase": "wait", "after": 0}],
            "agents": [
              {"label": "waiter", "state": "paused", "model": "prov/waiter", "tokens": 0, "cost": 0, "ms": 1000}
            ],
            "tokens": 0,
            "cost": 0,
            "ms": 1000
          },
          {
            "name": "awaiting-flow",
            "state": "awaiting_input",
            "phase": "approve",
            "history": [{"phase": "approve", "after": 0}],
            "agents": [
              {"label": "approver", "state": "queued", "model": "prov/approver", "tokens": 0, "cost": 0, "ms": 0}
            ],
            "tokens": 0,
            "cost": 0,
            "ms": 1000
          }
        ]
        """
    }

    /// Accessibility audit passes this gate enforces. Contrast/dynamicType/textClipped
    /// are excluded: they are documented exceptions (see DESIGN.md / NATIVE_GATES.md)
    /// and the contrast pass is both false-positive-prone on custom SwiftUI surfaces and
    /// slow enough to trip the audit watchdog on a full transcript.
    private static let enforcedAuditTypes = XCUIAccessibilityAuditType(rawValue:
        (1 << 1)   // elementDetection
        | (1 << 2) // hitRegion
        | (1 << 3) // sufficientElementDescription
        | (1 << 18) // trait
        | (1 << 32) // action
        | (1 << 33) // parentChild
    )

    private var isDeviceFixtureMode: Bool { !Fixture.lanHost.isEmpty }

    /// Opt-in for control-plane probes on a physical device (set `TEST_RUNNER_PI_E2E_DEVICE_PROBES=1`);
    /// skipped by default so the device baseline fixture stays read-only for the G5a suite.
    private var deviceProbesEnabled: Bool {
        isDeviceFixtureMode && ProcessInfo.processInfo.environment["PI_E2E_DEVICE_PROBES"] == "1"
    }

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

        // Temporary sessions are hidden: Home lists main working dirs only.
        XCTAssertFalse(descendant(app, "temp.session.\(Fixture.tempSessionId)").exists,
                       "temporary sessions must not be listed in Home")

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

        // Home workbench -> all projects -> project.demo -> session.<sid>
        openProjects(app)
        let projectRow = waitForElement(app, "project.demo", timeout: 20)
        tap(projectRow, in: app)
        let newSessionButton = waitForElement(app, "project.newSession", timeout: 20)
        XCTAssertTrue(newSessionButton.exists)
        let sessionRow = waitForElement(app, "session.\(Fixture.sessionId)", timeout: 20)
        XCTAssertTrue(sessionRow.label.contains("Live"),
                      "live session should show an inline status after its title: \(sessionRow.label)")
        XCTAssertFalse(app.staticTexts["Live now · tap to open"].exists,
                       "separate live-now row must be removed")
        tap(sessionRow, in: app)

        // Transcript renders the fixture assistant text.
        waitForText(app, containing: "HelloNativeE2E", timeout: 20)
        XCTAssertTrue(waitForElement(app, "session.share", timeout: 10).exists,
                      "share link button is missing")
        XCTAssertTrue(descendant(app, "message.copy.m2").exists,
                      "per-message copy button missing")
        XCTAssertFalse(descendant(app, "msg.share.m2").exists,
                       "per-message share button must be removed")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "fixture thinking")).firstMatch.exists,
                       "detailed thinking blocks must be hidden")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "tool output")).firstMatch.exists,
                       "tool result content must be hidden")
        XCTAssertTrue(descendant(app, "assistant.header.m2").exists, "visible assistant header missing")
        XCTAssertTrue(descendant(app, "user.header.m1").exists, "user role header missing")
        XCTAssertTrue(descendant(app, "user.time.m1").exists, "user input timestamp missing")
        XCTAssertTrue(waitForElement(app, "message.image.m2.3", timeout: 15).exists,
                      "conversation image thumbnail should load")
        XCTAssertTrue(waitForElement(app, "session.bottomBar", timeout: 10).exists,
                      "bottom action/status bar missing")
        XCTAssertFalse(descendant(app, "action.stop").exists, "stop must be merged into the composer send button")
        XCTAssertTrue(descendant(app, "action.continue").exists, "bottom action button missing")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "sending will queue")).firstMatch.exists,
                       "redundant busy hint above composer must be removed")

        // Busy state: 4x3 LED dot matrix inside the agent badge + one activity card under it.
        if !isDeviceFixtureMode {
            let headers = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "assistant.header."))
            let headersBefore = headers.count
            appendMessage(role: "assistant", text: "")
            Thread.sleep(forTimeInterval: 2.0)
            XCTAssertEqual(headers.count, headersBefore,
                           "empty assistant messages must not render blank agent headers")
            let startedMs = Int(Date().timeIntervalSince1970 * 1000) - 65_000
            setFixtureState(["idle": false, "runStartedAt": startedMs])
            XCTAssertTrue(waitUntil(timeout: 5) { descendant(app, "composer.stop").exists },
                          "busy composer should turn the send button into Stop")
            XCTAssertEqual(descendant(app, "composer.stop").label, "Stop")
            let activity = reveal(app, "activity.card", timeout: 10)
            XCTAssertEqual(activity.elementType, .button, "activity card should be one button")
            XCTAssertTrue(activity.label.contains("bash ls"), "activity card label: \(activity.label)")
            XCTAssertTrue(activity.label.contains("Running tool"),
                          "activity card phase: \(activity.label)")
            XCTAssertNotNil(activity.label.range(of: "\\d{2}:\\d{2}", options: .regularExpression),
                            "activity card elapsed timer: \(activity.label)")
            XCTAssertTrue(waitUntil(timeout: 5) {
                descendant(app, "activity.card").label
                    .range(of: "01:\\d{2}", options: .regularExpression) != nil
            }, "activity card elapsed should use server runStartedAt (~01:05), not restart at 00:00: \(activity.label)")
            XCTAssertTrue(descendant(app, "activity.dots").exists, "running dot matrix missing")
            let dots = descendant(app, "activity.dots")
            XCTAssertGreaterThan(dots.frame.width / max(dots.frame.height, 1), 1.25,
                                 "agent dot matrix should be 4x3 (wider than tall): \(dots.frame)")
            setFixtureState(["idle": true])
            XCTAssertTrue(waitUntil(timeout: 10) {
                descendant(app, "activity.card").exists
                    && descendant(app, "activity.card").label.contains("Execution")
                    && descendant(app, "activity.card").label.contains("bash ls")
            }, "completed execution card should remain after the run ends: \(descendant(app, "activity.card").label)")
            XCTAssertTrue(waitUntil(timeout: 5) { descendant(app, "composer.send").exists },
                          "idle composer should restore the Send button")
            scrollTranscriptToBottom(app)
        }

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
        scrollTranscriptToBottom(app)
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
        // Also verify the desktop-native pi queue notice appears independently of the bridge queue.
        setFixtureState([
            "pending": true,
            "queue": [[
                "i": 7,
                "text": "",
                "image": true,
                "at": 1700000000000,
            ]],
        ])
        let queueButton = app.buttons.matching(identifier: "session.queue").firstMatch
        XCTAssertTrue(queueButton.waitForExistence(timeout: 15), "queue toolbar button missing")
        tap(queueButton, in: app)
        let desktopNotice = waitForElement(app, "queue.desktopPending", timeout: 15)
        XCTAssertTrue(desktopNotice.exists, "desktop pi-native queue notice missing")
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

    /// Streaming assistant text from bridge `/state.liveText` is rendered inside the
    /// running activity card's two-line rolling viewport, before message_end persists it.
    func testNativeE2EStreamingTextAboveActivityCard() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("streaming text probe drives the simulator fixture control plane")
        }
        resetFixture()
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "stream-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [["type": "text", "text": "Run check"] as [String: Any]]]],
            ["type": "message", "id": "stream-a", "timestamp": 1700000002000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "thinking", "thinking": "hidden reasoning"] as [String: Any],
             ]]],
        ]
        setFixtureState([
            "replaceRows": rows,
            "idle": false,
            "liveText": "STREAM_DECISION_TEXT",
            "liveTextKind": "text",
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let liveText = waitForElement(app, "assistant.liveText", timeout: 20)
        XCTAssertTrue(liveText.exists, "streaming assistant text missing")
        XCTAssertTrue(liveText.label.contains("STREAM_DECISION_TEXT"), "streaming text label: \(liveText.label)")
        let card = waitForElement(app, "activity.card", timeout: 15)
        XCTAssertTrue(card.exists, "activity card missing")
        XCTAssertTrue(liveText.frame.minY >= card.frame.minY - 1
                      && liveText.frame.maxY <= card.frame.maxY + 1,
                      "streaming text must render inside the activity card")
        resetFixture()
    }

    /// Fresh turn with no assistant row yet: WorkingAgentRow shows streaming liveText
    /// inside the activity card while the next assistant message is still streaming.
    func testNativeE2EWorkingAgentLiveText() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("working-agent live text probe drives the simulator fixture control plane")
        }
        resetFixture()
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "fresh-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [["type": "text", "text": "Start fresh turn"] as [String: Any]]]],
        ]
        setFixtureState([
            "replaceRows": rows,
            "idle": false,
            "liveText": "FRESH_TURN_LIVE_TEXT",
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let liveText = waitForElement(app, "assistant.liveText", timeout: 20)
        XCTAssertTrue(liveText.exists, "fresh-turn live text missing")
        XCTAssertTrue(liveText.label.contains("FRESH_TURN_LIVE_TEXT"), "live text label: \(liveText.label)")
        let card = waitForElement(app, "activity.card", timeout: 15)
        XCTAssertTrue(card.exists, "activity card missing")
        XCTAssertTrue(liveText.frame.minY >= card.frame.minY - 1
                      && liveText.frame.maxY <= card.frame.maxY + 1,
                      "fresh-turn live text must render inside the activity card")
        resetFixture()
    }

    /// Two-line viewport inside the activity card: shows a fixed placeholder when the
    /// server has no text yet and swaps to the actual text without changing height.
    func testNativeE2EActivityPlaceholderLine() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("activity placeholder drives the simulator fixture control plane")
        }
        resetFixture()
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "ph-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Start"] as [String: Any],
             ]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": false, "liveText": ""])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let status = waitForElement(app, "assistant.liveText", timeout: 20)
        XCTAssertTrue(status.exists, "placeholder rolling viewport missing")
        let placeholders = [
            "Working through the context…", "Planning the next step…",
            "Analyzing the problem…", "Organizing the answer…", "Checking the details…",
        ]
        XCTAssertTrue(placeholders.contains(status.label), "placeholder label: \(status.label)")
        let placeholderHeight = status.frame.height
        let card = waitForElement(app, "activity.card", timeout: 15)
        XCTAssertTrue(status.frame.minY >= card.frame.minY - 1
                      && status.frame.maxY <= card.frame.maxY + 1,
                      "placeholder must render inside the activity card")
        let cardHeight = card.frame.height
        setFixtureState(["liveText": "ACTUAL_ONE_LINE"])
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "assistant.liveText").label == "ACTUAL_ONE_LINE"
        }, "status line did not switch to live text")
        let actualHeight = descendant(app, "assistant.liveText").frame.height
        XCTAssertLessThanOrEqual(abs(actualHeight - placeholderHeight), 1.5,
                                 "rolling viewport height jumped: \(placeholderHeight) -> \(actualHeight)")
        XCTAssertLessThanOrEqual(abs(descendant(app, "activity.card").frame.height - cardHeight), 1.5,
                                 "activity card height must stay fixed across content updates")
        resetFixture()
    }

    /// Thinking-only tool turns (no ordinary text block) use liveText as the streaming
    /// decision text above the card, and the card must not repeat a one-line snippet.
    func testNativeE2EThinkingLiveTextAboveCard() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("thinking live text probe drives the simulator fixture control plane")
        }
        resetFixture()
        let marker = "THINKING_DECISION_LIVE_FULL"
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "think-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [["type": "text", "text": "Check"] as [String: Any]]]],
            ["type": "message", "id": "think-a", "timestamp": 1700000002000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "thinking", "thinking": marker] as [String: Any],
                ["type": "toolCall", "name": "bash", "arguments": ["command": "ls"]] as [String: Any],
             ]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": false,
                         "liveText": marker, "liveTextKind": "thinking"])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let card = waitForElement(app, "activity.card", timeout: 20)
        XCTAssertTrue(card.exists, "activity card missing")
        // Thinking content is never displayed; only the phase label + fixed placeholder.
        XCTAssertFalse(card.label.contains(marker), "card must not show thinking text: \(card.label)")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.exists,
                       "thinking content leaked into the transcript")
        let viewport = descendant(app, "assistant.liveText")
        XCTAssertTrue(viewport.exists, "rolling viewport missing")
        XCTAssertTrue(viewport.frame.minY >= card.frame.minY - 1
                      && viewport.frame.maxY <= card.frame.maxY + 1,
                      "rolling viewport must sit inside the activity card")
        resetFixture()
    }

    /// Tool execution streams its output tail into the same fixed two-line viewport
    /// inside the activity card (bottom-up like the TUI); the card height stays put.
    func testNativeE2EToolOutputRollsInsideCard() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("tool output viewport probe drives the simulator fixture control plane")
        }
        resetFixture()
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "tool-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [["type": "text", "text": "Run tool"] as [String: Any]]]],
            ["type": "message", "id": "tool-a", "timestamp": 1700000002000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "toolCall", "name": "bash", "arguments": ["command": "ls"]] as [String: Any],
             ]]],
        ]
        setFixtureState([
            "replaceRows": rows,
            "idle": false,
            "liveText": "",
            "liveTextKind": "thinking",
            "toolText": "tool out 1\ntool out 2\ntool out 3",
            "runStartedAt": Int(Date().timeIntervalSince1970 * 1000) - 2000,
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let viewport = waitForElement(app, "assistant.liveText", timeout: 20)
        XCTAssertTrue(viewport.exists, "tool output viewport missing")
        XCTAssertTrue(viewport.label.contains("tool out 2") && viewport.label.contains("tool out 3"),
                      "tool viewport should show the newest two lines: \(viewport.label)")
        let card = waitForElement(app, "activity.card", timeout: 15)
        XCTAssertTrue(card.exists, "activity card missing")
        XCTAssertTrue(viewport.frame.minY >= card.frame.minY - 1
                      && viewport.frame.maxY <= card.frame.maxY + 1,
                      "tool viewport must sit inside the activity card")
        let cardHeight = card.frame.height
        setFixtureState(["toolText": "tool out 4\ntool out 5"])
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "assistant.liveText").label.contains("tool out 5")
        }, "tool viewport did not roll to the newest output")
        XCTAssertLessThanOrEqual(abs(descendant(app, "activity.card").frame.height - cardHeight), 1.5,
                                 "activity card height must not grow with tool output")
        resetFixture()
    }

    /// A busy assistant message whose only content is text must render the full reply
    /// above the activity card; the card must not duplicate/truncate that text.
    func testNativeE2EActivityCardHidesTextDetail() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("activity text probe drives the simulator fixture control plane")
        }
        resetFixture()
        let marker = "FULL_REPLY_DECISION_MARKER"
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "reply-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [["type": "text", "text": "Check"] as [String: Any]]]],
            ["type": "message", "id": "reply-a", "timestamp": 1700000002000,
             "message": ["role": "assistant", "content": [["type": "text", "text": marker] as [String: Any]]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": false])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(revealStaticText(app, label: marker, timeout: 20), "reply text missing")
        let card = waitForElement(app, "activity.card", timeout: 15)
        XCTAssertTrue(card.exists, "activity card missing")
        XCTAssertFalse(card.label.contains(marker), "activity card must not repeat reply text: \(card.label)")
        resetFixture()
    }

    /// Composer skill picker: discover by description, select into a removable chip,
    /// send `/skill:<name> <task>` (and a bare skill command when text is empty).
    func testNativeE2ESkillPickerChipAndSend() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("skill picker drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let attach = waitForElement(app, "composer.attach", timeout: 15)
        tap(attach, in: app)
        let skillItem = waitForElement(app, "composer.skill", timeout: 10)
        tap(skillItem, in: app)
        let search = waitForElement(app, "skillPicker.search", timeout: 15)
        XCTAssertTrue(search.exists, "skill picker search missing")
        tap(search, in: app)
        search.typeText("review")
        let reviewRow = waitForElement(app, "skillPicker.row.code-reviewer", timeout: 10)
        XCTAssertTrue(reviewRow.exists, "description search should find code-reviewer")
        tap(reviewRow, in: app)

        let chip = waitForElement(app, "composer.skillChip", timeout: 10)
        XCTAssertTrue(chip.exists, "skill chip missing after selection")
        XCTAssertTrue(chip.label.contains("code-reviewer"), "chip label: \(chip.label)")
        let remove = waitForElement(app, "composer.skillChip.remove", timeout: 10)
        XCTAssertTrue(remove.exists, "skill chip remove button missing")
        XCTAssertGreaterThanOrEqual(remove.frame.width, 44 - 0.01, "chip remove hit target too narrow")
        XCTAssertGreaterThanOrEqual(remove.frame.height, 44 - 0.01, "chip remove hit target too short")
        let editor = waitForElement(app, "composer.editor", timeout: 10)
        tap(editor, in: app)
        editor.typeText("ship it")
        let send = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled }, "skill send never enabled")
        tap(send, in: app)
        let sayAction = waitForAction(timeout: 10) { $0["action"] as? String == "say" }
        let sayFields = try XCTUnwrap(sayAction?["fields"] as? [String: Any], "skill say action missing fields")
        XCTAssertEqual(sayFields["text"] as? String, "/skill:code-reviewer ship it")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "composer.skillChip").exists },
                      "chip should clear after send")

        // Reopen: recent section remembers the skill; send a bare skill command.
        tap(attach, in: app)
        tap(waitForElement(app, "composer.skill", timeout: 10), in: app)
        waitForText(app, containing: "Recent", timeout: 10)
        let recentRow = waitForElement(app, "skillPicker.row.code-reviewer", timeout: 10)
        tap(recentRow, in: app)
        let bareChip = waitForElement(app, "composer.skillChip", timeout: 10)
        XCTAssertTrue(bareChip.exists, "chip missing for bare skill send")
        let bareSend = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { bareSend.isEnabled }, "bare skill send should be enabled")
        tap(bareSend, in: app)
        let bareAction = waitForAction(timeout: 10) { $0["action"] as? String == "say" }
        let bareFields = try XCTUnwrap(bareAction?["fields"] as? [String: Any], "bare skill say missing fields")
        XCTAssertEqual(bareFields["text"] as? String, "/skill:code-reviewer")

        // Remove chip restores the normal composer and draft skill is cleared.
        tap(attach, in: app)
        tap(waitForElement(app, "composer.skill", timeout: 10), in: app)
        tap(waitForElement(app, "skillPicker.row.brainstorming", timeout: 10), in: app)
        let removableChip = waitForElement(app, "composer.skillChip", timeout: 10)
        XCTAssertTrue(removableChip.label.contains("brainstorming"))
        tap(waitForElement(app, "composer.skillChip.remove", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 5) { !descendant(app, "composer.skillChip").exists },
                      "removing chip should restore plain composer")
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

    /// Workflow rich card: full phase tree, collapsed phases with their summary rows,
    /// last-4 agent expansion with a hidden-agent count, 3x3 dot-matrix running marks
    /// (vs glyph marks), raw head duration vs 5 s-bucketed running agent duration,
    /// and paused/awaiting active states.
    func testNativeE2EWorkflowCard() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_WORKFLOWS_JSON"] = Fixture.workflowCardsJSON
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }

        waitForText(app, containing: "HelloNativeE2E", timeout: 30)

        // Head row: running dot-matrix mark, done/total (failed counts as settled)
        // and raw API elapsed like Web `_wf_elapsed` (7500 ms -> 00:07, not bucketed).
        let headTitle = reveal(app, "workflow.0.head.title", timeout: 20)
        XCTAssertTrue(headTitle.label.contains("release"), "head title missing name: \(headTitle.label)")
        XCTAssertTrue(headTitle.label.contains("4/9"), "head title missing done/total: \(headTitle.label)")
        let headMark = reveal(app, "workflow.0.head.mark.dots", timeout: 10)
        XCTAssertEqual(headMark.label, "Running")
        let headStats = reveal(app, "workflow.0.head.stats", timeout: 10)
        XCTAssertTrue(headStats.label.contains("1.5kt"), "head stats missing tokens: \(headStats.label)")
        XCTAssertTrue(headStats.label.contains("$0.42"), "head stats missing cost: \(headStats.label)")
        XCTAssertTrue(headStats.label.contains("00:07"), "head stats must keep raw elapsed: \(headStats.label)")
        // Flow affordances: linear progress bar + left→right phase strip (build → test → review).
        XCTAssertTrue(reveal(app, "workflow.0.head.progress", timeout: 10).exists,
                      "workflow head progress bar missing")
        let flow = reveal(app, "workflow.0.flow", timeout: 10)
        XCTAssertEqual(flow.label, "build \u{2192} test \u{2192} review",
                       "phase flow strip should list phases in order: \(flow.label)")

        // All phases render a summary row, with per-phase state marks and totals.
        let buildTitle = reveal(app, "workflow.0.phase.0.title", timeout: 10)
        XCTAssertTrue(buildTitle.label.contains("build"), "build phase title: \(buildTitle.label)")
        XCTAssertTrue(buildTitle.label.contains("2/2"), "build phase counts: \(buildTitle.label)")
        XCTAssertEqual(reveal(app, "workflow.0.phase.0.mark.glyph", timeout: 10).label, "Completed")
        XCTAssertTrue(reveal(app, "workflow.0.phase.0.stats", timeout: 10).label.contains("600t"))

        let testTitle = reveal(app, "workflow.0.phase.1.title", timeout: 10)
        XCTAssertTrue(testTitle.label.contains("test"), "test phase title: \(testTitle.label)")
        XCTAssertTrue(testTitle.label.contains("2/2"), "test phase counts: \(testTitle.label)")
        XCTAssertEqual(reveal(app, "workflow.0.phase.1.mark.glyph", timeout: 10).label, "Failed")

        let reviewTitle = reveal(app, "workflow.0.phase.2.title", timeout: 10)
        XCTAssertTrue(reviewTitle.label.contains("review"), "review phase title: \(reviewTitle.label)")
        XCTAssertTrue(reviewTitle.label.contains("0/5"), "review phase counts: \(reviewTitle.label)")
        XCTAssertEqual(reveal(app, "workflow.0.phase.2.mark.dots", timeout: 10).label, "Running")
        XCTAssertTrue(reveal(app, "workflow.0.phase.2.stats", timeout: 10).label.contains("400t"))

        // Non-current phases collapse to their summary row: no agent rows rendered.
        XCTAssertFalse(descendant(app, "workflow.0.phase.0.agent.0").exists,
                       "collapsed build phase must not render agents")
        XCTAssertFalse(descendant(app, "workflow.0.phase.1.agent.0").exists,
                       "collapsed test phase must not render agents")

        // Current phase expands only its last 4 agents (reviewer-1 is hidden).
        let agent0 = reveal(app, "workflow.0.phase.2.agent.0.title", timeout: 10)
        XCTAssertTrue(agent0.label.contains("reviewer-2"), "first shown agent: \(agent0.label)")
        XCTAssertEqual(reveal(app, "workflow.0.phase.2.agent.0.mark.glyph", timeout: 10).label, "Pending")
        let agent1 = reveal(app, "workflow.0.phase.2.agent.1.title", timeout: 10)
        XCTAssertTrue(agent1.label.contains("reviewer-3"), "running agent label: \(agent1.label)")
        XCTAssertEqual(reveal(app, "workflow.0.phase.2.agent.1.mark.dots", timeout: 10).label, "Running")
        let agent1Stats = reveal(app, "workflow.0.phase.2.agent.1.stats", timeout: 10).label
        XCTAssertTrue(agent1Stats.contains("reviewer"), "agent stats missing model: \(agent1Stats)")
        XCTAssertTrue(agent1Stats.contains("400t"), "agent stats missing tokens: \(agent1Stats)")
        XCTAssertTrue(agent1Stats.contains("$0.02"), "agent stats missing cost: \(agent1Stats)")
        XCTAssertTrue(agent1Stats.contains("00:05"), "running agent elapsed not 5s-bucketed: \(agent1Stats)")
        XCTAssertTrue(reveal(app, "workflow.0.phase.2.agent.2.title", timeout: 10).label.contains("reviewer-4"))
        XCTAssertTrue(reveal(app, "workflow.0.phase.2.agent.3.title", timeout: 10).label.contains("reviewer-5"))
        XCTAssertFalse(descendant(app, "workflow.0.phase.2.agent.4").exists,
                       "current phase must show at most 4 agents")
        let more = reveal(app, "workflow.0.phase.2.more", timeout: 10)
        XCTAssertEqual(more.label, "… 1 more agent(s)",
                       "hidden agent count row: \(more.label)")

        // Second workflow: empty phaseHistory falls back to the active phase name, and
        // settled durations are not 5 s-bucketed (Web `_wf_elapsed` only floors seconds:
        // 7500 ms -> 00:07, 7300 ms -> 00:07).
        let nightlyTitle = reveal(app, "workflow.1.head.title", timeout: 10)
        XCTAssertTrue(nightlyTitle.label.contains("nightly"), "second workflow title: \(nightlyTitle.label)")
        XCTAssertTrue(nightlyTitle.label.contains("1/1"), "second workflow counts: \(nightlyTitle.label)")
        XCTAssertEqual(reveal(app, "workflow.1.head.mark.glyph", timeout: 10).label, "Completed")
        XCTAssertTrue(reveal(app, "workflow.1.head.stats", timeout: 10).label.contains("00:07"),
                      "completed workflow duration must not be 5 s-bucketed: \(reveal(app, "workflow.1.head.stats", timeout: 10).label)")
        XCTAssertTrue(reveal(app, "workflow.1.phase.0.title", timeout: 10).label.contains("ship"))
        let deployerTitle = reveal(app, "workflow.1.phase.0.agent.0.title", timeout: 10)
        XCTAssertTrue(deployerTitle.label.contains("deployer"))
        XCTAssertTrue(reveal(app, "workflow.1.phase.0.agent.0.stats", timeout: 10).label.contains("00:07"),
                      "completed agent duration must not be 5 s-bucketed")

        // Third workflow: a running phase that is not the last one still expands its
        // agents (Web: `last or pstate == "running"`), while the trailing pending phase
        // expands too because it is last.
        let hotfixDiag = reveal(app, "workflow.2.phase.0.title", timeout: 10)
        XCTAssertEqual(hotfixDiag.label, "diag · 0/1", "non-last running phase title: \(hotfixDiag.label)")
        XCTAssertEqual(reveal(app, "workflow.2.phase.0.mark.dots", timeout: 10).label, "Running")
        let debuggerTitle = reveal(app, "workflow.2.phase.0.agent.0.title", timeout: 10)
        XCTAssertTrue(debuggerTitle.label.contains("debugger"),
                      "non-last running phase must expand its agents: \(debuggerTitle.label)")
        let hotfixFix = reveal(app, "workflow.2.phase.1.title", timeout: 10)
        XCTAssertEqual(hotfixFix.label, "fix · 0/1", "last pending phase title: \(hotfixFix.label)")
        XCTAssertEqual(reveal(app, "workflow.2.phase.1.mark.glyph", timeout: 10).label, "Pending")
        let patcherTitle = reveal(app, "workflow.2.phase.1.agent.0.title", timeout: 10)
        XCTAssertTrue(patcherTitle.label.contains("patcher"),
                      "last phase must expand its agents: \(patcherTitle.label)")

        // Active non-running run states must not fall back to "Pending".
        let pausedMark = reveal(app, "workflow.3.head.mark.glyph", timeout: 10)
        XCTAssertEqual(pausedMark.label, "Paused")
        XCTAssertEqual(reveal(app, "workflow.3.phase.0.mark.glyph", timeout: 10).label, "Paused")
        XCTAssertEqual(reveal(app, "workflow.3.phase.0.agent.0.mark.glyph", timeout: 10).label, "Paused")
        let awaitingMark = reveal(app, "workflow.4.head.mark.glyph", timeout: 10)
        XCTAssertEqual(awaitingMark.label, "Awaiting input")

        if !isDeviceFixtureMode { resetFixture() }
    }

    func testNativeE2ESubagentWorkflowRelationGroups() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("simulator fixture test")
        }
        resetFixture()
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let subagentsJSON = """
        [
          {"id": "p1", "active": true, "state": "running", "agent": "agent-a", "task": "task-a", "workflowId": "wf-par", "workflowRelation": "parallel", "tokens": 100, "step": 1, "stepCount": 1, "ms": 3000},
          {"id": "p2", "active": true, "state": "running", "agent": "agent-b", "task": "task-b", "workflowId": "wf-par", "workflowRelation": "parallel", "tokens": 200, "step": 1, "stepCount": 1, "ms": 3000},
          {"id": "s1", "active": false, "state": "completed", "agent": "agent-c", "task": "step-1", "workflowId": "wf-ser", "workflowRelation": "serial", "tokens": 50, "step": 1, "stepCount": 1, "startTime": \(nowMs - 10000), "endTime": \(nowMs - 9000), "ms": 1000},
          {"id": "s2", "active": false, "state": "completed", "agent": "agent-d", "task": "step-2", "workflowId": "wf-ser", "workflowRelation": "serial", "tokens": 60, "step": 1, "stepCount": 1, "startTime": \(nowMs - 8000), "endTime": \(nowMs - 7000), "ms": 1000},
          {"id": "u1", "active": false, "state": "completed", "agent": "agent-e", "task": "mystery", "workflowId": "wf-unk", "tokens": 70, "step": 1, "stepCount": 1, "ms": 1000}
        ]
        """
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_SUBAGENTS_JSON"] = subagentsJSON
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(reveal(app, "cards.subagents.header", timeout: 20).label.contains("2 running / 5"))
        let parallel = reveal(app, "subagent.workflow.wf-par", timeout: 10)
        XCTAssertTrue(parallel.label.contains("Parallel") && parallel.label.contains("2 subagents"),
                      "parallel group label: \(parallel.label)")
        XCTAssertTrue(descendant(app, "subagent.workflowLabel.wf-par").exists,
                      "workflow membership label missing")
        XCTAssertTrue(reveal(app, "subagent.0.name", timeout: 10).label.contains("agent-a"))
        let serial = reveal(app, "subagent.workflow.wf-ser", timeout: 10)
        XCTAssertTrue(serial.label.contains("Serial") && serial.label.contains("2 subagents"),
                      "serial group label: \(serial.label)")
        // Serial children arrive active/latest-first from the API; the rail must show
        // execution order (s1 started before s2) with identifiers renumbered visually.
        XCTAssertTrue(reveal(app, "subagent.2.name", timeout: 10).label.contains("agent-c"),
                      "serial group must start with step-1 agent-c")
        XCTAssertTrue(reveal(app, "subagent.3.name", timeout: 10).label.contains("agent-d"),
                      "serial group must continue with step-2 agent-d")
        let unknown = reveal(app, "subagent.workflow.wf-unk", timeout: 10)
        XCTAssertTrue(unknown.label.contains("Workflow") && unknown.label.contains("1 subagent"),
                      "unknown-relation group label: \(unknown.label)")
        XCTAssertTrue(reveal(app, "subagent.4.name", timeout: 10).label.contains("agent-e"))
    }

    func testNativeE2ENewSessionCreatesFreshSession() throws {
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        openProjects(app)
        let projectRow = waitForElement(app, "project.demo", timeout: 30)
        tap(projectRow, in: app)
        let newSession = waitForElement(app, "project.newSession", timeout: 20)
        tap(newSession, in: app)
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists,
                      "new session should open an empty fresh session")
        XCTAssertTrue(waitForElement(app, "session.back", timeout: 10).exists)
        // The project already has a live session with HelloNativeE2E; a new session
        // must not just reopen that existing conversation.
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "HelloNativeE2E")
        ).firstMatch.exists, "new session reused the existing live session")
    }

    /// Card parity + code highlighting + external link + attachment controls run from
    /// DEBUG env fixtures only (no fixture control plane), so the same assertions run on
    /// simulator and physical device.
    func testNativeE2ECardsMediaParity() throws {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let bgStart = nowMs - 4000
        let oldDoneEnd = nowMs - 10_000
        let failedEnd = nowMs - 12_000
        let doneTwoEnd = nowMs - 14_000
        let pausedEnd = nowMs - 15_000
        let stoppedEnd = nowMs - 16_000
        let staleEnd = nowMs - 3_600_000
        let subagentsJSON = """
        [
          {"id": "old-done", "active": false, "state": "completed", "agent": "old-done", "task": "done task", "lastTool": "", "tokens": 100, "cost": 0.001, "turns": 1, "tools": 1, "step": 1, "stepCount": 1, "startTime": \(oldDoneEnd - 7300), "endTime": \(oldDoneEnd), "ms": 7300},
          {"id": "live-run", "active": true, "state": "running", "agent": "reviewer", "task": "reviewer: long task", "lastTool": "bash ls -la", "tokens": 1500, "cost": 0.42, "turns": 2, "tools": 3, "step": 1, "stepCount": 2, "ms": 7300},
          {"id": "failed-one", "active": false, "state": "failed", "agent": "worker", "task": "failed task", "lastTool": "", "tokens": 50, "cost": 0.002, "turns": 1, "tools": 1, "step": 1, "stepCount": 1, "startTime": \(failedEnd - 5000), "endTime": \(failedEnd), "ms": 5000},
          {"id": "done-two", "active": false, "state": "completed", "agent": "done-two", "task": "", "lastTool": "", "tokens": 50, "cost": 0.001, "turns": 1, "tools": 1, "step": 1, "stepCount": 1, "startTime": \(doneTwoEnd - 4000), "endTime": \(doneTwoEnd), "ms": 4000},
          {"id": "queued-two", "active": true, "state": "queued", "agent": "queued-two", "task": "queued task", "lastTool": "", "tokens": 0, "cost": 0, "turns": 0, "tools": 0, "step": 1, "stepCount": 1, "ms": 0},
          {"id": "paused-old", "active": false, "state": "paused", "agent": "paused-old", "task": "paused task", "lastTool": "", "tokens": 0, "cost": 0, "turns": 0, "tools": 0, "step": 1, "stepCount": 1, "startTime": \(pausedEnd - 1000), "endTime": \(pausedEnd), "ms": 1000},
          {"id": "stopped-old", "active": false, "state": "stopped", "agent": "stopped-old", "task": "stopped task", "lastTool": "", "tokens": 0, "cost": 0, "turns": 0, "tools": 0, "step": 1, "stepCount": 1, "startTime": \(stoppedEnd - 1000), "endTime": \(stoppedEnd), "ms": 1000},
          {"id": "stale-done", "active": false, "state": "completed", "agent": "stale-done", "task": "stale task", "lastTool": "", "tokens": 0, "cost": 0, "turns": 0, "tools": 0, "step": 1, "stepCount": 1, "startTime": \(staleEnd - 1000), "endTime": \(staleEnd), "ms": 1000}
        ]
        """
        // Recent terminal tasks stay visible for the 5-minute retention window;
        // bg-stale is far older and must be filtered out by BackgroundTasksPresentation.
        let bgOldEnd = nowMs - 5_000
        let bgFailEnd = nowMs - 12_000
        let bg3End = nowMs - 13_000
        let bg4End = nowMs - 14_000
        let bg5End = nowMs - 15_000
        let bg6End = nowMs - 15_500
        let bg7End = nowMs - 16_000
        let bgJSON = """
        [
          {"id": "bg-old-id", "name": "bg-old", "status": "completed", "startTime": \(bgOldEnd - 7_000), "endTime": \(bgOldEnd), "error": ""},
          {"id": "bg-live-id", "name": "bg-live", "status": "running", "startTime": \(bgStart), "endTime": 0, "error": ""},
          {"id": "bg-fail-id", "name": "bg-fail", "status": "failed", "startTime": \(bgFailEnd - 5_000), "endTime": \(bgFailEnd), "error": "boom bg", "outputPath": ".pi/tasks/f.output"},
          {"id": "bg-3", "name": "bg-three", "status": "completed", "startTime": \(bg3End - 3_000), "endTime": \(bg3End), "error": ""},
          {"id": "bg-4", "name": "bg-four", "status": "completed", "startTime": \(bg4End - 2_000), "endTime": \(bg4End), "error": ""},
          {"id": "bg-5", "name": "bg-five", "status": "completed", "startTime": \(bg5End - 1_000), "endTime": \(bg5End), "error": ""},
          {"id": "bg-6", "name": "bg-six", "status": "completed", "startTime": \(bg6End - 500), "endTime": \(bg6End), "error": ""},
          {"id": "bg-7", "name": "bg-seven", "status": "killed", "startTime": \(bg7End), "endTime": \(bg7End), "error": ""},
          {"id": "bg-stale-id", "name": "bg-stale", "status": "failed", "startTime": \(nowMs - 3_600_000), "endTime": \(nowMs - 3_500_000), "error": "stale failure"}
        ]
        """
        let notesJSON = """
        [
          {"id": "note-link", "role": "note", "customType": "other-note", "text": "See [Example](https://example.com/x) or https://example.org/bare"},
          {"id": "note-bg-1", "role": "note", "customType": "background-task-notification", "text": "<background-task-notification>\\n  <task-id>b1ce4c57e</task-id>\\n  <task-name>download pkg</task-name>\\n  <status>completed</status>\\n  <exit-code>0</exit-code>\\n  <output-file>.pi/tasks/x.output</output-file>\\n</background-task-notification>"},
          {"id": "note-bg-2", "role": "note", "customType": "background-task-notification", "text": "<background-task-notification>\\n  <task-id>bfail</task-id>\\n  <task-name>fail pkg</task-name>\\n  <status>failed</status>\\n  <error>boom &lt;x&gt;</error>\\n</background-task-notification>"},
          {"id": "note-sn-1", "role": "note", "customType": "subagent-notify", "text": "Background task completed: **reviewer**\\n\\nhuge result should stay hidden"},
          {"id": "note-sn-2", "role": "note", "customType": "subagent-notify", "text": "Background task failed: **worker**\\n\\nboom <x>"},
          {"id": "note-md", "role": "note", "customType": "other-note", "text": "## MdHeading\\n\\n- bullet-alpha\\n- bullet-beta\\n\\n| ColA | ColB |\\n| --- | --- |\\n| cellA | cellB |\\n\\n> quoted-line\\n\\n---\\n\\n~~old~~ **bolded** `inline_code`"},
          {"id": "note-workflow", "role": "note", "customType": "workflow", "text": "Workflow finished: demo"},
          {"id": "note-intercom", "role": "note", "customType": "intercom_message", "text": "**From peer** (/repo/peer)\\n\\n_id 1111 \\u00b7 seq 1\\n\\nOLD_PREVIEW_BODY", "details": {"fromName": "peer", "fromCwd": "/repo/peer", "bodyText": "INTERCOM_BODY_MARKER\\n\\n- Option A\\n- Option B", "expectsReply": true}},
          {"id": "note-intercom-replied", "role": "note", "customType": "intercom_message", "text": "**From peer** (/repo/peer)\\n\\n_id 3333 \\u00b7 seq 1\\n\\nREPLIED_BODY_MARKER", "details": {"fromName": "peer", "fromCwd": "/repo/peer", "messageId": "3333", "bodyText": "REPLIED_BODY_MARKER", "expectsReply": true, "replied": true}},
          {"id": "note-intercom-legacy", "role": "note", "customType": "intercom_message", "text": "**From legacy** (/repo/legacy)\\n\\nTo reply, use the intercom tool: intercom({ action: \\"reply\\", message: \\"...\\" })\\n\\n_id 2222 \\u00b7 seq 1\\n\\nLEGACY_BODY_MARKER\\n\\n- Legacy Option"},
          {"id": "note-intercom-sent", "role": "note", "customType": "intercom_sent", "text": "OUTGOING_BODY_MARKER", "details": {"toName": "持续优化", "bodyText": "OUTGOING_BODY_MARKER", "messageId": "9999"}},
          {"id": "note-control", "role": "note", "customType": "subagent_control_notice", "text": "Subagent needs attention: worker"}
        ]
        """

        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_SUBAGENTS_JSON"] = subagentsJSON
        app.launchEnvironment["PI_E2E_BG_JSON"] = bgJSON
        app.launchEnvironment["PI_E2E_NOTES_JSON"] = notesJSON
        app.launchEnvironment["PI_E2E_URL_PROBE"] = "1"
        app.launchEnvironment["PI_E2E_HIGHLIGHT_PROBE"] = "1"
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        // The transcript pins to the bottom when content grows; scroll back to the top
        // so assertions run top-to-bottom with the reveal helper.
        let transcript = app.scrollViews.firstMatch
        for _ in 0..<8 where transcript.exists {
            transcript.swipeDown()
            Thread.sleep(forTimeInterval: 0.2)
        }
        waitForText(app, containing: "HelloNativeE2E", timeout: 15)

        // Code block syntax highlight probe: python `print(1)` has a function + number.
        let highlightProbe = reveal(app, "code.highlight.probe.python", timeout: 20)
        XCTAssertTrue(highlightProbe.label.contains("number=1"),
                      "highlight probe missing number token: \(highlightProbe.label)")
        XCTAssertFalse(descendant(app, "code.share.m2.1").exists, "code share button must be removed")

        // Bare URLs are autolinked as well as markdown links.
        let bareLink = app.descendants(matching: .any)
            .matching(identifier: "https://example.org/bare").firstMatch
        XCTAssertTrue(revealElement(bareLink, in: app, timeout: 10), "bare URL was not linkified")

        // External markdown link opens through the system browser handler (probe sink).
        var link = app.links["Example"].firstMatch
        if !link.waitForExistence(timeout: 10) {
            link = app.staticTexts["Example"].firstMatch
        }
        XCTAssertTrue(revealElement(link, in: app, timeout: 15), "note link is missing")
        if isDeviceFixtureMode {
            // iOS 27 XCUITest synthetic taps cannot activate SwiftUI Text inline
            // AttributedString links (known platform automation limitation); the
            // simulator G3 run taps it and asserts the openURL probe, and human taps
            // are covered by G5 manual checks. On device we still assert the link is
            // exposed with its URL.
            XCTAssertEqual(link.label, "Example", "inline link label: \(link.label)")
        } else {
            centerLink(link, in: app)
            link.tap()
            let openedURL = app.descendants(matching: .any).matching(identifier: "debug.openedURL").firstMatch
            XCTAssertTrue(waitUntil(timeout: 10) { openedURL.exists && openedURL.label.contains("https://example.com/x") },
                          "external link did not reach the browser opener: \(openedURL.label)")
        }

        // Unknown customType keeps the generic fallback instead of being dropped.
        let fallbackTitle = reveal(app, "note.title.note-link", timeout: 15)
        XCTAssertTrue(fallbackTitle.label.contains("other-note"),
                      "unknown customType should keep the generic note fallback: \(fallbackTitle.label)")

        // background-task-notification structured card: status/name/id/exit/output/error.
        let bgStatus = reveal(app, "note.background.status.note-bg-1", timeout: 15)
        XCTAssertTrue(bgStatus.label.contains("completed"), "bg note status: \(bgStatus.label)")
        let bgName = reveal(app, "note.background.name.note-bg-1", timeout: 10)
        XCTAssertTrue(bgName.label.contains("download pkg") && bgName.label.contains("(b1ce4c57e)"),
                      "bg note name/id: \(bgName.label)")
        let bgMeta = reveal(app, "note.background.meta.note-bg-1", timeout: 10)
        let bgMetaLabel = bgMeta.label
        XCTAssertEqual(bgMetaLabel, "exit 0", "bg note meta: \(bgMetaLabel)")
        XCTAssertFalse(bgMetaLabel.contains(".pi/tasks/x.output"),
                       "compact note should not dump the output path")
        let bgFailStatus = reveal(app, "note.background.status.note-bg-2", timeout: 10)
        XCTAssertTrue(bgFailStatus.label.contains("failed"), "failed bg note status: \(bgFailStatus.label)")
        let bgFailError = reveal(app, "note.background.error.note-bg-2", timeout: 10)
        XCTAssertTrue(bgFailError.label.contains("boom <x>"), "failed bg note error: \(bgFailError.label)")

        // subagent-notify: completed is compact (no excerpt), failed shows the excerpt.
        let snAgent = reveal(app, "note.subagent.agent.note-sn-2.0", timeout: 15)
        XCTAssertTrue(snAgent.label.contains("worker"), "subagent note agent: \(snAgent.label)")
        let snGlyph = reveal(app, "note.subagent.glyph.note-sn-2.0", timeout: 10)
        XCTAssertEqual(snGlyph.label, "Failed")
        let snExcerpt = reveal(app, "note.subagent.excerpt.note-sn-2", timeout: 10)
        XCTAssertTrue(snExcerpt.label.contains("boom <x>"), "subagent note excerpt: \(snExcerpt.label)")
        XCTAssertFalse(descendant(app, "note.subagent.excerpt.note-sn-1").exists,
                       "completed subagent note must stay compact")
        let snDoneAgent = reveal(app, "note.subagent.agent.note-sn-1.0", timeout: 10)
        XCTAssertTrue(snDoneAgent.label.contains("reviewer"), "completed subagent agent: \(snDoneAgent.label)")

        // Subagents card: active first, header counts, 5 s bucket for active duration,
        // non-bucketed terminal duration, full meta/tool fields and >6 fold.
        let subHeader = reveal(app, "cards.subagents.header", timeout: 15)
        XCTAssertTrue(subHeader.label.contains("2 running / 7"), "subagents header: \(subHeader.label)")
        let firstSub = reveal(app, "subagent.0.name", timeout: 10)
        XCTAssertTrue(firstSub.label.contains("reviewer"), "active run must sort first: \(firstSub.label)")
        XCTAssertEqual(reveal(app, "subagent.0.dots", timeout: 10).label, "Running")
        let firstMeta = reveal(app, "subagent.0.meta", timeout: 10)
        XCTAssertTrue(firstMeta.label.contains("long task"), "subagent meta task: \(firstMeta.label)")
        XCTAssertFalse(firstMeta.label.contains("reviewer: long task"),
                       "subagent meta must not repeat agent prefix: \(firstMeta.label)")
        XCTAssertTrue(firstMeta.label.contains("step 1/2"), "subagent meta step: \(firstMeta.label)")
        XCTAssertTrue(firstMeta.label.contains("1.5kt"), "subagent meta tokens: \(firstMeta.label)")
        XCTAssertTrue(firstMeta.label.contains("$0.42"), "subagent meta cost: \(firstMeta.label)")
        XCTAssertTrue(firstMeta.label.contains("00:05"), "active subagent duration not 5s-bucketed: \(firstMeta.label)")
        XCTAssertTrue(firstMeta.label.contains("turns 2/ tools 3"), "subagent meta turns/tools: \(firstMeta.label)")
        let firstTool = reveal(app, "subagent.0.tool", timeout: 10)
        XCTAssertTrue(firstTool.label.contains("bash ls -la"), "subagent last tool: \(firstTool.label)")
        let oldDoneMeta = reveal(app, "subagent.2.meta", timeout: 10)
        XCTAssertTrue(oldDoneMeta.label.contains("00:07"), "terminal subagent duration must not be 5s-bucketed: \(oldDoneMeta.label)")
        XCTAssertEqual(reveal(app, "subagent.2.glyph", timeout: 10).label, "Completed")
        let failedMark = reveal(app, "subagent.3.glyph", timeout: 10)
        XCTAssertEqual(failedMark.label, "Failed")
        let moreSub = reveal(app, "cards.subagents.more", timeout: 10)
        XCTAssertEqual(moreSub.label, "… 1 more", "subagent more row: \(moreSub.label)")

        // Background card: header counts, active first, terminal glyph + duration,
        // error/output fields, >6 fold and kill control.
        let bgHeader = reveal(app, "cards.bg.header", timeout: 15)
        XCTAssertTrue(bgHeader.label.contains("1 running / 8"), "bg header: \(bgHeader.label)")
        let bgFirstTitle = reveal(app, "bg.task.0.title", timeout: 10)
        XCTAssertTrue(bgFirstTitle.label.contains("bg-live") && bgFirstTitle.label.contains("(bg-live-id)"),
                      "running bg task must sort first with name/id: \(bgFirstTitle.label)")
        XCTAssertEqual(reveal(app, "bg.task.0.dots", timeout: 10).label, "Running")
        let runningDuration = reveal(app, "bg.task.0.duration", timeout: 10)
        XCTAssertTrue(runningDuration.label.contains(":"), "running bg duration missing: \(runningDuration.label)")
        let bgOldTitle = reveal(app, "bg.task.1.title", timeout: 10)
        XCTAssertTrue(bgOldTitle.label.contains("bg-old") && bgOldTitle.label.contains("(bg-old-id)"),
                      "terminal bg title: \(bgOldTitle.label)")
        XCTAssertEqual(reveal(app, "bg.task.1.glyph", timeout: 10).label, "Completed")
        let bgOldDuration = reveal(app, "bg.task.1.duration", timeout: 10)
        XCTAssertTrue(bgOldDuration.label.contains("00:07"),
                      "terminal bg duration must not be 5s-bucketed: \(bgOldDuration.label)")
        let bgFailErrorRow = reveal(app, "bg.task.2.error", timeout: 10)
        XCTAssertTrue(bgFailErrorRow.label.contains("boom bg"), "failed bg task error: \(bgFailErrorRow.label)")
        let bgFailOutput = reveal(app, "bg.task.2.output", timeout: 10)
        XCTAssertTrue(bgFailOutput.label.contains(".pi/tasks/f.output"), "bg task output: \(bgFailOutput.label)")
        XCTAssertTrue(descendant(app, "bg.kill.bg-live-id").exists, "running bg kill button missing")
        let moreBg = reveal(app, "cards.bg.more", timeout: 10)
        XCTAssertEqual(moreBg.label, "… 2 more", "bg more row: \(moreBg.label)")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "bg-stale")).firstMatch.exists,
                       "stale failed background task must expire instead of sticking to the bottom")

        // Markdown block rendering matches Web mobile: headings, lists, tables, quotes,
        // rules and inline formatting (no raw ## / - / | syntax).
        XCTAssertTrue(revealStaticText(app, label: "MdHeading", timeout: 15), "markdown heading missing")
        XCTAssertTrue(revealStaticText(app, label: "bullet-alpha", timeout: 10), "markdown bullet missing")
        XCTAssertTrue(revealStaticText(app, label: "cellA", timeout: 10), "markdown table cell missing")
        XCTAssertTrue(revealStaticText(app, label: "quoted-line", timeout: 10), "markdown quote missing")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "## MdHeading")).firstMatch.exists,
                       "raw markdown heading leaked")

        // Known plugin customType notes get normalized titles; an unknown type keeps
        // the generic fallback instead of being dropped.
        let wfTitle = reveal(app, "note.title.note-workflow", timeout: 15)
        XCTAssertEqual(wfTitle.label, "Workflow", "workflow note title: \(wfTitle.label)")
        let intercomTitle = reveal(app, "note.title.note-intercom", timeout: 10)
        XCTAssertEqual(intercomTitle.label, "Intercom message", "intercom note title: \(intercomTitle.label)")
        let intercomSender = reveal(app, "note.intercom.meta.note-intercom", timeout: 10)
        XCTAssertEqual(intercomSender.label, "From peer", "intercom sender label: \(intercomSender.label)")
        let intercomCwd = reveal(app, "note.intercom.fromCwd.note-intercom", timeout: 10)
        XCTAssertEqual(intercomCwd.label, "/repo/peer", "intercom sender cwd: \(intercomCwd.label)")
        XCTAssertTrue(revealStaticText(app, label: "INTERCOM_BODY_MARKER", timeout: 10),
                      "structured intercom body should render immediately")
        XCTAssertTrue(revealStaticText(app, label: "Option A", timeout: 10),
                      "intercom body options should be visible without a plain-text preview clipping them")
        XCTAssertTrue(descendant(app, "note.intercom.reply.note-intercom").exists,
                      "reply-requested badge missing")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "**From peer**")).firstMatch.exists,
                       "intercom raw markdown envelope leaked into the card")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "OLD_PREVIEW_BODY")).firstMatch.exists,
                       "structured intercom details must take precedence over the legacy text preview")
        let repliedTitle = reveal(app, "note.title.note-intercom-replied", timeout: 10)
        XCTAssertEqual(repliedTitle.label, "Intercom message", "replied intercom note title: \(repliedTitle.label)")
        XCTAssertTrue(revealStaticText(app, label: "REPLIED_BODY_MARKER", timeout: 10),
                      "replied intercom body missing")
        XCTAssertFalse(descendant(app, "note.intercom.reply.note-intercom-replied").exists,
                       "replied intercom note must not show the waiting-reply badge")
        let sentTitle = reveal(app, "note.title.note-intercom-sent", timeout: 10)
        XCTAssertEqual(sentTitle.label, "Intercom sent", "sent intercom note title: \(sentTitle.label)")
        let sentTo = reveal(app, "note.intercom.to.note-intercom-sent", timeout: 10)
        XCTAssertEqual(sentTo.label, "To 持续优化", "sent intercom target: \(sentTo.label)")
        XCTAssertTrue(revealStaticText(app, label: "OUTGOING_BODY_MARKER", timeout: 10),
                      "outgoing intercom body missing")
        let legacyTitle = reveal(app, "note.title.note-intercom-legacy", timeout: 10)
        XCTAssertEqual(legacyTitle.label, "Intercom message", "legacy intercom note title: \(legacyTitle.label)")
        let legacySender = reveal(app, "note.intercom.meta.note-intercom-legacy", timeout: 10)
        XCTAssertEqual(legacySender.label, "From legacy", "legacy intercom sender label: \(legacySender.label)")
        XCTAssertTrue(revealStaticText(app, label: "LEGACY_BODY_MARKER", timeout: 10),
                      "legacy intercom envelope should fall back to a clean body")
        XCTAssertTrue(revealStaticText(app, label: "Legacy Option", timeout: 10),
                      "legacy intercom options should be visible")
        XCTAssertTrue(descendant(app, "note.intercom.reply.note-intercom-legacy").exists,
                      "legacy reply instruction should mark the note reply-requested")
        let controlTitle = reveal(app, "note.title.note-control", timeout: 10)
        XCTAssertEqual(controlTitle.label, "Subagent attention", "control note title: \(controlTitle.label)")
        // Composer attachment menu exposes Files (camera item only when hardware exists).
        let attach = waitForElement(app, "composer.attach", timeout: 10)
        tap(attach, in: app)
        let filesItem = waitForElement(app, "composer.files", timeout: 10)
        XCTAssertTrue(filesItem.exists, "Files attachment item missing")
        XCTAssertTrue(descendant(app, "composer.photo").exists, "Photos attachment item missing")
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            XCTAssertTrue(descendant(app, "composer.camera").exists, "camera item missing on camera device")
        }
    }

    /// Running activity card opens the execution detail page (thinking + tool calls
    /// + tool results), and final assistant reply renders turn artifacts (tool-result
    /// images and written documents) inline.
    func testNativeE2EExecutionDetailAndArtifacts() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("execution detail drives the simulator fixture control plane")
        }
        resetFixture()
        let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let sessionRows: [[String: Any]] = [
            ["type": "message", "id": "turn-u", "timestamp": 1700000100000,
             "message": ["role": "user", "content": [["type": "text", "text": "Build report"] as [String: Any]]]],
            ["type": "message", "id": "turn-a", "timestamp": 1700000101000,
             "message": ["role": "assistant", "content": [
                ["type": "thinking", "thinking": "DETAIL_THINKING"] as [String: Any],
                ["type": "toolCall", "name": "write", "arguments": ["path": "report.md"]] as [String: Any],
                ["type": "text", "text": "Final reply for artifacts"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "turn-t", "timestamp": 1700000102000,
             "message": ["role": "toolResult", "toolName": "write", "isError": false, "content": [
                ["type": "text", "text": "DETAIL_TOOL_OUTPUT Successfully wrote to report.md"] as [String: Any],
                ["type": "image", "data": tinyPNG, "mimeType": "image/png"] as [String: Any],
             ] as [Any]]],
        ]
        setFixtureState(["idle": false, "sessionRows": sessionRows])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        // Tapping the running activity card opens the execution trace page.
        // Async attachment loads can shift the transcript height right as the first
        // tap lands; retry until the cover is actually presented (same as a user).
        let card = reveal(app, "activity.card", timeout: 20)
        XCTAssertEqual(card.elementType, .button, "activity card should be one button")
        for _ in 0..<3 where !descendant(app, "execution.detail").exists {
            // The artifact image loads asynchronously and can push the activity card
            // under the bottom panel while `isFollowing` hides jump-to-bottom. Bring
            // the card above the safe bottom before tapping so the touch lands on the
            // card instead of the composer/panel overlay.
            let jump = descendant(app, "transcript.jumpBottom")
            if jump.exists {
                tap(jump, in: app)
                Thread.sleep(forTimeInterval: 0.4)
            } else if card.frame.maxY > app.frame.maxY - 160 {
                let scrollView = app.scrollViews.firstMatch
                if scrollView.exists { scrollView.swipeUp() }
                Thread.sleep(forTimeInterval: 0.4)
            }
            tap(card, in: app)
            if waitUntil(timeout: 3, { descendant(app, "execution.detail").exists }) { break }
        }
        XCTAssertTrue(reveal(app, "execution.detail", timeout: 15).exists)
        XCTAssertTrue(reveal(app, "execution.step.thinking.think-turn-a-0", timeout: 15).exists,
                      "assistant thinking step missing")
        XCTAssertTrue(reveal(app, "execution.step.toolCall.call-turn-a-1", timeout: 15).exists,
                      "tool call step missing")
        XCTAssertTrue(reveal(app, "execution.step.toolResult.result-turn-t", timeout: 15).exists,
                      "tool result step missing")
        waitForText(app, containing: "DETAIL_TOOL_OUTPUT", timeout: 10)
        // The detail page is presented as a fullScreenCover; the presenter's SSE
        // stream must stay alive so new steps show up without reopening.
        var liveRows = sessionRows
        if var msg = liveRows[1]["message"] as? [String: Any],
           var content = msg["content"] as? [Any] {
            content.append(["type": "thinking", "thinking": "LIVE_DETAIL_THINKING"] as [String: Any])
            msg["content"] = content
            liveRows[1]["message"] = msg
        }
        setFixtureState(["idle": false, "sessionRows": liveRows])
        XCTAssertTrue(reveal(app, "execution.step.thinking.think-turn-a-3", timeout: 15).exists,
                      "execution detail did not update live while open (SSE stopped?)")
        waitForText(app, containing: "LIVE_DETAIL_THINKING", timeout: 10)
        tap(waitForElement(app, "activity.detail.close", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "execution.detail").exists },
                      "execution detail page should close")

        // After the run ends the execution card stays and still opens the trace.
        setFixtureState(["idle": true, "sessionRows": liveRows])
        XCTAssertTrue(waitUntil(timeout: 15) {
            descendant(app, "composer.send").exists
                && descendant(app, "activity.card").exists
                && descendant(app, "activity.card").label.contains("Execution")
        }, "completed execution card did not replace the running card: \(descendant(app, "activity.card").label)")
        let completedCard = reveal(app, "activity.card", timeout: 15)
        XCTAssertTrue(completedCard.exists && completedCard.elementType == .button,
                      "completed execution card missing or not tappable")
        XCTAssertTrue(completedCard.label.contains("Execution"),
                      "completed card label: \(completedCard.label)")
        for _ in 0..<3 where !descendant(app, "execution.detail").exists {
            let jump = descendant(app, "transcript.jumpBottom")
            if jump.exists { tap(jump, in: app); Thread.sleep(forTimeInterval: 0.4) }
            tap(completedCard, in: app)
            if waitUntil(timeout: 3, { descendant(app, "execution.detail").exists }) { break }
        }
        XCTAssertTrue(reveal(app, "execution.detail", timeout: 15).exists,
                      "completed execution card should open the execution trace")
        XCTAssertTrue(reveal(app, "execution.step.thinking.think-turn-a-0", timeout: 15).exists)
        XCTAssertFalse(descendant(app, "execution.running").exists,
                       "completed execution trace must not show the running header")
        tap(waitForElement(app, "activity.detail.close", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "execution.detail").exists })

        // Final reply shows tool-result images and written documents as artifacts.
        XCTAssertTrue(reveal(app, "artifacts.section.turn-a", timeout: 15).exists,
                      "artifacts section missing on final reply")
        XCTAssertTrue(reveal(app, "artifact.document.0", timeout: 10).exists,
                      "document artifact card missing")
        waitForText(app, containing: "report.md", timeout: 10)
        tap(descendant(app, "artifact.document.0"), in: app)
        XCTAssertTrue(waitForElement(app, "file.text", timeout: 15).exists,
                      "tapping a document artifact should open the file preview")
        waitForText(app, containing: "fixture report", timeout: 10)
        tap(waitForElement(app, "file.done", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "file.done").exists },
                      "file preview sheet should dismiss")
        XCTAssertTrue(reveal(app, "artifact.image.1", timeout: 15).exists,
                      "tool-result image artifact missing")
    }

    func testNativeE2EArtifactsFollowTheirTurns() throws {
        if isDeviceFixtureMode { throw XCTSkip("artifact turn grouping drives the simulator fixture") }
        resetFixture()
        let rows: [[String: Any]] = [
            ["type": "message", "id": "turn1-u", "timestamp": 1700000100000,
             "message": ["role": "user", "content": [["type": "text", "text": "First request"] as [String: Any]]]],
            ["type": "message", "id": "turn1-a", "timestamp": 1700000101000,
             "message": ["role": "assistant", "content": [
                ["type": "toolCall", "name": "write", "arguments": ["path": "report.md"]] as [String: Any],
                ["type": "toolCall", "name": "bash", "arguments": ["command": "grep -n unrelated.md docs/*.md"]] as [String: Any],
                ["type": "text", "text": "First reply"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "turn1-t", "timestamp": 1700000102000,
             "message": ["role": "toolResult", "toolName": "write", "isError": false, "content": [
                ["type": "text", "text": "wrote report; mentioned ghost.md"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "turn2-u", "timestamp": 1700000103000,
             "message": ["role": "user", "content": [["type": "text", "text": "Second request"] as [String: Any]]]],
            ["type": "message", "id": "turn2-a", "timestamp": 1700000104000,
             "message": ["role": "assistant", "content": [
                ["type": "toolCall", "name": "write", "arguments": ["path": "notes.md"]] as [String: Any],
                ["type": "text", "text": "Second reply"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "turn2-t", "timestamp": 1700000105000,
             "message": ["role": "toolResult", "toolName": "write", "isError": false, "content": [
                ["type": "text", "text": "wrote notes"] as [String: Any],
             ] as [Any]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let first = reveal(app, "artifacts.section.turn1-a", timeout: 20)
        let second = reveal(app, "artifacts.section.turn2-a", timeout: 15)
        XCTAssertTrue(first.exists, "first turn should keep its own artifacts section")
        XCTAssertTrue(second.exists, "second turn should keep its own artifacts section")
        XCTAssertLessThan(first.frame.minY, second.frame.minY,
                          "turn artifacts should render under their own assistant reply")
        let firstDoc = first.descendants(matching: .any)
            .matching(identifier: "artifact.document.0").firstMatch
        let secondDoc = second.descendants(matching: .any)
            .matching(identifier: "artifact.document.0").firstMatch
        XCTAssertTrue(firstDoc.exists && firstDoc.label.contains("report.md"),
                      "first turn should show report.md, label=\(firstDoc.label)")
        XCTAssertTrue(secondDoc.exists && secondDoc.label.contains("notes.md"),
                      "second turn should show notes.md, label=\(secondDoc.label)")
        let leakedDoc = first.descendants(matching: .any)
            .matching(identifier: "artifact.document.1").firstMatch
        XCTAssertFalse(leakedDoc.exists,
                       "read-only bash paths / tool output text must not become artifacts")
    }

    /// Right-edge user-input minimap: one rounded tick per human input; touching a
    /// tick previews that input and releasing jumps the transcript to its row.
    func testNativeE2EUserInputMinimap() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("input minimap drives the simulator fixture control plane")
        }
        resetFixture()
        let longReply = String(
            repeating: "Long assistant answer so the transcript needs scrolling before the earlier questions. ",
            count: 36
        )
        let sessionRows: [[String: Any]] = [
            ["type": "message", "id": "rail-u1", "timestamp": 1700000200000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "First rail question"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "rail-a1", "timestamp": 1700000201000,
             "message": ["role": "assistant", "content": [
                ["type": "text", "text": longReply] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "rail-u2", "timestamp": 1700000202000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Second rail question"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "rail-a2", "timestamp": 1700000203000,
             "message": ["role": "assistant", "content": [
                ["type": "text", "text": longReply] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "rail-u3", "timestamp": 1700000204000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Third rail question"] as [String: Any],
             ] as [Any]]],
            ["type": "message", "id": "rail-a3", "timestamp": 1700000205000,
             "message": ["role": "assistant", "content": [
                ["type": "text", "text": longReply] as [String: Any],
             ] as [Any]]],
        ]
        setFixtureState(["idle": true, "sessionRows": sessionRows])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        let rail = reveal(app, "transcript.inputRail", timeout: 20)
        XCTAssertTrue(waitUntil(timeout: 8) {
            ((descendant(app, "transcript.inputRail").value as? String) ?? "") == "4/4"
        }, "live tail should highlight the latest input; value=\(String(describing: rail.value))")
        XCTAssertFalse(descendant(app, "user.header.rail-u1").exists,
                       "first input should start offscreen on a long transcript")

        // Fixture rows append to BASE_ROWS (base user m1 first), so the three custom
        // inputs are slots 1..3 of 4: slot centers are (i + 0.5) / 4.
        let first = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 3.0 / 8.0))
        first.press(forDuration: 0.15)
        let firstPreview = descendant(app, "transcript.inputPreview")
        XCTAssertTrue(firstPreview.waitForExistence(timeout: 3),
                      "touching an input tick should show its preview")
        XCTAssertTrue(firstPreview.label.contains("First rail question"),
                      "first preview label was: \(firstPreview.label)")
        XCTAssertTrue(descendant(app, "user.header.rail-u1").waitForExistence(timeout: 5),
                      "releasing the first tick should jump to the first input")
        // After the preview's 2s hold clears, the highlighted tick must still be the
        // top visible turn (slot 2 of 4), not the offscreen turn above the header.
        Thread.sleep(forTimeInterval: 2.6)
        XCTAssertEqual((descendant(app, "transcript.inputRail").value as? String) ?? "", "2/4",
                       "current rail tick must follow the top visible turn after the jump")

        // Press-and-hold, then drag from first to second tick; preview updates and release jumps.
        let second = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 5.0 / 8.0))
        first.press(forDuration: 0.5, thenDragTo: second)
        let secondPreview = descendant(app, "transcript.inputPreview")
        XCTAssertTrue(secondPreview.waitForExistence(timeout: 2))
        XCTAssertTrue(secondPreview.label.contains("Second rail question"),
                      "second preview label was: \(secondPreview.label)")
        XCTAssertTrue(descendant(app, "user.header.rail-u2").waitForExistence(timeout: 5),
                      "releasing the second tick should jump to the second input")

        // The leading 20pt of the 44pt rail frame must stay transparent to transcript
        // scrolling: a vertical swipe started in that strip moves the transcript.
        let target = descendant(app, "user.header.rail-u2")
        let beforeY = target.frame.minY
        let appWidth = max(app.frame.width, 1)
        let swipeX = rail.frame.maxX - 34
        let nx = min(max(swipeX / appWidth, 0.02), 0.98)
        let swipeStart = app.coordinate(withNormalizedOffset: CGVector(dx: nx, dy: 0.72))
        let swipeEnd = app.coordinate(withNormalizedOffset: CGVector(dx: nx, dy: 0.35))
        swipeStart.press(forDuration: 0.05, thenDragTo: swipeEnd,
                         withVelocity: .slow, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.8)
        let movedUp = !target.exists || target.frame.minY < beforeY - 30
        XCTAssertTrue(movedUp,
                      "swipe on the leading edge of the rail frame must scroll the transcript (before=\(beforeY))")
    }

    /// Overflowing minimap: >35 human inputs use minimum spacing with a sliding
    /// window (edge auto-scroll); dragging to the oldest tick lazily loads a bounded
    /// historical window around that input instead of loading all messages up front.
    func testNativeE2EInputMinimapOverflowAndLazyLoad() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("input minimap overflow drives the simulator fixture control plane")
        }
        resetFixture()
        var sessionRows: [[String: Any]] = []
        for index in 1...60 {
            sessionRows.append([
                "type": "message", "id": "ov-u\(index)", "timestamp": 1700000300000 + index * 2000,
                "message": ["role": "user", "content": [
                    ["type": "text", "text": "Overflow question \(index)"] as [String: Any],
                ] as [Any]],
            ])
            sessionRows.append([
                "type": "message", "id": "ov-a\(index)", "timestamp": 1700000301000 + index * 2000,
                "message": ["role": "assistant", "content": [
                    ["type": "text", "text": "Reply \(index)"] as [String: Any],
                ] as [Any]],
            ])
        }
        setFixtureState(["idle": true, "sessionRows": sessionRows])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        let rail = reveal(app, "transcript.inputRail", timeout: 20)
        // Whole-session outline includes base m1 + 60 custom inputs = 61 markers,
        // even though the tail snapshot only loaded the latest 100 messages.
        XCTAssertTrue(waitUntil(timeout: 8) {
            ((descendant(app, "transcript.inputRail").value as? String) ?? "") == "61/61"
        }, "rail should outline all 61 human inputs and highlight the latest at live tail, value=\(String(describing: rail.value))")
        let oldestHeader = descendant(app, "user.header.m1")
        XCTAssertFalse(oldestHeader.exists,
                       "oldest input should be outside the initially loaded tail window")

        // Plain drag scrolls only the rail tick window; no preview, no jump,
        // and the transcript's current position stays at the live tail.
        let top = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.02))
        let browseStart = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.25))
        let browseEnd = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75))
        browseStart.press(forDuration: 0.01, thenDragTo: browseEnd, withVelocity: .fast,
                          thenHoldForDuration: 0)
        let previewWhileBrowsing = descendant(app, "transcript.inputPreview")
        XCTAssertFalse(previewWhileBrowsing.waitForExistence(timeout: 0.6),
                       "browsing the rail without holding must not preview or jump")
        XCTAssertFalse(oldestHeader.exists,
                       "browsing the rail must not load or jump to old inputs")
        XCTAssertEqual((descendant(app, "transcript.inputRail").value as? String) ?? "", "61/61",
                       "browsing the rail must not change the transcript's current position")

        // Press-and-hold, drag to the top edge and keep holding: the rail auto-slides
        // to the earliest ticks and release jumps to the earliest input.
        let bottom = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.9))
        bottom.press(forDuration: 0.5, thenDragTo: top, withVelocity: .slow,
                     thenHoldForDuration: 2.8)
        let preview = descendant(app, "transcript.inputPreview")
        XCTAssertTrue(preview.waitForExistence(timeout: 3),
                      "overflow rail touch should preview the earliest input")
        XCTAssertTrue(preview.label.contains("Native E2E Session"),
                      "earliest preview label was: \(preview.label)")
        XCTAssertTrue(oldestHeader.waitForExistence(timeout: 8),
                      "jumping to an unloaded input should lazily load its window")
        XCTAssertTrue(waitUntil(timeout: 2) {
            ((descendant(app, "transcript.inputRail").value as? String) ?? "") == "1/61"
        }, "jumping to the earliest input should highlight the first rail tick")
        XCTAssertFalse(descendant(app, "transcript.loadNewer").exists,
                       "detached history window must not show a manual load-newer button")

        // Returning to the live tail exits the detached history window.
        tap(waitForElement(app, "transcript.jumpBottom", timeout: 10), in: app)
        XCTAssertTrue(descendant(app, "user.header.ov-u60").waitForExistence(timeout: 10),
                      "jump-to-bottom should restore the live tail after lazy history load")
        XCTAssertTrue(waitUntil(timeout: 4) {
            ((descendant(app, "transcript.inputRail").value as? String) ?? "") == "61/61"
        }, "live tail should highlight the latest input again")

        // Scroll the transcript (without touching the rail): the highlighted rail
        // tick follows the current visible conversation position.
        app.swipeDown()
        XCTAssertTrue(waitUntil(timeout: 8) {
            let value = (descendant(app, "transcript.inputRail").value as? String) ?? ""
            return value.hasSuffix("/61") && value != "61/61"
        }, "scrolling the transcript should move the highlighted rail tick")

        // Plain-drag the whole rail to the earliest window, then quick-tap its top:
        // the preview must be the earliest input (not the tail-window top tick).
        tap(waitForElement(app, "transcript.jumpBottom", timeout: 10), in: app)
        XCTAssertTrue(descendant(app, "user.header.ov-u60").waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil(timeout: 4) {
            ((descendant(app, "transcript.inputRail").value as? String) ?? "") == "61/61"
        })
        let fullBrowseStart = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.02))
        let fullBrowseEnd = rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.98))
        for _ in 0..<2 {
            fullBrowseStart.press(forDuration: 0.01, thenDragTo: fullBrowseEnd,
                                  withVelocity: .fast, thenHoldForDuration: 0)
        }
        XCTAssertFalse(descendant(app, "transcript.inputPreview").waitForExistence(timeout: 0.5),
                       "browsing to the earliest tick window must still not preview")
        top.press(forDuration: 0.15)
        let earliestPreview = descendant(app, "transcript.inputPreview")
        XCTAssertTrue(earliestPreview.waitForExistence(timeout: 3),
                      "quick-tapping the browser-shifted earliest tick should preview an input")
        XCTAssertTrue(earliestPreview.label.contains("Native E2E Session")
                      || earliestPreview.label.contains("Overflow question 1"),
                      "plain drag should have shifted the rail window to the earliest input; preview=\(earliestPreview.label)")
    }

    /// Manual scrolling back to the live tail must resume auto-follow on the
    /// virtualized stack (new content should stay visible without tapping jump-bottom).
    func testNativeE2EScrollBackToBottomResumesFollow() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("scroll follow probe drives the simulator fixture control plane")
        }
        resetFixture()
        var rows: [[String: Any]] = []
        for i in 1...30 {
            rows.append(["type": "message", "id": "back-u\(i)", "timestamp": 1700000400000 + i * 3000,
                         "message": ["role": "user", "content": [["type": "text", "text": "Back question \(i)"] as [String: Any]] as [Any]] as [String: Any]])
            rows.append(["type": "message", "id": "back-a\(i)", "timestamp": 1700000401000 + i * 3000,
                         "message": ["role": "assistant", "content": [["type": "text", "text": "Back reply \(i): \(String(repeating: "scroll detail ", count: 6))"] as [String: Any]] as [Any]] as [String: Any]])
        }
        setFixtureState(["sessionRows": [], "replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Back reply 30:")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 8) { tail.exists && tail.isHittable })
        let dragDownStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
        let dragDownEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        dragDownStart.press(forDuration: 0.04, thenDragTo: dragDownEnd,
                            withVelocity: .slow, thenHoldForDuration: 0)
        let jump = descendant(app, "transcript.jumpBottom")
        XCTAssertTrue(waitUntil(timeout: 5) { jump.exists },
                      "scrolling up should leave follow mode and show jump-to-bottom")
        let dragUpStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
        let dragUpEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20))
        for _ in 0..<6 where jump.exists {
            dragUpStart.press(forDuration: 0.04, thenDragTo: dragUpEnd,
                              withVelocity: .slow, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 0.8)
        }
        XCTAssertFalse(jump.exists, "scrolling back to the tail should resume follow mode")
        appendMessage(role: "assistant", text: "AFTER_RETURN_MARKER \(String(repeating: "follow again ", count: 5))")
        let marker = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "AFTER_RETURN_MARKER")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 6) { marker.exists && marker.isHittable },
                      "new content after returning to the tail should stay visible")
        XCTAssertFalse(jump.exists, "follow mode should remain active after new content")
    }

    /// Reading older history must not be yanked when new live content arrives while
    /// automatic follow relies on the bottom scroll anchor.
    func testNativeE2ENewMessageWhileReadingHistoryKeepsPosition() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("reading-history scroll position drives the simulator fixture control plane")
        }
        resetFixture()
        var rows: [[String: Any]] = []
        for i in 1...30 {
            rows.append(["type": "message", "id": "away-u\(i)", "timestamp": 1700000400000 + i * 3000,
                         "message": ["role": "user", "content": [["type": "text", "text": "History question \(i)"] as [String: Any]] as [Any]] as [String: Any]])
            rows.append(["type": "message", "id": "away-a\(i)", "timestamp": 1700000401000 + i * 3000,
                         "message": ["role": "assistant", "content": [["type": "text", "text": "History reply \(i): \(String(repeating: "detail text ", count: 10))"] as [String: Any]] as [Any]] as [String: Any]])
        }
        setFixtureState(["sessionRows": [], "replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "History reply 30:")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 8) { tail.exists && tail.isHittable })
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        for _ in 0..<2 {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            Thread.sleep(forTimeInterval: 0.5)
        }
        let jump = descendant(app, "transcript.jumpBottom")
        XCTAssertTrue(waitUntil(timeout: 5) { jump.exists }, "scrolling up should show jump-to-bottom")
        let anchor = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "History reply 28:")).firstMatch
        let anchorBefore = anchor.exists ? anchor.frame.minY : -1
        appendMessage(role: "assistant", text: "NEW_WHILE_AWAY_MARKER \(String(repeating: "away content ", count: 8))")
        Thread.sleep(forTimeInterval: 2.0)
        let anchorAfter = anchor.exists ? anchor.frame.minY : -1
        XCTAssertTrue(anchor.exists, "reading anchor should remain rendered")
        XCTAssertLessThan(abs(anchorAfter - anchorBefore), 8,
                          "new live content must not move the reading position (before=\(anchorBefore), after=\(anchorAfter))")
        XCTAssertTrue(jump.exists && jump.label.contains("New messages"),
                      "away update should raise the unread jump-to-bottom indicator: \(jump.label)")
    }

    /// A very tall message used to leave LazyVStack's bottom anchor in a blank
    /// virtual gap after sending a new message; the transcript must keep the tail
    /// and working row visible without requiring manual pull-down.
    func testNativeE2ETallTranscriptRendersTailAndSend() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("tall transcript rendering drives the simulator fixture control plane")
        }
        resetFixture()
        let huge = String(
            repeating: "Line of long assistant output used to reproduce lazy stack height estimation and blank viewport.\n",
            count: 1400
        )
        var rows: [[String: Any]] = []
        rows.append(["type": "message", "id": "tall-u1", "timestamp": 1700000500000,
                     "message": ["role": "user", "content": [["type": "text", "text": "Start question"] as [String: Any]] as [Any]] as [String: Any]])
        rows.append(["type": "message", "id": "tall-huge", "timestamp": 1700000501000,
                     "message": ["role": "assistant", "content": [["type": "text", "text": huge] as [String: Any]] as [Any]] as [String: Any]])
        rows.append(["type": "message", "id": "tall-u2", "timestamp": 1700000502000,
                     "message": ["role": "user", "content": [["type": "text", "text": "Second short question"] as [String: Any]] as [Any]] as [String: Any]])
        rows.append(["type": "message", "id": "tall-a2", "timestamp": 1700000503000,
                     "message": ["role": "assistant", "content": [["type": "text", "text": "Short answer at tail."] as [String: Any]] as [Any]] as [String: Any]])
        setFixtureState(["sessionRows": [], "replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Short answer at tail.")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 8) && tail.isHittable,
                      "initial tail should render in the viewport, not a blank virtual gap")

        let editor = waitForElement(app, "composer.editor", timeout: 15)
        tap(editor, in: app)
        editor.typeText("new-message-probe")
        let sendButton = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { sendButton.isEnabled })
        tap(sendButton, in: app)
        XCTAssertNotNil(waitForAction(timeout: 10) { $0["action"] as? String == "say" })
        let sent = app.staticTexts.matching(NSPredicate(format: "label == %@", "new-message-probe")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 6) { sent.exists && sent.isHittable },
                      "newly sent message should remain visible after append")
        setFixtureState(["idle": false, "runStartedAt": Int(Date().timeIntervalSince1970 * 1000) - 8000])
        let working = descendant(app, "agent.working")
        XCTAssertTrue(waitUntil(timeout: 6) { working.exists && working.isHittable },
                      "working agent row should stay visible while following the tail")
        XCTAssertFalse(descendant(app, "transcript.jumpBottom").exists,
                       "following the tail must not show the jump-to-bottom control")
    }

    /// Fresh turn right after send: a tall multi-paragraph liveText used to park the
    /// LazyVStack in a blank virtual gap (0.1.7 build 10). The server clips live text
    /// to one line and the app keeps the status row single-line, so the sent message,
    /// live status and activity card must all stay on screen.
    func testNativeE2EFreshTurnLongLiveTextStaysVisible() throws {
        if isDeviceFixtureMode && !deviceProbesEnabled {
            throw XCTSkip("fresh-turn live text probe drives the fixture control plane (set PI_E2E_DEVICE_PROBES=1 on device)")
        }
        resetFixture()
        addTeardownBlock { self.resetFixture() }
        let paragraphs = (1...30).map { i in
            "Paragraph \(i): " + String(repeating: "thinking content ", count: 20)
        }.joined(separator: "\n\n")
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "fresh-long-u", "timestamp": 1700000001000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Just sent this message"] as [String: Any],
             ]]],
            ["type": "message", "id": "fresh-long-a", "timestamp": 1700000002000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "thinking", "thinking": "THINKING_DECISION_LIVE_FULL"] as [String: Any],
             ]]],
        ]
        setFixtureState([
            "replaceRows": rows,
            "idle": false,
            "runStartedAt": Int(Date().timeIntervalSince1970 * 1000) - 3000,
            "liveText": paragraphs,
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let live = waitForElement(app, "assistant.liveText", timeout: 20)
        let card = waitForElement(app, "activity.card", timeout: 20)
        let sent = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "Just sent this message")
        ).firstMatch
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(waitUntil(timeout: 10) {
            live.exists && live.isHittable && live.frame.intersects(window)
        }, "live status should be visible instead of a blank transcript")
        XCTAssertTrue(live.label.contains("Paragraph 30"),
                      "rolling viewport should show the newest tail: \(live.label)")
        XCTAssertTrue(card.exists && card.isHittable && card.frame.intersects(window),
                      "activity card should be visible instead of a blank transcript")
        XCTAssertTrue(sent.exists && sent.isHittable && sent.frame.intersects(window),
                      "sent message should stay visible under the live status")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "fresh-long-live"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A short transcript (content fits the viewport) must render on open. On iOS 27
    /// an explicit scrollTo(bottomID) in a short transcript pushed all rows offscreen
    /// (blank page); the viewport-fit guard in TranscriptScrollView prevents that.
    /// Fork appears only on the final assistant reply of each turn (not on an
    /// intermediate tool-use assistant reply with the same user question).
    func testNativeE2EDecisionResultCard() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("decision result card drives the simulator fixture control plane")
        }
        resetFixture()
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "dec-u", "timestamp": now - 5000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Help me decide"] as [String: Any],
             ]]],
            ["type": "message", "id": "dec-a", "timestamp": now - 4000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "toolCall", "name": "ask_user_question",
                 "arguments": ["questions": [["question": "Pick one"]]]] as [String: Any],
             ]]],
            ["type": "message", "id": "decision-t", "timestamp": now - 3000,
             "message": ["role": "toolResult", "toolName": "ask_user_question", "isError": false,
                "content": [["type": "text", "text": "User has answered your questions"] as [String: Any]],
                "details": ["answers": [
                    ["questionIndex": 0, "question": "Pick one", "kind": "option",
                     "answer": "Option A", "notes": "ship it"] as [String: Any],
                    ["questionIndex": 1, "question": "Pick many", "kind": "multi",
                     "selected": ["X", "Y"], "answer": "custom Z"] as [String: Any],
                ], "cancelled": false, "unanswered": [2]] as [String: Any],
             ]],
            ["type": "message", "id": "decision-c", "timestamp": now - 2000,
             "message": ["role": "toolResult", "toolName": "ask_user_question", "isError": false,
                "content": [["type": "text", "text": "User declined"] as [String: Any]],
                "details": ["answers": [], "cancelled": true] as [String: Any],
             ]],
            ["type": "message", "id": "dec-a2", "timestamp": now - 1000,
             "message": ["role": "assistant", "stopReason": "stop", "content": [
                ["type": "text", "text": "Following your choices"] as [String: Any],
             ]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertTrue(reveal(app, "decision.result.decision-t", timeout: 15).exists,
                      "decision result card must appear in the transcript")
        waitForText(app, containing: "Pick one", timeout: 10)
        waitForText(app, containing: "Option A", timeout: 10)
        waitForText(app, containing: "ship it", timeout: 10)
        waitForText(app, containing: "custom Z", timeout: 10)
        XCTAssertTrue(reveal(app, "decision.result.unanswered.decision-t", timeout: 10).exists,
                      "partial decision should show the unanswered count")
        waitForText(app, containing: "1 unanswered", timeout: 10)
        XCTAssertTrue(reveal(app, "decision.result.cancelled.decision-c", timeout: 10).exists,
                      "cancelled decision should show a canceled result card")
        XCTAssertTrue(waitUntil(timeout: 10) {
            let card = descendant(app, "activity.card")
            return card.exists && card.label.contains("Pick one") && !card.label.contains("questions")
        }, "completed execution summary should use the question text, not raw JSON: \(descendant(app, "activity.card").label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "decision-result-card"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testNativeE2EForkOnlyOnLastAssistantReply() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("fork placement drives the simulator fixture control plane")
        }
        resetFixture()
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "fu1", "timestamp": now - 7000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Question one"] as [String: Any],
             ]]],
            ["type": "message", "id": "fa1", "timestamp": now - 6000,
             "message": ["role": "assistant", "stopReason": "toolUse", "content": [
                ["type": "text", "text": "Intermediate reply before tool"] as [String: Any],
                ["type": "toolCall", "name": "bash", "arguments": ["command": "ls"]] as [String: Any],
             ]]],
            ["type": "message", "id": "ft1", "timestamp": now - 5500,
             "message": ["role": "toolResult", "toolName": "bash", "isError": false, "content": [
                ["type": "text", "text": "hidden tool output"] as [String: Any],
             ]]],
            ["type": "message", "id": "fa2", "timestamp": now - 5000,
             "message": ["role": "assistant", "stopReason": "stop", "content": [
                ["type": "text", "text": "Final answer one"] as [String: Any],
             ]]],
            ["type": "message", "id": "fu2", "timestamp": now - 4000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Question two"] as [String: Any],
             ]]],
            ["type": "message", "id": "fa3", "timestamp": now - 3000,
             "message": ["role": "assistant", "stopReason": "stop", "content": [
                ["type": "text", "text": "Final answer two"] as [String: Any],
             ]]],
        ]
        let started = Int(Date().timeIntervalSince1970 * 1000) - 30_000
        setFixtureState(["replaceRows": rows, "idle": false, "runStartedAt": started])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "composer.stop").exists },
                      "fixture should enter busy state")
        XCTAssertFalse(descendant(app, "fork.fa2").exists && descendant(app, "fork.fa3").exists,
                       "fork must stay hidden while the session is still running")
        setFixtureState(["idle": true])
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "fork.fa2").exists && descendant(app, "fork.fa3").exists
        }, "final assistant replies should each expose fork after the run ends")
        XCTAssertFalse(descendant(app, "fork.fa1").exists,
                       "intermediate tool-use assistant reply must not show fork")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "fork-last-assistant"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testNativeE2EShortSessionStaysVisible() throws {
        if isDeviceFixtureMode && !deviceProbesEnabled {
            throw XCTSkip("short-session probe drives the fixture control plane (set PI_E2E_DEVICE_PROBES=1 on device)")
        }
        resetFixture()
        addTeardownBlock { self.resetFixture() }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let rows: [[String: Any]] = [
            ["type": "session", "id": Fixture.sessionId, "cwd": "/tmp"],
            ["type": "message", "id": "short-u", "timestamp": now - 5000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Short session question"] as [String: Any],
             ]]],
            ["type": "message", "id": "short-a", "timestamp": now - 4000,
             "message": ["role": "assistant", "content": [
                ["type": "text", "text": "Short session answer"] as [String: Any],
             ]]],
        ]
        setFixtureState(["replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let question = app.staticTexts.matching(NSPredicate(format: "label == %@", "Short session question")).firstMatch
        let answer = app.staticTexts.matching(NSPredicate(format: "label == %@", "Short session answer")).firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) {
            question.exists && question.isHittable && answer.exists && answer.isHittable
        }, "short transcript must render instead of a blank page")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "short-session-visible"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testNativeE2ELongSessionSendStaysVisible() throws {
        if isDeviceFixtureMode && !deviceProbesEnabled {
            throw XCTSkip("long-session send probe drives the fixture control plane (set PI_E2E_DEVICE_PROBES=1 on device)")
        }
        resetFixture()
        addTeardownBlock { self.resetFixture() }
        var rows: [[String: Any]] = []
        let paragraph = String(repeating: "Detailed analysis paragraph for a long real session. ", count: 45)
        let thought = String(repeating: "Reasoning note hidden from transcript. ", count: 18)
        for i in 1...40 {
            rows.append([
                "type": "message", "id": "long-u\(i)", "timestamp": 1700000600000 + i * 2000,
                "message": ["role": "user", "content": [
                    ["type": "text", "text": "Question \(i) about the long session"] as [String: Any],
                ] as [Any]],
            ])
            rows.append([
                "type": "message", "id": "long-a\(i)", "timestamp": 1700000601000 + i * 2000,
                "message": ["role": "assistant", "content": [
                    ["type": "thinking", "thinking": thought] as [String: Any],
                    ["type": "text", "text": "\(i): \(paragraph)"] as [String: Any],
                ] as [Any]],
            ])
            rows.append([
                "type": "message", "id": "long-t\(i)", "timestamp": 1700000601500 + i * 2000,
                "message": ["role": "toolResult", "toolName": "bash", "isError": false, "content": [
                    ["type": "text", "text": "tool output \(i)"] as [String: Any],
                ] as [Any]],
            ])
        }
        rows.append([
            "type": "message", "id": "long-tail-u", "timestamp": 1700000700000,
            "message": ["role": "user", "content": [
                ["type": "text", "text": "Tail sentinel question"] as [String: Any],
            ] as [Any]],
        ])
        rows.append([
            "type": "message", "id": "long-tail-a", "timestamp": 1700000701000,
            "message": ["role": "assistant", "content": [
                ["type": "text", "text": "Short answer at tail sentinel."] as [String: Any],
            ] as [Any]],
        ])
        setFixtureState(["sessionRows": [], "replaceRows": rows, "idle": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let tail = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Short answer at tail sentinel.")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 10) && tail.isHittable,
                      "initial tail should render")
        let initialShot = XCTAttachment(screenshot: app.screenshot())
        initialShot.name = "long-initial"
        initialShot.lifetime = .keepAlways
        add(initialShot)

        let editor = waitForElement(app, "composer.editor", timeout: 15)
        tap(editor, in: app)
        editor.typeText("long-send-probe")
        let sendButton = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { sendButton.isEnabled })
        tap(sendButton, in: app)
        XCTAssertNotNil(waitForAction(timeout: 10) { $0["action"] as? String == "say" })
        let sent = app.staticTexts.matching(NSPredicate(format: "label == %@", "long-send-probe")).firstMatch
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(waitUntil(timeout: 8) {
            sent.exists && sent.isHittable && sent.frame.intersects(window)
        }, "newly sent message should remain visible after append")
        let afterShot = XCTAttachment(screenshot: app.screenshot())
        afterShot.name = "long-after-send"
        afterShot.lifetime = .keepAlways
        add(afterShot)

        // Busy stream with a long liveText: old builds used MarkdownTextView here
        // and could blank the whole LazyVStack; current build must stay visible.
        setFixtureState([
            "idle": false,
            "runStartedAt": Int(Date().timeIntervalSince1970 * 1000) - 5000,
            "liveText": String(repeating: "live streaming text ", count: 80),
        ])
        let liveText = waitForElement(app, "assistant.liveText", timeout: 12)
        XCTAssertTrue(liveText.exists && liveText.isHittable,
                      "two-line rolling viewport should stay on screen while busy")
        XCTAssertTrue(liveText.label.contains("live streaming text"),
                      "rolling viewport should show the newest text tail: \(liveText.label)")
        let cardNow = descendant(app, "activity.card")
        XCTAssertTrue(cardNow.exists, "activity card missing while busy")
        XCTAssertLessThanOrEqual(liveText.frame.maxY, cardNow.frame.maxY + 1,
                                 "rolling viewport must stay inside the activity card")
        XCTAssertTrue(waitUntil(timeout: 8) {
            sent.exists && sent.isHittable && sent.frame.intersects(window)
        }, "sent message must stay visible while live stream grows")
        let busyShot = XCTAttachment(screenshot: app.screenshot())
        busyShot.name = "long-busy"
        busyShot.lifetime = .keepAlways
        add(busyShot)

        appendMessage(role: "assistant", text: "Final answer after long send sentinel.")
        setFixtureState(["idle": true])
        let finalAnswer = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Final answer after long send sentinel.")
        ).firstMatch
        XCTAssertTrue(waitUntil(timeout: 10) { finalAnswer.exists && finalAnswer.isHittable },
                      "final assistant reply should stay visible after send")
        let finalShot = XCTAttachment(screenshot: app.screenshot())
        finalShot.name = "long-final"
        finalShot.lifetime = .keepAlways
        add(finalShot)
    }

    /// Tapping a running subagent row opens a live read-only detail sheet with its
    /// thinking, tool calls and outputs; newly appended child rows show up while the
    /// sheet is open, without waiting for the subagent to finish.
    func testNativeE2ESubagentRunningDetail() throws {
        if isDeviceFixtureMode && !deviceProbesEnabled {
            throw XCTSkip("subagent detail drives the fixture control plane (set PI_E2E_DEVICE_PROBES=1 on device)")
        }
        resetFixture()
        addTeardownBlock { self.resetFixture() }
        let rid = "run-detail-fixture"
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let rows: [[String: Any]] = [
            ["type": "message", "id": "sd-u", "timestamp": now - 4000,
             "message": ["role": "user", "content": [
                ["type": "text", "text": "Inspect the running subagent detail"] as [String: Any],
             ]]],
            ["type": "message", "id": "sd-a", "timestamp": now - 3000,
             "message": ["role": "assistant", "content": [
                ["type": "thinking", "thinking": "DETAIL_THINKING_MARKER"] as [String: Any],
                ["type": "text", "text": "DETAIL_ASSISTANT_TEXT"] as [String: Any],
                ["type": "toolCall", "name": "bash", "arguments": ["command": "pytest -q"]] as [String: Any],
             ]]],
            ["type": "message", "id": "sd-t", "timestamp": now - 2000,
             "message": ["role": "toolResult", "toolName": "bash", "isError": false, "content": [
                ["type": "text", "text": "DETAIL_TOOL_OUTPUT"] as [String: Any],
             ]]],
        ]
        setSubagentFixture([
            "runId": rid,
            "state": "running",
            "agent": "worker",
            "label": "Inspect execution",
            "rows": rows,
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let row = reveal(app, "subagent.row.0", timeout: 20)
        XCTAssertTrue(waitUntil(timeout: 5) { row.exists && row.isHittable },
                      "running subagent row should be tappable")
        tap(row, in: app)
        XCTAssertTrue(waitForElement(app, "subagent.detail.sheet", timeout: 10).exists)
        let agent = reveal(app, "subagent.detail.agent", timeout: 10)
        XCTAssertTrue(agent.label.contains("worker"), "detail agent: \(agent.label)")
        XCTAssertTrue(descendant(app, "subagent.detail.process").exists,
                      "subagent detail should expose an execution-process section")
        waitForText(app, containing: "Inspect the running subagent detail", timeout: 8)
        waitForText(app, containing: "DETAIL_THINKING_MARKER", timeout: 8)
        waitForText(app, containing: "DETAIL_ASSISTANT_TEXT", timeout: 8)
        waitForText(app, containing: "DETAIL_TOOL_OUTPUT", timeout: 8)
        XCTAssertTrue(descendant(app, "subagent.detail.transcript").exists)

        appendSubagentRows([
            ["type": "message", "id": "sd-a2", "timestamp": now,
             "message": ["role": "assistant", "content": [
                ["type": "text", "text": "DETAIL_LIVE_STEP"] as [String: Any],
             ]]],
        ], runId: rid)
        waitForText(app, containing: "DETAIL_LIVE_STEP", timeout: 8)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "subagent-detail-live"
        shot.lifetime = .keepAlways
        add(shot)

        tap(waitForElement(app, "subagent.detail.close", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 8) { !descendant(app, "subagent.detail.sheet").exists },
                      "subagent detail sheet should close")
    }

    func testNativeE2EModelPickerReloadLegacyBridge() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("legacy bridge reload probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        setFixtureState(["legacySuggest": true])
        tap(waitForElement(app, "session.model", timeout: 20), in: app)
        XCTAssertTrue(waitForElement(app, "model.option.fixture/model", timeout: 15).exists)
        let reloadButton = descendant(app, "model.reloadBridge")
        let deadline = Date().addingTimeInterval(20)
        while !reloadButton.exists && Date() < deadline {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(reloadButton.exists, "legacy bridge notice should offer an in-app reload action")
        XCTAssertTrue(descendant(app, "model.legacyHint").exists)
        tap(reloadButton, in: app)
        let action = waitForAction(timeout: 15) {
            $0["action"] as? String == "say"
                && (($0["fields"] as? [String: Any])?["text"] as? String) == "/reload"
        }
        XCTAssertNotNil(action, "model picker reload should send /reload through the bridge")
        XCTAssertTrue(waitUntil(timeout: 25) {
            !descendant(app, "model.legacyHint").exists && !descendant(app, "model.reloadBridge").exists
        }, "legacy bridge hint should disappear after reload returns paging metadata")
    }

    func testNativeE2EVersionUpdate() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("version update probe drives the simulator fixture control plane")
        }
        resetFixture()
        setFixtureState(["legacyBridge": true])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "home.settings", timeout: 30).exists)
        tap(waitForElement(app, "home.settings", timeout: 15), in: app)
        let appVersion = waitForElement(app, "settings.version.app", timeout: 15)
        XCTAssertTrue(appVersion.exists)
        let stale = waitForElement(app, "settings.version.sessionsStale", timeout: 15)
        XCTAssertTrue(stale.label.contains("2"), "expected two stale live sessions: \(stale.label)")
        let reloadIdle = waitForElement(app, "settings.version.reloadIdle", timeout: 10)
        tap(reloadIdle, in: app)
        let action = waitForAction(timeout: 15) {
            $0["action"] as? String == "say"
                && (($0["fields"] as? [String: Any])?["text"] as? String) == "/reload"
        }
        XCTAssertNotNil(action, "bulk reload should send /reload through a bridge")
        XCTAssertTrue(waitUntil(timeout: 20) { descendant(app, "settings.version.sessionsOk").exists },
                      "stale sessions status should refresh to ok after reload")
    }

    func testNativeE2ESessionReloadAction() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("session reload probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_SETTINGS_HOOK"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        tap(waitForElement(app, "session.settings", timeout: 15), in: app)
        let reload = waitForElement(app, "settings.session.reload", timeout: 15)
        XCTAssertTrue(reload.exists, "session maintenance reload action missing")
        tap(reload, in: app)
        let action = waitForAction(timeout: 15) {
            $0["action"] as? String == "say"
                && (($0["fields"] as? [String: Any])?["text"] as? String) == "/reload"
        }
        XCTAssertNotNil(action, "settings reload should send /reload through the bridge")
    }

    func testNativeE2EWaitingForUI() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("waiting-for-ui probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        setFixtureState([
            "uiPrompt": [
                "active": true,
                "kind": "select",
                "title": "Allow dangerous command?",
                "at": 1700000000000,
            ],
        ])
        let banner = reveal(app, "session.waiting", timeout: 15)
        let label = banner.label
        XCTAssertTrue(label.contains("Waiting for desktop input"), "waiting banner label: \(label)")
        XCTAssertTrue(label.contains("Select"), "waiting banner kind: \(label)")
        XCTAssertTrue(label.contains("Allow dangerous command?"), "waiting banner title: \(label)")
        XCTAssertFalse(app.buttons.matching(identifier: "session.waiting").firstMatch.exists,
                       "observe-only waiting banner must not render an action button")

        // An actionable ask card can be answered in-app; the generic desktop-waiting
        // banner (triggered by ask-user-question's ctx.ui.custom) must not compete with it.
        let ask: [[String: Any]] = [[
            "toolCallId": "ask-wait",
            "questions": [[
                "question": "Pick one",
                "header": "Q",
                "multiSelect": false,
                "options": [["label": "Option A", "description": "first"]],
            ]],
        ]]
        setFixtureState([
            "ask": ask,
            "uiPrompt": ["active": true, "kind": "custom", "title": "Pick one", "at": 1700000000000],
        ])
        XCTAssertTrue(waitUntil(timeout: 15) { descendant(app, "ask.option.0.0").exists },
                      "actionable ask card should be shown")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "session.waiting").exists },
                      "waiting banner should yield to an actionable ask card")
        setFixtureState(["uiPrompt": NSNull(), "ask": []])
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "session.waiting").exists },
                      "waiting banner should clear when ui_prompt_end arrives")
    }

    /// Adaptive layout + accessibility polish: size-class/rotation layout probe, 44pt
    /// touch targets, VoiceOver labels/custom actions, contrast token ratios, haptic
    /// feedback probe and landscape compact-height composer sizing.
    func testNativeE2EAdaptiveA11y() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("adaptive probe test drives the simulator fixture control plane")
        }
        resetFixture()
        setFixtureState([
            "approval": [
                "command": "ls -la /tmp/e2e",
                "reason": "a11y check",
            ],
        ])

        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_A11Y_PROBE"] = "1"
        app.launchArguments += [
            "-AppleLanguages", "(en)",
            "-AppleLocale", "en_US",
        ]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let layout = waitForElement(app, "debug.layout", timeout: 20)
        XCTAssertTrue(layout.label.contains("orientation=portrait"), "layout probe: \(layout.label)")
        XCTAssertTrue(layout.label.contains(isPad ? "h=regular" : "h=compact"),
                      "horizontal size class probe: \(layout.label)")
        XCTAssertTrue(layout.label.contains("editorMax=120"), "portrait editor cap: \(layout.label)")
        let portraitContent = parseProbeValue(layout.label, key: "content")
        XCTAssertGreaterThan(portraitContent, 200, "content width probe: \(layout.label)")
        XCTAssertLessThanOrEqual(portraitContent, 820, "portrait content width must be capped")
        XCTAssertEqual(descendant(app, "debug.reduceMotion").label, "0")

        // Font scale defaults to 1.0 and every semantic contrast token clears WCAG AA
        // (4.5:1) against both grouped background and card surface in light and dark.
        XCTAssertEqual(descendant(app, "a11y.font.scale").label, "1.00")
        XCTAssertEqual(descendant(app, "a11y.font.body").label, "15.00")
        XCTAssertEqual(descendant(app, "a11y.bg.light").label, "FFFFFF", "light background should match web phone #fff")
        XCTAssertEqual(descendant(app, "a11y.bg.dark").label, "161616", "dark background must be neutral charcoal #161616, not pure black")
        XCTAssertEqual(descendant(app, "a11y.bg.surfaceLight").label, "F2F2F7")
        XCTAssertEqual(descendant(app, "a11y.bg.surfaceDark").label, "242424")
        XCTAssertEqual(descendant(app, "a11y.bg.elevatedLight").label, "ECECF0")
        XCTAssertEqual(descendant(app, "a11y.bg.elevatedDark").label, "1E1E1E")
        for token in ["primary", "secondary", "accent", "success", "warning", "danger", "info"] {
            for scheme in ["light", "dark"] {
                let label = descendant(app, "a11y.contrast.\(token).\(scheme)").label
                let ratio = Double(label) ?? 0
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "contrast \(token).\(scheme) = \(label)")
            }
        }
        for token in ["accent", "success", "warning", "danger"] {
            for scheme in ["light", "dark"] {
                let label = descendant(app, "a11y.button.\(token).\(scheme)").label
                let ratio = Double(label) ?? 0
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "button contrast \(token).\(scheme) = \(label)")
            }
        }
        // Code syntax palette clears 7:1 on the code inset in both modes (headroom for
        // anti-aliased small monospaced glyphs).
        for scheme in ["light", "dark"] {
            let label = descendant(app, "code.contrast.\(scheme)").label
            let ratio = Double(label) ?? 0
            XCTAssertGreaterThanOrEqual(ratio, 7.0, "code syntax contrast \(scheme) = \(label)")
        }

        // VoiceOver labels and 44pt minimum touch targets on primary controls.
        let send = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertEqual(send.label, "Send")
        XCTAssertGreaterThanOrEqual(send.frame.width, 44)
        XCTAssertGreaterThanOrEqual(send.frame.height, 44)
        let attach = waitForElement(app, "composer.attach", timeout: 10)
        XCTAssertEqual(attach.label, "Attach")
        XCTAssertGreaterThanOrEqual(attach.frame.width, 44)
        XCTAssertGreaterThanOrEqual(attach.frame.height, 44)
        XCTAssertFalse(descendant(app, "msg.share.m2").exists, "message share button must be removed")
        let queueButton = waitForElement(app, "session.queue", timeout: 10)
        XCTAssertTrue(queueButton.label.hasPrefix("Queue"), "queue label: \(queueButton.label)")
        let approvalCard = reveal(app, "card.approval", timeout: 20)
        XCTAssertTrue(approvalCard.label.lowercased().contains("approval"),
                      "approval card label: \(approvalCard.label)")
        let approve = reveal(app, "approval.approve", timeout: 10)
        // XCUITest reports sub-pixel frames (43.999999999999886 for an exact 44pt target).
        XCTAssertGreaterThanOrEqual(approve.frame.height, 44 - 0.01)

        // Haptic feedback: send success + approve both reach the haptic probe.
        let editor = waitForElement(app, "composer.editor", timeout: 10)
        tap(editor, in: app)
        editor.typeText("a11y-haptic")
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled }, "send never enabled")
        tap(send, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "debug.haptic").label == "send" },
                      "send haptic probe: \(descendant(app, "debug.haptic").label)")
        XCTAssertTrue(waitUntil(timeout: 10) { approve.isHittable }, "approve not hittable")
        tap(approve, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "debug.haptic").label == "approval.approve"
        }, "approve haptic probe: \(descendant(app, "debug.haptic").label)")
        XCTAssertNotNil(waitForAction(timeout: 10) { $0["action"] as? String == "approve" },
                        "approve action missing")

        // Landscape rotation: compact height shrinks the composer editor cap, the
        // reading column stays capped and the send control remains hittable.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(waitUntil(timeout: 15) { layout.label.contains("orientation=landscape") },
                      "landscape probe: \(layout.label)")
        let landscapeContent = parseProbeValue(layout.label, key: "content")
        XCTAssertLessThanOrEqual(landscapeContent, isPad ? 820 : 640,
                                 "landscape content width: \(layout.label)")
        XCTAssertTrue(layout.label.contains(isPad ? "editorMax=120" : "editorMax=72"),
                      "landscape editor cap: \(layout.label)")
        XCTAssertTrue(waitForElement(app, "composer.send", timeout: 10).isHittable,
                      "send button hidden after rotation")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(waitUntil(timeout: 15) { layout.label.contains("orientation=portrait") },
                      "portrait probe: \(layout.label)")
        resetFixture()
    }

    /// Dynamic Type boundary + Reduce Motion: system text size is respected but
    /// clamped (effective scale <= 1.8, body <= 34pt, code <= 20pt), and the forced
    /// Reduce Motion mode freezes the workflow dot matrix while keeping its label.
    func testNativeE2EDynamicTypeAndMotion() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let probeEnvironment: [String: String] = [
            "PI_E2E_BASE_URL": Fixture.baseURL,
            "PI_E2E_TOKEN": Fixture.token,
            "PI_E2E_DEEPLINK": "piapp://session/\(Fixture.sessionId)",
            "PI_E2E_A11Y_PROBE": "1",
        ]
        func launch(_ extraEnvironment: [String: String] = [:]) -> XCUIApplication {
            let app = XCUIApplication()
            for (key, value) in probeEnvironment { app.launchEnvironment[key] = value }
            for (key, value) in extraEnvironment { app.launchEnvironment[key] = value }
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
            return app
        }

        // Standard text size: 1.0 app scale, 15pt body, 12.5pt code.
        var app = launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertEqual(descendant(app, "a11y.font.category").label, "large")
        XCTAssertEqual(descendant(app, "a11y.font.scale").label, "1.00")
        XCTAssertEqual(descendant(app, "a11y.font.body").label, "15.00")
        XCTAssertEqual(descendant(app, "a11y.bg.light").label, "FFFFFF", "light background should match web phone #fff")
        XCTAssertEqual(descendant(app, "a11y.bg.dark").label, "161616", "dark background must be neutral charcoal #161616, not pure black")
        XCTAssertEqual(descendant(app, "a11y.bg.surfaceLight").label, "F2F2F7")
        XCTAssertEqual(descendant(app, "a11y.bg.surfaceDark").label, "242424")
        XCTAssertEqual(descendant(app, "a11y.bg.elevatedLight").label, "ECECF0")
        XCTAssertEqual(descendant(app, "a11y.bg.elevatedDark").label, "1E1E1E")
        XCTAssertEqual(descendant(app, "a11y.font.code").label, "12.50")
        app.terminate()

        // Accessibility text size is bounded (Dynamic Type boundary): the system's
        // largest category is clamped to `.accessibility3` and the effective scale to
        // <= 1.8 (body <= 34pt, code <= 20pt).
        app = launch(["PI_E2E_DYNAMIC_TYPE": "accessibility5"])
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertEqual(descendant(app, "a11y.font.category").label, "accessibility3",
                       "category must be clamped to the boundary")
        let scale = Double(descendant(app, "a11y.font.scale").label) ?? 0
        let body = Double(descendant(app, "a11y.font.body").label) ?? 0
        let code = Double(descendant(app, "a11y.font.code").label) ?? 0
        XCTAssertGreaterThan(scale, 1.0, "accessibility text size must scale up: \(scale)")
        XCTAssertLessThanOrEqual(scale, 1.8, "effective scale must be clamped: \(scale)")
        XCTAssertLessThanOrEqual(body, 34, "body size must be clamped: \(body)")
        XCTAssertLessThanOrEqual(code, 20, "code size must be clamped: \(code)")
        XCTAssertGreaterThanOrEqual(body, 15 * scale - 0.1, "body must follow effective scale")
        app.terminate()

        // Reduce Motion override: probe reports 1 and the running mark stays static/accessible.
        if !isDeviceFixtureMode { resetFixture() }
        app = XCUIApplication()
        for (key, value) in probeEnvironment { app.launchEnvironment[key] = value }
        app.launchEnvironment["PI_E2E_REDUCE_MOTION"] = "1"
        app.launchEnvironment["PI_E2E_WORKFLOWS_JSON"] = Fixture.workflowCardsJSON
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertEqual(descendant(app, "debug.reduceMotion").label, "1")
        let headMark = reveal(app, "workflow.0.head.mark.dots", timeout: 20)
        XCTAssertEqual(headMark.label, "Running")
        app.terminate()
        if !isDeviceFixtureMode { resetFixture() }
    }

    /// 140-message fixture: initial page loads 100 messages, then scrolling to the top
    /// auto-loads the remaining older history without tapping any button.
    func testNativeE2EAutoLoadsOlderHistoryAtTop() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("heavy top-scroll paging test runs on the simulator fixture")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.historySessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        waitForText(app, containing: "history reply 070", timeout: 30)
        let oldest = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "history message 001")
        ).firstMatch
        XCTAssertFalse(oldest.exists, "oldest history should not be in the first 100 messages")
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, !oldest.exists {
            scroll.swipeDown()
            Thread.sleep(forTimeInterval: 0.15)
        }
        XCTAssertTrue(oldest.exists, "scrolling to the top should auto-load older history")
    }

    /// Hiding the native navigation bar must not lose the iOS interactive edge-swipe
    /// back gesture on session and project-session pages.
    func testNativeE2ESwipeBackEdgeGesture() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        edgeSwipeBack(in: app)
        XCTAssertTrue(waitForElement(app, "home.settings", timeout: 15).exists,
                      "edge swipe from session should return to Home")

        openProjects(app)
        let projectRow = waitForElement(app, "project.demo", timeout: 15)
        tap(projectRow, in: app)
        XCTAssertTrue(waitForElement(app, "project.newSession", timeout: 15).exists)
        edgeSwipeBack(in: app)
        XCTAssertTrue(waitForElement(app, "projects.back", timeout: 15).exists,
                      "edge swipe from project sessions should return to Projects")
        edgeSwipeBack(in: app)
        XCTAssertTrue(waitForElement(app, "home.settings", timeout: 15).exists,
                      "edge swipe from Projects should return to Home")
    }

    private func edgeSwipeBack(in app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// Model name in the bottom bar opens a picker; choosing another model switches via
    /// the bridge `/model <provider/id>` command and updates the status button.
    func testNativeE2EModelPicker() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let modelButton = waitForElement(app, "session.model", timeout: 20)
        XCTAssertTrue(modelButton.exists, "model name in the bottom bar should be tappable")
        tap(modelButton, in: app)
        let option = waitForElement(app, "model.option.fixture/other-model", timeout: 15)
        XCTAssertTrue(option.exists, "model picker should list switchable models")
        tap(option, in: app)
        XCTAssertTrue(waitUntil(timeout: 12) {
            descendant(app, "session.model").label.contains("other-model")
        }, "model button should show the switched model: \(descendant(app, "session.model").label)")
    }

    func testNativeE2ESessionRunningBadge() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("running badge drives the simulator fixture control plane")
        }
        resetFixture()
        setFixtureState(["idle": false])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        openProjects(app)
        let projectRow = descendant(app, "project.demo")
        XCTAssertTrue(waitUntil(timeout: 30) { projectRow.exists }, "projects should list the demo project")
        tap(projectRow, in: app)
        let badge = waitForElement(app, "session.running.\(Fixture.sessionId)", timeout: 20)
        XCTAssertTrue(badge.exists, "busy session row should show the animated running badge")
        XCTAssertTrue(badge.label.contains("Running"),
                      "running badge label should name the state: \(badge.label)")
    }

    func testNativeE2ERenameSession() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        let renameButton = waitForElement(app, "session.rename", timeout: 20)
        XCTAssertTrue(renameButton.exists, "rename toolbar button missing")
        tap(renameButton, in: app)
        let input = waitForElement(app, "session.rename.input", timeout: 15)
        XCTAssertTrue(input.exists, "rename input missing")
        let existing = (input.value as? String) ?? ""
        tap(input, in: app)
        if !existing.isEmpty {
            input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        input.typeText("E2E Title")
        tap(waitForElement(app, "session.rename.save", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "session.rename.input").exists },
                      "rename sheet should dismiss after saving")

        // back to the session list: the row picks up the custom title from the server
        tap(waitForElement(app, "session.back", timeout: 10), in: app)
        if revealProjectsEntry(app, timeout: 8).exists {
            openProjects(app)
            let projectRow = waitForElement(app, "project.demo", timeout: 10)
            if projectRow.exists { tap(projectRow, in: app) }
        }
        var rowLabel = ""
        XCTAssertTrue(waitUntil(timeout: 15) {
            let row = descendant(app, "session.\(Fixture.sessionId)")
            if !row.exists { return false }
            rowLabel = row.label
            return rowLabel.contains("E2E Title")
        }, "session row should show the renamed title: \(rowLabel)")
    }

    func testNativeE2ESwipeRenameAndPin() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("swipe rename/pin drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_RESET_WORKBENCH_FOCUS"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Swipe a Recent row to pin it as current focus, then swipe the focus card to unpin.
        let recentID = "home.recent.\(Fixture.sessionId2)"
        let recentRow = waitForElement(app, recentID, timeout: 30)
        recentRow.swipeLeft()
        let pin = app.buttons["Pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "swipe Pin action missing")
        tap(pin, in: app)
        XCTAssertTrue(waitUntil(timeout: 15) {
            let focus = descendant(app, "home.focus")
            return focus.exists && focus.label.contains("Second Demo Session")
        }, "pinned recent session should become the focus hero")
        XCTAssertFalse(descendant(app, recentID).exists,
                       "pinned focus should move out of Recent")

        let focus = descendant(app, "home.focus")
        focus.swipeLeft()
        let unpin = app.buttons["Unpin"]
        XCTAssertTrue(unpin.waitForExistence(timeout: 10), "swipe Unpin action missing")
        tap(unpin, in: app)
        XCTAssertTrue(waitUntil(timeout: 15) {
            let card = descendant(app, "home.focus")
            return card.exists && card.label.contains("Native E2E Session")
        }, "unpin should restore auto focus")

        // Swipe a waiting session in Needs you to rename it via the native pi title API.
        setFixtureState([
            "uiPrompt": ["active": true, "kind": "custom", "title": "Pick one",
                         "at": 1700000000000],
        ])
        let attentionID = "home.attention.\(Fixture.sessionId)"
        let attentionRow = reveal(app, attentionID, timeout: 15)
        scrollIntoView(attentionRow, in: app)
        attentionRow.swipeLeft()
        let rename = app.buttons["Rename"]
        XCTAssertTrue(rename.waitForExistence(timeout: 10), "swipe Rename action missing")
        tap(rename, in: app)
        let input = waitForElement(app, "session.rename.input", timeout: 15)
        let existing = (input.value as? String) ?? ""
        tap(input, in: app)
        if !existing.isEmpty {
            input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        input.typeText("Swipe Renamed")
        tap(waitForElement(app, "session.rename.save", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "session.rename.input").exists },
                      "swipe rename sheet should dismiss")
        XCTAssertTrue(waitUntil(timeout: 15) {
            let row = descendant(app, attentionID)
            return row.exists && row.label.contains("Swipe Renamed")
        }, "attention row should show the title saved from swipe rename")

        // Project session list exposes the same swipe actions.
        openProjects(app)
        tap(waitForElement(app, "project.demo", timeout: 15), in: app)
        let projectRowID = "session.\(Fixture.sessionId)"
        let projectRow = waitForElement(app, projectRowID, timeout: 15)
        projectRow.swipeLeft()
        let projectRename = app.buttons["Rename"]
        XCTAssertTrue(projectRename.waitForExistence(timeout: 10),
                      "project session swipe Rename action missing")
        tap(projectRename, in: app)
        XCTAssertTrue(waitForElement(app, "session.rename.input", timeout: 15).exists,
                      "project swipe rename sheet missing")
        tap(waitForElement(app, "session.rename.cancel", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "session.rename.input").exists },
                      "cancel should dismiss project rename sheet")
    }

    func testNativeE2EModelPickerLoadsMore() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        tap(waitForElement(app, "session.model", timeout: 20), in: app)
        XCTAssertTrue(waitForElement(app, "model.search", timeout: 15).exists,
                      "model picker should expose a search field")
        XCTAssertTrue(waitForElement(app, "model.option.fixture/model", timeout: 15).exists)
        let lastOption = descendant(app, "model.option.fixture/model-25")
        let deadline = Date().addingTimeInterval(25)
        while !lastOption.exists && Date() < deadline {
            let loadMore = descendant(app, "model.loadMore")
            if loadMore.exists {
                tap(loadMore, in: app)
            } else {
                app.swipeUp()
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTAssertTrue(lastOption.exists, "scrolling/paging should append remaining models")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "model.loadMore").exists },
                      "load more should disappear once the last page is loaded")

        // The search field filters through `/suggest?q=/model <query>` (works even for
        // older bridges that do not support offset paging).
        let search = waitForElement(app, "model.search", timeout: 10)
        tap(search, in: app)
        search.typeText("model-25")
        XCTAssertTrue(waitUntil(timeout: 15) {
            !descendant(app, "model.loadMore").exists
                && descendant(app, "model.option.fixture/model-25").exists
                && !descendant(app, "model.option.fixture/model").exists
        }, "model search should filter the list down to the matching model")
    }

    /// Empty and error states: Home search no-match renders the accessible empty state;
    /// a dead session deep link renders the error state with a 44pt retry control.
    func testNativeE2EEmptyAndErrorStates() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("state probe test drives the simulator fixture control plane")
        }
        resetFixture()
        var app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_A11Y_PROBE"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "home.settings", timeout: 30).exists)
        let searchButton = waitForElement(app, "home.searchButton", timeout: 15)
        XCTAssertTrue(searchButton.exists, "home search button missing")
        tap(searchButton, in: app)
        let search = waitForElement(app, "home.search", timeout: 10)
        XCTAssertTrue(search.exists, "home search field missing")
        tap(search, in: app)
        search.typeText("zzzz-no-such-project")
        let emptyState = waitForElement(app, "home.search.empty", timeout: 15)
        XCTAssertTrue(emptyState.exists, "search empty state missing")
        XCTAssertTrue(emptyState.label.contains("No matching"),
                      "search empty state label: \(emptyState.label)")
        app.terminate()

        app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/00000000-0000-7000-8000-00000000dead"
        app.launchEnvironment["PI_E2E_A11Y_PROBE"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let errorState = waitForElement(app, "state.error", timeout: 30)
        XCTAssertTrue(errorState.exists, "error state missing")
        let retry = waitForElement(app, "state.retry", timeout: 10)
        XCTAssertGreaterThanOrEqual(retry.frame.height, 44, "retry touch target")
        app.terminate()
        resetFixture()
    }

    private func parseProbeValue(_ label: String, key: String) -> Int {
        for part in label.split(separator: ";") {
            let pieces = part.split(separator: "=", maxSplits: 1)
            if pieces.count == 2, pieces[0] == Substring(key) {
                return Int(pieces[1]) ?? 0
            }
        }
        return 0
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

        XCTAssertFalse(descendant(app, "temp.session.\(Fixture.tempSessionId)").exists,
                       "temporary sessions must not be listed on device")
        openProjects(app)
        let projectRow = waitForElement(app, "project.demo", timeout: 30)
        tap(projectRow, in: app)
        let newSessionButton = waitForElement(app, "project.newSession", timeout: 20)
        XCTAssertTrue(newSessionButton.exists)
        let sessionRow = waitForElement(app, "session.\(Fixture.sessionId)", timeout: 20)
        tap(sessionRow, in: app)

        waitForText(app, containing: "HelloNativeE2E", timeout: 30)
        XCTAssertTrue(waitForElement(app, "session.share", timeout: 10).exists,
                      "share link button is missing")
        XCTAssertFalse(descendant(app, "msg.share.m2").exists,
                       "per-message share button must be removed")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "fixture thinking")).firstMatch.exists,
                       "detailed thinking blocks must be hidden")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "tool output")).firstMatch.exists,
                       "tool result content must be hidden")
        XCTAssertTrue(descendant(app, "assistant.header.m2").exists, "visible assistant header missing")
        XCTAssertTrue(descendant(app, "user.header.m1").exists, "user role header missing")
        XCTAssertTrue(waitForElement(app, "session.bottomBar", timeout: 10).exists,
                      "bottom action/status bar missing")
        XCTAssertFalse(descendant(app, "action.stop").exists, "stop must be merged into the composer send button")
        XCTAssertTrue(descendant(app, "action.continue").exists, "bottom action button missing")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "sending will queue")).firstMatch.exists,
                       "redundant busy hint above composer must be removed")

        // Approval card was seeded by the fixture; approving must clear it via SSE.
        let approveButton = waitForElement(app, "approval.approve", timeout: 20)
        scrollIntoView(approveButton, in: app)
        tap(approveButton, in: app)
        if !waitUntil(timeout: 6) { !app.buttons["approval.approve"].exists },
           app.buttons["approval.approve"].exists {
            // A transient system notification banner can swallow the first tap on a
            // physical device; retry once before failing.
            tap(app.buttons["approval.approve"], in: app)
        }
        XCTAssertTrue(
            waitUntil(timeout: 15) { !app.buttons["approval.approve"].exists },
            "approval card did not disappear after approve"
        )

        // Ask card: select option 0.0, submit; fixture clears ask state.
        let option = waitForElement(app, "ask.option.0.0", timeout: 20)
        scrollIntoView(option, in: app)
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
            if descendant(app, "home.projects").exists || descendant(app, "home.settings").exists {
                return
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    // MARK: - UI helpers

    private func revealElement(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists { return true }
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists { scrollView.swipeUp() }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return element.exists
    }

    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        let screen = app.frame
        let topSafe: CGFloat = 140
        let bottomSafe: CGFloat = 190
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<6 {
            let frame = element.frame
            if frame.minY >= topSafe && frame.maxY <= screen.maxY - bottomSafe { return }
            if !scroll.exists { return }
            if frame.minY > screen.maxY - bottomSafe {
                scroll.swipeUp()
            } else if frame.maxY < topSafe {
                scroll.swipeDown()
            } else {
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    private func scrollTranscriptToBottom(_ app: XCUIApplication) {
        let jump = descendant(app, "transcript.jumpBottom")
        if jump.waitForExistence(timeout: 2) {
            tap(jump, in: app)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func revealStaticText(_ app: XCUIApplication, label: String, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "label == %@", label)
        let element = app.staticTexts.matching(predicate).firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists { return true }
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists { scrollView.swipeUp() }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return element.exists
    }

    /// Composer drafts are persisted per session (UserDefaults) and survive a full app
    /// relaunch; sending clears the stored draft.
    func testNativeE2EComposerDraftSurvivesRelaunch() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let draft = "DraftPersistE2E"
        func launch() -> XCUIApplication {
            let app = XCUIApplication()
            app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
            app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
            app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
            app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            app.launch()
            if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
            return app
        }
        var app = launch()
        let editor = waitForElement(app, "composer.editor", timeout: 30)
        XCTAssertTrue(editor.exists, "composer editor missing")
        tap(editor, in: app)
        editor.typeText(draft)
        // Draft save is debounced (300 ms); let it flush before killing the app.
        Thread.sleep(forTimeInterval: 0.8)
        app.terminate()
        app = launch()
        let restored = waitForElement(app, "composer.editor", timeout: 30)
        XCTAssertTrue(waitUntil(timeout: 10) {
            let value = (restored.value as? String) ?? ""
            return value.contains(draft)
        }, "draft should be restored after relaunch, got: \(String(describing: restored.value))")
        // Finish the restored draft with a real send so the stored draft is cleared; a
        // left-over draft would be restored into every later test that opens this
        // fixture session and break their composer assertions.
        let send = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled }, "composer.send disabled after draft restore")
        tap(send, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) {
            let value = (descendant(app, "composer.editor").value as? String) ?? ""
            return !value.contains(draft)
        }, "sending the restored draft should clear the composer")
    }

    func testNativeE2EMultiImageSend() throws {
        if isDeviceFixtureMode { throw XCTSkip("multi-image seeding drives the simulator fixture") }
        resetFixture()
        let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_ATTACH_IMAGES"] = "\(tinyPNG),\(tinyPNG)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertTrue(reveal(app, "composer.image.tile.0", timeout: 15).exists,
                      "first seeded attachment missing")
        XCTAssertTrue(reveal(app, "composer.image.tile.1", timeout: 10).exists,
                      "second seeded attachment missing")
        let send = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled }, "send should enable with images")
        tap(send, in: app)
        let action = waitForAction(timeout: 15) { item in
            guard item["action"] as? String == "say" else { return false }
            let fields = item["fields"] as? [String: Any]
            let images = fields?["image"] as? [String]
            return images?.count == 2
        }
        XCTAssertNotNil(action, "multi-image send should forward two image fields to the bridge")
        XCTAssertTrue(waitUntil(timeout: 10) {
            !descendant(app, "composer.image.tile.0").exists
                && !descendant(app, "composer.image.tile.1").exists
        }, "attachments should clear after a successful send")
    }

    func testNativeE2EComposerDraftSurvivesPageExit() throws {
        if isDeviceFixtureMode { throw XCTSkip("composer draft page-exit probe drives the simulator fixture") }
        resetFixture()
        let draft = "DraftPageExitE2E"
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_RESET_WORKBENCH_FOCUS"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let editor = waitForElement(app, "composer.editor", timeout: 30)
        XCTAssertTrue(editor.exists, "composer editor missing")
        tap(editor, in: app)
        editor.typeText(draft)
        // Leave the page immediately (before the 300ms debounce) and re-enter it.
        tap(waitForElement(app, "session.back", timeout: 10), in: app)
        let focus = waitForElement(app, "home.focus", timeout: 20)
        XCTAssertTrue(focus.exists, "workbench focus card missing after leaving session")
        tap(focus, in: app)
        let restored = waitForElement(app, "composer.editor", timeout: 20)
        XCTAssertTrue(waitUntil(timeout: 10) {
            (((restored.value as? String) ?? "").contains(draft))
        }, "draft should survive leaving and re-entering the session; got: \(String(describing: restored.value))")
        let send = waitForElement(app, "composer.send", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled })
        tap(send, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) {
            !(((descendant(app, "composer.editor").value as? String) ?? "").contains(draft))
        }, "sending restored draft should clear composer")
    }

    /// Project file browser: the session header file button lists the working directory,
    /// directories push a level and files open their content.
    func testNativeE2EFileBrowser() throws {
        if !isDeviceFixtureMode { resetFixture() }
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        if isDeviceFixtureMode { allowLocalNetworkIfNeeded(app) }
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        tap(waitForElement(app, "session.files", timeout: 15), in: app)
        XCTAssertTrue(waitForElement(app, "files.list", timeout: 15).exists, "file browser list missing")
        let readme = waitForElement(app, "files.entry.README.md", timeout: 15)
        XCTAssertTrue(readme.exists, "README.md should be listed in the project root")
        tap(readme, in: app)
        XCTAssertTrue(waitForElement(app, "file.text", timeout: 15).exists, "file content missing")
        tap(waitForElement(app, "file.done", timeout: 10), in: app)
        let src = waitForElement(app, "files.entry.src", timeout: 15)
        tap(src, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "files.entry.src/main.py").exists },
                      "subdirectory entries missing")
        tap(descendant(app, "files.entry.src/main.py"), in: app)
        XCTAssertTrue(waitForElement(app, "file.text", timeout: 15).exists, "python file content missing")
        tap(waitForElement(app, "file.done", timeout: 10), in: app)
        // In a subdirectory the header back pops one level instead of exiting the browser.
        tap(waitForElement(app, "files.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "files.entry.README.md", timeout: 15).exists,
                      "files.back should return from src/ to the project root")
        tap(waitForElement(app, "files.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 15).exists,
                      "files.back at root should return to the session")
    }

    /// A long single turn can fill the 100-message tail page with hidden tool/thinking
    /// rows. The viewer must auto-load older pages until a visible message is present
    /// instead of showing the "no messages yet" empty state.
    func testNativeE2EHiddenToolTailBackfillsVisibleHistory() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("hidden-tail backfill probe drives the simulator fixture control plane")
        }
        resetFixture()
        var rows: [[String: Any]] = [[
            "type": "message",
            "id": "hidden-root-user",
            "timestamp": 1_700_000_000_000,
            "message": ["role": "user", "content": [["type": "text", "text": "root visible prompt"]]],
        ]]
        for index in 0..<110 {
            rows.append([
                "type": "message",
                "id": "hidden-\(index)",
                "timestamp": 1_700_000_001_000 + index,
                "message": ["role": "assistant", "content": [["type": "thinking", "thinking": "hidden"]]],
            ])
        }
        setFixtureState(["replaceRows": rows, "idle": false])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        waitForText(app, containing: "root visible prompt", timeout: 30)
        XCTAssertFalse(descendant(app, "state.empty").exists,
                       "hidden-only tail must backfill visible history, not show empty state")
        XCTAssertTrue(descendant(app, "user.header.hidden-root-user").exists,
                      "backfilled user turn should be visible with its role header")
        XCTAssertTrue(descendant(app, "agent.working").exists,
                      "busy hidden-only turn should show the working agent row")
    }

    func testNativeE2EUiDialogAnswer() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("uiDialog answer drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        setFixtureState(["uiDialog": [
            "id": "uid-e2e-1", "kind": "confirm", "title": "Send message",
            "message": "Send to peer", "options": [], "placeholder": "",
            "at": 1700000000000, "timeoutMs": 12000,
        ]])
        let card = reveal(app, "card.uiDialog", timeout: 20)
        XCTAssertTrue(card.exists, "uiDialog card missing")
        let confirm = reveal(app, "uidialog.confirm", timeout: 10)
        XCTAssertTrue(confirm.exists, "uiDialog confirm button missing")
        XCTAssertFalse(descendant(app, "session.waiting").exists,
                       "answerable dialog should not also show the desktop-only banner")
        tap(confirm, in: app)
        let action = waitForAction(timeout: 10) { ($0["action"] as? String) == "uianswer" }
        XCTAssertNotNil(action, "confirm should post actions/uianswer")
        let fields = action?["fields"] as? [String: Any]
        XCTAssertEqual(fields?["id"] as? String, "uid-e2e-1")
        XCTAssertEqual(fields?["cancel"] as? String, "0")
        XCTAssertEqual(fields?["value"] as? String, "1")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "card.uiDialog").exists },
                      "answered dialog card should disappear")
    }

    func testNativeE2EWorkbench() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("workbench attention probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_RESET_WORKBENCH_FOCUS"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        // Workbench shows current focus and the all-projects entry without listing
        // project directories directly on Home.
        let focus = waitForElement(app, "home.focus", timeout: 30)
        XCTAssertTrue(focus.exists, "workbench focus card missing")
        XCTAssertTrue(focus.label.contains("Native E2E Session"),
                      "auto focus should pick the newest live session: \(focus.label)")
        let projectsEntry = revealProjectsEntry(app, timeout: 15)
        XCTAssertTrue(projectsEntry.exists, "workbench all-projects entry missing")
        XCTAssertFalse(descendant(app, "project.demo").exists,
                       "project rows must live on the secondary Projects page")

        // Manual focus pin overrides auto focus; choosing Auto restores auto focus.
        tap(waitForElement(app, "home.focus.switch", timeout: 10), in: app)
        let pickerDone = waitForElement(app, "focus.done", timeout: 10)
        XCTAssertTrue(pickerDone.exists, "focus picker sheet missing")
        let otherFocus = waitForElement(app, "home.focus.option.\(Fixture.sessionId2)", timeout: 10)
        XCTAssertTrue(otherFocus.exists, "recent session missing from focus picker")
        tap(otherFocus, in: app)
        XCTAssertTrue(waitUntil(timeout: 15) {
            let card = descendant(app, "home.focus")
            return card.exists && card.label.contains("Second Demo Session")
        }, "pinned focus should pin the selected session")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "focus.done").exists },
                      "focus picker should dismiss after selecting a pinned focus")
        tap(waitForElement(app, "home.focus.switch", timeout: 10), in: app)
        tap(waitForElement(app, "home.focus.option.auto", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) {
            let card = descendant(app, "home.focus")
            return card.exists && card.label.contains("Native E2E Session")
        }, "auto focus should restore after clearing the pin")
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "focus.done").exists },
                      "focus picker should dismiss after selecting auto focus")

        tap(revealProjectsEntry(app, timeout: 15), in: app)
        XCTAssertTrue(waitForElement(app, "projects.back", timeout: 15).exists)
        XCTAssertTrue(waitForElement(app, "project.demo", timeout: 20).exists)
        tap(waitForElement(app, "projects.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "home.focus", timeout: 15).exists)

        // Returning from Projects keeps the scrolled offset; bring the list back to the
        // top so the focus/exception sections above the fold are fully exposed.
        let homeList = app.collectionViews.firstMatch
        if homeList.exists {
            homeList.swipeDown()
            homeList.swipeDown()
        }

        // Home renders no business-line cards and only one quiet bottom entry (no
        // duplicate aggregate row in Needs you).
        XCTAssertFalse(descendant(app, "home.portfolio.demo-line").exists)
        XCTAssertFalse(descendant(app, "home.portfolio.alpha-line").exists)
        XCTAssertFalse(descendant(app, "home.workLedgerAttention").exists,
                       "business lines must appear only once on Home")
        let ledgerEntry = revealPortfolioEntry(app, timeout: 15)
        XCTAssertTrue(ledgerEntry.exists && ledgerEntry.isHittable,
                      "quiet business-lines entry missing on workbench home")
        tap(ledgerEntry, in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists)
        let alphaRow = waitForElement(app, "portfolioList.line.alpha-line", timeout: 15)
        XCTAssertTrue(alphaRow.exists, "needs-action filter should show alpha-line")
        XCTAssertFalse(descendant(app, "portfolioList.line.demo-line").exists,
                       "healthy demo-line is hidden under the needs-action default filter")
        tap(waitForElement(app, "workLedger.filter.all", timeout: 10), in: app)
        let demoLine = waitForElement(app, "portfolioList.line.demo-line", timeout: 15)
        XCTAssertTrue(demoLine.exists, "all filter should show demo-line")
        XCTAssertTrue(demoLine.label.contains("完成第二租户上线"), demoLine.label)
        XCTAssertTrue(demoLine.label.contains("Tenant rollout in progress"),
                      "business line row should show supervisor progress: \(demoLine.label)")
        XCTAssertTrue(demoLine.label.lowercased().contains("fixture risk"),
                      "business line row should show supervisor risk: \(demoLine.label)")
        tap(waitForElement(app, "workLedger.filter.blocked", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.line.alpha-line", timeout: 10).exists)
        XCTAssertFalse(descendant(app, "portfolioList.line.demo-line").exists,
                       "blocked filter should only show lines with a blocker")
        tap(waitForElement(app, "workLedger.filter.all", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.line.demo-line", timeout: 10).exists)

        // Supervisor brief entry inside the ledger; opening marks it read.
        let briefEntry = waitForElement(app, "workLedger.briefEntry", timeout: 10)
        XCTAssertTrue(briefEntry.exists, "supervisor brief entry missing")
        XCTAssertTrue(briefEntry.label.lowercased().contains("unread"),
                      "fixture brief should be unread: \(briefEntry.label)")
        tap(briefEntry, in: app)
        XCTAssertTrue(waitForElement(app, "supervisor.back", timeout: 15).exists)
        XCTAssertTrue(waitForElement(app, "supervisor.project.demo-line", timeout: 10).exists)
        XCTAssertTrue(reveal(app, "supervisor.suggestion.s1", timeout: 10).exists)
        tap(waitForElement(app, "supervisor.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists)
        XCTAssertTrue(waitUntil(timeout: 10) {
            !descendant(app, "workLedger.briefEntry").label.lowercased().contains("unread")
        }, "opening the supervisor brief should clear its unread marker")

        // Line detail -> project -> back; ledger edit sheet is available on live data.
        tap(waitForElement(app, "portfolioList.line.demo-line", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "business-line detail should open")
        let briefProgress = waitForElement(app, "portfolio.briefProgress", timeout: 10)
        XCTAssertTrue(briefProgress.exists)
        XCTAssertTrue(briefProgress.label.contains("Tenant rollout in progress"),
                      "line detail should show supervisor progress: \(briefProgress.label)")
        XCTAssertTrue(waitForElement(app, "portfolio.briefRisk", timeout: 10).exists)
        XCTAssertTrue(waitForElement(app, "portfolio.briefNext", timeout: 10).exists)
        XCTAssertTrue(waitForElement(app, "portfolio.session.\(Fixture.sessionId)", timeout: 15).exists,
                      "line detail should fetch project sessions even when workbench has no matching row")
        // Step 2 WP1a goals block: a goal without a value reads "No value"; the manual
        // goal takes a value through its sheet and its badge turns to "Met". The row is
        // a button, so its texts arrive as one comma-separated label.
        XCTAssertTrue(waitForElement(app, "portfolioLine.goals", timeout: 10).exists,
                      "line detail should show the goals block")
        XCTAssertTrue(waitForElement(app, "portfolioLine.goal.tenant-live", timeout: 10).exists,
                      "script goal row missing")
        let signoffsGoal = waitForElement(app, "portfolioLine.goal.signoffs", timeout: 10)
        let before = signoffsGoal.label.components(separatedBy: ", ")
        XCTAssertTrue(before.contains { $0.hasPrefix("— / ≥ 1 ") } && before.contains("No value"),
                      "manual goal should show no value against its threshold: \(signoffsGoal.label)")
        tap(signoffsGoal, in: app)
        let goalInput = waitForElement(app, "goal.edit.current", timeout: 15)
        XCTAssertTrue(goalInput.exists, "goal value sheet missing")
        tap(goalInput, in: app)
        goalInput.typeText("1")
        tap(waitForElement(app, "goal.edit.save", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "goal.edit.current").exists },
                      "goal sheet should dismiss after saving")
        let after = signoffsGoal.label.components(separatedBy: ", ")
        XCTAssertTrue(after.contains { $0.hasPrefix("1 / ≥ 1 ") } && after.contains("Met"),
                      "manual goal should read Met once its value reaches the target: \(signoffsGoal.label)")
        attachScreenshot(app, name: "portfolio-goals-met")
        tap(waitForElement(app, "ledger.edit", timeout: 10), in: app)
        let ledgerInput = waitForElement(app, "ledger.edit.next", timeout: 15)
        XCTAssertTrue(ledgerInput.exists, "ledger edit input missing")
        let existingNext = (ledgerInput.value as? String) ?? ""
        tap(ledgerInput, in: app)
        if !existingNext.isEmpty {
            ledgerInput.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                                        count: existingNext.count))
        }
        ledgerInput.typeText("Edited next step")
        tap(waitForElement(app, "ledger.edit.save", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "ledger.edit.next").exists },
                      "ledger edit sheet should dismiss after saving")
        XCTAssertTrue(waitUntil(timeout: 10) {
            app.staticTexts.matching(NSPredicate(format: "label == %@", "Edited next step")).firstMatch.exists
        }, "edited next step should render on the line detail")
        let lineProject = waitForElement(app, "portfolio.project.demo", timeout: 15)
        XCTAssertTrue(lineProject.exists, "declared project missing from line detail")
        tap(lineProject, in: app)
        XCTAssertTrue(waitForElement(app, "project.back", timeout: 20).exists,
                      "line project should open the project sessions page")
        tap(waitForElement(app, "project.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "back from project should return to the line detail")
        tap(waitForElement(app, "portfolio.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists,
                      "back from line detail should return to the ledger list")
        tap(waitForElement(app, "portfolioList.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "home.focus", timeout: 15).exists)

        // Quiet bottom entry also opens the ledger (all lines available via filter).
        let portfolioEntry = revealPortfolioEntry(app, timeout: 15)
        XCTAssertTrue(waitUntil(timeout: 5) { portfolioEntry.exists && portfolioEntry.isHittable },
                      "quiet business-lines entry missing on workbench home")
        XCTAssertFalse(descendant(app, "home.attention.brief").exists,
                       "brief attention card should clear on home after reading")
        tap(portfolioEntry, in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists)
        XCTAssertTrue(waitForElement(app, "portfolioList.line.alpha-line", timeout: 10).exists)
        tap(waitForElement(app, "portfolioList.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "home.focus", timeout: 15).exists)

        setFixtureState([
            "uiPrompt": ["active": true, "kind": "custom", "title": "Pick one",
                         "at": 1700000000000],
        ])
        let attention = waitForElement(app, "home.attention.\(Fixture.sessionId)", timeout: 15)
        XCTAssertTrue(attention.exists, "waiting session should surface in Needs you")
        if #available(iOS 17.0, *) {
            try auditCurrentScreenAccessibility(app, context: "workbench")
        }
        tap(attention, in: app)
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 20).exists,
                      "tapping an attention item should open the session")
        // The session header can pin this session as the workbench focus.
        tap(waitForElement(app, "session.focus", timeout: 10), in: app)
        tap(waitForElement(app, "session.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "home.focus.switch", timeout: 15).exists,
                      "back from session should return to workbench")
        let pinnedFocus = waitForElement(app, "home.focus", timeout: 15)
        XCTAssertTrue(pinnedFocus.label.contains("Native E2E Session"),
                      "pinned waiting session must become the focus hero: \(pinnedFocus.label)")
        XCTAssertFalse(descendant(app, "home.attention.\(Fixture.sessionId)").exists,
                       "pinned waiting session must not be duplicated in Needs you")
        tap(waitForElement(app, "home.focus.switch", timeout: 10), in: app)
        let pinnedOption = waitForElement(app, "home.focus.option.\(Fixture.sessionId)", timeout: 10)
        XCTAssertTrue(pinnedOption.isSelected,
                      "session.focus should persist the pinned option in the focus picker")
        tap(waitForElement(app, "home.focus.option.auto", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "focus.done").exists },
                      "focus picker should dismiss after resetting to auto focus")
        XCTAssertTrue(waitForElement(app, "home.attention.\(Fixture.sessionId)", timeout: 15).exists,
                      "auto focus should restore the waiting session to Needs you")
    }

    @available(iOS 17.0, *)
    private func auditCurrentScreenAccessibility(
        _ app: XCUIApplication,
        context: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        var enforced: [String] = []
        var ignored: [String] = []
        try app.performAccessibilityAudit(for: Self.enforcedAuditTypes) { issue in
            let element = issue.element
            let frame = element?.frame ?? .zero
            let detail = "\(issue.compactDescription) | id=\(element?.identifier ?? "") | label=\(element?.label ?? "") | frame=\(Int(frame.width))x\(Int(frame.height))"
            let type = issue.auditType
            let isStaticText = element?.elementType == .staticText
            if type.contains(.dynamicType)
                || type.contains(.textClipped)
                || type.contains(.contrast)
                || (type.contains(.hitRegion) && isStaticText) {
                ignored.append(detail)
                return true
            }
            enforced.append(detail)
            return true
        }
        XCTAssertTrue(enforced.isEmpty,
                      "\(context) accessibility audit findings:\n" + enforced.joined(separator: "\n"),
                      file: file, line: line)
    }

    /// Workbench home keeps projects on a secondary page. Navigate there and wait for
    /// the compact header before addressing project rows.
    private func openProjects(_ app: XCUIApplication, timeout: TimeInterval = 30) {
        let entry = revealProjectsEntry(app, timeout: timeout)
        XCTAssertTrue(entry.exists, "home all-projects entry missing")
        tap(entry, in: app)
        XCTAssertTrue(waitForElement(app, "projects.back", timeout: 15).exists,
                      "projects page did not open")
    }

    /// Business-line cards make the workbench list longer than one screen, so the
    /// all-projects entry can sit below the fold (and out of the lazy List's tree).
    /// Scroll the list until it is rendered before addressing it.
    private func revealPortfolioEntry(_ app: XCUIApplication, timeout: TimeInterval = 15) -> XCUIElement {
        let element = descendant(app, "home.portfolioEntry")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable { return element }
            let list = app.collectionViews.firstMatch
            if list.exists { list.swipeUp() } else { app.swipeUp() }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if element.exists { return element }
        return waitForElement(app, "home.portfolioEntry", timeout: 2)
    }

    private func revealProjectsEntry(_ app: XCUIApplication, timeout: TimeInterval = 15) -> XCUIElement {
        let element = descendant(app, "home.projects")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable { return element }
            let list = app.collectionViews.firstMatch
            if list.exists { list.swipeUp() } else { app.swipeUp() }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if element.exists { return element }
        return waitForElement(app, "home.projects", timeout: 2)
    }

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

    private func descendant(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Waits for an element, scrolling the transcript when it sits below the fold.
    private func reveal(
        _ app: XCUIApplication,
        _ identifier: String,
        timeout: TimeInterval,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> XCUIElement {
        let element = descendant(app, identifier)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists { return element }
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists { scrollView.swipeUp() }
            Thread.sleep(forTimeInterval: 0.3)
        }
        if element.exists { return element }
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

    /// Bring an inline link into the comfortable middle of the transcript with slow
    /// coordinate drags (full-speed swipes fling past the target on long sessions).
    private func centerLink(_ link: XCUIElement, in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        guard scroll.exists else { return }
        for _ in 0..<12 {
            let screen = app.frame
            let frame = link.frame
            if frame.midY >= 180 && frame.midY <= screen.maxY - 240 { return }
            let below = frame.midY > screen.maxY - 240
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.65 : 0.35))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below ? 0.35 : 0.65))
            start.press(forDuration: 0.05, thenDragTo: end)
            Thread.sleep(forTimeInterval: 0.35)
        }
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

    /// Refresh is disabled while the previous brief fetch is still finishing; wait
    /// for the button to re-enable instead of tapping a disabled control (race seen
    /// under the full G3 run right after the state view first appeared).
    private func tapSupervisorRefresh(_ app: XCUIApplication) {
        let button = waitForElement(app, "supervisor.refresh", timeout: 10)
        XCTAssertTrue(waitUntil(timeout: 8) { button.exists && button.isEnabled && button.isHittable },
                      "supervisor refresh should become enabled")
        tap(button, in: app)
    }

    /// Wait for a supervisor state view, retrying refresh a few times if a tap landed
    /// while the simulator was busy with the previous transition (seen under full G3).
    /// Waits for a supervisor state element, tapping refresh while waiting. `replant`
    /// re-seeds the fixture once after 3s without the state: the viewer's supervisor
    /// watcher ticks every 30s and, while the supervisor is enabled with a fake session,
    /// rewrites `state.lastError` to `supervisor_unavailable` *before* it looks at
    /// `lastTriggerAt`, so a tick between seeding and the refresh hides the seeded state.
    private func expectSupervisorState(
        _ app: XCUIApplication,
        _ identifier: String,
        timeout: TimeInterval = 15,
        replant: (() -> Void)? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        var tries = 0
        var replanted = false
        while Date() < deadline {
            if descendant(app, identifier).exists { return }
            if !replanted, let replant, Date().timeIntervalSince(start) >= 3 {
                replant()
                replanted = true
                tries = 0
            }
            let button = descendant(app, "supervisor.refresh")
            if tries < 5, button.exists, button.isEnabled, button.isHittable {
                tap(button, in: app)
                tries += 1
            }
            Thread.sleep(forTimeInterval: 0.35)
        }
        if descendant(app, identifier).exists { return }
        XCTFail("Timed out waiting for state \(identifier)\n\(app.debugDescription)", file: file, line: line)
    }

    /// Unread supervisor brief appears as an actionable card in Home "Needs you",
    /// opens the brief (marking it read), and the ledger entry refreshes its brief
    /// state instead of showing "No supervisor brief yet".
    func testNativeE2ESupervisorBriefInNeedsYou() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("supervisor home attention drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_RESET_WORKBENCH_FOCUS"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let briefCard = waitForElement(app, "home.attention.brief", timeout: 20)
        XCTAssertTrue(briefCard.exists, "unread supervisor brief should appear in Needs you")
        XCTAssertTrue(briefCard.label.lowercased().contains("unread"),
                      "brief attention label should mark unread: \(briefCard.label)")
        let headerBrief = waitForElement(app, "home.briefHeader", timeout: 15)
        XCTAssertTrue(headerBrief.exists, "home header should expose the supervisor brief")
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "home.briefHeader").label.lowercased().contains("unread")
        }, "home header brief indicator should show unread: \(descendant(app, "home.briefHeader").label)")
        tap(briefCard, in: app)
        XCTAssertTrue(waitForElement(app, "supervisor.overallGoal", timeout: 15).exists)
        waitForText(app, containing: "Fixture overall goal: ship every demo line", timeout: 10)
        waitForText(app, containing: "Fixture supervisor summary", timeout: 10)
        XCTAssertTrue(waitForElement(app, "supervisor.allProjects", timeout: 15).exists)
        XCTAssertTrue(waitForElement(app, "supervisor.project.demo-line", timeout: 15).exists)
        XCTAssertTrue(waitForElement(app, "supervisor.openLoops.card", timeout: 15).exists)
        waitForText(app, containing: "Fixture open loop", timeout: 10)
        tap(waitForElement(app, "supervisor.back", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "home.focus", timeout: 15).exists)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "home.attention.brief").exists },
                      "brief attention card should clear after reading")
        XCTAssertTrue(waitUntil(timeout: 10) {
            !descendant(app, "home.briefHeader").label.lowercased().contains("unread")
        }, "home header brief indicator should clear unread: \(descendant(app, "home.briefHeader").label)")
        tap(revealPortfolioEntry(app, timeout: 15), in: app)
        let briefEntry = waitForElement(app, "workLedger.briefEntry", timeout: 15)
        XCTAssertTrue(briefEntry.exists)
        XCTAssertFalse(briefEntry.label.lowercased().contains("no supervisor brief yet"),
                       "ledger page must refresh the brief, not show stale empty state: \(briefEntry.label)")
        XCTAssertTrue(briefEntry.label.contains("Fixture overall goal: ship every demo line"),
                      "ledger brief overview should show the overall goal: \(briefEntry.label)")
        tap(waitForElement(app, "workLedger.filter.all", timeout: 10), in: app)
        let structuredLine = waitForElement(app, "portfolioList.line.demo-line", timeout: 15)
        XCTAssertTrue(structuredLine.label.contains("Tenant rollout in progress"),
                      "ledger row should show supervisor progress: \(structuredLine.label)")
        XCTAssertTrue(structuredLine.label.lowercased().contains("live"),
                      "ledger row should show supervisor status: \(structuredLine.label)")

        // Cold-start directly into the ledger: the brief must be fetched by
        // PortfolioListView itself (previously only refreshLedger ran there).
        app.terminate()
        resetFixture()
        let cold = XCUIApplication()
        cold.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        cold.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        cold.launchEnvironment["PI_E2E_START_ROUTE"] = "portfolio"
        cold.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        cold.launch()
        XCTAssertTrue(waitForElement(cold, "portfolioList.back", timeout: 15).exists)
        let coldBrief = waitForElement(cold, "workLedger.briefEntry", timeout: 15)
        XCTAssertTrue(coldBrief.label.lowercased().contains("unread"),
                      "cold ledger should fetch the ready unread brief: \(coldBrief.label)")
    }

    /// Supervisor brief state machine + readonly gating (ledger edit / supervisor run).
    func testNativeE2ESupervisorStatesAndReadOnly() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("simulator control-plane test")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let ledgerEntry = revealPortfolioEntry(app, timeout: 20)
        XCTAssertTrue(ledgerEntry.exists, "quiet business-lines entry missing")
        tap(ledgerEntry, in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists)
        tap(waitForElement(app, "workLedger.briefEntry", timeout: 10), in: app)
        XCTAssertTrue(waitForElement(app, "supervisor.project.demo-line", timeout: 15).exists)

        // Full caps can run; supervisor disabled config returns 409 mapped to localized copy.
        let run = waitForElement(app, "supervisor.run", timeout: 10)
        XCTAssertTrue(run.exists, "ready brief header should expose run for full caps")
        tap(run, in: app)
        let runError = waitForElement(app, "supervisor.error", timeout: 12)
        XCTAssertEqual(runError.label, "The supervisor session is not enabled yet")

        // Existing valid brief plus newer lastError: ready state shows the warning banner.
        setSupervisorFixture(["state": ["lastError": "report_invalid:probe"]])
        tapSupervisorRefresh(app)
        XCTAssertTrue(waitForElement(app, "supervisor.lastError", timeout: 15).exists,
                      "ready brief should surface the latest failed run")

        // unavailable / invalid / never states (supervisor enabled but no brief yet).
        // Keep the background watcher from firing a fake trigger during this state
        // walk: with enabled=true and a fake sessionId it would poll and overwrite
        // state.json with supervisor_unavailable once its 30s tick lands. The guard
        // only stops the trigger; the tick still rewrites `lastError`, so each seeded
        // state is re-seeded once when a tick lands before the app's refresh.
        let watcherGuard = Int(Date().timeIntervalSince1970 * 1000) + 86_400_000
        let unavailableFixture: [String: Any] = [
            "brief": NSNull(),
            "config": ["enabled": true, "sessionId": "sup-1",
                       "projectCwd": "/tmp/supervisor-cwd"],
            "state": ["lastError": "supervisor_unavailable", "lastTriggerAt": watcherGuard],
        ]
        setSupervisorFixture(unavailableFixture)
        expectSupervisorState(app, "supervisor.unavailable",
                              replant: { self.setSupervisorFixture(unavailableFixture) })
        let invalidFixture: [String: Any] = [
            "brief": NSNull(),
            "state": ["lastError": "report_invalid:probe", "lastTriggerAt": watcherGuard],
        ]
        setSupervisorFixture(invalidFixture)
        expectSupervisorState(app, "supervisor.invalid",
                              replant: { self.setSupervisorFixture(invalidFixture) })
        let neverFixture: [String: Any] = ["brief": NSNull(),
                                           "state": ["lastTriggerAt": watcherGuard]]
        setSupervisorFixture(neverFixture)
        expectSupervisorState(app, "supervisor.never",
                              replant: { self.setSupervisorFixture(neverFixture) })
        XCTAssertTrue(descendant(app, "supervisor.run").exists)
        // disabled config: neutral state, no run button (entry is hidden in ledger).
        setSupervisorFixture([
            "brief": NSNull(),
            "config": ["enabled": false],
            "state": [:],
        ])
        expectSupervisorState(app, "supervisor.disabled")
        XCTAssertFalse(descendant(app, "supervisor.run").exists,
                       "disabled supervisor must not offer manual run")
        app.terminate()

        // Readonly device token: hide ledger edit + supervisor run and never mark brief read.
        resetFixture()
        let ro = XCUIApplication()
        ro.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        ro.launchEnvironment["PI_E2E_TOKEN"] = Fixture.readonlyToken
        ro.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        ro.launch()
        let roHeader = waitForElement(ro, "home.briefHeader", timeout: 20)
        XCTAssertTrue(roHeader.exists, "readonly home should show the brief entry")
        XCTAssertFalse(roHeader.label.lowercased().contains("unread"),
                       "readonly must not show an unread brief badge: \(roHeader.label)")
        let roEntry = revealPortfolioEntry(ro, timeout: 20)
        XCTAssertTrue(roEntry.exists)
        // Let /me caps refresh land before opening write-gated surfaces.
        Thread.sleep(forTimeInterval: 0.8)
        tap(roEntry, in: ro)
        XCTAssertTrue(waitForElement(ro, "portfolioList.back", timeout: 15).exists)
        tap(waitForElement(ro, "workLedger.filter.all", timeout: 10), in: ro)
        let demo = waitForElement(ro, "portfolioList.line.demo-line", timeout: 15)
        XCTAssertTrue(demo.exists)
        tap(demo, in: ro)
        XCTAssertTrue(waitForElement(ro, "portfolio.back", timeout: 15).exists)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(ro, "ledger.edit").exists },
                      "readonly detail must hide edit")
        tap(waitForElement(ro, "portfolio.back", timeout: 10), in: ro)
        XCTAssertTrue(waitForElement(ro, "portfolioList.back", timeout: 15).exists)
        tap(waitForElement(ro, "workLedger.briefEntry", timeout: 10), in: ro)
        XCTAssertTrue(waitForElement(ro, "supervisor.project.demo-line", timeout: 15).exists)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(ro, "supervisor.run").exists },
                      "readonly brief must hide run")
        tap(waitForElement(ro, "supervisor.back", timeout: 10), in: ro)
        XCTAssertTrue(waitForElement(ro, "portfolioList.back", timeout: 15).exists)
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(ro, "workLedger.briefEntry").label.lowercased().contains("unread")
        }, "readonly must not mark the brief read")
    }

    /// Render-cache probe (`PI_E2E_MARKDOWN_CACHE_PROBE=1`): re-rendering the transcript
    /// at a different in-app text size must reuse the parsed block cache (block misses
    /// unchanged, hits grow) while inline AttributedString is re-derived per scale, and
    /// switching back reuses the earlier scale's inline cache. Guards the
    /// `MarkdownRenderCache` optimization against silently regressing to re-parsing.
    func testNativeE2EMarkdownCacheProbe() throws {
        if isDeviceFixtureMode && !deviceProbesEnabled {
            throw XCTSkip("markdown cache probe drives the simulator fixture control plane (set PI_E2E_DEVICE_PROBES=1 on device)")
        }
        if !isDeviceFixtureMode { resetFixture() }
        let notesJSON = """
        [
          {"id": "note-cache-md", "role": "note", "customType": "other-note", "text": "## CacheHeading\\n\\nParagraph with **bold** and `code`.\\n\\n- bullet-one\\n- bullet-two\\n\\n> quoted-cache"}
        ]
        """
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_A11Y_PROBE"] = "1"
        app.launchEnvironment["PI_E2E_MARKDOWN_CACHE_PROBE"] = "1"
        app.launchEnvironment["PI_E2E_NOTES_JSON"] = notesJSON
        app.launchEnvironment["PI_E2E_SETTINGS_HOOK"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        XCTAssertTrue(revealStaticText(app, label: "CacheHeading", timeout: 20), "markdown note missing")
        // The in-app text size persists in UserDefaults across launches; restore the
        // default even when an assertion aborts the test body (a leaked 1.15 broke
        // AdaptiveA11y / DynamicTypeAndMotion in the next run once).
        addTeardownBlock {
            app.terminate()
            let cleanup = XCUIApplication()
            cleanup.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
            cleanup.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
            cleanup.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
            cleanup.launchEnvironment["PI_E2E_SETTINGS_HOOK"] = "1"
            cleanup.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            cleanup.launch()
            defer { cleanup.terminate() }
            guard cleanup.descendants(matching: .any).matching(identifier: "composer.editor").firstMatch
                .waitForExistence(timeout: 15) else { return }
            cleanup.descendants(matching: .any).matching(identifier: "session.settings").firstMatch.tap()
            let menu = cleanup.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Text size")).firstMatch
            let row: XCUIElement = menu.exists ? menu : cleanup.staticTexts["Text size"].firstMatch
            guard row.waitForExistence(timeout: 5) else { return }
            row.tap()
            let standard = cleanup.buttons["Standard"].firstMatch
            guard standard.waitForExistence(timeout: 5) else { return }
            standard.tap()
            let done = cleanup.descendants(matching: .any).matching(identifier: "settings.done").firstMatch
            if done.waitForExistence(timeout: 5) { done.tap() }
        }

        let probe = descendant(app, "debug.markdownCache")
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "markdown cache probe missing")

        func readCounts() -> [String: Int] {
            var out: [String: Int] = [:]
            for part in probe.label.split(separator: ",") {
                let pair = part.split(separator: "=")
                if pair.count == 2, let value = Int(pair[1]) {
                    out[String(pair[0])] = value
                }
            }
            return out
        }

        func chooseTextSize(_ option: String) {
            tap(waitForElement(app, "session.settings", timeout: 10), in: app)
            let menu = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Text size")).firstMatch
            let row: XCUIElement = menu.exists ? menu : app.staticTexts["Text size"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), "Text size row missing")
            row.tap()
            let item = app.buttons[option].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), "\(option) option missing")
            item.tap()
            tap(waitForElement(app, "settings.done", timeout: 10), in: app)
        }

        // Start from a known scale (Standard) so the round-trip back is a cache hit.
        chooseTextSize("Standard")
        XCTAssertTrue(waitUntil(timeout: 10) { readCounts()["bm"] ?? 0 >= 1 })
        let scaleBefore = descendant(app, "a11y.font.scale").label
        let before = readCounts()
        print("MARKDOWN_CACHE before scale=\(scaleBefore) counts=\(probe.label)")

        // Large: new scale invalidates inline AttributedString but not the block parse.
        chooseTextSize("Large")
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "a11y.font.scale").label != scaleBefore },
                      "app scale did not change after choosing Large: \(descendant(app, "a11y.font.scale").label)")
        // The transcript may have scrolled while the settings sheet was up; bring the
        // markdown row back into the LazyVStack so its new-scale body runs.
        XCTAssertTrue(revealStaticText(app, label: "CacheHeading", timeout: 10),
                      "markdown note missing after text size change")
        XCTAssertTrue(waitUntil(timeout: 10) {
            let now = readCounts()
            return (now["ih"] ?? 0) + (now["im"] ?? 0) > (before["ih"] ?? 0) + (before["im"] ?? 0)
        }, "markdown did not re-render after changing text size: scale=\(descendant(app, "a11y.font.scale").label) counts=\(probe.label) before=\(before)")
        let large = readCounts()
        XCTAssertGreaterThan(large["bh"] ?? 0, before["bh"] ?? 0, "block cache should be hit on re-render: \(probe.label)")
        XCTAssertEqual(large["bm"], before["bm"], "blocks must not be re-parsed on scale change: \(probe.label)")
        // A fresh scale reparses inline markdown once (misses grow); a scale already
        // seen earlier in this process hits its cached AttributedString (hits grow).
        XCTAssertTrue((large["im"] ?? 0) > (before["im"] ?? 0) || (large["ih"] ?? 0) > (before["ih"] ?? 0),
                      "inline markdown cache must be consulted at the new scale: \(probe.label) before=\(before)")

        // Back to Standard: inline AttributedString for 1.0 was cached on the first pass.
        chooseTextSize("Standard")
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "a11y.font.scale").label == scaleBefore },
                      "app scale did not return to \(scaleBefore): \(descendant(app, "a11y.font.scale").label)")
        XCTAssertTrue(revealStaticText(app, label: "CacheHeading", timeout: 10),
                      "markdown note missing after restoring text size")
        XCTAssertTrue(waitUntil(timeout: 10) {
            let now = readCounts()
            return (now["ih"] ?? 0) > (large["ih"] ?? 0)
        }, "returning to Standard should hit the inline cache: \(probe.label)")
        let restored = readCounts()
        XCTAssertEqual(restored["bm"], before["bm"], "blocks must not be re-parsed when returning to Standard: \(probe.label)")
        XCTAssertEqual(restored["im"], large["im"], "Standard inline markdown was already cached: \(probe.label)")
        if !isDeviceFixtureMode { resetFixture() }
    }

    /// Machine accessibility audit (`performAccessibilityAudit`) over the transcript,
    /// cards and settings: catches contrast, hit-region, dynamic-type clipping and
    /// missing-description issues beyond the explicit probes in `testNativeE2EAdaptiveA11y`.
    func testNativeE2EAccessibilityAudit() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("accessibility audit drives the simulator fixture control plane")
        }
        guard #available(iOS 17.0, *) else { throw XCTSkip("performAccessibilityAudit needs iOS 17") }
        resetFixture()
        setFixtureState([
            "approval": [
                "command": "ls -la /tmp/e2e",
                "reason": "a11y audit",
            ],
        ])
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        var enforced: [String] = []
        var ignored: [String] = []
        try app.performAccessibilityAudit(for: Self.enforcedAuditTypes) { issue in
            let element = issue.element
            let frame = element?.frame ?? .zero
            let detail = "\(issue.compactDescription) | id=\(element?.identifier ?? "") | label=\(element?.label ?? "") | frame=\(Int(frame.width))x\(Int(frame.height))"
            let type = issue.auditType
            // Documented exceptions (returning true keeps the audit from throwing on
            // each finding so the assertion can list every enforced issue at once):
            // - dynamicType: text scales through `piFont` manually and is clamped to
            //   accessibility3 / scale <= 1.8 (proven by
            //   `testNativeE2EDynamicTypeAndMotion`); the audit expects system text
            //   styles, which this design contract deliberately does not use.
            // - textClipped: single-line chrome labels truncate at the clamped maximum
            //   (same boundary).
            // - hitRegion on static text: `.textSelection(.enabled)` (code/command
            //   text) and the approval card's custom accessibility actions make the
            //   audit treat non-tappable text as a target; real controls (buttons,
            //   text fields, menus) are still enforced.
            let isStaticText = element?.elementType == .staticText
            // - hitRegion on composer.editor: SwiftUI's TextField(axis: .vertical) reports
            //   its inner text view (30pt) while the composer pill row is 44pt tall; the
            //   editor itself reserves DSHitTarget.minimum and test nativeE2EFlow types
            //   into it, so this is an audit measurement artefact.
            let isComposerEditor = element?.identifier == "composer.editor"
            // - contrast: XCUITest's rendered-pixel contrast audit reports false positives
            //   on SwiftUI text over custom backgrounds here (verified: even #1C1C1E on
            //   #ECECF0, 14.7:1 ideal, is flagged). Contrast is enforced deterministically
            //   by the PiContrast token probes in `testNativeE2EAdaptiveA11y` + G8.
            if type.contains(.dynamicType)
                || type.contains(.textClipped)
                || type.contains(.contrast)
                || (type.contains(.hitRegion) && (isStaticText || isComposerEditor)) {
                ignored.append(detail)
                return true
            }
            enforced.append(detail)
            return true
        }
        XCTAssertTrue(enforced.isEmpty, "accessibility audit findings:\n" + enforced.joined(separator: "\n"))
        print("A11Y_AUDIT enforced=\(enforced.count) ignored_documented=\(ignored.count)")
        resetFixture()
    }

    /// Settings page: structural accessibility audit (same documented whitelist as
    /// `testNativeE2EAccessibilityAudit`) plus the controls the style cleanup keeps in
    /// place (done button, roots editor, device/version refresh rows). The screenshot
    /// attachment is kept for visual review.
    func testNativeE2ESettingsPageAudit() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("settings audit drives the simulator fixture control plane")
        }
        guard #available(iOS 17.0, *) else { throw XCTSkip("performAccessibilityAudit needs iOS 17") }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "home.settings", timeout: 30).exists)
        tap(waitForElement(app, "home.settings", timeout: 10), in: app)
        let done = waitForElement(app, "settings.done", timeout: 15)
        XCTAssertEqual(done.label, "Done")
        XCTAssertTrue(waitForElement(app, "settings.roots.editor", timeout: 15).exists)
        XCTAssertTrue(descendant(app, "settings.devices.refresh").exists, "devices refresh row missing")
        XCTAssertTrue(descendant(app, "settings.version.refresh").exists, "version refresh row missing")
        XCTAssertTrue(descendant(app, "settings.logout").exists, "logout row missing in account section")
        XCTAssertTrue(descendant(app, "settings.changeServer").exists, "change-server row missing")

        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "settings-page"
        attachment.lifetime = .keepAlways
        add(attachment)

        var enforced: [String] = []
        var ignored: [String] = []
        try app.performAccessibilityAudit(for: Self.enforcedAuditTypes) { issue in
            let element = issue.element
            let frame = element?.frame ?? .zero
            let detail = "\(issue.compactDescription) | id=\(element?.identifier ?? "") | label=\(element?.label ?? "") | frame=\(Int(frame.width))x\(Int(frame.height))"
            let type = issue.auditType
            let isStaticText = element?.elementType == .staticText
            if type.contains(.dynamicType)
                || type.contains(.textClipped)
                || type.contains(.contrast)
                || (type.contains(.hitRegion) && isStaticText) {
                ignored.append(detail)
                return true
            }
            enforced.append(detail)
            return true
        }
        XCTAssertTrue(enforced.isEmpty, "settings accessibility audit findings:\n" + enforced.joined(separator: "\n"))
        print("SETTINGS_A11Y enforced=\(enforced.count) ignored_documented=\(ignored.count)")
        tap(done, in: app)
        resetFixture()
    }

    /// P0 runtime semantics: runPhase (compacting/retrying/settling), context warning,
    /// project trust + resource visibility in session settings, explicit steer delivery,
    /// and grouped slash suggestions.
    func testNativeE2ESessionPhasesTrustAndSteer() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("phase/trust/steer probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.sessionId)"
        app.launchEnvironment["PI_E2E_SETTINGS_HOOK"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)

        // Grouped slash suggestions (builtin / prompt / skill sections).
        let editor = waitForElement(app, "composer.editor", timeout: 10)
        tap(editor, in: app)
        editor.typeText("/")
        XCTAssertTrue(waitUntil(timeout: 10) {
            descendant(app, "composer.suggestion.group.builtin").exists
        }, "builtin suggestion group header missing")
        XCTAssertTrue(descendant(app, "composer.suggestion.group.prompt").exists,
                      "prompt suggestion group header missing")
        XCTAssertTrue(descendant(app, "composer.suggestion.group.skill").exists,
                      "skill suggestion group header missing")
        // Clear the slash so the rest of the test starts from a clean editor.
        let editorAgain = descendant(app, "composer.editor")
        tap(editorAgain, in: app)
        editorAgain.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))

        // runPhase transitions from the bridge state.
        setFixtureState(["phase": "compacting", "idle": false])
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "session.runPhase.compacting").exists },
                      "compacting phase label missing: \(descendant(app, "runtime.status").label)")
        setFixtureState(["phase": "retrying", "idle": false])
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "session.runPhase.retrying").exists },
                      "retrying phase label missing")
        setFixtureState(["phase": "idle", "idle": true])
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "session.runPhase.retrying").exists },
                      "run phase label should clear once idle")

        // Context warning + untrusted project banner + session settings rows.
        setFixtureState([
            "context": ["tokens": 92_000, "window": 100_000, "percent": 92],
            "trusted": false,
        ])
        let context = descendant(app, "runtime.context")
        XCTAssertTrue(waitUntil(timeout: 10) { context.exists && context.label.contains("92") },
                      "context percent missing: \(context.label)")
        let untrusted = waitForElement(app, "session.untrusted", timeout: 10)
        XCTAssertTrue(untrusted.label.contains("not trusted") || untrusted.label.contains("未信任"),
                      "untrusted banner: \(untrusted.label)")
        tap(waitForElement(app, "session.settings", timeout: 10), in: app)
        let trustRow = waitForElement(app, "settings.session.trust", timeout: 10)
        XCTAssertEqual(trustRow.label, "Not trusted")
        let resourcesRow = waitForElement(app, "settings.session.resources", timeout: 10)
        XCTAssertTrue(resourcesRow.label.contains("3/4"), "resources row: \(resourcesRow.label)")
        tap(waitForElement(app, "settings.done", timeout: 10), in: app)
        setFixtureState([
            "context": ["tokens": 1200, "window": 100000, "percent": 1.2],
            "trusted": true,
            "resources": ["tools": 3, "toolsAvailable": 4, "commands": 5,
                          "skills": 1, "prompts": 2],
        ])

        // Explicit steer: busy session -> delivery mode toggle -> send carries deliverAs=steer.
        setFixtureState(["idle": false, "phase": "running"])
        XCTAssertTrue(waitUntil(timeout: 10) { descendant(app, "composer.stop").exists },
                      "composer should offer stop while busy")
        let editor3 = waitForElement(app, "composer.editor", timeout: 10)
        tap(editor3, in: app)
        editor3.typeText("steer-check")
        let mode = waitForElement(app, "composer.deliveryMode", timeout: 10)
        XCTAssertEqual(mode.label, "Queue")
        tap(mode, in: app)
        XCTAssertTrue(waitUntil(timeout: 5) {
            descendant(app, "composer.deliveryMode").label == "Steer"
        }, "delivery mode toggle should switch to Steer")
        tap(waitForElement(app, "composer.send", timeout: 10), in: app)
        let action = waitForAction(timeout: 12) {
            $0["action"] as? String == "say"
                && (($0["fields"] as? [String: Any])?["text"] as? String) == "steer-check"
        }
        XCTAssertNotNil(action, "steer message never reached the bridge")
        XCTAssertEqual((action?["fields"] as? [String: Any])?["deliverAs"] as? String, "steer")
        setFixtureState(["idle": true, "phase": "idle"])
        resetFixture()
    }

    /// Branched session tree: active branch only, inline branch banner, expandable
    /// compaction + branch-summary cards.
    func testNativeE2EBranchedSession() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("branched session probe drives the simulator fixture control plane")
        }
        resetFixture()
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = Fixture.token
        app.launchEnvironment["PI_E2E_DEEPLINK"] = "piapp://session/\(Fixture.branchedSessionId)"
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(waitForElement(app, "composer.editor", timeout: 30).exists)
        let banner = waitForElement(app, "session.branchBanner", timeout: 15)
        XCTAssertTrue(banner.label.contains("2"), "branch banner: \(banner.label)")
        XCTAssertTrue(revealStaticText(app, label: "Final active answer", timeout: 15),
                      "active branch leaf message missing")
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "Abandoned branch")
        ).firstMatch.exists, "abandoned branch content must be hidden")

        // Branch summary card: collapsed until tapped, then shows the summary markdown.
        let branchToggle = descendant(app, "message.compaction.toggle.br-sum")
        XCTAssertTrue(branchToggle.waitForExistence(timeout: 15), "branch summary toggle missing")
        scrollIntoView(branchToggle, in: app)
        XCTAssertFalse(app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "explored the abandoned branch")
        ).firstMatch.exists, "branch summary body should start collapsed")
        tap(branchToggle, in: app)
        XCTAssertTrue(waitUntil(timeout: 8) {
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "explored the abandoned branch")
            ).firstMatch.exists
        }, "branch summary body missing after expanding")

        // Compaction card: shows tokens-before meta and expands to the markdown summary.
        let compToggle = descendant(app, "message.compaction.toggle.br-cmp")
        XCTAssertTrue(compToggle.waitForExistence(timeout: 15), "compaction toggle missing")
        scrollIntoView(compToggle, in: app)
        XCTAssertTrue(compToggle.label.contains("42k tokens") || compToggle.label.contains("tokens"),
                      "compaction meta: \(compToggle.label)")
        tap(compToggle, in: app)
        XCTAssertTrue(waitUntil(timeout: 8) {
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "compacted active branch")
            ).firstMatch.exists
        }, "compaction summary body missing after expanding")
        resetFixture()
    }

    // MARK: - agent-autoloop decision cards (fake hub on viewer_port + 5)

    /// Option answer + free-text answer reach the fake hub as owner-authenticated
    /// 0-based choice / text; answered cards leave the list and appear under recent.
    func testNativeE2EAutoloopCardsAnswerChoiceAndText() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("autoloop hub state is driven by the simulator fixture control plane")
        }
        resetFixture()
        seedAutoloopCards([
            autoloopCard(id: 56, title: "E2E 试跑：选一个颜色", text: "蓝色还是绿色？",
                         options: ["蓝色", "绿色"], recommend: 1),
            autoloopCard(id: 57, title: "E2E 试跑：补一句说明", text: "这项需要你写一句说明。",
                         options: [], recommend: nil),
        ])
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 20).exists)
        let card = revealAutoloopElement(app, "autoloop.card.56", timeout: 20)
        XCTAssertTrue(card.exists, "autoloop card missing\n\(app.debugDescription)")
        XCTAssertFalse(card.label.contains("example.invalid"),
                       "card link is a credential and must never reach the UI")
        XCTAssertEqual(descendant(app, "autoloop.option.56.0").label, "蓝色")
        XCTAssertEqual(descendant(app, "autoloop.option.56.1").label, "绿色")
        // Cards are separate lazy list rows: the second one is in the tree only once
        // the list is scrolled near it, and rows that scrolled away are dropped again.
        XCTAssertTrue(revealAutoloopElement(app, "autoloop.card.57", timeout: 10).exists,
                      "both open cards render")
        XCTAssertFalse(descendant(app, "autoloop.recent.56").exists,
                       "open cards are not listed as recent decisions")
        XCTAssertFalse(descendant(app, "autoloop.recent.57").exists)

        let option = revealAutoloopElement(app, "autoloop.option.56.1", timeout: 10, upwards: false)
        XCTAssertTrue(option.exists, "scrolled back to the first card\n\(app.debugDescription)")
        tap(option, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "autoloop.card.56").exists },
                      "answered card should leave the list")
        let input = revealAutoloopElement(app, "autoloop.input.57", timeout: 10)
        XCTAssertTrue(input.exists, "text card follows the answered one")
        tap(input, in: app)
        input.typeText("handle it tomorrow")
        let send = descendant(app, "autoloop.send.57")
        XCTAssertTrue(waitUntil(timeout: 5) { send.isEnabled }, "send enables once text is entered")
        tap(send, in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "autoloop.card.57").exists },
                      "text-answered card should leave the list")
        XCTAssertFalse(descendant(app, "autoloop.actionError").exists,
                       "no action error expected: \(descendant(app, "autoloop.actionError").label)")

        let answers = hubRequests(path: "/v1/cards/56/answer")
        XCTAssertEqual(answers.count, 1, "exactly one hub answer for card 56")
        XCTAssertEqual(hubBody(answers.first)?["choice"] as? Int, 1,
                       "viewer forwards the 0-based choice")
        XCTAssertEqual(answers.first?["authorization"] as? String, "Bearer fixture-owner-key",
                       "viewer must call the hub with the owner key")
        let texts = hubRequests(path: "/v1/cards/57/answer")
        XCTAssertEqual(texts.count, 1, "exactly one hub answer for card 57")
        XCTAssertEqual(hubBody(texts.first)?["text"] as? String, "handle it tomorrow")

        // Settle at the end of the list: the idle section is short, so with the
        // directory cards in view every one of its lazy rows is rendered.
        XCTAssertTrue(revealAutoloopElement(app, "home.projects", timeout: 15).exists)
        XCTAssertTrue(descendant(app, "autoloop.recent.57").exists,
                      "answered cards should be listed under recent decisions")
        XCTAssertTrue(descendant(app, "autoloop.recent.56").exists)
        XCTAssertTrue(descendant(app, "autoloop.status").exists)
    }

    /// Step 2 (WP2): recent decisions carry the outcome the hub reported and stay
    /// listed while a card is still open.
    func testNativeE2EAutoloopRecentResultVisibleBesideOpenCards() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("autoloop hub state is driven by the simulator fixture control plane")
        }
        resetFixture()
        seedAutoloopCards([
            autoloopCard(id: 56, title: "E2E 试跑：选一个颜色", text: "蓝色还是绿色？",
                         options: ["蓝色", "绿色"], recommend: 1),
        ], recent: [
            autoloopRecentCard(id: 55, title: "E2E 已决：带结果", rule: "e2e-rule",
                               result: "已按推荐执行，群已回复"),
            autoloopRecentCard(id: 54, title: "E2E 已决：无结果", rule: "", result: ""),
        ])
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 20).exists)
        XCTAssertTrue(revealAutoloopElement(app, "autoloop.card.56", timeout: 20).exists,
                      "open card missing\n\(app.debugDescription)")
        // The recent section follows the open cards.
        let result = revealAutoloopElement(app, "autoloop.recent.55.result", timeout: 15)
        XCTAssertTrue(result.exists,
                      "recent result should render while a card is open\n\(app.debugDescription)")
        XCTAssertEqual(result.label, "已按推荐执行，群已回复")
        XCTAssertTrue(descendant(app, "autoloop.recent.55").exists)
        XCTAssertTrue(descendant(app, "autoloop.card.56").exists,
                      "the open card is still listed")
        XCTAssertFalse(descendant(app, "autoloop.recent.54.result").exists,
                       "a decision without an outcome gets no result line")
        attachScreenshot(app, name: "autoloop-recent-result")
    }

    /// Step 2 (WP3): a card whose rule the ledger maps to one business line names that
    /// line and links to its detail; a mapped recent row links too, an unmapped one
    /// stays plain (no navigation).
    func testNativeE2EAutoloopLineLinkOpensBusinessLine() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("autoloop hub state is driven by the simulator fixture control plane")
        }
        resetFixture()
        seedAutoloopCards([
            autoloopCard(id: 56, title: "E2E 试跑：映射到业务线", text: "蓝色还是绿色？",
                         options: ["蓝色", "绿色"], recommend: 1),
        ], recent: [
            autoloopRecentCard(id: 55, title: "E2E 已决：映射到业务线", rule: "e2e",
                               result: "已按推荐执行"),
            autoloopRecentCard(id: 54, title: "E2E 已决：未映射", rule: "e2e-rule", result: ""),
        ])
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 20).exists)
        let link = revealAutoloopElement(app, "autoloop.card.56.line", timeout: 20)
        XCTAssertTrue(link.exists, "line link missing\n\(app.debugDescription)")
        XCTAssertEqual(link.label, "Demo Line", "the fixture ledger maps rule `e2e` to demo-line")
        attachScreenshot(app, name: "autoloop-line-link")
        tap(link, in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "the line link should open the business-line detail")
        XCTAssertTrue(waitForElement(app, "portfolioLine.goals", timeout: 10).exists,
                      "the mapped line detail shows its goals block")
        tap(waitForElement(app, "portfolio.back", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "portfolio.back").exists },
                      "back should return to the workbench")

        let mapped = revealAutoloopElement(app, "autoloop.recent.55", timeout: 15)
        XCTAssertTrue(mapped.exists, "mapped recent row missing\n\(app.debugDescription)")
        XCTAssertEqual(descendant(app, "autoloop.recent.55.result").label, "已按推荐执行",
                       "the outcome line stays its own element on a mapped row")
        tap(mapped, in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "a mapped recent row should open the business-line detail")
        tap(waitForElement(app, "portfolio.back", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 10) { !descendant(app, "portfolio.back").exists })

        let unmapped = revealAutoloopElement(app, "autoloop.recent.54", timeout: 15)
        XCTAssertTrue(unmapped.exists, "unmapped recent row missing\n\(app.debugDescription)")
        tap(unmapped, in: app)
        XCTAssertTrue(waitUntil(timeout: 3) { descendant(app, "autoloop.recent.54").exists })
        XCTAssertFalse(descendant(app, "portfolio.back").exists,
                       "a recent row without a business line must not navigate")
    }

    /// Control-free device flow: the opt-in fixture baseline (PI_FIXTURE_AUTOLOOP_BASELINE=1)
    /// seeds card 63 for this test; tapping an option answers it on the phone, and a
    /// relaunch proves the hub recorded it (not only the optimistic UI hide).
    func testNativeE2EAutoloopDeviceCardAnswer() throws {
        if !isDeviceFixtureMode {
            throw XCTSkip("device-only companion of testNativeE2EAutoloopCardsAnswerChoiceAndText")
        }
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 30).exists)
        // The status meta row leads the section: assert it before scrolling down to the
        // last card, past which lazy rows are no longer in the tree.
        let status = revealAutoloopElement(app, "autoloop.status", timeout: 30)
        XCTAssertTrue(status.exists, "status line renders with cards")
        let card = revealAutoloopElement(app, "autoloop.card.63", timeout: 30)
        if !card.exists {
            throw XCTSkip(deviceBaselineSkip)
        }
        XCTAssertEqual(descendant(app, "autoloop.option.63.1").label, "向后")
        attachScreenshot(app, name: "autoloop-cards")
        tap(descendant(app, "autoloop.option.63.1"), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "autoloop.card.63").exists },
                      "answered card should leave the list on device")
        XCTAssertFalse(descendant(app, "autoloop.actionError").exists)
        XCTAssertTrue(revealAutoloopElement(app, "autoloop.card.62", timeout: 15,
                                            upwards: false).exists,
                      "the other cards stay open")
        app.terminate()

        let again = launchAutoloopApp()
        XCTAssertTrue(waitForElement(again, "home.briefHeader", timeout: 30).exists)
        XCTAssertTrue(revealAutoloopElement(again, "autoloop.card.62", timeout: 30).exists)
        // Reach the end of the list so every row below the last open card is rendered;
        // an off-screen lazy row is absent whether or not the hub still has it.
        XCTAssertTrue(revealAutoloopElement(again, "home.projects", timeout: 20).exists)
        XCTAssertFalse(descendant(again, "autoloop.card.63").exists,
                       "answered card must stay gone after a relaunch")
    }

    /// Device-only companion of the two Step 2 line-link tests (they seed the hub through
    /// the control plane): every baseline card carries rule `e2e`, which the ledger maps to
    /// demo-line — an open card names its line, a recent row keeps its outcome as its own
    /// element and opens the line detail.
    func testNativeE2EDeviceAutoloopLineNames() throws {
        if !isDeviceFixtureMode {
            throw XCTSkip("device-only companion of testNativeE2EAutoloopLineLinkOpensBusinessLine")
        }
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 30).exists)
        let chip = revealAutoloopElement(app, "autoloop.card.61.line", timeout: 30)
        if !chip.exists {
            throw XCTSkip(deviceBaselineSkip)
        }
        XCTAssertEqual(chip.label, "Demo Line", "the fixture ledger maps rule `e2e` to demo-line")
        attachScreenshot(app, name: "device-autoloop-line-chip")
        let result = revealAutoloopElement(app, "autoloop.recent.60.result", timeout: 20)
        XCTAssertTrue(result.exists, "recent outcome missing\n\(app.debugDescription)")
        XCTAssertEqual(result.label, "已处理：旧卡二")
        let row = descendant(app, "autoloop.recent.60")
        XCTAssertTrue(row.exists, "the mapped recent row stays one element")
        print("DEVICE recent row label: \(row.label)")
        attachScreenshot(app, name: "device-autoloop-recent-line")
        tap(row, in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "a mapped recent row should open the business-line detail on device")
    }

    /// Device-only companion of the goals part of `testNativeE2EWorkbench`: the ledger is
    /// plain fixture data, so without the control plane the line detail still shows its
    /// goals block and the manual goal takes a value through its sheet.
    func testNativeE2EDevicePortfolioGoalsManualValue() throws {
        if !isDeviceFixtureMode {
            throw XCTSkip("device-only companion of testNativeE2EWorkbench (goals block + manual value)")
        }
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 30).exists)
        let ledgerEntry = revealPortfolioEntry(app, timeout: 20)
        XCTAssertTrue(ledgerEntry.exists && ledgerEntry.isHittable, "business-lines entry missing")
        tap(ledgerEntry, in: app)
        XCTAssertTrue(waitForElement(app, "portfolioList.back", timeout: 15).exists)
        tap(waitForElement(app, "portfolioList.line.demo-line", timeout: 15), in: app)
        XCTAssertTrue(waitForElement(app, "portfolio.back", timeout: 15).exists,
                      "business-line detail should open")
        XCTAssertTrue(reveal(app, "portfolioLine.goals", timeout: 10).exists,
                      "line detail should show the goals block")
        XCTAssertTrue(waitForElement(app, "portfolioLine.goal.tenant-live", timeout: 10).exists,
                      "script goal row missing")
        attachScreenshot(app, name: "device-portfolio-goals")
        let signoffsGoal = waitForElement(app, "portfolioLine.goal.signoffs", timeout: 10)
        XCTAssertTrue(signoffsGoal.exists, "manual goal row missing")
        let before = signoffsGoal.label.components(separatedBy: ", ")
        XCTAssertTrue(before.contains { $0.hasPrefix("— / ≥ 1 ") } && before.contains("No value"),
                      "manual goal should show no value against its threshold: \(signoffsGoal.label)")
        tap(signoffsGoal, in: app)
        let goalInput = waitForElement(app, "goal.edit.current", timeout: 15)
        XCTAssertTrue(goalInput.exists, "goal value sheet missing")
        attachScreenshot(app, name: "device-goal-sheet")
        tap(goalInput, in: app)
        goalInput.typeText("1")
        tap(waitForElement(app, "goal.edit.save", timeout: 10), in: app)
        XCTAssertTrue(waitUntil(timeout: 15) { !descendant(app, "goal.edit.current").exists },
                      "goal sheet should dismiss after saving")
        let after = signoffsGoal.label.components(separatedBy: ", ")
        XCTAssertTrue(after.contains { $0.hasPrefix("1 / ≥ 1 ") } && after.contains("Met"),
                      "manual goal should read Met once its value reaches the target: \(signoffsGoal.label)")
        attachScreenshot(app, name: "device-portfolio-goals-met")
    }

    /// Readonly devices get the status line only: no cards, inputs or recent rows.
    func testNativeE2EAutoloopReadOnlyShowsStatusOnly() throws {
        if isDeviceFixtureMode {
            // No control plane on device: prove the baseline really has an open card first.
            let full = launchAutoloopApp()
            let seeded = revealAutoloopElement(full, "autoloop.card.62", timeout: 30).exists
            full.terminate()
            if !seeded {
                throw XCTSkip(deviceBaselineSkip)
            }
        } else {
            resetFixture()
            seedAutoloopCards([
                autoloopCard(id: 61, title: "E2E 试跑：选一个颜色", text: "蓝色还是绿色？",
                             options: ["蓝色", "绿色"], recommend: 1),
                autoloopCard(id: 62, title: "E2E 试跑：补一句说明", text: "这项需要你写一句说明。",
                             options: [], recommend: nil),
            ])
        }
        let app = launchAutoloopApp(token: Fixture.readonlyToken)
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 30).exists)
        XCTAssertTrue(revealAutoloopElement(app, "autoloop.status", timeout: 20).exists,
                      "readonly still gets the autoloop status line")
        attachScreenshot(app, name: "autoloop-readonly")
        // Let /me caps refresh land before counting write-gated controls.
        Thread.sleep(forTimeInterval: 0.8)
        for prefix in ["autoloop.card.", "autoloop.option.", "autoloop.input.",
                       "autoloop.send.", "autoloop.recent."] {
            XCTAssertEqual(autoloopCount(app, prefix: prefix), 0, "\(prefix) must stay hidden for readonly")
        }
    }

    /// Hub auth failure (overview ok == false) collapses the section to a banner and
    /// clears again once the hub accepts the key.
    func testNativeE2EAutoloopHubAuthFailureBanner() throws {
        if isDeviceFixtureMode {
            throw XCTSkip("autoloop hub state is driven by the simulator fixture control plane")
        }
        resetFixture()
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 20).exists)
        XCTAssertTrue(revealAutoloopElement(app, "autoloop.status", timeout: 20).exists)
        XCTAssertFalse(descendant(app, "autoloop.banner").exists)
        XCTAssertEqual(controlRequest(method: "POST", path: "/__control/autoloop",
                                      json: ["fail": "auth"]).status, 200)
        XCTAssertTrue(waitForElement(app, "autoloop.banner", timeout: 20).exists,
                      "hub auth failure should show the banner")
        XCTAssertFalse(descendant(app, "autoloop.status").exists, "banner replaces the status line")
        XCTAssertEqual(controlRequest(method: "POST", path: "/__control/autoloop",
                                      json: ["fail": NSNull()]).status, 200)
        XCTAssertTrue(waitUntil(timeout: 25) {
            !descendant(app, "autoloop.banner").exists && descendant(app, "autoloop.status").exists
        }, "section should recover once the hub accepts the key again")
    }

    /// `piapp://autoloop` (the route an autoloop push tap takes) pops to the workbench
    /// and brings the section to the top even though the cards are not loaded yet; a
    /// plain launch leaves it below the fold.
    func testNativeE2EAutoloopDeepLinkScrollsToSection() throws {
        try prepareAutoloopCard61()
        // Control: on a plain launch the section sits low (nil = the lazy row is not
        // even in the tree, far below the fold).
        let plain = launchAutoloopApp()
        XCTAssertTrue(waitForElement(plain, "home.briefHeader", timeout: 30).exists)
        let screenHeight = plain.frame.height
        // Give the autoloop snapshot time to land before measuring the resting position.
        _ = waitUntil(timeout: 15) { descendant(plain, "autoloop.status").exists }
        // The status meta row leads the section, so its frame is the section top.
        let unscrolled = descendant(plain, "autoloop.status")
        let unscrolledTop = unscrolled.exists ? unscrolled.frame.minY : nil
        if let unscrolledTop {
            XCTAssertGreaterThan(unscrolledTop, screenHeight * 0.45,
                                 "control: without the deep link the section stays below the fold")
        }
        if isDeviceFixtureMode, !revealAutoloopElement(plain, "autoloop.card.61", timeout: 15).exists {
            plain.terminate()
            throw XCTSkip(deviceBaselineSkip)
        }
        plain.terminate()

        let app = launchAutoloopApp(deeplink: "piapp://autoloop", startRoute: "portfolio")
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 20).exists,
                      "deep link must pop back to the workbench root")
        let card = descendant(app, "autoloop.card.61")
        XCTAssertTrue(waitUntil(timeout: 20) {
            autoloopScrolledUp(card, from: unscrolledTop, screenHeight: screenHeight)
        }, "deep link should scroll the autoloop section up (frame: \(card.frame))")
        attachScreenshot(app, name: "autoloop-deeplink")
    }

    /// The real `piapp://autoloop` URL reaches a running app through onOpenURL (no DEBUG
    /// hook) and scrolls the section into view.
    func testNativeE2EAutoloopOpenURLScrollsToSection() throws {
        try prepareAutoloopCard61()
        let app = launchAutoloopApp()
        XCTAssertTrue(waitForElement(app, "home.briefHeader", timeout: 30).exists)
        if isDeviceFixtureMode, !revealAutoloopElement(app, "autoloop.card.61", timeout: 15).exists {
            throw XCTSkip(deviceBaselineSkip)
        }
        // Swipe back to the top so the scroll has visible work to do.
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where list.exists { list.swipeDown() }
        Thread.sleep(forTimeInterval: 0.5)
        let card = descendant(app, "autoloop.card.61")
        let unscrolledTop = card.exists ? card.frame.minY : nil
        XCUIDevice.shared.system.open(URL(string: "piapp://autoloop")!)
        XCTAssertTrue(waitUntil(timeout: 20) {
            autoloopScrolledUp(card, from: unscrolledTop, screenHeight: app.frame.height)
        }, "piapp://autoloop should scroll the section up (frame: \(card.frame))")
        attachScreenshot(app, name: "autoloop-openurl")
    }

    /// The section is the last one on the workbench, so "scrolled to top" only means as
    /// far up as the content allows: fully on screen, in the upper 60% and clearly above
    /// where the unscrolled list had it.
    private func autoloopScrolledUp(_ element: XCUIElement, from unscrolledTop: CGFloat?,
                                    screenHeight: CGFloat) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let top = element.frame.minY
        guard top < screenHeight * 0.6 else { return false }
        return unscrolledTop.map { top < $0 - 40 } ?? true
    }

    private let deviceBaselineSkip = "device baseline has no autoloop card (run the fixture with PI_FIXTURE_AUTOLOOP_BASELINE=1)"

    /// Simulator: seed the fake hub through the control plane. Device: no control plane,
    /// so the opt-in fixture baseline (PI_FIXTURE_AUTOLOOP_BASELINE=1) must hold card 61.
    private func prepareAutoloopCard61() throws {
        if isDeviceFixtureMode { return }
        resetFixture()
        seedAutoloopCards([
            autoloopCard(id: 61, title: "E2E 试跑：选一个颜色", text: "蓝色还是绿色？",
                         options: ["蓝色", "绿色"], recommend: 1),
        ])
    }

    private func autoloopCard(id: Int, title: String, text: String,
                              options: [String], recommend: Int?) -> [String: Any] {
        return [
            "id": id, "version": 1, "kind": "ask", "state": "open", "title": title,
            "text": text, "options": options,
            "recommend": recommend.map { $0 as Any } ?? NSNull(),
            "rule": "e2e", "lane": "", "tags": ["e2e"],
            "createdAt": "2026-12-31T00:00:00Z", "decidedAt": NSNull(), "closedAt": NSNull(),
            "choice": NSNull(), "answer": NSNull(), "by": NSNull(),
            "link": "https://example.invalid/c/secret",
        ]
    }

    /// A decided card as the hub lists it under `recentCards`, with the Step 2
    /// outcome summary.
    private func autoloopRecentCard(id: Int, title: String, rule: String,
                                    result: String) -> [String: Any] {
        var card = autoloopCard(id: id, title: title, text: "", options: [], recommend: nil)
        card["state"] = "decided"
        card["rule"] = rule
        card["by"] = "本人"
        card["choice"] = 0
        card["decidedAt"] = "2026-12-31T00:00:00Z"
        card["result"] = result
        return card
    }

    private func seedAutoloopCards(_ cards: [[String: Any]], recent: [[String: Any]] = []) {
        let response = controlRequest(method: "POST", path: "/__control/autoloop", json: [
            "cards": cards,
            "recent": recent,
            "totals": ["running": 1, "queued": 2, "doneToday": 3, "attention": cards.count],
            "spending": ["today": ["rounds": 3, "tokens": 1200, "cached": 0, "cost": 0.0125,
                                  "missingTokens": 0, "missingCost": 0]],
        ])
        XCTAssertEqual(response.status, 200, "autoloop seed failed")
    }

    private func launchAutoloopApp(token: String = Fixture.token,
                                   deeplink: String? = nil,
                                   startRoute: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PI_E2E_BASE_URL"] = Fixture.baseURL
        app.launchEnvironment["PI_E2E_TOKEN"] = token
        if let deeplink { app.launchEnvironment["PI_E2E_DEEPLINK"] = deeplink }
        if let startRoute { app.launchEnvironment["PI_E2E_START_ROUTE"] = startRoute }
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    /// The autoloop section sits below the fold of the workbench list (lazy rows are
    /// not in the tree until scrolled near); swipe until it is rendered and hittable.
    /// Rows above the viewport need `upwards: false`.
    @discardableResult
    private func revealAutoloopElement(_ app: XCUIApplication, _ identifier: String,
                                       timeout: TimeInterval,
                                       upwards: Bool = true) -> XCUIElement {
        let element = descendant(app, identifier)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // The workbench list re-renders when its first refresh lands after launch,
            // so a row found at one instant can be gone at the next query (gate log
            // 20270101-204209); hand out only a row that is still there.
            if element.exists && element.isHittable && element.exists { return element }
            let list = app.collectionViews.firstMatch
            if list.exists {
                if upwards { list.swipeUp() } else { list.swipeDown() }
            } else {
                if upwards { app.swipeUp() } else { app.swipeDown() }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return element
    }

    /// Kept in the xcresult so device runs leave visual evidence of the section.
    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func autoloopCount(_ app: XCUIApplication, prefix: String) -> Int {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).count
    }

    private func hubRequests(path: String) -> [[String: Any]] {
        let response = controlRequest(method: "GET", path: "/__control/autoloop/requests")
        XCTAssertEqual(response.status, 200, "hub request log unreadable")
        let data = (try? JSONSerialization.jsonObject(with: response.data)) as? [String: Any]
        let requests = (data?["requests"] as? [[String: Any]]) ?? []
        return requests.filter { ($0["path"] as? String) == path }
    }

    private func hubBody(_ request: [String: Any]?) -> [String: Any]? {
        guard let raw = request?["body"] as? String else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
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

    private func setSubagentFixture(_ body: [String: Any]) {
        let response = controlRequest(method: "POST", path: "/__control/subagent", json: body)
        XCTAssertEqual(response.status, 200, "fixture subagent update failed")
    }

    private func appendSubagentRows(_ rows: [[String: Any]], runId: String) {
        let response = controlRequest(
            method: "POST",
            path: "/__control/subagent/append",
            json: ["runId": runId, "rows": rows]
        )
        XCTAssertEqual(response.status, 200, "fixture subagent append failed")
    }

    private func setSupervisorFixture(_ body: [String: Any]) {
        let response = controlRequest(
            method: "POST",
            path: "/__control/supervisor",
            json: body
        )
        XCTAssertEqual(response.status, 200, "fixture supervisor update failed")
        controlRequest(method: "DELETE", path: "/__control/actions")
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
