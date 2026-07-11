import SwiftUI

enum MolyTheme {
    static let paper = Color(red: 0.965, green: 0.953, blue: 0.914)
    static let paperRaised = Color(red: 0.992, green: 0.984, blue: 0.953)
    static let ink = Color(red: 0.105, green: 0.118, blue: 0.105)
    static let muted = Color(red: 0.39, green: 0.40, blue: 0.36)
    static let moss = Color(red: 0.18, green: 0.39, blue: 0.28)
    static let mossSoft = Color(red: 0.83, green: 0.87, blue: 0.78)
    static let line = Color.black.opacity(0.11)
}

struct AppRootView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        ZStack {
            MolyTheme.paper.ignoresSafeArea()

            if !store.isLoaded {
                ProgressView()
                    .tint(MolyTheme.moss)
                    .accessibilityLabel("正在读取本地状态")
            } else if store.persistenceBlocked {
                PersistenceBlockedView()
            } else if store.activeGoal == nil {
                GoalSetupView()
            } else if let suggestion = store.pendingSuggestion {
                SuggestionConfirmView(suggestion: suggestion)
                    .id(suggestion.id)
            } else if let action = store.currentAction {
                if action.status == .deferred,
                   let until = action.deferredUntil,
                   until > Date() {
                    RestView(deferredAction: action)
                } else {
                    CurrentActionView(action: action)
                }
            } else {
                RestView(deferredAction: nil)
            }
        }
        .allowsHitTesting(!store.isSaving)
        .tint(MolyTheme.moss)
        .overlay(alignment: .top) {
            if store.isSaving {
                ProgressView()
                    .controlSize(.small)
                    .tint(MolyTheme.moss)
                    .padding(.top, 8)
                    .accessibilityLabel("正在保存")
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = store.notice {
                Text(notice)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(MolyTheme.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(MolyTheme.mossSoft, in: Capsule())
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                    .onTapGesture { store.dismissNotice() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("轻点关闭")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.notice)
        .alert(
            "本地状态需要处理",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.dismissError() } }
            )
        ) {
            Button("知道了") { store.dismissError() }
        } message: {
            Text(store.errorMessage ?? "未知错误")
        }
    }
}

struct PersistenceBlockedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Spacer()
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(MolyTheme.moss)
                .accessibilityHidden(true)
            Text("本地状态没有被覆盖")
                .font(.system(size: 34, weight: .semibold, design: .serif))
                .foregroundStyle(MolyTheme.ink)
            Text("Moly 无法读取现有文件，因此停在这里，而不是展示一份看似真实的示例任务。原文件仍保留在 Application Support 中。")
                .font(.title3)
                .foregroundStyle(MolyTheme.muted)
                .lineSpacing(6)
            Text("原型阶段可先导出文件排查；若不需要保留数据，删除并重新安装 App 即可重置。")
                .font(.footnote)
                .foregroundStyle(MolyTheme.muted)
                .lineSpacing(4)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
        .background(MolyTheme.paper)
    }
}

struct GoalSetupView: View {
    @EnvironmentObject private var store: AppStore
    @State private var title = ""
    @State private var why = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Spacer(minLength: 54)

                Text("先留下一条主线")
                    .font(.system(size: 38, weight: .semibold, design: .serif))
                    .foregroundStyle(MolyTheme.ink)

                Text("不需要先做完整计划。写下你真正想推进的一件事，Moly 只会准备一个很小的开始。")
                    .font(.body)
                    .foregroundStyle(MolyTheme.muted)
                    .lineSpacing(5)

                VStack(alignment: .leading, spacing: 18) {
                    MolyFieldLabel("我想推进")
                    TextField("例如：为一个开源项目做贡献", text: $title, axis: .vertical)
                        .font(.title3)
                        .lineLimit(2...4)
                        .molyInput()

                    MolyFieldLabel("为什么值得做（可选）")
                    TextField("留给未来犹豫时的自己", text: $why, axis: .vertical)
                        .lineLimit(2...4)
                        .molyInput()
                }

