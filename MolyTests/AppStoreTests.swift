import XCTest
import UserNotifications
@testable import Moly

actor MemoryRepository: SnapshotRepository {
    private var value: AppSnapshot?
    private var loads = 0
    private var saves = 0
    private let loadDelay: UInt64
    private let saveDelay: UInt64

    init(
        _ value: AppSnapshot? = nil,
        loadDelay: UInt64 = 0,
        saveDelay: UInt64 = 0
    ) {
        self.value = value
        self.loadDelay = loadDelay
        self.saveDelay = saveDelay
    }

    func load() async throws -> AppSnapshot? {
        loads += 1
        if loadDelay > 0 { try await Task.sleep(nanoseconds: loadDelay) }
        return value
    }

    func save(_ snapshot: AppSnapshot) async throws {
        if saveDelay > 0 { try await Task.sleep(nanoseconds: saveDelay) }
        value = snapshot
        saves += 1
    }

    func delete() async throws {
        value = nil
    }

    func stored() -> AppSnapshot? { value }
    func loadCount() -> Int { loads }
    func saveCount() -> Int { saves }
}

enum SimulatedSaveFailure: Error {
    case blocked
}

/// 可以按需让保存失败的仓库，用于验证提交失败时的回滚行为。
actor ToggleableFailRepository: SnapshotRepository {
    private var stored: AppSnapshot?
    private var shouldFail = false

    init(_ snapshot: AppSnapshot?) {
        stored = snapshot
    }

    func load() async throws -> AppSnapshot? { stored }

    func save(_ snapshot: AppSnapshot) async throws {
        if shouldFail { throw SimulatedSaveFailure.blocked }
        stored = snapshot
    }

    func delete() async throws { stored = nil }

    func setShouldFail(_ value: Bool) { shouldFail = value }
}

actor KeyStoreStub: APIKeyStoring {
    private var key: String?

    init(_ key: String? = "test-key") {
        self.key = key
    }

    func read() async throws -> String? { key }
    func save(_ key: String) async throws { self.key = key }
    func delete() async throws { key = nil }
}

actor KeyValidatorStub: APIKeyValidating {
    private var failure: DeepSeekError?
    private var validatedKeys: [String] = []

    init(failure: DeepSeekError? = nil) {
        self.failure = failure
    }

    func validateAPIKey(_ key: String) async throws {
        validatedKeys.append(key)
        if let failure { throw failure }
    }

    func keys() -> [String] { validatedKeys }
}

actor ReminderSpy: ReminderScheduling {
    private let allowed: Bool
    private var snapshots: [AppSnapshot] = []

    init(allowed: Bool = true) {
        self.allowed = allowed
    }

    func requestAuthorization() async -> Bool { allowed }

    func reconcile(snapshot: AppSnapshot, now: Date) async {
        snapshots.append(snapshot)
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        allowed ? .authorized : .denied
    }

    func lastSnapshot() -> AppSnapshot? { snapshots.last }
}

