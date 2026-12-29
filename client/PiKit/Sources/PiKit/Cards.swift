import Foundation

// MARK: - Ask

public struct AskOption: Codable, Sendable, Equatable, Hashable {
    public var label: String
    public var description: String
    public var hasPreview: Bool

    public init(label: String = "", description: String = "", hasPreview: Bool = false) {
        self.label = label
        self.description = description
        self.hasPreview = hasPreview
    }

    private enum CodingKeys: String, CodingKey {
        case label, description, hasPreview
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.label = container.string(.label)
        self.description = container.string(.description)
        self.hasPreview = container.bool(.hasPreview, default: false)
    }
}

public struct AskQuestion: Codable, Sendable, Equatable, Hashable {
    public var question: String
    public var header: String
    public var multiSelect: Bool
    public var options: [AskOption]

    public init(question: String = "", header: String = "", multiSelect: Bool = false, options: [AskOption] = []) {
        self.question = question
        self.header = header
        self.multiSelect = multiSelect
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case question, header, multiSelect, options
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.question = container.string(.question)
        self.header = container.string(.header)
        self.multiSelect = container.bool(.multiSelect, default: false)
        self.options = container.lossyArray(AskOption.self, forKey: .options)
    }
}

public struct AskCard: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var toolCallId: String
    public var questions: [AskQuestion]
    public var at: Int?

    public init(toolCallId: String, questions: [AskQuestion] = [], at: Int? = nil) {
        self.toolCallId = toolCallId
        self.questions = questions
        self.at = at
    }

    public var id: String { toolCallId }

    private enum CodingKeys: String, CodingKey {
        case toolCallId, questions, at
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let identifier = container.string(.toolCallId)
        self.toolCallId = identifier.isEmpty ? (alt?.string(.id) ?? "") : identifier
        self.questions = container.lossyArray(AskQuestion.self, forKey: .questions)
        self.at = container.optionalInt(.at)
    }
}

// MARK: - Approval

public struct ApprovalCard: Codable, Sendable, Equatable, Hashable {
    public var id: String?
    public var pid: Int?
    public var reason: String
    public var command: String
    public var at: Int?
    public var timeoutMs: Int?

    public init(
        id: String? = nil,
        pid: Int? = nil,
        reason: String = "",
        command: String = "",
        at: Int? = nil,
        timeoutMs: Int? = nil
    ) {
        self.id = id
        self.pid = pid
        self.reason = reason
        self.command = command
        self.at = at
        self.timeoutMs = timeoutMs
    }

    private enum CodingKeys: String, CodingKey {
        case id, pid, reason, command, at, timeoutMs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = container.optionalString(.id)
        self.id = decodedId?.isEmpty == true ? nil : decodedId
        self.pid = container.optionalInt(.pid)
        self.reason = container.string(.reason)
        self.command = container.string(.command)
        self.at = container.optionalInt(.at)
        self.timeoutMs = container.optionalInt(.timeoutMs)
    }
}

// MARK: - Todos

public enum TodoStatus: Sendable, Equatable, Hashable {
    case pending
    case inProgress
    case completed
    case deleted
    case other(String)

    public init(rawValue: String) {
        switch rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "pending", "":
            self = .pending
        case "in_progress", "in-progress", "inprogress", "active":
            self = .inProgress
        case "completed", "complete", "done":
            self = .completed
        case "deleted":
            self = .deleted
        default:
            self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .pending: return "pending"
        case .inProgress: return "in_progress"
        case .completed: return "completed"
        case .deleted: return "deleted"
        case .other(let value): return value
        }
    }
}