                Button("生成一个很小的下一步") {
                    Task { await store.createGoal(title: title, why: why) }
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(title.trimmed.isEmpty)
                .opacity(title.trimmed.isEmpty ? 0.45 : 1)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .background(MolyTheme.paper)
    }
}

private enum ActionSheet: String, Identifiable {
    case menu
    case detail
    case complete
    case deferAction
    case adjust
    case stuck

    var id: String { rawValue }
}

struct CurrentActionView: View {
    @EnvironmentObject private var store: AppStore
    let action: NextAction
    @State private var sheet: ActionSheet?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("现在，只做这一件事")
                        .font(.caption.weight(.semibold))
                        .tracking(1.4)
                        .textCase(.uppercase)
                        .foregroundStyle(MolyTheme.moss)
                        .padding(.top, 36)

                    Text(action.title)
                        .font(.system(size: 34, weight: .semibold, design: .serif))
                        .foregroundStyle(MolyTheme.ink)
                        .lineSpacing(2)
                        .padding(.top, 18)

                    Text(action.instruction)
                        .font(.title3)
                        .foregroundStyle(MolyTheme.ink.opacity(0.82))
                        .lineSpacing(7)
                        .padding(.top, 18)

                    HStack(spacing: 8) {
                        Image(systemName: "hourglass")
                        Text("约 \(action.estimatedMinutes) 分钟")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MolyTheme.muted)
                    .padding(.top, 24)

                    if let url = action.resourceURL {
                        Link(destination: url) {
                            HStack(spacing: 8) {
                                Text("打开材料")
                                Image(systemName: "arrow.up.right")
                            }
                            .font(.body.weight(.semibold))
                            .foregroundStyle(MolyTheme.moss)
                            .padding(.vertical, 14)
                        }
                        .accessibilityHint("在浏览器中打开行动材料")
                    }

                    Spacer(minLength: 48)

                    Button("完成") {
                        sheet = .complete
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())

                    HStack(spacing: 12) {
                        Button("现在不合适") {
                            sheet = action.deferCount == 0 ? .deferAction : .adjust
                        }
                        .buttonStyle(MolySecondaryButtonStyle())

                        Button("卡住") {
                            sheet = .stuck
                        }
                        .buttonStyle(MolySecondaryButtonStyle())
                    }
                    .padding(.top, 12)

                    Text("没有失败，也没有欠下任务。你只是在告诉 Moly 现在发生了什么。")
                        .font(.footnote)
                        .foregroundStyle(MolyTheme.muted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 18)
                        .padding(.bottom, 34)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(MolyTheme.paper)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { sheet = .menu } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button { sheet = .detail } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("行动详情")
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
            .sheet(item: $sheet) { activeSheet in
                switch activeSheet {
                case .menu:
                    MenuView()
                case .detail:
                    ActionDetailView(action: action)
                case .complete:
                    CompletionEvidenceView(action: action) { note in
                        sheet = nil
                        Task { await store.completeCurrentAction(outcomeNote: note) }
                    }
                    .presentationDetents([.medium, .large])
                case .deferAction:
                    DeferOptionsView { date in
                        sheet = nil
                        Task { await store.deferCurrentAction(until: date) }
                    }
                    .presentationDetents([.medium])
                case .adjust:
                    AdjustmentView(
                        title: "这一步哪里不合适？",
                        first: ("行动太大", AdjustmentReason.tooLarge),
                        second: ("缺少条件", AdjustmentReason.missingCondition),
                        thirdLabel: "时机不对",
                        onReason: { reason, note in
                            sheet = nil
                            Task { await store.requestRevision(reason: reason, note: note) }
                        },
                        onThird: {
                            sheet = nil
                            Task { await store.freezeCurrentAction(reason: "时机不对") }
                        }
                    )
                    .presentationDetents([.medium, .large])
                case .stuck:
                    AdjustmentView(
                        title: "卡在了哪里？",
                        first: ("看不懂", AdjustmentReason.tooLarge),
                        second: ("缺少材料", AdjustmentReason.missingCondition),
                        thirdLabel: "不知道下一步",
                        onReason: { reason, note in
                            sheet = nil
                            Task { await store.markStuck(reason: reason, note: note) }
                        },
                        onThird: {
                            sheet = nil
                            Task { await store.markStuck(reason: .unclear) }
                        }
                    )
                    .presentationDetents([.medium, .large])
                }
            }
        }
    }
}

