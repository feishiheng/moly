import SwiftUI
import UniformTypeIdentifiers
import UIKit

enum MolyTheme {
    static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.055, green: 0.060, blue: 0.057, alpha: 1)
            : UIColor(red: 0.965, green: 0.958, blue: 0.925, alpha: 1)
    })
    static let surface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.095, green: 0.102, blue: 0.098, alpha: 1)
            : UIColor(red: 0.995, green: 0.990, blue: 0.965, alpha: 1)
    })
    static let ink = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.925, green: 0.925, blue: 0.900, alpha: 1)
            : UIColor(red: 0.080, green: 0.090, blue: 0.084, alpha: 1)
    })
    static let muted = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.620, green: 0.635, blue: 0.620, alpha: 1)
            : UIColor(red: 0.385, green: 0.400, blue: 0.370, alpha: 1)
    })
    static let green = Color(red: 0.105, green: 0.350, blue: 0.245)
    static let blue = Color(red: 0.130, green: 0.310, blue: 0.410)
    static let amber = Color(red: 0.725, green: 0.475, blue: 0.170)
    static let warning = Color(red: 0.650, green: 0.245, blue: 0.205)
    static let line = Color.primary.opacity(0.13)
    static let radius: CGFloat = 8
}

struct AppRootView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showQuickCapture = false
    @State private var showKeySetup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            MolyBackground()

            Group {
                if !store.isLoaded {
                    ProgressView()
                        .accessibilityLabel("正在读取本地状态")
                } else if store.persistenceBlocked {
                    PersistenceBlockedView()
                } else if !store.hasAPIKey && !store.hasOfflineData {
                    KeySetupView()
                } else if store.isPlanning {
                    PlanningLoadingView(title: store.planningStatusText)
                } else if store.snapshot.pendingOperation != nil {
                    InterruptedPlanningView()
                } else if let question = store.pendingQuestion {
                    ClarificationView(question: question)
                        .id(question.id)
                } else if let proposal = store.pendingPlanProposal {
                    PlanConfirmationView(proposal: proposal)
                        .id(proposal.id)
                } else if let boundary = store.snapshot.boundary {
                    PlanningBoundaryView(boundary: boundary)
                        .id(boundary.id)
                } else if store.activeGoal?.status == .draft {
                    GoalInputView(initialIntent: store.activeGoal?.intent ?? "")
                } else if store.activeGoal == nil {
                    GoalInputView(initialIntent: "")
                } else if let action = store.currentAction {
                    switch action.status {
                    case .deferred, .paused:
                        ResumeActionView(action: action)
                    case .ready:
                        CurrentActionView(action: action)
                    case .blocked, .completed, .superseded, .cancelled:
                        QuietStateView()
                    }
                } else {
                    QuietStateView()
                }
            }
        }
        .tint(MolyTheme.green)
        .allowsHitTesting(!store.isSaving)
        .overlay(alignment: .top) {
            if store.isSaving {
                ProgressView()
                    .controlSize(.small)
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
                    .padding(.vertical, 12)
                    .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                    .molyStroke()
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
                    .onTapGesture { store.dismissNotice() }
                    .onAppear {
                        UIAccessibility.post(notification: .announcement, argument: notice)
                    }
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.notice)
        .alert(
            "Moly",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.dismissError() } }
            )
        ) {
            if store.errorOffersKeyReconfiguration {
                Button("重新连接") {
                    store.dismissError()
                    showKeySetup = true
                }
            }
            Button("知道了") { store.dismissError() }
        } message: {
            Text(store.errorMessage ?? "未知错误")
        }
        .onReceive(NotificationCenter.default.publisher(for: .molyCaptureIdea)) { _ in
            showQuickCapture = true
        }
        .task {
            // 冷启动经图标快捷操作进入时，等本地状态加载完成后再打开捕获页。
            await store.load()
            if MolyAppDelegate.consumeColdStartCaptureRequest() {
                showQuickCapture = true
            }
        }
        .sheet(isPresented: $showQuickCapture) {
            CaptureIdeaView()
        }
        .sheet(isPresented: $showKeySetup) {
            KeySetupView(showsClose: true)
        }
    }
}

struct KeySetupView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    var showsClose = false
    @State private var key = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Spacer(minLength: 64)

                    Text("Moly")
                        .font(.system(.largeTitle, design: .serif, weight: .bold))
                        .foregroundStyle(MolyTheme.ink)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("连接 DeepSeek")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MolyTheme.ink)
                        Text("规划内容会发送给 DeepSeek；API Key 只保存在这台 iPhone 的 Keychain 中。")
                            .font(.body)
                            .foregroundStyle(MolyTheme.muted)
                            .lineSpacing(5)
                    }

                    SecureField("DeepSeek API Key", text: $key)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .molyInputSurface()

                    Button {
                        Task {
                            await store.connectAPIKey(key)
                            if store.hasAPIKey, showsClose { dismiss() }
                        }
                    } label: {
                        if store.isConnectingKey {
                            ProgressView().tint(.white)
                        } else {
                            Label("连接", systemImage: "link")
                        }
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(key.trimmed.isEmpty || store.isConnectingKey)
                    .opacity(key.trimmed.isEmpty ? 0.45 : 1)

                    Link(destination: URL(string: "https://platform.deepseek.com/api_keys")!) {
                        Label("获取 API Key", systemImage: "arrow.up.right")
                            .font(.body.weight(.medium))
                    }
                    .foregroundStyle(MolyTheme.blue)

                    Spacer(minLength: 40)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(MolyBackground())
            .toolbar {
                if showsClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
        }
    }
}

