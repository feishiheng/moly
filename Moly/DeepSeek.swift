import Foundation
import Security

protocol APIKeyStoring: Sendable {
    func read() async throws -> String?
    func save(_ key: String) async throws
    func delete() async throws
}

actor KeychainAPIKeyStore: APIKeyStoring {
    private let service: String
    private let account: String

    init(
        service: String = "com.moly.deepseek",
        account: String = "api-key"
    ) {
        self.service = service
        self.account = account
    }

    func read() async throws -> String? {
        var query = baseQuery
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw KeychainError(status: status)
        }
        guard let data = result as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.trimmed.isEmpty else {
            throw KeychainError.invalidData
        }
        return key
    }

    func save(_ key: String) async throws {
        let cleanKey = key.trimmed
        guard !cleanKey.isEmpty else { throw KeychainError.invalidData }

        let data = Data(cleanKey.utf8)
        var attributes = baseQuery
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let update = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainError(status: updateStatus)
            }
            return
        }
        guard addStatus == errSecSuccess else {
            throw KeychainError(status: addStatus)
        }
    }

    func delete() async throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
    }
}

enum KeychainError: LocalizedError {
    case invalidData
    case unhandledStatus(OSStatus)

    init(status: OSStatus) {
        self = .unhandledStatus(status)
    }