struct CompletionEvidenceView: View {
    @Environment(\.dismiss) private var dismiss
    let action: NextAction
    let onComplete: (String) -> Void
    @State private var note = ""

    private var canComplete: Bool {
        EvidenceRules.satisfies(note, for: action.openSourceStage)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("把入口留给下次")
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(MolyTheme.ink)

            Text(action.completionCriteria)
                .font(.body)
                .foregroundStyle(MolyTheme.muted)
                .lineSpacing(5)

            TextEditor(text: $note)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(12)
                .frame(minHeight: 130)
                .background(MolyTheme.paperRaised, in: RoundedRectangle(cornerRadius: 15))
                .overlay(
                    RoundedRectangle(cornerRadius: 15)
                        .stroke(MolyTheme.line, lineWidth: 1)
                )
                .overlay(alignment: .topLeading) {
                    if note.isEmpty {
                        Text("粘贴链接，或写一句结果")
                            .foregroundStyle(MolyTheme.muted.opacity(0.7))
                            .padding(.horizontal, 17)
                            .padding(.vertical, 20)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel("完成结果或下次入口")

            Button("确认完成") {
                onComplete(note)
                dismiss()
            }
            .buttonStyle(MolyPrimaryButtonStyle())
            .disabled(!canComplete)
            .opacity(canComplete ? 1 : 0.45)

            Text(action.openSourceStage == .chooseIssue
                ? "粘贴具体的 GitHub issue 链接，再写一句为什么选它。"
                : "只需要一行。它用于生成下一步，不会成为新的任务列表。")
                .font(.footnote)
                .foregroundStyle(MolyTheme.muted)
                .lineSpacing(4)

            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MolyTheme.paper)
    }
}

struct RestView: View {
    @EnvironmentObject private var store: AppStore
    let deferredAction: NextAction?
    @State private var showMenu = false
    @State private var showCapture = false
    @State private var showDetail = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                Spacer()

                Image(systemName: deferredAction == nil ? "checkmark" : "clock")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(MolyTheme.moss)
                    .accessibilityHidden(true)

                if let action = deferredAction {
                    Text("主线还在这里")
                        .font(.system(size: 36, weight: .semibold, design: .serif))
                        .foregroundStyle(MolyTheme.ink)

                    if let until = action.deferredUntil {
                        Text("这一步已放到 \(until.formatted(date: .omitted, time: .shortened))。现在不需要盯着它。")
                            .font(.title3)
                            .foregroundStyle(MolyTheme.muted)
                            .lineSpacing(6)
                    }

                    Button("现在继续") {
                        Task { await store.resumeCurrentAction() }
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                } else {
                    Text(store.latestReceipt == nil ? "现在没有需要做的事" : "已经留下进展")
                        .font(.system(size: 36, weight: .semibold, design: .serif))
                        .foregroundStyle(MolyTheme.ink)

                    if let receipt = store.latestReceipt {
                        Text("“\(receipt.title)”已经完成。先让这件事安静地结束，不必马上领取下一项。")
                            .font(.title3)
                            .foregroundStyle(MolyTheme.muted)
                            .lineSpacing(6)
                    } else {
                        Text("休息也是一个完整状态。Moly 不会用低价值任务填满空闲。")
                            .font(.title3)
                            .foregroundStyle(MolyTheme.muted)
                            .lineSpacing(6)
                    }

                    Button("准备一个很小的下一步") {
                        Task { await store.prepareNextAction() }
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())

                    Button("只捕获一个想法") {
                        showCapture = true
                    }
                    .buttonStyle(MolySecondaryButtonStyle())
                }

                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .background(MolyTheme.paper)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }

