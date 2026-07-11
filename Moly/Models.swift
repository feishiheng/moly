import Foundation

enum ActionStatus: String, Codable, Equatable, Sendable {
    case ready
    case deferred
    case needsRevision
}

enum OpenSourceStage: String, Codable, Equatable, Sendable {
    case chooseIssue
    case readIssue
    case formulateQuestion
    case findSourceEntry

    static func inferred(from title: String) -> OpenSourceStage? {
        if title.hasPrefix("只选一个") { return .chooseIssue }
        if title.hasPrefix("只读完选中 issue") { return .readIssue }
        if title.hasPrefix("只留下一个真正不理解的问题") { return .formulateQuestion }
        if title.hasPrefix("只为上一个问题找到一个源码入口") { return .findSourceEntry }
        return nil
    }
}

enum EvidenceRules {
    static func firstWebURL(in text: String) -> URL? {
        let punctuation = CharacterSet(charactersIn: "，。；、,.);]}>\"")
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let candidate = String(token).trimmingCharacters(in: punctuation)
            if let url = URL(string: candidate),
               url.scheme == "https" || url.scheme == "http" {
                return url
            }
        }
        return nil
    }

    static func specificGitHubIssueURL(in text: String) -> URL? {
        guard let url = firstWebURL(in: text), isSpecificGitHubIssueURL(url) else {
            return nil
        }
        return url
    }

    static func isSpecificGitHubIssueURL(_ url: URL) -> Bool {
        let parts = url.pathComponents.filter { $0 != "/" }
        return url.host?.lowercased() == "github.com" &&
            parts.count >= 4 &&
            parts[2].lowercased() == "issues" &&
            Int(parts[3]) != nil
    }

    static func satisfies(_ note: String, for stage: OpenSourceStage?) -> Bool {
        guard !note.trimmed.isEmpty else { return false }
        guard stage == .chooseIssue else { return true }
        return specificGitHubIssueURL(in: note) != nil
    }
}

struct Goal: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var title: String
    var why: String
    let createdAt: Date
}

struct NextAction: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let goalID: UUID
    var title: String
    var instruction: String
    var completionCriteria: String
    var whyNow: String
    var estimatedMinutes: Int
    var resourceURL: URL?
    var resumeNote: String
    var status: ActionStatus
    var deferCount: Int
    var deferredUntil: Date?
    var stuckNote: String?
    let createdAt: Date
    var updatedAt: Date
    var openSourceStage: OpenSourceStage? = nil
}

struct FrozenIdea: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var text: String
    var note: String
    let createdAt: Date
}

struct CompletionReceipt: Codable, Equatable, Identifiable, Sendable {
    static let legacyMissingGoalID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    let id: UUID
    let actionID: UUID
    let goalID: UUID
    let title: String
    let outcomeNote: String
    let resourceURL: URL?
    let resumeNote: String
    let completedAt: Date
    let openSourceStage: OpenSourceStage?
}

enum SuggestionOrigin: String, Codable, Equatable, Sendable {
    case newGoal
    case nextAction
    case revision
    case legacyUnknown
}

struct ActionSuggestion: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let goalID: UUID
    let replacesActionID: UUID?
    var origin: SuggestionOrigin
    var title: String
    var instruction: String
    var completionCriteria: String
    var whyNow: String
    var estimatedMinutes: Int
    var resourceURL: URL?
    var resumeNote: String
    var openSourceStage: OpenSourceStage? = nil
}

struct Preferences: Codable, Equatable, Sendable {
    var remindersEnabled = false
    var dailyReminderMinute = 22 * 60 + 30
}

