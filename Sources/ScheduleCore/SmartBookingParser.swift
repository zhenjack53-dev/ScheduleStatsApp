import Foundation

/// 模糊自然语言解析出的待录入订单草稿
public struct ParsedBookingDraft: Equatable, Sendable {
    public var monthNumber: Int?          // 1..12，如 1/2 -> 1
    public var targetSheetName: String    // 如 "1月"
    public var customerName: String       // 客人姓名，如 "x先生"
    public var contact: String            // 联系方式
    public var appointmentDay: String     // 预约时间（日），如 "2日"
    public var appointmentTime: String    // 预约时间（时：分），如 "12:00"
    public var preRemark: String          // 备注（前）
    public var deposit: Double?           // 定金
    public var balance: Double?           // 尾款
    public var totalAmount: Double?       // 总额（若未明说且有定金+尾款，自动求和）
    public var makeupArtist: String       // 化妆师
    public var photographer: String       // 摄影师
    public var postRemark: String         // 备注（后）
    public var balanceStatus: String      // 尾款状态："未结清" / "已结清"

    public init(
        monthNumber: Int? = nil,
        targetSheetName: String = "",
        customerName: String = "",
        contact: String = "",
        appointmentDay: String = "",
        appointmentTime: String = "",
        preRemark: String = "",
        deposit: Double? = nil,
        balance: Double? = nil,
        totalAmount: Double? = nil,
        makeupArtist: String = "",
        photographer: String = "",
        postRemark: String = "",
        balanceStatus: String = "未结清"
    ) {
        self.monthNumber = monthNumber
        self.targetSheetName = targetSheetName
        self.customerName = customerName
        self.contact = contact
        self.appointmentDay = appointmentDay
        self.appointmentTime = appointmentTime
        self.preRemark = preRemark
        self.deposit = deposit
        self.balance = balance
        self.totalAmount = totalAmount
        self.makeupArtist = makeupArtist
        self.photographer = photographer
        self.postRemark = postRemark
        self.balanceStatus = balanceStatus
    }

    /// 转换为 13 列单元格文本（对应 2027档期.xlsx 的 A~M 列，M 列为尾款状态）
    public func toRowCells(serialNo: String) -> [String] {
        let fmt: (Double?) -> String = { val in
            guard let v = val else { return "" }
            if abs(v - v.rounded()) < 0.005 {
                return String(format: "%.0f", v)
            }
            return String(format: "%.2f", v)
        }
        return [
            serialNo,
            customerName,
            contact,
            appointmentDay,
            appointmentTime,
            preRemark,
            fmt(deposit),
            fmt(balance),
            fmt(totalAmount),
            makeupArtist,
            photographer,
            postRemark,
            balanceStatus.isEmpty ? "未结清" : balanceStatus
        ]
    }
}

/// 纯本地中文自然语言模糊录入解析器。
/// 支持示例：
/// - "x先生 1/2 12:00 定金100 尾款299"
/// - "林小姐 3月15日 下午2点半 婚纱套系 定金2000 尾款3999 摄影阿哲 化妆小美 13800138001 海边外景"
/// - "周女士 5.20 9:30 定500 总1999 阿哲 小美"
public final class SmartBookingParser {
    public init() {}

    public func parse(
        _ input: String,
        knownPhotographers: [String] = [],
        knownMakeupArtists: [String] = [],
        availableSheets: [String] = (1...12).map { "\($0)月" }
    ) -> ParsedBookingDraft {
        var draft = ParsedBookingDraft()
        var working = input
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "，", with: " ")
            .replacingOccurrences(of: ",", with: " ")
            .replacingOccurrences(of: "；", with: " ")
            .replacingOccurrences(of: ";", with: " ")
            .replacingOccurrences(of: "\n", with: " ")

