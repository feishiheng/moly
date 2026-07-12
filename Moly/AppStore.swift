import Foundation
import Combine
import UserNotifications

protocol SnapshotRepository {
    func load() async throws -> AppSnapshot?
    func save(_ snapshot: AppSnapshot) async throws
}

actor JSONSnapshotRepository: SnapshotRepository {
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            self.fileURL = base
                .appendingPathComponent("Moly", isDirectory: true)
                .appendingPathComponent("moly-state-v1.json", isDirectory: false)
        }
    }

    func load() async throws -> AppSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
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
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
    }
}

protocol ReminderScheduling {
    func requestAuthorization() async -> Bool
    func reconcile(snapshot: AppSnapshot, now: Date) async
}

struct LocalReminderScheduler: ReminderScheduling {
    private let center = UNUserNotificationCenter.current()

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func reconcile(snapshot: AppSnapshot, now: Date) async {
        let identifiers = ["moly.daily-reminder", "moly.deferred-action"]
        center.removePendingNotificationRequests(withIdentifiers: identifiers)

        guard let action = snapshot.currentAction else { return }

        if action.status == .deferred,
           let deferredUntil = action.deferredUntil,
           deferredUntil > now {
            let content = UNMutableNotificationContent()
            content.title = "Moly"
            content.body = "你留了一件很小的事，可以回来看看。"
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, deferredUntil.timeIntervalSince(now)),
                repeats: false
            )
            let request = UNNotificationRequest(
                identifier: "moly.deferred-action",
                content: content,
                trigger: trigger
            )
            try? await center.add(request)
            return
        }

        guard action.status == .ready, snapshot.preferences.remindersEnabled else {
            return
        }

        let minute = snapshot.preferences.dailyReminderMinute
        let components = DateComponents(hour: minute / 60, minute: minute % 60)
        let content = UNMutableNotificationContent()
        content.title = "Moly"
        content.body = "现在只需要看一件事。"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "moly.daily-reminder",
            content: content,
            trigger: UNCalendarNotificationTrigger(
                dateMatching: components,
                repeats: true
            )
        )
        try? await center.add(request)
    }
}

struct LocalTemplatePlanner: Sendable {
    func nextSuggestion(
        for goal: Goal,
        receipts: [CompletionReceipt] = [],
        origin: SuggestionOrigin = .nextAction,
        replacing actionID: UUID? = nil
    ) -> ActionSuggestion? {
        let text = goal.title.lowercased()
        let goalReceipts = receipts.filter { $0.goalID == goal.id }
        let lastReceipt = goalReceipts.last

        if text.contains("rustc_codegen_gcc") ||
            text.contains("issue") ||
            text.contains("开源") ||
            text.contains("贡献") {
            return openSourceSuggestion(
                goal: goal,
                receipts: goalReceipts,
                origin: origin,
                replacing: actionID
            )
        }

        return ActionSuggestion(
            id: UUID(),
            goalID: goal.id,
            replacesActionID: actionID,
            origin: origin,
            title: goalReceipts.isEmpty
                ? "为这个目标留下一个可见的起点"
                : "沿着上次的结果再走一小步",
            instruction: "只做 5 分钟启动，不要求继续；停下前写一句下一步。",
            completionCriteria: "留下一个链接、位置、草稿或一句明确的下一步。",
            whyNow: evidenceContext(lastReceipt),
            estimatedMinutes: 5,
            resourceURL: lastReceipt.flatMap(bestURL(from:)),
            resumeNote: "从刚留下的可见结果继续。",
            openSourceStage: nil
        )
    }

    func revision(
        for action: NextAction,
        reason: AdjustmentReason,
        note: String
    ) -> ActionSuggestion {
        let cleanNote = note.trimmed
        let instruction: String
        let criteria: String

        switch reason {
        case .missingCondition:
            instruction = "先只写下完成原行动还缺少的一个条件，不去解决它。"
            criteria = "写下一项缺少的条件，以及可以从哪里获得它。"
        case .tooLarge, .unclear, .custom, .wrongTime:
            instruction = "打开相关材料，只做到能写下一句话或一个问题为止。"
            criteria = "留下一个位置，以及一句明确的下一步。"
        }

        return ActionSuggestion(
            id: UUID(),
            goalID: action.goalID,
            replacesActionID: action.id,
            origin: .revision,
            title: "为「\(action.title)」做一次 5 分钟启动",
            instruction: instruction,
            completionCriteria: criteria,
            whyNow: cleanNote.isEmpty
                ? "原行动没有错，只是现在需要一个更低的入口。"
                : "你刚才留下的卡点：\(cleanNote)",
            estimatedMinutes: 5,
            resourceURL: action.resourceURL,
            resumeNote: "从这次留下的位置继续，不必重新开始。",
            openSourceStage: nil
        )
    }

