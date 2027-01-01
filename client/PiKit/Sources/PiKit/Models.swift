import Foundation

// MARK: - Projects / sessions

public struct Project: Codable, Sendable, Equatable, Hashable {
    public var path: String
    public var name: String
    public var shortPath: String
    public var live: Bool
    /// Any live session in this project is executing (busy or running background task).
    public var running: Bool
    public var sessionId: String?
    public var sessionIds: [String]

    public init(
        path: String,
        name: String = "",
        shortPath: String = "",
        live: Bool = false,
        running: Bool = false,
        sessionId: String? = nil,
        sessionIds: [String] = []
    ) {
        self.path = path
        self.name = name
        self.shortPath = shortPath
        self.live = live
        self.running = running
        var resolvedIds = sessionIds.filter { !$0.isEmpty }
        if resolvedIds.isEmpty, let sessionId, !sessionId.isEmpty {
            resolvedIds = [sessionId]
        }
        let resolvedSession = sessionId.flatMap { $0.isEmpty ? nil : $0 } ?? resolvedIds.first
        self.sessionId = resolvedSession
        self.sessionIds = resolvedIds
    }

    private enum CodingKeys: String, CodingKey {
        case path, name, shortPath, live, running, sessionId, sessionIds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = container.string(.path)
        let decodedName = container.string(.name)
        let decodedShortPath = container.string(.shortPath)
        let session = container.optionalString(.sessionId).flatMap { $0.isEmpty ? nil : $0 }
        var ids = container.stringArray(.sessionIds).filter { !$0.isEmpty }
        if ids.isEmpty, let session {
            ids = [session]
        }
        self.path = path
        self.name = decodedName.isEmpty
            ? (path as NSString).lastPathComponent
            : decodedName
        self.shortPath = decodedShortPath.isEmpty ? path : decodedShortPath
        self.live = container.bool(.live, default: false)
        self.running = container.bool(.running, default: false)
        self.sessionId = session ?? ids.first
        self.sessionIds = ids
    }
}

public struct TempSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var cwd: String
    public var project: String
    public var shortPath: String
    public var title: String

    public init(
        id: String = "",
        cwd: String = "",
        project: String = "",
        shortPath: String = "",
        title: String = ""
    ) {
        self.id = id
        self.cwd = cwd
        self.project = project
        self.shortPath = shortPath
        self.title = title
    }

    private enum CodingKeys: String, CodingKey {
        case id, cwd, project, shortPath, title
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let cwd = container.string(.cwd)
        let decodedProject = container.string(.project)
        let decodedShortPath = container.string(.shortPath)
        self.id = container.string(.id)
        self.cwd = cwd
        self.project = decodedProject.isEmpty ? cwd : decodedProject
        self.shortPath = decodedShortPath.isEmpty
            ? (cwd.isEmpty ? self.project : cwd)
            : decodedShortPath
        self.title = container.string(.title)
    }
}

public struct ProjectsResponse: Codable, Sendable, Equatable {
    public var projects: [Project]
    public var total: Int
    public var hidden: Int
    public var hasMore: Bool
    public var nextOffset: Int?
    public var roots: [String]
    public var tempSessions: [TempSession]

    public init(
        projects: [Project] = [],
        total: Int? = nil,
        hidden: Int = 0,
        hasMore: Bool? = nil,
        nextOffset: Int? = nil,
        roots: [String] = [],
        tempSessions: [TempSession] = []
    ) {
        self.projects = projects
        self.total = total ?? projects.count
        self.hidden = hidden
        self.hasMore = hasMore ?? (hidden > 0)
        self.nextOffset = nextOffset
        self.roots = roots
        self.tempSessions = tempSessions
    }

    private enum CodingKeys: String, CodingKey {
        case projects, total, hidden, hasMore, nextOffset, roots, tempSessions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let projects = container.lossyArray(Project.self, forKey: .projects)
        let total = container.int(.total, default: projects.count)
        let hidden = container.int(.hidden, default: 0)
        self.projects = projects
        self.total = total
        self.hidden = hidden
        self.hasMore = container.bool(.hasMore, default: hidden > 0)
        self.nextOffset = container.optionalInt(.nextOffset)
        self.roots = container.stringArray(.roots)
        self.tempSessions = container.lossyArray(TempSession.self, forKey: .tempSessions)
    }
}

public struct SessionSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var project: String
    public var cwd: String
    public var title: String
    public var live: Bool
    public var port: Int?
    public var busy: Bool
    /// What a live session is blocked on: "approval" | "ask" | "ui" | "".
    public var waiting: String
    /// Running background-task count reported by the bridge `/state.bg`.
    public var bgRunning: Int
    public var updatedAt: String
    public var messageCount: Int
    /// Project display name; present on `/workbench` rows, empty on `/sessions`.
    public var projectName: String

    public init(
        id: String,
        project: String = "",
        cwd: String = "",
        title: String = "",
        live: Bool = false,
        port: Int? = nil,
        busy: Bool = false,
        waiting: String = "",
        bgRunning: Int = 0,
        updatedAt: String = "",
        messageCount: Int = 0,
        projectName: String = ""
    ) {
        self.id = id
        self.project = project
        self.cwd = cwd
        self.title = title
        self.live = live
        self.port = port
        self.busy = busy
        self.waiting = waiting
        self.bgRunning = bgRunning
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.projectName = projectName
    }

    private enum CodingKeys: String, CodingKey {
        case id, project, cwd, title, live, port, busy, waiting, bgRunning, updatedAt, messageCount, projectName
    }

    /// Background tasks keep the session active even while the agent turn is idle.
    public var hasRunningBackgroundTasks: Bool { bgRunning > 0 }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.string(.id)
        self.project = container.string(.project)
        self.cwd = container.string(.cwd)
        self.title = container.string(.title)
        self.live = container.bool(.live, default: false)
        self.port = container.optionalInt(.port)
        self.busy = container.bool(.busy, default: false)
        self.waiting = container.optionalString(.waiting) ?? ""
        self.bgRunning = container.int(.bgRunning, default: 0)
        self.updatedAt = container.string(.updatedAt)
        self.messageCount = container.int(.messageCount, default: 0)
        self.projectName = container.optionalString(.projectName) ?? ""
    }
}

/// Home workbench aggregate (`GET /workbench`): sessions needing input, current focus
/// and recent sessions excluding attention/focus.
public struct WorkbenchResponse: Codable, Sendable, Equatable {
    public var attention: [SessionSummary]
    public var focus: SessionSummary?
    public var recent: [SessionSummary]

    public init(
        attention: [SessionSummary] = [],
        focus: SessionSummary? = nil,
        recent: [SessionSummary] = []
    ) {
        self.attention = attention
        self.focus = focus
        self.recent = recent
    }

    private enum CodingKeys: String, CodingKey {
        case attention, focus, recent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.attention = container.lossyArray(SessionSummary.self, forKey: .attention)
        self.focus = try? container.decodeIfPresent(SessionSummary.self, forKey: .focus)
        self.recent = container.lossyArray(SessionSummary.self, forKey: .recent)
    }
}

/// One business-line metric chip from `GET /portfolio` (`~/.pi/eink/portfolio.json`).
public struct PortfolioMetric: Codable, Sendable, Equatable, Hashable {
    public var label: String
    public var value: String

    public init(label: String = "", value: String = "") {
        self.label = label
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case label, value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.label = container.string(.label)
        self.value = container.string(.value)
    }
}

/// Server-derived work-ledger state for one line (computed from live sessions and
/// project/session activity; never hand-entered in the declaration file).
public struct PortfolioLineDerived: Codable, Sendable, Equatable, Hashable {
    public var liveCount: Int
    public var busyCount: Int
    public var waitingCount: Int
    public var lastActivityAt: String
    public var status: String
    public var attentionReasons: [String]

    public init(liveCount: Int = 0, busyCount: Int = 0, waitingCount: Int = 0,
                lastActivityAt: String = "", status: String = "no_sessions",
                attentionReasons: [String] = []) {
        self.liveCount = liveCount
        self.busyCount = busyCount
        self.waitingCount = waitingCount
        self.lastActivityAt = lastActivityAt
        self.status = status
        self.attentionReasons = attentionReasons
    }

    private enum CodingKeys: String, CodingKey {
        case liveCount, busyCount, waitingCount, lastActivityAt, status, attentionReasons
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.liveCount = c.int(.liveCount)
        self.busyCount = c.int(.busyCount)
        self.waitingCount = c.int(.waitingCount)
        self.lastActivityAt = c.string(.lastActivityAt)
        self.status = c.string(.status)
        self.attentionReasons = c.lossyArray(String.self, forKey: .attentionReasons)
    }
}

public struct PortfolioCounts: Codable, Sendable, Equatable, Hashable {
    public var total: Int
    public var attention: Int
    public var unreadBrief: Bool

    public init(total: Int = 0, attention: Int = 0, unreadBrief: Bool = false) {
        self.total = total
        self.attention = attention
        self.unreadBrief = unreadBrief
    }

    private enum CodingKeys: String, CodingKey { case total, attention, unreadBrief }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.total = c.int(.total)
        self.attention = c.int(.attention)
        self.unreadBrief = c.bool(.unreadBrief, default: false)
    }
}

public struct PortfolioMeta: Codable, Sendable, Equatable, Hashable {
    public var generatedAt: Int?
    public var staleAfterDays: Int
    public var counts: PortfolioCounts

    public init(generatedAt: Int? = nil, staleAfterDays: Int = 7,
                counts: PortfolioCounts = PortfolioCounts()) {
        self.generatedAt = generatedAt
        self.staleAfterDays = staleAfterDays
        self.counts = counts
    }

    private enum CodingKeys: String, CodingKey { case generatedAt, staleAfterDays, counts }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.generatedAt = c.optionalInt(.generatedAt)
        self.staleAfterDays = c.int(.staleAfterDays, default: 7)
        self.counts = (try? c.decode(PortfolioCounts.self, forKey: .counts)) ?? PortfolioCounts()
    }
}

