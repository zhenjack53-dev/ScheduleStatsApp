import Foundation

/// 档期表格解析与多维度统计分析引擎
public final class ScheduleAnalyzer {
    public init() {}

    // MARK: - 1. 文件导入入口（支持 .xlsx 与 .csv）

    public func parseFile(at url: URL) throws -> ScheduleWorkbook {
        let ext = url.pathExtension.lowercased()
        let rawSheets: [RawSheet]
        switch ext {
        case "xlsx":
            rawSheets = try XLSXParser().parse(url: url)
        case "csv":
            rawSheets = try CSVParser().parse(url: url)
        default:
            throw SpreadsheetParseError.unsupportedFileType(ext)
        }
        return buildWorkbook(fileName: url.lastPathComponent, rawSheets: rawSheets)
    }

    public func parseData(_ data: Data, fileName: String) throws -> ScheduleWorkbook {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let rawSheets: [RawSheet]
        switch ext {
        case "xlsx":
            rawSheets = try XLSXParser().parse(data: data)
        case "csv":
            let base = (fileName as NSString).deletingPathExtension
            rawSheets = try CSVParser().parse(data: data, sheetName: base.isEmpty ? "导入表格" : base)
        default:
            throw SpreadsheetParseError.unsupportedFileType(ext)
        }
        return buildWorkbook(fileName: fileName, rawSheets: rawSheets)
    }

    public func buildWorkbook(fileName: String, rawSheets: [RawSheet]) -> ScheduleWorkbook {
        var allRecords: [BookingRecord] = []
        let sheetNames = rawSheets.map(\.name)

        for sheet in rawSheets {
            let monthNum = extractMonthNumber(from: sheet.name)
            let sheetRecords = parseSheetRows(sheet.rows, sheetName: sheet.name, monthNumber: monthNum)
            allRecords.append(contentsOf: sheetRecords)
        }

        return ScheduleWorkbook(
            fileName: fileName,
            importedAt: Date(),
            sheetNames: sheetNames,
            records: allRecords
        )
    }

    // MARK: - 2. 统计计算

    public func summarize(_ records: [BookingRecord]) -> FinancialSummary {
        var deposit = 0.0
        var balance = 0.0
        var revenue = 0.0
        for r in records {
            deposit += r.deposit
            balance += r.balance
            revenue += r.effectiveTotal
        }
        return FinancialSummary(
            orderCount: records.count,
            totalDeposit: deposit,
            totalBalance: balance,
            totalRevenue: revenue
        )
    }

    public func summarize(_ records: [BookingRecord], staffName: String?, role: StaffRole?) -> FinancialSummary {
        guard let name = staffName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty,
              name != "__UNASSIGNED__" else {
            return summarize(records)
        }
        var deposit = 0.0
        var balance = 0.0
        var revenue = 0.0
        for r in records {
            let names: [String]
            switch role {
            case .photographer:
                names = r.photographerList
            case .makeupArtist:
                names = r.makeupArtistList
            case nil:
                let pg = r.photographerList
                names = pg.contains(name) ? pg : r.makeupArtistList
            }
            guard !names.isEmpty else { continue }
            let count = names.filter { $0 == name }.count
            guard count > 0 else { continue }
            let share = Double(count) / Double(names.count)
            deposit += r.deposit * share
            balance += r.balance * share
            revenue += r.effectiveTotal * share
        }
        return FinancialSummary(
            orderCount: records.count,
            totalDeposit: deposit,
            totalBalance: balance,
            totalRevenue: revenue
        )
    }

    /// 按月份统计（保留原表中的所有工作表顺序）
    public func monthlyStats(for workbook: ScheduleWorkbook) -> [MonthStat] {
        let grouped = Dictionary(grouping: workbook.records, by: \.sheetName)
        return workbook.sheetNames.map { sheetName in
            let recs = grouped[sheetName] ?? []
            let summary = summarize(recs)
            let anomalyCount = recs.filter { !detectAnomalies(for: $0).isEmpty }.count
            return MonthStat(
                sheetName: sheetName,
                monthNumber: extractMonthNumber(from: sheetName),
                summary: summary,
                anomalyCount: anomalyCount
            )
        }
    }