actor PlannerStub: AIPlanner {
    private var responses: [PlanningOperation: [PlannerEnvelope]] = [:]
    private var failures: [PlanningOperation: [DeepSeekError]] = [:]
    private var calls: [PlanningOperation: Int] = [:]
    private(set) var nextContexts: [NextActionContext] = []

    func enqueue(_ response: PlannerEnvelope, for operation: PlanningOperation) {
        responses[operation, default: []].append(response)
    }

    func enqueueFailure(_ error: DeepSeekError, for operation: PlanningOperation) {
        failures[operation, default: []].append(error)
    }

    /// 让指定操作一直挂起，直到所在任务被取消（用于取消路径测试）。
    private var hangingOperations: Set<PlanningOperation> = []

    func hang(_ operation: PlanningOperation) {
        hangingOperations.insert(operation)
    }

    func callCount(_ operation: PlanningOperation) -> Int {
        calls[operation, default: 0]
    }

    func clarifyGoal(_ context: GoalClarificationContext) async throws -> PlannerEnvelope {
        calls[.clarifyGoal, default: 0] += 1
        try await waitIfHanging(.clarifyGoal)
        return try next(.clarifyGoal)
    }

    func createOrRevisePlan(_ context: PlanRevisionContext) async throws -> PlannerEnvelope {
        calls[.createOrRevisePlan, default: 0] += 1
        try await waitIfHanging(.createOrRevisePlan)
        return try next(.createOrRevisePlan)
    }

    func chooseNextAction(_ context: NextActionContext) async throws -> PlannerEnvelope {
        calls[.chooseNextAction, default: 0] += 1
        try await waitIfHanging(.chooseNextAction)
        nextContexts.append(context)
        return try next(.chooseNextAction)
    }

    func handleFeedback(_ context: FeedbackContext) async throws -> PlannerEnvelope {
        calls[.handleFeedback, default: 0] += 1
        try await waitIfHanging(.handleFeedback)
        return try next(.handleFeedback)
    }

    func assessCompletion(_ context: CompletionContext) async throws -> PlannerEnvelope {
        calls[.assessCompletion, default: 0] += 1
        try await waitIfHanging(.assessCompletion)
        return try next(.assessCompletion)
    }

    private func waitIfHanging(_ operation: PlanningOperation) async throws {
        guard hangingOperations.contains(operation) else { return }
        // 只随任务取消而结束，模拟迟迟不返回的网络请求。
        try await Task.sleep(nanoseconds: .max)
    }

    private func next(_ operation: PlanningOperation) throws -> PlannerEnvelope {
        if var queuedFailures = failures[operation], !queuedFailures.isEmpty {
            let failure = queuedFailures.removeFirst()
            failures[operation] = queuedFailures
            throw failure
        }
        guard var queued = responses[operation], !queued.isEmpty else {
            throw DeepSeekError.invalidResponse
        }
        let response = queued.removeFirst()
        responses[operation] = queued
        return response
    }
}

final class TestClock {
    var date: Date
    init(_ date: Date) { self.date = date }
}

@MainActor
final class AppStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testFreshInstallStartsWithNoGoalOrAction() async {
        let repository = MemoryRepository(nil)
        let store = makeStore(snapshot: .empty, repository: repository)

        await store.load()