/// Response of `POST /portfolio/lines/{id}`: the updated parsed line.
public struct PortfolioLineUpdateResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var line: PortfolioLine?
    public var error: String?

    public init(ok: Bool = false, line: PortfolioLine? = nil, error: String? = nil) {
        self.ok = ok
        self.line = line
        self.error = error
    }

    private enum CodingKeys: String, CodingKey { case ok, line, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.line = try? c.decode(PortfolioLine.self, forKey: .line)
        let err = c.string(.error)
        self.error = err.isEmpty ? nil : err
    }
}

/// How a goal's current value is obtained (CONTROL_PLANE_STEP2_SPEC §4.1). The viewer
/// evaluates `script` goals only while WP1b is switched on; until then their value
/// stays `unknown`. `manual` values are entered from the app.
public struct PortfolioGoalMethod: Codable, Sendable, Equatable, Hashable {
    public var type: String
    public var script: String?

    public init(type: String = "manual", script: String? = nil) {
        self.type = type
        self.script = script
    }

    private enum CodingKeys: String, CodingKey { case type, script }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = c.string(.type, default: "manual")
        self.script = c.optionalString(.script)
    }

    public var isManual: Bool { type == "manual" }
}

/// One declared goal of a business line with the server-derived value
/// (`GoalView` of `GET /portfolio`). `current` is nil until a value exists;
/// `trackStatus` only says whether the static threshold is met, `freshness` how
/// old the value is — the two are independent (an old value stays `unmet` + `stale`).
public struct PortfolioGoal: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var label: String
    public var target: Double
    public var targetMax: Double?
    public var unit: String
    public var direction: String
    public var method: PortfolioGoalMethod
    public var verify: String
    public var risk: String
    public var cadenceHours: Int
    public var current: Double?
    public var detail: String?
    public var checkedAt: Int?
    public var error: String?
    public var trackStatus: String
    public var freshness: String

    public init(
        id: String = "",
        label: String = "",
        target: Double = 0,
        targetMax: Double? = nil,
        unit: String = "",
        direction: String = "up",
        method: PortfolioGoalMethod = PortfolioGoalMethod(),
        verify: String = "",
        risk: String = "low",
        cadenceHours: Int = 24,
        current: Double? = nil,
        detail: String? = nil,
        checkedAt: Int? = nil,
        error: String? = nil,
        trackStatus: String = "unknown",
        freshness: String = "none"
    ) {
        self.id = id
        self.label = label
        self.target = target
        self.targetMax = targetMax
        self.unit = unit
        self.direction = direction
        self.method = method
        self.verify = verify
        self.risk = risk
        self.cadenceHours = cadenceHours
        self.current = current
        self.detail = detail
        self.checkedAt = checkedAt
        self.error = error
        self.trackStatus = trackStatus
        self.freshness = freshness
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, target, targetMax, unit, direction, method, verify, risk, cadenceHours
        case current, detail, checkedAt, error, trackStatus, freshness
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = c.string(.id)
        self.label = c.string(.label)
        self.target = c.double(.target)
        self.targetMax = c.optionalDouble(.targetMax)
        self.unit = c.string(.unit)
        self.direction = c.string(.direction, default: "up")
        self.method = (try? c.decode(PortfolioGoalMethod.self, forKey: .method)) ?? PortfolioGoalMethod()
        self.verify = c.string(.verify)
        self.risk = c.string(.risk, default: "low")
        self.cadenceHours = c.int(.cadenceHours, default: 24)
        self.current = c.optionalDouble(.current)
        // Empty strings mean "no value" on a few server paths; normalise to nil so
        // views can rely on a nil check.
        self.detail = c.optionalString(.detail).flatMap { $0.isEmpty ? nil : $0 }
        self.checkedAt = c.optionalInt(.checkedAt)
        self.error = c.optionalString(.error).flatMap { $0.isEmpty ? nil : $0 }
        self.trackStatus = c.string(.trackStatus, default: "unknown")
        self.freshness = c.string(.freshness, default: "none")
    }
}

/// Response of `POST /portfolio/lines/{id}/goals/{goalId}/current`.
public struct PortfolioGoalUpdateResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var goal: PortfolioGoal?
    public var error: String?

    public init(ok: Bool = false, goal: PortfolioGoal? = nil, error: String? = nil) {
        self.ok = ok
        self.goal = goal
        self.error = error
    }

    private enum CodingKeys: String, CodingKey { case ok, goal, error }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.goal = try? c.decode(PortfolioGoal.self, forKey: .goal)
        let err = c.string(.error)
        self.error = err.isEmpty ? nil : err
    }
}

/// One declared business line (stage/next/blocker/metrics) with the main projects
/// whose directories it claims. Declaration lives in `~/.pi/eink/portfolio.json`.
public struct PortfolioLine: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var summary: String
    public var stage: String
    public var next: String
    public var blocker: String
    public var reviewedAt: Int?
    public var derived: PortfolioLineDerived?
    public var metrics: [PortfolioMetric]
    public var dirs: [String]
    public var projects: [Project]
    /// Step 2 WP1a goal declarations with their derived views; empty on older servers.
    public var goals: [PortfolioGoal]
    /// Line-level declaration error (`goals` is then emptied by the server); nil when valid.
    public var goalsError: String?
    /// Autoloop rule names whose cards map to this line; empty = no mapping.
    public var autoloopRules: [String]

    public init(
        id: String = "",
        name: String = "",
        summary: String = "",
        stage: String = "",
        next: String = "",
        blocker: String = "",
        reviewedAt: Int? = nil,
        derived: PortfolioLineDerived? = nil,
        metrics: [PortfolioMetric] = [],
        dirs: [String] = [],
        projects: [Project] = [],
        goals: [PortfolioGoal] = [],
        goalsError: String? = nil,
        autoloopRules: [String] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.stage = stage
        self.next = next
        self.blocker = blocker
        self.reviewedAt = reviewedAt
        self.derived = derived
        self.metrics = metrics
        self.dirs = dirs
        self.projects = projects
        self.goals = goals
        self.goalsError = goalsError
        self.autoloopRules = autoloopRules
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, summary, stage, next, blocker, reviewedAt, derived, metrics, dirs, projects
        case goals, goalsError, autoloopRules
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.string(.id)
        self.name = container.string(.name)
        self.summary = container.string(.summary)
        self.stage = container.string(.stage)
        self.next = container.string(.next)
        self.blocker = container.string(.blocker)
        self.reviewedAt = container.optionalInt(.reviewedAt)
        self.derived = try? container.decode(PortfolioLineDerived.self, forKey: .derived)
        self.metrics = container.lossyArray(PortfolioMetric.self, forKey: .metrics)
        self.dirs = container.lossyArray(String.self, forKey: .dirs)
        self.projects = container.lossyArray(Project.self, forKey: .projects)
        // A goal without an id cannot be addressed (rows, update endpoint): drop it.
        self.goals = container.lossyArray(PortfolioGoal.self, forKey: .goals).filter { !$0.id.isEmpty }
        self.goalsError = container.optionalString(.goalsError)
        self.autoloopRules = container.lossyArray(String.self, forKey: .autoloopRules)
    }

    /// Live sessions across the line's projects (`Project.sessionIds` is live-only).
    public var liveSessionCount: Int {
        projects.reduce(0) { $0 + $1.sessionIds.count }
    }

    /// True when `cwd` belongs to one of the line's project directories (root or subdirectory).
    public func contains(cwd: String) -> Bool {
        guard !cwd.isEmpty else { return false }
        let target = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        return projects.contains { project in
            let root = URL(fileURLWithPath: project.path).resolvingSymlinksInPath().path
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return target == root || target.hasPrefix(prefix)
        }
    }

    /// Sessions on this line that currently need the user (live + waiting).
    public func attentionCount(in sessions: [SessionSummary]) -> Int {
        sessions.filter { $0.live && !$0.waiting.isEmpty && contains(cwd: $0.cwd) }.count
    }
}

/// Home portfolio (`GET /portfolio`): declared business lines in file order.
public struct PortfolioResponse: Codable, Sendable, Equatable {
    public var lines: [PortfolioLine]
    public var meta: PortfolioMeta?
    /// Set when the viewer's goal state file is unreadable (every goal then `unknown`);
    /// absent on older servers and when the state is healthy.
    public var goalsStateError: String?

    public init(lines: [PortfolioLine] = [], meta: PortfolioMeta? = nil,
                goalsStateError: String? = nil) {
        self.lines = lines
        self.meta = meta
        self.goalsStateError = goalsStateError
    }

    private enum CodingKeys: String, CodingKey {
        case lines, meta, goalsStateError
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.lines = container.lossyArray(PortfolioLine.self, forKey: .lines)
        self.meta = try? container.decode(PortfolioMeta.self, forKey: .meta)
        self.goalsStateError = container.optionalString(.goalsStateError)
    }
}

// MARK: - Read-only supervisor brief

public struct SupervisorEvidence: Codable, Sendable, Equatable, Hashable {
    public var kind: String
    public var ref: String
    public var quote: String
    public init(kind: String = "", ref: String = "", quote: String = "") {
        self.kind = kind
        self.ref = ref
        self.quote = quote
    }
}

public struct SupervisorChange: Codable, Sendable, Equatable, Hashable {
    public var kind: String
    public var ref: String
    public var summary: String
    public init(kind: String = "", ref: String = "", summary: String = "") {
        self.kind = kind; self.ref = ref; self.summary = summary
    }
}

public struct SupervisorSuggestion: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var rationale: String
    public var nextAction: String
    public var evidence: [SupervisorEvidence]
    public init(id: String = "", title: String = "", rationale: String = "",
                nextAction: String = "", evidence: [SupervisorEvidence] = []) {
        self.id = id; self.title = title; self.rationale = rationale
        self.nextAction = nextAction; self.evidence = evidence
    }
}

