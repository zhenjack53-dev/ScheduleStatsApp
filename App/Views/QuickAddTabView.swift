import SwiftUI
import PhotosUI
import UIKit
import ScheduleCore

struct QuickAddTabView: View {
    @EnvironmentObject var store: ScheduleStore
    let onOpenCloudSettings: () -> Void
    let onOpenAIAssistant: () -> Void
    let onOpenAISettings: () -> Void

    private enum Field: Int, CaseIterable, Hashable {
        case rawInput
        case customerName
        case contact
        case appointmentDay
        case appointmentTime
        case deposit
        case balance
        case total
        case photographer
        case makeupArtist
        case preRemark
        case postRemark
    }

    @FocusState private var focusedField: Field?
    @State private var rawInput: String = ""
    @State private var draft = ParsedBookingDraft()
    @State private var depositText: String = ""
    @State private var balanceText: String = ""
    @State private var totalText: String = ""
    @State private var isApplyingParse: Bool = false
    @State private var isAIParsing: Bool = false
    @State private var isAIImageParsing: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var pickedPreviewImage: UIImage? = nil
    @State private var aiBatchDrafts: [ParsedBookingDraft] = []
    @State private var isBatchWriting: Bool = false

    private var sheetOptions: [String] {
        let existing = store.workbook?.sheetNames ?? []
        return existing.isEmpty ? (1...12).map { "\($0)月" } : existing
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        // 1. 腾讯文档连接状态卡片
                        cloudStatusCard

                        // 2. 模糊自然语言输入卡片
                        fuzzyInputCard

                        // 2.2 AI 批量拆单结果卡片
                        if aiBatchDrafts.count > 1 {
                            aiBatchCard
                        }

                        // 2.5 撞档提醒横幅
                        if !conflictWarningText.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                Text("撞档提醒：\(conflictWarningText)")
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.primary)
                                Spacer()
                            }
                            .padding(12)
                            .background(Color.orange.opacity(0.14))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        // 3. 识别结果与微调卡片
                        fieldsCard

                        // 4. 提交写入按钮区
                        submitButtons
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .background(Color(.systemGroupedBackground))
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: focusedField) { newField in
                    guard let field = newField else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(field, anchor: .center)
                        }
                    }
                }
            }
            .navigationTitle("模糊快录")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: onOpenAIAssistant) {
                        Label("AI 助手", systemImage: "sparkles")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Button {
                        moveFocus(by: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(focusedField == nil || focusedField == Field.allCases.first)

                    Button {
                        moveFocus(by: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(focusedField == nil || focusedField == Field.allCases.last)

                    Spacer()

                    Button("完成") {
                        focusedField = nil
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if draft.targetSheetName.isEmpty {
                    draft.targetSheetName = sheetOptions.first ?? "1月"
                }
            }
        }
    }

    // MARK: - Subviews

    private var cloudStatusCard: some View {
        HStack(spacing: 10) {
            Image(systemName: store.tencentConfig.isConfigured ? "icloud.fill" : "icloud.slash")
                .foregroundColor(store.tencentConfig.isConfigured ? .accentColor : .orange)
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
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var fuzzyInputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("模糊输入（实时自动识别）")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button("粘贴并识别") {
                    if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                        rawInput = pasted
                        parseNow(pasted)
                        store.showToast("已粘贴并识别")
                    } else {
                        store.showToast("剪贴板为空")
                    }
                }
                .font(.caption.weight(.semibold))
                if !rawInput.isEmpty {
                    Button("清空") {
                        rawInput = ""
                        resetDraft()
                    }
                    .font(.caption)
                    .padding(.leading, 8)
                }
            }

            TextField("例如：x先生 1/2 12:00 定金100 尾款299", text: $rawInput, axis: .vertical)
                .lineLimit(3...5)
                .focused($focusedField, equals: .rawInput)
                .padding(10)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onChange(of: rawInput) { newValue in
                    parseNow(newValue)
                }
                .id(Field.rawInput)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    exampleChip("x先生 1/2 12:00 定金100 尾款299")
                    exampleChip("林小姐 3月15日 下午2点半 婚纱套系 定金2000 尾款3999 摄影阿哲 化妆小美")
                    exampleChip("周女士 5.20 9:30 定500 总1999 13800138001 大川 琪琪 外景")
                }
            }

            Text("支持日期（1/2、3月15日）、时间（12:00、下午2点半）、定金/尾款/总额、手机号、摄影师/化妆师及备注。")
                .font(.caption2)
                .foregroundColor(.secondary)

            HStack(spacing: 10) {
                Button {
                    runAITextParse()
                } label: {
                    HStack(spacing: 6) {
                        if isAIParsing {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isAIParsing ? "AI 解析中..." : "AI 深度解析")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color.accentColor)
                    .foregroundColor(Color(.systemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .disabled(isAIParsing || isAIImageParsing)

                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    HStack(spacing: 6) {
                        if isAIImageParsing {
                            ProgressView().scaleEffect(0.75)
                        } else {
                            Image(systemName: "photo.on.rectangle.angled")
                        }
                        Text(isAIImageParsing ? "识图中..." : "识别聊天截图")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .foregroundColor(.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .disabled(isAIParsing || isAIImageParsing)
                .onChange(of: selectedPhotoItem) { newItem in
                    guard let item = newItem else { return }
                    runAIImageParse(item: item)
                }
            }

            if let img = pickedPreviewImage {
                HStack(spacing: 10) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已载入聊天记录截图")
                            .font(.caption.weight(.semibold))
                        Text("转账记录已默认归入定金，可核对下方结果")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("清除") {
                        pickedPreviewImage = nil
                        selectedPhotoItem = nil
                    }
                    .font(.caption)
                }
                .padding(8)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var aiBatchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AI 批量识别到 \(aiBatchDrafts.count) 条订单")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(isBatchWriting ? "写入中..." : "全部写入") {
                    runBatchWrite()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .disabled(isBatchWriting)

                Button("取消") {
                    aiBatchDrafts.removeAll()
                }
                .font(.caption)
            }

            ForEach(Array(aiBatchDrafts.enumerated()), id: \.offset) { idx, item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(idx + 1). \(item.customerName.isEmpty ? "未填姓名" : item.customerName) · \(item.targetSheetName) \(item.appointmentDay) \(item.appointmentTime)")
                            .font(.caption.weight(.semibold))
                        Text("定¥\(formatOptionalNumber(item.deposit)) 尾¥\(formatOptionalNumber(item.balance)) 总¥\(formatOptionalNumber(item.totalAmount)) · 摄:\(item.photographer.isEmpty ? "-" : item.photographer) 妆:\(item.makeupArtist.isEmpty ? "-" : item.makeupArtist)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("微调") {
                        applyAIDraft(item)
                        store.showToast("已填入下方表单")
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var fieldsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("识别结果（可点击微调）")
                .font(.footnote.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.bottom, 10)

            VStack(spacing: 0) {
                Group {
                    HStack {
                        Text("写入月份工作表")
                            .foregroundColor(.secondary)
                        Spacer()
                        Picker("写入月份工作表", selection: $draft.targetSheetName) {
                            ForEach(sheetOptions, id: \.self) { sheet in
                                Text(sheet).tag(sheet)
                            }
                        }
                        .labelsHidden()
                    }
                    .padding(.vertical, 10)

                    Divider()
                    fieldRow("客人姓名", text: $draft.customerName, placeholder: "如 x先生", field: .customerName)
                    Divider()
                    fieldRow("联系方式", text: $draft.contact, placeholder: "手机号或微信号", field: .contact)
                    Divider()
                    fieldRow("预约日期（日）", text: $draft.appointmentDay, placeholder: "如 2日", field: .appointmentDay)
                    Divider()
                    fieldRow("预约时间", text: $draft.appointmentTime, placeholder: "如 12:00", field: .appointmentTime)
                }

                Group {
                    Divider()
                    fieldRow("定金 (¥)", text: $depositText, placeholder: "0", field: .deposit, keyboard: .decimalPad)
                        .onChange(of: depositText) { _ in recalculateTotalFromDepositAndBalance() }
                    Divider()
                    fieldRow("尾款 (¥)", text: $balanceText, placeholder: "0", field: .balance, keyboard: .decimalPad)
                        .onChange(of: balanceText) { _ in recalculateTotalFromDepositAndBalance() }
                    Divider()
                    fieldRow("总额 (¥)", text: $totalText, placeholder: "输入定金和尾款自动计算", field: .total, keyboard: .decimalPad)
                    Divider()
                    fieldRow("摄影师", text: $draft.photographer, placeholder: "点下方快捷选择或手输", field: .photographer)
                    if !store.knownPhotographers.isEmpty {
                        quickStaffChips(names: store.knownPhotographers, current: $draft.photographer)
                    }
                    Divider()
                    fieldRow("化妆师", text: $draft.makeupArtist, placeholder: "点下方快捷选择或手输", field: .makeupArtist)
                    if !store.knownMakeupArtists.isEmpty {
                        quickStaffChips(names: store.knownMakeupArtists, current: $draft.makeupArtist)
                    }
                }

                Group {
                    Divider()
                    fieldRow("备注（前）", text: $draft.preRemark, placeholder: "套餐/拍摄内容", field: .preRemark)
                    Divider()
                    fieldRow("备注（后）", text: $draft.postRemark, placeholder: "补充说明", field: .postRemark)
                    Divider()
                    HStack {
                        Text("尾款状态")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button {
                            draft.balanceStatus = (draft.balanceStatus == "已结清") ? "未结清" : "已结清"
                        } label: {
                            Text("\(draft.balanceStatus)（点击切换）")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(draft.balanceStatus == "已结清" ? Color.green.opacity(0.15) : Color.red.opacity(0.14))
                                .foregroundColor(draft.balanceStatus == "已结清" ? .green : .red)
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.vertical, 10)
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var submitButtons: some View {
        VStack(spacing: 10) {
            if store.tencentConfig.isConfigured {
                Button {
                    focusedField = nil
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
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .disabled(store.isWritingCloud || !canSubmit)
            } else {
                Button(action: onOpenCloudSettings) {
                    HStack {
                        Spacer()
                        Image(systemName: "link.badge.plus")
                        Text("先绑定腾讯文档账号与表格")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .foregroundStyle(Color(.systemBackground))
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button {
                focusedField = nil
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
                .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .disabled(!canSubmit)
        }
    }

    // MARK: - Helpers

    private var conflictWarningText: String {
        guard let wb = store.workbook else { return "" }
        let targetDay = store.analyzer.extractDayNumber(from: draft.appointmentDay)
        guard targetDay > 0 else { return "" }
        let qTime = store.analyzer.parseTimeMinutes(from: draft.appointmentTime)
        let qPhotos = BookingRecord.splitStaffNames(draft.photographer)
        let qMakeups = BookingRecord.splitStaffNames(draft.makeupArtist)
        guard !qPhotos.isEmpty || !qMakeups.isEmpty else { return "" }

        var warnings: [String] = []
        for r in wb.records where r.sheetName == draft.targetSheetName {
            guard store.analyzer.extractDayNumber(from: r.appointmentDay) == targetDay else { continue }
            let rTime = store.analyzer.parseTimeMinutes(from: r.appointmentTime)
            let closeInTime = qTime == 9999 || rTime == 9999 || abs(qTime - rTime) <= 120
            guard closeInTime else { continue }
            for p in qPhotos where r.photographerList.contains(p) {
                warnings.append("摄影师「\(p)」当天 \(r.appointmentTime) 已有「\(r.customerName)」")
            }
            for m in qMakeups where r.makeupArtistList.contains(m) {
                warnings.append("化妆师「\(m)」当天 \(r.appointmentTime) 已有「\(r.customerName)」")
            }
        }
        return warnings.prefix(2).joined(separator: "；")
    }

    private func quickStaffChips(names: [String], current: Binding<String>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(names, id: \.self) { name in
                    let list = BookingRecord.splitStaffNames(current.wrappedValue)
                    let active = list.contains(name)
                    Button {
                        var arr = list
                        if active {
                            arr.removeAll { $0 == name }
                        } else {
                            arr.append(name)
                        }
                        current.wrappedValue = arr.joined(separator: "/")
                    } label: {
                        Text(active ? "✓ \(name)" : "+ \(name)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(active ? Color.accentColor : Color(.tertiarySystemGroupedBackground))
                            .foregroundColor(active ? Color(.systemBackground) : .primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 8)
        }
    }

    private var canSubmit: Bool {
        !draft.customerName.trimmingCharacters(in: .whitespaces).isEmpty
            || !depositText.isEmpty
            || !balanceText.isEmpty
            || !totalText.isEmpty
    }

    private func moveFocus(by delta: Int) {
        let all = Field.allCases
        guard let current = focusedField, let idx = all.firstIndex(of: current) else { return }
        let nextIdx = idx + delta
        if all.indices.contains(nextIdx) {
            focusedField = all[nextIdx]
        }
    }

    private func recalculateTotalFromDepositAndBalance() {
        guard !isApplyingParse else { return }
        let dStr = depositText.trimmingCharacters(in: .whitespacesAndNewlines)
        let bStr = balanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = Double(dStr)
        let b = Double(bStr)
        if d != nil || b != nil {
            let sum = (d ?? 0) + (b ?? 0)
            totalText = formatOptionalNumber(sum)
        } else {
            totalText = ""
        }
    }

    private func parseNow(_ text: String) {
        isApplyingParse = true
        defer { isApplyingParse = false }
        let parsed = store.smartParser.parse(
            text,
            knownPhotographers: store.knownPhotographers,
            knownMakeupArtists: store.knownMakeupArtists,
            availableSheets: sheetOptions
        )
        draft = parsed
        depositText = formatOptionalNumber(parsed.deposit)
        balanceText = formatOptionalNumber(parsed.balance)
        if let t = parsed.totalAmount {
            totalText = formatOptionalNumber(t)
        } else if parsed.deposit != nil || parsed.balance != nil {
            totalText = formatOptionalNumber((parsed.deposit ?? 0) + (parsed.balance ?? 0))
        } else {
            totalText = ""
        }
    }

    private func finalizedDraft() -> ParsedBookingDraft {
        var result = draft
        result.deposit = Double(depositText.trimmingCharacters(in: .whitespaces))
        result.balance = Double(balanceText.trimmingCharacters(in: .whitespaces))
        if let t = Double(totalText.trimmingCharacters(in: .whitespaces)) {
            result.totalAmount = t
        } else if result.deposit != nil || result.balance != nil {
            result.totalAmount = (result.deposit ?? 0) + (result.balance ?? 0)
        } else {
            result.totalAmount = nil
        }
        if result.targetSheetName.isEmpty {
            result.targetSheetName = sheetOptions.first ?? "1月"
        }
        return result
    }

    private func applyAIDraft(_ parsed: ParsedBookingDraft) {
        isApplyingParse = true
        defer { isApplyingParse = false }
        var next = parsed
        if next.targetSheetName.isEmpty {
            next.targetSheetName = sheetOptions.first ?? "1月"
        }
        draft = next
        depositText = formatOptionalNumber(next.deposit)
        balanceText = formatOptionalNumber(next.balance)
        totalText = formatOptionalNumber(next.totalAmount)
    }

    private func runAITextParse() {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            store.showToast("请先输入或粘贴聊天记录")
            return
        }
        guard store.aiConfig.isConfigured else {
            onOpenAISettings()
            return
        }
        focusedField = nil
        isAIParsing = true
        Task {
            defer { isAIParsing = false }
            do {
                let items = try await store.aiParseText(trimmed)
                if let first = items.first {
                    applyAIDraft(first)
                    aiBatchDrafts = items.count > 1 ? items : []
                    store.showToast(items.count > 1 ? "AI 拆出 \(items.count) 单，可批量写入" : "AI 已精准填充")
                } else {
                    store.showToast("未识别出有效订单")
                }
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func runAIImageParse(item: PhotosPickerItem) {
        guard store.aiConfig.isConfigured else {
            selectedPhotoItem = nil
            onOpenAISettings()
            return
        }
        focusedField = nil
        isAIImageParsing = true
        Task {
            defer {
                isAIImageParsing = false
                selectedPhotoItem = nil
            }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self),
                      let uiImage = UIImage(data: rawData) else {
                    store.errorMessage = "无法读取所选图片"
                    return
                }
                pickedPreviewImage = uiImage
                let jpegData = uiImage.jpegData(compressionQuality: 0.72) ?? rawData
                let dataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
                let items = try await store.aiParseImageDataURL(dataURL)
                if let first = items.first {
                    applyAIDraft(first)
                    aiBatchDrafts = items.count > 1 ? items : []
                    store.showToast(items.count > 1 ? "识图拆出 \(items.count) 单，可批量写入" : "聊天截图已识别填充")
                } else {
                    store.showToast("未从截图中识别到预约信息")
                }
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private func runBatchWrite() {
        let items = aiBatchDrafts
        guard !items.isEmpty else { return }
        isBatchWriting = true
        Task {
            defer { isBatchWriting = false }
            var okCount = 0
            for item in items {
                if store.tencentConfig.isConfigured {
                    let ok = await store.submitBookingToTencentDocs(item)
                    if ok { okCount += 1 }
                } else {
                    store.appendBookingLocally(item)
                    okCount += 1
                }
            }
            aiBatchDrafts.removeAll()
            store.showToast("已批量写入 \(okCount) 条订单")
        }
    }

    private func resetDraft() {
        isApplyingParse = true
        defer { isApplyingParse = false }
        draft = ParsedBookingDraft(targetSheetName: sheetOptions.first ?? "1月")
        depositText = ""
        balanceText = ""
        totalText = ""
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

    private func fieldRow(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        field: Field,
        keyboard: UIKeyboardType = .default
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .frame(width: 112, alignment: .leading)
            TextField(placeholder, text: text)
                .font(.subheadline)
                .keyboardType(keyboard)
                .multilineTextAlignment(.trailing)
                .focused($focusedField, equals: field)
                .submitLabel(field == .postRemark ? .done : .next)
                .onSubmit {
                    if field == .postRemark {
                        focusedField = nil
                    } else {
                        moveFocus(by: 1)
                    }
                }
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = field
        }
        .id(field)
    }
}