    private func openSourceSuggestion(
        goal: Goal,
        receipts: [CompletionReceipt],
        origin: SuggestionOrigin,
        replacing actionID: UUID?
    ) -> ActionSuggestion? {
        let lastReceipt = receipts.last
        let selectedIssueURL = receipts
            .last(where: { $0.openSourceStage == .chooseIssue })
            .flatMap(bestURL(from:))
            .flatMap { EvidenceRules.isSpecificGitHubIssueURL($0) ? $0 : nil }
        let completedStages = Set<OpenSourceStage>(receipts.compactMap { receipt in
            guard let stage = receipt.openSourceStage else { return nil }
            if stage == .chooseIssue {
                guard let url = bestURL(from: receipt),
                      EvidenceRules.isSpecificGitHubIssueURL(url) else { return nil }
            }
            return stage
        })

        if !completedStages.contains(.chooseIssue) {
            return ActionSuggestion(
                id: UUID(),
                goalID: goal.id,
                replacesActionID: actionID,
                origin: origin,
                title: "只选一个值得继续看的入口",
                instruction: "打开项目或 Issues 页面，只找到一个愿意继续看的入口，然后停下来。",
                completionCriteria: "保存一个链接或文件位置，并写下一句为什么选它。",
                whyNow: "先留下入口，不要求现在看懂或解决。",
                estimatedMinutes: 5,
                resourceURL: URL(string: "https://github.com/rust-lang/rustc_codegen_gcc/issues"),
                resumeNote: "下次从保存的入口开始，只读第一小段。",
                openSourceStage: .chooseIssue
            )
        }

        if !completedStages.contains(.readIssue) {
            return ActionSuggestion(
                id: UUID(),
                goalID: goal.id,
                replacesActionID: actionID,
                origin: origin,
                title: "只读完选中 issue 的描述",
                instruction: "打开上次保存的入口，只读问题描述；遇到不懂的地方不展开搜索。",
                completionCriteria: "写下一句：这个 issue 想改变什么。",
                whyNow: evidenceContext(lastReceipt),
                estimatedMinutes: 8,
                resourceURL: selectedIssueURL,
                resumeNote: "下次从第一个不理解的词或机制继续。",
                openSourceStage: .readIssue
            )
        }

        if !completedStages.contains(.formulateQuestion) {
            return ActionSuggestion(
                id: UUID(),
                goalID: goal.id,
                replacesActionID: actionID,
                origin: origin,
                title: "只留下一个真正不理解的问题",
                instruction: "回到 issue 描述，圈定一个阻止你继续理解的问题，不尝试同时解决其他问题。",
                completionCriteria: "写下一句可以被搜索或向维护者提问的具体问题。",
                whyNow: evidenceContext(lastReceipt),
                estimatedMinutes: 8,
                resourceURL: selectedIssueURL,
                resumeNote: "下次只围绕这一个问题查文档或源码。",
                openSourceStage: .formulateQuestion
            )
        }

        guard !completedStages.contains(.findSourceEntry) else {
            return nil
        }

        return ActionSuggestion(
            id: UUID(),
            goalID: goal.id,
            replacesActionID: actionID,
            origin: origin,
            title: "只为上一个问题找到一个源码入口",
            instruction: "搜索一个关键词，只打开一个最可能相关的文件或测试，然后停下来。",
            completionCriteria: "保存文件位置，并写下一句下一次从哪里开始读。",
            whyNow: evidenceContext(lastReceipt),
            estimatedMinutes: 10,
            resourceURL: selectedIssueURL,
            resumeNote: "下次从保存的文件位置开始，只读一个函数。",
            openSourceStage: .findSourceEntry
        )
    }