struct GoalInputView: View {
    @EnvironmentObject private var store: AppStore
    @State private var intent: String
    @State private var showMenu = false
    @FocusState private var isFocused: Bool

    init(initialIntent: String) {
        _intent = State(initialValue: initialIntent)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Spacer(minLength: 32)

                    Text("你现在真正想推进什么？")
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .foregroundStyle(MolyTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $intent)
                            .font(.title3)
                            .scrollContentBackground(.hidden)
                            .focused($isFocused)
                            .frame(minHeight: 190, maxHeight: 280)
                            .padding(12)
                            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                            .overlay {
                                RoundedRectangle(cornerRadius: MolyTheme.radius)
                                    .stroke(isFocused ? MolyTheme.green : MolyTheme.line, lineWidth: 1)
                            }
                        if intent.isEmpty {
                            Text("写下真实意图")
                                .foregroundStyle(MolyTheme.muted.opacity(0.7))
                                .padding(.horizontal, 18)
                                .padding(.vertical, 20)
                                .allowsHitTesting(false)
                        }
                    }

                    Button {
                        Task { await store.beginGoal(intent) }
                    } label: {
                        Label("开始规划", systemImage: "arrow.right")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(intent.trimmed.isEmpty)
                    .opacity(intent.trimmed.isEmpty ? 0.45 : 1)

                    Spacer(minLength: 32)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(MolyBackground())
            .onAppear { isFocused = true }
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .sheet(isPresented: $showMenu) { MenuView() }
        }
    }
}

struct ClarificationView: View {
    @EnvironmentObject private var store: AppStore
    let question: PlanningQuestion
    @State private var answer = ""
    @State private var showMenu = false
    @FocusState private var isAnswerFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text("问题 \(question.attempt) / 3")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MolyTheme.blue)
                        .padding(.top, 32)

                    Text(question.prompt)
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .foregroundStyle(MolyTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    if !question.options.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(question.options, id: \.self) { option in
                                Button(option) {
                                    Task { await store.answerQuestion(option) }
                                }
                                .buttonStyle(MolyOptionButtonStyle())
                            }
                        }

                        Text("以上都不是？写下自己的回答")
                            .font(.caption)
                            .foregroundStyle(MolyTheme.muted)
                    }

                    TextField("写下回答", text: $answer, axis: .vertical)
                        .lineLimit(3...7)
                        .focused($isAnswerFocused)
                        .molyInputSurface()

                    Button {
                        Task { await store.answerQuestion(answer) }
                    } label: {
                        Label("继续", systemImage: "arrow.right")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(answer.trimmed.isEmpty)
                    .opacity(answer.trimmed.isEmpty ? 0.45 : 1)

                    if store.activeGoal?.status == .draft {
                        Button("保存为想法") {
                            Task { await store.saveDraftAsIdea() }
                        }
                        .buttonStyle(MolySecondaryButtonStyle())
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 36)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .background(MolyBackground())
            .onAppear {
                // 有选项时点选项即可，不抢键盘。
                if question.options.isEmpty { isAnswerFocused = true }
            }
            .navigationTitle("澄清目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .sheet(isPresented: $showMenu) { MenuView() }
        }
    }
}

struct PlanConfirmationView: View {
    @EnvironmentObject private var store: AppStore
    let proposal: PlanProposal
    @State private var showCorrection = false
    @State private var showMenu = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    Text("确认方向")
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .foregroundStyle(MolyTheme.ink)
                        .padding(.top, 26)

                    PlanSection(title: "目标", text: proposal.goal.desiredOutcome)

                    VStack(alignment: .leading, spacing: 12) {
                        MolySectionTitle("成功标准")
                        ForEach(proposal.goal.successCriteria, id: \.self) { criterion in
                            Label(criterion, systemImage: "checkmark.circle")
                                .foregroundStyle(MolyTheme.ink)
                        }
                    }

                    if !proposal.goal.hardConstraints.isEmpty || !proposal.assumptions.isEmpty {
                        Divider().overlay(MolyTheme.line)
                        VStack(alignment: .leading, spacing: 12) {
                            MolySectionTitle("约束与假设")
                            ForEach(proposal.goal.hardConstraints, id: \.self) { item in
                                Label(item, systemImage: "lock")
                            }
                            ForEach(proposal.assumptions, id: \.self) { item in
                                Label(item, systemImage: "questionmark.circle")
                            }
                        }
                        .foregroundStyle(MolyTheme.ink)
                    }

                    Divider().overlay(MolyTheme.line)

                    VStack(alignment: .leading, spacing: 18) {
                        MolySectionTitle("阶段方向")
                        ForEach(Array(proposal.milestones.enumerated()), id: \.element.id) { index, milestone in
                            HStack(alignment: .top, spacing: 14) {
                                Text("\(index + 1)")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .background(index == 0 ? MolyTheme.green : MolyTheme.muted)
                                    .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(milestone.outcome)
                                        .font(.body.weight(.semibold))
                                    Text(milestone.exitCriteria)
                                        .font(.subheadline)
                                        .foregroundStyle(MolyTheme.muted)
                                }
                            }
                        }
                    }

                    Divider().overlay(MolyTheme.line)
                    PlanSection(title: "规划理由", text: proposal.rationale)

                    Button {
                        Task { await store.confirmPlan() }
                    } label: {
                        Label("确认方向", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())

                    Button("指出一处错误") { showCorrection = true }
                        .buttonStyle(MolySecondaryButtonStyle())
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(MolyBackground())
            .navigationTitle("计划")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .sheet(isPresented: $showCorrection) {
                PlanningCorrectionView()
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showMenu) { MenuView() }
        }
    }
}

