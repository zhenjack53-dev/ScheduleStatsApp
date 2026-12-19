import Foundation

/// 单条档期预约记录（对应 2027档期.xlsx 的一行数据）
public struct BookingRecord: Identifiable, Hashable, Codable {
    public let id: UUID
    public let sheetName: String          // 例如 "1月" .. "12月"
    public let monthNumber: Int?          // 1..12（若可从工作表名识别）
    public let rowNumber: Int             // 原表行号（从 2 开始）

    public let serialNo: String           // No.
    public let customerName: String       // 客人姓名
    public let contact: String            // 客人联系方式
    public let appointmentDay: String     // 预约时间（日）
    public let appointmentTime: String    // 预约时间（时：分）
    public let preRemark: String          // 备注（前：金额列前）
    public let deposit: Double            // 定金
    public let balance: Double            // 尾款
    public let totalAmount: Double        // 总额
    public let hasDepositValue: Bool
    public let hasBalanceValue: Bool
    public let hasTotalValue: Bool
    public let makeupArtist: String       // 化妆师
    public let photographer: String       // 摄影师
    public let postRemark: String         // 备注（后：人员列后）
    public let isBalancePaid: Bool        // 尾款是否已结清（优先看 M 列尾款状态）
    public let balanceStatus: String      // "已结清" / "未结清"

    public init(
        id: UUID = UUID(),
        sheetName: String,
        monthNumber: Int?,
        rowNumber: Int,
        serialNo: String,
        customerName: String,
        contact: String,
        appointmentDay: String,
        appointmentTime: String,
        preRemark: String,
        deposit: Double,
        balance: Double,
        totalAmount: Double,
        hasDepositValue: Bool,
        hasBalanceValue: Bool,
        hasTotalValue: Bool,
        makeupArtist: String,
        photographer: String,
        postRemark: String,
        isBalancePaid: Bool = false,
        balanceStatus: String? = nil
    ) {
        self.id = id
        self.sheetName = sheetName
        self.monthNumber = monthNumber
        self.rowNumber = rowNumber
        self.serialNo = serialNo
        self.customerName = customerName
        self.contact = contact
        self.appointmentDay = appointmentDay
        self.appointmentTime = appointmentTime
        self.preRemark = preRemark
        self.deposit = deposit
        self.balance = balance
        self.totalAmount = totalAmount
        self.hasDepositValue = hasDepositValue
        self.hasBalanceValue = hasBalanceValue
        self.hasTotalValue = hasTotalValue
        self.makeupArtist = makeupArtist
        self.photographer = photographer
        self.postRemark = postRemark
        self.isBalancePaid = isBalancePaid
        self.balanceStatus = balanceStatus ?? (isBalancePaid ? "已结清" : "未结清")
    }

    /// 用于统计的有效总额：若填了总额则取总额，否则取 定金 + 尾款
    public var effectiveTotal: Double {
        hasTotalValue ? totalAmount : (deposit + balance)
    }

    /// 合并两个备注列用于展示和搜索
    public var combinedRemarks: String {
        [preRemark, postRemark]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
    }

    /// 拆分多个摄影师（支持 / 、 + , ， 分隔）
    public var photographerList: [String] {
        Self.splitStaffNames(photographer)
    }

    /// 拆分多个化妆师（支持 / 、 + , ， 分隔）
    public var makeupArtistList: [String] {
        Self.splitStaffNames(makeupArtist)
    }

