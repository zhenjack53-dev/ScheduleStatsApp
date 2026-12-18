import XCTest
@testable import ScheduleCore

final class ScheduleCoreTests: XCTestCase {

    func testRealTemplateXLSXIfPresent() throws {
        let templateURL = URL(fileURLWithPath: "/Users/hzpeng/Desktop/work/2027档期.xlsx")
        guard FileManager.default.fileExists(atPath: templateURL.path) else {
            return
        }

        let analyzer = ScheduleAnalyzer()
        let workbook = try analyzer.parseFile(at: templateURL)

        XCTAssertEqual(workbook.sheetNames, (1...12).map { "\($0)月" })
        XCTAssertEqual(workbook.records.count, 0)
        XCTAssertEqual(analyzer.monthlyStats(for: workbook).count, 12)
    }

    func testCSVImportAndFullAnalytics() throws {
        let csv = """
        \u{FEFF}No.,客人姓名,客人联系方式,预约时间（日）,预约时间（时：分）,备注,定金,尾款,总额,化妆师,摄影师,备注
        1,林小姐,13800138001,5,0.375,"外景,海边",2000,3999,5999,小美,阿哲,带头纱
        2,陈先生,13900139002,12,13:00,个人写真,500,,1999,琪琪,阿哲,待付尾款
        3,周女士,13700137003,14,10:00,情侣纪实,1000,1500,2800,小美,阿哲/大川,加精修
        4,王小姐,13600136004,15,14:30,夜景,800,0,2680,,大川,缺化妆师
        5,,,,,,,,,,,
        合计,,,,,,4300,5499,13478,,,
        """
        let data = Data(csv.utf8)
        let analyzer = ScheduleAnalyzer()
        let workbook = try analyzer.parseData(data, fileName: "3月.csv")

        // 跳过空行和合计行，应解析出 4 条有效记录
        XCTAssertEqual(workbook.records.count, 4)
        XCTAssertEqual(workbook.records[0].appointmentDay, "5日")
        XCTAssertEqual(workbook.records[0].appointmentTime, "09:00")
        XCTAssertEqual(workbook.records[0].preRemark, "外景,海边")
        XCTAssertEqual(workbook.records[0].postRemark, "带头纱")

        // 总汇总验证
        let total = analyzer.summarize(workbook.records)
        XCTAssertEqual(total.orderCount, 4)
        XCTAssertEqual(total.totalDeposit, 4300, accuracy: 0.01)
        XCTAssertEqual(total.totalBalance, 5499, accuracy: 0.01)
        XCTAssertEqual(total.totalRevenue, 13478, accuracy: 0.01)

        // 摄影师统计验证（阿哲/大川拆分计数）
        let photoStats = analyzer.staffStats(for: workbook, role: .photographer)
        let azhe = photoStats.first { $0.name == "阿哲" }
        let dachuan = photoStats.first { $0.name == "大川" }
        XCTAssertEqual(azhe?.summary.orderCount, 3)
        XCTAssertEqual(dachuan?.summary.orderCount, 2)

        // 化妆师统计验证（含未分配）
        let makeupStats = analyzer.staffStats(for: workbook, role: .makeupArtist)
        XCTAssertEqual(makeupStats.first { $0.name == "小美" }?.summary.orderCount, 2)
        XCTAssertEqual(makeupStats.first { $0.isUnassigned }?.summary.orderCount, 1)

        // 异常检测验证
        let anomalies = analyzer.allAnomalies(for: workbook)
        // 记录2(未付尾款+金额不平)、记录3(金额不平)、记录4(未付尾款+金额不平+未分配化妆师)
        XCTAssertEqual(anomalies.count, 3)
        let unpaid = analyzer.allAnomalies(for: workbook, filterType: .unpaidBalance)
        XCTAssertEqual(unpaid.count, 2)
        let mismatch = analyzer.allAnomalies(for: workbook, filterType: .amountMismatch)
        XCTAssertEqual(mismatch.count, 3)
        let missingMakeup = analyzer.allAnomalies(for: workbook, filterType: .missingMakeupArtist)
        XCTAssertEqual(missingMakeup.count, 1)

        // 组合筛选验证
        var criteria = FilterCriteria()
        criteria.selectedPhotographer = "阿哲"
        criteria.onlyUnpaidBalance = true
        let filtered = analyzer.filter(workbook: workbook, criteria: criteria)
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.customerName, "陈先生")

        // 报告格式化验证
        let formatter = ReportFormatter(analyzer: analyzer)
        let report = formatter.annualOverviewReport(workbook: workbook)
        XCTAssertTrue(report.contains("总订单：4 单"))
        XCTAssertTrue(report.contains("总额合计：¥13478"))
    }

    func testSmartBookingParser() {
        let parser = SmartBookingParser()

        // 用户示例：x先生 1/2 12:00 定金100 尾款299
        let d1 = parser.parse("x先生 1/2 12:00 定金100 尾款299")
        XCTAssertEqual(d1.customerName, "x先生")
        XCTAssertEqual(d1.monthNumber, 1)
        XCTAssertEqual(d1.targetSheetName, "1月")
        XCTAssertEqual(d1.appointmentDay, "2日")
        XCTAssertEqual(d1.appointmentTime, "12:00")
        XCTAssertEqual(d1.deposit, 100)
        XCTAssertEqual(d1.balance, 299)
        XCTAssertEqual(d1.totalAmount, 399)

        // 复杂口语化输入 + 已知人员自动识别
        let d2 = parser.parse(
            "林小姐 3月15日 下午2点半 婚纱套系 定金2000 尾款3999 13800138001 阿哲 小美 海边外景",
            knownPhotographers: ["阿哲", "大川"],
            knownMakeupArtists: ["小美", "琪琪", "安安"]
        )
        XCTAssertEqual(d2.customerName, "林小姐")
        XCTAssertEqual(d2.targetSheetName, "3月")
        XCTAssertEqual(d2.appointmentDay, "15日")
        XCTAssertEqual(d2.appointmentTime, "14:30")
        XCTAssertEqual(d2.contact, "13800138001")
        XCTAssertEqual(d2.photographer, "阿哲")
        XCTAssertEqual(d2.makeupArtist, "小美")
        XCTAssertEqual(d2.totalAmount, 5999)
        XCTAssertTrue(d2.preRemark.contains("婚纱套系"))
    }

    func testTencentDocsLinkExtraction() {
        let client = TencentDocsClient()
        XCTAssertEqual(
            client.extractEncodedId(from: "https://docs.qq.com/sheet/DQU52b1R4Y2d0?tab=BB08J2"),
            "DQU52b1R4Y2d0"
        )
        XCTAssertEqual(
            client.extractEncodedId(from: "【腾讯文档】2027档期 https://docs.qq.com/sheet/DABCDEF12345"),
            "DABCDEF12345"
        )
    }
}
