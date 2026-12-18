import SwiftUI
import ScheduleCore

struct QuickAddTabView: View {
    @EnvironmentObject var store: ScheduleStore
    let onOpenCloudSettings: () -> Void

    @State private var rawInput: String = ""
    @State private var draft = ParsedBookingDraft()
    @State private var depositText: String = ""
    @State private var balanceText: String = ""
    @State private var totalText: String = ""
    @State private var hasParsedOnce: Bool = false

    private var sheetOptions: [String] {
        let existing = store.workbook?.sheetNames ?? []
        return existing.isEmpty ? (1...12).map { "\($0)月" } : existing
    }

    var body: some View {
        NavigationStack {
            Form {
                // 1. 腾讯文档连接状态横幅
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: store.tencentConfig.isConfigured ? "icloud.fill" : "icloud.slash")
                            .foregroundColor(store.tencentConfig.isConfigured ? .blue : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.tencentConfig.isConfigured ? "已绑定腾讯文档：\(store.tencentConfig.displayTitle)" : "尚未绑定腾讯文档")
                                .font(.subheadline.weight(.semibold))
                            Text(store.tencentConfig.isConfigured ? "提交后将自动写入对应月份工作表的下一空行" : "点击右侧配置凭证与表格链接，或先本地试用")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("设置", action: onOpenCloudSettings)
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                    }
                }

                // 2. 模糊自然语言输入区
                Section {
                    TextEditor(text: $rawInput)
                        .frame(minHeight: 88)
                        .font(.body)
                        .onChange(of: rawInput) { newValue in
                            parseNow(newValue)
                        }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            exampleChip("x先生 1/2 12:00 定金100 尾款299")
                            exampleChip("林小姐 3月15日 下午2点半 婚纱套系 定金2000 尾款3999 摄影阿哲 化妆小美")
                            exampleChip("周女士 5.20 9:30 定500 总1999 13800138001 大川 琪琪 外景")
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HStack {
                        Text("模糊输入（实时自动识别）")
                        Spacer()
                        if !rawInput.isEmpty {
                            Button("清空") {
                                rawInput = ""
                                resetDraft()
                            }
                            .font(.caption)
                        }
                    }
                } footer: {
                    Text("直接打一句话即可：支持日期（1/2、3月15日）、时间（12:00、下午2点半）、金额（定金/尾款/总额，自动算总额）、手机号、摄影师/化妆师及备注。")
                }

                // 3. 实时解析结果预览 & 可微调表单
                Section("识别结果（可点击微调）") {
                    Picker("写入月份工作表", selection: $draft.targetSheetName) {
                        ForEach(sheetOptions, id: \.self) { sheet in
                            Text(sheet).tag(sheet)
                        }
                    }

                    labeledField("客人姓名", text: $draft.customerName, placeholder: "如 x先生")
                    labeledField("联系方式", text: $draft.contact, placeholder: "手机号或微信号")
                    labeledField("预约日期（日）", text: $draft.appointmentDay, placeholder: "如 2日")
                    labeledField("预约时间", text: $draft.appointmentTime, placeholder: "如 12:00")
                    labeledField("定金 (¥)", text: $depositText, placeholder: "0", keyboard: .decimalPad)
                    labeledField("尾款 (¥)", text: $balanceText, placeholder: "0", keyboard: .decimalPad)
                    labeledField("总额 (¥)", text: $totalText, placeholder: "自动=定金+尾款", keyboard: .decimalPad)
                    labeledField("摄影师", text: $draft.photographer, placeholder: "如 阿哲")
                    labeledField("化妆师", text: $draft.makeupArtist, placeholder: "如 小美")
                    labeledField("备注（前）", text: $draft.preRemark, placeholder: "套餐/拍摄内容")
                    labeledField("备注（后）", text: $draft.postRemark, placeholder: "补充说明")
                }

                // 4. 提交写入按钮
                Section {
                    if store.tencentConfig.isConfigured {
                        Button {
                            Task {
                                let finalDraft = finalizedDraft()
                                let ok = await store.submitBookingToTencentDocs(finalDraft)
                                if ok {
                                    rawInput = ""
                                    resetDraft()
                                }
                            }
                        } label: {
                            HStack {
                                Spacer()
                                if store.isWritingCloud {
                                    ProgressView()
                                        .padding(.trailing, 6)
                                    Text("正在写入腾讯文档...")
                                } else {
                                    Image(systemName: "icloud.and.arrow.up.fill")
                                    Text("一键写入腾讯文档（\(draft.targetSheetName.isEmpty ? "1月" : draft.targetSheetName)）")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        .disabled(store.isWritingCloud || !canSubmit)
                    } else {
                        Button {
                            onOpenCloudSettings()
                        } label: {
                            HStack {
                                Spacer()
                                Image(systemName: "link.badge.plus")
                                Text("先绑定腾讯文档账号与表格")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                    }

                    Button {
                        let finalDraft = finalizedDraft()
                        store.appendBookingLocally(finalDraft)
                        rawInput = ""
                        resetDraft()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "square.and.arrow.down")
                            Text("仅写入当前本地账本预览")
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .navigationTitle("模糊快录")
            .keyboardDismissible()
            .onAppear {
                if draft.targetSheetName.isEmpty {
                    draft.targetSheetName = sheetOptions.first ?? "1月"
                }
            }
        }
    }

    private var canSubmit: Bool {
        !draft.customerName.trimmingCharacters(in: .whitespaces).isEmpty
            || !depositText.isEmpty
            || !balanceText.isEmpty
            || !totalText.isEmpty
    }

    private func parseNow(_ text: String) {
        let parsed = store.smartParser.parse(
            text,
            knownPhotographers: store.knownPhotographers,
            knownMakeupArtists: store.knownMakeupArtists,
            availableSheets: sheetOptions
        )
        draft = parsed
        depositText = formatOptionalNumber(parsed.deposit)
        balanceText = formatOptionalNumber(parsed.balance)
        totalText = formatOptionalNumber(parsed.totalAmount)
        hasParsedOnce = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func finalizedDraft() -> ParsedBookingDraft {
        var result = draft
        result.deposit = Double(depositText.trimmingCharacters(in: .whitespaces))
        result.balance = Double(balanceText.trimmingCharacters(in: .whitespaces))
        if let t = Double(totalText.trimmingCharacters(in: .whitespaces)) {
            result.totalAmount = t
        } else if let d = result.deposit, let b = result.balance {
            result.totalAmount = d + b
        } else {
            result.totalAmount = nil
        }
        if result.targetSheetName.isEmpty {
            result.targetSheetName = sheetOptions.first ?? "1月"
        }
        return result
    }

    private func resetDraft() {
        draft = ParsedBookingDraft(targetSheetName: sheetOptions.first ?? "1月")
        depositText = ""
        balanceText = ""
        totalText = ""
        hasParsedOnce = false
    }

    private func formatOptionalNumber(_ val: Double?) -> String {
        guard let v = val else { return "" }
        if abs(v - v.rounded()) < 0.005 {
            return String(format: "%.0f", v)
        }
        return String(format: "%.2f", v)
    }

    private func exampleChip(_ text: String) -> some View {
        Button {
            rawInput = text
            parseNow(text)
        } label: {
            Text("试一试：\(text)")
                .font(.caption2)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.12))
                .foregroundColor(.accentColor)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func labeledField(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        HStack {
            Text(title)
                .foregroundColor(.secondary)
                .frame(width: 110, alignment: .leading)
            TextField(placeholder, text: text)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
        }
    }
}