extension TodoStatus: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self.init(rawValue: value)
        } else {
            self = .pending
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct TodoItem: Codable, Sendable, Equatable, Hashable {
    public var id: Int
    public var subject: String
    public var status: TodoStatus
    public var description: String?
    public var activeForm: String?
    public var owner: String?
    public var blockedBy: [Int]

    public init(
        id: Int,
        subject: String,
        status: TodoStatus = .pending,
        description: String? = nil,
        activeForm: String? = nil,
        owner: String? = nil,
        blockedBy: [Int] = []
    ) {
        self.id = id
        self.subject = subject
        self.status = status
        self.description = description
        self.activeForm = activeForm
        self.owner = owner
        self.blockedBy = blockedBy
    }

    public var isCompleted: Bool { status == .completed }
    public var isActive: Bool { status == .pending || status == .inProgress }
    public var isDeleted: Bool { status == .deleted }

    private enum CodingKeys: String, CodingKey {
        case id, subject, status, description, activeForm, owner, blockedBy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        self.id = container.int(.id, default: 0)
        let decodedSubject = container.string(.subject)
        self.subject = decodedSubject.isEmpty
            ? (alt?.string(.description) ?? "")
            : decodedSubject
        if let rawStatus = try? container.decode(String.self, forKey: .status) {
            self.status = TodoStatus(rawValue: rawStatus)
        } else {
            self.status = .pending
        }
        self.description = container.optionalString(.description)
        var decodedActiveForm = container.optionalString(.activeForm)
        if decodedActiveForm == nil {
            decodedActiveForm = alt?.optionalString(.active)
        }
        self.activeForm = decodedActiveForm
        self.owner = container.optionalString(.owner)
        let primaryBlocked = container.intArray(.blockedBy)
        if !primaryBlocked.isEmpty || container.hasValue(.blockedBy) {
            self.blockedBy = primaryBlocked
        } else {
            self.blockedBy = alt?.intArray(.blocked) ?? []
        }
    }
}

// MARK: - Background tasks

public struct BackgroundTask: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var status: String
    public var command: String
    public var outputPath: String
    public var startTime: Int
    public var endTime: Int
    public var exitCode: Int?
    public var error: String
    public var isAgent: Bool

    public init(
        id: String,
        name: String = "",
        status: String = "",
        command: String = "",
        outputPath: String = "",
        startTime: Int = 0,
        endTime: Int = 0,
        exitCode: Int? = nil,
        error: String = "",
        isAgent: Bool = false
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.command = command
        self.outputPath = outputPath
        self.startTime = startTime
        self.endTime = endTime
        self.exitCode = exitCode
        self.error = error
        self.isAgent = isAgent
    }

    public var isRunning: Bool { status == "running" }

    private enum CodingKeys: String, CodingKey {
        case id, name, status, command, outputPath, startTime, endTime, exitCode, error, isAgent
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedId = container.string(.id)
        self.id = decodedId
        let decodedName = container.string(.name)
        self.name = decodedName.isEmpty ? decodedId : decodedName
        self.status = container.string(.status)
        self.command = container.string(.command)
        self.outputPath = container.string(.outputPath)
        self.startTime = container.int(.startTime, default: 0)
        self.endTime = container.int(.endTime, default: 0)
        self.exitCode = container.optionalInt(.exitCode)
        self.error = container.string(.error)
        self.isAgent = container.bool(.isAgent, default: false)
    }
}

// MARK: - Workflows

public struct WorkflowPhase: Codable, Sendable, Equatable, Hashable {
    public var phase: String
    public var after: Int

    public init(phase: String = "", after: Int = 0) {
        self.phase = phase
        self.after = after
    }

    private enum CodingKeys: String, CodingKey {
        case phase, after
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.phase = container.string(.phase)
        self.after = container.int(.after, default: 0)
    }
}

public struct WorkflowAgent: Codable, Sendable, Equatable, Hashable {
    public var label: String
    public var state: String
    public var model: String
    public var tokens: Int
    public var cost: Double
    public var ms: Int

    public init(
        label: String = "",
        state: String = "",
        model: String = "",
        tokens: Int = 0,
        cost: Double = 0,
        ms: Int = 0
    ) {
        self.label = label
        self.state = state
        self.model = model
        self.tokens = tokens
        self.cost = cost
        self.ms = ms
    }

    private enum CodingKeys: String, CodingKey {
        case label, state, model, tokens, cost, ms
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let decodedLabel = container.string(.label)
        self.label = decodedLabel.isEmpty ? (alt?.string(.name) ?? "") : decodedLabel
        self.state = container.string(.state)
        var decodedModel = container.string(.model)
        if decodedModel.isEmpty, let modelObject = try? container.decode(WorkflowModelObject.self, forKey: .model) {
            if modelObject.model.isEmpty {
                decodedModel = modelObject.thinking
            } else if modelObject.thinking.isEmpty {
                decodedModel = modelObject.model
            } else {
                decodedModel = "\(modelObject.model):\(modelObject.thinking)"
            }
        }
        self.model = decodedModel
        let accounting = alt.flatMap { try? $0.decode(WorkflowAccounting.self, forKey: .accounting) }
        if container.hasValue(.tokens) {
            self.tokens = container.int(.tokens, default: 0)
        } else if let accounting {
            self.tokens = accounting.input + accounting.output
        } else {
            self.tokens = 0
        }
        if container.hasValue(.cost) {
            self.cost = container.double(.cost, default: 0)
        } else {
            self.cost = accounting?.cost ?? 0
        }
        if container.hasValue(.ms) {
            self.ms = container.int(.ms, default: 0)
        } else {
            self.ms = alt?.int(.durationMs, default: 0) ?? 0
        }
    }
}