                if deferredAction != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showDetail = true } label: {
                            Image(systemName: "info.circle")
                        }
                        .accessibilityLabel("行动详情")
                    }
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
            .sheet(isPresented: $showMenu) { MenuView() }
            .sheet(isPresented: $showCapture) { CaptureIdeaView() }
            .sheet(isPresented: $showDetail) {
                if let deferredAction {
                    ActionDetailView(action: deferredAction)
                }
            }
            .task(id: deferredAction?.deferredUntil) {
                guard let until = deferredAction?.deferredUntil else { return }
                let delay = until.timeIntervalSinceNow
                if delay > 0 {
                    let nanoseconds = UInt64(min(delay, 86_400) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: nanoseconds)
                }
                guard !Task.isCancelled else { return }
                await store.refreshForForeground()
            }
        }
    }
}

struct SuggestionConfirmView: View {
    @EnvironmentObject private var store: AppStore
    let suggestion: ActionSuggestion
    @State private var title: String
    @State private var instruction: String
    @State private var criteria: String
    @State private var minutes: Int
    @State private var showMenu = false

    init(suggestion: ActionSuggestion) {
        self.suggestion = suggestion
        _title = State(initialValue: suggestion.title)
        _instruction = State(initialValue: suggestion.instruction)
        _criteria = State(initialValue: suggestion.completionCriteria)
        _minutes = State(initialValue: suggestion.estimatedMinutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("离线建议 · 需要你确认")
                        .font(.caption.weight(.semibold))
                        .tracking(1.2)
                        .foregroundStyle(MolyTheme.moss)
                        .padding(.top, 22)

                    Text("这个大小可以开始吗？")
                        .font(.system(size: 34, weight: .semibold, design: .serif))
                        .foregroundStyle(MolyTheme.ink)

                    VStack(alignment: .leading, spacing: 16) {
                        MolyFieldLabel("行动")
                        TextField("行动标题", text: $title, axis: .vertical)
                            .lineLimit(2...4)
                            .molyInput()

                        MolyFieldLabel("只需要怎么做")
                        TextField("行动说明", text: $instruction, axis: .vertical)
                            .lineLimit(2...5)
                            .molyInput()

                        MolyFieldLabel("怎样算完成")
                        TextField("完成标准", text: $criteria, axis: .vertical)
                            .lineLimit(2...5)
                            .molyInput()

                        Stepper("预计 \(minutes) 分钟", value: $minutes, in: 1...30)
                            .font(.body.weight(.medium))
                            .foregroundStyle(MolyTheme.ink)
                            .padding(.vertical, 8)
                    }

                    Button("接受这个下一步") {
                        Task {
                            await store.acceptSuggestion(
                                title: title,
                                instruction: instruction,
                                completionCriteria: criteria,
                                estimatedMinutes: minutes
                            )
                        }
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(title.trimmed.isEmpty || instruction.trimmed.isEmpty || criteria.trimmed.isEmpty)

                    Button("继续冻结") {
                        Task { await store.freezePendingSuggestion() }
                    }
                    .buttonStyle(MolySecondaryButtonStyle())

                    Text("这不是 AI 判断，也不会自动启用其他目标。它只是一个可编辑的本地模板。")
                        .font(.footnote)
                        .foregroundStyle(MolyTheme.muted)
                        .lineSpacing(4)
                        .padding(.bottom, 28)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
            }
            .background(MolyTheme.paper)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
            .sheet(isPresented: $showMenu) { MenuView() }
        }
    }
}