struct PlanningLoadingView: View {
    @EnvironmentObject private var store: AppStore
    let title: String

    var body: some View {
        VStack(spacing: 22) {
            ProgressView()
                .controlSize(.large)
                .tint(MolyTheme.green)
            Text(title)
                .font(.system(.title2, design: .serif, weight: .semibold))
                .foregroundStyle(MolyTheme.ink)
            Text("深度思考中，可能需要半分钟左右。")
                .font(.footnote)
                .foregroundStyle(MolyTheme.muted)
            Button("取消") { store.cancelPlanning() }
                .buttonStyle(MolySecondaryButtonStyle())
                .frame(maxWidth: 220)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MolyBackground())
    }
}

struct InterruptedPlanningView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showKeySetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            Image(systemName: "arrow.clockwise.circle")
                .font(.system(size: 34))
                .foregroundStyle(MolyTheme.amber)
            Text("上次规划未完成")
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(MolyTheme.ink)
            Text("已输入的内容仍在本机。")
                .foregroundStyle(MolyTheme.muted)

            if store.hasAPIKey {
                Button {
                    Task { await store.retryPendingPlanning() }
                } label: {
                    Label("继续", systemImage: "arrow.clockwise")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
            } else {
                Button("重新连接 DeepSeek") { showKeySetup = true }
                    .buttonStyle(MolyPrimaryButtonStyle())
            }

            Button("取消这次规划") {
                Task { await store.abandonPendingPlanning() }
            }
            .buttonStyle(MolySecondaryButtonStyle())
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(MolyBackground())
        .sheet(isPresented: $showKeySetup) {
            KeySetupView(showsClose: true)
        }
    }
}

private enum ActionSheet: String, Identifiable {
    case menu
    case detail
    case result
    case later
    case stuck

    var id: String { rawValue }
}

struct CurrentActionView: View {
    let action: PlannedAction
    @State private var sheet: ActionSheet?

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    Text(action.instruction)
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                        .foregroundStyle(MolyTheme.ink)
                        .lineSpacing(7)
                        .frame(maxWidth: 620, alignment: .leading)
                        .frame(minHeight: max(320, proxy.size.height * 0.68), alignment: .center)
                        .padding(.horizontal, 28)
                        .frame(maxWidth: .infinity)
                }
            }
            .background(MolyBackground())
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    Button { sheet = .result } label: {
                        Label("记录结果", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())

                    HStack(spacing: 12) {
                        Button { sheet = .later } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "clock")
                                Text("稍后")
                                    .font(.caption2.weight(.medium))
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(MolyIconButtonStyle())
                        .accessibilityLabel("稍后")
                        .help("稍后")

                        Button { sheet = .stuck } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "exclamationmark.bubble")
                                Text("卡住")
                                    .font(.caption2.weight(.medium))
                            }
                            .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(MolyWarningIconButtonStyle())
                        .accessibilityLabel("卡住")
                        .help("卡住")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .background(.regularMaterial)
                .overlay(alignment: .top) {
                    Rectangle().fill(MolyTheme.line).frame(height: 1)
                }
            }
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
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
            .sheet(item: $sheet) { item in
                switch item {
                case .menu:
                    MenuView()
                case .detail:
                    ActionDetailView(action: action)
                case .result:
                    ResultEntryView(action: action)
                        .presentationDetents([.large])
                case .later:
                    LaterView(action: action)
                        .presentationDetents([.large])
                case .stuck:
                    StuckView()
                        .presentationDetents([.medium, .large])
                }
            }
        }
    }
}