private struct WorkflowModelObject: Decodable {
    let model: String
    let thinking: String

    private enum CodingKeys: String, CodingKey {
        case model, thinking
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.model = container.string(.model)
        self.thinking = container.string(.thinking)
    }
}

private struct WorkflowAccounting: Decodable {
    let input: Int
    let output: Int
    let cost: Double

    private enum CodingKeys: String, CodingKey {
        case input, output, cost
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.input = container.int(.input, default: 0)
        self.output = container.int(.output, default: 0)
        self.cost = container.double(.cost, default: 0)
    }
}

private struct WorkflowUsage: Decodable {
    let tokens: Int
    let costUsd: Double
    let durationMs: Int

    private enum CodingKeys: String, CodingKey {
        case tokens, costUsd, durationMs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tokens = container.int(.tokens, default: 0)
        self.costUsd = container.double(.costUsd, default: 0)
        self.durationMs = container.int(.durationMs, default: 0)
    }
}

public struct WorkflowCard: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var state: String
    public var phase: String
    public var history: [WorkflowPhase]
    public var agents: [WorkflowAgent]
    public var tokens: Int
    public var cost: Double
    public var ms: Int

    public init(
        name: String = "",
        state: String = "",
        phase: String = "",
        history: [WorkflowPhase] = [],
        agents: [WorkflowAgent] = [],
        tokens: Int = 0,
        cost: Double = 0,
        ms: Int = 0
    ) {
        self.name = name
        self.state = state
        self.phase = phase
        self.history = history
        self.agents = agents
        self.tokens = tokens
        self.cost = cost
        self.ms = ms
    }

    private enum CodingKeys: String, CodingKey {
        case name, state, phase, history, agents, tokens, cost, ms
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let usage = alt.flatMap { try? $0.decode(WorkflowUsage.self, forKey: .usage) }
        let decodedName = container.string(.name)
        self.name = decodedName.isEmpty ? (alt?.string(.workflowName) ?? "") : decodedName
        self.state = container.string(.state)
        self.phase = container.string(.phase)
        self.history = container.lossyArray(WorkflowPhase.self, forKey: .history)
        self.agents = container.lossyArray(WorkflowAgent.self, forKey: .agents)
        if container.hasValue(.tokens) {
            self.tokens = container.int(.tokens, default: 0)
        } else {
            self.tokens = usage?.tokens ?? 0
        }
        if container.hasValue(.cost) {
            self.cost = container.double(.cost, default: 0)
        } else {
            self.cost = usage?.costUsd ?? alt?.double(.costUsd, default: 0) ?? 0
        }
        if container.hasValue(.ms) {
            self.ms = container.int(.ms, default: 0)
        } else if let duration = alt?.optionalInt(.durationMs) {
            self.ms = duration
        } else {
            self.ms = usage?.durationMs ?? 0
        }
    }
}

// MARK: - Subagents

public struct SubagentRun: Codable, Sendable, Equatable, Hashable {
    public var id: String?
    public var active: Bool
    public var state: String
    public var agent: String
    public var task: String
    public var lastTool: String
    public var tokens: Int
    public var cost: Double
    public var turns: Int
    public var tools: Int
    public var step: Int
    public var stepCount: Int
    public var startTime: Int?
    public var endTime: Int?
    public var ms: Int
    /// Parent workflow run id and derived relation (`parallel|serial|mixed`) for
    /// pi-subagents workflow children; nil for standalone runs.
    public var workflowId: String?
    public var workflowRelation: String?

    public init(
        id: String? = nil,
        active: Bool = false,
        state: String = "",
        agent: String = "",
        task: String = "",
        lastTool: String = "",
        tokens: Int = 0,
        cost: Double = 0,
        turns: Int = 0,
        tools: Int = 0,
        step: Int = 1,
        stepCount: Int = 1,
        startTime: Int? = nil,
        endTime: Int? = nil,
        ms: Int = 0,
        workflowId: String? = nil,
        workflowRelation: String? = nil
    ) {
        self.id = id
        self.active = active
        self.state = state
        self.agent = agent
        self.task = task
        self.lastTool = lastTool
        self.tokens = tokens
        self.cost = cost
        self.turns = turns
        self.tools = tools
        self.step = step
        self.stepCount = stepCount
        self.startTime = startTime
        self.endTime = endTime
        self.ms = ms
        self.workflowId = workflowId
        self.workflowRelation = workflowRelation
    }

    private enum CodingKeys: String, CodingKey {
        case id, active, state, agent, task, lastTool, tokens, cost, turns, tools, step, stepCount, startTime, endTime, ms, workflowId, workflowRelation
    }

