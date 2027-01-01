import XCTest
@testable import PiKit

final class ModelsTests: XCTestCase {
    /// Mirrors the private `SessionsResponse` wire shape from `APIClient`.
    private struct SessionListPage: Decodable { let sessions: [SessionSummary] }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    func testSessionSummaryDecodesBusyAndDefaultsMissingToFalse() throws {
        let json = #"{"sessions":[{"id":"s1","project":"/p","cwd":"/p","title":"T","live":true,"port":8012,"busy":true,"updatedAt":"2026-12-27T00:00:00Z","messageCount":2},{"id":"s2","project":"/p","cwd":"/p","title":"U","live":false,"port":null,"updatedAt":"","messageCount":0}]}"#
        let response = try decode(SessionListPage.self, json)
        XCTAssertEqual(response.sessions.count, 2)
        XCTAssertTrue(response.sessions[0].busy)
        XCTAssertTrue(response.sessions[0].live)
        XCTAssertFalse(response.sessions[1].busy)
        XCTAssertFalse(response.sessions[1].live)
        // `waiting` is optional on the wire: missing -> "" (older server).
        XCTAssertEqual(response.sessions[0].waiting, "")
    }

    func testSessionSummaryDecodesRunningBackgroundTasks() throws {
        let json = #"{"sessions":[{"id":"s1","project":"/p","cwd":"/p","title":"T","live":true,"port":8012,"busy":false,"waiting":"","bgRunning":2,"updatedAt":"","messageCount":0},{"id":"s2","project":"/p","cwd":"/p","title":"U","live":true,"port":8013,"busy":false,"updatedAt":"","messageCount":0}]}"#
        let response = try decode(SessionListPage.self, json)
        XCTAssertEqual(response.sessions[0].bgRunning, 2)
        XCTAssertTrue(response.sessions[0].hasRunningBackgroundTasks)
        // Older servers omit bgRunning: default to 0.
        XCTAssertEqual(response.sessions[1].bgRunning, 0)
        XCTAssertFalse(response.sessions[1].hasRunningBackgroundTasks)
    }

    func testSessionSummaryDecodesWaitingKind() throws {
        let json = #"{"sessions":[{"id":"s1","project":"/p","cwd":"/p","title":"T","live":true,"port":8012,"busy":false,"waiting":"approval","updatedAt":"","messageCount":0},{"id":"s2","project":"/p","cwd":"/p","title":"Q","live":true,"port":8013,"busy":true,"waiting":"ask","updatedAt":"","messageCount":0}]}"#
        let response = try decode(SessionListPage.self, json)
        XCTAssertEqual(response.sessions[0].waiting, "approval")
        XCTAssertEqual(response.sessions[1].waiting, "ask")
    }

