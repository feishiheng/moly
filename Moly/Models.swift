import Foundation

enum GoalStatus: String, Codable, Equatable, Sendable {
    case draft
    case active
    case paused
    case completed
}

enum MilestoneStatus: String, Codable, Equatable, Sendable {
    case pending
    case active
    case completed
    case blocked
}

enum ActionStatus: String, Codable, Equatable, Sendable {
    case ready
    case deferred
    case paused
    case blocked
    case completed
    case superseded
    case cancelled
}

enum PlanningOperation: String, Codable, Equatable, Sendable {
    case clarifyGoal
    case createOrRevisePlan
    case chooseNextAction
    case handleFeedback
    case assessCompletion
}

enum PlanningDecision: String, Codable, Equatable, Sendable {
    case askQuestion
    case proposePlan
    case proposeAction
    case revisePlan
    case horizonComplete
    case goalCompleteCandidate
    case cannotPlan
}

enum PlanningBoundaryKind: String, Codable, Equatable, Sendable {
    case horizonComplete
    case goalCompleteCandidate
    case cannotPlan
}

enum ReminderKind: String, Codable, Equatable, Sendable {
    case action
    case planning
}

struct Goal: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var intent: String
    var desiredOutcome: String
    var successCriteria: [String]
    var hardConstraints: [String]
    var why: String
    var context: String
    var status: GoalStatus
    let createdAt: Date
    var updatedAt: Date

    var displayTitle: String {
        desiredOutcome.trimmed.isEmpty ? intent : desiredOutcome
    }
}

struct Milestone: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var outcome: String
    var exitCriteria: String
    var status: MilestoneStatus
}

struct PlanHorizon: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let goalID: UUID
    var version: Int
    var milestones: [Milestone]
    var rationale: String
    var assumptions: [String]
    var changes: [String]
    let createdAt: Date

    var activeMilestone: Milestone? {
        milestones.first(where: { $0.status == .active })
    }
}

struct PlannedAction: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let goalID: UUID
    let planID: UUID
    let milestoneID: UUID
    var sourceActionID: UUID?
    var instruction: String
    var evidenceRequirement: String
    var estimatedMinutes: Int
    var whyNow: String
    var rationale: String
    var assumptions: [String]
    var changes: [String]
    var references: [String]
    var status: ActionStatus
    var resumeNote: String
    var deferCount: Int
    var deferredUntil: Date?
    var blockedReason: String?
    let createdAt: Date
    var updatedAt: Date
}

struct Evidence: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let actionID: UUID
    let goalID: UUID
    var summary: String
    var references: [String]
    let createdAt: Date
    var correctionOf: UUID?
    var consumedAt: Date?
}

struct PlanningRevision: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let goalID: UUID
    let planVersion: Int?
    let operation: PlanningOperation
    let decision: PlanningDecision
    let rationale: String
    let assumptions: [String]
    let changes: [String]
    let createdAt: Date
}

struct InboxIdea: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var text: String
    let createdAt: Date
}

struct PlanningPreferences: Codable, Equatable, Sendable {
    var globalConstraints: [String] = []
}

struct Reminder: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: ReminderKind
    let actionID: UUID?
    let fireDate: Date
}

struct PlanningAnswer: Codable, Equatable, Sendable {
    let question: String
    let answer: String
}

struct PlanningThread: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let operation: PlanningOperation
    var seed: String
    var sourceActionID: UUID?
    var answers: [PlanningAnswer]
    let createdAt: Date
}

struct PlanningQuestion: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let threadID: UUID
    let prompt: String
    let options: [String]
    let missingField: String?
    let attempt: Int
}

struct PlanProposal: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var goal: Goal
    var milestones: [Milestone]
    var rationale: String
    var assumptions: [String]
    var changes: [String]
}

struct PendingPlanningOperation: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let operation: PlanningOperation
    let contextVersion: Int
    let startedAt: Date
}

struct PlanningBoundary: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: PlanningBoundaryKind
    let title: String
    let message: String
    let rationale: String
    let missingInformation: [String]
    let createdAt: Date
}