struct ResultEntryView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let action: PlannedAction
    @State private var summary = ""
    @State private var references = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    PlanSection(title: "需要留下", text: action.evidenceRequirement)

                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle("真实结果")
                        TextEditor(text: $summary)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 150)
                            .padding(12)
                            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                            .molyStroke()
                    }

                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle("引用（可选，每行一个）")
                        TextField("URL、文件路径或其他标识", text: $references, axis: .vertical)
                            .lineLimit(2...6)
                            .molyInputSurface()
                    }

                    Button {
                        let items = references
                            .split(whereSeparator: \.isNewline)
                            .map(String.init)
                        Task {
                            // 保存失败时保留已写内容，原地展示错误。
                            if await store.recordResult(summary: summary, references: items) {
                                dismiss()
                            }
                        }
                    } label: {
                        Label("保存结果", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(summary.trimmed.isEmpty)
                    .opacity(summary.trimmed.isEmpty ? 0.45 : 1)
                }
                .padding(20)
            }
            .background(MolyBackground())
            .navigationTitle("记录结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct LaterView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let action: PlannedAction
    @State private var mode = 0
    @State private var reminderDate = Date().addingTimeInterval(2 * 60 * 60)
    @State private var resumeNote = ""
    @State private var context = ""
    @State private var wantsReminder = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Picker("状态", selection: $mode) {
                        Text("尚未开始").tag(0)
                        Text("已经开始").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if mode == 0 {
                        if action.deferCount == 0 {
                            DatePicker(
                                "提醒时间",
                                selection: $reminderDate,
                                in: Date()...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .datePickerStyle(.graphical)

                            Button {
                                Task {
                                    if await store.deferCurrentAction(until: reminderDate) {
                                        dismiss()
                                    }
                                }
                            } label: {
                                Label("放到稍后", systemImage: "clock")
                            }
                            .buttonStyle(MolyPrimaryButtonStyle())
                        } else {
                            Text("补充新的时间、场景或规划信息")
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(MolyTheme.ink)
                            TextField("这次发生了什么变化？", text: $context, axis: .vertical)
                                .lineLimit(3...7)
                                .molyInputSurface()
                            Button {
                                Task {
                                    if await store.reviseRepeatedDeferral(context) {
                                        dismiss()
                                    }
                                }
                            } label: {
                                Label("重新规划", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .buttonStyle(MolyPrimaryButtonStyle())
                            .disabled(context.trimmed.isEmpty)
                        }
                    } else {
                        Text("下次从哪里继续？")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MolyTheme.ink)
                        TextField("留下具体恢复位置", text: $resumeNote, axis: .vertical)
                            .lineLimit(3...7)
                            .molyInputSurface()
                        Toggle("安排一次提醒", isOn: $wantsReminder)
                        if wantsReminder {
                            DatePicker(
                                "提醒时间",
                                selection: $reminderDate,
                                in: Date()...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                        }
                        Button {
                            Task {
                                if await store.pauseCurrentAction(
                                    resumeNote: resumeNote,
                                    remindAt: wantsReminder ? reminderDate : nil
                                ) {
                                    dismiss()
                                }
                            }
                        } label: {
                            Label("保存暂停位置", systemImage: "pause")
                        }
                        .buttonStyle(MolyPrimaryButtonStyle())
                        .disabled(resumeNote.trimmed.isEmpty)
                    }
                }
                .padding(20)
            }
            .background(MolyBackground())
            .navigationTitle("稍后")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct StuckView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 22) {
                Text("什么阻止了你继续？")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                TextEditor(text: $reason)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .focused($isFocused)
                    .frame(minHeight: 150)
                    .padding(12)
                    .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                    .molyStroke()
                Button {
                    Task {
                        if await store.submitStuck(reason) {
                            dismiss()
                        }
                    }
                } label: {
                    Label("处理卡点", systemImage: "arrow.right")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(reason.trimmed.isEmpty)
                Spacer()
            }
            .padding(20)
            .background(MolyBackground())
            .onAppear { isFocused = true }
            .navigationTitle("卡住")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct ResumeActionView: View {
    @EnvironmentObject private var store: AppStore
    let action: PlannedAction
    @State private var showMenu = false
    @State private var showDetail = false

    private var instruction: String {
        if action.status == .paused {
            return "从“\(action.resumeNote)”继续。"
        }
        if let date = action.deferredUntil {
            return "在 \(date.formatted(date: .abbreviated, time: .shortened)) 后继续这一步。"
        }
        return action.instruction
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                Spacer()
                Text(instruction)
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                    .lineSpacing(7)
                Spacer()
                Button {
                    Task { await store.resumeCurrentAction() }
                } label: {
                    Label("现在继续", systemImage: "play")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(MolyBackground())
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showDetail = true } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("行动详情")
                }
            }
            .sheet(isPresented: $showMenu) { MenuView() }
            .sheet(isPresented: $showDetail) { ActionDetailView(action: action) }
        }
    }
}

struct QuietStateView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showMenu = false
    @State private var showReminder = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                Spacer()
                Text(store.snapshot.quietMessage ?? "现在没有需要处理的行动。")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                    .lineSpacing(7)
                Spacer()
                Button {
                    Task { await store.planNextAction() }
                } label: {
                    Label("规划下一步", systemImage: "arrow.right")
                }
                .buttonStyle(MolyPrimaryButtonStyle())

                Button { showReminder = true } label: {
                    Label("设置回来规划提醒", systemImage: "clock.badge")
                }
                .buttonStyle(MolySecondaryButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(MolyBackground())
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .sheet(isPresented: $showMenu) { MenuView() }
            .sheet(isPresented: $showReminder) {
                PlanningReminderView()
                    .presentationDetents([.medium])
            }
        }
    }
}

struct PlanningReminderView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date().addingTimeInterval(24 * 60 * 60)

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                DatePicker(
                    "回来规划",
                    selection: $date,
                    in: Date()...,
                    displayedComponents: [.date, .hourAndMinute]
                )
                .datePickerStyle(.graphical)
                Button {
                    Task {
                        await store.schedulePlanningReminder(at: date)
                        dismiss()
                    }
                } label: {
                    Label("设置一次提醒", systemImage: "clock")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
            }
            .padding(20)
            .background(MolyBackground())
            .navigationTitle("规划提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct PlanningBoundaryView: View {
    @EnvironmentObject private var store: AppStore
    let boundary: PlanningBoundary
    @State private var showCorrection = false
    @State private var showMenu = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                Spacer()
                Text(boundary.title)
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                Text(boundary.message)
                    .font(.title3)
                    .foregroundStyle(MolyTheme.muted)
                    .lineSpacing(6)

                if !boundary.missingInformation.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(boundary.missingInformation, id: \.self) { item in
                            Label(item, systemImage: "questionmark.circle")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(MolyTheme.muted)
                }
                Spacer()

                switch boundary.kind {
                case .goalCompleteCandidate:
                    Button {
                        Task { await store.confirmGoalCompletion() }
                    } label: {
                        Label("确认目标完成", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    Button("还没有完成") {
                        Task { await store.dismissBoundary() }
                    }
                    .buttonStyle(MolySecondaryButtonStyle())
                case .horizonComplete:
                    Button {
                        Task { await store.assessGoalCompletion() }
                    } label: {
                        Label("判断目标是否完成", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    Button("修订下一段方向") { showCorrection = true }
                        .buttonStyle(MolySecondaryButtonStyle())
                case .cannotPlan:
                    Button("修改规划信息") { showCorrection = true }
                        .buttonStyle(MolyPrimaryButtonStyle())
                    Button("保留现状") {
                        Task { await store.dismissBoundary() }
                    }
                    .buttonStyle(MolySecondaryButtonStyle())
                }
            }
            .padding(24)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .background(MolyBackground())
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showMenu = true } label: {
                        Image(systemName: "line.3.horizontal")
                    }
                    .accessibilityLabel("菜单")
                }
            }
            .sheet(isPresented: $showCorrection) { PlanningCorrectionView() }
            .sheet(isPresented: $showMenu) { MenuView() }
        }
    }
}