public struct SupervisorProjectReport: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var lineId: String
    public var name: String
    public var status: String
    public var progress: String
    public var changes: [SupervisorChange]
    public var risks: [String]
    public var suggestions: [SupervisorSuggestion]
    public var id: String { lineId.isEmpty ? name : lineId }

    public init(lineId: String = "", name: String = "", status: String = "",
                progress: String = "", changes: [SupervisorChange] = [],
                risks: [String] = [], suggestions: [SupervisorSuggestion] = []) {
        self.lineId = lineId; self.name = name; self.status = status
        self.progress = progress; self.changes = changes; self.risks = risks
        self.suggestions = suggestions
    }

    private enum CodingKeys: String, CodingKey {
        case lineId, name, status, progress, changes, risks, suggestions
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.lineId = c.string(.lineId)
        self.name = c.string(.name)
        self.status = c.string(.status)
        self.progress = c.string(.progress)
        self.changes = c.lossyArray(SupervisorChange.self, forKey: .changes)
        self.risks = c.lossyArray(String.self, forKey: .risks)
        self.suggestions = c.lossyArray(SupervisorSuggestion.self, forKey: .suggestions)
    }
}

public struct SupervisorReport: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var generatedAt: Int?
    public var overallGoal: String?
    public var summary: String
    public var projects: [SupervisorProjectReport]
    public var openLoops: [String]

    public init(schemaVersion: Int = 1, generatedAt: Int? = nil,
                overallGoal: String? = nil, summary: String = "",
                projects: [SupervisorProjectReport] = [], openLoops: [String] = []) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.overallGoal = overallGoal
        self.summary = summary
        self.projects = projects
        self.openLoops = openLoops
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generatedAt, overallGoal, summary, projects, openLoops
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = c.int(.schemaVersion, default: 1)
        self.generatedAt = c.optionalInt(.generatedAt)
        let goal = c.optionalString(.overallGoal)
        self.overallGoal = goal?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? goal : nil
        self.summary = c.string(.summary)
        self.projects = c.lossyArray(SupervisorProjectReport.self, forKey: .projects)
        self.openLoops = c.stringArray(.openLoops)
    }
}

public struct SupervisorBrief: Codable, Sendable, Equatable {
    public var state: String
    public var generatedAt: Int?
    public var read: Bool
    public var report: SupervisorReport?
    public var error: String?
    /// Retained brief archives; nil when the server predates the archive (Step 2 WP4).
    public var historyCount: Int?

    public init(state: String = "never", generatedAt: Int? = nil, read: Bool = true,
                report: SupervisorReport? = nil, error: String? = nil,
                historyCount: Int? = nil) {
        self.state = state; self.generatedAt = generatedAt; self.read = read
        self.report = report; self.error = error; self.historyCount = historyCount
    }

    private enum CodingKeys: String, CodingKey {
        case state, generatedAt, read, report, error, historyCount
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawState = c.string(.state)
        self.state = rawState.isEmpty ? "never" : rawState
        self.generatedAt = c.optionalInt(.generatedAt)
        self.read = c.bool(.read, default: true)
        self.report = try? c.decode(SupervisorReport.self, forKey: .report)
        let err = c.string(.error)
        self.error = err.isEmpty ? nil : err
        self.historyCount = c.optionalInt(.historyCount)
    }
}

public struct SupervisorReadResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var readAt: Int?
    public init(ok: Bool = false, readAt: Int? = nil) { self.ok = ok; self.readAt = readAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.readAt = c.optionalInt(.readAt)
    }
    private enum CodingKeys: String, CodingKey { case ok, readAt }
}

public struct SupervisorRunResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var accepted: Bool
    public var promptId: String?
    public var error: String?
    public init(ok: Bool = false, accepted: Bool = false, promptId: String? = nil,
                error: String? = nil) {
        self.ok = ok; self.accepted = accepted; self.promptId = promptId; self.error = error
    }
    private enum CodingKeys: String, CodingKey { case ok, accepted, promptId, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.accepted = c.bool(.accepted, default: c.bool(.ok, default: false))
        let prompt = c.string(.promptId)
        self.promptId = prompt.isEmpty ? nil : prompt
        let err = c.string(.error)
        self.error = err.isEmpty ? nil : err
    }
}

public struct ContextUsage: Codable, Sendable, Equatable, Hashable {
    public var tokens: Int
    public var window: Int
    public var percent: Double

    public init(tokens: Int = 0, window: Int = 0, percent: Double = 0) {
        self.tokens = tokens
        self.window = window
        self.percent = percent
    }

    private enum CodingKeys: String, CodingKey {
        case tokens, window, percent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tokens = container.int(.tokens, default: 0)
        self.window = container.int(.window, default: 0)
        self.percent = container.double(.percent, default: 0)
    }
}

public struct Usage: Codable, Sendable, Equatable, Hashable {
    public var input: Int
    public var output: Int

    public init(input: Int = 0, output: Int = 0) {
        self.input = input
        self.output = output
    }

    private enum CodingKeys: String, CodingKey {
        case input, output
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.input = container.int(.input, default: 0)
        self.output = container.int(.output, default: 0)
    }
}

/// Observe-only waiting state for a blocking Pi `ctx.ui` dialog in the desktop TUI.
/// `pi` publishes ui_prompt_start/end without options/response; the App shows a
/// desktop-required banner and never renders response controls from this model.
public struct WaitingForUser: Codable, Sendable, Equatable, Hashable {
    public var active: Bool
    public var kind: String
    public var title: String
    public var at: Int?

    public init(active: Bool = true, kind: String = "custom", title: String = "", at: Int? = nil) {
        self.active = active
        self.kind = kind
        self.title = title
        self.at = at
    }

    private enum CodingKeys: String, CodingKey {
        case active, kind, title, at
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.active = container.bool(.active, default: true)
        self.kind = container.string(.kind)
        self.title = container.string(.title)
        self.at = container.optionalInt(.at)
    }
}

/// Counts of tools/commands visible in the owning pi session (from bridge /state).
public struct SessionResources: Codable, Sendable, Equatable, Hashable {
    public var tools: Int?
    public var toolsAvailable: Int?
    public var commands: Int?
    public var skills: Int?
    public var prompts: Int?

    public init(tools: Int? = nil, toolsAvailable: Int? = nil, commands: Int? = nil,
                skills: Int? = nil, prompts: Int? = nil) {
        self.tools = tools
        self.toolsAvailable = toolsAvailable
        self.commands = commands
        self.skills = skills
        self.prompts = prompts
    }

    private enum CodingKeys: String, CodingKey {
        case tools, toolsAvailable, commands, skills, prompts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tools = container.optionalInt(.tools)
        self.toolsAvailable = container.optionalInt(.toolsAvailable)
        self.commands = container.optionalInt(.commands)
        self.skills = container.optionalInt(.skills)
        self.prompts = container.optionalInt(.prompts)
    }
}

/// Session tree summary: number of leaves, branch points on the active branch and
/// branch summaries on it. `count == 1 && points.isEmpty` is a linear session.
public struct SessionBranching: Codable, Sendable, Equatable, Hashable {
    public var count: Int
    public var points: [String]
    public var summaries: Int

    public init(count: Int = 1, points: [String] = [], summaries: Int = 0) {
        self.count = max(1, count)
        self.points = points
        self.summaries = max(0, summaries)
    }

    private enum CodingKeys: String, CodingKey {
        case count, points, summaries
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.count = max(1, container.int(.count, default: 1))
        self.points = container.stringArray(.points)
        self.summaries = max(0, container.int(.summaries, default: 0))
    }
}

/// Metadata on compaction / branch-summary rows (`role == .compaction`).
public struct CompactionInfo: Codable, Sendable, Equatable, Hashable {
    public var kind: String
    public var tokensBefore: Int?
    public var firstKeptEntryId: String?
    public var fromId: String?

    public init(kind: String = "compaction", tokensBefore: Int? = nil,
                firstKeptEntryId: String? = nil, fromId: String? = nil) {
        self.kind = kind
        self.tokensBefore = tokensBefore
        self.firstKeptEntryId = firstKeptEntryId
        self.fromId = fromId
    }

    private enum CodingKeys: String, CodingKey {
        case kind, tokensBefore, firstKeptEntryId, fromId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind = container.string(.kind)
        self.kind = rawKind.isEmpty ? "compaction" : rawKind
        self.tokensBefore = container.optionalInt(.tokensBefore)
        self.firstKeptEntryId = container.optionalString(.firstKeptEntryId)
        self.fromId = container.optionalString(.fromId)
    }
}

/// An app-answerable blocking `ctx.ui` dialog (confirm/select/input) offered by a
/// bridge that intercepts the shared extension UI context. Nil when the desktop TUI
/// owns the prompt, for editor/custom dialogs, or on older bridges.
public struct UiDialog: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var message: String
    public var options: [String]
    public var placeholder: String
    public var at: Int
    public var timeoutMs: Int

    public init(
        id: String = "",
        kind: String = "confirm",
        title: String = "",
        message: String = "",
        options: [String] = [],
        placeholder: String = "",
        at: Int = 0,
        timeoutMs: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.options = options
        self.placeholder = placeholder
        self.at = at
        self.timeoutMs = timeoutMs
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, message, options, placeholder, at, timeoutMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.string(.id)
        self.kind = container.string(.kind)
        self.title = container.string(.title)
        self.message = container.string(.message)
        self.options = container.stringArray(.options)
        self.placeholder = container.string(.placeholder)
        self.at = container.int(.at, default: 0)
        self.timeoutMs = container.int(.timeoutMs, default: 0)
    }
}