struct ActionDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let action: NextAction
    @State private var title: String
    @State private var instruction: String
    @State private var criteria: String
    @State private var minutes: Int
    @State private var resumeNote: String

    init(action: NextAction) {
        self.action = action
        _title = State(initialValue: action.title)
        _instruction = State(initialValue: action.instruction)
        _criteria = State(initialValue: action.completionCriteria)
        _minutes = State(initialValue: action.estimatedMinutes)
        _resumeNote = State(initialValue: action.resumeNote)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    MolyDetailBlock(title: "所属目标", text: store.activeGoal?.title ?? "未命名目标")
                    MolyDetailBlock(title: "为什么是现在", text: action.whyNow)

                    MolyFieldLabel("行动")
                    TextField("行动标题", text: $title, axis: .vertical)
                        .lineLimit(2...4)
                        .molyInput()

                    MolyFieldLabel("行动说明")
                    TextField("怎么做", text: $instruction, axis: .vertical)
                        .lineLimit(2...5)
                        .molyInput()

                    MolyFieldLabel("完成标准")
                    TextField("怎样算完成", text: $criteria, axis: .vertical)
                        .lineLimit(2...5)
                        .molyInput()

                    MolyFieldLabel("下次从这里继续")
                    TextField("恢复提示", text: $resumeNote, axis: .vertical)
                        .lineLimit(2...5)
                        .molyInput()

                    Stepper("预计 \(minutes) 分钟", value: $minutes, in: 1...30)
                        .font(.body.weight(.medium))

                    if let url = action.resourceURL {
                        Link("打开材料", destination: url)
                            .font(.body.weight(.semibold))
                    }
                }
                .padding(24)
                .padding(.bottom, 24)
            }
            .background(MolyTheme.paper)
            .navigationTitle("行动详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task {
                            await store.updateCurrentAction(
                                title: title,
                                instruction: instruction,
                                completionCriteria: criteria,
                                estimatedMinutes: minutes,
                                resumeNote: resumeNote
                            )
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(
                        title.trimmed.isEmpty ||
                        instruction.trimmed.isEmpty ||
                        criteria.trimmed.isEmpty
                    )
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
        }
    }
}

struct DeferOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    let onChoose: (Date) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("什么时候再回来？")
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(MolyTheme.ink)

            Text("这一步仍在主线上，只是不要求现在完成。")
                .foregroundStyle(MolyTheme.muted)

            VStack(spacing: 10) {
                MolyOptionButton("30 分钟后") {
                    onChoose(Date().addingTimeInterval(30 * 60))
                    dismiss()
                }
                MolyOptionButton("2 小时后") {
                    onChoose(Date().addingTimeInterval(2 * 60 * 60))
                    dismiss()
                }
                MolyOptionButton("明天这个时候") {
                    onChoose(Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                    dismiss()
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MolyTheme.paper)
    }
}

struct AdjustmentView: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let first: (String, AdjustmentReason)
    let second: (String, AdjustmentReason)
    let thirdLabel: String
    let onReason: (AdjustmentReason, String) -> Void
    let onThird: () -> Void
    @State private var customText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .foregroundStyle(MolyTheme.ink)

                Text("选最接近的一项，Moly 会把入口改小。")
                    .foregroundStyle(MolyTheme.muted)

                VStack(spacing: 10) {
                    MolyOptionButton(first.0) {
                        onReason(first.1, "")
                        dismiss()
                    }
                    MolyOptionButton(second.0) {
                        onReason(second.1, "")
                        dismiss()
                    }
                    MolyOptionButton(thirdLabel) {
                        onThird()
                        dismiss()
                    }
                }

                Divider().overlay(MolyTheme.line)

                MolyFieldLabel("或者写一句")
                TextField("例如：我不知道从哪个文件开始", text: $customText, axis: .vertical)
                    .lineLimit(2...5)
                    .molyInput()

                Button("用这句话改写") {
                    onReason(.custom, customText)
                    dismiss()
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(customText.trimmed.isEmpty)
                .opacity(customText.trimmed.isEmpty ? 0.45 : 1)
            }
            .padding(24)
        }
        .background(MolyTheme.paper)
    }
}

struct CaptureIdeaView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("先收好，不展开")
                    .font(.system(size: 30, weight: .semibold, design: .serif))
                    .foregroundStyle(MolyTheme.ink)

                Text("它会进入冻结箱，不会替换现在的主线。")
                    .foregroundStyle(MolyTheme.muted)

                TextEditor(text: $text)
                    .font(.title3)
                    .scrollContentBackground(.hidden)
                    .padding(14)
                    .frame(minHeight: 180)
                    .background(MolyTheme.paperRaised, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(MolyTheme.line, lineWidth: 1)
                    )
                    .accessibilityLabel("想法内容")

                Button("保存到冻结箱") {
                    Task {
                        await store.captureIdea(text)
                        dismiss()
                    }
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(text.trimmed.isEmpty)
                .opacity(text.trimmed.isEmpty ? 0.45 : 1)

                Spacer()
            }
            .padding(24)
            .background(MolyTheme.paper)
            .navigationTitle("捕获想法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
        }
    }
}