        // 1. 提取手机号（11位 1开头）
        if let match = firstMatch(in: working, pattern: #"(?<!\d)(1[3-9]\d{9})(?!\d)"#) {
            draft.contact = match.groups[1]
            working = replaceRange(working, match.fullRange)
        } else if let match = firstMatch(in: working, pattern: #"(?:微信|vx|VX|Vx|电话|手机|联系)[:\s]*([A-Za-z0-9_\-]{4,30})"#) {
            draft.contact = match.groups[1]
            working = replaceRange(working, match.fullRange)
        }

        // 2. 提取时间（HH:mm 或 中文“上午/下午/晚上 X点(半/XX分)”）
        if let match = firstMatch(in: working, pattern: #"(?<!\d)([01]?\d|2[0-3]):([0-5]\d)(?!\d)"#) {
            let h = Int(match.groups[1]) ?? 0
            let m = Int(match.groups[2]) ?? 0
            draft.appointmentTime = String(format: "%02d:%02d", h, m)
            working = replaceRange(working, match.fullRange)
        } else if let match = firstMatch(in: working, pattern: #"(上午|早上|中午|下午|晚上|晚)?\s*(\d{1,2})\s*点\s*(半|(\d{1,2})\s*分?)?"#) {
            let period = match.groups[1]
            var h = Int(match.groups[2]) ?? 0
            if (period == "下午" || period == "晚上" || period == "晚") && h >= 1 && h <= 11 {
                h += 12
            }
            var m = 0
            if match.groups[3] == "半" {
                m = 30
            } else if !match.groups[4].isEmpty {
                m = Int(match.groups[4]) ?? 0
            }
            draft.appointmentTime = String(format: "%02d:%02d", h, m)
            working = replaceRange(working, match.fullRange)
        }

        // 3. 提取日期（支持 1/2、1-2、1.2、1月2日、1月2号、2027/1/2、2027-01-02）
        if let match = firstMatch(in: working, pattern: #"(?:\d{4}[/\-\.年])?\s*(1[0-2]|0?[1-9])\s*月\s*(3[01]|[12]\d|0?[1-9])\s*[日号]?"#) {
            let m = Int(match.groups[1])
            let d = Int(match.groups[2])
            draft.monthNumber = m
            if let d { draft.appointmentDay = "\(d)日" }
            working = replaceRange(working, match.fullRange)
        } else if let match = firstMatch(in: working, pattern: #"(?<!\d)(?:\d{4}[/\-\.])?(1[0-2]|0?[1-9])[/\-](3[01]|[12]\d|0?[1-9])(?!\d)"#) {
            let m = Int(match.groups[1])
            let d = Int(match.groups[2])
            draft.monthNumber = m
            if let d { draft.appointmentDay = "\(d)日" }
            working = replaceRange(working, match.fullRange)
        } else if let match = firstMatch(in: working, pattern: #"(?<!\d)(1[0-2]|0?[1-9])\.(3[01]|[12]\d|0?[1-9])(?!\d)"#) {
            // 注意避免把金额小数误认成日期：只有前后不是金额关键词时才当作月.日
            let m = Int(match.groups[1])
            let d = Int(match.groups[2])
            draft.monthNumber = m
            if let d { draft.appointmentDay = "\(d)日" }
            working = replaceRange(working, match.fullRange)
        } else if let match = firstMatch(in: working, pattern: #"(?<!\d)(3[01]|[12]\d|0?[1-9])\s*[日号]"#) {
            if let d = Int(match.groups[1]) {
                draft.appointmentDay = "\(d)日"
            }
            working = replaceRange(working, match.fullRange)
        }

        // 4. 提取金额：定金 / 尾款 / 总额
        if let match = firstMatch(in: working, pattern: #"(?:定金|订金|定)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?"#) {
            draft.deposit = Double(match.groups[1])
            working = replaceRange(working, match.fullRange)
        }
        if let match = firstMatch(in: working, pattern: #"(?:尾款|余款|尾)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?"#) {
            draft.balance = Double(match.groups[1])
            working = replaceRange(working, match.fullRange)
        }
        if let match = firstMatch(in: working, pattern: #"(?:总额|总价|合计|总计|共|总)[:\s¥￥]*(\d+(?:\.\d+)?)\s*元?"#) {
            draft.totalAmount = Double(match.groups[1])
            working = replaceRange(working, match.fullRange)
        }