public struct SessionInfo: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var cwd: String
    public var project: String
    public var title: String
    public var live: Bool
    public var port: Int?
    public var busy: Bool
    public var activity: String
    public var activityKind: String
    /// Single-line status text reported by viewer while busy (observer text or placeholder).
    public var liveText: String?
    /// True when liveText is a server-selected placeholder rather than model text.
    public var liveTextPlaceholder: Bool
    /// Multi-line tail of streamed assistant `text` (thinking excluded) for the
    /// activity card's two-line rolling viewport.
    public var liveBody: String?
    /// Multi-line tail of the running tool's streamed output for the same viewport.
    public var liveToolText: String?
    public var model: String
    public var thinking: String
    public var context: ContextUsage?
    public var queued: Int
    public var pending: Bool
    public var waitingForUser: WaitingForUser?
    /// Blocking ctx.ui dialog the App can answer (confirm/select/input). Nil when the
    /// desktop TUI owns the prompt or the bridge predates `uiAnswer`.
    public var uiDialog: UiDialog?
    public var caps: String
    public var usage: Usage
    /// Bridge run phase: idle / running / settling / compacting / retrying. Nil for
    /// older servers/bridges that do not publish it (treat as busy ? running : idle).
    public var runPhase: String?
    /// Project-local trust state reported by the bridge (`ctx.isProjectTrusted()`).
    public var trusted: Bool?
    /// Tool/command counts loaded in the owning pi session (nil when unavailable).
    public var resources: SessionResources?
    /// Session-tree summary (leaf count, branch points, branch summaries).
    public var branching: SessionBranching?
    /// Wall-clock start of the current agent run in milliseconds since epoch, from
    /// bridge `/state.runStartedAt` (nil when idle or older bridge/server).
    public var busySinceMs: Int?

    public init(
        id: String = "",
        cwd: String = "",
        project: String = "",
        title: String = "",
        live: Bool = false,
        port: Int? = nil,
        busy: Bool = false,
        activity: String = "",
        activityKind: String = "",
        liveText: String? = nil,
        liveTextPlaceholder: Bool = false,
        liveBody: String? = nil,
        liveToolText: String? = nil,
        model: String = "",
        thinking: String = "",
        context: ContextUsage? = nil,
        queued: Int = 0,
        pending: Bool = false,
        waitingForUser: WaitingForUser? = nil,
        uiDialog: UiDialog? = nil,
        caps: String = "",
        usage: Usage = Usage(),
        runPhase: String? = nil,
        trusted: Bool? = nil,
        resources: SessionResources? = nil,
        branching: SessionBranching? = nil,
        busySinceMs: Int? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.project = project
        self.title = title
        self.live = live
        self.port = port
        self.busy = busy
        self.activity = activity
        self.activityKind = activityKind
        self.liveText = liveText
        self.liveTextPlaceholder = liveTextPlaceholder
        self.liveBody = liveBody
        self.liveToolText = liveToolText
        self.model = model
        self.thinking = thinking
        self.context = context
        self.queued = queued
        self.pending = pending
        self.waitingForUser = waitingForUser
        self.uiDialog = uiDialog
        self.caps = caps
        self.usage = usage
        self.runPhase = runPhase
        self.trusted = trusted
        self.resources = resources
        self.branching = branching
        self.busySinceMs = busySinceMs
    }

    public var canWrite: Bool { caps == "full" }
    /// Effective run phase, falling back to busy/idle for older bridges.
    public var effectiveRunPhase: String {
        if let phase = runPhase, !phase.isEmpty { return phase }
        return busy ? "running" : "idle"
    }

    private enum CodingKeys: String, CodingKey {
        case id, cwd, project, title, live, port, busy, activity, activityKind, liveText, liveTextPlaceholder, liveBody, liveToolText, model, thinking, context, queued, pending, waitingForUser, uiDialog, caps, usage, runPhase, trusted, resources, branching, busySinceMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.string(.id)
        self.cwd = container.string(.cwd)
        self.project = container.string(.project)
        self.title = container.string(.title)
        self.live = container.bool(.live, default: false)
        self.port = container.optionalInt(.port)
        self.busy = container.bool(.busy, default: false)
        self.activity = container.string(.activity)
        self.activityKind = container.string(.activityKind)
        let decodedLiveText = container.optionalString(.liveText)
        self.liveText = decodedLiveText?.isEmpty == true ? nil : decodedLiveText
        self.liveTextPlaceholder = container.bool(.liveTextPlaceholder, default: false)
        let decodedLiveBody = container.optionalString(.liveBody)
        self.liveBody = decodedLiveBody?.isEmpty == true ? nil : decodedLiveBody
        let decodedLiveToolText = container.optionalString(.liveToolText)
        self.liveToolText = decodedLiveToolText?.isEmpty == true ? nil : decodedLiveToolText
        self.model = container.string(.model)
        self.thinking = container.string(.thinking)
        self.context = try? container.decode(ContextUsage.self, forKey: .context)
        self.queued = container.int(.queued, default: 0)
        self.pending = container.bool(.pending, default: false)
        self.waitingForUser = try? container.decode(WaitingForUser.self, forKey: .waitingForUser)
        self.uiDialog = try? container.decode(UiDialog.self, forKey: .uiDialog)
        self.caps = container.string(.caps)
        self.runPhase = container.optionalString(.runPhase)
        self.trusted = container.optionalBool(.trusted)
        self.resources = try? container.decode(SessionResources.self, forKey: .resources)
        self.branching = try? container.decode(SessionBranching.self, forKey: .branching)
        self.busySinceMs = container.optionalInt(.busySinceMs)
        self.usage = (try? container.decode(Usage.self, forKey: .usage)) ?? Usage()
    }
}

public struct RuntimeInfo: Codable, Sendable, Equatable, Hashable {
    public var seq: Int
    public var busy: Bool
    public var activity: String
    public var activityKind: String
    public var usage: Usage
    /// Viewer process epoch paired with `seq`; a viewer restart resets seq.
    public var epoch: String

    public init(
        seq: Int = 0,
        busy: Bool = false,
        activity: String = "",
        activityKind: String = "",
        usage: Usage = Usage(),
        epoch: String = ""
    ) {
        self.seq = seq
        self.busy = busy
        self.activity = activity
        self.activityKind = activityKind
        self.usage = usage
        self.epoch = epoch
    }

    private enum CodingKeys: String, CodingKey {
        case seq, busy, activity, activityKind, usage, epoch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.seq = container.int(.seq, default: 0)
        self.busy = container.bool(.busy, default: false)
        self.activity = container.string(.activity)
        self.activityKind = container.string(.activityKind)
        self.usage = (try? container.decode(Usage.self, forKey: .usage)) ?? Usage()
        self.epoch = container.optionalString(.epoch) ?? ""
    }
}

public struct SessionSnapshot: Codable, Sendable, Equatable, Hashable {
    public var session: SessionInfo
    public var messages: [Message]
    public var runtime: RuntimeInfo
    public var cards: Cards
    public var cursor: String

    public init(
        session: SessionInfo = SessionInfo(),
        messages: [Message] = [],
        runtime: RuntimeInfo = RuntimeInfo(),
        cards: Cards = Cards(),
        cursor: String = ""
    ) {
        self.session = session
        self.messages = messages
        self.runtime = runtime
        self.cards = cards
        self.cursor = cursor
    }

    private enum CodingKeys: String, CodingKey {
        case session, messages, runtime, cards, cursor
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.session = (try? container.decode(SessionInfo.self, forKey: .session)) ?? SessionInfo()
        self.messages = container.lossyArray(Message.self, forKey: .messages)
        self.runtime = (try? container.decode(RuntimeInfo.self, forKey: .runtime)) ?? RuntimeInfo()
        self.cards = (try? container.decode(Cards.self, forKey: .cards)) ?? Cards()
        self.cursor = container.string(.cursor)
    }
}

// MARK: - Messages

public enum MessageRole: Sendable, Equatable, Hashable {
    case user
    case assistant
    case tool
    case system
    case note
    case compaction
    case other(String)

    public init(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "user":
            self = .user
        case "assistant":
            self = .assistant
        case "tool", "toolresult", "tool_result", "tool-result":
            self = .tool
        case "system":
            self = .system
        case "note":
            self = .note
        case "compaction", "compact":
            self = .compaction
        default:
            self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .user: return "user"
        case .assistant: return "assistant"
        case .tool: return "tool"
        case .system: return "system"
        case .note: return "note"
        case .compaction: return "compaction"
        case .other(let value): return value
        }
    }
}

extension MessageRole: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self.init(rawValue: value)
        } else {
            self = .other("")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum MessageBlock: Codable, Sendable, Equatable, Hashable {
    case text(String)
    case thinking(String)
    case toolCall(name: String, arguments: String)
    case image(mime: String, url: String)
    case unknown(type: String)

    private enum CodingKeys: String, CodingKey {
        case type, text, name, arguments, mime, url
    }

    public init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else {
            self = .unknown(type: "")
            return
        }
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let type = container.string(.type).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch type {
        case "text":
            self = .text(container.string(.text))
        case "thinking":
            self = .thinking(container.string(.text))
        case "tool_call", "toolcall", "tool-call", "tool":
            let name = container.string(.name)
            var arguments = container.string(.arguments)
            if let raw = try? container.decode(JSONValue.self, forKey: .arguments) {
                switch raw {
                case .string(let value):
                    arguments = value
                case .null:
                    arguments = ""
                default:
                    arguments = raw.compactJSON
                }
            } else if let alias = alt?.optionalString(.args) {
                arguments = alias
            }
            self = .toolCall(name: name, arguments: arguments)
        case "image":
            var mime = container.string(.mime)
            if mime.isEmpty, let alias = alt?.optionalString(.mimeType) {
                mime = alias
            }
            self = .image(mime: mime, url: container.string(.url))
        default:
            self = .unknown(type: type)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let text):
            try container.encode("text", forKey: .type)
            try container.encode(text, forKey: .text)
        case .thinking(let text):
            try container.encode("thinking", forKey: .type)
            try container.encode(text, forKey: .text)
        case .toolCall(let name, let arguments):
            try container.encode("tool_call", forKey: .type)
            try container.encode(name, forKey: .name)
            try container.encode(arguments, forKey: .arguments)
        case .image(let mime, let url):
            try container.encode("image", forKey: .type)
            try container.encode(mime, forKey: .mime)
            try container.encode(url, forKey: .url)
        case .unknown(let type):
            try container.encode(type, forKey: .type)
        }
    }
}

