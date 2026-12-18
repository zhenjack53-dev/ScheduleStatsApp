import SwiftUI
import ScheduleCore

struct FilterTabView: View {
    @EnvironmentObject var store: ScheduleStore

    private var photographers: [String] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.allStaffNames(for: wb, role: .photographer)
    }

    private var makeupArtists: [String] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.allStaffNames(for: wb, role: .makeupArtist)
    }

    var body: some View {
        NavigationStack {
            List {
                // 筛选条件区
                Section("筛选条件") {
                    // 月份选择
                    Picker("月份", selection: $store.filterCriteria.selectedSheet) {
                        Text("全部月份").tag(String?.none)
                        ForEach(store.workbook?.sheetNames ?? [], id: \.self) { sheet in
                            Text(sheet).tag(String?.some(sheet))
                        }
                    }

                    // 摄影师选择
                    Picker("摄影师", selection: $store.filterCriteria.selectedPhotographer) {
                        Text("全部摄影师").tag(String?.none)
                        Text("未分配摄影师").tag(String?.some("__UNASSIGNED__"))
                        ForEach(photographers, id: \.self) { name in
                            Text(name).tag(String?.some(name))
                        }
                    }

                    // 化妆师选择
                    Picker("化妆师", selection: $store.filterCriteria.selectedMakeupArtist) {
                        Text("全部化妆师").tag(String?.none)
                        Text("未分配化妆师").tag(String?.some("__UNASSIGNED__"))
                        ForEach(makeupArtists, id: \.self) { name in
                            Text(name).tag(String?.some(name))
                        }
                    }

                    // 日期 & 关键词
                    HStack {
                        Image(systemName: "calendar")
                            .foregroundColor(.secondary)
                        TextField("预约日期（如 15 或 15日）", text: $store.filterCriteria.dayQuery)
                            .textInputAutocapitalization(.never)
                    }

                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField("搜索客人姓名 / 联系方式 / 备注", text: $store.filterCriteria.keyword)
                            .textInputAutocapitalization(.never)
                    }

                    Toggle("仅看未付尾款", isOn: $store.filterCriteria.onlyUnpaidBalance)
                    Toggle("仅看异常订单", isOn: $store.filterCriteria.onlyAnomalies)

                    if !store.filterCriteria.isDefault {
                        Button(role: .destructive) {
                            store.filterCriteria = FilterCriteria()
                        } label: {
                            Label("重置全部筛选条件", systemImage: "arrow.counterclockwise")
                        }
                    }
                }

                // 实时汇总区
                Section("当前筛选统计") {
                    let s = store.filteredSummary
                    HStack {
                        summaryMetric("匹配单数", "\(s.orderCount) 单", color: .blue)
                        Divider()
                        summaryMetric("定金合计", "¥\(store.formatMoney(s.totalDeposit))", color: .indigo)
                        Divider()
                        summaryMetric("尾款合计", "¥\(store.formatMoney(s.totalBalance))", color: .orange)
                        Divider()
                        summaryMetric("总额合计", "¥\(store.formatMoney(s.totalRevenue))", color: .green)
                    }
                    .padding(.vertical, 4)
                }

                // 匹配明细列表
                Section("匹配明细 (\(store.filteredRecords.count))") {
                    if store.filteredRecords.isEmpty {
                        Text("没有符合当前筛选条件的订单")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(store.filteredRecords) { record in
                            BookingRowView(
                                record: record,
                                anomalies: store.analyzer.detectAnomalies(for: record),
                                formatMoney: store.formatMoney
                            )
                        }
                    }
                }
            }
            .navigationTitle("组合筛选")
            .keyboardDismissible()
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        let text = store.formatter.filteredReport(
                            records: store.filteredRecords,
                            criteria: store.filterCriteria,
                            fileName: store.workbook?.fileName ?? "档期表"
                        )
                        store.copyToClipboard(text, label: "当前筛选结果")
                    } label: {
                        Label("复制结果", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }

    private func summaryMetric(_ title: String, _ value: String, color: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(color)
                .minimumScaleFactor(0.7)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}