struct PlanningCorrectionView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var correction = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("哪一处需要改？")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                TextEditor(text: $correction)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 160)
                    .padding(12)
                    .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                    .molyStroke()
                Button {
                    Task {
                        if await store.requestPlanRevision(correction) {
                            dismiss()
                        }
                    }
                } label: {
                    Label("重新规划", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(correction.trimmed.isEmpty)
                Spacer()
            }
            .padding(20)
            .background(MolyBackground())
            .navigationTitle("规划纠正")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct ActionDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let action: PlannedAction
    @State private var instruction: String
    @State private var evidenceRequirement: String
    @State private var minutes: Int
    @State private var showCorrection = false

    init(action: PlannedAction) {
        self.action = action
        _instruction = State(initialValue: action.instruction)
        _evidenceRequirement = State(initialValue: action.evidenceRequirement)
        _minutes = State(initialValue: action.estimatedMinutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PlanSection(title: "目标", text: store.activeGoal?.displayTitle ?? "")
                    PlanSection(title: "当前阶段", text: store.plan?.activeMilestone?.outcome ?? "")
                    PlanSection(title: "为什么现在做", text: action.whyNow)
                    PlanSection(title: "规划理由", text: action.rationale)

                    if !action.assumptions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            MolySectionTitle("假设")
                            ForEach(action.assumptions, id: \.self) { item in
                                Label(item, systemImage: "questionmark.circle")
                            }
                        }
                    }

                    Divider().overlay(MolyTheme.line)

                    VStack(alignment: .leading, spacing: 14) {
                        MolySectionTitle("行动")
                        TextField("行动指令", text: $instruction, axis: .vertical)
                            .lineLimit(2...5)
                            .molyInputSurface()
                        MolySectionTitle("证据要求")
                        TextField("证据要求", text: $evidenceRequirement, axis: .vertical)
                            .lineLimit(2...5)
                            .molyInputSurface()
                        Stepper("预计 \(minutes) 分钟", value: $minutes, in: 5...15)
                    }

                    if !action.references.isEmpty {
                        Divider().overlay(MolyTheme.line)
                        VStack(alignment: .leading, spacing: 10) {
                            MolySectionTitle("引用")
                            ForEach(action.references, id: \.self) { reference in
                                if let url = URL(string: reference),
                                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                                    Link(destination: url) {
                                        Label(reference, systemImage: "arrow.up.right.square")
                                            .lineLimit(2)
                                    }
                                } else {
                                    ShareLink(item: reference) {
                                        Label(reference, systemImage: "square.and.arrow.up")
                                            .lineLimit(2)
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        Task {
                            if await store.updateCurrentAction(
                                instruction: instruction,
                                evidenceRequirement: evidenceRequirement,
                                estimatedMinutes: minutes
                            ) {
                                dismiss()
                            }
                        }
                    } label: {
                        Label("保存修改", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())

                    Button("纠正规划方向") { showCorrection = true }
                        .buttonStyle(MolySecondaryButtonStyle())
                }
                .padding(20)
                .padding(.bottom, 24)
            }
            .background(MolyBackground())
            .navigationTitle("行动详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showCorrection) { PlanningCorrectionView() }
        }
    }
}

struct MenuView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var showCapture = false
    @State private var confirmPauseGoal = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { showCapture = true } label: {
                        Label("捕获想法", systemImage: "plus")
                    }

                    NavigationLink {
                        InboxView()
                    } label: {
                        Label("想法箱", systemImage: "tray")
                    }
                }

                if store.activeGoal != nil {
                    Section("当前目标") {
                        NavigationLink {
                            PlanDetailsView()
                        } label: {
                            Label("计划详情", systemImage: "map")
                        }
                        Button {
                            confirmPauseGoal = true
                        } label: {
                            Label("暂停目标", systemImage: "pause")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        GoalArchiveView()
                    } label: {
                        Label("暂停与完成", systemImage: "archivebox")
                    }
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("记录", systemImage: "clock.arrow.circlepath")
                    }
                }

                Section {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(MolyBackground())
            .navigationTitle("Moly")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showCapture) { CaptureIdeaView() }
            .alert("暂停当前目标？", isPresented: $confirmPauseGoal) {
                Button("取消", role: .cancel) {}
                Button("暂停") {
                    Task {
                        await store.pauseActiveGoal()
                        dismiss()
                    }
                }
            } message: {
                Text("计划、行动与记录会完整保留，已安排的提醒会取消。")
            }
        }
    }
}