/// Whitelisted `details` of a `background-task-notification` note message
/// (`docs/api/native_api_v1.schemas.json#/$defs/BackgroundTaskDetails`). Every field is
/// optional and decoded leniently: missing/null/wrong-typed values become nil.
public struct BackgroundTaskDetails: Codable, Sendable, Equatable, Hashable {
    public var status: String?
    public var name: String?
    public var id: String?
    public var exitCode: Int?
    public var startTime: Int?
    public var endTime: Int?
    public var durationMs: Int?
    public var outputPath: String?
    public var command: String?
    public var error: String?

    public init(
        status: String? = nil,
        name: String? = nil,
        id: String? = nil,
        exitCode: Int? = nil,
        startTime: Int? = nil,
        endTime: Int? = nil,
        durationMs: Int? = nil,
        outputPath: String? = nil,
        command: String? = nil,
        error: String? = nil
    ) {
        self.status = status
        self.name = name
        self.id = id
        self.exitCode = exitCode
        self.startTime = startTime
        self.endTime = endTime
        self.durationMs = durationMs
        self.outputPath = outputPath
        self.command = command
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case status, name, id, exitCode, startTime, endTime, durationMs, outputPath, command, error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = container.optionalString(.status)
        self.name = container.optionalString(.name)
        self.id = container.optionalString(.id)
        self.exitCode = container.optionalInt(.exitCode)
        self.startTime = container.optionalInt(.startTime)
        self.endTime = container.optionalInt(.endTime)
        self.durationMs = container.optionalInt(.durationMs)
        self.outputPath = container.optionalString(.outputPath)
        self.command = container.optionalString(.command)
        self.error = container.optionalString(.error)
    }

    /// `durationMs` when present and non-negative, otherwise derived from
    /// `endTime - startTime` like the server does.
    public var resolvedDurationMs: Int? {
        if let durationMs, durationMs >= 0 { return durationMs }
        guard let startTime, let endTime, startTime > 0, endTime >= startTime else { return nil }
        return endTime - startTime
    }
}

/// One entry of `SubagentNotifyDetails.runs`.
public struct SubagentNotifyRunDetails: Codable, Sendable, Equatable, Hashable {
    public var agent: String?
    public var status: String?
    public var durationMs: Int?

    public init(agent: String? = nil, status: String? = nil, durationMs: Int? = nil) {
        self.agent = agent
        self.status = status
        self.durationMs = durationMs
    }

    private enum CodingKeys: String, CodingKey {
        case agent, status, durationMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.agent = container.optionalString(.agent)
        self.status = container.optionalString(.status)
        self.durationMs = container.optionalInt(.durationMs)
    }
}

/// Whitelisted `details` of a `subagent-notify` note message
/// (`docs/api/native_api_v1.schemas.json#/$defs/SubagentNotifyDetails`).
public struct SubagentNotifyDetails: Codable, Sendable, Equatable, Hashable {
    public var runs: [SubagentNotifyRunDetails]

    public init(runs: [SubagentNotifyRunDetails] = []) {
        self.runs = runs
    }

    private enum CodingKeys: String, CodingKey {
        case runs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.runs = container.lossyArray(SubagentNotifyRunDetails.self, forKey: .runs)
    }
}

/// Whitelisted `details` of an `intercom_message` note (pi-intercom custom message).
/// Missing/invalid fields become nil/false so historical rows and third-party variants
/// never fail decoding.
public struct IntercomMessageDetails: Codable, Sendable, Equatable, Hashable {
    public var fromName: String?
    public var fromCwd: String?
    public var messageId: String?
    public var bodyText: String?
    public var replyCommand: String?
    public var expectsReply: Bool
    public var replied: Bool

    public init(
        fromName: String? = nil,
        fromCwd: String? = nil,
        messageId: String? = nil,
        bodyText: String? = nil,
        replyCommand: String? = nil,
        expectsReply: Bool = false,
        replied: Bool = false
    ) {
        self.fromName = fromName
        self.fromCwd = fromCwd
        self.messageId = messageId
        self.bodyText = bodyText
        self.replyCommand = replyCommand
        self.expectsReply = expectsReply
        self.replied = replied
    }

    private enum CodingKeys: String, CodingKey {
        case fromName, fromCwd, messageId, bodyText, replyCommand, expectsReply, replied
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.fromName = container.optionalString(.fromName)
        self.fromCwd = container.optionalString(.fromCwd)
        self.messageId = container.optionalString(.messageId)
        self.bodyText = container.optionalString(.bodyText)
        self.replyCommand = container.optionalString(.replyCommand)
        self.expectsReply = container.bool(.expectsReply, default: false)
        self.replied = container.bool(.replied, default: false)
    }
}

/// Whitelisted `details` of an outgoing `intercom_sent` note (target + body tail).
public struct IntercomSentDetails: Codable, Sendable, Equatable, Hashable {
    public var toName: String?
    public var messageId: String?
    public var bodyText: String?

    public init(toName: String? = nil, messageId: String? = nil, bodyText: String? = nil) {
        self.toName = toName
        self.messageId = messageId
        self.bodyText = bodyText
    }

    private enum CodingKeys: String, CodingKey {
        case toName, messageId, bodyText
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.toName = container.optionalString(.toName)
        self.messageId = container.optionalString(.messageId)
        self.bodyText = container.optionalString(.bodyText)
    }
}

public struct AskDecisionAnswer: Codable, Sendable, Equatable, Hashable {
    public var questionIndex: Int?
    public var question: String?
    public var kind: String?
    public var answer: String?
    public var selected: [String]
    public var notes: String?

    public init(questionIndex: Int? = nil, question: String? = nil, kind: String? = nil,
                answer: String? = nil, selected: [String] = [], notes: String? = nil) {
        self.questionIndex = questionIndex
        self.question = question
        self.kind = kind
        self.answer = answer
        self.selected = selected
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case questionIndex, question, kind, answer, selected, notes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.questionIndex = container.optionalInt(.questionIndex)
        self.question = container.optionalString(.question)
        self.kind = container.optionalString(.kind)
        self.answer = container.optionalString(.answer)
        self.selected = container.stringArray(.selected)
        self.notes = container.optionalString(.notes)
    }
}

public struct AskDecisionDetails: Codable, Sendable, Equatable, Hashable {
    public var answers: [AskDecisionAnswer]
    public var cancelled: Bool
    public var globalNote: String?
    public var unanswered: [Int]
    public var error: String?

    public init(answers: [AskDecisionAnswer] = [], cancelled: Bool = false,
                globalNote: String? = nil, unanswered: [Int] = [], error: String? = nil) {
        self.answers = answers
        self.cancelled = cancelled
        self.globalNote = globalNote
        self.unanswered = unanswered
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case answers, cancelled, globalNote, unanswered, error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.answers = container.lossyArray(AskDecisionAnswer.self, forKey: .answers)
        self.cancelled = container.bool(.cancelled, default: false)
        self.globalNote = container.optionalString(.globalNote)
        self.unanswered = container.lossyArray(Int.self, forKey: .unanswered)
        self.error = container.optionalString(.error)
    }
}

/// Structured note `details`; the server only emits one of these shapes and clients
/// must tolerate it being absent (historical session rows).
public enum MessageDetails: Codable, Sendable, Equatable, Hashable {
    case backgroundTask(BackgroundTaskDetails)
    case subagentNotify(SubagentNotifyDetails)
    case intercom(IntercomMessageDetails)
    case intercomSent(IntercomSentDetails)
    case askDecision(AskDecisionDetails)

    private enum CodingKeys: String, CodingKey {
        case runs, fromName, fromCwd, messageId, bodyText, replyCommand, expectsReply, replied, toName
        case answers, cancelled, globalNote, unanswered
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.hasValue(.answers) || container.hasValue(.cancelled)
            || container.hasValue(.globalNote) || container.hasValue(.unanswered) {
            self = .askDecision(try AskDecisionDetails(from: decoder))
        } else if container.hasValue(.toName) {
            self = .intercomSent(try IntercomSentDetails(from: decoder))
        } else if container.hasValue(.fromName) || container.hasValue(.fromCwd)
            || container.hasValue(.messageId) || container.hasValue(.bodyText)
            || container.hasValue(.replyCommand) || container.hasValue(.expectsReply)
            || container.hasValue(.replied) {
            self = .intercom(try IntercomMessageDetails(from: decoder))
        } else if container.hasValue(.runs) {
            self = .subagentNotify(try SubagentNotifyDetails(from: decoder))
        } else {
            self = .backgroundTask(try BackgroundTaskDetails(from: decoder))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .backgroundTask(let details):
            try container.encode(details)
        case .subagentNotify(let details):
            try container.encode(details)
        case .intercom(let details):
            try container.encode(details)
        case .intercomSent(let details):
            try container.encode(details)
        case .askDecision(let details):
            try container.encode(details)
        }
    }
}

