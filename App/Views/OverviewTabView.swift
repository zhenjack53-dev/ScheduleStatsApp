import SwiftUI
import ScheduleCore

struct OverviewTabView: View {
    @EnvironmentObject var store: ScheduleStore
    let onImportTap: () -> Void
    let onRecentTap: () -> Void
    let onCloudSettingsTap: () -> Void
    let onAIAssistantTap: () -> Void
    let onAISettingsTap: () -> Void

    @State private var hideEmptyMonths = false
    @AppStorage("app_theme_mode") private var themeModeRaw: String = AppThemeMode.system.rawValue

    private var displayedMonths: [MonthStat] {
        hideEmptyMonths
            ? store.monthlyStats.filter { $0.summary.orderCount > 0 }
            : store.monthlyStats
    }

    var body: some View {
        NavigationStack {
            List {
                // 当前文件与全年 KPI 卡片
                Section {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            StatCard(
                                title: "全年总单数",
                                value: "\(store.totalSummary.orderCount) 单",
                                subtitle: "\(store.monthlyStats.filter { $0.summary.orderCount > 0 }.count) 个月有单",
                                accentColor: .blue,
                                systemImage: "calendar"
                            )
                            StatCard(
                                title: "全年总额合计",
                                value: "¥\(store.formatMoney(store.totalSummary.totalRevenue))",
                                subtitle: "有效总额汇总",
                                accentColor: .green,
                                systemImage: "yensign.circle.fill"
                            )
                        }
                        HStack(spacing: 10) {
                            StatCard(
                                title: "定金合计",
                                value: "¥\(store.formatMoney(store.totalSummary.totalDeposit))",
                                accentColor: .indigo,
                                systemImage: "banknote.fill"
                            )
                            StatCard(
                                title: "尾款合计",
                                value: "¥\(store.formatMoney(store.totalSummary.totalBalance))",
                                accentColor: .orange,
                                systemImage: "creditcard.fill"
                            )
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowBackground(Color.clear)
                } header: {
                    HStack {
                        if store.isUsingCloudSource {
                            Image(systemName: "icloud.fill")
                                .foregroundColor(.blue)
                        }
                        Text(store.workbook?.fileName ?? "档期总览")
                        Spacer()
                        if store.tencentConfig.isConfigured {
                            Button {
                                Task { await store.syncFromTencentDocs(silentOnError: false) }
                            } label: {
                                if store.isSyncingCloud {
                                    ProgressView()
                                        .scaleEffect(0.75)
                                } else {
                                    Label("同步云表", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .font(.caption)
                            .padding(.trailing, 6)
                        }
                        Button("切换来源", action: onRecentTap)
                            .font(.caption)
                    }
                }

                // 异常快捷提醒条
                if !store.allAnomalies.isEmpty {
                    Section {
                        Button {
                            store.selectedTab = 4
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("发现 \(store.allAnomalies.count) 条异常 / 待收尾款订单")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                    Text("点击查看未付尾款、金额不平或未分配人员的明细")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }

                // 按月份明细列表
                Section {
                    if displayedMonths.isEmpty {
                        Text("当前表格还没有录入订单数据")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(displayedMonths) { month in
                            Button {
                                store.jumpToFilter(sheetName: month.sheetName)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(month.sheetName)
                                                .font(.headline)
                                                .foregroundColor(.primary)
                                            Text("\(month.summary.orderCount) 单")
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(month.summary.orderCount > 0 ? Color.blue.opacity(0.14) : Color.gray.opacity(0.12))
                                                .foregroundColor(month.summary.orderCount > 0 ? .blue : .secondary)
                                                .clipShape(Capsule())
                                            if month.anomalyCount > 0 {
                                                Text("\(month.anomalyCount)异常")
                                                    .font(.caption2.weight(.medium))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.orange.opacity(0.16))
                                                    .foregroundColor(.orange)
                                                    .clipShape(Capsule())
                                            }
                                        }
                                        Text("定金 ¥\(store.formatMoney(month.summary.totalDeposit))  ·  尾款 ¥\(store.formatMoney(month.summary.totalBalance))")
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text("¥\(store.formatMoney(month.summary.totalRevenue))")
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundColor(month.summary.orderCount > 0 ? .primary : .secondary)
                                        Text("查看明细")
                                            .font(.caption2)
                                            .foregroundColor(.accentColor)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("各月统计")
                        Spacer()
                        Toggle("仅看有单月份", isOn: $hideEmptyMonths)
                            .labelsHidden()
                        Text("仅看有单")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("档期总览")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button(action: onCloudSettingsTap) {
                            Label("腾讯文档设置 / 绑定", systemImage: "icloud")
                        }
                        Button(action: onAISettingsTap) {
                            Label("AI 大模型设置", systemImage: "sparkles")
                        }
                        if store.tencentConfig.isConfigured {
                            Button {
                                Task { await store.syncFromTencentDocs(silentOnError: false) }
                            } label: {
                                Label("刷新腾讯文档数据", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        Divider()
                        Button(action: onImportTap) {
                            Label("从本机文件导入 (.xlsx/.csv)", systemImage: "doc.badge.plus")
                        }
                        Divider()
                        Picker("外观主题", selection: $themeModeRaw) {
                            ForEach(AppThemeMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.systemImage)
                                    .tag(mode.rawValue)
                            }
                        }
                    } label: {
                        Label("数据源", systemImage: "icloud.and.arrow.down")
                    }
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button(action: onAIAssistantTap) {
                        Label("AI 助手", systemImage: "sparkles")
                    }
                    Button {
                        if let wb = store.workbook {
                            let text = store.formatter.annualOverviewReport(workbook: wb)
                            store.copyToClipboard(text, label: "总览汇总报告")
                        }
                    } label: {
                        Label("复制报告", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }
}