struct GoalArchive: Codable, Equatable, Identifiable, Sendable {
    var id: UUID { goal.id }
    var goal: Goal
    var plan: PlanHorizon?
    var planHistory: [PlanHorizon]
    var actions: [PlannedAction]
    var evidence: [Evidence]
    var revisions: [PlanningRevision]
    let archivedAt: Date
}

struct AppSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 3

    var schemaVersion = currentSchemaVersion
    var contextVersion = 0
    var activeGoal: Goal?
    var plan: PlanHorizon?
    var planHistory: [PlanHorizon] = []
    var currentAction: PlannedAction?
    var actionHistory: [PlannedAction] = []
    var evidence: [Evidence] = []
    var revisions: [PlanningRevision] = []
    var archivedGoals: [GoalArchive] = []
    var inboxIdeas: [InboxIdea] = []
    var planningThread: PlanningThread?
    var pendingQuestion: PlanningQuestion?
    var pendingPlanProposal: PlanProposal?
    var pendingOperation: PendingPlanningOperation?
    var boundary: PlanningBoundary?
    var preferences = PlanningPreferences()
    var reminder: Reminder?
    var quietMessage: String?

    static var empty: AppSnapshot { AppSnapshot() }

    mutating func normalize(now: Date) {
        guard var action = currentAction else { return }
        if action.status == .deferred,
           let deferredUntil = action.deferredUntil,
           deferredUntil <= now {
            action.status = .ready
            action.deferredUntil = nil
            action.updatedAt = now
            currentAction = action
            reminder = nil
        }
    }

    func validated() throws -> AppSnapshot {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw SnapshotValidationError.unsupportedSchema
        }

        if let goal = activeGoal {
            guard !goal.intent.trimmed.isEmpty else {
                throw SnapshotValidationError.invalidGoal
            }
            if goal.status == .active {
                guard !goal.desiredOutcome.trimmed.isEmpty,
                      !goal.successCriteria.filter({ !$0.trimmed.isEmpty }).isEmpty else {
                    throw SnapshotValidationError.invalidGoal
                }
            }
        } else if plan != nil || currentAction != nil || pendingPlanProposal != nil || pendingQuestion != nil {
            throw SnapshotValidationError.inconsistentState
        }

        if let plan {
            guard let goal = activeGoal,
                  plan.goalID == goal.id,
                  (2...5).contains(plan.milestones.count),
                  plan.milestones.allSatisfy({
                      !$0.outcome.trimmed.isEmpty && !$0.exitCriteria.trimmed.isEmpty
                  }),
                  plan.milestones.filter({ $0.status == .active }).count <= 1 else {
                throw SnapshotValidationError.invalidPlan
            }
        }

        if let action = currentAction {
            guard let goal = activeGoal,
                  let plan,
                  action.goalID == goal.id,
                  action.planID == plan.id,
                  plan.milestones.contains(where: { $0.id == action.milestoneID }),
                  !action.instruction.trimmed.isEmpty,
                  !action.evidenceRequirement.trimmed.isEmpty,
                  (5...15).contains(action.estimatedMinutes) else {
                throw SnapshotValidationError.invalidAction
            }

            switch action.status {
            case .ready:
                guard action.deferredUntil == nil else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .deferred:
                guard action.deferredUntil != nil else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .paused:
                guard !action.resumeNote.trimmed.isEmpty else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .blocked:
                guard !(action.blockedReason ?? "").trimmed.isEmpty else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .completed, .superseded, .cancelled:
                throw SnapshotValidationError.inconsistentState
            }
        }

        if let proposal = pendingPlanProposal {
            guard let goal = activeGoal,
                  proposal.goal.id == goal.id,
                  (2...5).contains(proposal.milestones.count),
                  proposal.milestones.allSatisfy({
                      !$0.outcome.trimmed.isEmpty && !$0.exitCriteria.trimmed.isEmpty
                  }) else {
                throw SnapshotValidationError.invalidPlan
            }
        }

        if let question = pendingQuestion {
            guard let thread = planningThread,
                  question.threadID == thread.id,
                  !question.prompt.trimmed.isEmpty,
                  (1...3).contains(question.attempt) else {
                throw SnapshotValidationError.inconsistentState
            }
        }

        if let pendingOperation {
            guard pendingOperation.contextVersion <= contextVersion,
                  planningThread?.operation == pendingOperation.operation else {
                throw SnapshotValidationError.inconsistentState
            }
        }

        if let reminder {
            switch reminder.kind {
            case .action:
                guard reminder.actionID == currentAction?.id else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .planning:
                guard reminder.actionID == nil else {
                    throw SnapshotValidationError.inconsistentState
                }
            }
        }

        return self
    }
}