public struct Message: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var role: MessageRole
    public var timestamp: Int?
    public var name: String?
    public var isError: Bool
    public var customType: String?
    public var text: String?
    public var blocks: [MessageBlock]
    public var details: MessageDetails?
    /// Last turn stop reason (`stop|toolUse|error|aborted|length`); only set on assistant rows.
    public var stopReason: String?
    /// Completed-turn duration in ms: first user message of the turn → final `stop`
    /// assistant message. Only present on cleanly finished assistant rows.
    public var elapsedMs: Int?
    /// Compaction / branch-summary metadata; only present on `role == .compaction` rows
    /// sent by newer servers.
    public var compaction: CompactionInfo?

    public init(
        id: String,
        role: MessageRole = .assistant,
        timestamp: Int? = nil,
        name: String? = nil,
        isError: Bool = false,
        customType: String? = nil,
        text: String? = nil,
        blocks: [MessageBlock] = [],
        details: MessageDetails? = nil,
        stopReason: String? = nil,
        elapsedMs: Int? = nil,
        compaction: CompactionInfo? = nil
    ) {
        self.id = id
        self.role = role
        self.timestamp = timestamp
        self.name = name
        self.isError = isError
        self.customType = customType
        self.text = text
        self.blocks = blocks
        self.details = details
        self.stopReason = stopReason
        self.elapsedMs = elapsedMs
        self.compaction = compaction
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, timestamp, name, isError, customType, text, blocks, details,
             stopReason, elapsedMs, compaction
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        self.id = container.string(.id)
        self.role = MessageRole(rawValue: container.string(.role))
        self.timestamp = container.optionalInt(.timestamp)
        let decodedName = container.optionalString(.name)
        self.name = decodedName?.isEmpty == true ? nil : decodedName
        self.isError = container.bool(.isError, default: false)
        let decodedCustomType = container.optionalString(.customType)
        self.customType = decodedCustomType?.isEmpty == true ? nil : decodedCustomType
        var decodedText = container.optionalString(.text)
        if decodedText == nil, let content = alt?.optionalString(.content) {
            decodedText = content
        }
        self.text = decodedText
        self.blocks = container.lossyArray(MessageBlock.self, forKey: .blocks)
        // History rows may have no details, and a malformed payload must never fail
        // the whole snapshot/message-page decode.
        self.details = try? container.decode(MessageDetails.self, forKey: .details)
        let decodedStop = container.optionalString(.stopReason)
        self.stopReason = decodedStop?.isEmpty == true ? nil : decodedStop
        self.elapsedMs = container.optionalInt(.elapsedMs)
        self.compaction = try? container.decode(CompactionInfo.self, forKey: .compaction)
    }

    /// Text for simple display: the concatenated text blocks, falling back to the
    /// top-level `text` field used by note/custom messages.
    public var plainText: String {
        let joined = blocks.compactMap { block -> String? in
            if case .text(let text) = block { return text }
            return nil
        }.joined(separator: "\n")
        if !joined.isEmpty { return joined }
        return text ?? ""
    }
}

public struct MessagePage: Codable, Sendable, Equatable, Hashable {
    public var messages: [Message]
    public var nextBefore: String?
    public var nextAfter: String?
    public var total: Int

    public init(
        messages: [Message] = [],
        nextBefore: String? = nil,
        nextAfter: String? = nil,
        total: Int? = nil
    ) {
        self.messages = messages
        self.nextBefore = nextBefore
        self.nextAfter = nextAfter
        self.total = total ?? messages.count
    }

    private enum CodingKeys: String, CodingKey {
        case messages, nextBefore, nextAfter, total
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMessages = container.lossyArray(Message.self, forKey: .messages)
        let next = container.optionalString(.nextBefore)
        let after = container.optionalString(.nextAfter)
        self.messages = decodedMessages
        self.nextBefore = next?.isEmpty == true ? nil : next
        self.nextAfter = after?.isEmpty == true ? nil : after
        self.total = container.hasValue(.total) ? container.int(.total, default: 0) : decodedMessages.count
    }
}

/// Compact outline of one human input in a session (used by the transcript
/// input minimap to show every input without loading all message bodies).
public struct SessionInputOutline: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var preview: String
    public var hasImage: Bool
    public var truncated: Bool

    public init(id: String, preview: String = "", hasImage: Bool = false, truncated: Bool = false) {
        self.id = id
        self.preview = preview
        self.hasImage = hasImage
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey { case id, preview, hasImage, truncated }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.string(.id)
        self.preview = container.string(.preview)
        self.hasImage = container.bool(.hasImage, default: false)
        self.truncated = container.bool(.truncated, default: false)
    }
}

public struct SessionInputsResponse: Codable, Sendable, Equatable, Hashable {
    public var inputs: [SessionInputOutline]
    public var total: Int

    public init(inputs: [SessionInputOutline] = [], total: Int? = nil) {
        self.inputs = inputs
        self.total = total ?? inputs.count
    }

    private enum CodingKeys: String, CodingKey { case inputs, total }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = container.lossyArray(SessionInputOutline.self, forKey: .inputs)
        self.inputs = decoded
        self.total = container.hasValue(.total) ? container.int(.total, default: 0) : decoded.count
    }
}

// MARK: - Actions / auth / small responses

public struct AskAnswer: Codable, Sendable, Equatable, Hashable {
    public var questionIndex: Int
    public var optionIndexes: [Int]
    public var text: String

    public init(questionIndex: Int, optionIndexes: [Int] = [], text: String = "") {
        self.questionIndex = questionIndex
        self.optionIndexes = optionIndexes
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case questionIndex, optionIndexes, text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.questionIndex = container.int(.questionIndex, default: 0)
        self.optionIndexes = container.intArray(.optionIndexes)
        self.text = container.string(.text)
    }
}

/// Request body for `POST /sessions/{sid}/actions/{action}`. Nil fields are omitted
/// from the encoded JSON so each action only carries the keys it needs.
public struct ActionPayload: Codable, Sendable, Equatable, Hashable {
    public var toolCallId: String?
    public var cancel: Bool?
    public var answers: [AskAnswer]?
    public var id: String?
    public var text: String?
    public var value: String?
    public var i: Int?
    public var d: Int?

    public init(
        toolCallId: String? = nil,
        cancel: Bool? = nil,
        answers: [AskAnswer]? = nil,
        id: String? = nil,
        text: String? = nil,
        value: String? = nil,
        i: Int? = nil,
        d: Int? = nil
    ) {
        self.toolCallId = toolCallId
        self.cancel = cancel
        self.answers = answers
        self.id = id
        self.text = text
        self.value = value
        self.i = i
        self.d = d
    }

    public static func answer(toolCallId: String, cancel: Bool = false, answers: [AskAnswer] = []) -> ActionPayload {
        ActionPayload(toolCallId: toolCallId, cancel: cancel, answers: answers)
    }

    /// Reply to a bridge-brokered blocking ctx.ui dialog (`actions/uianswer`).
    /// `value` is "1"/"0" for confirm, the picked option for select, or the typed text.
    public static func uiAnswer(id: String, value: String? = nil, cancel: Bool = false) -> ActionPayload {
        ActionPayload(cancel: cancel, id: id, value: value)
    }

    public static func bgkill(id: String) -> ActionPayload {
        ActionPayload(id: id)
    }

    public static func text(_ text: String) -> ActionPayload {
        ActionPayload(text: text)
    }

    public static func index(_ i: Int) -> ActionPayload {
        ActionPayload(i: i)
    }

    public static func move(i: Int, d: Int) -> ActionPayload {
        ActionPayload(i: i, d: d)
    }
}

/// Response of `POST /api/v1/sessions/<id>/title`: `title` is what the pickers show
/// after the change (the custom name, or the default fallback when it was cleared);
/// `name` echoes the stored custom name ("" when cleared).
public struct SessionTitleResult: Codable, Sendable, Equatable, Hashable {
    public var ok: Bool
    public var title: String
    public var name: String?

    public init(ok: Bool = true, title: String = "", name: String? = nil) {
        self.ok = ok
        self.title = title
        self.name = name
    }

    private enum CodingKeys: String, CodingKey {
        case ok, title, name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = (try? container.decode(Bool.self, forKey: .ok)) ?? false
        self.title = (try? container.decode(String.self, forKey: .title)) ?? ""
        self.name = try? container.decodeIfPresent(String.self, forKey: .name)
    }
}

public struct ActionResult: Codable, Sendable, Equatable, Hashable {
    public var ok: Bool
    public var msg: String
    public var sessionId: String?

    public init(ok: Bool = true, msg: String = "", sessionId: String? = nil) {
        self.ok = ok
        self.msg = msg
        self.sessionId = sessionId
    }

    private enum CodingKeys: String, CodingKey {
        case ok, msg, sessionId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        self.ok = container.bool(.ok, default: false)
        let decodedMsg = container.string(.msg)
        self.msg = decodedMsg.isEmpty ? (alt?.string(.error) ?? "") : decodedMsg
        let session = container.optionalString(.sessionId)
        self.sessionId = session?.isEmpty == true ? nil : session
    }
}

public struct PairResponse: Codable, Sendable, Equatable, Hashable {
    public var deviceToken: String
    public var deviceId: String
    public var name: String
    public var caps: String

    public init(deviceToken: String, deviceId: String = "", name: String = "", caps: String = "") {
        self.deviceToken = deviceToken
        self.deviceId = deviceId
        self.name = name
        self.caps = caps
    }

    private enum CodingKeys: String, CodingKey {
        case deviceToken, deviceId, name, caps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let token = container.string(.deviceToken)
        self.deviceToken = token.isEmpty ? (alt?.string(.token) ?? "") : token
        let deviceId = container.string(.deviceId)
        self.deviceId = deviceId.isEmpty ? (alt?.string(.id) ?? "") : deviceId
        self.name = container.string(.name)
        self.caps = container.string(.caps)
    }
}

public struct MeResponse: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var caps: String
    public var version: String
    public var pushEnabled: Bool

    public init(
        id: String = "",
        name: String = "",
        caps: String = "",
        version: String = "",
        pushEnabled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.caps = caps
        self.version = version
        self.pushEnabled = pushEnabled
    }

    public var canWrite: Bool { caps == "full" }

    private enum CodingKeys: String, CodingKey {
        case id, name, caps, version, pushEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let decodedId = container.string(.id)
        self.id = decodedId.isEmpty ? (alt?.string(.deviceId) ?? "") : decodedId
        self.name = container.string(.name)
        self.caps = container.string(.caps)
        self.version = container.string(.version)
        self.pushEnabled = container.bool(.pushEnabled, default: false)
    }
}

// MARK: - Devices

public struct DeviceInfo: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var caps: String
    public var createdAt: Int?
    public var current: Bool
    /// Whether this device has a stored APNs token (nil when the server omits it).
    public var pushEnabled: Bool?

    public init(
        id: String = "",
        name: String = "",
        caps: String = "",
        createdAt: Int? = nil,
        current: Bool = false,
        pushEnabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.caps = caps
        self.createdAt = createdAt
        self.current = current
        self.pushEnabled = pushEnabled
    }

    public var canWrite: Bool { caps == "full" }

    private enum CodingKeys: String, CodingKey {
        case id, name, caps, createdAt, current, pushEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let decodedId = container.string(.id)
        self.id = decodedId.isEmpty ? (alt?.string(.deviceId) ?? "") : decodedId
        self.name = container.string(.name)
        self.caps = container.string(.caps)
        self.createdAt = container.optionalInt(.createdAt)
        self.current = container.bool(.current, default: false)
        self.pushEnabled = container.optionalBool(.pushEnabled)
    }
}