    /// 按人员（摄影师 / 化妆师）统计，可指定单月或全年（sheetName == nil）。
    /// 规则：
    /// - 同单出现多位不同摄影师/化妆师时：每人各记 1 单，金额按出现份数平分；
    /// - 同单内同一人员名字出现多次时：合并计入该人员名下（按其所占份数归集金额，单数不重复叠加）。
    public func staffStats(
        for workbook: ScheduleWorkbook,
        role: StaffRole,
        sheetName: String? = nil
    ) -> [StaffStat] {
        let scoped = sheetName == nil
            ? workbook.records
            : workbook.records.filter { $0.sheetName == sheetName }

        struct StaffAccumulator {
            var orderCount: Int = 0
            var deposit: Double = 0
            var balance: Double = 0
            var revenue: Double = 0
            var records: [BookingRecord] = []
        }

        var buckets: [String: StaffAccumulator] = [:]
        var unassignedRecords: [BookingRecord] = []

        for record in scoped {
            let names = role == .photographer ? record.photographerList : record.makeupArtistList
            if names.isEmpty {
                unassignedRecords.append(record)
            } else {
                let totalSlots = Double(names.count)
                var occurrenceByName: [String: Int] = [:]
                for name in names {
                    occurrenceByName[name, default: 0] += 1
                }
                for (name, occurrences) in occurrenceByName {
                    let share = Double(occurrences) / totalSlots
                    var acc = buckets[name] ?? StaffAccumulator()
                    acc.orderCount += 1
                    acc.deposit += record.deposit * share
                    acc.balance += record.balance * share
                    acc.revenue += record.effectiveTotal * share
                    acc.records.append(record)
                    buckets[name] = acc
                }
            }
        }

        var result: [StaffStat] = buckets.map { name, acc in
            StaffStat(
                role: role,
                name: name,
                isUnassigned: false,
                summary: FinancialSummary(
                    orderCount: acc.orderCount,
                    totalDeposit: acc.deposit,
                    totalBalance: acc.balance,
                    totalRevenue: acc.revenue
                ),
                records: acc.records
            )
        }
        // 按接单数降序，再按总额降序，再按姓名升序
        result.sort { lhs, rhs in
            if lhs.summary.orderCount != rhs.summary.orderCount {
                return lhs.summary.orderCount > rhs.summary.orderCount
            }
            if lhs.summary.totalRevenue != rhs.summary.totalRevenue {
                return lhs.summary.totalRevenue > rhs.summary.totalRevenue
            }
            return lhs.name < rhs.name
        }

        if !unassignedRecords.isEmpty {
            result.append(
                StaffStat(
                    role: role,
                    name: "未分配\(role.rawValue)",
                    isUnassigned: true,
                    summary: summarize(unassignedRecords),
                    records: unassignedRecords
                )
            )
        }

        return result
    }

    /// 获取全部摄影师 / 化妆师名单（去重排序）
    public func allStaffNames(for workbook: ScheduleWorkbook, role: StaffRole) -> [String] {
        var set = Set<String>()
        for r in workbook.records {
            let names = role == .photographer ? r.photographerList : r.makeupArtistList
            names.forEach { set.insert($0) }
        }
        return set.sorted()
    }

    // MARK: - 3. 多条件组合筛选

    public func filter(workbook: ScheduleWorkbook, criteria: FilterCriteria) -> [BookingRecord] {
        let dayNeedle = criteria.dayQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let keywordNeedle = criteria.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let matched = workbook.records.filter { r in
            if let sheet = criteria.selectedSheet, r.sheetName != sheet {
                return false
            }
            if criteria.selectedDay > 0 {
                if extractDayNumber(from: r.appointmentDay) != criteria.selectedDay {
                    return false
                }
            }
            if let photo = criteria.selectedPhotographer {
                if photo == "__UNASSIGNED__" {
                    if !r.photographerList.isEmpty { return false }
                } else if !r.photographerList.contains(photo) {
                    return false
                }
            }
            if let makeup = criteria.selectedMakeupArtist {
                if makeup == "__UNASSIGNED__" {
                    if !r.makeupArtistList.isEmpty { return false }
                } else if !r.makeupArtistList.contains(makeup) {
                    return false
                }
            }
            if !dayNeedle.isEmpty {
                let dayText = r.appointmentDay.lowercased()
                let normalizedDay = normalizeDayDigits(dayText)
                let normalizedNeedle = normalizeDayDigits(dayNeedle)
                let directMatch = dayText.contains(dayNeedle)
                let digitMatch = !normalizedNeedle.isEmpty && normalizedDay == normalizedNeedle
                if !directMatch && !digitMatch {
                    return false
                }
            }
            if !keywordNeedle.isEmpty {
                if !r.customerName.lowercased().contains(keywordNeedle) {
                    return false
                }
            }
            if criteria.onlyAnomalies {
                if detectAnomalies(for: r).isEmpty { return false }
            }
            if criteria.onlyUnpaidBalance {
                if !detectAnomalies(for: r).contains(.unpaidBalance) { return false }
            }
            return true
        }

        // 按月份 -> 日期 -> 预约时间升序排列（当天客人严格按预约时间先后展示）
        return matched.sorted { a, b in
            let ma = a.monthNumber ?? 99
            let mb = b.monthNumber ?? 99
            if ma != mb { return ma < mb }
            let da = extractDayNumber(from: a.appointmentDay)
            let db = extractDayNumber(from: b.appointmentDay)
            if da != db { return da < db }
            return parseTimeMinutes(from: a.appointmentTime) < parseTimeMinutes(from: b.appointmentTime)
        }
    }

