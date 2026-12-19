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

    // 导航与筛选状态（默认筛选系统当天）
    @Published var selectedTab: Int = 0
    @Published var filterCriteria: FilterCriteria = ScheduleStore.makeTodayCriteria()

    nonisolated static func makeTodayCriteria(availableSheets: [String]? = nil) -> FilterCriteria {
        let now = Date()
        let cal = Calendar.current
        let month = cal.component(.month, from: now)
        let day = cal.component(.day, from: now)
        var c = FilterCriteria()
        let monthSheet = "\(month)月"
        if let sheets = availableSheets {
            c.selectedSheet = sheets.contains(monthSheet) ? monthSheet : nil
        } else {
            c.selectedSheet = monthSheet
        }
        c.selectedDay = day
        return c
    }

    // 腾讯文档云同步状态
    @Published var tencentConfig: TencentDocsConfig = TencentDocsConfig()
    @Published var isSyncingCloud: Bool = false
    @Published var isWritingCloud: Bool = false
    @Published var isUsingCloudSource: Bool = false
    @Published var lastSyncedAt: Date? = nil

    // AI 大模型配置与对话状态
    @Published var aiConfig: AIConfig = AIConfig()
    @Published var aiMessages: [AIChatMessage] = []
    @Published var isAISending: Bool = false

    let analyzer = ScheduleAnalyzer()
    let formatter: ReportFormatter
    let smartParser = SmartBookingParser()
    let tencentClient = TencentDocsClient()
    let aiClient = AIClient()

    private let tencentConfigKey = "schedule_stats_tencent_docs_config_v1"
    private let aiConfigKey = "schedule_stats_ai_config_v1"
    private var hasInitializedFilter = false

    init() {
        self.formatter = ReportFormatter(analyzer: analyzer)
        loadTencentConfig()
        loadAIConfig()
        loadRecentFiles()
        // 启动时：优先加载最近本地文件；若配置了腾讯文档则自动后台同步云文档
        if let latest = recentFiles.first {
            loadLocalFile(latest)
        }
        if tencentConfig.isConfigured {
            Task {
                await syncFromTencentDocs(silentOnError: true)
            }
        }
    }

    // MARK: - 腾讯文档云同步与写入

    func saveTencentConfig(_ config: TencentDocsConfig) {
        self.tencentConfig = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: tencentConfigKey)
        }
    }

    // MARK: - AI 大模型配置与调用

    func saveAIConfig(_ config: AIConfig) {
        self.aiConfig = config
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: aiConfigKey)
        }
    }

    private func loadAIConfig() {
        guard let data = UserDefaults.standard.data(forKey: aiConfigKey),
              let cfg = try? JSONDecoder().decode(AIConfig.self, from: data) else {
            return
        }
        self.aiConfig = cfg
    }

    func testAIConnection(config: AIConfig) async -> Result<String, Error> {
        do {
            let reply = try await aiClient.testConnection(config: config)
            return .success(reply)
        } catch {
            return .failure(error)
        }
    }

    func aiParseText(_ rawText: String) async throws -> [ParsedBookingDraft] {
        try await aiClient.parseBookingText(
            config: aiConfig,
            rawText: rawText,
            knownPhotographers: knownPhotographers,
            knownMakeupArtists: knownMakeupArtists
        )
    }

    func aiParseImageDataURL(_ dataURL: String) async throws -> [ParsedBookingDraft] {
        try await aiClient.parseBookingImage(
            config: aiConfig,
            imageDataURL: dataURL,
            knownPhotographers: knownPhotographers,
            knownMakeupArtists: knownMakeupArtists
        )
    }

    func sendAIChat(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAISending else { return }
        let history = aiMessages
        aiMessages.append(AIChatMessage(role: "user", content: q))
        isAISending = true
        defer { isAISending = false }
        do {
            let reply = try await aiClient.chat(
                config: aiConfig,
                question: q,
                history: history,
                records: workbook?.records ?? []
            )
            aiMessages.append(AIChatMessage(role: "assistant", content: reply))
        } catch {
            aiMessages.append(AIChatMessage(role: "assistant", content: "出错了：\(error.localizedDescription)"))
        }
    }

    func clearAIChat() {
        aiMessages.removeAll()
    }

    func syncFromTencentDocs(silentOnError: Bool = false) async {
        guard tencentConfig.isConfigured else {
            if !silentOnError {
                errorMessage = TencentDocsError.missingConfig.localizedDescription
            }
            return
        }
        isSyncingCloud = true
        defer { isSyncingCloud = false }

        do {
            let result = try await fetchWithAutoRefresh()
            var updatedConfig = tencentConfig
            updatedConfig.resolvedFileId = result.fileId
            saveTencentConfig(updatedConfig)

            self.workbook = result.workbook
            self.isUsingCloudSource = true
            self.lastSyncedAt = Date()
            self.errorMessage = nil
            if !hasInitializedFilter {
                hasInitializedFilter = true
                self.filterCriteria = Self.makeTodayCriteria(availableSheets: result.workbook.sheetNames)
            }
            showToast("已同步腾讯文档，共 \(result.workbook.records.count) 条订单")
        } catch {
            if !silentOnError {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func fetchWithAutoRefresh() async throws -> (workbook: ScheduleWorkbook, fileId: String, sheets: [TencentSheetInfo]) {
        do {
            return try await tencentClient.fetchWorkbook(config: tencentConfig, analyzer: analyzer)
        } catch {
            let msg = error.localizedDescription
            if (msg.contains("401") || msg.contains("37019") || msg.contains("10301") || msg.contains("400006")),
               let refreshed = await tencentClient.refreshAccessToken(config: tencentConfig) {
                var cfg = tencentConfig
                cfg.accessToken = refreshed.accessToken
                cfg.refreshToken = refreshed.refreshToken
                saveTencentConfig(cfg)
                return try await tencentClient.fetchWorkbook(config: cfg, analyzer: analyzer)
            }
            throw error
        }
    }

    /// 把模糊解析出的订单写入腾讯文档，并自动重新同步刷新统计
    func submitBookingToTencentDocs(_ draft: ParsedBookingDraft) async -> Bool {
        guard tencentConfig.isConfigured else {
            errorMessage = TencentDocsError.missingConfig.localizedDescription
            return false
        }
        isWritingCloud = true
        defer { isWritingCloud = false }

        do {
            let writeResult = try await tencentClient.appendBooking(draft, config: tencentConfig)
            var updatedConfig = tencentConfig
            updatedConfig.resolvedFileId = writeResult.fileId
            saveTencentConfig(updatedConfig)

            // 写入后立刻拉取最新云端表格刷新统计
            if let synced = try? await tencentClient.fetchWorkbook(config: updatedConfig, analyzer: analyzer) {
                self.workbook = synced.workbook
                self.isUsingCloudSource = true
                self.lastSyncedAt = Date()
            } else {
                appendLocally(draft, rowNumber: writeResult.rowNumber)
            }

            showToast("已写入腾讯文档「\(writeResult.sheetTitle)」第 \(writeResult.rowNumber) 行")
            return true
        } catch {
            self.errorMessage = error.localizedDescription
            return false
        }
    }

    /// 一键切换尾款结清状态（若连接腾讯文档则同步写回 M 列，否则更新本地）
    func toggleBalanceStatus(for record: BookingRecord) async {
        let nextPaid = !record.isBalancePaid
        let nextStatus = nextPaid ? "已结清" : "未结清"
        if isUsingCloudSource && tencentConfig.isConfigured {
            isWritingCloud = true
            defer { isWritingCloud = false }
            do {
                try await tencentClient.updateBalanceStatus(
                    sheetName: record.sheetName,
                    rowNumber: record.rowNumber,
                    balanceStatus: nextStatus,
                    config: tencentConfig
                )
                replaceRecordLocally(BookingRecord(
                    id: record.id,
                    sheetName: record.sheetName,
                    monthNumber: record.monthNumber,
                    rowNumber: record.rowNumber,
                    serialNo: record.serialNo,
                    customerName: record.customerName,
                    contact: record.contact,
                    appointmentDay: record.appointmentDay,
                    appointmentTime: record.appointmentTime,
                    preRemark: record.preRemark,
                    deposit: record.deposit,
                    balance: record.balance,
                    totalAmount: record.totalAmount,
                    hasDepositValue: record.hasDepositValue,
                    hasBalanceValue: record.hasBalanceValue,
                    hasTotalValue: record.hasTotalValue,
                    makeupArtist: record.makeupArtist,
                    photographer: record.photographer,
                    postRemark: record.postRemark,
                    isBalancePaid: nextPaid,
                    balanceStatus: nextStatus
                ))
                showToast("已同步腾讯文档：\(nextStatus)")
            } catch {
                self.errorMessage = error.localizedDescription
            }
        } else {
            replaceRecordLocally(BookingRecord(
                id: record.id,
                sheetName: record.sheetName,
                monthNumber: record.monthNumber,
                rowNumber: record.rowNumber,
                serialNo: record.serialNo,
                customerName: record.customerName,
                contact: record.contact,
                appointmentDay: record.appointmentDay,
                appointmentTime: record.appointmentTime,
                preRemark: record.preRemark,
                deposit: record.deposit,
                balance: record.balance,
                totalAmount: record.totalAmount,
                hasDepositValue: record.hasDepositValue,
                hasBalanceValue: record.hasBalanceValue,
                hasTotalValue: record.hasTotalValue,
                makeupArtist: record.makeupArtist,
                photographer: record.photographer,
                postRemark: record.postRemark,
                isBalancePaid: nextPaid,
                balanceStatus: nextStatus
            ))
            showToast("已更新尾款状态：\(nextStatus)")
        }
    }

    /// 管理员编辑整条订单并同步回腾讯文档（支持跨月改期）
    func updateBooking(_ updated: BookingRecord, targetSheetName: String? = nil) async -> Bool {
        if isUsingCloudSource && tencentConfig.isConfigured {
            isWritingCloud = true
            defer { isWritingCloud = false }
            do {
                try await tencentClient.updateBooking(record: updated, targetSheetName: targetSheetName, config: tencentConfig)
                if let target = targetSheetName, target != updated.sheetName {
                    await syncFromTencentDocs(silentOnError: true)
                    showToast("已改期迁移到「\(target)」")
                } else {
                    replaceRecordLocally(updated)
                    showToast("已保存并同步到腾讯文档")
                }
                return true
            } catch {
                self.errorMessage = error.localizedDescription
                return false
            }
        } else {
            replaceRecordLocally(updated)
            showToast("已保存本地修改")
            return true
        }
    }

    /// 退单 / 清空该行
    func cancelBooking(_ record: BookingRecord) async -> Bool {
        if isUsingCloudSource && tencentConfig.isConfigured {
            isWritingCloud = true
            defer { isWritingCloud = false }
            do {
                try await tencentClient.cancelBooking(sheetName: record.sheetName, rowNumber: record.rowNumber, config: tencentConfig)
                removeRecordLocally(record)
                showToast("已退单并清空表格该行")
                return true
            } catch {
                self.errorMessage = error.localizedDescription
                return false
            }
        } else {
            removeRecordLocally(record)
            showToast("已从本地移除该订单")
            return true
        }
    }

    private func removeRecordLocally(_ record: BookingRecord) {
        guard let wb = workbook else { return }
        let list = wb.records.filter { $0.id != record.id }
        self.workbook = ScheduleWorkbook(
            fileName: wb.fileName,
            importedAt: wb.importedAt,
            sheetNames: wb.sheetNames,
            records: list
        )
    }

    private func replaceRecordLocally(_ updated: BookingRecord) {
        guard let wb = workbook else { return }
        var list = wb.records
        if let idx = list.firstIndex(where: { $0.id == updated.id }) {
            list[idx] = updated
        }
        self.workbook = ScheduleWorkbook(
            fileName: wb.fileName,
            importedAt: wb.importedAt,
            sheetNames: wb.sheetNames,
            records: list
        )
    }

    /// 未连接腾讯文档时，也支持先写入当前本地账本（方便试用快录效果）
    func appendBookingLocally(_ draft: ParsedBookingDraft) {
        let existingSheetCount = workbook?.records.filter { $0.sheetName == draft.targetSheetName }.count ?? 0
        appendLocally(draft, rowNumber: existingSheetCount + 2)
        showToast("已录入本地「\(draft.targetSheetName)」（未连接腾讯文档）")
    }

    private func appendLocally(_ draft: ParsedBookingDraft, rowNumber: Int) {
        let sheets = workbook?.sheetNames ?? (1...12).map { "\($0)月" }
        let existing = workbook?.records ?? []
        let sheetCount = existing.filter { $0.sheetName == draft.targetSheetName }.count
        let newRecord = BookingRecord(
            sheetName: draft.targetSheetName,
            monthNumber: draft.monthNumber,
            rowNumber: rowNumber,
            serialNo: "\(sheetCount + 1)",
            customerName: draft.customerName,
            contact: draft.contact,
            appointmentDay: draft.appointmentDay,
            appointmentTime: draft.appointmentTime,
            preRemark: draft.preRemark,
            deposit: draft.deposit ?? 0,
            balance: draft.balance ?? 0,
            totalAmount: draft.totalAmount ?? ((draft.deposit ?? 0) + (draft.balance ?? 0)),
            hasDepositValue: draft.deposit != nil,
            hasBalanceValue: draft.balance != nil,
            hasTotalValue: draft.totalAmount != nil,
            makeupArtist: draft.makeupArtist,
            photographer: draft.photographer,
            postRemark: draft.postRemark,
            isBalancePaid: draft.balanceStatus == "已结清",
            balanceStatus: draft.balanceStatus
        )
        let title = workbook?.fileName ?? "本地档期表"
        self.workbook = ScheduleWorkbook(
            fileName: title,
            importedAt: Date(),
            sheetNames: sheets.contains(draft.targetSheetName) ? sheets : (sheets + [draft.targetSheetName]),
            records: existing + [newRecord]
        )
    }

    // MARK: - 本地文件导入与历史记录

    func importFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        do {
            let savedURL = try copyToInboxStorage(url)
            let parsed = try analyzer.parseFile(at: savedURL)
            self.workbook = parsed
            self.isUsingCloudSource = false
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
            self.isUsingCloudSource = false
            self.filterCriteria = FilterCriteria()
            self.errorMessage = nil
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func deleteRecentFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        loadRecentFiles()
        if !isUsingCloudSource && workbook?.fileName == url.lastPathComponent {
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
        self.isUsingCloudSource = false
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
        self.selectedTab = 3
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
            try? await Task.sleep(nanoseconds: 2_600_000_000)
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
        if let pg = filterCriteria.selectedPhotographer, !pg.isEmpty {
            return analyzer.summarize(filteredRecords, staffName: pg, role: .photographer)
        }
        if let mk = filterCriteria.selectedMakeupArtist, !mk.isEmpty {
            return analyzer.summarize(filteredRecords, staffName: mk, role: .makeupArtist)
        }
        return analyzer.summarize(filteredRecords)
    }

    var knownPhotographers: [String] {
        guard let wb = workbook else { return [] }
        return analyzer.allStaffNames(for: wb, role: .photographer)
    }

    var knownMakeupArtists: [String] {
        guard let wb = workbook else { return [] }
        return analyzer.allStaffNames(for: wb, role: .makeupArtist)
    }

    func formatMoney(_ value: Double) -> String {
        analyzer.formatMoney(value)
    }

    // MARK: - 持久化存储

    private func loadTencentConfig() {
        guard let data = UserDefaults.standard.data(forKey: tencentConfigKey),
              let cfg = try? JSONDecoder().decode(TencentDocsConfig.self, from: data) else {
            return
        }
        self.tencentConfig = cfg
    }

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