public struct DevicesResponse: Codable, Sendable, Equatable {
    public var devices: [DeviceInfo]

    public init(devices: [DeviceInfo] = []) {
        self.devices = devices
    }

    private enum CodingKeys: String, CodingKey {
        case devices
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.devices = container.lossyArray(DeviceInfo.self, forKey: .devices)
    }
}

public struct DeviceCapsResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var device: DeviceInfo?

    public init(ok: Bool = true, device: DeviceInfo? = nil) {
        self.ok = ok
        self.device = device
    }

    private enum CodingKeys: String, CodingKey {
        case ok, device
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = container.bool(.ok, default: true)
        self.device = try? container.decodeIfPresent(DeviceInfo.self, forKey: .device)
    }
}

public struct VersionSession: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var cwd: String
    public var live: Bool
    public var busy: Bool
    public var protocolVersion: Int?
    public var features: [String]
    public var legacy: Bool
    public var canReload: Bool

    public init(
        id: String = "", title: String = "", cwd: String = "",
        live: Bool = true, busy: Bool = false, protocolVersion: Int? = nil,
        features: [String] = [], legacy: Bool = false, canReload: Bool = false
    ) {
        self.id = id; self.title = title; self.cwd = cwd
        self.live = live; self.busy = busy; self.protocolVersion = protocolVersion
        self.features = features; self.legacy = legacy; self.canReload = canReload
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, cwd, live, busy, features, legacy, canReload
        case protocolVersion = "protocol"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = c.string(.id)
        self.title = c.string(.title)
        self.cwd = c.string(.cwd)
        self.live = c.bool(.live, default: true)
        self.busy = c.bool(.busy, default: false)
        self.protocolVersion = c.optionalInt(.protocolVersion)
        self.features = c.stringArray(.features)
        self.legacy = c.bool(.legacy, default: false)
        self.canReload = c.bool(.canReload, default: false)
    }
}

public struct ReloadSkip: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var reason: String
}

public struct ReloadFailure: Codable, Sendable, Equatable, Hashable {
    public var id: String
    public var msg: String
}

public struct ReloadSessionsResponse: Codable, Sendable, Equatable, Hashable {
    public var ok: Bool
    public var reloaded: [String]
    public var skipped: [ReloadSkip]
    public var failed: [ReloadFailure]

    public init(ok: Bool = false, reloaded: [String] = [], skipped: [ReloadSkip] = [], failed: [ReloadFailure] = []) {
        self.ok = ok; self.reloaded = reloaded; self.skipped = skipped; self.failed = failed
    }

    private enum CodingKeys: String, CodingKey { case ok, reloaded, skipped, failed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.reloaded = c.stringArray(.reloaded)
        self.skipped = c.lossyArray(ReloadSkip.self, forKey: .skipped)
        self.failed = c.lossyArray(ReloadFailure.self, forKey: .failed)
    }
}

public struct VersionInfo: Codable, Sendable, Equatable, Hashable {
    public var apiVersion: String
    public var viewerRev: String
    public var bridgeProtocol: Int
    public var minAppVersion: String
    public var sessions: [VersionSession]

    public init(
        apiVersion: String = "", viewerRev: String = "", bridgeProtocol: Int = 0,
        minAppVersion: String = "", sessions: [VersionSession] = []
    ) {
        self.apiVersion = apiVersion; self.viewerRev = viewerRev
        self.bridgeProtocol = bridgeProtocol; self.minAppVersion = minAppVersion
        self.sessions = sessions
    }

    private enum CodingKeys: String, CodingKey { case apiVersion, viewerRev, bridgeProtocol, minAppVersion, sessions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.apiVersion = c.string(.apiVersion)
        self.viewerRev = c.string(.viewerRev)
        self.bridgeProtocol = c.int(.bridgeProtocol, default: 0)
        self.minAppVersion = c.string(.minAppVersion)
        self.sessions = c.lossyArray(VersionSession.self, forKey: .sessions)
    }
}

public struct HealthResponse: Codable, Sendable, Equatable, Hashable {
    public var ok: Bool
    public var version: String

    public init(ok: Bool = false, version: String = "") {
        self.ok = ok
        self.version = version
    }

    private enum CodingKeys: String, CodingKey {
        case ok, version
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = container.bool(.ok, default: false)
        self.version = container.string(.version)
    }
}

public struct QueueItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var i: Int
    public var text: String
    public var at: Double
    public var image: Bool

    public init(i: Int, text: String, at: Double = 0, image: Bool = false) {
        self.i = i
        self.text = text
        self.at = at
        self.image = image
    }

    public var id: Int { i }

    private enum CodingKeys: String, CodingKey {
        case i, text, at, image
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.i = container.int(.i, default: 0)
        self.text = container.string(.text)
        self.at = container.double(.at, default: 0)
        self.image = container.bool(.image, default: false)
    }
}

public struct Queue: Codable, Sendable, Equatable, Hashable {
    public var items: [QueueItem]
    public var pending: Bool
    public var armed: Bool

    public init(items: [QueueItem] = [], pending: Bool = false, armed: Bool = true) {
        self.items = items
        self.pending = pending
        self.armed = armed
    }

    private enum CodingKeys: String, CodingKey {
        case items, pending, armed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = container.lossyArray(QueueItem.self, forKey: .items)
        self.pending = container.bool(.pending, default: false)
        self.armed = container.bool(.armed, default: true)
    }
}

public struct Suggestion: Codable, Sendable, Equatable, Hashable {
    public var text: String
    public var desc: String
    public var current: Bool
    /// Section hint from the bridge: builtin / extension / prompt / skill / model.
    public var group: String?

    public init(text: String, desc: String = "", current: Bool = false, group: String? = nil) {
        self.text = text
        self.desc = desc
        self.current = current
        self.group = group
    }

    private enum CodingKeys: String, CodingKey {
        case text, desc, current, group
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let decodedText = container.string(.text)
        if !decodedText.isEmpty {
            self.text = decodedText
        } else if let label = alt?.optionalString(.label), !label.isEmpty {
            self.text = label
        } else {
            self.text = alt?.string(.insert) ?? ""
        }
        let decodedDesc = container.string(.desc)
        self.desc = decodedDesc.isEmpty ? (alt?.string(.description) ?? "") : decodedDesc
        self.current = container.bool(.current, default: false)
        self.group = container.optionalString(.group)
    }
}

public struct SuggestionPage: Sendable, Equatable, Hashable {
    public var items: [Suggestion]
    public var total: Int?
    public var offset: Int?
    public var limit: Int?
    public var hasMore: Bool

    public init(
        items: [Suggestion] = [],
        total: Int? = nil,
        offset: Int? = nil,
        limit: Int? = nil,
        hasMore: Bool = false
    ) {
        self.items = items
        self.total = total
        self.offset = offset
        self.limit = limit
        self.hasMore = hasMore
    }
}

public struct History: Codable, Sendable, Equatable, Hashable {
    public var items: [String]

    public init(items: [String] = []) {
        self.items = items
    }

    private enum CodingKeys: String, CodingKey {
        case items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.items = container.stringArray(.items)
    }
}

public struct BgLog: Codable, Sendable, Equatable, Hashable {
    public var ok: Bool
    public var id: String?
    public var msg: String
    public var text: String

    public init(ok: Bool = true, id: String? = nil, msg: String = "", text: String = "") {
        self.ok = ok
        self.id = id
        self.msg = msg
        self.text = text
    }

    private enum CodingKeys: String, CodingKey {
        case ok, id, msg, text
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        self.ok = container.bool(.ok, default: false)
        let decodedId = container.optionalString(.id)
        self.id = decodedId?.isEmpty == true ? nil : decodedId
        let decodedMsg = container.string(.msg)
        self.msg = decodedMsg.isEmpty ? (alt?.string(.error) ?? "") : decodedMsg
        self.text = container.string(.text)
    }
}

/// One image uploaded with a user message (`POST /sessions/{sid}/messages`).
/// `data` is canonical base64; `mime` is one of jpeg/png/webp/gif.
public struct OutgoingImage: Encodable, Sendable, Equatable {
    public static let maxCount = 4
    public let data: String
    public let mime: String

    public init(data: String, mime: String) {
        self.data = data
        self.mime = mime
    }
}

public struct ImageData: Sendable, Equatable {
    public let data: Data
    public let mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

// MARK: - Project file browser (GET /files, GET /file)

public struct FileEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var kind: String
    public var size: Int
    public var mtime: String

    public var id: String { path }
    public var isDirectory: Bool { kind == "dir" }

    public init(name: String, path: String, kind: String = "file", size: Int = 0, mtime: String = "") {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.mtime = mtime
    }

    private enum CodingKeys: String, CodingKey { case name, path, kind, size, mtime }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = container.string(.name)
        self.path = container.string(.path)
        self.kind = container.string(.kind)
        self.size = container.int(.size, default: 0)
        self.mtime = container.string(.mtime)
    }
}

public struct FileListing: Codable, Sendable, Equatable, Hashable {
    public var root: String
    public var path: String
    public var parent: String
    public var entries: [FileEntry]
    public var truncated: Bool

    public init(root: String = "", path: String = "", parent: String = "",
                entries: [FileEntry] = [], truncated: Bool = false) {
        self.root = root
        self.path = path
        self.parent = parent
        self.entries = entries
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey { case root, path, parent, entries, truncated }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.root = container.string(.root)
        self.path = container.string(.path)
        self.parent = container.string(.parent)
        self.entries = container.lossyArray(FileEntry.self, forKey: .entries)
        self.truncated = container.bool(.truncated, default: false)
    }
}

