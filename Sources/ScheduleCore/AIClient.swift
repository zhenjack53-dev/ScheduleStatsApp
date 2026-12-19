import Foundation

public enum AIProviderPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case zhipu
    case deepseek
    case qwen
    case moonshot
    case custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .zhipu: return "智谱（免费）"
        case .deepseek: return "DeepSeek（推荐）"
        case .qwen: return "通义千问"
        case .moonshot: return "Kimi"
        case .custom: return "自定义"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .zhipu: return "https://open.bigmodel.cn/api/paas/v4"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .moonshot: return "https://api.moonshot.cn/v1"
        case .custom: return ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .zhipu: return "glm-4-flash"
        case .deepseek: return "deepseek-chat"
        case .qwen: return "qwen-plus"
        case .moonshot: return "moonshot-v1-8k"
        case .custom: return ""
        }
    }
}

public struct AIConfig: Codable, Equatable, Sendable {
    public var provider: String
    public var baseURL: String
    public var apiKey: String
    public var model: String

    public init(
        provider: String = AIProviderPreset.zhipu.rawValue,
        baseURL: String = AIProviderPreset.zhipu.defaultBaseURL,
        apiKey: String = "",
        model: String = AIProviderPreset.zhipu.defaultModel
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public var isConfigured: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct AIChatMessage: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let role: String // "user" | "assistant"
    public let content: String

    public init(id: UUID = UUID(), role: String, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }
}

public enum AIClientError: LocalizedError {
    case notConfigured(String)
    case invalidURL
    case apiError(String)
    case parseFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let msg): return msg
        case .invalidURL: return "大模型 API 地址无效"
        case .apiError(let msg): return msg
        case .parseFailed(let msg): return msg
        }
    }
}

public struct AIClient: Sendable {
    public init() {}

    public func testConnection(config: AIConfig) async throws -> String {
        let messages: [[String: Any]] = [
            ["role": "user", "content": "请只回复“连接成功”四个字。"]
        ]
        return try await sendRequest(config: config, modelOverride: nil, messages: messages, temperature: 0, maxTokens: 32)
    }