struct CaptureIdeaView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("记下想法")
                    .font(.system(.title, design: .serif, weight: .semibold))
                    .foregroundStyle(MolyTheme.ink)
                TextEditor(text: $text)
                    .font(.title3)
                    .scrollContentBackground(.hidden)
                    .focused($isFocused)
                    .frame(minHeight: 190)
                    .padding(12)
                    .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                    .molyStroke()
                Button {
                    Task {
                        if await store.captureIdea(text) {
                            dismiss()
                        }
                    }
                } label: {
                    Label("保存", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
                .disabled(text.trimmed.isEmpty)
                Spacer()
            }
            .padding(20)
            .background(MolyBackground())
            .onAppear { isFocused = true }
            .navigationTitle("捕获想法")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct InboxView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedIdea: InboxIdea?

    var body: some View {
        List {
            if store.snapshot.inboxIdeas.isEmpty {
                ContentUnavailableView("想法箱为空", systemImage: "tray")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.snapshot.inboxIdeas) { idea in
                    Button {
                        selectedIdea = idea
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(idea.text)
                                .foregroundStyle(MolyTheme.ink)
                                .multilineTextAlignment(.leading)
                            Text(idea.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(MolyTheme.muted)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { await store.deleteIdea(idea.id) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(MolyBackground())
        .navigationTitle("想法箱")
        .alert("开始规划这个想法？", isPresented: Binding(
            get: { selectedIdea != nil },
            set: { if !$0 { selectedIdea = nil } }
        )) {
            Button("取消", role: .cancel) { selectedIdea = nil }
            Button("开始") {
                guard let idea = selectedIdea else { return }
                selectedIdea = nil
                Task { await store.startIdea(idea.id) }
            }
        } message: {
            if store.activeGoal != nil {
                Text("当前目标会先完整暂停。")
            }
        }
    }
}

struct PlanDetailsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showCorrection = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let goal = store.activeGoal {
                    PlanSection(title: "目标", text: goal.desiredOutcome)
                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle("成功标准")
                        ForEach(goal.successCriteria, id: \.self) { item in
                            Label(item, systemImage: "checkmark.circle")
                        }
                    }
                }
                if let plan = store.plan {
                    Divider().overlay(MolyTheme.line)
                    VStack(alignment: .leading, spacing: 16) {
                        MolySectionTitle("阶段")
                        ForEach(plan.milestones) { milestone in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: milestone.status == .completed
                                    ? "checkmark.circle.fill"
                                    : milestone.status == .active
                                        ? "circle.inset.filled"
                                        : "circle")
                                    .foregroundStyle(milestone.status == .active ? MolyTheme.green : MolyTheme.muted)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(milestone.outcome).fontWeight(.semibold)
                                    Text(milestone.exitCriteria)
                                        .font(.subheadline)
                                        .foregroundStyle(MolyTheme.muted)
                                }
                            }
                        }
                    }
                }
                Button("纠正规划方向") { showCorrection = true }
                    .buttonStyle(MolySecondaryButtonStyle())
                Button {
                    Task { await store.assessGoalCompletion() }
                } label: {
                    Label("判断目标是否完成", systemImage: "checkmark.circle")
                }
                .buttonStyle(MolyPrimaryButtonStyle())
            }
            .padding(20)
        }
        .background(MolyBackground())
        .navigationTitle("计划详情")
        .sheet(isPresented: $showCorrection) { PlanningCorrectionView() }
    }
}

struct GoalArchiveView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        List {
            if store.snapshot.archivedGoals.isEmpty {
                ContentUnavailableView("暂无归档目标", systemImage: "archivebox")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.snapshot.archivedGoals) { archive in
                    NavigationLink {
                        ArchivedGoalDetailView(archive: archive)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(archive.goal.displayTitle)
                                .foregroundStyle(MolyTheme.ink)
                                .multilineTextAlignment(.leading)
                            Text(archive.goal.status == .paused ? "已暂停" : "已完成")
                                .font(.caption)
                                .foregroundStyle(archive.goal.status == .paused ? MolyTheme.amber : MolyTheme.green)
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(MolyBackground())
        .navigationTitle("暂停与完成")
    }
}

/// 归档目标只读详情：完整展示保留的目标、阶段与记录；暂停目标可从这里恢复。
struct ArchivedGoalDetailView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let archive: GoalArchive
    @State private var confirmResume = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PlanSection(title: "目标", text: archive.goal.displayTitle)