    var errorDescription: String? {
        switch self {
        case .invalidData:
            return "API Key 无法安全保存。"
        case let .unhandledStatus(status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
            return "Keychain 操作失败：\(detail)"
        }
    }
}

protocol APIKeyValidating: Sendable {
    func validateAPIKey(_ key: String) async throws
}

protocol DeepSeekCompleting: APIKeyValidating {
    func completion(
        apiKey: String,
        operation: PlanningOperation,
        contextJSON: String,
        repairInstruction: String?
    ) async throws -> PlannerEnvelope
}

protocol AIPlanner: Sendable {
    func clarifyGoal(_ context: GoalClarificationContext) async throws -> PlannerEnvelope
    func createOrRevisePlan(_ context: PlanRevisionContext) async throws -> PlannerEnvelope
    func chooseNextAction(_ context: NextActionContext) async throws -> PlannerEnvelope
    func handleFeedback(_ context: FeedbackContext) async throws -> PlannerEnvelope
    func assessCompletion(_ context: CompletionContext) async throws -> PlannerEnvelope
}

actor DeepSeekPlanner: AIPlanner {
    private let keyStore: any APIKeyStoring
    private let client: any DeepSeekCompleting

    init(keyStore: any APIKeyStoring, client: any DeepSeekCompleting) {
        self.keyStore = keyStore
        self.client = client
    }

    func clarifyGoal(_ context: GoalClarificationContext) async throws -> PlannerEnvelope {
        try await perform(operation: .clarifyGoal, context: context)
    }

    func createOrRevisePlan(_ context: PlanRevisionContext) async throws -> PlannerEnvelope {
        try await perform(operation: .createOrRevisePlan, context: context)
    }

    func chooseNextAction(_ context: NextActionContext) async throws -> PlannerEnvelope {
        try await perform(operation: .chooseNextAction, context: context)
    }

    func handleFeedback(_ context: FeedbackContext) async throws -> PlannerEnvelope {
        try await perform(operation: .handleFeedback, context: context)
    }

    func assessCompletion(_ context: CompletionContext) async throws -> PlannerEnvelope {
        try await perform(operation: .assessCompletion, context: context)
    }

    private func perform<Context: Encodable>(
        operation: PlanningOperation,
        context: Context
    ) async throws -> PlannerEnvelope {
        guard let apiKey = try await keyStore.read(), !apiKey.trimmed.isEmpty else {
            throw DeepSeekError.missingAPIKey
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(context)
        guard let contextJSON = String(data: data, encoding: .utf8) else {
            throw DeepSeekError.invalidRequest
        }

        var lastError: Error = DeepSeekError.invalidResponse
        for attempt in 0...1 {
            do {
                let envelope = try await client.completion(
                    apiKey: apiKey,
                    operation: operation,
                    contextJSON: contextJSON,
                    repairInstruction: attempt == 0 ? nil : Self.repairInstruction
                )
                return try envelope.validated(for: operation)
            } catch {
                lastError = error
                guard attempt == 0, Self.shouldRetry(error) else { throw error }
                if let apiError = error as? DeepSeekError, apiError.isTransient {
                    try await Task.sleep(nanoseconds: 650_000_000)
                }
            }
        }
        throw lastError
    }

    private static let repairInstruction = """
    上一次输出未通过本地契约。请只修复 JSON：确认 operation 一致、decision 合法、所有必填字段存在；行动必须是 5 到 15 分钟、只有一个结果、指令不超过 60 个汉字且证据要求非空。不要解释，不要使用 Markdown。
    """

    private static func shouldRetry(_ error: Error) -> Bool {
        if error is PlannerContractError || error is DecodingError {
            return true
        }
        guard let apiError = error as? DeepSeekError else { return false }
        return apiError.isRepairable
    }
}

struct DeepSeekClient: DeepSeekCompleting {
    static let model = "deepseek-v4-pro"

    private let baseURL: URL
    private let session: URLSession

    init(
        baseURL: URL = URL(string: "https://api.deepseek.com")!,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.session = session
    }

    func validateAPIKey(_ key: String) async throws {
        let cleanKey = key.trimmed
        guard !cleanKey.isEmpty else { throw DeepSeekError.invalidAPIKey }

        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data = try await send(request)
        let response = try JSONDecoder().decode(ModelsResponse.self, from: data)
        guard response.data.contains(where: { $0.id == Self.model }) else {
            throw DeepSeekError.modelUnavailable
        }
    }

    func completion(
        apiKey: String,
        operation: PlanningOperation,
        contextJSON: String,
        repairInstruction: String?
    ) async throws -> PlannerEnvelope {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let body = ChatRequest(
            model: Self.model,
            messages: [
                ChatMessage(role: "system", content: Self.systemPrompt),
                ChatMessage(
                    role: "user",
                    content: Self.userPrompt(
                        operation: operation,
                        contextJSON: contextJSON,
                        repairInstruction: repairInstruction
                    )
                )
            ],
            thinking: Thinking(type: "enabled"),
            reasoningEffort: "high",
            stream: false,
            responseFormat: ResponseFormat(type: "json_object"),
            maxTokens: 4_096
        )

        let encoder = JSONEncoder()
        request.httpBody = try encoder.encode(body)
        let data = try await send(request)
        let response = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let choice = response.choices.first else {
            throw DeepSeekError.invalidResponse
        }
        guard choice.finishReason == "stop" else {
            throw DeepSeekError.incompleteResponse(choice.finishReason)
        }
        guard choice.message.toolCalls?.isEmpty != false,
              let content = choice.message.content?.trimmed,
              !content.isEmpty,
              let contentData = content.data(using: .utf8) else {
            throw DeepSeekError.invalidResponse
        }

        return try JSONDecoder().decode(PlannerEnvelope.self, from: contentData)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw DeepSeekError.invalidResponse
            }
            guard (200...299).contains(http.statusCode) else {
                throw DeepSeekError(statusCode: http.statusCode)
            }
            return data
        } catch let error as DeepSeekError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            throw DeepSeekError.network(error.code)
        } catch {
            throw DeepSeekError.network(.unknown)
        }
    }

    private static let systemPrompt = """
    你是 Moly 的结构化滚动规划器。Moly 只负责把一个真实目标转换成唯一、可执行、可验证的下一步；实际执行发生在外部工具。

    严格遵守：最多一个活跃目标和一个当前行动；计划只包含 2 到 5 个结果型里程碑；行动通常需 5 到 15 分钟，只产生一个结果，使用直接祈使句并给出停止位置；完成必须要求一句结果证据；不创建任务清单、不计时、不读取外部内容、不执行工具、不安排通知；高风险医疗、法律、重大财务事项只能规划信息整理和寻求专业帮助；危险、违法、欺骗或不可逆高风险请求必须 cannotPlan。

    只输出一个 JSON 对象，不要 Markdown，不要额外文字，不要输出思考过程。所有键必须存在；不适用的 payload 字段使用 null。schemaVersion 固定为 1，operation 必须与请求一致。

    JSON 形状：
    {
      "schemaVersion": 1,
      "operation": "chooseNextAction",
      "decision": "proposeAction",
      "rationale": "简短理由",
      "assumptions": [],
      "missingInformation": [],
      "changes": [],
      "payload": {
        "question": null,
        "goal": null,
        "plan": null,
        "action": {
          "instruction": "直接行动指令",
          "evidenceRequirement": "一句可观察结果",
          "estimatedMinutes": 10,
          "whyNow": "为什么现在做",
          "references": [],
          "reminderSuggestion": null
        },
        "boundary": null,
        "completion": null
      }
    }

    goal 形状：{"intent":"", "desiredOutcome":"", "successCriteria":[""], "hardConstraints":[], "why":null, "context":null}
    plan 形状：{"milestones":[{"outcome":"", "exitCriteria":""}]}
    question 形状：{"prompt":"", "options":[], "missingField":null}
    boundary 形状：{"title":null, "message":""}
    completion 形状：{"summary":""}
    """

    private static func userPrompt(
        operation: PlanningOperation,
        contextJSON: String,
        repairInstruction: String?
    ) -> String {
        let allowed: String
        switch operation {
        case .clarifyGoal:
            allowed = "askQuestion, proposePlan, cannotPlan"
        case .createOrRevisePlan:
            allowed = "askQuestion, proposePlan, revisePlan, cannotPlan"
        case .chooseNextAction:
            allowed = "askQuestion, proposeAction, horizonComplete, goalCompleteCandidate, cannotPlan"
        case .handleFeedback:
            allowed = "askQuestion, proposeAction, revisePlan, cannotPlan"
        case .assessCompletion:
            allowed = "askQuestion, horizonComplete, goalCompleteCandidate, cannotPlan"
        }

        let repair = repairInstruction.map { "\n修复要求：\n\($0)\n" } ?? ""
        return """
        operation: \(operation.rawValue)
        允许的 decision: \(allowed)
        \(repair)
        以下是本次最小规划上下文 JSON。不要补充上下文之外的事实：
        \(contextJSON)
        """
    }
}