enum SnapshotValidationError: LocalizedError {
    case unsupportedSchema
    case invalidGoal
    case invalidPlan
    case invalidAction
    case inconsistentState

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema:
            return "这个本地数据版本无法读取。"
        case .invalidGoal:
            return "目标缺少可靠规划所需的信息。"
        case .invalidPlan:
            return "计划结构不完整。"
        case .invalidAction:
            return "当前行动不够具体或大小不合适。"
        case .inconsistentState:
            return "本地状态彼此矛盾，Moly 已停止覆盖原文件。"
        }
    }
}

// MARK: - Planner contracts

struct GoalContractPayload: Codable, Equatable, Sendable {
    let intent: String
    let desiredOutcome: String
    let successCriteria: [String]
    let hardConstraints: [String]
    let why: String?
    let context: String?
}

struct MilestonePayload: Codable, Equatable, Sendable {
    let outcome: String
    let exitCriteria: String
}

struct PlanPayload: Codable, Equatable, Sendable {
    let milestones: [MilestonePayload]
}

struct ActionPayload: Codable, Equatable, Sendable {
    let instruction: String
    let evidenceRequirement: String
    let estimatedMinutes: Int
    let whyNow: String
    let references: [String]?
    let reminderSuggestion: String?
}

struct QuestionPayload: Codable, Equatable, Sendable {
    let prompt: String
    let options: [String]?
    let missingField: String?
}

struct BoundaryPayload: Codable, Equatable, Sendable {
    let title: String?
    let message: String
}

struct CompletionPayload: Codable, Equatable, Sendable {
    let summary: String
}

struct PlannerPayload: Codable, Equatable, Sendable {
    let question: QuestionPayload?
    let goal: GoalContractPayload?
    let plan: PlanPayload?
    let action: ActionPayload?
    let boundary: BoundaryPayload?
    let completion: CompletionPayload?
}