                if !archive.goal.successCriteria.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle("成功标准")
                        ForEach(archive.goal.successCriteria, id: \.self) { item in
                            Label(item, systemImage: "checkmark.circle")
                                .foregroundStyle(MolyTheme.ink)
                        }
                    }
                }

                if let plan = archive.plan {
                    Divider().overlay(MolyTheme.line)
                    VStack(alignment: .leading, spacing: 16) {
                        MolySectionTitle("阶段")
                        ForEach(plan.milestones) { milestone in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: milestone.status == .completed
                                    ? "checkmark.circle.fill"
                                    : milestone.status == .active
                                        ? "circle.inset.filled"
                                        : "circle")
                                    .foregroundStyle(milestone.status == .active ? MolyTheme.green : MolyTheme.muted)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(milestone.outcome).fontWeight(.semibold)
                                    Text(milestone.exitCriteria)
                                        .font(.subheadline)
                                        .foregroundStyle(MolyTheme.muted)
                                }
                            }
                        }
                    }
                }

                if !archive.evidence.isEmpty {
                    Divider().overlay(MolyTheme.line)
                    VStack(alignment: .leading, spacing: 10) {
                        MolySectionTitle("记录")
                        ForEach(archive.evidence) { evidence in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(evidence.summary)
                                    .foregroundStyle(MolyTheme.ink)
                                Text(evidence.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(MolyTheme.muted)
                            }
                        }
                    }
                }

                if archive.goal.status == .paused {
                    Button {
                        confirmResume = true
                    } label: {
                        Label("恢复这个目标", systemImage: "play")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                }
            }
            .padding(20)
        }
        .background(MolyBackground())
        .navigationTitle(archive.goal.status == .paused ? "已暂停目标" : "已完成目标")
        .navigationBarTitleDisplayMode(.inline)
        .alert("恢复这个目标？", isPresented: $confirmResume) {
            Button("取消", role: .cancel) {}
            Button("恢复") {
                Task {
                    await store.resumeArchivedGoal(archive.id)
                    dismiss()
                }
            }
        } message: {
            if store.activeGoal != nil {
                Text("当前目标会先完整暂停。")
            }
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var store: AppStore
    @State private var editing: Evidence?

    /// 已被后续纠正覆盖的记录。
    private var correctedIDs: Set<UUID> {
        Set(store.snapshot.evidence.compactMap(\.correctionOf))
    }

    var body: some View {
        List {
            if store.snapshot.evidence.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "clock.arrow.circlepath")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(store.snapshot.evidence.reversed()) { evidence in
                    Button {
                        editing = evidence
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(evidence.summary)
                                .foregroundStyle(MolyTheme.ink)
                                .multilineTextAlignment(.leading)
                            HStack(spacing: 8) {
                                Text(evidence.createdAt.formatted(date: .abbreviated, time: .shortened))
                                if evidence.correctionOf != nil {
                                    Text("纠正")
                                        .foregroundStyle(MolyTheme.blue)
                                } else if correctedIDs.contains(evidence.id) {
                                    Text("已被纠正")
                                        .foregroundStyle(MolyTheme.amber)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(MolyTheme.muted)
                            ForEach(evidence.references, id: \.self) { reference in
                                Text(reference)
                                    .font(.caption)
                                    .foregroundStyle(MolyTheme.blue)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(MolyBackground())
        .navigationTitle("记录")
        .sheet(item: $editing) { evidence in
            EvidenceEditorView(evidence: evidence)
                .presentationDetents([.large])
        }
    }
}

/// 未被规划器消费的证据可直接修改；已消费的只能追加一条指向原记录的纠正。
struct EvidenceEditorView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let evidence: Evidence
    @State private var summary: String
    @State private var references: String

    private var isEditable: Bool { evidence.consumedAt == nil }

    init(evidence: Evidence) {
        self.evidence = evidence
        _summary = State(initialValue: evidence.summary)
        _references = State(initialValue: evidence.references.joined(separator: "\n"))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !isEditable {
                        Text("这条记录已被规划使用，不能改写；请补充一条纠正，原记录会保留。")
                            .font(.footnote)
                            .foregroundStyle(MolyTheme.muted)
                    }

                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle(isEditable ? "真实结果" : "纠正内容")
                        TextEditor(text: $summary)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 130)
                            .padding(12)
                            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
                            .molyStroke()
                    }

                    VStack(alignment: .leading, spacing: 9) {
                        MolySectionTitle("引用（可选，每行一个）")
                        TextField("URL、文件路径或其他标识", text: $references, axis: .vertical)
                            .lineLimit(2...6)
                            .molyInputSurface()
                    }

                    Button {
                        let items = references
                            .split(whereSeparator: \.isNewline)
                            .map(String.init)
                        Task {
                            let saved = isEditable
                                ? await store.editPendingEvidence(
                                    id: evidence.id, summary: summary, references: items)
                                : await store.correctEvidence(
                                    id: evidence.id, summary: summary, references: items)
                            if saved { dismiss() }
                        }
                    } label: {
                        Label(isEditable ? "保存修改" : "追加纠正", systemImage: "checkmark")
                    }
                    .buttonStyle(MolyPrimaryButtonStyle())
                    .disabled(summary.trimmed.isEmpty)
                    .opacity(summary.trimmed.isEmpty ? 0.45 : 1)
                }
                .padding(20)
            }
            .background(MolyBackground())
            .navigationTitle(isEditable ? "编辑记录" : "纠正记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.openURL) private var openURL
    @State private var showKeySetup = false
    @State private var constraints = ""
    @State private var showImporter = false
    @State private var confirmDeleteData = false
    @State private var confirmDeleteKey = false
    @State private var jsonURL: URL?
    @State private var markdownURL: URL?

    var body: some View {
        List {
            Section("DeepSeek") {
                HStack {
                    Label(store.hasAPIKey ? "已连接" : "未连接", systemImage: store.hasAPIKey ? "checkmark.circle" : "xmark.circle")
                    Spacer()
                    Button(store.hasAPIKey ? "重新配置" : "连接") { showKeySetup = true }
                }
                if store.hasAPIKey {
                    Button("删除 API Key", role: .destructive) { confirmDeleteKey = true }
                }
            }

            Section("通知") {
                LabeledContent("权限", value: notificationStatusText)
                if store.notificationStatus == .notDetermined {
                    Button("开启通知") {
                        Task { await store.requestNotificationPermission() }
                    }
                } else if store.notificationStatus == .denied {
                    Button("前往系统设置开启") {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        openURL(url)
                    }
                }
            }

            Section("全局规划约束") {
                TextEditor(text: $constraints)
                    .frame(minHeight: 110)
                Text("每行一条约束，保存后随规划请求一起发送。")
                    .font(.caption)
                    .foregroundStyle(MolyTheme.muted)
                Button("保存约束") {
                    Task {
                        await store.updateGlobalConstraints(
                            constraints.split(whereSeparator: \.isNewline).map(String.init)
                        )
                    }
                }
            }

            Section("数据") {
                if let jsonURL {
                    ShareLink(item: jsonURL) {
                        Label("导出全部 JSON", systemImage: "square.and.arrow.up")
                    }
                }
                if let markdownURL, store.activeGoal != nil {
                    ShareLink(item: markdownURL) {
                        Label("导出当前目标 Markdown", systemImage: "doc.text")
                    }
                }
                Button { showImporter = true } label: {
                    Label("从 JSON 恢复", systemImage: "square.and.arrow.down")
                }
                Button("永久删除规划数据", role: .destructive) { confirmDeleteData = true }
            }

            Section("隐私") {
                Text("目标、计划、行动与记录以本机数据为准。只有本次规划需要的当前上下文会发送给 DeepSeek；Moly 不包含遥测、广告或远程日志。")
                    .font(.footnote)
                    .foregroundStyle(MolyTheme.muted)
            }
        }
        .scrollContentBackground(.hidden)
        .background(MolyBackground())
        .navigationTitle("设置")
        .onAppear {
            constraints = store.snapshot.preferences.globalConstraints.joined(separator: "\n")
            refreshExportFiles()
        }
        .onChange(of: store.snapshot.contextVersion) { _, _ in
            // 数据变化后重新生成导出文件，避免分享过期内容。
            refreshExportFiles()
        }
        .sheet(isPresented: $showKeySetup) { KeySetupView(showsClose: true) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            guard case let .success(url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                Task { await store.restoreJSONData(data) }
            }
        }
        .alert("删除 API Key？", isPresented: $confirmDeleteKey) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await store.deleteAPIKey() } }
        } message: {
            Text("规划数据不会被删除。")
        }
        .alert("永久删除规划数据？", isPresented: $confirmDeleteData) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                Task { await store.deleteAllPlanningData() }
            }
        } message: {
            Text("目标、计划、行动、记录和想法将无法恢复。API Key 会保留。")
        }
    }

    private var notificationStatusText: String {
        switch store.notificationStatus {
        case .authorized, .provisional, .ephemeral:
            return "已允许"
        case .denied:
            return "已拒绝"
        case .notDetermined:
            return "未请求"
        @unknown default:
            return "未知"
        }
    }

    private func refreshExportFiles() {
        do {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("MolyExports", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let json = directory.appendingPathComponent("moly-backup.json")
            try store.exportJSONData().write(to: json, options: .atomic)
            jsonURL = json

            if store.activeGoal != nil {
                let markdown = directory.appendingPathComponent("moly-goal.md")
                try Data(store.exportActiveGoalMarkdown().utf8).write(to: markdown, options: .atomic)
                markdownURL = markdown
            }
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
}

struct PersistenceBlockedView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Spacer()
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 34))
                .foregroundStyle(MolyTheme.warning)
            Text("本地数据需要处理")
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(MolyTheme.ink)
            Text("Moly 无法验证现有文件，因此没有覆盖它。")
                .font(.title3)
                .foregroundStyle(MolyTheme.muted)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(MolyBackground())
    }
}