struct MenuView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var showCapture = false

    private var reminderDate: Date {
        let minute = store.snapshot.preferences.dailyReminderMinute
        return Calendar.current.date(
            bySettingHour: minute / 60,
            minute: minute % 60,
            second: 0,
            of: Date()
        ) ?? Date()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Button {
                        showCapture = true
                    } label: {
                        HStack {
                            Image(systemName: "plus")
                            Text("捕获一个想法")
                            Spacer()
                            Text("默认冻结")
                                .font(.caption)
                                .foregroundStyle(MolyTheme.muted)
                        }
                    }
                    .buttonStyle(MolyMenuRowButtonStyle())

                    VStack(alignment: .leading, spacing: 10) {
                        MolyFieldLabel("唯一活跃目标")
                        Text(store.activeGoal?.title ?? "尚未设置")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(MolyTheme.ink)
                        if let why = store.activeGoal?.why, !why.isEmpty {
                            Text(why)
                                .font(.subheadline)
                                .foregroundStyle(MolyTheme.muted)
                                .lineSpacing(4)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            MolyFieldLabel("冻结箱")
                            Spacer()
                            Text("\(store.snapshot.frozenIdeas.count)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(MolyTheme.muted)
                        }

                        if store.snapshot.frozenIdeas.isEmpty {
                            Text("这里暂时是空的。")
                                .foregroundStyle(MolyTheme.muted)
                        } else {
                            ForEach(store.snapshot.frozenIdeas.prefix(8)) { idea in
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(idea.text)
                                        .foregroundStyle(MolyTheme.ink)
                                    Text(idea.createdAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption)
                                        .foregroundStyle(MolyTheme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                                Divider().overlay(MolyTheme.line)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        MolyFieldLabel("本地提醒")
                        Toggle(
                            "每天提醒一次",
                            isOn: Binding(
                                get: { store.snapshot.preferences.remindersEnabled },
                                set: { enabled in
                                    Task { await store.setRemindersEnabled(enabled) }
                                }
                            )
                        )
                        .tint(MolyTheme.moss)

                        if store.snapshot.preferences.remindersEnabled {
                            DatePicker(
                                "提醒时间",
                                selection: Binding(
                                    get: { reminderDate },
                                    set: { date in
                                        Task { await store.setDailyReminderTime(date) }
                                    }
                                ),
                                displayedComponents: .hourAndMinute
                            )
                            .datePickerStyle(.compact)
                        }

                        Text("锁屏通知不会显示行动正文。")
                            .font(.footnote)
                            .foregroundStyle(MolyTheme.muted)
                    }
                }
                .padding(24)
                .padding(.bottom, 30)
            }
            .background(MolyTheme.paper)
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .toolbarBackground(MolyTheme.paper, for: .navigationBar)
            .sheet(isPresented: $showCapture) { CaptureIdeaView() }
        }
    }
}

struct MolyFieldLabel: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .tracking(0.8)
            .foregroundStyle(MolyTheme.muted)
    }
}

struct MolyDetailBlock: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MolyFieldLabel(title)
            Text(text)
                .font(.body)
                .foregroundStyle(MolyTheme.ink)
                .lineSpacing(4)
        }
    }
}

struct MolyOptionButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MolyTheme.muted)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(MolyMenuRowButtonStyle())
    }
}

struct MolyPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Color.white)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(MolyTheme.moss, in: RoundedRectangle(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed ? 0.99 : 1)
    }
}

struct MolySecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(MolyTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(MolyTheme.paperRaised, in: RoundedRectangle(cornerRadius: 15))
            .overlay(
                RoundedRectangle(cornerRadius: 15)
                    .stroke(MolyTheme.line, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct MolyMenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(MolyTheme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 54)
            .background(MolyTheme.paperRaised, in: RoundedRectangle(cornerRadius: 15))
            .overlay(
                RoundedRectangle(cornerRadius: 15)
                    .stroke(MolyTheme.line, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

private extension View {
    func molyInput() -> some View {
        self
            .foregroundStyle(MolyTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(MolyTheme.paperRaised, in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(MolyTheme.line, lineWidth: 1)
            )
    }
}
