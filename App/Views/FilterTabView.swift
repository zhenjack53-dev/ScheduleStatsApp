import SwiftUI
import ScheduleCore

struct FilterTabView: View {
    @EnvironmentObject var store: ScheduleStore

    @State private var calendarExpanded = false
    @State private var expandedRecordId: UUID? = nil
    @State private var editingRecord: BookingRecord? = nil

    private var photographers: [String] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.allStaffNames(for: wb, role: .photographer)
    }

    private var makeupArtists: [String] {
        guard let wb = store.workbook else { return [] }
        return store.analyzer.allStaffNames(for: wb, role: .makeupArtist)
    }

    private var activeCalendarMonth: Int {
        if let sheet = store.filterCriteria.selectedSheet {
            let digits = sheet.filter(\.isNumber)
            if let m = Int(digits), (1...12).contains(m) { return m }
        }
        return Calendar.current.component(.month, from: Date())
    }

    private var activeCalendarYear: Int {
        Calendar.current.component(.year, from: Date())
    }

    private var bookedDaysInActiveMonth: Set<Int> {
        guard let wb = store.workbook else { return [] }
        let targetSheet = "\(activeCalendarMonth)月"
        var set = Set<Int>()
        for r in wb.records where r.sheetName == targetSheet {
            let d = store.analyzer.extractDayNumber(from: r.appointmentDay)
            if (1...31).contains(d) { set.insert(d) }
        }
        return set
    }

    private var filterDateTitle: String {
        let day = store.filterCriteria.selectedDay
        if day > 0 {
            let now = Date()
            let cal = Calendar.current
            let isToday = activeCalendarMonth == cal.component(.month, from: now) && day == cal.component(.day, from: now)
            return "\(activeCalendarMonth)月\(day)日\(isToday ? "（今天）" : "")"
        }
        if let sheet = store.filterCriteria.selectedSheet {
            return "\(sheet) · 不限日期"
        }
        return "不限日期"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    // 1. 月份 Tag 横向条
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            monthTag("全部月份", value: nil)
                            ForEach(store.workbook?.sheetNames ?? [], id: \.self) { sheet in
                                monthTag(sheet, value: sheet)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    // 2. 日历日期选择器卡片（支持「不限日期」和「今天」）
                    calendarCard
                        .padding(.horizontal, 16)

                    // 3. 客人姓名手动输入筛选 + 复制当日排班
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                            TextField("输入客人姓名筛选...", text: $store.filterCriteria.keyword)
                                .textInputAutocapitalization(.never)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(Capsule())

                        Button("复制排班") {
                            copyCurrentSchedule()
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemGroupedBackground))
                        .foregroundColor(.primary)
                        .clipShape(Capsule())

                        Button("不限") {
                            store.filterCriteria = FilterCriteria()
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(Color(.secondarySystemGroupedBackground))
                        .foregroundColor(.primary)
                        .clipShape(Capsule())
                    }
                    .padding(.horizontal, 16)

                    // 4. 员工横向列表筛选
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            staffChip("全部员工", isSelected: store.filterCriteria.selectedPhotographer == nil && store.filterCriteria.selectedMakeupArtist == nil) {
                                store.filterCriteria.selectedPhotographer = nil
                                store.filterCriteria.selectedMakeupArtist = nil
                            }
                            ForEach(photographers, id: \.self) { name in
                                staffChip("摄:\(name)", isSelected: store.filterCriteria.selectedPhotographer == name) {
                                    store.filterCriteria.selectedPhotographer = name
                                    store.filterCriteria.selectedMakeupArtist = nil
                                }
                            }
                            ForEach(makeupArtists, id: \.self) { name in
                                staffChip("妆:\(name)", isSelected: store.filterCriteria.selectedMakeupArtist == name) {
                                    store.filterCriteria.selectedMakeupArtist = name
                                    store.filterCriteria.selectedPhotographer = nil
                                }
                            }
                            staffChip("未分摄影", isSelected: store.filterCriteria.selectedPhotographer == "__UNASSIGNED__") {
                                store.filterCriteria.selectedPhotographer = "__UNASSIGNED__"
                                store.filterCriteria.selectedMakeupArtist = nil
                            }
                            staffChip("未分化妆", isSelected: store.filterCriteria.selectedMakeupArtist == "__UNASSIGNED__") {
                                store.filterCriteria.selectedMakeupArtist = "__UNASSIGNED__"
                                store.filterCriteria.selectedPhotographer = nil
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    // 5. 匹配汇总栏
                    let s = store.filteredSummary
                    HStack {
                        summaryMetric("匹配", "\(s.orderCount)单")
                        Divider().frame(height: 24)
                        summaryMetric("定金", "¥\(store.formatMoney(s.totalDeposit))")
                        Divider().frame(height: 24)
                        summaryMetric("尾款", "¥\(store.formatMoney(s.totalBalance))")
                        Divider().frame(height: 24)
                        summaryMetric("总额", "¥\(store.formatMoney(s.totalRevenue))", highlight: .green)
                    }
                    .padding(.vertical, 10)
                    .padding(.horizontal, 8)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .padding(.horizontal, 16)

                    // 6. 紧凑 2 行防乱客人卡片列表（按预约时间升序排列）
                    VStack(spacing: 0) {
                        if store.filteredRecords.isEmpty {
                            Text("当天/当前条件下暂无客人记录")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 28)
                                .frame(maxWidth: .infinity)
                        } else {
                            ForEach(store.filteredRecords) { record in
                                compactOrderRow(record)
                                if record.id != store.filteredRecords.last?.id {
                                    Divider().padding(.leading, 14)
                                }
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("档期筛选")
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
            .sheet(item: $editingRecord) { rec in
                EditBookingSheet(record: rec, formatMoney: { store.formatMoney($0) })
            }
        }
    }

    // MARK: - 日历卡片

    private var calendarCard: some View {
        VStack(spacing: 10) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        calendarExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                        Text(filterDateTitle)
                            .font(.subheadline.weight(.semibold))
                        Text(calendarExpanded ? "收起 ▴" : "选日期 ▾")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .foregroundColor(.primary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Button("不限日期") {
                        store.filterCriteria.selectedDay = 0
                        calendarExpanded = false
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(store.filterCriteria.selectedDay == 0 ? Color.accentColor : Color(.tertiarySystemGroupedBackground))
                    .foregroundColor(store.filterCriteria.selectedDay == 0 ? Color(.systemBackground) : .primary)
                    .clipShape(Capsule())

                    Button("今天") {
                        store.filterCriteria = ScheduleStore.makeTodayCriteria(availableSheets: store.workbook?.sheetNames)
                        calendarExpanded = false
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .foregroundColor(.primary)
                    .clipShape(Capsule())
                }
            }

            if calendarExpanded {
                calendarGrid
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var calendarGrid: some View {
        let cal = Calendar.current
        let comps = DateComponents(year: activeCalendarYear, month: activeCalendarMonth, day: 1)
        let firstDate = cal.date(from: comps) ?? Date()
        let firstWeekday = cal.component(.weekday, from: firstDate) - 1 // 0=日..6=六
        let daysInMonth = cal.range(of: .day, in: .month, for: firstDate)?.count ?? 30
        let now = Date()
        let todayM = cal.component(.month, from: now)
        let todayD = cal.component(.day, from: now)
        let booked = bookedDaysInActiveMonth
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

        return VStack(spacing: 6) {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(["日", "一", "二", "三", "四", "五", "六"], id: \.self) { w in
                    Text(w).font(.caption2).foregroundColor(.secondary)
                }
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(0..<(firstWeekday + daysInMonth), id: \.self) { idx in
                    if idx < firstWeekday {
                        Color.clear.frame(height: 36)
                    } else {
                        let d = idx - firstWeekday + 1
                        let isSelected = store.filterCriteria.selectedDay == d
                        let isToday = activeCalendarMonth == todayM && d == todayD
                        let hasBooking = booked.contains(d)
                        Button {
                            if store.filterCriteria.selectedSheet == nil {
                                let target = "\(activeCalendarMonth)月"
                                if store.workbook?.sheetNames.contains(target) == true {
                                    store.filterCriteria.selectedSheet = target
                                }
                            }
                            store.filterCriteria.selectedDay = d
                            calendarExpanded = false
                        } label: {
                            VStack(spacing: 2) {
                                Text("\(d)")
                                    .font(.caption.weight(.semibold))
                                Circle()
                                    .fill(hasBooking ? (isSelected ? Color(.systemBackground) : Color.accentColor) : Color.clear)
                                    .frame(width: 4, height: 4)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(isSelected ? Color.accentColor : Color.clear)
                            .foregroundColor(isSelected ? Color(.systemBackground) : .primary)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(isToday && !isSelected ? Color.accentColor : Color.clear, lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 紧凑防乱客人卡片

    private func compactOrderRow(_ record: BookingRecord) -> some View {
        let isExpanded = expandedRecordId == record.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(record.sheetName)\(record.appointmentDay) \(record.appointmentTime)")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .foregroundColor(.secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text(record.customerName.isEmpty ? "(未填)" : record.customerName)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)

                Spacer()

                Text(record.balanceStatus)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(record.isBalancePaid ? Color.green.opacity(0.15) : Color.red.opacity(0.14))
                    .foregroundColor(record.isBalancePaid ? .green : .red)
                    .clipShape(Capsule())

                Text("¥\(store.formatMoney(record.effectiveTotal))")
                    .font(.subheadline.weight(.bold).monospacedDigit())
            }

            HStack {
                Text("摄:\(record.photographer.isEmpty ? "待定" : record.photographer) · 妆:\(record.makeupArtist.isEmpty ? "待定" : record.makeupArtist)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                HStack(spacing: 6) {
                    Button(record.isBalancePaid ? "改未结" : "标结清") {
                        Task { await store.toggleBalanceStatus(for: record) }
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .foregroundColor(.primary)
                    .clipShape(Capsule())

                    Button("编辑") {
                        editingRecord = record
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor)
                    .foregroundColor(Color(.systemBackground))
                    .clipShape(Capsule())
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if !record.contact.isEmpty {
                        Button {
                            handleContactTap(record.contact)
                        } label: {
                            HStack {
                                Text("联系方式：\(record.contact)")
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("拨打 / 复制")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.14))
                                    .foregroundColor(.primary)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    Text("金额明细：定金 ¥\(store.formatMoney(record.deposit)) · 尾款 ¥\(store.formatMoney(record.balance)) · 总额 ¥\(store.formatMoney(record.effectiveTotal))")
                    if !record.combinedRemarks.isEmpty {
                        Text("备注：\(record.combinedRemarks)")
                    }
                    Text("表格位置：\(record.sheetName) 第 \(record.rowNumber) 行")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.16)) {
                expandedRecordId = isExpanded ? nil : record.id
            }
        }
    }

    private func monthTag(_ title: String, value: String?) -> some View {
        let isSelected = store.filterCriteria.selectedSheet == value
        return Button {
            store.filterCriteria.selectedSheet = value
            if value == nil {
                store.filterCriteria.selectedDay = 0
            }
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

    private func staffChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                .foregroundColor(isSelected ? Color(.systemBackground) : .primary)
                .clipShape(Capsule())
        }
    }

    private func copyCurrentSchedule() {
        let list = store.filteredRecords
        guard !list.isEmpty else {
            store.showToast("当前没有可复制的排班")
            return
        }
        var lines = ["【橙月排班 · \(filterDateTitle)（共 \(list.count) 单）】"]
        for (idx, r) in list.enumerated() {
            let t = [r.appointmentDay, r.appointmentTime].filter { !$0.isEmpty }.joined(separator: " ")
            let staff = "摄:\(r.photographer.isEmpty ? "待定" : r.photographer) 妆:\(r.makeupArtist.isEmpty ? "待定" : r.makeupArtist)"
            let rem = r.combinedRemarks.isEmpty ? "" : " (\(r.combinedRemarks))"
            lines.append("\(idx + 1). \(t) \(r.customerName.isEmpty ? "(未填)" : r.customerName) | \(staff) | \(r.balanceStatus)\(rem)")
        }
        store.copyToClipboard(lines.joined(separator: "\n"), label: "当日排班表")
    }

    private func handleContactTap(_ contact: String) {
        if let regex = try? NSRegularExpression(pattern: #"1[3-9]\d{9}"#),
           let m = regex.firstMatch(in: contact, range: NSRange(location: 0, length: (contact as NSString).length)),
           let url = URL(string: "tel://\((contact as NSString).substring(with: m.range))") {
            UIApplication.shared.open(url)
        } else {
            store.copyToClipboard(contact, label: "联系方式")
        }
    }

    private func summaryMetric(_ title: String, _ value: String, highlight: Color = .primary) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundColor(highlight)
                .minimumScaleFactor(0.75)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}