        XCTAssertTrue(store.isLoaded)
        XCTAssertNil(store.activeGoal)
        XCTAssertNil(store.currentAction)
        XCTAssertTrue(store.snapshot.inboxIdeas.isEmpty)
        XCTAssertEqual(store.snapshot.schemaVersion, 3)
    }

    func testValidKeyIsSavedOnlyAfterValidation() async {
        let keyStore = KeyStoreStub(nil)
        let validator = KeyValidatorStub()
        let store = makeStore(
            snapshot: .empty,
            repository: MemoryRepository(),
            keyStore: keyStore,
            validator: validator
        )
        await store.load()

        await store.connectAPIKey("  secret-value  ")

        XCTAssertTrue(store.hasAPIKey)
        let saved = try? await keyStore.read()
        XCTAssertEqual(saved, "secret-value")
        let keys = await validator.keys()
        XCTAssertEqual(keys, ["secret-value"])
    }

    func testInvalidKeyIsNotSaved() async {
        let keyStore = KeyStoreStub(nil)
        let validator = KeyValidatorStub(failure: .invalidAPIKey)
        let store = makeStore(
            snapshot: .empty,
            repository: MemoryRepository(),
            keyStore: keyStore,
            validator: validator
        )
        await store.load()

        await store.connectAPIKey("bad-key")

        XCTAssertFalse(store.hasAPIKey)
        let saved = try? await keyStore.read()
        XCTAssertNil(saved)
    }

    func testSubmittingIntentShowsOneClarifyingQuestion() async {
        let planner = PlannerStub()
        await planner.enqueue(questionEnvelope(operation: .clarifyGoal), for: .clarifyGoal)
        let store = makeStore(planner: planner)
        await store.load()

        await store.beginGoal("把长期积累的资料整理成可检索的系统")

        XCTAssertEqual(store.activeGoal?.status, .draft)
        XCTAssertEqual(store.pendingQuestion?.attempt, 1)
        XCTAssertEqual(store.pendingQuestion?.options.count, 2)
        XCTAssertNil(store.pendingPlanProposal)
    }

    func testPlanConfirmationCreatesExactlyOneCurrentAction() async throws {
        let planner = PlannerStub()
        await planner.enqueue(planEnvelope(operation: .clarifyGoal), for: .clarifyGoal)
        await planner.enqueue(actionEnvelope(operation: .chooseNextAction), for: .chooseNextAction)
        let store = makeStore(planner: planner)
        await store.load()

        await store.beginGoal("整理个人资料")
        XCTAssertNotNil(store.pendingPlanProposal)
        await store.confirmPlan()

        let action = try XCTUnwrap(store.currentAction)
        XCTAssertEqual(action.status, .ready)
        XCTAssertEqual(action.estimatedMinutes, 10)
        XCTAssertEqual(store.plan?.milestones.count, 3)
        XCTAssertNil(store.pendingPlanProposal)
    }

    func testRecordingResultEntersQuietStateWithoutCallingPlanner() async {
        let planner = PlannerStub()
        let snapshot = activeSnapshot()
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot), planner: planner)
        await store.load()

        await store.recordResult(
            summary: "已经列出三类资料，并标记了重复来源。",
            references: ["notes/index.txt"]
        )

        XCTAssertNil(store.currentAction)
        XCTAssertEqual(store.snapshot.evidence.count, 1)
        XCTAssertEqual(store.snapshot.actionHistory.last?.status, .completed)
        XCTAssertEqual(store.snapshot.quietMessage, "结果已经留下。")
        let calls = await planner.callCount(.chooseNextAction)
        XCTAssertEqual(calls, 0)
    }

    func testPlanningNextConsumesPendingEvidenceOnlyAfterSuccess() async {
        var snapshot = activeSnapshot(includeAction: false)
        let goalID = snapshot.activeGoal!.id
        snapshot.evidence = [
            Evidence(
                id: UUID(),
                actionID: UUID(),
                goalID: goalID,
                summary: "得到一份可观察结果",
                references: [],
                createdAt: start,
                correctionOf: nil,
                consumedAt: nil
            )
        ]
        let planner = PlannerStub()
        await planner.enqueue(actionEnvelope(operation: .chooseNextAction), for: .chooseNextAction)
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot), planner: planner)
        await store.load()

        await store.planNextAction()

        XCTAssertNotNil(store.currentAction)
        XCTAssertNotNil(store.snapshot.evidence.first?.consumedAt)
        let contexts = await planner.nextContexts
        XCTAssertEqual(contexts.first?.relevantEvidence.count, 1)
    }

    func testPlannerFailureKeepsDraftAndPendingOperation() async {
        let planner = PlannerStub()
        await planner.enqueueFailure(.network(.notConnectedToInternet), for: .clarifyGoal)
        let store = makeStore(planner: planner)
        await store.load()

        await store.beginGoal("建立稳定的学习节奏")

        XCTAssertEqual(store.activeGoal?.intent, "建立稳定的学习节奏")
        XCTAssertNotNil(store.snapshot.pendingOperation)
        XCTAssertNotNil(store.snapshot.planningThread)
        XCTAssertNil(store.pendingQuestion)
    }

    func testFourthQuestionBecomesPlanningBoundary() async {
        let planner = PlannerStub()
        for _ in 0..<4 {
            await planner.enqueue(questionEnvelope(operation: .clarifyGoal), for: .clarifyGoal)
        }
        let store = makeStore(planner: planner)
        await store.load()

        await store.beginGoal("改善工作交接")
        await store.answerQuestion("回答一")
        await store.answerQuestion("回答二")
        await store.answerQuestion("回答三")

        XCTAssertNil(store.pendingQuestion)
        XCTAssertEqual(store.snapshot.boundary?.kind, .cannotPlan)
        XCTAssertNil(store.snapshot.pendingOperation)
    }

    func testCapturingIdeaNeverChangesActiveGoalOrAction() async {
        let snapshot = activeSnapshot()
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()
        let goal = store.activeGoal
        let action = store.currentAction

        await store.captureIdea("以后梳理家庭文件")

        XCTAssertEqual(store.activeGoal, goal)
        XCTAssertEqual(store.currentAction, action)
        XCTAssertEqual(store.snapshot.inboxIdeas.first?.text, "以后梳理家庭文件")
    }

    func testFirstDeferralSchedulesOneReminderAndResumeClearsIt() async {
        let snapshot = activeSnapshot()
        let reminders = ReminderSpy(allowed: true)
        let store = makeStore(
            snapshot: snapshot,
            repository: MemoryRepository(snapshot),
            reminders: reminders
        )
        await store.load()

        await store.deferCurrentAction(until: start.addingTimeInterval(3_600))
        XCTAssertEqual(store.currentAction?.status, .deferred)
        XCTAssertEqual(store.currentAction?.deferCount, 1)
        XCTAssertEqual(store.snapshot.reminder?.kind, .action)

        await store.resumeCurrentAction()
        XCTAssertEqual(store.currentAction?.status, .ready)
        XCTAssertNil(store.snapshot.reminder)
    }

    func testPausedActionRequiresAndRestoresResumePosition() async {
        let snapshot = activeSnapshot()
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()

        await store.pauseCurrentAction(resumeNote: "从第二类资料的命名冲突继续", remindAt: nil)

        XCTAssertEqual(store.currentAction?.status, .paused)
        XCTAssertEqual(store.currentAction?.resumeNote, "从第二类资料的命名冲突继续")
        XCTAssertEqual(store.currentAction?.deferCount, 0)

        await store.resumeCurrentAction()
        XCTAssertEqual(store.currentAction?.status, .ready)
    }

    func testStuckPreservesSourceAndCreatesLinkedUnblockingAction() async throws {
        let snapshot = activeSnapshot()
        let sourceID = try XCTUnwrap(snapshot.currentAction?.id)
        let planner = PlannerStub()
        await planner.enqueue(actionEnvelope(operation: .handleFeedback), for: .handleFeedback)
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot), planner: planner)
        await store.load()

        await store.submitStuck("缺少判断重复资料的标准")

        XCTAssertEqual(store.snapshot.actionHistory.last(where: { $0.id == sourceID })?.status, .blocked)
        XCTAssertEqual(store.currentAction?.sourceActionID, sourceID)
        XCTAssertEqual(store.currentAction?.status, .ready)
    }

    func testPausingGoalArchivesPlanActionsAndEvidenceTogether() async {
        var snapshot = activeSnapshot()
        snapshot.evidence = [
            Evidence(
                id: UUID(),
                actionID: UUID(),
                goalID: snapshot.activeGoal!.id,
                summary: "已有结果",
                references: [],
                createdAt: start,
                correctionOf: nil,
                consumedAt: start
            )
        ]
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()

        await store.pauseActiveGoal()

        XCTAssertNil(store.activeGoal)
        XCTAssertEqual(store.snapshot.archivedGoals.count, 1)
        XCTAssertEqual(store.snapshot.archivedGoals.first?.goal.status, .paused)
        XCTAssertEqual(store.snapshot.archivedGoals.first?.evidence.count, 1)
        XCTAssertNotNil(store.snapshot.archivedGoals.first?.plan)
    }

    func testGoalCompletionRequiresCandidateAndArchivesGoal() async {
        var snapshot = activeSnapshot(includeAction: false)
        snapshot.boundary = PlanningBoundary(
            id: UUID(),
            kind: .goalCompleteCandidate,
            title: "目标可能完成",
            message: "成功标准已有证据",
            rationale: "证据完整",
            missingInformation: [],
            createdAt: start
        )
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()

        await store.confirmGoalCompletion()

        XCTAssertNil(store.activeGoal)
        XCTAssertEqual(store.snapshot.archivedGoals.first?.goal.status, .completed)
    }

    func testConcurrentCapturesAreSerialized() async {
        let snapshot = activeSnapshot()
        let repository = MemoryRepository(snapshot, saveDelay: 25_000_000)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        async let first = store.captureIdea("整理书架")
        async let second = store.captureIdea("清理旧设备")
        _ = await (first, second)

        let values = Set(store.snapshot.inboxIdeas.map(\.text))
        XCTAssertEqual(values, Set(["整理书架", "清理旧设备"]))
    }

    func testConcurrentLoadsShareOneRepositoryRead() async {
        let snapshot = activeSnapshot()
        let repository = MemoryRepository(snapshot, loadDelay: 25_000_000)
        let store = makeStore(snapshot: snapshot, repository: repository)

        async let first: Void = store.load()
        async let second: Void = store.load()
        _ = await (first, second)

        let count = await repository.loadCount()
        XCTAssertEqual(count, 1)
    }

    func testCorruptJSONIsNotOverwritten() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("state.json")
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: fileURL)

        let repository = JSONSnapshotRepository(fileURL: fileURL)
        let store = makeStore(snapshot: .empty, repository: repository)
        await store.load()

        XCTAssertTrue(store.persistenceBlocked)
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)
    }

    func testPlannerContractRejectsActionWithoutEvidence() {
        let invalid = PlannerEnvelope(
            schemaVersion: 1,
            operation: .chooseNextAction,
            decision: .proposeAction,
            rationale: "需要一个入口",
            assumptions: [],
            missingInformation: [],
            changes: [],
            payload: PlannerPayload(
                question: nil,
                goal: nil,
                plan: nil,
                action: ActionPayload(
                    instruction: "列出当前资料的三个类别后停止。",
                    evidenceRequirement: "",
                    estimatedMinutes: 10,
                    whyNow: "先获得边界",
                    references: [],
                    reminderSuggestion: nil
                ),
                boundary: nil,
                completion: nil
            )
        )

        XCTAssertThrowsError(try invalid.validated(for: .chooseNextAction))
    }

    func testSnapshotRejectsActionOutsideFiveToFifteenMinutes() {
        var snapshot = activeSnapshot()
        snapshot.currentAction?.estimatedMinutes = 20

        XCTAssertThrowsError(try snapshot.validated())
    }

    func testCancelPlanningKeepsPendingOperationWithoutError() async {
        let planner = PlannerStub()
        await planner.hang(.clarifyGoal)
        let store = makeStore(planner: planner)
        await store.load()

        let planning = Task { await store.beginGoal("整理个人资料") }
        for _ in 0..<100 {
            if store.isPlanning { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(store.isPlanning)

        store.cancelPlanning()
        await planning.value

        XCTAssertFalse(store.isPlanning)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.notice, "规划已取消，输入仍然保留。")
        XCTAssertNotNil(store.snapshot.pendingOperation)
        XCTAssertEqual(store.activeGoal?.status, .draft)
    }

    func testRapidRepeatedPlanningEntryCallsPlannerOnce() async {
        let planner = PlannerStub()
        await planner.hang(.chooseNextAction)
        let snapshot = activeSnapshot(includeAction: false)
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot), planner: planner)
        await store.load()

        let planning = Task { await store.planNextAction() }
        for _ in 0..<100 {
            if store.isPlanning { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(store.isPlanning)

        // isPlanning 占位期间的重复入口被静默忽略，不产生第二次请求或错误。
        await store.planNextAction()
        store.cancelPlanning()
        await planning.value

        let calls = await planner.callCount(.chooseNextAction)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(store.errorMessage)
    }

    func testRecordResultFailureReturnsFalseAndKeepsState() async {
        let snapshot = activeSnapshot()
        let repository = ToggleableFailRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()
        await repository.setShouldFail(true)

        let saved = await store.recordResult(summary: "写下的结果", references: [])

        XCTAssertFalse(saved)
        XCTAssertNotNil(store.errorMessage)
        XCTAssertEqual(store.currentAction?.status, .ready)
        XCTAssertTrue(store.snapshot.evidence.isEmpty)
    }

    func testCaptureIdeaRequiresLoadedState() async {
        let repository = MemoryRepository(nil)
        let store = makeStore(snapshot: .empty, repository: repository)

        let saved = await store.captureIdea("还没加载时的想法")

        XCTAssertFalse(saved)
        XCTAssertTrue(store.snapshot.inboxIdeas.isEmpty)
    }

    func testRequestNotificationPermissionUpdatesStatus() async {
        let reminders = ReminderSpy(allowed: true)
        let store = makeStore(reminders: reminders)
        await store.load()

        await store.requestNotificationPermission()

        XCTAssertEqual(store.notificationStatus, .authorized)
    }

    func testUnconsumedEvidenceCanBeEdited() async throws {
        var snapshot = activeSnapshot(includeAction: false)
        let goalID = try XCTUnwrap(snapshot.activeGoal?.id)
        let evidenceID = UUID()
        snapshot.evidence = [
            Evidence(
                id: evidenceID,
                actionID: UUID(),
                goalID: goalID,
                summary: "原始记录",
                references: [],
                createdAt: start,
                correctionOf: nil,
                consumedAt: nil
            ),
            Evidence(
                id: UUID(),
                actionID: UUID(),
                goalID: goalID,
                summary: "已消费记录",
                references: [],
                createdAt: start,
                correctionOf: nil,
                consumedAt: start
            )
        ]
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()

        let edited = await store.editPendingEvidence(
            id: evidenceID,
            summary: "改写后的记录",
            references: ["notes/a.md"]
        )
        XCTAssertTrue(edited)
        XCTAssertEqual(store.snapshot.evidence.first?.summary, "改写后的记录")
        XCTAssertEqual(store.snapshot.evidence.first?.references, ["notes/a.md"])

        let consumedID = try XCTUnwrap(store.snapshot.evidence.last?.id)
        let rejected = await store.editPendingEvidence(id: consumedID, summary: "不允许的改写", references: [])
        XCTAssertFalse(rejected)
        XCTAssertEqual(store.snapshot.evidence.last?.summary, "已消费记录")
    }

    func testCorrectEvidenceAppendsCorrectionKeepingOriginal() async throws {
        var snapshot = activeSnapshot(includeAction: false)
        let goalID = try XCTUnwrap(snapshot.activeGoal?.id)
        let originalID = UUID()
        snapshot.evidence = [
            Evidence(
                id: originalID,
                actionID: UUID(),
                goalID: goalID,
                summary: "已消费记录",
                references: [],
                createdAt: start,
                correctionOf: nil,
                consumedAt: start
            )
        ]
        let store = makeStore(snapshot: snapshot, repository: MemoryRepository(snapshot))
        await store.load()

        let corrected = await store.correctEvidence(id: originalID, summary: "补充：实际只覆盖两个来源", references: [])

        XCTAssertTrue(corrected)
        XCTAssertEqual(store.snapshot.evidence.count, 2)
        XCTAssertEqual(store.snapshot.evidence.first?.summary, "已消费记录")
        let correction = store.snapshot.evidence.last
        XCTAssertEqual(correction?.correctionOf, originalID)
        XCTAssertEqual(correction?.goalID, goalID)
        XCTAssertNil(correction?.consumedAt)
    }

    private func makeStore(
        snapshot: AppSnapshot = .empty,
        repository: any SnapshotRepository = MemoryRepository(),
        reminders: any ReminderScheduling = ReminderSpy(),
        keyStore: any APIKeyStoring = KeyStoreStub(),
        validator: any APIKeyValidating = KeyValidatorStub(),
        planner: any AIPlanner = PlannerStub(),
        clock: TestClock? = nil
    ) -> AppStore {
        let clock = clock ?? TestClock(start)
        return AppStore(
            initialSnapshot: snapshot,
            repository: repository,
            reminders: reminders,
            keyStore: keyStore,
            keyValidator: validator,
            planner: planner,
            now: { clock.date }
        )
    }

    private func activeSnapshot(includeAction: Bool = true) -> AppSnapshot {
        let goalID = UUID()
        let planID = UUID()
        let firstMilestoneID = UUID()
        let goal = Goal(
            id: goalID,
            intent: "整理个人资料",
            desiredOutcome: "建立一个可以稳定检索的个人资料系统",
            successCriteria: ["能在一分钟内找到已归档资料"],
            hardConstraints: ["不上传私人文件"],
            why: "减少重复查找",
            context: "资料分散在多个本地目录",
            status: .active,
            createdAt: start,
            updatedAt: start
        )
        let plan = PlanHorizon(
            id: planID,
            goalID: goalID,
            version: 1,
            milestones: [
                Milestone(
                    id: firstMilestoneID,
                    outcome: "得到清晰的资料边界",
                    exitCriteria: "资料类别和来源已经列明",
                    status: .active
                ),
                Milestone(
                    id: UUID(),
                    outcome: "形成稳定的归档结构",
                    exitCriteria: "新资料可以按同一规则进入",
                    status: .pending
                ),
                Milestone(
                    id: UUID(),
                    outcome: "验证检索效果",
                    exitCriteria: "常用资料可以快速找到",
                    status: .pending
                )
            ],
            rationale: "先明确边界，再建立结构。",
            assumptions: [],
            changes: [],
            createdAt: start
        )
        let action = PlannedAction(
            id: UUID(),
            goalID: goalID,
            planID: planID,
            milestoneID: firstMilestoneID,
            sourceActionID: nil,
            instruction: "列出当前资料的三个主要来源，然后停止。",
            evidenceRequirement: "保存一份包含三个来源的清单。",
            estimatedMinutes: 10,
            whyNow: "需要先看见资料边界。",
            rationale: "这是建立结构前的最小可观察结果。",
            assumptions: [],
            changes: [],
            references: [],
            status: .ready,
            resumeNote: "",
            deferCount: 0,
            deferredUntil: nil,
            blockedReason: nil,
            createdAt: start,
            updatedAt: start
        )
        return AppSnapshot(
            activeGoal: goal,
            plan: plan,
            currentAction: includeAction ? action : nil
        )
    }

    private func questionEnvelope(operation: PlanningOperation) -> PlannerEnvelope {
        PlannerEnvelope(
            schemaVersion: 1,
            operation: operation,
            decision: .askQuestion,
            rationale: "缺少一个影响方向的条件。",
            assumptions: [],
            missingInformation: ["主要使用场景"],
            changes: [],
            payload: PlannerPayload(
                question: QuestionPayload(
                    prompt: "你最需要在哪个场景找到这些资料？",
                    options: ["工作时", "日常生活中"],
                    missingField: "context"
                ),
                goal: nil,
                plan: nil,
                action: nil,
                boundary: nil,
                completion: nil
            )
        )
    }

    private func planEnvelope(operation: PlanningOperation) -> PlannerEnvelope {
        PlannerEnvelope(
            schemaVersion: 1,
            operation: operation,
            decision: operation == .createOrRevisePlan ? .revisePlan : .proposePlan,
            rationale: "先明确边界，再建立结构并验证。",
            assumptions: ["现有资料可以在本机整理"],
            missingInformation: [],
            changes: [],
            payload: PlannerPayload(
                question: nil,
                goal: GoalContractPayload(
                    intent: "整理个人资料",
                    desiredOutcome: "建立一个可以稳定检索的个人资料系统",
                    successCriteria: ["能在一分钟内找到已归档资料"],
                    hardConstraints: ["不上传私人文件"],
                    why: "减少重复查找",
                    context: "资料分散在多个本地目录"
                ),
                plan: PlanPayload(
                    milestones: [
                        MilestonePayload(outcome: "明确资料边界", exitCriteria: "类别和来源已列明"),
                        MilestonePayload(outcome: "形成归档结构", exitCriteria: "新资料可以按规则进入"),
                        MilestonePayload(outcome: "验证检索效果", exitCriteria: "常用资料可以快速找到")
                    ]
                ),
                action: nil,
                boundary: nil,
                completion: nil
            )
        )
    }

    private func actionEnvelope(operation: PlanningOperation) -> PlannerEnvelope {
        PlannerEnvelope(
            schemaVersion: 1,
            operation: operation,
            decision: .proposeAction,
            rationale: "先获得一个可观察边界。",
            assumptions: [],
            missingInformation: [],
            changes: [],
            payload: PlannerPayload(
                question: nil,
                goal: nil,
                plan: nil,
                action: ActionPayload(
                    instruction: "列出当前资料的三个主要来源，然后停止。",
                    evidenceRequirement: "保存一份包含三个来源的清单。",
                    estimatedMinutes: 10,
                    whyNow: "需要先看见资料边界。",
                    references: [],
                    reminderSuggestion: nil
                ),
                boundary: nil,
                completion: nil
            )
        )
    }
}
