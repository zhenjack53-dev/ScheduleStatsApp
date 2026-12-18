import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UIKit
import ScheduleCore

@MainActor
final class ScheduleStore: ObservableObject {
    @Published var workbook: ScheduleWorkbook? = nil
    @Published var recentFiles: [URL] = []
    @Published var errorMessage: String? = nil
    @Published var toastMessage: String? = nil
    @Published var isImporting: Bool = false

    // 导航与筛选状态
    @Published var selectedTab: Int = 0
    @Published var filterCriteria: FilterCriteria = FilterCriteria()

    let analyzer = ScheduleAnalyzer()
    let formatter: ReportFormatter

    static let supportedTypes: [UTType] = {
        var types: [UTType] = [.commaSeparatedText]
        if let xlsx = UTType(filenameExtension: "xlsx") {
            types.insert(xlsx, at: 0)
        }
        return types
    }()

    init() {
        self.formatter = ReportFormatter(analyzer: analyzer)
        loadRecentFiles()
        // 启动时自动加载最近一次导入的文件
        if let latest = recentFiles.first {
            loadLocalFile(latest)
        }
    }

    // MARK: - 导入与历史记录

    func importFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let savedURL = try copyToInboxStorage(url)
            let parsed = try analyzer.parseFile(at: savedURL)
            self.workbook = parsed
            self.filterCriteria = FilterCriteria()
            self.errorMessage = nil
            loadRecentFiles()
            showToast("已导入「\(parsed.fileName)」，共 \(parsed.records.count) 条订单")
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func loadLocalFile(_ url: URL) {
        do {
            let parsed = try analyzer.parseFile(at: url)
            self.workbook = parsed
            self.filterCriteria = FilterCriteria()
            self.errorMessage = nil
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func deleteRecentFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        loadRecentFiles()
        if workbook?.fileName == url.lastPathComponent {
            if let next = recentFiles.first {
                loadLocalFile(next)
            } else {
                workbook = nil
            }
        }
    }

    /// 加载一份内置演示数据，方便用户安装后立刻预览全部功能
    func loadDemoData() {
        let demoRecords: [BookingRecord] = [
            BookingRecord(sheetName: "1月", monthNumber: 1, rowNumber: 2, serialNo: "1", customerName: "林小姐", contact: "13800138001", appointmentDay: "5日", appointmentTime: "09:30", preRemark: "胶片婚纱套系A", deposit: 2000, balance: 3999, totalAmount: 5999, hasDepositValue: true, hasBalanceValue: true, hasTotalValue: true, makeupArtist: "小美", photographer: "阿哲", postRemark: "外景海边"),
            BookingRecord(sheetName: "1月", monthNumber: 1, rowNumber: 3, serialNo: "2", customerName: "陈先生", contact: "13900139002", appointmentDay: "12日", appointmentTime: "13:00", preRemark: "个人写真", deposit: 500, balance: 0, totalAmount: 1999, hasDepositValue: true, hasBalanceValue: false, hasTotalValue: true, makeupArtist: "琪琪", photographer: "阿哲", postRemark: "待拍完付尾款"),
            BookingRecord(sheetName: "2月", monthNumber: 2, rowNumber: 2, serialNo: "1", customerName: "周女士", contact: "13700137003", appointmentDay: "14日", appointmentTime: "10:00", preRemark: "情侣纪实", deposit: 1000, balance: 1500, totalAmount: 2800, hasDepositValue: true, hasBalanceValue: true, hasTotalValue: true, makeupArtist: "小美", photographer: "大川", postRemark: "加精修3张"),
            BookingRecord(sheetName: "3月", monthNumber: 3, rowNumber: 2, serialNo: "1", customerName: "王小姐", contact: "13600136004", appointmentDay: "8日", appointmentTime: "14:30", preRemark: "复古灯笼夜景", deposit: 800, balance: 0, totalAmount: 2680, hasDepositValue: true, hasBalanceValue: false, hasTotalValue: true, makeupArtist: "", photographer: "阿哲", postRemark: "需提前确认化妆师"),
            BookingRecord(sheetName: "5月", monthNumber: 5, rowNumber: 2, serialNo: "1", customerName: "赵先生 & 孙小姐", contact: "13500135005", appointmentDay: "20日", appointmentTime: "08:30", preRemark: "婚礼跟拍双机位", deposit: 3000, balance: 5800, totalAmount: 8800, hasDepositValue: true, hasBalanceValue: true, hasTotalValue: true, makeupArtist: "琪琪", photographer: "阿哲/大川", postRemark: "酒店接亲")
        ]
        let sheets = (1...12).map { "\($0)月" }
        self.workbook = ScheduleWorkbook(
            fileName: "演示数据_2027档期.xlsx",
            sheetNames: sheets,
            records: demoRecords
        )
        self.filterCriteria = FilterCriteria()
        showToast("已加载演示档期数据")
    }

    // MARK: - 快捷跳转

    func jumpToFilter(sheetName: String? = nil, photographer: String? = nil, makeupArtist: String? = nil, onlyUnpaid: Bool = false) {
        var c = FilterCriteria()
        c.selectedSheet = sheetName
        c.selectedPhotographer = photographer
        c.selectedMakeupArtist = makeupArtist
        c.onlyUnpaidBalance = onlyUnpaid
        self.filterCriteria = c
        self.selectedTab = 2
    }

    // MARK: - 剪贴板与提示

    func copyToClipboard(_ text: String, label: String = "统计报告") {
        UIPasteboard.general.string = text
        showToast("已复制\(label)，可直接粘贴到微信")
    }

    func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toastMessage = message
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            if toastMessage == message {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toastMessage = nil
                }
            }
        }
    }

    // MARK: - 派生计算

    var totalSummary: FinancialSummary {
        guard let wb = workbook else { return .zero }
        return analyzer.summarize(wb.records)
    }

    var monthlyStats: [MonthStat] {
        guard let wb = workbook else { return [] }
        return analyzer.monthlyStats(for: wb)
    }

    var allAnomalies: [AnomalyItem] {
        guard let wb = workbook else { return [] }
        return analyzer.allAnomalies(for: wb)
    }

    var filteredRecords: [BookingRecord] {
        guard let wb = workbook else { return [] }
        return analyzer.filter(workbook: wb, criteria: filterCriteria)
    }

    var filteredSummary: FinancialSummary {
        analyzer.summarize(filteredRecords)
    }

    func formatMoney(_ value: Double) -> String {
        analyzer.formatMoney(value)
    }

    // MARK: - 文件存储

    private var storageDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("ImportedSchedules", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func copyToInboxStorage(_ sourceURL: URL) throws -> URL {
        let dest = storageDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.copyItem(at: sourceURL, to: dest)
        return dest
    }

    private func loadRecentFiles() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: storageDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            recentFiles = []
            return
        }
        recentFiles = urls
            .filter { ["xlsx", "csv"].contains($0.pathExtension.lowercased()) }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
    }
}