    public func extractDayNumber(from dayStr: String) -> Int {
        let trimmed = dayStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        if let regex = try? NSRegularExpression(pattern: #"月\s*(\d{1,2})"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           m.numberOfRanges >= 2 {
            return Int((trimmed as NSString).substring(with: m.range(at: 1))) ?? 0
        }
        if let regex = try? NSRegularExpression(pattern: #"(\d{1,2})"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           m.numberOfRanges >= 2 {
            return Int((trimmed as NSString).substring(with: m.range(at: 1))) ?? 0
        }
        return 0
    }

    public func parseTimeMinutes(from timeStr: String) -> Int {
        let cleaned = timeStr.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "：", with: ":")
        let parts = cleaned.split(separator: ":")
        if parts.count >= 2, let h = Int(parts[0]), let m = Int(parts[1]) {
            return h * 60 + m
        }
        return 9999
    }

    // MARK: - 4. 异常与未付尾款检测

    public func detectAnomalies(for record: BookingRecord) -> [AnomalyType] {
        var types: [AnomalyType] = []

        // 1) 未付尾款：严格依据 M 列尾款状态（或旧数据全款付清判断）
        if !record.isBalancePaid {
            types.append(.unpaidBalance)
        }

        // 2) 金额不平：填了总额时，定金 + 尾款 ≠ 总额（误差 > 0.01）
        if record.hasTotalValue {
            if abs((record.deposit + record.balance) - record.totalAmount) > 0.01 {
                types.append(.amountMismatch)
            }
        } else if record.deposit > 0 || record.balance > 0 {
            // 填了定金或尾款但未填总额
            types.append(.amountMismatch)
        }

        // 3) 未分配摄影师
        if record.photographerList.isEmpty {
            types.append(.missingPhotographer)
        }

        // 4) 未分配化妆师
        if record.makeupArtistList.isEmpty {
            types.append(.missingMakeupArtist)
        }

        // 5) 缺少客人姓名或预约日期
        if record.customerName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || record.appointmentDay.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            types.append(.missingInfo)
        }

        return types
    }

    public func allAnomalies(for workbook: ScheduleWorkbook, filterType: AnomalyType? = nil) -> [AnomalyItem] {
        var items: [AnomalyItem] = []
        for record in workbook.records {
            let types = detectAnomalies(for: record)
            guard !types.isEmpty else { continue }
            if let filterType, !types.contains(filterType) {
                continue
            }
            let detail = buildAnomalyDetail(record: record, types: types)
            items.append(AnomalyItem(record: record, types: types, detailMessage: detail))
        }
        return items
    }

    private func buildAnomalyDetail(record: BookingRecord, types: [AnomalyType]) -> String {
        var parts: [String] = []
        if types.contains(.unpaidBalance) {
            let unpaid = max(0, record.effectiveTotal - record.deposit)
            if unpaid > 0.01 {
                parts.append("待收尾款 ¥\(formatMoney(unpaid))")
            } else {
                parts.append("尾款未填写/为0")
            }
        }
        if types.contains(.amountMismatch) {
            if !record.hasTotalValue {
                parts.append("总额未填（定金+尾款=¥\(formatMoney(record.deposit + record.balance))）")
            } else {
                let diff = (record.deposit + record.balance) - record.totalAmount
                let sign = diff > 0 ? "+" : ""
                parts.append("定金+尾款(¥\(formatMoney(record.deposit + record.balance))) ≠ 总额(¥\(formatMoney(record.totalAmount)))，差额 \(sign)\(formatMoney(diff))")
            }
        }
        if types.contains(.missingPhotographer) {
            parts.append("未分配摄影师")
        }
        if types.contains(.missingMakeupArtist) {
            parts.append("未分配化妆师")
        }
        if types.contains(.missingInfo) {
            var missing: [String] = []
            if record.customerName.isEmpty { missing.append("客人姓名") }
            if record.appointmentDay.isEmpty { missing.append("预约日期") }
            parts.append("缺少\(missing.joined(separator: "/"))")
        }
        return parts.joined(separator: "；")
    }

    // MARK: - 5. 内部列映射与数据清洗

    private struct ColumnMap {
        var serialNo: Int = 0
        var customerName: Int = 1
        var contact: Int = 2
        var appointmentDay: Int = 3
        var appointmentTime: Int = 4
        var preRemark: Int = 5
        var deposit: Int = 6
        var balance: Int = 7
        var totalAmount: Int = 8
        var makeupArtist: Int = 9
        var photographer: Int = 10
        var postRemark: Int = 11
        var balanceStatus: Int = 12
    }

    private func parseSheetRows(_ rows: [[String]], sheetName: String, monthNumber: Int?) -> [BookingRecord] {
        guard !rows.isEmpty else { return [] }

        // 自动查找表头行（通常在第 0 行，兼容前 3 行内有标题行的情况）
        var headerRowIdx = 0
        for i in 0..<min(rows.count, 4) {
            let joined = rows[i].joined(separator: " ")
            if joined.contains("客人姓名") || joined.contains("摄影师") || joined.contains("定金") {
                headerRowIdx = i
                break
            }
        }

        let colMap = buildColumnMap(from: rows[headerRowIdx])
        var records: [BookingRecord] = []

        if headerRowIdx + 1 >= rows.count {
            return []
        }

        for idx in (headerRowIdx + 1)..<rows.count {
            let row = rows[idx]
            let serialNo = cell(row, colMap.serialNo)
            let customerName = cell(row, colMap.customerName)
            let contact = cell(row, colMap.contact)
            let rawDay = cell(row, colMap.appointmentDay)
            let rawTime = cell(row, colMap.appointmentTime)
            let preRemark = cell(row, colMap.preRemark)
            let rawDeposit = cell(row, colMap.deposit)
            let rawBalance = cell(row, colMap.balance)
            let rawTotal = cell(row, colMap.totalAmount)
            let makeupArtist = cell(row, colMap.makeupArtist)
            let photographer = cell(row, colMap.photographer)
            let postRemark = cell(row, colMap.postRemark)
            let rawStatus = cell(row, colMap.balanceStatus)

            // 跳过模板空行（即使 No. 预填了序号，只要核心业务字段全空就忽略）
            let hasBusinessContent = ![
                customerName, contact, rawDay, rawTime, preRemark,
                rawDeposit, rawBalance, rawTotal, makeupArtist, photographer, postRemark
            ].allSatisfy(\.isEmpty)

            guard hasBusinessContent else { continue }

            // 跳过表底“合计/总计”行
            if customerName == "合计" || customerName == "总计" || serialNo == "合计" || serialNo == "总计" {
                continue
            }

            let depParsed = parseMoney(rawDeposit)
            let balParsed = parseMoney(rawBalance)
            let totParsed = parseMoney(rawTotal)

            // 判定尾款结清状态：优先看 M 列「尾款状态」，无值时兼容传统逻辑（定金==总额>0 算已结清；或者无 M 列但填了大于 0 尾款且无状态列时不破坏旧测试）
            let isPaid: Bool
            if !rawStatus.isEmpty {
                isPaid = (rawStatus.contains("已结清") || rawStatus.contains("已付") || rawStatus.contains("已收") || rawStatus == "结清") && !rawStatus.contains("未")
            } else if totParsed.hasValue && totParsed.value > 0 && abs(depParsed.value - totParsed.value) <= 0.01 {
                isPaid = true
            } else {
                isPaid = balParsed.hasValue && balParsed.value > 0.001
            }

            let record = BookingRecord(
                sheetName: sheetName,
                monthNumber: monthNumber,
                rowNumber: idx + 1,
                serialNo: serialNo,
                customerName: customerName,
                contact: contact,
                appointmentDay: formatExcelDay(rawDay),
                appointmentTime: formatExcelTime(rawTime),
                preRemark: preRemark,
                deposit: depParsed.value,
                balance: balParsed.value,
                totalAmount: totParsed.value,
                hasDepositValue: depParsed.hasValue,
                hasBalanceValue: balParsed.hasValue,
                hasTotalValue: totParsed.hasValue,
                makeupArtist: makeupArtist,
                photographer: photographer,
                postRemark: postRemark,
                isBalancePaid: isPaid,
                balanceStatus: isPaid ? "已结清" : "未结清"
            )
            records.append(record)
        }

        return records
    }

    private func buildColumnMap(from header: [String]) -> ColumnMap {
        var map = ColumnMap()
        var remarkIndices: [Int] = []

        for (i, raw) in header.enumerated() {
            let h = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: "：", with: ":")
                .lowercased()

            if h == "no." || h == "no" || h == "序号" {
                map.serialNo = i
            } else if h.contains("客人姓名") || h == "姓名" || h.contains("客户") {
                map.customerName = i
            } else if h.contains("联系方式") || h.contains("电话") || h.contains("微信") {
                map.contact = i
            } else if h.contains("预约时间(日)") || (h.contains("日期") && !h.contains("时")) {
                map.appointmentDay = i
            } else if h.contains("预约时间(时:分)") || h.contains("时:分") || h.contains("时间") && !h.contains("(日)") {
                map.appointmentTime = i
            } else if h.contains("定金") || h.contains("订金") {
                map.deposit = i
            } else if h.contains("尾款状态") || h.contains("结清") {
                map.balanceStatus = i
            } else if h.contains("尾款") {
                map.balance = i
            } else if h.contains("总额") || h.contains("总价") || h.contains("合计") {
                map.totalAmount = i
            } else if h.contains("化妆") {
                map.makeupArtist = i
            } else if h.contains("摄影") {
                map.photographer = i
            } else if h.contains("备注") {
                remarkIndices.append(i)
            }
        }

        if remarkIndices.count >= 1 {
            map.preRemark = remarkIndices[0]
        }
        if remarkIndices.count >= 2 {
            map.postRemark = remarkIndices[1]
        } else if remarkIndices.count == 1 && remarkIndices[0] > map.photographer {
            map.postRemark = remarkIndices[0]
        }

        return map
    }

    private func cell(_ row: [String], _ index: Int) -> String {
        guard index >= 0 && index < row.count else { return "" }
        return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseMoney(_ raw: String) -> (value: Double, hasValue: Bool) {
        let cleaned = raw
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "元", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return (0, false) }
        if let val = Double(cleaned) {
            return (val, true)
        }
        return (0, false)
    }

    /// 兼容 Excel 日期序列号（如 46402 -> 1月15日）、ISO 日期（2027-01-12）与纯数字日期（如 15.0 -> 15日）
    private func formatExcelDay(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if let num = Double(raw) {
            // Excel 日期序列号通常在 30000 ~ 70000 之间（1982~2091年）
            if num >= 30000 && num <= 70000 {
                let base = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: TimeZone(secondsFromGMT: 0), year: 1899, month: 12, day: 30).date!
                let date = base.addingTimeInterval(floor(num) * 86400)
                let f = DateFormatter()
                f.timeZone = TimeZone(secondsFromGMT: 0)
                f.dateFormat = "M月d日"
                return f.string(from: date)
            }
            // 普通日号（如 15 或 15.0）
            if num >= 1 && num <= 31 && abs(num - floor(num)) < 0.0001 {
                return "\(Int(num))日"
            }
        }
        // 兼容 ISO-8601 日期（如 2027-01-12 或 2027-01-12T00:00:00Z）
        let datePrefix = String(raw.prefix(10))
        let parts = datePrefix.split(separator: "-")
        if parts.count == 3, parts[0].count == 4, let m = Int(parts[1]), let d = Int(parts[2]), (1...12).contains(m), (1...31).contains(d) {
            return "\(m)月\(d)日"
        }
        return raw
    }

    /// 兼容 Excel 时间小数（如 0.375 -> 09:00）与带日期的时间序列号（如 46402.54166 -> 13:00）
    private func formatExcelTime(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        if let num = Double(raw) {
            let fraction = num >= 1 ? (num - floor(num)) : num
            if fraction > 0 && fraction < 1 {
                let totalMinutes = Int((fraction * 24.0 * 60.0).rounded())
                let h = (totalMinutes / 60) % 24
                let m = totalMinutes % 60
                return String(format: "%02d:%02d", h, m)
            }
        }
        return raw
    }

    private func extractMonthNumber(from sheetName: String) -> Int? {
        let digits = sheetName.filter(\.isNumber)
        if let n = Int(digits), (1...12).contains(n) {
            return n
        }
        return nil
    }

    private func normalizeDayDigits(_ text: String) -> String {
        let digits = text.filter(\.isNumber)
        if let n = Int(digits) {
            return String(n)
        }
        return ""
    }

    public func formatMoney(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.005 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.2f", value)
    }
}
