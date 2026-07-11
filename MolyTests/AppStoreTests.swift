import XCTest
@testable import Moly

actor MemoryRepository: SnapshotRepository {
    private var value: AppSnapshot?
    private var saves = 0
    private var loads = 0
    private let loadDelayNanoseconds: UInt64
    private let saveDelayNanoseconds: UInt64

    init(
        _ value: AppSnapshot? = nil,
        loadDelayNanoseconds: UInt64 = 0,
        saveDelayNanoseconds: UInt64 = 0
    ) {
        self.value = value
        self.loadDelayNanoseconds = loadDelayNanoseconds
        self.saveDelayNanoseconds = saveDelayNanoseconds
    }

    func load() async throws -> AppSnapshot? {
        loads += 1
        if loadDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: loadDelayNanoseconds)
        }
        return value
    }

    func save(_ snapshot: AppSnapshot) async throws {
        if saveDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: saveDelayNanoseconds)
        }
        value = snapshot
        saves += 1
    }

    func storedSnapshot() -> AppSnapshot? {
        value
    }

    func saveCount() -> Int {
        saves
    }

    func loadCount() -> Int {
        loads
    }
}

actor ReminderSpy: ReminderScheduling {
    private var authorization = true
    private var reconciled: [AppSnapshot] = []

    init(authorization: Bool = true) {
        self.authorization = authorization
    }

    func requestAuthorization() async -> Bool {
        authorization
    }

    func reconcile(snapshot: AppSnapshot, now: Date) async {
        reconciled.append(snapshot)
    }

    func lastSnapshot() -> AppSnapshot? {
        reconciled.last
    }
}

final class TestClock {
    var date: Date

    init(_ date: Date) {
        self.date = date
    }
}