    func testWorkbenchDecodesAttentionFocusRecentAndProjectName() throws {
        let json = #"{"attention":[{"id":"a1","project":"/p","cwd":"/p/demo","title":"待审批","live":true,"port":8012,"busy":false,"waiting":"approval","updatedAt":"2026-12-27T10:00:00Z","messageCount":3,"projectName":"demo"}],"focus":null,"recent":[{"id":"r1","project":"/p","cwd":"/p/alpha","title":"最近","live":false,"port":null,"busy":false,"waiting":"","updatedAt":"2026-12-27T09:00:00Z","messageCount":0,"projectName":"alpha"}]}"#
        let wb = try decode(WorkbenchResponse.self, json)
        XCTAssertEqual(wb.attention.count, 1)
        XCTAssertEqual(wb.attention[0].waiting, "approval")
        XCTAssertEqual(wb.attention[0].projectName, "demo")
        XCTAssertNil(wb.focus)
        XCTAssertEqual(wb.recent.map(\.id), ["r1"])
        XCTAssertEqual(wb.recent[0].projectName, "alpha")
        // `/sessions` rows do not carry projectName; default to empty.
        let sessions = try decode(SessionListPage.self,
            #"{"sessions":[{"id":"s1","project":"/p","cwd":"/p","title":"T","live":true,"port":null,"busy":false,"updatedAt":"","messageCount":0}]}"#)
        XCTAssertEqual(sessions.sessions[0].projectName, "")
    }

    func testUiDialogDecodesOnSessionSnapshotAndActionPayload() throws {
        let snapshot = try decode(SessionSnapshot.self, #"{"session":{"id":"s1","uiDialog":{"id":"uid-1","kind":"select","title":"Send message","message":"body","options":["demo","alpha"],"placeholder":"","at":1700000000000,"timeoutMs":12000}},"messages":[],"cards":{}}"#)
        let dialog = try XCTUnwrap(snapshot.session.uiDialog)
        XCTAssertEqual(dialog.id, "uid-1")
        XCTAssertEqual(dialog.kind, "select")
        XCTAssertEqual(dialog.options, ["demo", "alpha"])
        XCTAssertEqual(dialog.timeoutMs, 12000)
        XCTAssertEqual(dialog.at, 1700000000000)
        let confirm = try decode(SessionSnapshot.self, #"{"session":{"id":"s2","uiDialog":{"id":"uid-2","kind":"confirm","title":"Go?","message":"Send to peer","options":[],"placeholder":"","at":1,"timeoutMs":5000}},"messages":[],"cards":{}}"#)
        XCTAssertEqual(confirm.session.uiDialog?.message, "Send to peer")
        XCTAssertEqual(confirm.session.uiDialog?.options, [])
        let legacy = try decode(SessionSnapshot.self, #"{"session":{"id":"s3"},"messages":[],"cards":{}}"#)
        XCTAssertNil(legacy.session.uiDialog)
        let payload = ActionPayload.uiAnswer(id: "uid-1", value: "alpha")
        let decoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        XCTAssertEqual(decoded?["id"] as? String, "uid-1")
        XCTAssertEqual(decoded?["value"] as? String, "alpha")
        XCTAssertEqual(decoded?["cancel"] as? Bool, false)
        let cancel = ActionPayload.uiAnswer(id: "uid-1", cancel: true)
        let cancelObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(cancel)) as? [String: Any]
        XCTAssertEqual(cancelObj?["cancel"] as? Bool, true)
        XCTAssertNil(cancelObj?["value"])
    }

    func testIntercomSentDetailsDecode() throws {
        let msg = try decode(Message.self, #"{"id":"sent-1","role":"note","customType":"intercom_sent","text":"hello","blocks":[{"type":"text","text":"hello"}],"details":{"toName":"持续优化","bodyText":"hello","messageId":"m-1"}}"#)
        XCTAssertEqual(msg.customType, "intercom_sent")
        if case .intercomSent(let details)? = msg.details {
            XCTAssertEqual(details.toName, "持续优化")
            XCTAssertEqual(details.bodyText, "hello")
            XCTAssertEqual(details.messageId, "m-1")
        } else {
            XCTFail("expected intercomSent details, got \(String(describing: msg.details))")
        }
        // Incoming intercom details still decode as intercom.
        let incoming = try decode(Message.self, #"{"id":"in-1","role":"note","customType":"intercom_message","details":{"fromName":"peer","bodyText":"hi"}}"#)
        if case .intercom(let details)? = incoming.details {
            XCTAssertEqual(details.fromName, "peer")
        } else {
            XCTFail("expected intercom details")
        }
    }

    func testPortfolioDecodesLinesDefaultsAndHelpers() throws {
        let json = #"{"lines":[{"id":"core","name":"核心业务","summary":"多租户","stage":"上线中","next":"完成上线","blocker":"","metrics":[{"label":"租户","value":"2"}],"projects":[{"path":"/p/demo","name":"demo","shortPath":"/p/demo","live":true,"sessionId":"s1","sessionIds":["s1","s2"]}]},{"name":"缺字段"}]}"#
        let portfolio = try decode(PortfolioResponse.self, json)
        XCTAssertEqual(portfolio.lines.map(\.id), ["core", ""])
        let core = portfolio.lines[0]
        XCTAssertEqual(core.stage, "上线中")
        XCTAssertEqual(core.metrics, [PortfolioMetric(label: "租户", value: "2")])
        XCTAssertEqual(core.projects.map(\.name), ["demo"])
        XCTAssertEqual(core.liveSessionCount, 2)
        XCTAssertTrue(core.contains(cwd: "/p/demo"))
        XCTAssertFalse(core.contains(cwd: "/p/other"))
        let waiting = SessionSummary(id: "s1", cwd: "/p/demo", live: true, waiting: "approval")
        let idle = SessionSummary(id: "s2", cwd: "/p/demo", live: true)
        XCTAssertEqual(core.attentionCount(in: [waiting, idle]), 1)
        let sparse = portfolio.lines[1]
        XCTAssertEqual(sparse.summary, "")
        XCTAssertEqual(sparse.metrics, [])
        XCTAssertEqual(sparse.projects, [])
        XCTAssertEqual(try decode(PortfolioResponse.self, #"{"other":1}"#).lines, [])
    }

    func testPortfolioLedgerAndSupervisorModelsDecode() throws {
        let json = #"{"lines":[{"id":"core","name":"核心","next":"ship","blocker":"wait","reviewedAt":1798461900000,"derived":{"liveCount":1,"busyCount":0,"waitingCount":0,"lastActivityAt":"2026-12-28T12:00:00Z","status":"live","attentionReasons":["blocker"]},"dirs":["demo"],"projects":[]}],"meta":{"generatedAt":1798461900000,"staleAfterDays":7,"counts":{"total":1,"attention":1,"unreadBrief":true}}}"#
        let portfolio = try decode(PortfolioResponse.self, json)
        let line = portfolio.lines[0]
        XCTAssertEqual(line.reviewedAt, 1798461900000)
        XCTAssertEqual(line.derived?.status, "live")
        XCTAssertEqual(line.derived?.attentionReasons, ["blocker"])
        XCTAssertEqual(line.dirs, ["demo"])
        XCTAssertEqual(portfolio.meta?.counts.unreadBrief, true)
        let update = try decode(PortfolioLineUpdateResponse.self,
            #"{"ok":true,"line":{"id":"core","name":"核心","next":"edited","blocker":"","reviewedAt":2}}"#)
        XCTAssertTrue(update.ok)
        XCTAssertEqual(update.line?.next, "edited")
        let brief = try decode(SupervisorBrief.self, #"{"state":"ready","generatedAt":5,"read":false,"report":{"schemaVersion":1,"generatedAt":5,"overallGoal":"Ship core","summary":"ok","projects":[{"lineId":"core","name":"Core","status":"live","progress":"p","changes":[],"risks":[],"suggestions":[{"id":"s1","title":"t","rationale":"r","nextAction":"n","evidence":[{"kind":"ledger","ref":"core","quote":"q"}]}]}],"openLoops":["watch core"]},"error":null}"#)
        XCTAssertEqual(brief.state, "ready")
        XCTAssertFalse(brief.read)
        XCTAssertEqual(brief.report?.overallGoal, "Ship core")
        XCTAssertEqual(brief.report?.projects.first?.suggestions.first?.evidence.first?.ref, "core")
        XCTAssertEqual(brief.report?.openLoops, ["watch core"])
        let empty = try decode(SupervisorBrief.self, #"{"state":"never","generatedAt":null,"read":true,"report":null,"error":null}"#)
        XCTAssertNil(empty.report)
        // Step 2: archived-brief count; servers predating the field omit it.
        let archived = try decode(SupervisorBrief.self, #"{"state":"ready","generatedAt":5,"read":false,"historyCount":12,"report":null,"error":null}"#)
        XCTAssertEqual(archived.historyCount, 12)
        XCTAssertNil(empty.historyCount)
    }

    func testPortfolioGoalModelsDecodeWithOldServerDefaults() throws {
        // Step 2 WP1a: an older server sends none of the goal keys.
        let old = try decode(PortfolioResponse.self,
            #"{"lines":[{"id":"core","name":"核心","next":"n","blocker":""}],"meta":{"generatedAt":1,"staleAfterDays":7,"counts":{"total":1,"attention":0,"unreadBrief":false}}}"#)
        XCTAssertEqual(old.lines.first?.goals, [])
        XCTAssertNil(old.lines.first?.goalsError)
        XCTAssertEqual(old.lines.first?.autoloopRules, [])
        XCTAssertNil(old.goalsStateError)
        let json = #"{"lines":[{"id":"core","name":"核心","next":"n","blocker":"","goalsError":null,"autoloopRules":["e2e"],"goals":[{"id":"tenant-live","label":"已上线租户数","target":2,"targetMax":null,"unit":"个","direction":"up","method":{"type":"script","script":"tenant-live"},"verify":"scripts/gates/g_control_cards.py","risk":"high","cadenceHours":24,"current":null,"detail":null,"checkedAt":null,"error":null,"trackStatus":"unknown","freshness":"none"},{"id":"signoffs","label":"已确认租户数","target":1,"targetMax":null,"unit":"个","direction":"up","method":{"type":"manual"},"verify":"","risk":"medium","cadenceHours":24,"current":0,"detail":"等待确认","checkedAt":1798800000000,"error":"","trackStatus":"unmet","freshness":"fresh"},{"label":"no id"}]}],"meta":{"generatedAt":1,"staleAfterDays":7,"counts":{"total":1,"attention":0,"unreadBrief":false}},"goalsStateError":"state_corrupt"}"#
        let portfolio = try decode(PortfolioResponse.self, json)
        let line = try XCTUnwrap(portfolio.lines.first)
        XCTAssertEqual(line.autoloopRules, ["e2e"])
        XCTAssertNil(line.goalsError)
        XCTAssertEqual(line.goals.map(\.id), ["tenant-live", "signoffs"])
        let scriptGoal = line.goals[0]
        XCTAssertEqual(scriptGoal.method, PortfolioGoalMethod(type: "script", script: "tenant-live"))
        XCTAssertFalse(scriptGoal.method.isManual)
        XCTAssertEqual(scriptGoal.target, 2)
        XCTAssertNil(scriptGoal.targetMax)
        XCTAssertNil(scriptGoal.current)
        XCTAssertNil(scriptGoal.detail)
        XCTAssertNil(scriptGoal.checkedAt)
        XCTAssertEqual(scriptGoal.trackStatus, "unknown")
        XCTAssertEqual(scriptGoal.freshness, "none")
        let manual = line.goals[1]
        XCTAssertTrue(manual.method.isManual)
        XCTAssertNil(manual.method.script)
        XCTAssertEqual(manual.current, 0)
        XCTAssertEqual(manual.detail, "等待确认")
        XCTAssertEqual(manual.checkedAt, 1798800000000)
        XCTAssertNil(manual.error)
        XCTAssertEqual(manual.trackStatus, "unmet")
        XCTAssertEqual(manual.freshness, "fresh")
        XCTAssertEqual(portfolio.goalsStateError, "state_corrupt")
        // A line whose declaration failed validation: goals emptied, error carried.
        let invalid = try decode(PortfolioResponse.self,
            #"{"lines":[{"id":"core","name":"c","goals":[],"goalsError":"invalid_cadence","autoloopRules":[]}]}"#)
        XCTAssertEqual(invalid.lines.first?.goals, [])
        XCTAssertEqual(invalid.lines.first?.goalsError, "invalid_cadence")
        let update = try decode(PortfolioGoalUpdateResponse.self,
            #"{"ok":true,"goal":{"id":"signoffs","label":"已确认租户数","target":1,"targetMax":null,"unit":"个","direction":"up","method":{"type":"manual"},"verify":"","risk":"medium","cadenceHours":24,"current":1,"detail":null,"checkedAt":1798800000000,"error":null,"trackStatus":"met","freshness":"fresh"}}"#)
        XCTAssertTrue(update.ok)
        XCTAssertEqual(update.goal?.trackStatus, "met")
        XCTAssertEqual(update.goal?.current, 1)
        let rejected = try decode(PortfolioGoalUpdateResponse.self, #"{"ok":false,"error":"goal_not_manual"}"#)
        XCTAssertFalse(rejected.ok)
        XCTAssertEqual(rejected.error, "goal_not_manual")
        XCTAssertNil(rejected.goal)
    }

    func testVersionInfoDecodesProtocolAndSessions() throws {
        let json = #"{"apiVersion":"1","viewerRev":"abc123","bridgeProtocol":2,"minAppVersion":"0.1.0","sessions":[{"id":"s1","title":"Demo","cwd":"/tmp/demo","live":true,"busy":false,"protocol":2,"features":["reload","suggestPaging"],"legacy":false,"canReload":true},{"id":"s2","title":"Old","cwd":"/tmp/old","live":true,"busy":true,"protocol":null,"features":[],"legacy":true,"canReload":false}]}"#
        let info = try decode(VersionInfo.self, json)
        XCTAssertEqual(info.apiVersion, "1")
        XCTAssertEqual(info.bridgeProtocol, 2)
        XCTAssertEqual(info.minAppVersion, "0.1.0")
        XCTAssertEqual(info.sessions.count, 2)
        XCTAssertEqual(info.sessions[0].protocolVersion, 2)
        XCTAssertFalse(info.sessions[0].legacy)
        XCTAssertTrue(info.sessions[0].canReload)
        XCTAssertNil(info.sessions[1].protocolVersion)
        XCTAssertTrue(info.sessions[1].legacy)

        let reload = try decode(ReloadSessionsResponse.self, #"{"ok":true,"reloaded":["s1"],"skipped":[{"id":"s2","reason":"busy"}],"failed":[]}"#)
        XCTAssertEqual(reload.reloaded, ["s1"])
        XCTAssertEqual(reload.skipped.first?.reason, "busy")
    }

    func testWaitingForUserDecodesAndDefaultsToNil() throws {
        let prompt = try decode(WaitingForUser.self, #"{"kind":"select","title":"Allow?"}"#)
        XCTAssertTrue(prompt.active)
        XCTAssertEqual(prompt.kind, "select")
        XCTAssertEqual(prompt.title, "Allow?")
        XCTAssertNil(prompt.at)

        let without = try decode(SessionInfo.self, #"{"id":"s1","cwd":"/tmp","project":"p","title":"t","activity":"","activityKind":"","model":"","thinking":"","queued":0,"pending":false,"caps":"full","usage":{"input":0,"output":0}}"#)
        XCTAssertNil(without.waitingForUser)

        let with = try decode(SessionInfo.self, #"{"id":"s1","cwd":"/tmp","project":"p","title":"t","activity":"","activityKind":"","waitingForUser":{"active":true,"kind":"confirm","title":"Sure?","at":1700000000000},"model":"","thinking":"","queued":0,"pending":false,"caps":"full","usage":{"input":0,"output":0}}"#)
        XCTAssertEqual(with.waitingForUser, WaitingForUser(active: true, kind: "confirm", title: "Sure?", at: 1700000000000))
    }

    func testDecodesFullSnapshotFixture() throws {
        let snapshot = try decode(SessionSnapshot.self, Fixtures.snapshotJSON)

        XCTAssertEqual(snapshot.cursor, "12")
        XCTAssertEqual(snapshot.session.id, "sess-1")
        XCTAssertEqual(snapshot.session.cwd, "/Users/demo/proj")
        XCTAssertEqual(snapshot.session.title, "Demo session")
        XCTAssertTrue(snapshot.session.live)
        XCTAssertEqual(snapshot.session.port, 8012)
        XCTAssertFalse(snapshot.session.busy)
        XCTAssertEqual(snapshot.session.model, "provider/model")
        XCTAssertEqual(snapshot.session.thinking, "medium")
        XCTAssertEqual(snapshot.session.context, ContextUsage(tokens: 1200, window: 100000, percent: 12))
        XCTAssertEqual(snapshot.session.queued, 2)
        XCTAssertFalse(snapshot.session.pending)
        XCTAssertEqual(snapshot.session.caps, "full")
        XCTAssertTrue(snapshot.session.canWrite)
        XCTAssertEqual(snapshot.session.usage, Usage(input: 1200, output: 345))

        XCTAssertEqual(snapshot.runtime, RuntimeInfo(seq: 12, busy: true, activity: "bash ls", usage: Usage(input: 10, output: 20)))

        XCTAssertEqual(snapshot.messages.count, 5)
        let first = snapshot.messages[0]
        XCTAssertEqual(first.id, "m1")
        XCTAssertEqual(first.role, .user)
        XCTAssertEqual(first.timestamp, 1_700_000_000_000)
        XCTAssertEqual(first.blocks, [.text("hello")])
        XCTAssertEqual(first.plainText, "hello")

        let second = snapshot.messages[1]
        XCTAssertEqual(second.role, .assistant)
        XCTAssertEqual(second.timestamp, 1_700_000_001_000)
        XCTAssertEqual(second.name, "agent")
        XCTAssertEqual(second.blocks.count, 5)
        XCTAssertEqual(second.blocks[0], .thinking("thinking..."))
        XCTAssertEqual(second.blocks[1], .toolCall(name: "bash", arguments: #"{"command":"ls"}"#))
        XCTAssertEqual(second.blocks[2], .text("**done**"))
        XCTAssertEqual(second.blocks[3], .image(mime: "image/jpeg", url: "/api/v1/sessions/sess-1/images/m2/3"))
        XCTAssertEqual(second.blocks[4], .unknown(type: "mystery"))

        let note = snapshot.messages[2]
        XCTAssertEqual(note.role, .note)
        XCTAssertEqual(note.customType, "subagent-notify")
        XCTAssertEqual(note.text, "subagent done")
        XCTAssertEqual(snapshot.messages[3].role, .compaction)
        XCTAssertEqual(snapshot.messages[4].role, .other("futureRole"))

        let cards = snapshot.cards
        XCTAssertEqual(cards.ask.count, 1)
        XCTAssertEqual(cards.ask[0].toolCallId, "call-1")
        XCTAssertEqual(cards.ask[0].at, 1_700_000_002_000)
        XCTAssertEqual(cards.ask[0].questions.count, 1)
        XCTAssertEqual(cards.ask[0].questions[0].question, "Pick one")
        XCTAssertEqual(cards.ask[0].questions[0].header, "Choice")
        XCTAssertFalse(cards.ask[0].questions[0].multiSelect)
        XCTAssertEqual(cards.ask[0].questions[0].options, [
            AskOption(label: "A", description: "first", hasPreview: false),
            AskOption(label: "B", description: "", hasPreview: true),
        ])

        XCTAssertEqual(cards.approval?.id, "pend-1")
        XCTAssertEqual(cards.approval?.pid, 1234)
        XCTAssertEqual(cards.approval?.reason, "risky")
        XCTAssertEqual(cards.approval?.command, "rm -rf build")
        XCTAssertEqual(cards.approval?.timeoutMs, 120000)

        XCTAssertEqual(cards.queue.count, 2)
        XCTAssertEqual(cards.queue[0].i, 0)
        XCTAssertEqual(cards.queue[0].text, "next task")
        XCTAssertFalse(cards.queue[0].image)
        XCTAssertEqual(cards.queue[1].at, 1_700_000_004_000)
        XCTAssertTrue(cards.queue[1].image)

        XCTAssertEqual(cards.todos.count, 3)
        XCTAssertEqual(cards.todos[0].id, 1)
        XCTAssertEqual(cards.todos[0].status, .inProgress)
        XCTAssertEqual(cards.todos[0].activeForm, "Writing tests")
        XCTAssertEqual(cards.todos[1].status, .completed)
        XCTAssertEqual(cards.todos[1].activeForm, "Shipping")
        XCTAssertEqual(cards.todos[1].blockedBy, [1])
        XCTAssertEqual(cards.todos[2].status, .deleted)

        XCTAssertEqual(cards.bg.count, 1)
        XCTAssertEqual(cards.bg[0].id, "task-1")
        XCTAssertEqual(cards.bg[0].name, "build")
        XCTAssertTrue(cards.bg[0].isRunning)
        XCTAssertEqual(cards.bg[0].command, "swift build")
        XCTAssertEqual(cards.bg[0].outputPath, "/tmp/out.log")
        XCTAssertEqual(cards.bg[0].startTime, 1_700_000_000_000)
        XCTAssertNil(cards.bg[0].exitCode)

        XCTAssertEqual(cards.workflows.count, 1)
        let workflow = cards.workflows[0]
        XCTAssertEqual(workflow.name, "release")
        XCTAssertEqual(workflow.state, "running")
        XCTAssertEqual(workflow.phase, "test")
        XCTAssertEqual(workflow.history, [WorkflowPhase(phase: "build", after: 0), WorkflowPhase(phase: "test", after: 1)])
        XCTAssertEqual(workflow.tokens, 350)
        XCTAssertEqual(workflow.cost, 0.025)
        XCTAssertEqual(workflow.ms, 7500)
        XCTAssertEqual(workflow.agents.count, 2)
        XCTAssertEqual(workflow.agents[0].label, "builder")
        XCTAssertEqual(workflow.agents[0].model, "gpt:high")
        XCTAssertEqual(workflow.agents[0].tokens, 150)
        XCTAssertEqual(workflow.agents[0].cost, 0.02)
        XCTAssertEqual(workflow.agents[0].ms, 5000)
        XCTAssertEqual(workflow.agents[1].model, "provider/m")
        XCTAssertEqual(workflow.agents[1].tokens, 200)
        XCTAssertEqual(workflow.agents[1].ms, 2500)

        XCTAssertEqual(cards.subagents.count, 2)
        XCTAssertEqual(cards.subagents[0].id, "run-1")
        XCTAssertTrue(cards.subagents[0].active)
        XCTAssertEqual(cards.subagents[0].agent, "worker")
        XCTAssertEqual(cards.subagents[0].task, "fix bug")
        XCTAssertEqual(cards.subagents[0].lastTool, "bash ls")
        XCTAssertEqual(cards.subagents[0].tokens, 500)
        XCTAssertEqual(cards.subagents[0].turns, 3)
        XCTAssertEqual(cards.subagents[0].step, 1)
        XCTAssertEqual(cards.subagents[0].stepCount, 2)
        XCTAssertEqual(cards.subagents[1].id, "run-2")
        XCTAssertFalse(cards.subagents[1].active)
        XCTAssertEqual(cards.subagents[1].agent, "reviewer")
    }

    func testSubagentWorkflowRelationDecoding() throws {
        let run = try decode(SubagentRun.self,
                             #"{"state":"running","active":true,"agent":"worker","task":"review","workflowId":"wf-1","workflowRelation":"parallel"}"#)
        XCTAssertEqual(run.workflowId, "wf-1")
        XCTAssertEqual(run.workflowRelation, "parallel")
        let plain = try decode(SubagentRun.self, #"{"state":"running"}"#)
        XCTAssertNil(plain.workflowId)
        XCTAssertNil(plain.workflowRelation)
    }

    func testToolCallArgumentsObjectSerializedToString() throws {
        let block = try decode(MessageBlock.self, #"{"type":"tool_call","name":"x","arguments":{"b":2,"a":"hi"}}"#)
        XCTAssertEqual(block, .toolCall(name: "x", arguments: #"{"a":"hi","b":2}"#))
    }

    func testMessageBlockRoundtrip() throws {
        let blocks: [MessageBlock] = [
            .text("hello"),
            .thinking("hmm"),
            .toolCall(name: "bash", arguments: #"{"command":"ls"}"#),
            .image(mime: "image/png", url: "/api/v1/sessions/s/images/m/3"),
            .unknown(type: "audio"),
        ]
        let message = Message(
            id: "m1",
            role: .assistant,
            timestamp: 123,
            name: "agent",
            isError: false,
            customType: "note-type",
            text: "text",
            blocks: blocks
        )
        let encoded = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(Message.self, from: encoded)
        XCTAssertEqual(decoded, message)
    }

    func testMessageRoleTolerantDecoding() throws {
        let roles: [(String, MessageRole)] = [
            ("user", .user),
            ("assistant", .assistant),
            ("tool", .tool),
            ("toolResult", .tool),
            ("tool_result", .tool),
            ("system", .system),
            ("note", .note),
            ("compaction", .compaction),
            ("weird", .other("weird")),
        ]
        for (raw, expected) in roles {
            let message = try decode(Message.self, #"{"id":"x","role":"\#(raw)","blocks":[]}"#)
            XCTAssertEqual(message.role, expected, "role \(raw)")
        }
        let missingRole = try decode(Message.self, #"{"id":"x"}"#)
        XCTAssertEqual(missingRole.role, .other(""))
        XCTAssertEqual(missingRole.blocks, [])
        XCTAssertFalse(missingRole.isError)
    }

    func testMessageStopReasonAndElapsedDecoding() throws {
        let done = try decode(Message.self, #"{"id":"a1","role":"assistant","blocks":[],"stopReason":"stop","elapsedMs":9000}"#)
        XCTAssertEqual(done.stopReason, "stop")
        XCTAssertEqual(done.elapsedMs, 9000)
        let running = try decode(Message.self, #"{"id":"a2","role":"assistant","blocks":[],"stopReason":"toolUse"}"#)
        XCTAssertEqual(running.stopReason, "toolUse")
        XCTAssertNil(running.elapsedMs)
        let legacy = try decode(Message.self, #"{"id":"a3","role":"assistant","blocks":[]}"#)
        XCTAssertNil(legacy.stopReason)
        XCTAssertNil(legacy.elapsedMs)
    }

    func testMessageStructuredNoteDetailsDecoding() throws {
        let bg = try decode(Message.self, #"""
        {"id":"n1","role":"note","customType":"background-task-notification","text":"bg",
         "blocks":[],"details":{"status":"completed","name":"build","id":"b1",
         "exitCode":0,"startTime":1000,"endTime":8000,"durationMs":7000,
         "outputPath":"out.log","command":"make","error":"","extra":"ignored"}}
        """#)
        guard case .backgroundTask(let details)? = bg.details else {
            return XCTFail("expected backgroundTask details")
        }
        XCTAssertEqual(details.status, "completed")
        XCTAssertEqual(details.name, "build")
        XCTAssertEqual(details.id, "b1")
        XCTAssertEqual(details.exitCode, 0)
        XCTAssertEqual(details.startTime, 1000)
        XCTAssertEqual(details.endTime, 8000)
        XCTAssertEqual(details.durationMs, 7000)
        XCTAssertEqual(details.resolvedDurationMs, 7000)
        XCTAssertEqual(details.outputPath, "out.log")
        XCTAssertEqual(details.command, "make")
        XCTAssertEqual(details.error, "")

        // durationMs missing (older payloads) derives from endTime - startTime.
        let derived = try decode(Message.self,
                                 #"{"id":"n2","role":"note","details":{"startTime":2000,"endTime":9000}}"#)
        guard case .backgroundTask(let derivedDetails)? = derived.details else {
            return XCTFail("expected backgroundTask details")
        }
        XCTAssertNil(derivedDetails.durationMs)
        XCTAssertEqual(derivedDetails.resolvedDurationMs, 7000)

        let sub = try decode(Message.self, #"""
        {"id":"n3","role":"note","customType":"subagent-notify","text":"done",
         "details":{"runs":[{"agent":"worker","status":"completed","durationMs":7300,"sessionValue":"leak"},"bad",{"agent":"x"}]}}
        """#)
        guard case .subagentNotify(let subDetails)? = sub.details else {
            return XCTFail("expected subagentNotify details")
        }
        XCTAssertEqual(subDetails.runs.count, 2)
        XCTAssertEqual(subDetails.runs[0].agent, "worker")
        XCTAssertEqual(subDetails.runs[0].status, "completed")
        XCTAssertEqual(subDetails.runs[0].durationMs, 7300)
        XCTAssertEqual(subDetails.runs[1].agent, "x")
        XCTAssertNil(subDetails.runs[1].durationMs)

        let intercom = try decode(Message.self, #"""
        {"id":"n3b","role":"note","customType":"intercom_message","text":"raw",
         "details":{"fromName":"peer","fromCwd":"/repo","messageId":"mid",
                    "bodyText":"Pick one\n\n- A\n- B","replyCommand":"intercom({ action: \"reply\" })",
                    "expectsReply":true,"replied":true,"unknownKey":"leak"}}
        """#)
        guard case .intercom(let intercomDetails)? = intercom.details else {
            return XCTFail("expected intercom details")
        }
        XCTAssertEqual(intercomDetails.fromName, "peer")
        XCTAssertEqual(intercomDetails.fromCwd, "/repo")
        XCTAssertEqual(intercomDetails.messageId, "mid")
        XCTAssertEqual(intercomDetails.bodyText, "Pick one\n\n- A\n- B")
        XCTAssertEqual(intercomDetails.replyCommand, "intercom({ action: \"reply\" })")
        XCTAssertTrue(intercomDetails.expectsReply)
        XCTAssertTrue(intercomDetails.replied)
        let intercomRoundtrip = try JSONDecoder().decode(
            Message.self, from: try JSONEncoder().encode(intercom)
        )
        XCTAssertEqual(intercomRoundtrip, intercom)
        // Historical details without `replied` must default to false.
        let legacyIntercom = try decode(Message.self, #"""
        {"id":"n3c","role":"note","customType":"intercom_message","text":"raw",
         "details":{"fromName":"peer","messageId":"mid","expectsReply":true}}
        """#)
        guard case .intercom(let legacyDetails)? = legacyIntercom.details else {
            return XCTFail("expected intercom details")
        }
        XCTAssertTrue(legacyDetails.expectsReply)
        XCTAssertFalse(legacyDetails.replied)

        // Absent / null / malformed details must never fail Message decoding.
        let missing = try decode(Message.self, #"{"id":"n4","role":"note","text":"plain"}"#)
        XCTAssertNil(missing.details)
        let nullDetails = try decode(Message.self, #"{"id":"n5","role":"note","details":null}"#)
        XCTAssertNil(nullDetails.details)
        let badType = try decode(Message.self, #"{"id":"n6","role":"note","details":"oops"}"#)
        XCTAssertNil(badType.details)
        let badFields = try decode(Message.self, #"{"id":"n7","role":"note","details":{"status":{"a":1},"exitCode":"oops","durationMs":"bad","startTime":"-5"}}"#)
        guard case .backgroundTask(let badDetails)? = badFields.details else {
            return XCTFail("expected lenient backgroundTask details")
        }
        XCTAssertNil(badDetails.status)
        XCTAssertNil(badDetails.exitCode)
        XCTAssertNil(badDetails.durationMs)
        XCTAssertEqual(badDetails.startTime, -5)
        XCTAssertNil(badDetails.resolvedDurationMs)

        let roundtrip = try JSONDecoder().decode(
            Message.self, from: try JSONEncoder().encode(bg)
        )
        XCTAssertEqual(roundtrip, bg)
    }

    func testCardsLenientDecoding() throws {
        let json = #"""
        {
          "ask": [1, {"toolCallId": "ok", "questions": [{"question": "Q", "options": [{"label": "L"}, 7]}]}],
          "approval": "not-an-object",
          "queue": {"items": [{"i": 5, "text": "q"}], "pending": true, "armed": false},
          "todos": [{"id": "2", "subject": "S", "status": 9, "blockedBy": ["1", 2]}],
          "bg": null,
          "workflows": [42],
          "subagents": {}
        }
        """#
        let cards = try decode(Cards.self, json)
        XCTAssertEqual(cards.ask.count, 1)
        XCTAssertEqual(cards.ask[0].toolCallId, "ok")
        XCTAssertEqual(cards.ask[0].questions.count, 1)
        XCTAssertEqual(cards.ask[0].questions[0].options.count, 1)
        XCTAssertNil(cards.approval)
        XCTAssertEqual(cards.queue, [QueueItem(i: 5, text: "q", at: 0, image: false)])
        XCTAssertEqual(cards.todos.count, 1)
        XCTAssertEqual(cards.todos[0].id, 2)
        XCTAssertEqual(cards.todos[0].status, .pending)
        XCTAssertEqual(cards.todos[0].blockedBy, [1, 2])
        XCTAssertTrue(cards.bg.isEmpty)
        XCTAssertTrue(cards.workflows.isEmpty)
        XCTAssertTrue(cards.subagents.isEmpty)
    }

    func testCardsDefaultsWhenMissingOrNull() throws {
        let empty = try decode(Cards.self, "{}")
        XCTAssertEqual(empty, Cards())
        let nulled = try decode(Cards.self, #"{"ask":null,"approval":null,"queue":null,"todos":null,"bg":null,"workflows":null,"subagents":null}"#)
        XCTAssertEqual(nulled, Cards())
    }

    func testSnapshotToleratesMissingSections() throws {
        let snapshot = try decode(SessionSnapshot.self, #"{"cursor": 7, "messages": [{"id":"m1"}, null], "cards": "bad"}"#)
        XCTAssertEqual(snapshot.cursor, "7")
        XCTAssertEqual(snapshot.session, SessionInfo())
        XCTAssertEqual(snapshot.runtime, RuntimeInfo())
        XCTAssertEqual(snapshot.cards, Cards())
        XCTAssertEqual(snapshot.messages.count, 1)
        XCTAssertEqual(snapshot.messages[0].id, "m1")
    }

    func testMessagePageDecoding() throws {
        let page = try decode(MessagePage.self, Fixtures.messagePageJSON)
        XCTAssertEqual(page.messages.map(\.id), ["m1", "m2"])
        XCTAssertEqual(page.nextBefore, "m1")
        XCTAssertEqual(page.total, 42)

        let tail = try decode(MessagePage.self, #"{"messages": [], "nextBefore": null, "total": 0}"#)
        XCTAssertNil(tail.nextBefore)
        XCTAssertEqual(tail.total, 0)

        let missingTotal = try decode(MessagePage.self, #"{"messages": [{"id":"m"}], "nextBefore": ""}"#)
        XCTAssertNil(missingTotal.nextBefore)
        XCTAssertEqual(missingTotal.total, 1)

        let anchored = try decode(
            MessagePage.self,
            #"{"messages": [{"id":"m"}], "nextBefore": "p", "nextAfter": "n", "total": 3}"#
        )
        XCTAssertEqual(anchored.nextBefore, "p")
        XCTAssertEqual(anchored.nextAfter, "n")
        let legacy = try decode(
            MessagePage.self,
            #"{"messages": [], "nextBefore": null, "total": 0}"#
        )
        XCTAssertNil(legacy.nextAfter)

        let outline = try decode(
            SessionInputsResponse.self,
            #"{"inputs": [{"id":"u1","preview":"hello","hasImage":false,"truncated":true}, {"id":"u2"}], "total": 2}"#
        )
        XCTAssertEqual(outline.total, 2)
        XCTAssertEqual(outline.inputs.map(\.id), ["u1", "u2"])
        XCTAssertTrue(outline.inputs[0].truncated)
        XCTAssertFalse(outline.inputs[1].hasImage)
        XCTAssertEqual(outline.inputs[1].preview, "")
    }

    func testDecodesProjectsAndSessionsLeniently() throws {
        let projects = try decode(ProjectsResponse.self, Fixtures.projectsJSON).projects
        XCTAssertEqual(projects.count, 2)
        XCTAssertEqual(projects[0].path, "/Users/demo/proj")
        XCTAssertEqual(projects[0].name, "proj")
        XCTAssertEqual(projects[0].shortPath, "~/proj")
        XCTAssertTrue(projects[0].live)
        XCTAssertEqual(projects[0].sessionId, "sess-1")
        XCTAssertEqual(projects[0].sessionIds, ["sess-1"])
        XCTAssertEqual(projects[1].name, "idle")
        XCTAssertEqual(projects[1].shortPath, "/Users/demo/idle")
        XCTAssertFalse(projects[1].live)
        XCTAssertNil(projects[1].sessionId)
        XCTAssertEqual(projects[1].sessionIds, [])

        struct SessionsEnvelope: Decodable {
            let sessions: [SessionSummary]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.sessions = c.lossyArray(SessionSummary.self, forKey: .sessions)
            }
            enum CodingKeys: String, CodingKey { case sessions }
        }
        let sessions = try decode(SessionsEnvelope.self, Fixtures.sessionsJSON).sessions
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].id, "sess-1")
        XCTAssertEqual(sessions[0].port, 8012)
        XCTAssertEqual(sessions[0].updatedAt, "2025-01-01T00:00:00Z")
        XCTAssertEqual(sessions[0].messageCount, 12)
        XCTAssertEqual(sessions[1].live, false)
        XCTAssertNil(sessions[1].port)
        XCTAssertEqual(sessions[1].updatedAt, "1700000000")
        XCTAssertEqual(sessions[1].messageCount, 3)
    }

    func testProjectsResponseDecodingAndDefaults() throws {
        let page = try decode(ProjectsResponse.self, Fixtures.projectsPageJSON)
        XCTAssertEqual(page.projects.count, 2)
        XCTAssertEqual(page.projects[0].sessionId, "sess-1")
        XCTAssertEqual(page.projects[0].sessionIds, ["sess-1", "sess-1b"])
        XCTAssertEqual(page.projects[1].sessionId, "sess-2")
        XCTAssertEqual(page.projects[1].sessionIds, ["sess-2"])
        XCTAssertEqual(page.total, 12)
        XCTAssertEqual(page.hidden, 10)
        XCTAssertTrue(page.hasMore)
        XCTAssertEqual(page.nextOffset, 2)
        XCTAssertEqual(page.roots, ["/Users/demo", "/Users/demo/extra"])
        XCTAssertEqual(page.tempSessions.count, 1)
        XCTAssertEqual(page.tempSessions[0].id, "temp-1")
        XCTAssertEqual(page.tempSessions[0].cwd, "/tmp/pi-temp")
        XCTAssertEqual(page.tempSessions[0].project, "/tmp/pi-temp")
        XCTAssertEqual(page.tempSessions[0].shortPath, "tmp/pi-temp")
        XCTAssertEqual(page.tempSessions[0].title, "Temp work")

        let defaults = try decode(ProjectsResponse.self, #"{"projects":[{"path":"/Users/demo/only"}]}"#)
        XCTAssertEqual(defaults.projects.count, 1)
        XCTAssertEqual(defaults.total, 1)
        XCTAssertEqual(defaults.hidden, 0)
        XCTAssertFalse(defaults.hasMore)
        XCTAssertNil(defaults.nextOffset)
        XCTAssertTrue(defaults.roots.isEmpty)
        XCTAssertTrue(defaults.tempSessions.isEmpty)

        let empty = try decode(ProjectsResponse.self, #"{}"#)
        XCTAssertTrue(empty.projects.isEmpty)
        XCTAssertEqual(empty.total, 0)
        XCTAssertEqual(empty.hidden, 0)
        XCTAssertFalse(empty.hasMore)
        XCTAssertNil(empty.nextOffset)
        XCTAssertTrue(empty.roots.isEmpty)
        XCTAssertTrue(empty.tempSessions.isEmpty)
    }

    func testDecodesQueueSuggestionsHistoryBgLog() throws {
        let queue = try decode(Queue.self, Fixtures.queueJSON)
        XCTAssertEqual(queue.items.count, 2)
        XCTAssertEqual(queue.items[0].i, 0)
        XCTAssertEqual(queue.items[0].text, "queued one")
        XCTAssertEqual(queue.items[0].at, 1_700_000_000_000)
        XCTAssertFalse(queue.items[0].image)
        XCTAssertTrue(queue.items[1].image)
        XCTAssertTrue(queue.pending)
        XCTAssertFalse(queue.armed)

        let emptyQueue = try decode(Queue.self, "{}")
        XCTAssertTrue(emptyQueue.items.isEmpty)
        XCTAssertFalse(emptyQueue.pending)
        XCTAssertTrue(emptyQueue.armed)

        struct SuggestionsEnvelope: Decodable {
            let items: [Suggestion]
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                self.items = c.lossyArray(Suggestion.self, forKey: .items)
            }
            enum CodingKeys: String, CodingKey { case items }
        }
        let suggestions = try decode(SuggestionsEnvelope.self, Fixtures.suggestionsJSON).items
        XCTAssertEqual(suggestions.count, 2)
        XCTAssertEqual(suggestions[0], Suggestion(text: "/model", desc: "provider/model", current: true))
        XCTAssertEqual(suggestions[1].text, "/help")
        XCTAssertFalse(suggestions[1].current)

        let history = try decode(History.self, Fixtures.historyJSON)
        XCTAssertEqual(history.items, ["first prompt", "second prompt", "42"])

        let bgLog = try decode(BgLog.self, Fixtures.bgLogJSON)
        XCTAssertTrue(bgLog.ok)
        XCTAssertEqual(bgLog.id, "task-1")
        XCTAssertEqual(bgLog.text, "line one\nline two\n")
        let failed = try decode(BgLog.self, #"{"ok":false,"error":"boom"}"#)
        XCTAssertFalse(failed.ok)
        XCTAssertEqual(failed.msg, "boom")
    }

    func testDecodesActionResultPairMeHealth() throws {
        let action = try decode(ActionResult.self, #"{"ok":true,"msg":"已发送","extra":{"x":1}}"#)
        XCTAssertTrue(action.ok)
        XCTAssertEqual(action.msg, "已发送")
        XCTAssertNil(action.sessionId)

        let entered = try decode(ActionResult.self, #"{"ok":true,"sessionId":"sess-9"}"#)
        XCTAssertTrue(entered.ok)
        XCTAssertEqual(entered.sessionId, "sess-9")
        XCTAssertEqual(entered.msg, "")

        let failed = try decode(ActionResult.self, #"{"ok":false,"error":"bad"}"#)
        XCTAssertFalse(failed.ok)
        XCTAssertEqual(failed.msg, "bad")

        let pair = try decode(PairResponse.self, Fixtures.pairJSON)
        XCTAssertEqual(pair, PairResponse(deviceToken: "dev-token-1", deviceId: "dev-1", name: "iPhone", caps: "full"))

        let me = try decode(MeResponse.self, Fixtures.meJSON)
        XCTAssertEqual(me.id, "dev-1")
        XCTAssertEqual(me.name, "iPhone")
        XCTAssertEqual(me.caps, "full")
        XCTAssertEqual(me.version, "1")
        XCTAssertTrue(me.canWrite)
        XCTAssertTrue(me.pushEnabled)
        let readOnly = try decode(MeResponse.self, #"{"id":"x","caps":"readonly"}"#)
        XCTAssertFalse(readOnly.canWrite)
        XCTAssertFalse(readOnly.pushEnabled)

        let health = try decode(HealthResponse.self, Fixtures.healthJSON)
        XCTAssertEqual(health, HealthResponse(ok: true, version: "1"))
    }

    func testDecodesDevicesLeniently() throws {
        let response = try decode(DevicesResponse.self, Fixtures.devicesJSON)
        XCTAssertEqual(response.devices.count, 2)
        let first = response.devices[0]
        XCTAssertEqual(first.id, "dev-1")
        XCTAssertEqual(first.name, "iPhone")
        XCTAssertEqual(first.caps, "full")
        XCTAssertEqual(first.createdAt, 1700000000000)
        XCTAssertTrue(first.current)
        XCTAssertTrue(first.canWrite)
        let second = response.devices[1]
        XCTAssertEqual(second.id, "dev-2")
        XCTAssertEqual(second.name, "")
        XCTAssertEqual(second.caps, "readonly")
        XCTAssertEqual(second.createdAt, 1700000001000)
        XCTAssertFalse(second.current)
        XCTAssertFalse(second.canWrite)

        let minimal = try decode(DeviceInfo.self, #"{"id":"d"}"#)
        XCTAssertEqual(minimal, DeviceInfo(id: "d", name: "", caps: "", createdAt: nil, current: false))

        let caps = try decode(DeviceCapsResponse.self, Fixtures.deviceCapsJSON)
        XCTAssertTrue(caps.ok)
        XCTAssertEqual(caps.device?.id, "dev-2")
        XCTAssertEqual(caps.device?.caps, "readonly")
        let capsWithoutDevice = try decode(DeviceCapsResponse.self, #"{"ok":true}"#)
        XCTAssertTrue(capsWithoutDevice.ok)
        XCTAssertNil(capsWithoutDevice.device)
    }

    func testActionPayloadEncodingAndDecoding() throws {
        let answer = ActionPayload.answer(
            toolCallId: "call-1",
            cancel: false,
            answers: [AskAnswer(questionIndex: 0, optionIndexes: [0], text: "")]
        )
        let answerData = try JSONEncoder().encode(answer)
        let answerObject = try XCTUnwrap(JSONSerialization.jsonObject(with: answerData) as? [String: Any])
        XCTAssertEqual(answerObject["toolCallId"] as? String, "call-1")
        XCTAssertEqual(answerObject["cancel"] as? Bool, false)
        let answers = try XCTUnwrap(answerObject["answers"] as? [[String: Any]])
        XCTAssertEqual(answers.count, 1)
        XCTAssertEqual(answers[0]["questionIndex"] as? Int, 0)
        XCTAssertEqual(answers[0]["optionIndexes"] as? [Int], [0])
        XCTAssertEqual(answers[0]["text"] as? String, "")
        XCTAssertNil(answerObject["id"])
        XCTAssertNil(answerObject["text"])
        XCTAssertNil(answerObject["i"])
        XCTAssertNil(answerObject["d"])

        let bgkill = try JSONEncoder().encode(ActionPayload.bgkill(id: "task-1"))
        let bgkillObject = try XCTUnwrap(JSONSerialization.jsonObject(with: bgkill) as? [String: Any])
        XCTAssertEqual(bgkillObject["id"] as? String, "task-1")
        XCTAssertEqual(bgkillObject.count, 1)

        let text = try JSONEncoder().encode(ActionPayload.text("hello"))
        let textObject = try XCTUnwrap(JSONSerialization.jsonObject(with: text) as? [String: Any])
        XCTAssertEqual(textObject["text"] as? String, "hello")
        XCTAssertEqual(textObject.count, 1)

        let index = try JSONEncoder().encode(ActionPayload.index(2))
        let indexObject = try XCTUnwrap(JSONSerialization.jsonObject(with: index) as? [String: Any])
        XCTAssertEqual(indexObject["i"] as? Int, 2)

        let move = try JSONEncoder().encode(ActionPayload.move(i: 1, d: -1))
        let moveObject = try XCTUnwrap(JSONSerialization.jsonObject(with: move) as? [String: Any])
        XCTAssertEqual(moveObject["i"] as? Int, 1)
        XCTAssertEqual(moveObject["d"] as? Int, -1)
        XCTAssertEqual(moveObject.count, 2)
    }

    func testTodoStatusAliases() {
        XCTAssertEqual(TodoStatus(rawValue: "pending"), .pending)
        XCTAssertEqual(TodoStatus(rawValue: "in_progress"), .inProgress)
        XCTAssertEqual(TodoStatus(rawValue: "in-progress"), .inProgress)
        XCTAssertEqual(TodoStatus(rawValue: "completed"), .completed)
        XCTAssertEqual(TodoStatus(rawValue: "deleted"), .deleted)
        XCTAssertEqual(TodoStatus(rawValue: "custom"), .other("custom"))
        XCTAssertEqual(TodoStatus(rawValue: ""), .pending)
    }

    func testDecodesBackendNormalizedCards() throws {
        let json = #"""
        {
          "ask": [{"toolCallId": "call-2", "questions": [{"header": "", "question": "Q", "multiSelect": false, "options": [{"label": "A", "description": ""}]}], "at": 1700}],
          "approval": {"id": "p", "command": "ls", "reason": "r", "at": 1, "timeoutMs": 120000},
          "queue": [{"i": 0, "text": "q", "at": 1700000000000}],
          "todos": [{"id": 1, "subject": "S", "status": "in_progress", "active": "Doing", "blocked": [2]}],
          "bg": [{"id": "t1", "name": "n", "status": "running", "startTime": 10, "endTime": 0, "error": ""}],
          "workflows": [{"name": "wf", "state": "running", "phase": "p", "history": [{"phase": "p", "after": 0}], "agents": [{"label": "a", "state": "running", "model": "prov/m", "tokens": 0, "cost": 0.0, "ms": 5000}], "tokens": 0, "cost": 0.0, "ms": 0}],
          "subagents": [{"active": true, "state": "running", "agent": "worker", "task": "", "lastTool": "", "tokens": 0, "cost": 0.0, "turns": 0, "tools": 0, "step": 1, "stepCount": 1, "startTime": 0, "endTime": 0, "ms": 0}]
        }
        """#
        let cards = try decode(Cards.self, json)
        XCTAssertEqual(cards.ask[0].toolCallId, "call-2")
        XCTAssertFalse(cards.ask[0].questions[0].options[0].hasPreview)
        XCTAssertEqual(cards.approval?.command, "ls")
        XCTAssertNil(cards.approval?.pid)
        XCTAssertEqual(cards.queue[0].at, 1_700_000_000_000)
        XCTAssertEqual(cards.todos[0].activeForm, "Doing")
        XCTAssertEqual(cards.todos[0].blockedBy, [2])
        XCTAssertEqual(cards.bg[0].name, "n")
        XCTAssertEqual(cards.bg[0].command, "")
        XCTAssertNil(cards.bg[0].exitCode)
        XCTAssertEqual(cards.workflows[0].agents[0].model, "prov/m")
        XCTAssertNil(cards.subagents[0].id)
        XCTAssertTrue(cards.subagents[0].active)
    }

    func testSubagentDetailDecodesTranscriptAndDefaults() throws {
        let detail = try decode(SubagentDetail.self, #"""
        {
          "run": {"id": "run-1", "state": "running", "agent": "worker", "task": "check"},
          "messages": [
            {"id": "m1", "role": "assistant", "blocks": [
              {"type": "thinking", "text": "plan"},
              {"type": "tool_call", "name": "bash", "arguments": "{\"command\":\"ls\"}"}
            ]},
            {"id": "m2", "role": "tool", "name": "bash", "blocks": [
              {"type": "text", "text": "a.txt"}
            ]}
          ],
          "totalMessages": 2,
          "truncated": false,
          "hasTranscript": true
        }
        """#)
        XCTAssertEqual(detail.run.id, "run-1")
        XCTAssertEqual(detail.messages.count, 2)
        XCTAssertEqual(detail.messages[0].blocks[0], .thinking("plan"))
        XCTAssertEqual(detail.messages[1].role, .tool)
        XCTAssertEqual(detail.totalMessages, 2)
        XCTAssertFalse(detail.truncated)
        XCTAssertTrue(detail.hasTranscript)

        let minimal = try decode(SubagentDetail.self, #"{"run":{"state":"running"}}"#)
        XCTAssertTrue(minimal.messages.isEmpty)
        XCTAssertEqual(minimal.totalMessages, 0)
        XCTAssertFalse(minimal.hasTranscript)
    }

    func testSubagentActiveDerivedFromState() throws {
        let running = try decode(SubagentRun.self, #"{"state":"running"}"#)
        XCTAssertTrue(running.active)
        XCTAssertEqual(running.step, 1)
        XCTAssertEqual(running.stepCount, 1)
        let done = try decode(SubagentRun.self, #"{"state":"completed","active":true}"#)
        XCTAssertTrue(done.active)
        let queued = try decode(SubagentRun.self, #"{"state":"queued"}"#)
        XCTAssertTrue(queued.active)
        let failed = try decode(SubagentRun.self, #"{"state":"failed"}"#)
        XCTAssertFalse(failed.active)
    }

    func testSessionInfoDecodesRunPhaseTrustResourcesBranching() throws {
        let info = try decode(SessionInfo.self, """
        {"id":"s1","cwd":"/p","project":"p","title":"t","live":true,"busy":true,
         "activity":"bash","activityKind":"tool","liveText":"决定先检查文件","liveTextPlaceholder":true,
         "liveBody":"第一行\\n第二行","liveToolText":"out 1\\nout 2","model":"m","thinking":"high",
         "queued":0,"pending":false,"caps":"full","usage":{"input":1,"output":2},
         "runPhase":"compacting","busySinceMs":1700000000123,"trusted":false,
         "resources":{"tools":3,"toolsAvailable":4,"commands":6,"skills":1,"prompts":2},
         "branching":{"count":2,"points":["a1"],"summaries":1}}
        """)
        XCTAssertEqual(info.runPhase, "compacting")
        XCTAssertEqual(info.busySinceMs, 1700000000123)
        XCTAssertEqual(info.effectiveRunPhase, "compacting")
        XCTAssertEqual(info.trusted, false)
        XCTAssertEqual(info.liveText, "决定先检查文件")
        XCTAssertTrue(info.liveTextPlaceholder)
        XCTAssertEqual(info.liveBody, "第一行\n第二行")
        XCTAssertEqual(info.liveToolText, "out 1\nout 2")
        XCTAssertEqual(info.resources, SessionResources(tools: 3, toolsAvailable: 4, commands: 6, skills: 1, prompts: 2))
        XCTAssertEqual(info.branching, SessionBranching(count: 2, points: ["a1"], summaries: 1))

        // Older servers omit the new fields: decode leniently and derive phase from busy.
        let legacy = try decode(SessionInfo.self, """
        {"id":"s1","cwd":"/p","project":"p","title":"t","live":true,"busy":true,
         "activity":"","activityKind":"","model":"m","thinking":"","queued":0,
         "pending":false,"caps":"full","usage":{"input":0,"output":0}}
        """)
        XCTAssertNil(legacy.runPhase)
        XCTAssertNil(legacy.busySinceMs)
        XCTAssertNil(legacy.trusted)
        XCTAssertNil(legacy.liveText)
        XCTAssertFalse(legacy.liveTextPlaceholder)
        XCTAssertNil(legacy.liveBody)
        XCTAssertNil(legacy.liveToolText)
        XCTAssertNil(legacy.resources)
        XCTAssertNil(legacy.branching)
        XCTAssertEqual(legacy.effectiveRunPhase, "running")
        let idle = try decode(SessionInfo.self, #"{"id":"s","busy":false,"caps":"full"}"#)
        XCTAssertEqual(idle.effectiveRunPhase, "idle")
    }

    func testMessageCompactionMetadataDecoding() throws {
        let compaction = try decode(Message.self, """
        {"id":"c1","role":"compaction","timestamp":1,
         "blocks":[{"type":"text","text":"## Goal\\n- compacted"}],
         "compaction":{"kind":"compaction","tokensBefore":42000,
                       "firstKeptEntryId":"m2","unknownField":true}}
        """)
        XCTAssertEqual(compaction.role, .compaction)
        XCTAssertEqual(compaction.compaction, CompactionInfo(kind: "compaction", tokensBefore: 42000, firstKeptEntryId: "m2"))
        XCTAssertEqual(compaction.plainText, "## Goal\n- compacted")
        let branch = try decode(Message.self, """
        {"id":"b1","role":"compaction","timestamp":2,
         "blocks":[],"compaction":{"kind":"branchSummary","fromId":"a1"}}
        """)
        XCTAssertEqual(branch.compaction, CompactionInfo(kind: "branchSummary", fromId: "a1"))
        // Legacy compaction rows have no compaction metadata and still decode.
        let legacy = try decode(Message.self, #"{"id":"c0","role":"compaction","timestamp":0,"blocks":[]}"#)
        XCTAssertNil(legacy.compaction)
    }

    func testSuggestionGroupDecoding() throws {
        let grouped = try decode(Suggestion.self, #"{"text":"/review","desc":"Review","current":false,"group":"prompt"}"#)
        XCTAssertEqual(grouped.group, "prompt")
        let legacy = try decode(Suggestion.self, #"{"text":"/compact","desc":"compact","current":false}"#)
        XCTAssertNil(legacy.group)
    }
    func testAskDecisionDetailsDecoding() throws {
        let message = try decode(Message.self, #"{"id":"ask-t","role":"note","timestamp":1,"customType":"ask_user_question_result","blocks":[{"type":"text","text":"answered"}],"details":{"cancelled":false,"answers":[{"questionIndex":0,"question":"Pick one","kind":"option","answer":"Option A","notes":"ship it"},{"questionIndex":1,"question":"Pick many","kind":"multi","selected":["X","Y"],"answer":"custom Z"}],"globalNote":"g","unanswered":[2]}}"#)
        guard case .askDecision(let details)? = message.details else {
            return XCTFail("expected askDecision details")
        }
        XCTAssertFalse(details.cancelled)
        XCTAssertEqual(details.answers.count, 2)
        XCTAssertEqual(details.answers[0].answer, "Option A")
        XCTAssertEqual(details.answers[0].notes, "ship it")
        XCTAssertEqual(details.answers[1].selected, ["X", "Y"])
        XCTAssertEqual(details.globalNote, "g")
        XCTAssertEqual(details.unanswered, [2])
    }

    func testProjectDecodesRunningFlagWithDefaultFalse() throws {
        let running = try decode(Project.self, #"{"path":"/p/a","name":"A","shortPath":"/p/a","live":true,"running":true,"sessionId":"s1","sessionIds":["s1"]}"#)
        XCTAssertTrue(running.live)
        XCTAssertTrue(running.running)
        let legacy = try decode(Project.self, #"{"path":"/p/b","name":"B","shortPath":"/p/b","live":false,"sessionId":null,"sessionIds":[]}"#)
        XCTAssertFalse(legacy.running)
    }

    func testPortfolioLineContainsSubdirectory() {
        let line = PortfolioLine(
            id: "core", name: "Core",
            projects: [Project(path: "/tmp/project-a", name: "A")]
        )
        XCTAssertTrue(line.contains(cwd: "/tmp/project-a"))
        XCTAssertTrue(line.contains(cwd: "/tmp/project-a/sub/dir"))
        XCTAssertFalse(line.contains(cwd: "/tmp/project-ab"))
        XCTAssertFalse(line.contains(cwd: ""))
    }

}