    private func evidenceContext(_ receipt: CompletionReceipt?) -> String {
        guard let receipt else {
            return "这一步的目的只是降低下次重新开始的成本。"
        }
        let note = receipt.outcomeNote.trimmed
        return note.isEmpty
            ? "沿用刚完成的结果，不重新规划。"
            : "你刚留下的结果：\(String(note.prefix(120)))"
    }

    private func bestURL(from receipt: CompletionReceipt) -> URL? {
        if let url = EvidenceRules.firstWebURL(in: receipt.outcomeNote) {
            return url
        }
        return receipt.resourceURL
    }
}

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var snapshot: AppSnapshot
    @Published private(set) var isLoaded = false
    @Published private(set) var persistenceBlocked = false
    @Published private(set) var isSaving = false
    @Published var notice: String?
    @Published var errorMessage: String?

    private let repository: any SnapshotRepository
    private let reminders: any ReminderScheduling
    private let planner: LocalTemplatePlanner
    private let now: () -> Date
    private var saveWaiters: [CheckedContinuation<Void, Never>] = []
    private var isLoading = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        initialSnapshot: AppSnapshot = .demo(),
        repository: any SnapshotRepository = JSONSnapshotRepository(),
        reminders: any ReminderScheduling = LocalReminderScheduler(),
        planner: LocalTemplatePlanner = LocalTemplatePlanner(),
        now: @escaping () -> Date = Date.init
    ) {
        self.snapshot = initialSnapshot
        self.repository = repository
        self.reminders = reminders
        self.planner = planner
        self.now = now
    }

    var activeGoal: Goal? { snapshot.activeGoal }
    var currentAction: NextAction? { snapshot.currentAction }
    var pendingSuggestion: ActionSuggestion? { snapshot.pendingSuggestion }
    var latestReceipt: CompletionReceipt? { snapshot.receipts.last }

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
            if var saved = try await repository.load() {
                try saved.migrateToCurrentSchema()
                saved.normalize(now: now())
                snapshot = try saved.validated()
                try await repository.save(snapshot)
            } else {
                try snapshot.migrateToCurrentSchema()
                snapshot = try snapshot.validated()
                try await repository.save(snapshot)
            }
            await reminders.reconcile(snapshot: snapshot, now: now())
        } catch {
            persistenceBlocked = true
            errorMessage = "本地状态无法读取。原文件已保留，Moly 不会静默覆盖它。"
        }

    }

    func refreshForForeground() async {
        guard isLoaded else {
            await load()
            return
        }

        await commit { candidate in
            candidate.normalize(now: self.now())
        }
    }

    func createGoal(title: String, why: String) async {
        let cleanTitle = title.trimmed
        guard !cleanTitle.isEmpty else { return }
        let date = now()
        let goal = Goal(id: UUID(), title: cleanTitle, why: why.trimmed, createdAt: date)
        guard let suggestion = planner.nextSuggestion(for: goal, origin: .newGoal) else {
            return
        }

        await commit(notice: "目标已收好。先确认一个很小的下一步。") { candidate in
            candidate.activeGoal = goal
            candidate.currentAction = nil
            candidate.pendingSuggestion = suggestion
        }
    }

    func completeCurrentAction(outcomeNote: String = "") async {
        let cleanOutcome = outcomeNote.trimmed
        guard let current = snapshot.currentAction else { return }
        guard !cleanOutcome.isEmpty else {
            notice = "先留下一行结果，让下次可以直接继续。"
            return
        }
        guard EvidenceRules.satisfies(cleanOutcome, for: current.openSourceStage) else {
            if current.openSourceStage == .chooseIssue {
                notice = "这一步需要粘贴一个具体的 GitHub issue 链接。"
            } else {
                notice = "先留下一行结果，让下次可以直接继续。"
            }
            return
        }
        await commit(notice: "已经留下进展。现在不需要立刻做下一件事。") { candidate in
            guard let action = candidate.currentAction else { return }
            let receipt = CompletionReceipt(
                id: UUID(),
                actionID: action.id,
                goalID: action.goalID,
                title: action.title,
                outcomeNote: cleanOutcome,
                resourceURL: EvidenceRules.firstWebURL(in: cleanOutcome) ?? action.resourceURL,
                resumeNote: action.resumeNote,
                completedAt: self.now(),
                openSourceStage: action.openSourceStage
            )
            candidate.currentAction = nil
            candidate.pendingSuggestion = nil
            candidate.receipts.append(receipt)
            candidate.receipts = Array(candidate.receipts.suffix(20))
        }
    }

    func deferCurrentAction(until: Date) async {
        if let action = snapshot.currentAction, action.deferCount >= 1 {
            await requestRevision(reason: .wrongTime, note: "同一步已经延期过一次")
            return
        }

        let notificationAllowed = await reminders.requestAuthorization()
        let message = notificationAllowed
            ? "已放回稍后；到时只提醒这一件事。"
            : "已放回稍后；系统提醒未开启，但主线没有丢。"

        var revisedInstead = false
        let saved = await commit { candidate in
            guard var action = candidate.currentAction else { return }
            if action.deferCount >= 1 {
                revisedInstead = true
                action.deferCount += 1
                action.status = .needsRevision
                action.deferredUntil = nil
                action.updatedAt = self.now()
                candidate.currentAction = action
                candidate.pendingSuggestion = self.planner.revision(
                    for: action,
                    reason: .wrongTime,
                    note: "同一步已经延期过一次"
                )
                return
            }
            action.deferCount += 1
            action.status = .deferred
            action.deferredUntil = until
            action.updatedAt = self.now()
            candidate.currentAction = action
        }
        if saved {
            notice = revisedInstead ? "这一步不能原样再次延期；先把入口改小。" : message
        }
    }

    func resumeCurrentAction() async {
        await commit { candidate in
            guard var action = candidate.currentAction else { return }
            action.status = .ready
            action.deferredUntil = nil
            action.updatedAt = self.now()
            candidate.currentAction = action
        }
    }

    func requestRevision(reason: AdjustmentReason, note: String = "") async {
        await commit { candidate in
            guard var current = candidate.currentAction else { return }
            let suggestion = self.planner.revision(
                for: current,
                reason: reason,
                note: note
            )
            current.deferCount += 1
            current.status = .needsRevision
            current.deferredUntil = nil
            current.stuckNote = note.trimmed.isEmpty ? reason.label : note.trimmed
            current.updatedAt = self.now()
            candidate.currentAction = current
            candidate.pendingSuggestion = suggestion
        }
    }

    func markStuck(reason: AdjustmentReason, note: String = "") async {
        await requestRevision(reason: reason, note: note)
    }

    func acceptSuggestion(
        title: String,
        instruction: String,
        completionCriteria: String,
        estimatedMinutes: Int
    ) async {
        guard let suggestion = snapshot.pendingSuggestion else { return }
        let date = now()
        let existing = snapshot.currentAction
        let actionID = suggestion.replacesActionID ?? UUID()
        let createdAt = (existing?.id == actionID ? existing?.createdAt : nil) ?? date

        let action = NextAction(
            id: actionID,
            goalID: suggestion.goalID,
            title: title.trimmed,
            instruction: instruction.trimmed,
            completionCriteria: completionCriteria.trimmed,
            whyNow: suggestion.whyNow,
            estimatedMinutes: min(max(estimatedMinutes, 1), 30),
            resourceURL: suggestion.resourceURL,
            resumeNote: suggestion.resumeNote,
            status: .ready,
            deferCount: 0,
            deferredUntil: nil,
            stuckNote: nil,
            createdAt: createdAt,
            updatedAt: date,
            openSourceStage: suggestion.openSourceStage
        )

        await commit(notice: "下一步已经准备好。") { candidate in
            guard candidate.pendingSuggestion?.id == suggestion.id else { return }
            candidate.currentAction = action
            candidate.pendingSuggestion = nil
        }
    }

    func freezePendingSuggestion() async {
        guard let suggestion = snapshot.pendingSuggestion else { return }
        await commit(notice: "已冻结，不会打断现在。") { candidate in
            guard let currentSuggestion = candidate.pendingSuggestion,
                  currentSuggestion.id == suggestion.id else { return }
            switch currentSuggestion.origin {
            case .newGoal:
                if let goal = candidate.activeGoal {
                    candidate.frozenIdeas.insert(
                        FrozenIdea(
                            id: UUID(),
                            text: goal.title,
                            note: goal.why,
                            createdAt: self.now()
                        ),
                        at: 0
                    )
                }
                candidate.activeGoal = nil
                candidate.currentAction = nil
            case .revision:
                candidate.frozenIdeas.insert(
                    FrozenIdea(
                        id: UUID(),
                        text: currentSuggestion.title,
                        note: "从当前行动冻结",
                        createdAt: self.now()
                    ),
                    at: 0
                )
                candidate.currentAction = nil
            case .nextAction:
                candidate.frozenIdeas.insert(
                    FrozenIdea(
                        id: UUID(),
                        text: currentSuggestion.title,
                        note: "下一步建议",
                        createdAt: self.now()
                    ),
                    at: 0
                )
            case .legacyUnknown:
                return
            }
            candidate.pendingSuggestion = nil
        }
    }

    func freezeCurrentAction(reason: String) async {
        guard let action = snapshot.currentAction else { return }
        await commit(notice: "已冻结这一步；它不会原样反复出现。") { candidate in
            guard candidate.currentAction?.id == action.id else { return }
            candidate.frozenIdeas.insert(
                FrozenIdea(
                    id: UUID(),
                    text: action.title,
                    note: reason.trimmed,
                    createdAt: self.now()
                ),
                at: 0
            )
            candidate.currentAction = nil
            candidate.pendingSuggestion = nil
        }
    }

    func prepareNextAction() async {
        guard let goal = snapshot.activeGoal,
              snapshot.currentAction == nil,
              snapshot.pendingSuggestion == nil else { return }
        guard let suggestion = planner.nextSuggestion(
            for: goal,
            receipts: snapshot.receipts,
            origin: .nextAction
        ) else {
            notice = "本地四步模板已经走完；成果已保留，Moly 不会假装知道下一步。"
            return
        }

        await commit { candidate in
            guard candidate.activeGoal?.id == goal.id,
                  candidate.currentAction == nil,
                  candidate.pendingSuggestion == nil else { return }
            candidate.pendingSuggestion = suggestion
        }
    }

    func captureIdea(_ text: String) async {
        let cleanText = text.trimmed
        guard !cleanText.isEmpty else { return }

        await commit(notice: "已经收好，不会打断现在。") { candidate in
            candidate.frozenIdeas.insert(
                FrozenIdea(
                    id: UUID(),
                    text: cleanText,
                    note: "默认冻结",
                    createdAt: self.now()
                ),
                at: 0
            )
        }
    }

    func updateCurrentAction(
        title: String,
        instruction: String,
        completionCriteria: String,
        estimatedMinutes: Int,
        resumeNote: String
    ) async {
        await commit(notice: "行动信息已更新。") { candidate in
            guard var action = candidate.currentAction else { return }
            action.title = title.trimmed
            action.instruction = instruction.trimmed
            action.completionCriteria = completionCriteria.trimmed
            action.estimatedMinutes = min(max(estimatedMinutes, 1), 30)
            action.resumeNote = resumeNote.trimmed
            action.updatedAt = self.now()
            candidate.currentAction = action
        }
    }

    func setRemindersEnabled(_ enabled: Bool) async {
        var allowed = enabled
        if enabled {
            allowed = await reminders.requestAuthorization()
        }

        await commit(notice: allowed ? "提醒已开启。" : "提醒保持关闭；其他功能不受影响。") { candidate in
            candidate.preferences.remindersEnabled = allowed
        }
    }

    func setDailyReminderTime(_ date: Date) async {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minute = (components.hour ?? 22) * 60 + (components.minute ?? 30)
        await commit { candidate in
            candidate.preferences.dailyReminderMinute = minute
        }
    }

    func dismissNotice() {
        notice = nil
    }

    func dismissError() {
        errorMessage = nil
    }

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
            candidate.normalize(now: now())
            candidate = try candidate.validated()
            try await repository.save(candidate)
            snapshot = candidate
            self.notice = notice
            await reminders.reconcile(snapshot: candidate, now: now())
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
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
            let next = saveWaiters.removeFirst()
            next.resume()
        }
    }
}