        // 若未填总额但填了定金和尾款，自动计算总额
        if draft.totalAmount == nil, let dep = draft.deposit, let bal = draft.balance {
            draft.totalAmount = dep + bal
        }

        // 5. 提取显式标注的摄影师 / 化妆师
        if let match = firstMatch(in: working, pattern: #"(?:摄影师|摄影|摄)[:\s]*([^\s]+)"#) {
            draft.photographer = match.groups[1]
            working = replaceRange(working, match.fullRange)
        }
        if let match = firstMatch(in: working, pattern: #"(?:化妆师|化妆|妆)[:\s]*([^\s]+)"#) {
            draft.makeupArtist = match.groups[1]
            working = replaceRange(working, match.fullRange)
        }

        // 6. 用已有档期表中的人员名单自动模糊匹配（即使未写“摄影/化妆”前缀也能认出！）
        if draft.photographer.isEmpty {
            let sortedP = knownPhotographers.sorted { $0.count > $1.count }
            var matched: [String] = []
            for name in sortedP where !name.isEmpty {
                if let range = working.range(of: name) {
                    matched.append(name)
                    working.replaceSubrange(range, with: " ")
                }
            }
            if !matched.isEmpty {
                draft.photographer = matched.joined(separator: "/")
            }
        }
        if draft.makeupArtist.isEmpty {
            let sortedM = knownMakeupArtists.sorted { $0.count > $1.count }
            var matched: [String] = []
            for name in sortedM where !name.isEmpty {
                if let range = working.range(of: name) {
                    matched.append(name)
                    working.replaceSubrange(range, with: " ")
                }
            }
            if !matched.isEmpty {
                draft.makeupArtist = matched.joined(separator: "/")
            }
        }

        // 7. 提取客人姓名（优先匹配带称呼的如 x先生、林小姐、陈女士、王总、张哥 等）
        if let match = firstMatch(in: working, pattern: #"([A-Za-z\u{4e00}-\u{9fa5}]{1,6}(?:先生|小姐|女士|同学|老师|总|哥|姐|夫妻|一家))"#) {
            draft.customerName = match.groups[1]
            working = replaceRange(working, match.fullRange)
        }

        // 8. 整理剩余词块：若姓名仍空，取第一个短词作为姓名，其余归入备注
        let leftoverTokens = working
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var remarkTokens = leftoverTokens
        if draft.customerName.isEmpty, let first = remarkTokens.first {
            draft.customerName = first
            remarkTokens.removeFirst()
        }
        if !remarkTokens.isEmpty {
            draft.preRemark = remarkTokens.joined(separator: " ")
        }

        // 9. 自动匹配目标月份工作表名
        if let m = draft.monthNumber {
            let expected = "\(m)月"
            if availableSheets.contains(expected) {
                draft.targetSheetName = expected
            } else if let found = availableSheets.first(where: { $0.contains(expected) }) {
                draft.targetSheetName = found
            } else {
                draft.targetSheetName = expected
            }
        } else {
            let currentMonth = Calendar.current.component(.month, from: Date())
            let fallback = "\(currentMonth)月"
            draft.targetSheetName = availableSheets.contains(fallback) ? fallback : (availableSheets.first ?? fallback)
        }

        return draft
    }

    // MARK: - Regex Helpers

    private struct RegexMatch {
        let fullRange: NSRange
        let groups: [String]
    }

    private func firstMatch(in text: String, pattern: String) -> RegexMatch? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        var groups: [String] = []
        for i in 0..<match.numberOfRanges {
            let r = match.range(at: i)
            if r.location != NSNotFound {
                groups.append(nsText.substring(with: r))
            } else {
                groups.append("")
            }
        }
        return RegexMatch(fullRange: match.range, groups: groups)
    }

    private func replaceRange(_ text: String, _ range: NSRange) -> String {
        let nsText = text as NSString
        return nsText.replacingCharacters(in: range, with: " ")
    }
}