    public static func splitStaffNames(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let normalized = trimmed
            .replacingOccurrences(of: "和", with: "/")
            .replacingOccurrences(of: "与", with: "/")
            .replacingOccurrences(of: "跟", with: "/")
        let separators = CharacterSet(charactersIn: "/／\\、+＋,，;；&｜|· \t\n")
        return normalized
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// 异常/提醒类型
public enum AnomalyType: String, CaseIterable, Identifiable, Hashable, Codable {
    case unpaidBalance = "未付尾款"
    case amountMismatch = "金额不平"
    case missingPhotographer = "未分配摄影师"
    case missingMakeupArtist = "未分配化妆师"
    case missingInfo = "信息缺失"

    public var id: String { rawValue }

    public var shortTag: String {
        switch self {
        case .unpaidBalance: return "未付尾款"
        case .amountMismatch: return "金额不平"
        case .missingPhotographer: return "无摄影师"
        case .missingMakeupArtist: return "无化妆师"
        case .missingInfo: return "缺姓名/日期"
        }
    }
}

public struct AnomalyItem: Identifiable, Hashable {
    public let id: String
    public let record: BookingRecord
    public let types: [AnomalyType]
    public let detailMessage: String

    public init(record: BookingRecord, types: [AnomalyType], detailMessage: String) {
        self.id = record.id.uuidString
        self.record = record
        self.types = types
        self.detailMessage = detailMessage
    }
}

/// 汇总指标
public struct FinancialSummary: Equatable {
    public let orderCount: Int
    public let totalDeposit: Double
    public let totalBalance: Double
    public let totalRevenue: Double

    public static let zero = FinancialSummary(orderCount: 0, totalDeposit: 0, totalBalance: 0, totalRevenue: 0)

    public init(orderCount: Int, totalDeposit: Double, totalBalance: Double, totalRevenue: Double) {
        self.orderCount = orderCount
        self.totalDeposit = totalDeposit
        self.totalBalance = totalBalance
        self.totalRevenue = totalRevenue
    }
}

/// 按月统计项
public struct MonthStat: Identifiable, Equatable {
    public var id: String { sheetName }
    public let sheetName: String
    public let monthNumber: Int?
    public let summary: FinancialSummary
    public let anomalyCount: Int

    public init(sheetName: String, monthNumber: Int?, summary: FinancialSummary, anomalyCount: Int) {
        self.sheetName = sheetName
        self.monthNumber = monthNumber
        self.summary = summary
        self.anomalyCount = anomalyCount
    }
}

/// 人员角色
public enum StaffRole: String, CaseIterable, Identifiable {
    case photographer = "摄影师"
    case makeupArtist = "化妆师"

    public var id: String { rawValue }
}

/// 按人员（摄影师/化妆师）统计项
public struct StaffStat: Identifiable, Equatable {
    public var id: String { "\(role.rawValue)-\(name)" }
    public let role: StaffRole
    public let name: String
    public let isUnassigned: Bool
    public let summary: FinancialSummary
    public let records: [BookingRecord]

    public init(role: StaffRole, name: String, isUnassigned: Bool, summary: FinancialSummary, records: [BookingRecord]) {
        self.role = role
        self.name = name
        self.isUnassigned = isUnassigned
        self.summary = summary
        self.records = records
    }
}

/// 多条件组合筛选条件
public struct FilterCriteria: Equatable {
    public var selectedSheet: String? = nil        // nil 表示全部月份
    public var selectedDay: Int = 0                // 0 表示不限日期；1..31 表示指定日期
    public var selectedPhotographer: String? = nil // nil 表示全部摄影师
    public var selectedMakeupArtist: String? = nil // nil 表示全部化妆师
    public var dayQuery: String = ""               // 兼容文本日期匹配
    public var keyword: String = ""                // 客人姓名手动输入筛选
    public var onlyAnomalies: Bool = false         // 仅看有异常的订单
    public var onlyUnpaidBalance: Bool = false     // 仅看未付尾款

    public init() {}

    public var isDefault: Bool {
        selectedSheet == nil
            && selectedDay == 0
            && selectedPhotographer == nil
            && selectedMakeupArtist == nil
            && dayQuery.trimmingCharacters(in: .whitespaces).isEmpty
            && keyword.trimmingCharacters(in: .whitespaces).isEmpty
            && !onlyAnomalies
            && !onlyUnpaidBalance
    }
}

/// 导入解析后的整份档期簿数据
public struct ScheduleWorkbook: Equatable {
    public let fileName: String
    public let importedAt: Date
    public let sheetNames: [String]
    public let records: [BookingRecord]

    public init(fileName: String, importedAt: Date = Date(), sheetNames: [String], records: [BookingRecord]) {
        self.fileName = fileName
        self.importedAt = importedAt
        self.sheetNames = sheetNames
        self.records = records
    }
}
