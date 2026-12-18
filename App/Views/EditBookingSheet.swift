import SwiftUI
import ScheduleCore

struct EditBookingSheet: View {
    @EnvironmentObject var store: ScheduleStore
    @Environment(\.dismiss) var dismiss

    let original: BookingRecord

    @State private var customerName: String
    @State private var contact: String
    @State private var appointmentDay: String
    @State private var appointmentTime: String
    @State private var depositText: String
    @State private var balanceText: String
    @State private var totalText: String
    @State private var makeupArtist: String
    @State private var photographer: String
    @State private var preRemark: String
    @State private var postRemark: String
    @State private var isBalancePaid: Bool
    @State private var isSaving: Bool = false

    init(record: BookingRecord, formatMoney: (Double) -> String) {
        self.original = record
        _customerName = State(initialValue: record.customerName)
        _contact = State(initialValue: record.contact)
        _appointmentDay = State(initialValue: record.appointmentDay)
        _appointmentTime = State(initialValue: record.appointmentTime)
        _depositText = State(initialValue: record.hasDepositValue ? formatMoney(record.deposit) : "")
        _balanceText = State(initialValue: record.hasBalanceValue ? formatMoney(record.balance) : "")
        _totalText = State(initialValue: record.hasTotalValue ? formatMoney(record.totalAmount) : formatMoney(record.effectiveTotal))
        _makeupArtist = State(initialValue: record.makeupArtist)
        _photographer = State(initialValue: record.photographer)
        _preRemark = State(initialValue: record.preRemark)
        _postRemark = State(initialValue: record.postRemark)
        _isBalancePaid = State(initialValue: record.isBalancePaid)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("订单位置：\(original.sheetName) · 第 \(original.rowNumber) 行") {
                    row("客人姓名", text: $customerName)
                    row("联系方式", text: $contact)
                    row("预约日期", text: $appointmentDay)
                    row("预约时间", text: $appointmentTime)
                }

                Section("金额与尾款状态（改定金/尾款自动算总额）") {
                    row("定金 (¥)", text: $depositText, keyboard: .decimalPad)
                        .onChange(of: depositText) { _ in recalcTotal() }
                    row("尾款 (¥)", text: $balanceText, keyboard: .decimalPad)
                        .onChange(of: balanceText) { _ in recalcTotal() }
                    row("总额 (¥)", text: $totalText, keyboard: .decimalPad)
                    Toggle(isOn: $isBalancePaid) {
                        HStack {
                            Text("尾款已结清")
                            Spacer()
                            Text(isBalancePaid ? "已结清" : "未结清")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(isBalancePaid ? .green : .red)
                        }
                    }
                }

                Section("服务人员与备注") {
                    row("化妆师", text: $makeupArtist, placeholder: "多人用 / 分隔")
                    row("摄影师", text: $photographer, placeholder: "多人用 / 分隔")
                    row("备注（前）", text: $preRemark)
                    row("备注（后）", text: $postRemark)
                }

                Section {
                    Button {
                        Task { await save() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSaving {
                                ProgressView().padding(.trailing, 6)
                                Text("正在同步...")
                            } else {
                                Text(store.isUsingCloudSource ? "保存并同步到腾讯文档" : "保存修改")
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(isSaving)
                }
            }
            .navigationTitle("编辑订单")
            .navigationBarTitleDisplayMode(.inline)
            .keyboardDismissible()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, text: Binding<String>, placeholder: String = "", keyboard: UIKeyboardType = .default) -> some View {
        HStack {
            Text(title)
                .foregroundColor(.secondary)
                .frame(width: 96, alignment: .leading)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
        }
    }

    private func recalcTotal() {
        let d = Double(depositText.trimmingCharacters(in: .whitespaces))
        let b = Double(balanceText.trimmingCharacters(in: .whitespaces))
        if d != nil || b != nil {
            let sum = (d ?? 0) + (b ?? 0)
            totalText = store.formatMoney(sum)
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let dVal = Double(depositText.trimmingCharacters(in: .whitespaces))
        let bVal = Double(balanceText.trimmingCharacters(in: .whitespaces))
        let tVal = Double(totalText.trimmingCharacters(in: .whitespaces))
        let updated = BookingRecord(
            id: original.id,
            sheetName: original.sheetName,
            monthNumber: original.monthNumber,
            rowNumber: original.rowNumber,
            serialNo: original.serialNo,
            customerName: customerName.trimmingCharacters(in: .whitespaces),
            contact: contact.trimmingCharacters(in: .whitespaces),
            appointmentDay: appointmentDay.trimmingCharacters(in: .whitespaces),
            appointmentTime: appointmentTime.trimmingCharacters(in: .whitespaces),
            preRemark: preRemark.trimmingCharacters(in: .whitespaces),
            deposit: dVal ?? 0,
            balance: bVal ?? 0,
            totalAmount: tVal ?? ((dVal ?? 0) + (bVal ?? 0)),
            hasDepositValue: dVal != nil,
            hasBalanceValue: bVal != nil,
            hasTotalValue: tVal != nil || dVal != nil || bVal != nil,
            makeupArtist: makeupArtist.trimmingCharacters(in: .whitespaces),
            photographer: photographer.trimmingCharacters(in: .whitespaces),
            postRemark: postRemark.trimmingCharacters(in: .whitespaces),
            isBalancePaid: isBalancePaid,
            balanceStatus: isBalancePaid ? "已结清" : "未结清"
        )
        let ok = await store.updateBooking(updated)
        if ok { dismiss() }
    }
}
