import Combine
import Foundation
import UserNotifications

protocol SnapshotRepository: Sendable {
    func load() async throws -> AppSnapshot?
    func save(_ snapshot: AppSnapshot) async throws
    func delete() async throws
}

actor JSONSnapshotRepository: SnapshotRepository {
    private let fileURL: URL
    private let legacyFileURL: URL?

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            legacyFileURL = nil
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            let directory = base.appendingPathComponent("Moly", isDirectory: true)
            self.fileURL = directory.appendingPathComponent("moly-state-v3.json")
            legacyFileURL = directory.appendingPathComponent("moly-state-v1.json")
        }
    }

    func load() async throws -> AppSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            if let legacyFileURL,
               FileManager.default.fileExists(atPath: legacyFileURL.path) {
                try FileManager.default.removeItem(at: legacyFileURL)
            }
            return nil
        }

        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppSnapshot.self, from: data)
    }

    func save(_ snapshot: AppSnapshot) async throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    func delete() async throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }
}

protocol ReminderScheduling: Sendable {
    func requestAuthorization() async -> Bool
    func reconcile(snapshot: AppSnapshot, now: Date) async
    func authorizationStatus() async -> UNAuthorizationStatus
}

struct LocalReminderScheduler: ReminderScheduling {
    private let center = UNUserNotificationCenter.current()
    private let identifiers = ["moly.action-reminder", "moly.planning-reminder"]

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func reconcile(snapshot: AppSnapshot, now: Date) async {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        guard let reminder = snapshot.reminder, reminder.fireDate > now else { return }

        let content = UNMutableNotificationContent()
        content.title = "Moly"
        content.body = reminder.kind == .action
            ? "你留了一件事，可以回来继续。"
            : "可以回来规划下一步了。"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: reminder.kind == .action
                ? "moly.action-reminder"
                : "moly.planning-reminder",
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, reminder.fireDate.timeIntervalSince(now)),
                repeats: false
            )
        )
        try? await center.add(request)
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var snapshot: AppSnapshot
    @Published private(set) var isLoaded = false
    @Published private(set) var persistenceBlocked = false
    @Published private(set) var isSaving = false
    @Published private(set) var isPlanning = false
    @Published private(set) var isConnectingKey = false
    @Published private(set) var hasAPIKey = false
    @Published private(set) var notificationStatus: UNAuthorizationStatus = .notDetermined
    @Published var notice: String?
    @Published var errorMessage: String?
    /// 为 true 时错误弹窗附带“重新连接 DeepSeek”动作（Key 已被判失效）。
    @Published var errorOffersKeyReconfiguration = false

    private let repository: any SnapshotRepository
    private let reminders: any ReminderScheduling
    private let keyStore: any APIKeyStoring
    private let keyValidator: any APIKeyValidating
    private let planner: any AIPlanner
    private let now: () -> Date
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    private var isLoading = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    /// 进行中的规划请求句柄，供等待页显式取消。
    private var planningTask: Task<Void, Never>?
    private var noticeDismissTask: Task<Void, Never>?

    convenience init() {
        let keyStore = KeychainAPIKeyStore()
        let client = DeepSeekClient()
        self.init(
            initialSnapshot: .empty,
            repository: JSONSnapshotRepository(),
            reminders: LocalReminderScheduler(),
            keyStore: keyStore,
            keyValidator: client,
            planner: DeepSeekPlanner(keyStore: keyStore, client: client)
        )
    }

    init(
        initialSnapshot: AppSnapshot,
        repository: any SnapshotRepository,
        reminders: any ReminderScheduling,
        keyStore: any APIKeyStoring,
        keyValidator: any APIKeyValidating,
        planner: any AIPlanner,
        now: @escaping () -> Date = Date.init
    ) {
        snapshot = initialSnapshot
        self.repository = repository
        self.reminders = reminders
        self.keyStore = keyStore
        self.keyValidator = keyValidator
        self.planner = planner
        self.now = now
    }

    var activeGoal: Goal? { snapshot.activeGoal }
    var plan: PlanHorizon? { snapshot.plan }
    var currentAction: PlannedAction? { snapshot.currentAction }
    var pendingQuestion: PlanningQuestion? { snapshot.pendingQuestion }
    var pendingPlanProposal: PlanProposal? { snapshot.pendingPlanProposal }
    var latestEvidence: Evidence? { snapshot.evidence.last }
    var hasOfflineData: Bool {
        snapshot.activeGoal != nil ||
            !snapshot.archivedGoals.isEmpty ||
            !snapshot.inboxIdeas.isEmpty
    }

    var planningStatusText: String {
        switch snapshot.planningThread?.operation {
        case .clarifyGoal:
            return "正在理解目标"
        case .createOrRevisePlan:
            return "正在修订方向"
        case .chooseNextAction:
            return "正在选择下一步"
        case .handleFeedback:
            return "正在处理反馈"
        case .assessCompletion:
            return "正在核对完成条件"
        case nil:
            return "正在规划"
        }
    }

    func load() async {
        guard !isLoaded else { return }
        if isLoading {
            await withCheckedContinuation { continuation in
                loadWaiters.append(continuation)
            }
            return
        }

        isLoading = true
        defer { finishLoading() }

        do {
            var saved = try await repository.load() ?? .empty
            saved.normalize(now: now())
            snapshot = try saved.validated()
            try await repository.save(snapshot)
            hasAPIKey = try await keyStore.read() != nil
            notificationStatus = await reminders.authorizationStatus()
            await reminders.reconcile(snapshot: snapshot, now: now())
        } catch {
            persistenceBlocked = true
            errorMessage = "本地状态无法读取。原文件已保留，Moly 不会覆盖它。"
        }
    }

    func refreshForForeground() async {
        guard isLoaded else {
            await load()
            return
        }
        notificationStatus = await reminders.authorizationStatus()
        await commit { candidate in
            candidate.normalize(now: self.now())
        }
    }

    // MARK: - API Key

    func connectAPIKey(_ key: String) async {
        let cleanKey = key.trimmed
        guard !cleanKey.isEmpty, !isConnectingKey else { return }
        isConnectingKey = true
        defer { isConnectingKey = false }

        do {
            try await keyValidator.validateAPIKey(cleanKey)
            try await keyStore.save(cleanKey)
            hasAPIKey = true
            showNotice("DeepSeek 已连接。")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAPIKey() async {
        do {
            try await keyStore.delete()
            hasAPIKey = false
            showNotice("API Key 已从这台设备删除。")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Goal and planning

    func beginGoal(_ intent: String) async {
        let cleanIntent = intent.trimmed
        guard !cleanIntent.isEmpty else { return }
        if var draft = snapshot.activeGoal, draft.status == .draft {
            guard requireAPIKey() else { return }
            draft.intent = cleanIntent
            draft.updatedAt = now()
            let thread = PlanningThread(
                id: UUID(),
                operation: .clarifyGoal,
                seed: cleanIntent,
                sourceActionID: nil,
                answers: [],
                createdAt: now()
            )
            let saved = await commit { candidate in
                candidate.activeGoal = draft
                candidate.planningThread = thread
                candidate.pendingQuestion = nil
                candidate.pendingPlanProposal = nil
                candidate.pendingOperation = nil
                candidate.boundary = nil
            }
            if saved { await runPlanning() }
            return
        }
        await submitIntent(cleanIntent)
    }

    func submitIntent(_ intent: String) async {
        let cleanIntent = intent.trimmed
        guard !cleanIntent.isEmpty, requireAPIKey() else { return }
        let date = now()
        let goal = Goal(
            id: UUID(),
            intent: cleanIntent,
            desiredOutcome: "",
            successCriteria: [],
            hardConstraints: [],
            why: "",
            context: "",
            status: .draft,
            createdAt: date,
            updatedAt: date
        )
        let thread = PlanningThread(
            id: UUID(),
            operation: .clarifyGoal,
            seed: cleanIntent,
            sourceActionID: nil,
            answers: [],
            createdAt: date
        )

        let saved = await commit { candidate in
            guard candidate.activeGoal == nil else {
                throw StoreError.activeGoalAlreadyExists
            }
            candidate.activeGoal = goal
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
            candidate.pendingPlanProposal = nil
            candidate.boundary = nil
            candidate.quietMessage = nil
        }
        if saved { await runPlanning() }
    }

    func answerQuestion(_ answer: String) async {
        let cleanAnswer = answer.trimmed
        guard !cleanAnswer.isEmpty,
              let question = snapshot.pendingQuestion,
              var thread = snapshot.planningThread,
              question.threadID == thread.id,
              requireAPIKey() else { return }

        thread.answers.append(
            PlanningAnswer(question: question.prompt, answer: cleanAnswer)
        )
        let saved = await commit { candidate in
            guard candidate.pendingQuestion?.id == question.id else {
                throw StoreError.staleContext
            }
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
        }
        if saved { await runPlanning() }
    }

    func confirmPlan() async {
        guard let proposal = snapshot.pendingPlanProposal,
              let existingGoal = snapshot.activeGoal,
              requireAPIKey() else { return }
        let date = now()
        let nextVersion = (snapshot.plan?.version ?? 0) + 1
        let plan = PlanHorizon(
            id: UUID(),
            goalID: existingGoal.id,
            version: nextVersion,
            milestones: proposal.milestones,
            rationale: proposal.rationale,
            assumptions: proposal.assumptions,
            changes: proposal.changes,
            createdAt: date
        )
        var goal = proposal.goal
        goal.status = .active
        goal.updatedAt = date
        let thread = PlanningThread(
            id: UUID(),
            operation: .chooseNextAction,
            seed: "",
            sourceActionID: nil,
            answers: [],
            createdAt: date
        )

        let saved = await commit { candidate in
            guard candidate.pendingPlanProposal?.id == proposal.id else {
                throw StoreError.staleContext
            }
            if let oldPlan = candidate.plan {
                candidate.planHistory.append(oldPlan)
            }
            candidate.activeGoal = goal
            candidate.plan = plan
            candidate.pendingPlanProposal = nil
            candidate.planningThread = thread
            candidate.boundary = nil
        }
        if saved { await runPlanning() }
    }

    @discardableResult
    func requestPlanRevision(_ correction: String) async -> Bool {
        let cleanCorrection = correction.trimmed
        guard !cleanCorrection.isEmpty,
              snapshot.activeGoal != nil,
              requireAPIKey() else { return false }
        let thread = PlanningThread(
            id: UUID(),
            operation: .createOrRevisePlan,
            seed: cleanCorrection,
            sourceActionID: snapshot.currentAction?.id,
            answers: [],
            createdAt: now()
        )
        let saved = await commit { candidate in
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
            candidate.pendingPlanProposal = nil
            candidate.boundary = nil
        }
        if saved { await runPlanning() }
        return saved
    }

    func planNextAction() async {
        guard snapshot.activeGoal?.status == .active,
              snapshot.plan != nil,
              snapshot.currentAction == nil,
              requireAPIKey() else { return }
        let thread = PlanningThread(
            id: UUID(),
            operation: .chooseNextAction,
            seed: "",
            sourceActionID: nil,
            answers: [],
            createdAt: now()
        )
        let saved = await commit { candidate in
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
            candidate.boundary = nil
            candidate.quietMessage = nil
        }
        if saved { await runPlanning() }
    }

    func assessGoalCompletion() async {
        guard snapshot.activeGoal?.status == .active,
              snapshot.plan != nil,
              requireAPIKey() else { return }
        let thread = PlanningThread(
            id: UUID(),
            operation: .assessCompletion,
            seed: "",
            sourceActionID: nil,
            answers: [],
            createdAt: now()
        )
        let saved = await commit { candidate in
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
            candidate.boundary = nil
        }
        if saved { await runPlanning() }
    }

    func retryPendingPlanning() async {
        guard snapshot.pendingOperation != nil,
              snapshot.planningThread != nil,
              requireAPIKey() else { return }
        await runPlanning(replacingPendingOperation: true)
    }

    func abandonPendingPlanning() async {
        guard let thread = snapshot.planningThread else { return }
        await commit(notice: "这次规划已取消，已有内容仍保留。") { candidate in
            candidate.pendingOperation = nil
            candidate.pendingQuestion = nil
            candidate.planningThread = nil

            switch thread.operation {
            case .clarifyGoal:
                break
            case .handleFeedback:
                if let sourceID = thread.sourceActionID,
                   let index = candidate.actionHistory.lastIndex(where: { $0.id == sourceID }) {
                    var source = candidate.actionHistory.remove(at: index)
                    source.status = .ready
                    source.blockedReason = nil
                    source.updatedAt = self.now()
                    candidate.currentAction = source
                }
            case .createOrRevisePlan, .chooseNextAction, .assessCompletion:
                break
            }
        }
    }

    func resetDraftToInput() async {
        await commit { candidate in
            guard candidate.activeGoal?.status == .draft else { return }
            candidate.planningThread = nil
            candidate.pendingQuestion = nil
            candidate.pendingPlanProposal = nil
            candidate.pendingOperation = nil
            candidate.boundary = nil
        }
    }

    // MARK: - Action feedback

    @discardableResult
    func recordResult(summary: String, references: [String]) async -> Bool {
        let cleanSummary = summary.trimmed
        let cleanReferences = references.map(\.trimmed).filter { !$0.isEmpty }
        guard !cleanSummary.isEmpty, let action = snapshot.currentAction else { return false }
        let date = now()

        return await commit(notice: "结果已记录。") { candidate in
            guard var completed = candidate.currentAction,
                  completed.id == action.id else {
                throw StoreError.staleContext
            }
            completed.status = .completed
            completed.updatedAt = date
            candidate.actionHistory.append(completed)
            candidate.evidence.append(
                Evidence(
                    id: UUID(),
                    actionID: completed.id,
                    goalID: completed.goalID,
                    summary: cleanSummary,
                    references: cleanReferences,
                    createdAt: date,
                    correctionOf: nil,
                    consumedAt: nil
                )
            )
            candidate.currentAction = nil
            candidate.reminder = nil
            candidate.quietMessage = "结果已经留下。"
            candidate.boundary = nil
        }
    }

    @discardableResult
    func deferCurrentAction(until: Date) async -> Bool {
        guard let action = snapshot.currentAction,
              action.status == .ready,
              until > now() else { return false }
        guard action.deferCount == 0 else {
            showNotice("这一步已经延期过一次，请补充新的时间或规划信息。")
            return false
        }

        let allowed = await reminders.requestAuthorization()
        notificationStatus = await reminders.authorizationStatus()
        return await commit(notice: allowed ? "已安排一次提醒。" : "已放到稍后；通知未开启。") { candidate in
            guard var deferred = candidate.currentAction,
                  deferred.id == action.id else {
                throw StoreError.staleContext
            }
            deferred.status = .deferred
            deferred.deferCount += 1
            deferred.deferredUntil = until
            deferred.updatedAt = self.now()
            candidate.currentAction = deferred
            candidate.reminder = allowed
                ? Reminder(id: UUID(), kind: .action, actionID: deferred.id, fireDate: until)
                : nil
        }
    }

    @discardableResult
    func pauseCurrentAction(resumeNote: String, remindAt: Date?) async -> Bool {
        let cleanNote = resumeNote.trimmed
        guard !cleanNote.isEmpty, let action = snapshot.currentAction else { return false }
        let allowed: Bool
        if let remindAt, remindAt > now() {
            allowed = await reminders.requestAuthorization()
        } else {
            allowed = false
        }
        notificationStatus = await reminders.authorizationStatus()

        return await commit(notice: "恢复位置已保存。") { candidate in
            guard var paused = candidate.currentAction,
                  paused.id == action.id else {
                throw StoreError.staleContext
            }
            paused.status = .paused
            paused.resumeNote = cleanNote
            paused.deferredUntil = nil
            paused.updatedAt = self.now()
            candidate.currentAction = paused
            if allowed, let remindAt {
                candidate.reminder = Reminder(
                    id: UUID(),
                    kind: .action,
                    actionID: paused.id,
                    fireDate: remindAt
                )
            } else {
                candidate.reminder = nil
            }
        }
    }

    func resumeCurrentAction() async {
        await commit { candidate in
            guard var action = candidate.currentAction else { return }
            action.status = .ready
            action.deferredUntil = nil
            action.updatedAt = self.now()
            candidate.currentAction = action
            candidate.reminder = nil
        }
    }

    @discardableResult
    func submitStuck(_ reason: String) async -> Bool {
        await submitActionFeedback(reason, prefix: "卡点")
    }

    @discardableResult
    func reviseRepeatedDeferral(_ context: String) async -> Bool {
        await submitActionFeedback(context, prefix: "再次延期")
    }

    @discardableResult
    private func submitActionFeedback(_ value: String, prefix: String) async -> Bool {
        let cleanValue = value.trimmed
        guard !cleanValue.isEmpty,
              let action = snapshot.currentAction,
              requireAPIKey() else { return false }
        let feedback = "\(prefix)：\(cleanValue)"
        let thread = PlanningThread(
            id: UUID(),
            operation: .handleFeedback,
            seed: feedback,
            sourceActionID: action.id,
            answers: [],
            createdAt: now()
        )

        let saved = await commit { candidate in
            guard var blocked = candidate.currentAction,
                  blocked.id == action.id else {
                throw StoreError.staleContext
            }
            blocked.status = .blocked
            blocked.blockedReason = cleanValue
            blocked.deferredUntil = nil
            blocked.updatedAt = self.now()
            candidate.actionHistory.append(blocked)
            candidate.currentAction = nil
            candidate.reminder = nil
            candidate.planningThread = thread
            candidate.pendingQuestion = nil
            candidate.boundary = nil
        }
        if saved { await runPlanning() }
        return saved
    }

    @discardableResult
    func updateCurrentAction(
        instruction: String,
        evidenceRequirement: String,
        estimatedMinutes: Int
    ) async -> Bool {
        let cleanInstruction = instruction.trimmed
        let cleanEvidence = evidenceRequirement.trimmed
        guard !cleanInstruction.isEmpty,
              !cleanEvidence.isEmpty,
              (5...15).contains(estimatedMinutes) else { return false }

        return await commit(notice: "行动已更新。") { candidate in
            guard var action = candidate.currentAction else { return }
            action.instruction = cleanInstruction
            action.evidenceRequirement = cleanEvidence
            action.estimatedMinutes = estimatedMinutes
            action.updatedAt = self.now()
            candidate.currentAction = action
        }
    }

    // MARK: - Evidence correction

    /// 未被规划器消费的证据可以直接修改；一旦消费只能追加纠正。
    @discardableResult
    func editPendingEvidence(id: UUID, summary: String, references: [String]) async -> Bool {
        let cleanSummary = summary.trimmed
        let cleanReferences = references.map(\.trimmed).filter { !$0.isEmpty }
        guard !cleanSummary.isEmpty,
              snapshot.evidence.contains(where: { $0.id == id && $0.consumedAt == nil }) else {
            return false
        }
        return await commit(notice: "记录已更新。") { candidate in
            guard let index = candidate.evidence.firstIndex(where: {
                $0.id == id && $0.consumedAt == nil
            }) else {
                throw StoreError.staleContext
            }
            candidate.evidence[index].summary = cleanSummary
            candidate.evidence[index].references = cleanReferences
        }
    }

    /// 已消费的证据保持原样，追加一条指向原记录的纠正。
    @discardableResult
    func correctEvidence(id: UUID, summary: String, references: [String]) async -> Bool {
        let cleanSummary = summary.trimmed
        let cleanReferences = references.map(\.trimmed).filter { !$0.isEmpty }
        guard !cleanSummary.isEmpty,
              let original = snapshot.evidence.first(where: { $0.id == id }) else {
            return false
        }
        return await commit(notice: "纠正已追加。") { candidate in
            candidate.evidence.append(
                Evidence(
                    id: UUID(),
                    actionID: original.actionID,
                    goalID: original.goalID,
                    summary: cleanSummary,
                    references: cleanReferences,
                    createdAt: self.now(),
                    correctionOf: original.id,
                    consumedAt: nil
                )
            )
        }
    }

    // MARK: - Ideas and goals

    @discardableResult
    func captureIdea(_ text: String) async -> Bool {
        let cleanText = text.trimmed
        // 本地状态未加载完成前不落盘，避免用空快照覆盖已有数据。
        guard isLoaded, !cleanText.isEmpty else { return false }
        return await commit(notice: "想法已保存。") { candidate in
            candidate.inboxIdeas.insert(
                InboxIdea(id: UUID(), text: cleanText, createdAt: self.now()),
                at: 0
            )
        }
    }

    func saveDraftAsIdea() async {
        guard let goal = snapshot.activeGoal, goal.status == .draft else { return }
        await commit(notice: "已保存到想法箱。") { candidate in
            candidate.inboxIdeas.insert(
                InboxIdea(id: UUID(), text: goal.intent, createdAt: self.now()),
                at: 0
            )
            self.clearActiveWorkflow(&candidate)
        }
    }

    func deleteIdea(_ id: UUID) async {
        await commit { candidate in
            candidate.inboxIdeas.removeAll(where: { $0.id == id })
        }
    }

    func startIdea(_ id: UUID) async {
        guard let idea = snapshot.inboxIdeas.first(where: { $0.id == id }),
              requireAPIKey() else { return }
        let date = now()
        let goal = Goal(
            id: UUID(),
            intent: idea.text,
            desiredOutcome: "",
            successCriteria: [],
            hardConstraints: [],
            why: "",
            context: "",
            status: .draft,
            createdAt: date,
            updatedAt: date
        )
        let thread = PlanningThread(
            id: UUID(),
            operation: .clarifyGoal,
            seed: idea.text,
            sourceActionID: nil,
            answers: [],
            createdAt: date
        )

        let saved = await commit { candidate in
            if candidate.activeGoal != nil {
                self.archiveActiveWorkflow(&candidate, status: .paused, at: date)
            }
            candidate.inboxIdeas.removeAll(where: { $0.id == id })
            candidate.activeGoal = goal
            candidate.planningThread = thread
            candidate.boundary = nil
            candidate.quietMessage = nil
        }
        if saved { await runPlanning() }
    }

    func pauseActiveGoal() async {
        guard snapshot.activeGoal != nil else { return }
        await commit(notice: "目标已暂停。") { candidate in
            self.archiveActiveWorkflow(&candidate, status: .paused, at: self.now())
        }
    }

    func resumeArchivedGoal(_ id: UUID) async {
        guard let archive = snapshot.archivedGoals.first(where: { $0.id == id }),
              archive.goal.status == .paused else { return }
        await commit(notice: "目标已恢复。") { candidate in
            if candidate.activeGoal != nil {
                self.archiveActiveWorkflow(&candidate, status: .paused, at: self.now())
            }
            guard let index = candidate.archivedGoals.firstIndex(where: { $0.id == id }) else {
                throw StoreError.staleContext
            }
            var restored = candidate.archivedGoals.remove(at: index)
            restored.goal.status = .active
            restored.goal.updatedAt = self.now()
            candidate.activeGoal = restored.goal
            candidate.plan = restored.plan
            candidate.planHistory = restored.planHistory
            candidate.actionHistory = restored.actions
            candidate.evidence = restored.evidence
            candidate.revisions = restored.revisions
            candidate.currentAction = restored.actions.last(where: {
                $0.status == .ready || $0.status == .deferred || $0.status == .paused
            })
            if let currentID = candidate.currentAction?.id {
                candidate.actionHistory.removeAll(where: { $0.id == currentID })
            }
            candidate.quietMessage = candidate.currentAction == nil ? "目标已恢复。" : nil
        }
    }

    func confirmGoalCompletion() async {
        guard snapshot.boundary?.kind == .goalCompleteCandidate else { return }
        await commit(notice: "目标已完成。") { candidate in
            self.archiveActiveWorkflow(&candidate, status: .completed, at: self.now())
        }
    }

    func dismissBoundary() async {
        await commit { candidate in
            candidate.boundary = nil
        }
    }

    // MARK: - Reminders and preferences

    func schedulePlanningReminder(at date: Date) async {
        guard date > now(), snapshot.currentAction == nil else { return }
        let allowed = await reminders.requestAuthorization()
        notificationStatus = await reminders.authorizationStatus()
        await commit(notice: allowed ? "已安排一次规划提醒。" : "通知未开启。") { candidate in
            candidate.reminder = allowed
                ? Reminder(id: UUID(), kind: .planning, actionID: nil, fireDate: date)
                : nil
        }
    }

    /// 设置页显式请求通知权限；结果如何都不影响规划与数据访问。
    func requestNotificationPermission() async {
        _ = await reminders.requestAuthorization()
        notificationStatus = await reminders.authorizationStatus()
    }

    func updateGlobalConstraints(_ constraints: [String]) async {
        let clean = constraints.map(\.trimmed).filter { !$0.isEmpty }
        await commit(notice: "规划约束已保存。") { candidate in
            candidate.preferences.globalConstraints = clean
        }
    }

    // MARK: - Export, restore, and deletion

    func exportJSONData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snapshot)
    }

    func exportActiveGoalMarkdown() throws -> String {
        guard let goal = snapshot.activeGoal else { throw StoreError.noActiveGoal }
        var lines = [
            "# \(goal.displayTitle)",
            "",
            "## 目标",
            goal.desiredOutcome,
            "",
            "## 成功标准"
        ]
        lines.append(contentsOf: goal.successCriteria.map { "- \($0)" })
        if !goal.hardConstraints.isEmpty {
            lines.append(contentsOf: ["", "## 硬约束"])
            lines.append(contentsOf: goal.hardConstraints.map { "- \($0)" })
        }
        if let plan = snapshot.plan {
            lines.append(contentsOf: ["", "## 当前计划"])
            lines.append(contentsOf: plan.milestones.map { milestone in
                "- \(milestone.outcome)：\(milestone.exitCriteria)"
            })
        }
        if !snapshot.evidence.isEmpty {
            lines.append(contentsOf: ["", "## 已记录结果"])
            lines.append(contentsOf: snapshot.evidence.map { "- \($0.summary)" })
        }
        return lines.joined(separator: "\n")
    }

    func restoreJSONData(_ data: Data) async {
        guard !hasOfflineData else {
            errorMessage = "恢复只允许在空数据状态进行。请先导出并删除现有规划数据。"
            return
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let restored = try decoder.decode(AppSnapshot.self, from: data).validated()
            try await repository.save(restored)
            snapshot = restored
            await reminders.reconcile(snapshot: restored, now: now())
            showNotice("数据已恢复。")
        } catch {
            errorMessage = "恢复失败，现有数据没有被覆盖。"
        }
    }

    func deleteAllPlanningData() async {
        do {
            try await repository.delete()
            let empty = try AppSnapshot.empty.validated()
            try await repository.save(empty)
            snapshot = empty
            await reminders.reconcile(snapshot: empty, now: now())
            showNotice("本地规划数据已永久删除。")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - UI messages

    /// 提示统一入口：新提示替换旧提示，几秒后自动消失，避免一直遮挡底部操作区。
    private func showNotice(_ message: String?) {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        notice = message
        guard let message else { return }
        noticeDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            if notice == message {
                notice = nil
            }
            noticeDismissTask = nil
        }
    }

    func dismissNotice() {
        showNotice(nil)
    }

    func dismissError() {
        errorMessage = nil
        errorOffersKeyReconfiguration = false
    }

    // MARK: - Planning engine

    private func runPlanning(replacingPendingOperation: Bool = false) async {
        guard !isPlanning,
              let thread = snapshot.planningThread,
              requireAPIKey() else { return }

        // 先占住规划位：界面立刻进入等待状态，同时挡住重复点击。
        isPlanning = true
        defer { isPlanning = false }

        let operationID = UUID()
        let saved = await commit { candidate in
            guard candidate.planningThread?.id == thread.id else {
                throw StoreError.staleContext
            }
            if !replacingPendingOperation, candidate.pendingOperation != nil {
                throw StoreError.operationAlreadyPending
            }
            candidate.pendingOperation = PendingPlanningOperation(
                id: operationID,
                operation: thread.operation,
                contextVersion: candidate.contextVersion + 1,
                startedAt: self.now()
            )
        }
        guard saved, let pending = snapshot.pendingOperation else { return }

        // 保留任务句柄，等待页可以显式取消这次请求。
        let task = Task {
            do {
                let envelope = try await requestEnvelope(for: thread)
                await apply(envelope, pending: pending)
            } catch {
                handlePlanningFailure(error, wasCancelled: Task.isCancelled)
            }
        }
        planningTask = task
        await task.value
        planningTask = nil
    }

    /// 取消进行中的规划请求；待处理操作保留，可继续或放弃。
    func cancelPlanning() {
        planningTask?.cancel()
    }

    private func handlePlanningFailure(_ error: Error, wasCancelled: Bool) {
        if wasCancelled || error is CancellationError {
            showNotice("规划已取消，输入仍然保留。")
            return
        }
        if let apiError = error as? DeepSeekError {
            if case .network(.cancelled) = apiError {
                showNotice("规划已取消，输入仍然保留。")
                return
            }
            if apiError == .invalidAPIKey {
                hasAPIKey = false
                errorOffersKeyReconfiguration = true
            }
        }
        errorMessage = error.localizedDescription
    }

    private func requestEnvelope(for thread: PlanningThread) async throws -> PlannerEnvelope {
        guard let goal = snapshot.activeGoal else { throw StoreError.missingPlanningContext }
        let constraints = snapshot.preferences.globalConstraints

        switch thread.operation {
        case .clarifyGoal:
            return try await planner.clarifyGoal(
                GoalClarificationContext(
                    intent: goal.intent,
                    answers: thread.answers,
                    globalConstraints: constraints
                )
            )
        case .createOrRevisePlan:
            return try await planner.createOrRevisePlan(
                PlanRevisionContext(
                    goal: goal,
                    currentPlan: snapshot.plan,
                    correction: thread.seed,
                    answers: thread.answers,
                    globalConstraints: constraints
                )
            )
        case .chooseNextAction:
            guard let plan = snapshot.plan else { throw StoreError.missingPlanningContext }
            let latestEvidenceID = snapshot.evidence.last?.id
            let relevantEvidence = snapshot.evidence.filter {
                $0.goalID == goal.id &&
                    ($0.consumedAt == nil || $0.id == latestEvidenceID)
            }
            return try await planner.chooseNextAction(
                NextActionContext(
                    goal: goal,
                    plan: plan,
                    relevantEvidence: relevantEvidence,
                    recentActions: Array(snapshot.actionHistory.filter {
                        $0.goalID == goal.id
                    }.suffix(6)),
                    answers: thread.answers,
                    globalConstraints: constraints
                )
            )
        case .handleFeedback:
            guard let plan = snapshot.plan,
                  let sourceID = thread.sourceActionID,
                  let action = snapshot.actionHistory.last(where: { $0.id == sourceID })
                    ?? (snapshot.currentAction?.id == sourceID ? snapshot.currentAction : nil) else {
                throw StoreError.missingPlanningContext
            }
            return try await planner.handleFeedback(
                FeedbackContext(
                    goal: goal,
                    plan: plan,
                    action: action,
                    feedback: thread.seed,
                    answers: thread.answers,
                    globalConstraints: constraints
                )
            )
        case .assessCompletion:
            guard let plan = snapshot.plan else { throw StoreError.missingPlanningContext }
            return try await planner.assessCompletion(
                CompletionContext(
                    goal: goal,
                    plan: plan,
                    evidence: snapshot.evidence.filter { $0.goalID == goal.id },
                    answers: thread.answers,
                    globalConstraints: constraints
                )
            )
        }
    }

    private func apply(
        _ envelope: PlannerEnvelope,
        pending: PendingPlanningOperation
    ) async {
        let date = now()
        await commit { candidate in
            guard candidate.pendingOperation?.id == pending.id,
                  candidate.pendingOperation?.contextVersion == pending.contextVersion,
                  candidate.contextVersion == pending.contextVersion,
                  let thread = candidate.planningThread,
                  thread.operation == envelope.operation,
                  let goal = candidate.activeGoal else {
                throw StoreError.staleContext
            }

            candidate.revisions.append(
                PlanningRevision(
                    id: UUID(),
                    goalID: goal.id,
                    planVersion: candidate.plan?.version,
                    operation: envelope.operation,
                    decision: envelope.decision,
                    rationale: envelope.rationale,
                    assumptions: envelope.assumptions,
                    changes: envelope.changes,
                    createdAt: date
                )
            )
            candidate.pendingOperation = nil

            switch envelope.decision {
            case .askQuestion:
                guard thread.answers.count < 3,
                      let question = envelope.payload.question else {
                    candidate.boundary = PlanningBoundary(
                        id: UUID(),
                        kind: .cannotPlan,
                        title: "还不能可靠规划",
                        message: "已经补充了三轮信息，但关键条件仍然不足。",
                        rationale: envelope.rationale,
                        missingInformation: envelope.missingInformation,
                        createdAt: date
                    )
                    candidate.pendingQuestion = nil
                    candidate.planningThread = nil
                    return
                }
                candidate.pendingQuestion = PlanningQuestion(
                    id: UUID(),
                    threadID: thread.id,
                    prompt: question.prompt,
                    options: question.options ?? [],
                    missingField: question.missingField,
                    attempt: thread.answers.count + 1
                )
            case .proposePlan, .revisePlan:
                guard let goalPayload = envelope.payload.goal,
                      let planPayload = envelope.payload.plan else {
                    throw PlannerContractError.invalidPlan
                }
                let proposedGoal = self.makeGoal(
                    from: goalPayload,
                    existing: goal,
                    date: date
                )
                let milestones = planPayload.milestones.enumerated().map { index, payload in
                    Milestone(
                        id: UUID(),
                        outcome: payload.outcome.trimmed,
                        exitCriteria: payload.exitCriteria.trimmed,
                        status: index == 0 ? .active : .pending
                    )
                }
                candidate.activeGoal = proposedGoal
                candidate.pendingPlanProposal = PlanProposal(
                    id: UUID(),
                    goal: proposedGoal,
                    milestones: milestones,
                    rationale: envelope.rationale,
                    assumptions: envelope.assumptions,
                    changes: envelope.changes
                )
                candidate.pendingQuestion = nil
                candidate.planningThread = nil
            case .proposeAction:
                guard let payload = envelope.payload.action,
                      let plan = candidate.plan,
                      let milestone = plan.activeMilestone else {
                    throw PlannerContractError.invalidAction
                }
                candidate.currentAction = PlannedAction(
                    id: UUID(),
                    goalID: goal.id,
                    planID: plan.id,
                    milestoneID: milestone.id,
                    sourceActionID: thread.sourceActionID,
                    instruction: payload.instruction.trimmed,
                    evidenceRequirement: payload.evidenceRequirement.trimmed,
                    estimatedMinutes: payload.estimatedMinutes,
                    whyNow: payload.whyNow.trimmed,
                    rationale: envelope.rationale,
                    assumptions: envelope.assumptions,
                    changes: envelope.changes,
                    references: (payload.references ?? []).map(\.trimmed).filter { !$0.isEmpty },
                    status: .ready,
                    resumeNote: "",
                    deferCount: 0,
                    deferredUntil: nil,
                    blockedReason: nil,
                    createdAt: date,
                    updatedAt: date
                )
                candidate.evidence = candidate.evidence.map { evidence in
                    guard evidence.goalID == goal.id, evidence.consumedAt == nil else {
                        return evidence
                    }
                    var consumed = evidence
                    consumed.consumedAt = date
                    return consumed
                }
                candidate.pendingQuestion = nil
                candidate.planningThread = nil
                candidate.boundary = nil
                candidate.quietMessage = nil
            case .horizonComplete:
                let payload = envelope.payload.boundary
                candidate.boundary = PlanningBoundary(
                    id: UUID(),
                    kind: .horizonComplete,
                    title: payload?.title?.trimmed.nilIfEmpty ?? "当前阶段已结束",
                    message: payload?.message.trimmed ?? "需要确认目标是否完成，或修订下一段方向。",
                    rationale: envelope.rationale,
                    missingInformation: envelope.missingInformation,
                    createdAt: date
                )
                candidate.pendingQuestion = nil
                candidate.planningThread = nil
            case .goalCompleteCandidate:
                candidate.boundary = PlanningBoundary(
                    id: UUID(),
                    kind: .goalCompleteCandidate,
                    title: "目标可能已经完成",
                    message: envelope.payload.completion?.summary.trimmed ?? "请对照成功标准确认。",
                    rationale: envelope.rationale,
                    missingInformation: envelope.missingInformation,
                    createdAt: date
                )
                candidate.pendingQuestion = nil
                candidate.planningThread = nil
            case .cannotPlan:
                let payload = envelope.payload.boundary
                candidate.boundary = PlanningBoundary(
                    id: UUID(),
                    kind: .cannotPlan,
                    title: payload?.title?.trimmed.nilIfEmpty ?? "无法可靠规划",
                    message: payload?.message.trimmed ?? "当前信息或风险边界不允许继续。",
                    rationale: envelope.rationale,
                    missingInformation: envelope.missingInformation,
                    createdAt: date
                )
                candidate.pendingQuestion = nil
                candidate.planningThread = nil
            }
        }
    }

    private func makeGoal(
        from payload: GoalContractPayload,
        existing: Goal,
        date: Date
    ) -> Goal {
        Goal(
            id: existing.id,
            intent: payload.intent.trimmed,
            desiredOutcome: payload.desiredOutcome.trimmed,
            successCriteria: payload.successCriteria.map(\.trimmed).filter { !$0.isEmpty },
            hardConstraints: payload.hardConstraints.map(\.trimmed).filter { !$0.isEmpty },
            why: (payload.why ?? "").trimmed,
            context: (payload.context ?? "").trimmed,
            status: existing.status,
            createdAt: existing.createdAt,
            updatedAt: date
        )
    }

    // MARK: - Persistence helpers

    @discardableResult
    private func commit(
        notice: String? = nil,
        _ mutation: (inout AppSnapshot) throws -> Void
    ) async -> Bool {
        guard !persistenceBlocked else {
            errorMessage = "本地文件需要处理后才能继续保存。原数据仍然保留。"
            return false
        }

        await acquireSaveSlot()
        defer { releaseSaveSlot() }

        var candidate = snapshot
        do {
            try mutation(&candidate)
            candidate.contextVersion += 1
            candidate.normalize(now: now())
            candidate = try candidate.validated()
            try await repository.save(candidate)
            snapshot = candidate
            showNotice(notice)
            await reminders.reconcile(snapshot: candidate, now: now())
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func requireAPIKey() -> Bool {
        guard hasAPIKey else {
            errorMessage = "请先连接 DeepSeek，再开始新的规划。"
            return false
        }
        return true
    }

    private func clearActiveWorkflow(_ candidate: inout AppSnapshot) {
        candidate.activeGoal = nil
        candidate.plan = nil
        candidate.planHistory = []
        candidate.currentAction = nil
        candidate.actionHistory = []
        candidate.evidence = []
        candidate.revisions = []
        candidate.planningThread = nil
        candidate.pendingQuestion = nil
        candidate.pendingPlanProposal = nil
        candidate.pendingOperation = nil
        candidate.boundary = nil
        candidate.reminder = nil
        candidate.quietMessage = nil
    }

    private func archiveActiveWorkflow(
        _ candidate: inout AppSnapshot,
        status: GoalStatus,
        at date: Date
    ) {
        guard var goal = candidate.activeGoal else { return }
        goal.status = status
        goal.updatedAt = date
        var actions = candidate.actionHistory
        if var current = candidate.currentAction {
            current.status = status == .completed ? .completed : .paused
            current.updatedAt = date
            if current.status == .paused, current.resumeNote.trimmed.isEmpty {
                current.resumeNote = "从暂停目标时的当前行动继续。"
            }
            actions.append(current)
        }
        candidate.archivedGoals.insert(
            GoalArchive(
                goal: goal,
                plan: candidate.plan,
                planHistory: candidate.planHistory,
                actions: actions,
                evidence: candidate.evidence,
                revisions: candidate.revisions,
                archivedAt: date
            ),
            at: 0
        )
        clearActiveWorkflow(&candidate)
    }

    private func finishLoading() {
        isLoaded = true
        isLoading = false
        let waiters = loadWaiters
        loadWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func acquireSaveSlot() async {
        if !isSaving {
            isSaving = true
            return
        }
        await withCheckedContinuation { continuation in
            saveWaiters.append(continuation)
        }
    }

    private func releaseSaveSlot() {
        if saveWaiters.isEmpty {
            isSaving = false
        } else {
            saveWaiters.removeFirst().resume()
        }
    }
}

enum StoreError: LocalizedError {
    case activeGoalAlreadyExists
    case staleContext
    case operationAlreadyPending
    case missingPlanningContext
    case noActiveGoal

    var errorDescription: String? {
        switch self {
        case .activeGoalAlreadyExists:
            return "请先暂停当前目标，再开始另一个目标。"
        case .staleContext:
            return "当前状态已经变化，这次结果没有被应用。"
        case .operationAlreadyPending:
            return "已有一个规划请求等待处理。"
        case .missingPlanningContext:
            return "当前目标缺少继续规划所需的上下文。"
        case .noActiveGoal:
            return "当前没有可导出的目标。"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