struct PlannerEnvelope: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let operation: PlanningOperation
    let decision: PlanningDecision
    let rationale: String
    let assumptions: [String]
    let missingInformation: [String]
    let changes: [String]
    let payload: PlannerPayload

    func validated(for expectedOperation: PlanningOperation) throws -> PlannerEnvelope {
        guard schemaVersion == 1 else {
            throw PlannerContractError.unsupportedSchema
        }
        guard operation == expectedOperation else {
            throw PlannerContractError.operationMismatch
        }
        guard !rationale.trimmed.isEmpty else {
            throw PlannerContractError.missingRationale
        }
        guard Self.allowedDecisions[operation, default: []].contains(decision) else {
            throw PlannerContractError.decisionNotAllowed
        }

        switch decision {
        case .askQuestion:
            guard let question = payload.question,
                  !question.prompt.trimmed.isEmpty else {
                throw PlannerContractError.invalidQuestion
            }
        case .proposePlan, .revisePlan:
            guard let goal = payload.goal,
                  !goal.intent.trimmed.isEmpty,
                  !goal.desiredOutcome.trimmed.isEmpty,
                  !goal.successCriteria.filter({ !$0.trimmed.isEmpty }).isEmpty,
                  let plan = payload.plan,
                  (2...5).contains(plan.milestones.count),
                  plan.milestones.allSatisfy({
                      !$0.outcome.trimmed.isEmpty && !$0.exitCriteria.trimmed.isEmpty
                  }) else {
                throw PlannerContractError.invalidPlan
            }
        case .proposeAction:
            guard let action = payload.action,
                  Self.isValidInstruction(action.instruction),
                  !action.evidenceRequirement.trimmed.isEmpty,
                  (5...15).contains(action.estimatedMinutes),
                  !action.whyNow.trimmed.isEmpty else {
                throw PlannerContractError.invalidAction
            }
        case .horizonComplete, .cannotPlan:
            guard let boundary = payload.boundary,
                  !boundary.message.trimmed.isEmpty else {
                throw PlannerContractError.invalidBoundary
            }
        case .goalCompleteCandidate:
            guard let completion = payload.completion,
                  !completion.summary.trimmed.isEmpty else {
                throw PlannerContractError.invalidBoundary
            }
        }

        return self
    }

    private static let allowedDecisions: [PlanningOperation: Set<PlanningDecision>] = [
        .clarifyGoal: [.askQuestion, .proposePlan, .cannotPlan],
        .createOrRevisePlan: [.askQuestion, .proposePlan, .revisePlan, .cannotPlan],
        .chooseNextAction: [
            .askQuestion,
            .proposeAction,
            .horizonComplete,
            .goalCompleteCandidate,
            .cannotPlan
        ],
        .handleFeedback: [.askQuestion, .proposeAction, .revisePlan, .cannotPlan],
        .assessCompletion: [
            .askQuestion,
            .horizonComplete,
            .goalCompleteCandidate,
            .cannotPlan
        ]
    ]

    private static func isValidInstruction(_ value: String) -> Bool {
        let instruction = value.trimmed
        guard !instruction.isEmpty,
              instruction.count <= 120,
              !instruction.contains("\n") else {
            return false
        }

        let forbiddenPrefixes = ["-", "*", "#", "1.", "1、", "第一步"]
        return !forbiddenPrefixes.contains(where: { instruction.hasPrefix($0) })
    }
}

enum PlannerContractError: LocalizedError {
    case unsupportedSchema
    case operationMismatch
    case missingRationale
    case decisionNotAllowed
    case invalidQuestion
    case invalidPlan
    case invalidAction
    case invalidBoundary

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema:
            return "规划响应版本不受支持。"
        case .operationMismatch:
            return "规划响应与当前请求不一致。"
        case .missingRationale:
            return "规划响应缺少简短理由。"
        case .decisionNotAllowed:
            return "规划器返回了当前流程不允许的决定。"
        case .invalidQuestion:
            return "规划问题不完整。"
        case .invalidPlan:
            return "规划器返回的阶段结构无效。"
        case .invalidAction:
            return "规划器返回的行动不够具体。"
        case .invalidBoundary:
            return "规划边界缺少说明。"
        }
    }
}

struct GoalClarificationContext: Codable, Equatable, Sendable {
    let intent: String
    let answers: [PlanningAnswer]
    let globalConstraints: [String]
}

struct PlanRevisionContext: Codable, Equatable, Sendable {
    let goal: Goal
    let currentPlan: PlanHorizon?
    let correction: String
    let answers: [PlanningAnswer]
    let globalConstraints: [String]
}

struct NextActionContext: Codable, Equatable, Sendable {
    let goal: Goal
    let plan: PlanHorizon
    let relevantEvidence: [Evidence]
    let recentActions: [PlannedAction]
    let answers: [PlanningAnswer]
    let globalConstraints: [String]
}

struct FeedbackContext: Codable, Equatable, Sendable {
    let goal: Goal
    let plan: PlanHorizon
    let action: PlannedAction
    let feedback: String
    let answers: [PlanningAnswer]
    let globalConstraints: [String]
}

struct CompletionContext: Codable, Equatable, Sendable {
    let goal: Goal
    let plan: PlanHorizon
    let evidence: [Evidence]
    let answers: [PlanningAnswer]
    let globalConstraints: [String]
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