    public func parseBookingText(
        config: AIConfig,
        rawText: String,
        knownPhotographers: [String],
        knownMakeupArtists: [String]
    ) async throws -> [ParsedBookingDraft] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIClientError.notConfigured("请先输入或粘贴预约聊天记录")
        }
        let sysPrompt = buildBookingPrompt(knownPhotographers: knownPhotographers, knownMakeupArtists: knownMakeupArtists)
        let messages: [[String: Any]] = [
            ["role": "system", "content": sysPrompt],
            ["role": "user", "content": trimmed]
        ]
        let reply = try await sendRequest(config: config, modelOverride: nil, messages: messages, temperature: 0.1, maxTokens: 1024)
        return try parseDraftArray(from: reply)
    }

    public func parseBookingImage(
        config: AIConfig,
        imageDataURL: String,
        knownPhotographers: [String],
        knownMakeupArtists: [String]
    ) async throws -> [ParsedBookingDraft] {
        let visionModel = try resolveVisionModel(for: config)
        let prompt = buildBookingPrompt(knownPhotographers: knownPhotographers, knownMakeupArtists: knownMakeupArtists)
            + "\n请仔细阅读这张微信聊天记录/订单/转账截图里的全部文字信息（包括聊天顶部备注名、电话前后的名字、以及橙色微信转账气泡或收款记录上的金额，转账金额默认视为定金 deposit），提取预约订单并返回 JSON 数组。"

        let messages: [[String: Any]] = [
            [
                "role": "user",
                "content": [
                    ["type": "text", "text": prompt],
                    ["type": "image_url", "image_url": ["url": imageDataURL]]
                ]
            ]
        ]
        let reply = try await sendRequest(config: config, modelOverride: visionModel, messages: messages, temperature: 0.1, maxTokens: 1024)
        return try parseDraftArray(from: reply)
    }

    public func chat(
        config: AIConfig,
        question: String,
        history: [AIChatMessage],
        records: [BookingRecord]
    ) async throws -> String {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw AIClientError.notConfigured("请输入想咨询的问题") }

        let compactLines = records.prefix(260).map { r -> String in
            let remarkPart = r.combinedRemarks.isEmpty ? "" : "|注:\(r.combinedRemarks)"
            return "\(r.sheetName)|\(r.appointmentDay)|\(r.appointmentTime)|\(r.customerName)|摄:\(r.photographer.isEmpty ? "-" : r.photographer)|妆:\(r.makeupArtist.isEmpty ? "-" : r.makeupArtist)|定:\(formatNum(r.deposit))|尾:\(formatNum(r.balance))|总:\(formatNum(r.effectiveTotal))|\(r.balanceStatus)\(remarkPart)"
        }

        let sysPrompt = [
            "你是「橙月」摄影与化妆工作室的专属 AI 档期助理。当前北京时间：\(beijingNowText())。",
            "你可以帮助统计营收、定金、尾款、未结清金额、员工业绩、排班空档，也可以帮写礼貌温柔的微信提醒/催尾款/选片话术。",
            "回答请简洁清晰、条理分明；如果让写发给客人的微信话术，请直接给出可直接复制发送的文案。",
            "以下是当前档期数据（共 \(records.count) 单，已展示前 \(compactLines.count) 单）：",
            compactLines.isEmpty ? "（暂无档期数据）" : compactLines.joined(separator: "\n")
        ].joined(separator: "\n")

        var messages: [[String: Any]] = [["role": "system", "content": sysPrompt]]
        for h in history.suffix(6) {
            messages.append(["role": h.role, "content": String(h.content.prefix(1200))])
        }
        messages.append(["role": "user", "content": q])

        return try await sendRequest(config: config, modelOverride: nil, messages: messages, temperature: 0.4, maxTokens: 1024)
    }

    // MARK: - Internals

    private func resolveVisionModel(for config: AIConfig) throws -> String {
        let provider = config.provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = config.baseURL.lowercased()
        if provider == "zhipu" || base.contains("bigmodel.cn") { return "glm-4v-flash" }
        if provider == "qwen" || base.contains("dashscope.aliyuncs.com") { return "qwen-vl-plus" }
        if provider == "moonshot" || base.contains("moonshot.cn") { return "moonshot-v1-8k-vision-preview" }
        if provider == "deepseek" || base.contains("deepseek.com") {
            throw AIClientError.notConfigured("DeepSeek 暂不支持图片识别，请在「AI 大模型设置」中切换为「智谱（免费）」或「通义千问」即可免费识别聊天截图")
        }
        return config.model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func buildBookingPrompt(knownPhotographers: [String], knownMakeupArtists: [String]) -> String {
        let cleanPgs = knownPhotographers.filter { !$0.isEmpty && !$0.contains("主账号") && !$0.contains("管理员") }
        let cleanMks = knownMakeupArtists.filter { !$0.isEmpty && !$0.contains("主账号") && !$0.contains("管理员") }
        return [
            "你是「橙月」摄影与化妆工作室的智能档期录入助手。",
            "当前北京时间：\(beijingNowText())。请根据当前时间准确换算“明天 / 后天 / 本周六 / 下周三”等相对日期。",
            "已知摄影师名单（仅作纠错参考，未提及请留空）：\(cleanPgs.isEmpty ? "无" : cleanPgs.joined(separator: "、"))。",
            "已知化妆师名单（仅作纠错参考，未提及请留空）：\(cleanMks.isEmpty ? "无" : cleanMks.joined(separator: "、"))。",
            "请把内容中的一条或多条预约信息拆解为严格 JSON 数组（不要输出任何多余解释），每条订单包含字段：",
            "targetSheetName（例如 \"12月\"，必须为 \"1月\"~\"12月\" 之一）、customerName、contact、appointmentDay（统一格式如 \"12月6日\"）、appointmentTime（24小时制如 \"11:00\"）、deposit（纯数字字符串或空）、balance（纯数字字符串或空）、totalAmount（纯数字字符串，若给了定金和尾款则自动求和）、photographer（多人用 / 分隔）、makeupArtist（多人用 / 分隔）、preRemark（人数如“2位”/套餐/风格/外景等）、balanceStatus（\"已结清\" 或 \"未结清\"，默认 \"未结清\"）。",
            "重要提取规则：",
            "1. customerName（客人姓名）必须认真提取！包括真实姓名、称呼、微信昵称/网名（例如“小小鱼 13786679171”中电话前的“小小鱼”，或微信聊天顶部标题栏的客户备注名），绝不能因为像昵称/网名就留空！",
            "2. 如果聊天记录/截图中完全没有提到摄影师或化妆师，photographer 和 makeupArtist 必须填 \"\"，严禁自行猜测或随便填默认人员！",
            "3. 人数（如“2位”、“一家三口”）请写进 preRemark 备注中。",
            "4. 如果截图或聊天记录里出现转账记录/微信转账气泡/支付宝收款金额（例如“¥200.00”、“已收款 100”等），除非明确写明是“全款”或“尾款”，否则一律将该转账金额默认填入 deposit（定金）字段！",
            "5. 未提及的字段一律填空字符串 \"\"。只返回 JSON 数组。"
        ].joined(separator: "\n")
    }

    private func sendRequest(
        config: AIConfig,
        modelOverride: String?,
        messages: [[String: Any]],
        temperature: Double,
        maxTokens: Int
    ) async throws -> String {
        let cleanKey = config.apiKey.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !cleanKey.isEmpty else {
            throw AIClientError.notConfigured("尚未配置大模型 API Key，请先点击右上角「AI」进行设置")
        }
        if cleanKey.contains("...") {
            throw AIClientError.notConfigured("API Key 包含省略号，请在平台点「新建 API Key」或右侧复制图标获取完整密钥")
        }
        let model = (modelOverride ?? config.model).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw AIClientError.notConfigured("尚未填写模型名称")
        }

        var endpoint = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while endpoint.hasSuffix("/") { endpoint.removeLast() }
        guard !endpoint.isEmpty else { throw AIClientError.invalidURL }
        if !endpoint.lowercased().hasSuffix("/chat/completions") {
            endpoint += "/chat/completions"
        }
        guard let url = URL(string: endpoint) else { throw AIClientError.invalidURL }

        let safeMaxTokens = model.lowercased().contains("glm-4v") ? min(maxTokens, 1024) : maxTokens
        let bodyDict: [String: Any] = [
            "model": model,
            "messages": messages,
            "temperature": temperature,
            "max_tokens": safeMaxTokens
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIClientError.apiError("网络响应异常")
        }

        let jsonObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if http.statusCode < 200 || http.statusCode >= 300 {
            if let errObj = jsonObj?["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                throw AIClientError.apiError("大模型接口错误：\(msg)")
            }
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw AIClientError.apiError("大模型接口错误(HTTP \(http.statusCode))：\(String(raw.prefix(160)))")
        }

        guard let choices = jsonObj?["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw AIClientError.apiError("大模型未返回有效内容")
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseDraftArray(from text: String) throws -> [ParsedBookingDraft] {
        var candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let startRange = candidate.range(of: "```"),
           let endRange = candidate.range(of: "```", range: startRange.upperBound..<candidate.endIndex) {
            var inner = String(candidate[startRange.upperBound..<endRange.lowerBound])
            if inner.lowercased().hasPrefix("json") {
                inner = String(inner.dropFirst(4))
            }
            candidate = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let rawArray: [[String: Any]]
        if let data = candidate.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            rawArray = arr
        } else if let data = candidate.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            rawArray = [obj]
        } else if let lb = candidate.firstIndex(of: "["),
                  let rb = candidate.lastIndex(of: "]"),
                  lb < rb,
                  let data = String(candidate[lb...rb]).data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            rawArray = arr
        } else {
            throw AIClientError.parseFailed("AI 返回内容无法解析为订单格式，请重试")
        }

        return rawArray.map { dict in
            let sheet = str(dict["targetSheetName"]).isEmpty ? "1月" : str(dict["targetSheetName"])
            let monthNum = Int(sheet.replacingOccurrences(of: "月", with: ""))
            let dep = parseNum(dict["deposit"])
            let bal = parseNum(dict["balance"])
            var tot = parseNum(dict["totalAmount"])
            if tot == nil && (dep != nil || bal != nil) {
                let s = (dep ?? 0) + (bal ?? 0)
                if s > 0 { tot = (s * 100).rounded() / 100 }
            }
            var dayStr = str(dict["appointmentDay"])
            if dayStr.hasSuffix("号") {
                dayStr = String(dayStr.dropLast()) + "日"
            }
            let status = str(dict["balanceStatus"]) == "已结清" ? "已结清" : "未结清"
            return ParsedBookingDraft(
                monthNumber: monthNum,
                targetSheetName: sheet,
                customerName: str(dict["customerName"]),
                contact: str(dict["contact"]),
                appointmentDay: dayStr,
                appointmentTime: str(dict["appointmentTime"]),
                preRemark: str(dict["preRemark"]),
                deposit: dep,
                balance: bal,
                totalAmount: tot,
                makeupArtist: str(dict["makeupArtist"]),
                photographer: str(dict["photographer"]),
                postRemark: "",
                balanceStatus: status
            )
        }
    }

    private func str(_ val: Any?) -> String {
        if let s = val as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = val as? NSNumber { return n.stringValue }
        return ""
    }

    private func parseNum(_ val: Any?) -> Double? {
        if let n = val as? Double { return n }
        if let n = val as? Int { return Double(n) }
        if let s = val as? String {
            let cleaned = s.replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
            return Double(cleaned)
        }
        return nil
    }

    private func formatNum(_ v: Double) -> String {
        abs(v - v.rounded()) < 0.005 ? String(Int(v.rounded())) : String(format: "%.2f", v)
    }

    private func beijingNowText() -> String {
        let df = DateFormatter()
        df.timeZone = TimeZone(identifier: "Asia/Shanghai")
        df.locale = Locale(identifier: "zh_CN")
        df.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        return df.string(from: Date())
    }
}