struct MolyBackground: View {
    var body: some View {
        MolyTheme.background.ignoresSafeArea()
    }
}

struct PlanSection: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MolySectionTitle(title)
            Text(text)
                .font(.body)
                .foregroundStyle(MolyTheme.ink)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MolySectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(MolyTheme.muted)
    }
}

struct MolyPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(MolyTheme.green, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

struct MolySecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(MolyTheme.ink)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
            .molyStroke()
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct MolyIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(MolyTheme.ink)
            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
            .molyStroke()
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct MolyWarningIconButtonStyle: ButtonStyle {
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(MolyTheme.warning)
            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
            .overlay {
                RoundedRectangle(cornerRadius: MolyTheme.radius)
                    .stroke(
                        MolyTheme.warning.opacity(contrast == .increased ? 0.8 : 0.35),
                        lineWidth: 1
                    )
            }
            .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

struct MolyOptionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
                .foregroundStyle(MolyTheme.ink)
                .multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(MolyTheme.muted)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
        .molyStroke()
        .opacity(configuration.isPressed ? 0.68 : 1)
    }
}

/// 提高对比度开启时换用更明显的描边。
private struct MolyStrokeModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius)
                .stroke(
                    contrast == .increased ? Color.primary.opacity(0.55) : MolyTheme.line,
                    lineWidth: 1
                )
        }
    }
}

private extension View {
    func molyStroke(radius: CGFloat = MolyTheme.radius) -> some View {
        modifier(MolyStrokeModifier(radius: radius))
    }

    func molyInputSurface() -> some View {
        foregroundStyle(MolyTheme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(MolyTheme.surface, in: RoundedRectangle(cornerRadius: MolyTheme.radius))
            .molyStroke()
    }
}