    private static let activeStates: Set<String> = ["queued", "running", "starting", "pending", "blocked"]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let alt = try? decoder.container(keyedBy: AliasKey.self)
        let decodedId = container.optionalString(.id)
        if decodedId?.isEmpty == true {
            self.id = alt?.optionalString(.runId)
        } else {
            self.id = decodedId ?? alt?.optionalString(.runId)
        }
        let decodedState = container.string(.state)
        self.state = decodedState
        if let decodedActive = container.optionalBool(.active) {
            self.active = decodedActive
        } else {
            self.active = Self.activeStates.contains(decodedState.lowercased())
        }
        self.agent = container.string(.agent)
        self.task = container.string(.task)
        self.lastTool = container.string(.lastTool)
        self.tokens = container.int(.tokens, default: 0)
        self.cost = container.double(.cost, default: 0)
        self.turns = container.int(.turns, default: 0)
        self.tools = container.int(.tools, default: 0)
        self.step = container.int(.step, default: 1)
        self.stepCount = container.int(.stepCount, default: 1)
        self.startTime = container.optionalInt(.startTime)
        self.endTime = container.optionalInt(.endTime)
        self.ms = container.int(.ms, default: 0)
        let wid = container.optionalString(.workflowId)
        self.workflowId = wid?.isEmpty == true ? nil : wid
        let rel = container.optionalString(.workflowRelation)
        self.workflowRelation = rel?.isEmpty == true ? nil : rel
    }
}

/// Detail payload for `GET /sessions/{sid}/subagents/{runId}`: live summary +
/// normalized child transcript window (user/assistant/tool rows with thinking and
/// tool calls/results) so a running subagent can be inspected while it works.
public struct SubagentDetail: Codable, Sendable, Equatable, Hashable {
    public var run: SubagentRun
    public var messages: [Message]
    public var totalMessages: Int
    public var truncated: Bool
    public var hasTranscript: Bool

    public init(
        run: SubagentRun,
        messages: [Message] = [],
        totalMessages: Int = 0,
        truncated: Bool = false,
        hasTranscript: Bool = false
    ) {
        self.run = run
        self.messages = messages
        self.totalMessages = totalMessages
        self.truncated = truncated
        self.hasTranscript = hasTranscript
    }

    private enum CodingKeys: String, CodingKey {
        case run, messages, totalMessages, truncated, hasTranscript
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.run = (try? container.decode(SubagentRun.self, forKey: .run)) ?? SubagentRun()
        self.messages = container.lossyArray(Message.self, forKey: .messages)
        self.totalMessages = container.int(.totalMessages, default: self.messages.count)
        self.truncated = container.bool(.truncated, default: false)
        self.hasTranscript = container.bool(.hasTranscript, default: !self.messages.isEmpty)
    }
}

// MARK: - Cards container

public struct Cards: Codable, Sendable, Equatable, Hashable {
    public var ask: [AskCard]
    public var approval: ApprovalCard?
    public var queue: [QueueItem]
    public var todos: [TodoItem]
    public var bg: [BackgroundTask]
    public var workflows: [WorkflowCard]
    public var subagents: [SubagentRun]

    public init(
        ask: [AskCard] = [],
        approval: ApprovalCard? = nil,
        queue: [QueueItem] = [],
        todos: [TodoItem] = [],
        bg: [BackgroundTask] = [],
        workflows: [WorkflowCard] = [],
        subagents: [SubagentRun] = []
    ) {
        self.ask = ask
        self.approval = approval
        self.queue = queue
        self.todos = todos
        self.bg = bg
        self.workflows = workflows
        self.subagents = subagents
    }

    private enum CodingKeys: String, CodingKey {
        case ask, approval, queue, todos, bg, workflows, subagents
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ask = container.lossyArray(AskCard.self, forKey: .ask)
        self.approval = try? container.decode(ApprovalCard.self, forKey: .approval)
        if let items = try? container.decode([Lossy<QueueItem>].self, forKey: .queue) {
            self.queue = items.compactMap(\.value)
        } else if let queueObject = try? container.decode(Queue.self, forKey: .queue) {
            self.queue = queueObject.items
        } else {
            self.queue = []
        }
        self.todos = container.lossyArray(TodoItem.self, forKey: .todos)
        self.bg = container.lossyArray(BackgroundTask.self, forKey: .bg)
        self.workflows = container.lossyArray(WorkflowCard.self, forKey: .workflows)
        self.subagents = container.lossyArray(SubagentRun.self, forKey: .subagents)
    }
}
