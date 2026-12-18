import Foundation

/// 一键生成微信 / 文字版对账汇总报告
public final class ReportFormatter {
    private let analyzer: ScheduleAnalyzer

    public init(analyzer: ScheduleAnalyzer = ScheduleAnalyzer()) {
        self.analyzer = analyzer
    }

    /// 全年总览报告
    public func annualOverviewReport(workbook: ScheduleWorkbook) -> String {
        let total = analyzer.summarize(workbook.records)
        let months = analyzer.monthlyStats(for: workbook)
        let anomalies = analyzer.allAnomalies(for: workbook)

        var lines: [String] = []
        lines.append("【\(workbook.fileName) 档期统计汇总】")
        lines.append("总订单：\(total.orderCount) 单")
        lines.append("定金合计：¥\(fmt(total.totalDeposit))")
        lines.append("尾款合计：¥\(fmt(total.totalBalance))")
        lines.append("总额合计：¥\(fmt(total.totalRevenue))")
        if !anomalies.isEmpty {
            lines.append("⚠️ 异常/待跟进订单：\(anomalies.count) 单")
        }
        lines.append("")
        lines.append("— 各月明细 —")
        let activeMonths = months.filter { $0.summary.orderCount > 0 }
        if activeMonths.isEmpty {
            lines.append("暂无订单记录")
        } else {
            for m in activeMonths {
                lines.append("• \(m.sheetName)：\(m.summary.orderCount)单 | 定金 ¥\(fmt(m.summary.totalDeposit)) | 尾款 ¥\(fmt(m.summary.totalBalance)) | 总额 ¥\(fmt(m.summary.totalRevenue))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 人员统计报告（摄影师或化妆师，支持全年或单月）
    public func staffReport(workbook: ScheduleWorkbook, role: StaffRole, sheetName: String?) -> String {
        let stats = analyzer.staffStats(for: workbook, role: role, sheetName: sheetName)
        let scopeTitle = sheetName ?? "全年"

        var lines: [String] = []
        lines.append("【\(scopeTitle) · \(role.rawValue)接单统计】")
        if stats.isEmpty {
            lines.append("暂无数据")
        } else {
            for (idx, item) in stats.enumerated() {
                lines.append("\(idx + 1). \(item.name)：\(item.summary.orderCount)单 | 定金 ¥\(fmt(item.summary.totalDeposit)) | 尾款 ¥\(fmt(item.summary.totalBalance)) | 总额 ¥\(fmt(item.summary.totalRevenue))")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 筛选结果报告（含筛选条件 + 汇总 + 明细列表）
    public func filteredReport(records: [BookingRecord], criteria: FilterCriteria, fileName: String) -> String {
        let summary = analyzer.summarize(records)
        var filters: [String] = []
        if let s = criteria.selectedSheet { filters.append("月份:\(s)") }
        if let p = criteria.selectedPhotographer {
            filters.append("摄影师:\(p == "__UNASSIGNED__" ? "未分配" : p)")
        }
        if let m = criteria.selectedMakeupArtist {
            filters.append("化妆师:\(m == "__UNASSIGNED__" ? "未分配" : m)")
        }
        if !criteria.dayQuery.isEmpty { filters.append("日期:\(criteria.dayQuery)") }
        if !criteria.keyword.isEmpty { filters.append("关键词:\(criteria.keyword)") }
        if criteria.onlyUnpaidBalance { filters.append("仅未付尾款") }
        if criteria.onlyAnomalies { filters.append("仅异常订单") }

        var lines: [String] = []
        lines.append("【\(fileName) 筛选统计】")
        lines.append("条件：\(filters.isEmpty ? "全部订单" : filters.joined(separator: " / "))")
        lines.append("匹配：\(summary.orderCount)单 | 定金 ¥\(fmt(summary.totalDeposit)) | 尾款 ¥\(fmt(summary.totalBalance)) | 总额 ¥\(fmt(summary.totalRevenue))")

        if !records.isEmpty {
            lines.append("")
            lines.append("— 订单明细 —")
            for r in records {
                let datePart = [r.sheetName, r.appointmentDay, r.appointmentTime].filter { !$0.isEmpty }.joined(separator: " ")
                let staffPart = [
                    r.photographer.isEmpty ? nil : "摄:\(r.photographer)",
                    r.makeupArtist.isEmpty ? nil : "妆:\(r.makeupArtist)"
                ].compactMap { $0 }.joined(separator: " ")
                let name = r.customerName.isEmpty ? "(未填姓名)" : r.customerName
                lines.append("• [\(datePart)] \(name) | 定¥\(fmt(r.deposit)) 尾¥\(fmt(r.balance)) 总¥\(fmt(r.effectiveTotal)) \(staffPart)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 异常/未付尾款提醒报告
    public func anomalyReport(items: [AnomalyItem], fileName: String) -> String {
        var lines: [String] = []
        lines.append("【\(fileName) 异常/尾款待跟进清单】")
        lines.append("共 \(items.count) 单需关注：")
        for item in items {
            let r = item.record
            let name = r.customerName.isEmpty ? "(未填姓名)" : r.customerName
            let datePart = [r.sheetName, r.appointmentDay].filter { !$0.isEmpty }.joined(separator: " ")
            lines.append("• [\(datePart)] \(name)：\(item.detailMessage)")
        }
        return lines.joined(separator: "\n")
    }

    private func fmt(_ value: Double) -> String {
        analyzer.formatMoney(value)
    }
}