struct AppSnapshot: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion = currentSchemaVersion
    var activeGoal: Goal? = nil
    var currentAction: NextAction? = nil
    var pendingSuggestion: ActionSuggestion? = nil
    var frozenIdeas: [FrozenIdea] = []
    var receipts: [CompletionReceipt] = []
    var preferences = Preferences()

    static func demo(now: Date = Date()) -> AppSnapshot {
        let goalID = UUID()
        let actionID = UUID()

        return AppSnapshot(
            activeGoal: Goal(
                id: goalID,
                title: "为 rustc_codegen_gcc 做出第一份可审阅贡献",
                why: "用一条真实、很小的开源进展，开始积累远程工作的可信履历。",
                createdAt: now
            ),
            currentAction: NextAction(
                id: actionID,
                goalID: goalID,
                title: "只选一个让你有一点好奇的 issue",
                instruction: "打开 Issues 页面，只读标题。看到一个愿意继续看的，就停下来。",
                completionCriteria: "保存一个 issue 链接，并写下一句为什么选它。",
                whyNow: "这一步不要求看懂源码，也不要求准备纸笔；只为下一次回来留下入口。",
                estimatedMinutes: 5,
                resourceURL: URL(string: "https://github.com/rust-lang/rustc_codegen_gcc/issues"),
                resumeNote: "下次从选中的 issue 描述第一段开始。",
                status: .ready,
                deferCount: 0,
                deferredUntil: nil,
                stuckNote: nil,
                createdAt: now,
                updatedAt: now,
                openSourceStage: .chooseIssue
            )
        )
    }

    mutating func migrateToCurrentSchema() throws {
        guard (1...Self.currentSchemaVersion).contains(schemaVersion) else {
            throw SnapshotValidationError.unsupportedSchema
        }

        guard schemaVersion < 2 else { return }

        if var action = currentAction, action.openSourceStage == nil {
            action.openSourceStage = OpenSourceStage.inferred(from: action.title)
            currentAction = action
        }

        let fallbackGoalID = activeGoal?.id
        receipts = receipts.map { receipt in
            let inferredStage = OpenSourceStage.inferred(from: receipt.title)
            let recoveredStage: OpenSourceStage?
            if let existingStage = receipt.openSourceStage {
                recoveredStage = existingStage
            } else if inferredStage == .chooseIssue {
                let linkedIssue = EvidenceRules.specificGitHubIssueURL(in: receipt.outcomeNote)
                    ?? receipt.resourceURL.flatMap {
                        EvidenceRules.isSpecificGitHubIssueURL($0) ? $0 : nil
                    }
                recoveredStage = linkedIssue == nil ? nil : .chooseIssue
            } else if let inferredStage,
                      !receipt.outcomeNote.hasPrefix("旧版本完成记录："),
                      EvidenceRules.satisfies(receipt.outcomeNote, for: inferredStage) {
                recoveredStage = inferredStage
            } else {
                recoveredStage = nil
            }

            return CompletionReceipt(
                id: receipt.id,
                actionID: receipt.actionID,
                goalID: receipt.goalID == CompletionReceipt.legacyMissingGoalID
                    ? (fallbackGoalID ?? receipt.goalID)
                    : receipt.goalID,
                title: receipt.title,
                outcomeNote: receipt.outcomeNote,
                resourceURL: receipt.resourceURL,
                resumeNote: receipt.resumeNote,
                completedAt: receipt.completedAt,
                openSourceStage: recoveredStage
            )
        }

        if var suggestion = pendingSuggestion {
            if suggestion.origin == .legacyUnknown {
                if suggestion.replacesActionID != nil {
                    suggestion.origin = .revision
                } else {
                    // Schema 1 cannot distinguish a new-goal suggestion from a
                    // suggestion prepared after freezing the first action. Keep
                    // the active goal rather than risk deleting the user's main line.
                    suggestion.origin = .nextAction
                }
            }
            if suggestion.openSourceStage == nil {
                suggestion.openSourceStage = OpenSourceStage.inferred(from: suggestion.title)
            }
            pendingSuggestion = suggestion
        }

        schemaVersion = 2
    }

    mutating func normalize(now: Date) {
        guard var action = currentAction else { return }
        if action.status == .deferred,
           let deferredUntil = action.deferredUntil,
           deferredUntil <= now {
            action.status = .ready
            action.deferredUntil = nil
            action.updatedAt = now
            currentAction = action
        }
    }

    func validated() throws -> AppSnapshot {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw SnapshotValidationError.unsupportedSchema
        }

        if let action = currentAction {
            guard let goal = activeGoal, action.goalID == goal.id else {
                throw SnapshotValidationError.actionDoesNotBelongToActiveGoal
            }
            guard !action.title.trimmed.isEmpty,
                  !action.instruction.trimmed.isEmpty,
                  !action.completionCriteria.trimmed.isEmpty,
                  (1...30).contains(action.estimatedMinutes) else {
                throw SnapshotValidationError.invalidAction
            }

            switch action.status {
            case .ready:
                guard action.deferredUntil == nil,
                      pendingSuggestion?.origin != .revision else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .deferred:
                guard action.deferredUntil != nil,
                      pendingSuggestion == nil else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .needsRevision:
                guard let suggestion = pendingSuggestion,
                      suggestion.origin == .revision,
                      suggestion.replacesActionID == action.id else {
                    throw SnapshotValidationError.inconsistentState
                }
            }
        }

        if let suggestion = pendingSuggestion {
            guard let goal = activeGoal, suggestion.goalID == goal.id else {
                throw SnapshotValidationError.suggestionDoesNotBelongToActiveGoal
            }
            guard !suggestion.title.trimmed.isEmpty,
                  !suggestion.instruction.trimmed.isEmpty,
                  !suggestion.completionCriteria.trimmed.isEmpty,
                  (1...30).contains(suggestion.estimatedMinutes) else {
                throw SnapshotValidationError.invalidSuggestion
            }

            switch suggestion.origin {
            case .newGoal, .nextAction:
                guard suggestion.replacesActionID == nil,
                      currentAction == nil else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .revision:
                guard let action = currentAction,
                      action.id == suggestion.replacesActionID,
                      action.status == .needsRevision else {
                    throw SnapshotValidationError.inconsistentState
                }
            case .legacyUnknown:
                throw SnapshotValidationError.inconsistentState
            }
        }

        return self
    }
}

