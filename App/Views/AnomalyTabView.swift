import SwiftUI
import ScheduleCore

struct AnomalyTabView: View {
    @EnvironmentObject var store: ScheduleStore
    @State private var selectedType: AnomalyType? = nil
    @State private var editingRecord: BookingRecord? = nil

    private var items: [AnomalyItem] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.allAnomalies(for: wb, filterType: selectedType)
    }

    private func count(for type: AnomalyType) -> Int {
        store.allAnomalies.filter { $0.types.contains(type) }.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 异常类型筛选标签栏
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        typeChip(title: "全部 (\(store.allAnomalies.count))", type: nil)
                        ForEach(AnomalyType.allCases) { type in
                            typeChip(title: "\(type.rawValue) (\(count(for: type)))", type: type)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 10)
                }
                .background(Color(.systemGroupedBackground))

                List {
                    if items.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.largeTitle)
                                .foregroundColor(.green)
                            Text("太棒了，当前没有发现异常订单")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                BookingRowView(
                                    record: item.record,
                                    anomalies: item.types,
                                    formatMoney: store.formatMoney
                                )
                                Text("提示：\(item.detailMessage)")
                                    .font(.caption)
                                    .foregroundColor(.red)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.08))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                HStack(spacing: 8) {
                                    Spacer()
                                    Button(item.record.isBalancePaid ? "改为未结清" : "标记已结清") {
                                        Task { await store.toggleBalanceStatus(for: item.record) }
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.bordered)
                                    Button("编辑订单") {
                                        editingRecord = item.record
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("异常与尾款提醒")
            .sheet(item: $editingRecord) { rec in
                EditBookingSheet(record: rec, formatMoney: { store.formatMoney($0) })
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        let text = store.formatter.anomalyReport(
                            items: items,
                            fileName: store.workbook?.fileName ?? "档期表"
                        )
                        store.copyToClipboard(text, label: "异常/尾款清单")
                    } label: {
                        Label("复制清单", systemImage: "doc.on.doc")
                    }
                    .disabled(items.isEmpty)
                }
            }
        }
    }

    private func typeChip(title: String, type: AnomalyType?) -> some View {
        let isSelected = selectedType == type
        return Button {
            selectedType = type
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? Color.orange : Color(.secondarySystemGroupedBackground))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
    }
}
