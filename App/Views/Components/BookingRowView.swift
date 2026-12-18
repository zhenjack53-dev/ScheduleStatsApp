import SwiftUI
import ScheduleCore

struct BookingRowView: View {
    let record: BookingRecord
    let anomalies: [AnomalyType]
    let formatMoney: (Double) -> String

    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 第一行：月份日期 + 客人姓名 + 总额
            HStack(alignment: .firstTextBaseline) {
                Text(dateBadgeText)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())

                Text(record.customerName.isEmpty ? "(未填客人姓名)" : record.customerName)
                    .font(.headline)
                    .foregroundColor(record.customerName.isEmpty ? .secondary : .primary)
                    .lineLimit(1)

                Spacer()

                Text("¥\(formatMoney(record.effectiveTotal))")
                    .font(.headline.monospacedDigit())
                    .foregroundColor(.primary)
            }

            // 第二行：金额拆解 + 人员
            HStack(spacing: 12) {
                Label("定 ¥\(formatMoney(record.deposit))", systemImage: "banknote")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)

                Label("尾 ¥\(formatMoney(record.balance))", systemImage: "yensign.circle")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(anomalies.contains(.unpaidBalance) ? .orange : .secondary)

                Spacer()

                if !record.photographer.isEmpty {
                    Text("摄:\(record.photographer)")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
                if !record.makeupArtist.isEmpty {
                    Text("妆:\(record.makeupArtist)")
                        .font(.caption)
                        .foregroundColor(.purple)
                }
            }

            // 第三行：异常标签
            if !anomalies.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(anomalies) { type in
                            Text(type.shortTag)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(badgeColor(for: type).opacity(0.15))
                                .foregroundColor(badgeColor(for: type))
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            // 备注简要展示 / 展开详情
            if !record.combinedRemarks.isEmpty {
                Text("备注：\(record.combinedRemarks)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(expanded ? nil : 1)
            }

            if expanded {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    if !record.serialNo.isEmpty {
                        detailLine("序号", record.serialNo)
                    }
                    if !record.contact.isEmpty {
                        detailLine("联系方式", record.contact)
                    }
                    detailLine("所在工作表", "\(record.sheetName) · 第 \(record.rowNumber) 行")
                    if !record.preRemark.isEmpty {
                        detailLine("备注（前）", record.preRemark)
                    }
                    if !record.postRemark.isEmpty {
                        detailLine("备注（后）", record.postRemark)
                    }
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.18)) {
                expanded.toggle()
            }
        }
    }

    private var dateBadgeText: String {
        let parts = [record.sheetName, record.appointmentDay, record.appointmentTime]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? record.sheetName : parts.joined(separator: " ")
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text("\(label)：")
                .foregroundColor(.secondary)
            Text(value)
                .foregroundColor(.primary)
                .textSelection(.enabled)
        }
    }

    private func badgeColor(for type: AnomalyType) -> Color {
        switch type {
        case .unpaidBalance: return .orange
        case .amountMismatch: return .red
        case .missingPhotographer, .missingMakeupArtist: return .purple
        case .missingInfo: return .gray
        }
    }
}