extension CompletionReceipt {
    private enum CodingKeys: String, CodingKey {
        case id
        case actionID
        case goalID
        case title
        case outcomeNote
        case resourceURL
        case resumeNote
        case completedAt
        case openSourceStage
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decodedTitle = try values.decode(String.self, forKey: .title)

        id = try values.decode(UUID.self, forKey: .id)
        actionID = try values.decode(UUID.self, forKey: .actionID)
        goalID = try values.decodeIfPresent(UUID.self, forKey: .goalID)
            ?? Self.legacyMissingGoalID
        title = decodedTitle
        outcomeNote = try values.decodeIfPresent(String.self, forKey: .outcomeNote)
            ?? "旧版本完成记录：\(decodedTitle)"
        resourceURL = try values.decodeIfPresent(URL.self, forKey: .resourceURL)
        resumeNote = try values.decodeIfPresent(String.self, forKey: .resumeNote) ?? ""
        completedAt = try values.decode(Date.self, forKey: .completedAt)
        openSourceStage = try values.decodeIfPresent(OpenSourceStage.self, forKey: .openSourceStage)
    }
}

extension ActionSuggestion {
    private enum CodingKeys: String, CodingKey {
        case id
        case goalID
        case replacesActionID
        case origin
        case title
        case instruction
        case completionCriteria
        case whyNow
        case estimatedMinutes
        case resourceURL
        case resumeNote
        case openSourceStage
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let replacement = try values.decodeIfPresent(UUID.self, forKey: .replacesActionID)

        id = try values.decode(UUID.self, forKey: .id)
        goalID = try values.decode(UUID.self, forKey: .goalID)
        replacesActionID = replacement
        origin = try values.decodeIfPresent(SuggestionOrigin.self, forKey: .origin)
            ?? .legacyUnknown
        title = try values.decode(String.self, forKey: .title)
        instruction = try values.decode(String.self, forKey: .instruction)
        completionCriteria = try values.decode(String.self, forKey: .completionCriteria)
        whyNow = try values.decode(String.self, forKey: .whyNow)
        estimatedMinutes = try values.decode(Int.self, forKey: .estimatedMinutes)
        resourceURL = try values.decodeIfPresent(URL.self, forKey: .resourceURL)
        resumeNote = try values.decodeIfPresent(String.self, forKey: .resumeNote) ?? ""
        openSourceStage = try values.decodeIfPresent(OpenSourceStage.self, forKey: .openSourceStage)
    }
}

extension AppSnapshot {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case activeGoal
        case currentAction
        case pendingSuggestion
        case frozenIdeas
        case receipts
        case preferences
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        activeGoal = try values.decodeIfPresent(Goal.self, forKey: .activeGoal)
        currentAction = try values.decodeIfPresent(NextAction.self, forKey: .currentAction)
        pendingSuggestion = try values.decodeIfPresent(ActionSuggestion.self, forKey: .pendingSuggestion)
        frozenIdeas = try values.decodeIfPresent([FrozenIdea].self, forKey: .frozenIdeas) ?? []
        receipts = try values.decodeIfPresent([CompletionReceipt].self, forKey: .receipts) ?? []
        preferences = try values.decodeIfPresent(Preferences.self, forKey: .preferences) ?? Preferences()
    }
}

enum SnapshotValidationError: LocalizedError {
    case unsupportedSchema
    case actionDoesNotBelongToActiveGoal
    case suggestionDoesNotBelongToActiveGoal
    case invalidAction
    case invalidSuggestion
    case inconsistentState

    var errorDescription: String? {
        switch self {
        case .unsupportedSchema:
            return "这个本地数据版本暂时无法读取。"
        case .actionDoesNotBelongToActiveGoal:
            return "当前行动不属于活跃目标。"
        case .suggestionDoesNotBelongToActiveGoal:
            return "行动建议不属于活跃目标。"
        case .invalidAction:
            return "当前行动缺少可以执行或检验的信息。"
        case .invalidSuggestion:
            return "行动建议还不够具体。"
        case .inconsistentState:
            return "本地行动状态彼此矛盾，Moly 已停止覆盖原文件。"
        }
    }
}

enum AdjustmentReason: String, Codable, CaseIterable, Sendable {
    case tooLarge
    case missingCondition
    case wrongTime
    case unclear
    case custom

    var label: String {
        switch self {
        case .tooLarge: return "行动太大"
        case .missingCondition: return "缺少条件"
        case .wrongTime: return "时机不对"
        case .unclear: return "不知道下一步"
        case .custom: return "其他"
        }
    }
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