@MainActor
final class AppStoreTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testCaptureIdeaNeverChangesCurrentGoalOrAction() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        let originalGoal = store.activeGoal
        let originalAction = store.currentAction
        await store.captureIdea("学习画 PCB")

        XCTAssertEqual(store.activeGoal, originalGoal)
        XCTAssertEqual(store.currentAction, originalAction)
        XCTAssertEqual(store.snapshot.frozenIdeas.first?.text, "学习画 PCB")
    }

    func testCompleteClearsActionAndAddsOneQuietReceipt() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let reminders = ReminderSpy()
        let store = makeStore(
            snapshot: snapshot,
            repository: repository,
            reminders: reminders
        )
        await store.load()

        await store.completeCurrentAction(
            outcomeNote: "https://github.com/rust-lang/rustc_codegen_gcc/issues/123 因为它有清楚的复现"
        )

        XCTAssertNil(store.currentAction)
        XCTAssertEqual(store.snapshot.receipts.count, 1)
        XCTAssertEqual(store.latestReceipt?.title, snapshot.currentAction?.title)
        XCTAssertEqual(
            store.latestReceipt?.outcomeNote,
            "https://github.com/rust-lang/rustc_codegen_gcc/issues/123 因为它有清楚的复现"
        )
        let reconciled = await reminders.lastSnapshot()
        XCTAssertNil(reconciled?.currentAction)
    }

    func testCompletionWithoutEvidenceDoesNotAdvance() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.completeCurrentAction(outcomeNote: "   ")

        XCTAssertNotNil(store.currentAction)
        XCTAssertTrue(store.snapshot.receipts.isEmpty)
        XCTAssertTrue(store.notice?.contains("留下一行结果") == true)
    }

    func testChoosingIssueRequiresASpecificIssueLink() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.completeCurrentAction(outcomeNote: "我看到一个可能合适的 issue")

        XCTAssertNotNil(store.currentAction)
        XCTAssertTrue(store.snapshot.receipts.isEmpty)
        XCTAssertTrue(store.notice?.contains("具体的 GitHub issue 链接") == true)
    }

    func testFirstDeferralWaitsAndReturnsToReadyWhenDue() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let clock = TestClock(start)
        let store = makeStore(
            snapshot: snapshot,
            repository: repository,
            clock: clock
        )
        await store.load()

        let due = start.addingTimeInterval(30 * 60)
        await store.deferCurrentAction(until: due)
        XCTAssertEqual(store.currentAction?.status, .deferred)
        XCTAssertEqual(store.currentAction?.deferCount, 1)

        clock.date = due.addingTimeInterval(1)
        await store.refreshForForeground()
        XCTAssertEqual(store.currentAction?.status, .ready)
        XCTAssertNil(store.currentAction?.deferredUntil)
    }

    func testSecondDeferralRequiresRevisionAndCannotReturnUnchanged() async throws {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        let originalID = store.currentAction?.id
        let originalTitle = store.currentAction?.title
        await store.deferCurrentAction(until: start.addingTimeInterval(60))
        await store.resumeCurrentAction()
        await store.deferCurrentAction(until: start.addingTimeInterval(120))

        XCTAssertEqual(store.currentAction?.status, .needsRevision)
        XCTAssertEqual(store.currentAction?.deferCount, 2)
        XCTAssertNotNil(store.pendingSuggestion)
        XCTAssertNotEqual(store.pendingSuggestion?.title, originalTitle)

        let suggestion = try XCTUnwrap(store.pendingSuggestion)
        await store.acceptSuggestion(
            title: suggestion.title,
            instruction: suggestion.instruction,
            completionCriteria: suggestion.completionCriteria,
            estimatedMinutes: suggestion.estimatedMinutes
        )

        XCTAssertEqual(store.currentAction?.id, originalID)
        XCTAssertEqual(store.currentAction?.status, .ready)
        XCTAssertEqual(store.currentAction?.deferCount, 0)
        XCTAssertNotEqual(store.currentAction?.title, originalTitle)
    }

    func testCompletionEvidenceAdvancesOpenSourceTemplate() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.completeCurrentAction(
            outcomeNote: "https://github.com/rust-lang/rustc_codegen_gcc/issues/123 这个问题有明确边界"
        )
        await store.prepareNextAction()

        XCTAssertEqual(store.pendingSuggestion?.title, "只读完选中 issue 的描述")
        XCTAssertEqual(
            store.pendingSuggestion?.resourceURL?.absoluteString,
            "https://github.com/rust-lang/rustc_codegen_gcc/issues/123"
        )
    }

    func testFreezingNewGoalReallyRemovesItFromActiveSlot() async {
        let empty = AppSnapshot()
        let repository = MemoryRepository(empty)
        let store = makeStore(snapshot: empty, repository: repository)
        await store.load()

        await store.createGoal(title: "学习天文学", why: "我一直很好奇")
        XCTAssertEqual(store.pendingSuggestion?.origin, .newGoal)
        await store.freezePendingSuggestion()

        XCTAssertNil(store.activeGoal)
        XCTAssertNil(store.pendingSuggestion)
        XCTAssertEqual(store.snapshot.frozenIdeas.first?.text, "学习天文学")
    }

    func testStuckCreatesFiveMinuteSuggestionForSameGoal() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.markStuck(reason: .unclear, note: "不知道从哪个文件开始")

        XCTAssertEqual(store.pendingSuggestion?.goalID, store.activeGoal?.id)
        XCTAssertEqual(store.pendingSuggestion?.estimatedMinutes, 5)
        XCTAssertEqual(store.currentAction?.status, .needsRevision)
        XCTAssertTrue(store.pendingSuggestion?.whyNow.contains("不知道从哪个文件开始") == true)
    }

    func testFrozenSuggestionDoesNotActivateAnotherTask() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.requestRevision(reason: .missingCondition)
        await store.freezePendingSuggestion()

        XCTAssertNil(store.currentAction)
        XCTAssertNil(store.pendingSuggestion)
        XCTAssertEqual(store.snapshot.frozenIdeas.count, 1)
    }

    func testColdStartRestoresSameActionFromRepository() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let first = makeStore(snapshot: snapshot, repository: repository)
        await first.load()
        await first.captureIdea("学习硬件")

        let second = makeStore(
            snapshot: AppSnapshot.demo(now: start.addingTimeInterval(10)),
            repository: repository
        )
        await second.load()

        XCTAssertEqual(second.currentAction?.id, snapshot.currentAction?.id)
        XCTAssertEqual(second.snapshot.frozenIdeas.first?.text, "学习硬件")
    }

    func testConcurrentCapturesAreSerializedWithoutLosingEitherIdea() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(
            snapshot,
            saveDelayNanoseconds: 40_000_000
        )
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        async let first: Void = store.captureIdea("学习 PCB")
        async let second: Void = store.captureIdea("学习硬件")
        _ = await (first, second)

        let texts = Set(store.snapshot.frozenIdeas.map(\.text))
        XCTAssertTrue(texts.contains("学习 PCB"))
        XCTAssertTrue(texts.contains("学习硬件"))
    }

    func testConcurrentLoadsShareOneRepositoryRead() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(
            snapshot,
            loadDelayNanoseconds: 40_000_000
        )
        let store = makeStore(snapshot: snapshot, repository: repository)

        async let first: Void = store.load()
        async let second: Void = store.load()
        _ = await (first, second)

        let loadCount = await repository.loadCount()
        XCTAssertEqual(loadCount, 1)
        XCTAssertTrue(store.isLoaded)
    }

    func testRevisionMicroActionDoesNotAdvanceOpenSourceStage() async throws {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let store = makeStore(snapshot: snapshot, repository: repository)
        await store.load()

        await store.markStuck(reason: .unclear, note: "我还不知道该怎么选")
        let suggestion = try XCTUnwrap(store.pendingSuggestion)
        await store.acceptSuggestion(
            title: suggestion.title,
            instruction: suggestion.instruction,
            completionCriteria: suggestion.completionCriteria,
            estimatedMinutes: suggestion.estimatedMinutes
        )
        XCTAssertNil(store.currentAction?.openSourceStage)

        await store.completeCurrentAction(outcomeNote: "我写下了选择 issue 时最在意的一个条件")
        await store.prepareNextAction()

        XCTAssertEqual(store.pendingSuggestion?.openSourceStage, .chooseIssue)
        XCTAssertEqual(store.pendingSuggestion?.title, "只选一个值得继续看的入口")
    }

    func testSchemaOneDataMigratesWithoutInventingProgress() throws {
        let goal = Goal(
            id: UUID(),
            title: "为 rustc_codegen_gcc 做贡献",
            why: "留下真实开源履历",
            createdAt: start
        )
        let suggestion = try XCTUnwrap(
            LocalTemplatePlanner().nextSuggestion(
                for: goal,
                origin: .nextAction
            )
        )
        let oldReceipt = CompletionReceipt(
            id: UUID(),
            actionID: UUID(),
            goalID: goal.id,
            title: "只选一个让你有一点好奇的 issue",
            outcomeNote: "旧版本允许没有完成证据",
            resourceURL: URL(string: "https://github.com/rust-lang/rustc_codegen_gcc/issues"),
            resumeNote: "",
            completedAt: start,
            openSourceStage: nil
        )
        var legacy = AppSnapshot(
            activeGoal: goal,
            pendingSuggestion: suggestion,
            receipts: [oldReceipt]
        )
        legacy.schemaVersion = 1

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(legacy)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var pending = object["pendingSuggestion"] as? [String: Any],
              var receipts = object["receipts"] as? [[String: Any]] else {
            XCTFail("Could not create schema-one fixture")
            return
        }

        pending.removeValue(forKey: "origin")
        pending.removeValue(forKey: "openSourceStage")
        object["pendingSuggestion"] = pending
        receipts[0].removeValue(forKey: "goalID")
        receipts[0].removeValue(forKey: "outcomeNote")
        receipts[0].removeValue(forKey: "resumeNote")
        receipts[0].removeValue(forKey: "openSourceStage")
        object["receipts"] = receipts

        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var migrated = try decoder.decode(AppSnapshot.self, from: legacyData)
        XCTAssertEqual(migrated.pendingSuggestion?.origin, .legacyUnknown)
        try migrated.migrateToCurrentSchema()

        XCTAssertEqual(migrated.schemaVersion, AppSnapshot.currentSchemaVersion)
        XCTAssertEqual(migrated.pendingSuggestion?.origin, .nextAction)
        XCTAssertEqual(migrated.pendingSuggestion?.openSourceStage, .chooseIssue)
        XCTAssertEqual(migrated.receipts.first?.goalID, goal.id)
        XCTAssertNil(migrated.receipts.first?.openSourceStage)
        XCTAssertNoThrow(try migrated.validated())
    }

    func testSchemaOneValidIssueEvidenceRecoversOnlyVerifiedStage() throws {
        let goal = Goal(
            id: UUID(),
            title: "为 rustc_codegen_gcc 做贡献",
            why: "留下真实开源履历",
            createdAt: start
        )
        let issueURL = URL(
            string: "https://github.com/rust-lang/rustc_codegen_gcc/issues/123"
        )!
        let receipt = CompletionReceipt(
            id: UUID(),
            actionID: UUID(),
            goalID: goal.id,
            title: "只选一个让你有一点好奇的 issue",
            outcomeNote: "我选择了这个边界清楚的问题",
            resourceURL: issueURL,
            resumeNote: "",
            completedAt: start,
            openSourceStage: nil
        )
        var legacy = AppSnapshot(activeGoal: goal, receipts: [receipt])
        legacy.schemaVersion = 1

        try legacy.migrateToCurrentSchema()

        XCTAssertEqual(legacy.receipts.first?.openSourceStage, .chooseIssue)
        XCTAssertEqual(
            LocalTemplatePlanner()
                .nextSuggestion(for: goal, receipts: legacy.receipts)?
                .openSourceStage,
            .readIssue
        )
    }

    func testSchemaOneAmbiguousSuggestionUsesNonDestructiveFreeze() async throws {
        let goal = Goal(
            id: UUID(),
            title: "学习天文学",
            why: "保持好奇",
            createdAt: start
        )
        let suggestion = ActionSuggestion(
            id: UUID(),
            goalID: goal.id,
            replacesActionID: nil,
            origin: .legacyUnknown,
            title: "为这个目标留下一个可见的起点",
            instruction: "打开一份材料。",
            completionCriteria: "保存材料位置。",
            whyNow: "只留下入口。",
            estimatedMinutes: 5,
            resourceURL: nil,
            resumeNote: ""
        )
        var legacy = AppSnapshot(activeGoal: goal, pendingSuggestion: suggestion)
        legacy.schemaVersion = 1
        try legacy.migrateToCurrentSchema()
        XCTAssertEqual(legacy.pendingSuggestion?.origin, .nextAction)

        let repository = MemoryRepository(legacy)
        let store = makeStore(snapshot: legacy, repository: repository)
        await store.load()
        await store.freezePendingSuggestion()

        XCTAssertEqual(store.activeGoal, goal)
        XCTAssertEqual(
            store.snapshot.frozenIdeas.first?.text,
            "为这个目标留下一个可见的起点"
        )
    }

    func testLocalTemplateStopsAfterItsFourVerifiedStages() async throws {
        let snapshot = AppSnapshot.demo(now: start)
        let goal = try XCTUnwrap(snapshot.activeGoal)
        let issueURL = URL(
            string: "https://github.com/rust-lang/rustc_codegen_gcc/issues/123"
        )!
        let stages: [OpenSourceStage] = [
            .chooseIssue,
            .readIssue,
            .formulateQuestion,
            .findSourceEntry
        ]
        let receipts = stages.map { stage in
            CompletionReceipt(
                id: UUID(),
                actionID: UUID(),
                goalID: goal.id,
                title: "已完成 \(stage.rawValue)",
                outcomeNote: stage == .chooseIssue
                    ? "\(issueURL.absoluteString) 我选择了它"
                    : "留下了这个阶段的可见结果",
                resourceURL: issueURL,
                resumeNote: "",
                completedAt: start,
                openSourceStage: stage
            )
        }

        XCTAssertNil(
            LocalTemplatePlanner().nextSuggestion(for: goal, receipts: receipts)
        )

        let finished = AppSnapshot(activeGoal: goal, receipts: receipts)
        let repository = MemoryRepository(finished)
        let store = makeStore(snapshot: finished, repository: repository)
        await store.load()
        await store.prepareNextAction()

        XCTAssertNil(store.pendingSuggestion)
        XCTAssertTrue(store.notice?.contains("不会假装知道下一步") == true)
    }

    func testInvalidGoalRelationshipBlocksPersistence() async {
        var invalid = AppSnapshot.demo(now: start)
        let previousGoal = invalid.activeGoal!
        invalid.activeGoal = Goal(
            id: UUID(),
            title: previousGoal.title,
            why: previousGoal.why,
            createdAt: previousGoal.createdAt
        )
        let repository = MemoryRepository(invalid)
        let store = makeStore(snapshot: .demo(now: start), repository: repository)

        await store.load()

        XCTAssertTrue(store.persistenceBlocked)
        XCTAssertNotNil(store.errorMessage)
    }

    func testValidationRejectsDeferredActionWithoutDeadline() {
        var snapshot = AppSnapshot.demo(now: start)
        snapshot.currentAction?.status = .deferred
        snapshot.currentAction?.deferredUntil = nil

        XCTAssertThrowsError(try snapshot.validated())
    }

    func testValidationRejectsRevisionStateWithoutMatchingSuggestion() {
        var snapshot = AppSnapshot.demo(now: start)
        snapshot.currentAction?.status = .needsRevision
        snapshot.pendingSuggestion = nil

        XCTAssertThrowsError(try snapshot.validated())
    }

    func testCorruptJSONIsNotOverwritten() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }

        let fileURL = directory.appendingPathComponent("state.json")
        let corrupt = Data("not-json".utf8)
        try corrupt.write(to: fileURL)

        let repository = JSONSnapshotRepository(fileURL: fileURL)
        let store = makeStore(
            snapshot: .demo(now: start),
            repository: repository
        )
        await store.load()

        XCTAssertTrue(store.persistenceBlocked)
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)
    }

    func testDeniedNotificationPermissionDoesNotBlockDeferral() async {
        let snapshot = AppSnapshot.demo(now: start)
        let repository = MemoryRepository(snapshot)
        let reminders = ReminderSpy(authorization: false)
        let store = makeStore(
            snapshot: snapshot,
            repository: repository,
            reminders: reminders
        )
        await store.load()

        await store.deferCurrentAction(until: start.addingTimeInterval(600))

        XCTAssertEqual(store.currentAction?.status, .deferred)
        XCTAssertTrue(store.notice?.contains("系统提醒未开启") == true)
    }

    private func makeStore(
        snapshot: AppSnapshot,
        repository: any SnapshotRepository,
        reminders: any ReminderScheduling = ReminderSpy(),
        clock: TestClock? = nil
    ) -> AppStore {
        let clock = clock ?? TestClock(start)
        return AppStore(
            initialSnapshot: snapshot,
            repository: repository,
            reminders: reminders,
            now: { clock.date }
        )
    }
}