private struct ModelsResponse: Decodable {
    let data: [Model]

    struct Model: Decodable {
        let id: String
    }
}

private struct ChatRequest: Encodable {
    let model: String
    let messages: [ChatMessage]
    let thinking: Thinking
    let reasoningEffort: String
    let stream: Bool
    let responseFormat: ResponseFormat
    let maxTokens: Int

    enum CodingKeys: String, CodingKey {
        case model
        case messages
        case thinking
        case reasoningEffort = "reasoning_effort"
        case stream
        case responseFormat = "response_format"
        case maxTokens = "max_tokens"
    }
}

private struct ChatMessage: Codable {
    let role: String
    let content: String
}

private struct Thinking: Encodable {
    let type: String
}

private struct ResponseFormat: Encodable {
    let type: String
}

private struct ChatResponse: Decodable {
    let choices: [Choice]

    struct Choice: Decodable {
        let finishReason: String
        let message: Message

        enum CodingKeys: String, CodingKey {
            case finishReason = "finish_reason"
            case message
        }
    }

    struct Message: Decodable {
        let content: String?
        let toolCalls: [ToolCall]?

        enum CodingKeys: String, CodingKey {
            case content
            case toolCalls = "tool_calls"
        }
    }

    struct ToolCall: Decodable {
        let id: String
    }
}

enum DeepSeekError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidAPIKey
    case insufficientBalance
    case rateLimited
    case clientContract(Int)
    case serviceUnavailable
    case modelUnavailable
    case incompleteResponse(String)
    case invalidRequest
    case invalidResponse
    case network(URLError.Code)
    case http(Int)

    init(statusCode: Int) {
        switch statusCode {
        case 401:
            self = .invalidAPIKey
        case 402:
            self = .insufficientBalance
        case 429:
            self = .rateLimited
        case 400, 422:
            self = .clientContract(statusCode)
        case 500, 503:
            self = .serviceUnavailable
        default:
            self = .http(statusCode)
        }
    }

    var isTransient: Bool {
        switch self {
        case .serviceUnavailable, .network:
            return true
        default:
            return false
        }
    }

    var isRepairable: Bool {
        switch self {
        case .invalidResponse, .incompleteResponse, .serviceUnavailable, .network:
            return true
        default:
            return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先连接 DeepSeek。"
        case .invalidAPIKey:
            return "API Key 无效，请重新配置。"
        case .insufficientBalance:
            return "DeepSeek 余额不足，充值后可以继续。"
        case .rateLimited:
            return "请求过于频繁，请稍后手动重试。"
        case .clientContract:
            return "当前版本与 DeepSeek 接口不兼容，需要更新 Moly。"
        case .serviceUnavailable:
            return "DeepSeek 暂时不可用，请稍后重试。"
        case .modelUnavailable:
            return "当前规划模型不可用，需要更新 Moly。"
        case .incompleteResponse:
            return "规划响应没有完整结束，请重试。"
        case .invalidRequest:
            return "本次规划上下文无法发送。"
        case .invalidResponse:
            return "DeepSeek 返回了无法使用的规划。"
        case .network:
            return "网络不可用，已保留本次规划请求。"
        case let .http(code):
            return "DeepSeek 请求失败（\(code)）。"
        }
    }
}