public struct FileContent: Codable, Sendable, Equatable, Hashable {
    public var kind: String
    public var path: String
    public var size: Int
    public var truncated: Bool
    public var language: String?
    public var mime: String?
    public var content: String?

    public init(kind: String = "text", path: String = "", size: Int = 0, truncated: Bool = false,
                language: String? = nil, mime: String? = nil, content: String? = nil) {
        self.kind = kind
        self.path = path
        self.size = size
        self.truncated = truncated
        self.language = language
        self.mime = mime
        self.content = content
    }

    private enum CodingKeys: String, CodingKey {
        case kind, path, size, truncated, language, mime, content
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kind = container.string(.kind)
        self.path = container.string(.path)
        self.size = container.int(.size, default: 0)
        self.truncated = container.bool(.truncated, default: false)
        let decodedLanguage = container.optionalString(.language)
        self.language = decodedLanguage?.isEmpty == true ? nil : decodedLanguage
        let decodedMime = container.optionalString(.mime)
        self.mime = decodedMime?.isEmpty == true ? nil : decodedMime
        self.content = container.optionalString(.content)
    }
}

// MARK: - agent-autoloop cards

/// One open decision card mirrored from the local agent-autoloop hub.
/// Field whitelist matches the viewer's 20-key `AutoloopCard` (no link/ref/about/fyi).
public struct AutoloopCard: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int
    public var version: Int
    public var kind: String
    public var state: String
    public var title: String
    public var text: String
    public var options: [String]
    public var recommend: Int?
    public var rule: String
    public var lane: String
    public var tags: [String]
    public var createdAt: String
    public var decidedAt: String?
    public var closedAt: String?
    /// 0-based option index (mirrors the hub); nil while open.
    public var choice: Int?
    public var answer: String?
    public var by: String?
    /// Outcome summary (≤160 chars); empty on servers predating Step 2.
    public var result: String
    /// Business line attribution (WP3); empty = unattributed.
    public var lineId: String
    public var lineName: String

    public init(id: Int, version: Int = 0, kind: String = "ask", state: String = "open",
                title: String = "", text: String = "", options: [String] = [],
                recommend: Int? = nil, rule: String = "", lane: String = "",
                tags: [String] = [], createdAt: String = "", decidedAt: String? = nil,
                closedAt: String? = nil, choice: Int? = nil, answer: String? = nil,
                by: String? = nil, result: String = "", lineId: String = "",
                lineName: String = "") {
        self.id = id
        self.version = version
        self.kind = kind
        self.state = state
        self.title = title
        self.text = text
        self.options = options
        self.recommend = recommend
        self.rule = rule
        self.lane = lane
        self.tags = tags
        self.createdAt = createdAt
        self.decidedAt = decidedAt
        self.closedAt = closedAt
        self.choice = choice
        self.answer = answer
        self.by = by
        self.result = result
        self.lineId = lineId
        self.lineName = lineName
    }

    private enum CodingKeys: String, CodingKey {
        case id, version, kind, state, title, text, options, recommend, rule, lane, tags
        case createdAt, decidedAt, closedAt, choice, answer, by, result, lineId, lineName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = c.int(.id, default: 0)
        guard decodedId > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c,
                                                   debugDescription: "card id must be positive")
        }
        self.id = decodedId
        self.version = c.int(.version, default: 0)
        self.kind = c.string(.kind)
        self.state = c.string(.state)
        self.title = c.string(.title)
        self.text = c.string(.text)
        self.options = c.stringArray(.options)
        self.recommend = c.optionalInt(.recommend)
        self.rule = c.string(.rule)
        self.lane = c.string(.lane)
        self.tags = c.stringArray(.tags)
        self.createdAt = c.string(.createdAt)
        self.decidedAt = c.optionalString(.decidedAt)
        self.closedAt = c.optionalString(.closedAt)
        self.choice = c.optionalInt(.choice)
        self.answer = c.optionalString(.answer)
        self.by = c.optionalString(.by)
        // Step 2 fields default for servers that predate them.
        self.result = c.string(.result)
        self.lineId = c.string(.lineId)
        self.lineName = c.string(.lineName)
    }
}

/// Decided/closed card summary shown in the recent list (12 keys, no body).
public struct AutoloopRecentCard: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int
    public var kind: String
    public var state: String
    public var title: String
    public var rule: String
    public var by: String?
    public var choice: Int?
    public var decidedAt: String?
    public var closedAt: String?
    /// What happened after the decision (≤160 chars); empty when the hub has none.
    public var result: String
    public var lineId: String
    public var lineName: String

    public init(id: Int, kind: String = "", state: String = "", title: String = "",
                rule: String = "", by: String? = nil, choice: Int? = nil,
                decidedAt: String? = nil, closedAt: String? = nil,
                result: String = "", lineId: String = "", lineName: String = "") {
        self.id = id
        self.kind = kind
        self.state = state
        self.title = title
        self.rule = rule
        self.by = by
        self.choice = choice
        self.decidedAt = decidedAt
        self.closedAt = closedAt
        self.result = result
        self.lineId = lineId
        self.lineName = lineName
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, state, title, rule, by, choice, decidedAt, closedAt
        case result, lineId, lineName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = c.int(.id, default: 0)
        guard decodedId > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c,
                                                   debugDescription: "card id must be positive")
        }
        self.id = decodedId
        self.kind = c.string(.kind)
        self.state = c.string(.state)
        self.title = c.string(.title)
        self.rule = c.string(.rule)
        self.by = c.optionalString(.by)
        self.choice = c.optionalInt(.choice)
        self.decidedAt = c.optionalString(.decidedAt)
        self.closedAt = c.optionalString(.closedAt)
        self.result = c.string(.result)
        self.lineId = c.string(.lineId)
        self.lineName = c.string(.lineName)
    }

    /// Decision time falls back to closedAt because notice cards only set closedAt.
    public var decidedAtOrClosedAt: String? { decidedAt ?? closedAt }
}

/// A rule claimed by more than one business line (`GET /api/v1/autoloop`
/// `mappingErrors`, Step 2 WP3). Cards of a contested rule stay unattributed until the
/// ledger declares the rule for one line only.
public struct AutoloopMappingError: Codable, Sendable, Equatable, Hashable {
    public var rule: String
    public var lines: [String]

    public init(rule: String, lines: [String]) {
        self.rule = rule
        self.lines = lines
    }

    private enum CodingKeys: String, CodingKey {
        case rule, lines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rule = c.string(.rule)
        guard !rule.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .rule, in: c,
                                                   debugDescription: "mapping error needs a rule")
        }
        self.rule = rule
        self.lines = c.stringArray(.lines)
    }
}

/// Lightweight hub runtime line (one row under the card section).
public struct AutoloopStatus: Codable, Sendable, Equatable, Hashable {
    public var running: Int
    public var queued: Int
    public var doneToday: Int
    public var openCards: Int
    /// `spending.today.cost` only when missingCost == 0; otherwise nil (incomplete).
    public var costToday: Double?
    public var costMissing: Int
    public var updatedAt: Int

    public init(running: Int = 0, queued: Int = 0, doneToday: Int = 0, openCards: Int = 0,
                costToday: Double? = nil, costMissing: Int = 0, updatedAt: Int = 0) {
        self.running = running
        self.queued = queued
        self.doneToday = doneToday
        self.openCards = openCards
        self.costToday = costToday
        self.costMissing = costMissing
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case running, queued, doneToday, openCards, costToday, costMissing, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.running = c.int(.running, default: 0)
        self.queued = c.int(.queued, default: 0)
        self.doneToday = c.int(.doneToday, default: 0)
        self.openCards = c.int(.openCards, default: 0)
        self.costToday = c.optionalDouble(.costToday)
        self.costMissing = c.int(.costMissing, default: 0)
        self.updatedAt = c.int(.updatedAt, default: 0)
    }
}

/// `GET /api/v1/autoloop` response. Bad cards are dropped individually (lossyArray).
public struct AutoloopOverview: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// nil = first poll not finished yet (render nothing, never a stale banner).
    public var ok: Bool?
    public var error: String?
    public var cards: [AutoloopCard]
    public var recent: [AutoloopRecentCard]
    public var status: AutoloopStatus?
    /// Rules claimed by several lines (Step 2 WP3); empty for servers that predate it.
    public var mappingErrors: [AutoloopMappingError]

    public init(enabled: Bool = false, ok: Bool? = nil, error: String? = nil,
                cards: [AutoloopCard] = [], recent: [AutoloopRecentCard] = [],
                status: AutoloopStatus? = nil,
                mappingErrors: [AutoloopMappingError] = []) {
        self.enabled = enabled
        self.ok = ok
        self.error = error
        self.cards = cards
        self.recent = recent
        self.status = status
        self.mappingErrors = mappingErrors
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, ok, error, cards, recent, status, mappingErrors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = c.bool(.enabled, default: false)
        self.ok = c.optionalBool(.ok)
        let err = c.optionalString(.error)
        self.error = err?.isEmpty == true ? nil : err
        self.cards = c.lossyArray(AutoloopCard.self, forKey: .cards)
        self.recent = c.lossyArray(AutoloopRecentCard.self, forKey: .recent)
        self.mappingErrors = c.lossyArray(AutoloopMappingError.self, forKey: .mappingErrors)
        if let value = try? c.decodeIfPresent(AutoloopStatus.self, forKey: .status) {
            self.status = value
        } else {
            self.status = nil
        }
    }
}

/// `POST /api/v1/autoloop/cards/{id}/answer|resolve` response.
public struct AutoloopActionResponse: Codable, Sendable, Equatable {
    public var ok: Bool
    public var changed: Bool?
    public var state: String?
    public var error: String?

    public init(ok: Bool = false, changed: Bool? = nil, state: String? = nil,
                error: String? = nil) {
        self.ok = ok
        self.changed = changed
        self.state = state
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case ok, changed, state, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = c.bool(.ok, default: false)
        self.changed = c.optionalBool(.changed)
        self.state = c.optionalString(.state)
        let err = c.optionalString(.error)
        self.error = err?.isEmpty == true ? nil : err
    }
}
