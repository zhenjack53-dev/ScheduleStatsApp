import SwiftUI
import ScheduleCore

struct StaffTabView: View {
    @EnvironmentObject var store: ScheduleStore
    @State private var selectedRole: StaffRole = .photographer
    @State private var selectedSheet: String? = nil
    @State private var inspectedStaff: StaffStat? = nil

    private var stats: [StaffStat] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.staffStats(for: wb, role: selectedRole, sheetName: selectedSheet)
    }

    private var maxOrderCount: Int {
        max(1, stats.map(\.summary.orderCount).max() ?? 1)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 角色切换 + 月份范围选择
                VStack(spacing: 10) {
                    Picker("角色", selection: $selectedRole) {
                        ForEach(StaffRole.allCases) { role in
                            Text(role.rawValue).tag(role)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            monthChip(title: "全年", value: nil)
                            ForEach(store.workbook?.sheetNames ?? [], id: \.self) { sheet in
                                monthChip(title: sheet, value: sheet)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.vertical, 10)
                .background(Color(.systemGroupedBackground))

                List {
                    if stats.isEmpty {
                        Text("当前范围内暂无\(selectedRole.rawValue)接单记录")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(Array(stats.enumerated()), id: \.element.id) { index, item in
                            Button {
                                inspectedStaff = item
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("\(index + 1)")
                                            .font(.caption.weight(.bold).monospacedDigit())
                                            .frame(width: 22, height: 22)
                                            .background(item.isUnassigned ? Color.orange.opacity(0.2) : Color.accentColor.opacity(0.15))
                                            .foregroundColor(item.isUnassigned ? .orange : .accentColor)
                                            .clipShape(Circle())

                                        Text(item.name)
                                            .font(.headline)
                                            .foregroundColor(item.isUnassigned ? .orange : .primary)

                                        Spacer()

                                        Text("\(item.summary.orderCount) 单")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(.accentColor)
                                    }

                                    // 占比进度条
                                    GeometryReader { geo in
                                        let ratio = CGFloat(item.summary.orderCount) / CGFloat(maxOrderCount)
                                        ZStack(alignment: .leading) {
                                            Capsule()
                                                .fill(Color(.systemGray5))
                                                .frame(height: 6)
                                            Capsule()
                                                .fill(item.isUnassigned ? Color.orange : Color.accentColor)
                                                .frame(width: max(8, geo.size.width * ratio), height: 6)
                                        }
                                    }
                                    .frame(height: 6)

                                    HStack {
                                        Text("定金 ¥\(store.formatMoney(item.summary.totalDeposit))")
                                        Text("·")
                                        Text("尾款 ¥\(store.formatMoney(item.summary.totalBalance))")
                                        Spacer()
                                        Text("总额 ¥\(store.formatMoney(item.summary.totalRevenue))")
                                            .fontWeight(.semibold)
                                            .foregroundColor(.primary)
                                    }
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                }
            }
            .navigationTitle("人员统计")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let wb = store.workbook {
                            let text = store.formatter.staffReport(
                                workbook: wb,
                                role: selectedRole,
                                sheetName: selectedSheet
                            )
                            store.copyToClipboard(text, label: "\(selectedRole.rawValue)统计报告")
                        }
                    } label: {
                        Label("复制统计", systemImage: "doc.on.doc")
                    }
                }
            }
            .sheet(item: $inspectedStaff) { staff in
                StaffDetailSheet(staff: staff, scopeTitle: selectedSheet ?? "全年")
            }
        }
    }

    private func monthChip(title: String, value: String?) -> some View {
        let isSelected = selectedSheet == value
        return Button {
            selectedSheet = value
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                .foregroundColor(isSelected ? Color(.systemBackground) : .primary)
                .clipShape(Capsule())
        }
    }
}

private struct StaffDetailSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss
    let staff: StaffStat
    let scopeTitle: String

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("接单数").font(.caption).foregroundColor(.secondary)
                            Text("\(staff.summary.orderCount) 单").font(.headline)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("总额合计").font(.caption).foregroundColor(.secondary)
                            Text("¥\(store.formatMoney(staff.summary.totalRevenue))").font(.headline.monospacedDigit())
                        }
                    }
                    HStack {
                        Text("定金合计：¥\(store.formatMoney(staff.summary.totalDeposit))")
                        Spacer()
                        Text("尾款合计：¥\(store.formatMoney(staff.summary.totalBalance))")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
                }

                Section("匹配订单明细 (\(staff.records.count))") {
                    ForEach(staff.records) { record in
                        BookingRowView(
                            record: record,
                            anomalies: store.analyzer.detectAnomalies(for: record),
                            formatMoney: store.formatMoney
                        )
                    }
                }
            }
            .navigationTitle("\(staff.name) · \(scopeTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("复制明细") {
                        var criteria = FilterCriteria()
                        if scopeTitle != "全年" { criteria.selectedSheet = scopeTitle }
                        if staff.role == .photographer {
                            criteria.selectedPhotographer = staff.isUnassigned ? "__UNASSIGNED__" : staff.name
                        } else {
                            criteria.selectedMakeupArtist = staff.isUnassigned ? "__UNASSIGNED__" : staff.name
                        }
                        let text = store.formatter.filteredReport(
                            records: staff.records,
                            criteria: criteria,
                            fileName: store.workbook?.fileName ?? "档期表"
                        )
                        store.copyToClipboard(text, label: "\(staff.name)对账明细")
                    }
                }
            }
        }
    }
}
