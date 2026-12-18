import Foundation

/// 腾讯文档 OpenAPI v3 凭证与表格绑定配置
public struct TencentDocsConfig: Codable, Equatable {
    public var clientId: String
    public var clientSecret: String
    public var accessToken: String
    public var refreshToken: String
    public var openId: String
    public var documentInput: String     // 可填分享链接 https://docs.qq.com/sheet/Dxxx 或 fileID
    public var resolvedFileId: String    // 转换后的正式 fileID，如 300000000$AAAAAAAAAAAA
    public var displayTitle: String      // 显示名称，如 "2027档期（腾讯文档）"

    public init(
        clientId: String = "",
        clientSecret: String = "",
        accessToken: String = "",
        refreshToken: String = "",
        openId: String = "",
        documentInput: String = "",
        resolvedFileId: String = "",
        displayTitle: String = "腾讯文档档期表"
    ) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.openId = openId
        self.documentInput = documentInput
        self.resolvedFileId = resolvedFileId
        self.displayTitle = displayTitle
    }

    enum CodingKeys: String, CodingKey {
        case clientId, clientSecret, accessToken, refreshToken, openId, documentInput, resolvedFileId, displayTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret) ?? ""
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken) ?? ""
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        openId = try c.decodeIfPresent(String.self, forKey: .openId) ?? ""
        documentInput = try c.decodeIfPresent(String.self, forKey: .documentInput) ?? ""
        resolvedFileId = try c.decodeIfPresent(String.self, forKey: .resolvedFileId) ?? ""
        displayTitle = try c.decodeIfPresent(String.self, forKey: .displayTitle) ?? "腾讯文档档期表"
    }

    public var isConfigured: Bool {
        !clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !openId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!resolvedFileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !documentInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

public struct TencentSheetInfo: Equatable, Identifiable {
    public var id: String { sheetId }
    public let sheetId: String
    public let title: String
    public let rowCount: Int
    public let columnCount: Int
    public let rowTotal: Int
    public let columnTotal: Int
}

public enum TencentDocsError: LocalizedError {
    case missingConfig
    case invalidDocumentLink
    case httpError(Int, String)
    case apiError(Int, String)
    case sheetNotFound(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingConfig:
            return "请先在「腾讯文档设置」中填写 Client-Id、Access-Token、Open-Id 和表格链接"
        case .invalidDocumentLink:
            return "无法识别腾讯文档链接或 FileID，请粘贴类似 https://docs.qq.com/sheet/Dxxx 的链接"
        case .httpError(let code, let body):
            return "腾讯文档接口请求失败 (HTTP \(code))：\(body)"
        case .apiError(let code, let msg):
            return "腾讯文档返回错误 (\(code))：\(msg)"
        case .sheetNotFound(let title):
            return "腾讯文档中未找到工作表「\(title)」"
        case .invalidResponse(let detail):
            return "解析腾讯文档响应失败：\(detail)"
        }
    }
}

/// 腾讯文档在线表格 OpenAPI v3 客户端（读取全部工作表 + 自动追加写入行）
public final class TencentDocsClient {
    private let session: URLSession
    private let baseURL = "https://docs.qq.com"

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - 1. 链接/EncodedID -> FileID 转换

    /// 支持用户直接粘贴：
    /// - 完整链接: https://docs.qq.com/sheet/DXXXXXXXXX?tab=BB08J2
    /// - encodedID: DXXXXXXXXX
    /// - 正式 fileID: 300000000$AAAAAAAAAAAA
    public func resolveFileId(config: TencentDocsConfig) async throws -> String {
        let existing = config.resolvedFileId.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.contains("$") {
            return existing
        }

        let input = config.documentInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            throw TencentDocsError.invalidDocumentLink
        }

        if input.contains("$") && !input.contains("://") {
            return input
        }

        let encodedId = extractEncodedId(from: input)
        guard !encodedId.isEmpty else {
            throw TencentDocsError.invalidDocumentLink
        }

        var comps = URLComponents(string: "\(baseURL)/openapi/drive/v2/util/converter")!
        comps.queryItems = [
            URLQueryItem(name: "type", value: "2"),
            URLQueryItem(name: "value", value: encodedId)
        ]
        guard let url = comps.url else {
            throw TencentDocsError.invalidDocumentLink
        }

        let json = try await performRequest(url: url, method: "GET", body: nil, config: config)
        try checkRetError(json)

        if let dataObj = json["data"] as? [String: Any],
           let fileID = (dataObj["fileID"] as? String) ?? (dataObj["fileId"] as? String),
           !fileID.isEmpty {
            return fileID
        }
        throw TencentDocsError.invalidResponse("未能获取 fileID")
    }

    public func extractEncodedId(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.host != nil {
            let parts = url.pathComponents.filter { $0 != "/" }
            if let last = parts.last, !last.isEmpty {
                return last
            }
        }
        // 兼容复制带文案的分享文本，例如 "【腾讯文档】2027档期 https://docs.qq.com/sheet/Dxxx"
        if let regex = try? NSRegularExpression(pattern: #"docs\.qq\.com/(?:sheet|doc|smartsheet)/([A-Za-z0-9_\-]+)"#),
           let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)),
           match.numberOfRanges >= 2 {
            return (trimmed as NSString).substring(with: match.range(at: 1))
        }
        return trimmed
    }

    // MARK: - 2. 查询所有工作表列表

    public func fetchSheets(fileId: String, config: TencentDocsConfig) async throws -> [TencentSheetInfo] {
        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)") else {
            throw TencentDocsError.invalidDocumentLink
        }

        let json = try await performRequest(url: url, method: "GET", body: nil, config: config)
        try checkRetError(json)

        let rawProps: [[String: Any]]
        if let dataObj = json["data"] as? [String: Any], let props = dataObj["properties"] as? [[String: Any]] {
            rawProps = props
        } else if let props = json["properties"] as? [[String: Any]] {
            rawProps = props
        } else {
            throw TencentDocsError.invalidResponse("未找到工作表 properties 列表")
        }

        return rawProps.compactMap { dict in
            guard let sheetId = dict["sheetId"] as? String,
                  let title = dict["title"] as? String else { return nil }
            return TencentSheetInfo(
                sheetId: sheetId,
                title: title,
                rowCount: dict["rowCount"] as? Int ?? 0,
                columnCount: dict["columnCount"] as? Int ?? 12,
                rowTotal: dict["rowTotal"] as? Int ?? 200,
                columnTotal: dict["columnTotal"] as? Int ?? 26
            )
        }
    }

    // MARK: - 3. 拉取整个腾讯文档并转换为 ScheduleWorkbook

    public func fetchWorkbook(config: TencentDocsConfig, analyzer: ScheduleAnalyzer = ScheduleAnalyzer()) async throws -> (workbook: ScheduleWorkbook, fileId: String, sheets: [TencentSheetInfo]) {
        guard config.isConfigured else {
            throw TencentDocsError.missingConfig
        }
        let fileId = try await resolveFileId(config: config)
        let sheets = try await fetchSheets(fileId: fileId, config: config)

        var rawSheets: [RawSheet] = []
        for sheet in sheets {
            let maxRow = max(50, min(max(sheet.rowCount + 5, 100), 500))
            let rows = try await fetchSheetRange(
                fileId: fileId,
                sheetId: sheet.sheetId,
                range: "A1:M\(maxRow)",
                config: config
            )
            rawSheets.append(RawSheet(name: sheet.title, rows: rows))
        }

        let title = config.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "腾讯文档档期表"
            : config.displayTitle
        let workbook = analyzer.buildWorkbook(fileName: title, rawSheets: rawSheets)
        return (workbook, fileId, sheets)
    }

    public func fetchSheetRange(
        fileId: String,
        sheetId: String,
        range: String,
        config: TencentDocsConfig
    ) async throws -> [[String]] {
        try await fetchSheetRangeWithFormat(
            fileId: fileId,
            sheetId: sheetId,
            range: range,
            config: config
        ).rows
    }

    private func fetchSheetRangeWithFormat(
        fileId: String,
        sheetId: String,
        range: String,
        config: TencentDocsConfig
    ) async throws -> (rows: [[String]], sampleTextFormat: [String: Any]?) {
        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        let encodedSheetId = sheetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sheetId
        let encodedRange = range.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? range
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)/\(encodedSheetId)/\(encodedRange)") else {
            throw TencentDocsError.invalidDocumentLink
        }

        let json = try await performRequest(url: url, method: "GET", body: nil, config: config)
        try checkRetError(json)

        let gridData: [String: Any]?
        if let dataObj = json["data"] as? [String: Any], let gd = dataObj["gridData"] as? [String: Any] {
            gridData = gd
        } else if let gd = json["gridData"] as? [String: Any] {
            gridData = gd
        } else {
            gridData = nil
        }

        guard let rowsArray = gridData?["rows"] as? [[String: Any]] else {
            return ([], nil)
        }

        var sampleTextFormat: [String: Any]? = nil
        if rowsArray.count > 1, let secondRowValues = rowsArray[1]["values"] as? [[String: Any]] {
            for cellObj in secondRowValues {
                if let cf = cellObj["cellFormat"] as? [String: Any],
                   let tf = cf["textFormat"] as? [String: Any],
                   (tf["font"] != nil || tf["fontSize"] != nil) {
                    sampleTextFormat = tf
                    break
                }
            }
        }

        let rows = rowsArray.map { rowObj in
            let values = rowObj["values"] as? [[String: Any]] ?? []
            return values.map { cellObj in
                extractCellText(cellObj)
            }
        }
        return (rows, sampleTextFormat)
    }

    // MARK: - 4. 自动追加写入一条新订单到目标月份工作表

    /// 自动定位目标月份（如 "1月"）的最后一个非空行，在下一行写入 12 列数据并自动填充 No.
    public func appendBooking(
        _ draft: ParsedBookingDraft,
        config: TencentDocsConfig
    ) async throws -> (sheetTitle: String, rowNumber: Int, fileId: String) {
        guard config.isConfigured else {
            throw TencentDocsError.missingConfig
        }
        let fileId = try await resolveFileId(config: config)
        let sheets = try await fetchSheets(fileId: fileId, config: config)

        guard let targetSheet = findSheet(named: draft.targetSheetName, in: sheets) else {
            throw TencentDocsError.sheetNotFound(draft.targetSheetName)
        }

        // 读取该工作表已有数据，定位最后一行有业务内容的行，同时提取已有数据行的字体样式
        let scanMaxRow = max(100, min(targetSheet.rowCount + 20, 500))
        let scanResult = try await fetchSheetRangeWithFormat(
            fileId: fileId,
            sheetId: targetSheet.sheetId,
            range: "A1:M\(scanMaxRow)",
            config: config
        )
        let existingRows = scanResult.rows
        let inheritedTextFormat = scanResult.sampleTextFormat

        var lastUsedRowIndex = 0 // 0-based，第 0 行为表头
        var dataRowCount = 0
        for (idx, row) in existingRows.enumerated() where idx >= 1 {
            // 只要 B~L 列有任意内容，说明该行已占用
            let businessCols = row.dropFirst()
            if businessCols.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                lastUsedRowIndex = idx
                dataRowCount += 1
            }
        }

        let targetRowIndex = lastUsedRowIndex + 1 // 0-based
        let nextSerial = "\(dataRowCount + 1)"
        let cells = draft.toRowCells(serialNo: nextSerial)

        let cellFormat = buildCellFormat(from: inheritedTextFormat)
        let cellPayloads = buildRowPayloads(cells: cells, cellFormat: cellFormat)

        var requests: [[String: Any]] = []
        let headerRow = existingRows.first ?? []
        if headerRow.count <= 12 || headerRow[12].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            requests.append(makeBalanceStatusHeaderRequest(sheetId: targetSheet.sheetId, baseFormat: cellFormat))
        }
        requests.append([
            "updateRangeRequest": [
                "sheetId": targetSheet.sheetId,
                "gridData": [
                    "startRow": targetRowIndex,
                    "startColumn": 0,
                    "rows": [
                        ["values": cellPayloads]
                    ]
                ]
            ]
        ])

        let requestBody: [String: Any] = ["requests": requests]

        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)/batchUpdate") else {
            throw TencentDocsError.invalidDocumentLink
        }

        let bodyData = try JSONSerialization.data(withJSONObject: requestBody)
        let json = try await performRequest(url: url, method: "POST", body: bodyData, config: config)
        try checkRetError(json)

        return (targetSheet.title, targetRowIndex + 1, fileId)
    }

    // MARK: - 5. 一键更新尾款结清状态（同步写入腾讯文档 M 列）

    public func updateBalanceStatus(
        sheetName: String,
        rowNumber: Int,
        balanceStatus: String,
        config: TencentDocsConfig
    ) async throws {
        guard config.isConfigured else { throw TencentDocsError.missingConfig }
        let fileId = try await resolveFileId(config: config)
        let sheets = try await fetchSheets(fileId: fileId, config: config)
        guard let targetSheet = findSheet(named: sheetName, in: sheets) else {
            throw TencentDocsError.sheetNotFound(sheetName)
        }
        let scan = try await fetchSheetRangeWithFormat(fileId: fileId, sheetId: targetSheet.sheetId, range: "A1:M2", config: config)
        let cellFormat = buildCellFormat(from: scan.sampleTextFormat)
        let statusText = balanceStatus == "已结清" ? "已结清" : "未结清"

        var requests: [[String: Any]] = []
        let headerRow = scan.rows.first ?? []
        if headerRow.count <= 12 || headerRow[12].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            requests.append(makeBalanceStatusHeaderRequest(sheetId: targetSheet.sheetId, baseFormat: cellFormat))
        }
        requests.append([
            "updateRangeRequest": [
                "sheetId": targetSheet.sheetId,
                "gridData": [
                    "startRow": max(1, rowNumber - 1),
                    "startColumn": 12,
                    "rows": [
                        ["values": [["cellValue": ["text": statusText], "cellFormat": cellFormat]]]
                    ]
                ]
            ]
        ])

        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)/batchUpdate") else {
            throw TencentDocsError.invalidDocumentLink
        }
        let bodyData = try JSONSerialization.data(withJSONObject: ["requests": requests])
        let json = try await performRequest(url: url, method: "POST", body: bodyData, config: config)
        try checkRetError(json)
    }

    // MARK: - 6. 编辑整条订单并写回腾讯文档对应行（支持跨月改期迁移 & 退单清空）

    public func updateBooking(
        record: BookingRecord,
        targetSheetName: String? = nil,
        config: TencentDocsConfig
    ) async throws {
        guard config.isConfigured else { throw TencentDocsError.missingConfig }
        let fileId = try await resolveFileId(config: config)
        let sheets = try await fetchSheets(fileId: fileId, config: config)
        guard let srcSheet = findSheet(named: record.sheetName, in: sheets) else {
            throw TencentDocsError.sheetNotFound(record.sheetName)
        }

        let destName = (targetSheetName ?? record.sheetName).trimmingCharacters(in: .whitespacesAndNewlines)
        let isCrossMonth = !destName.isEmpty && destName != record.sheetName

        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)/batchUpdate") else {
            throw TencentDocsError.invalidDocumentLink
        }

        let fmt: (Double, Bool) -> String = { val, hasVal in
            guard hasVal else { return "" }
            return abs(val - val.rounded()) < 0.005 ? String(format: "%.0f", val) : String(format: "%.2f", val)
        }

        if isCrossMonth {
            guard let dstSheet = findSheet(named: destName, in: sheets) else {
                throw TencentDocsError.sheetNotFound(destName)
            }
            let scan = try await fetchSheetRangeWithFormat(fileId: fileId, sheetId: dstSheet.sheetId, range: "A1:M150", config: config)
            var lastUsed = 0
            var dataCount = 0
            for (idx, row) in scan.rows.enumerated() where idx >= 1 {
                if row.dropFirst().contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    lastUsed = idx
                    dataCount += 1
                }
            }
            let cellFormat = buildCellFormat(from: scan.sampleTextFormat)
            let cells = [
                "\(dataCount + 1)", record.customerName, record.contact, record.appointmentDay,
                record.appointmentTime, record.preRemark,
                fmt(record.deposit, record.hasDepositValue),
                fmt(record.balance, record.hasBalanceValue),
                fmt(record.totalAmount, record.hasTotalValue),
                record.makeupArtist, record.photographer, record.postRemark,
                record.isBalancePaid ? "已结清" : "未结清"
            ]
            let emptyVals: [[String: Any]] = (0..<13).map { _ in ["cellValue": ["text": ""]] }
            let requests: [[String: Any]] = [
                [
                    "updateRangeRequest": [
                        "sheetId": dstSheet.sheetId,
                        "gridData": [
                            "startRow": lastUsed + 1,
                            "startColumn": 0,
                            "rows": [["values": buildRowPayloads(cells: cells, cellFormat: cellFormat)]]
                        ]
                    ]
                ],
                [
                    "updateRangeRequest": [
                        "sheetId": srcSheet.sheetId,
                        "gridData": [
                            "startRow": max(1, record.rowNumber - 1),
                            "startColumn": 0,
                            "rows": [["values": emptyVals]]
                        ]
                    ]
                ]
            ]
            let bodyData = try JSONSerialization.data(withJSONObject: ["requests": requests])
            let json = try await performRequest(url: url, method: "POST", body: bodyData, config: config)
            try checkRetError(json)
            return
        }

        let scan = try await fetchSheetRangeWithFormat(fileId: fileId, sheetId: srcSheet.sheetId, range: "A1:M2", config: config)
        let cellFormat = buildCellFormat(from: scan.sampleTextFormat)
        let cells = [
            record.serialNo,
            record.customerName,
            record.contact,
            record.appointmentDay,
            record.appointmentTime,
            record.preRemark,
            fmt(record.deposit, record.hasDepositValue),
            fmt(record.balance, record.hasBalanceValue),
            fmt(record.totalAmount, record.hasTotalValue),
            record.makeupArtist,
            record.photographer,
            record.postRemark,
            record.isBalancePaid ? "已结清" : "未结清"
        ]

        var requests: [[String: Any]] = []
        let headerRow = scan.rows.first ?? []
        if headerRow.count <= 12 || headerRow[12].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            requests.append(makeBalanceStatusHeaderRequest(sheetId: srcSheet.sheetId, baseFormat: cellFormat))
        }
        requests.append([
            "updateRangeRequest": [
                "sheetId": srcSheet.sheetId,
                "gridData": [
                    "startRow": max(1, record.rowNumber - 1),
                    "startColumn": 0,
                    "rows": [
                        ["values": buildRowPayloads(cells: cells, cellFormat: cellFormat)]
                    ]
                ]
            ]
        ])

        let bodyData = try JSONSerialization.data(withJSONObject: ["requests": requests])
        let json = try await performRequest(url: url, method: "POST", body: bodyData, config: config)
        try checkRetError(json)
    }

    public func cancelBooking(sheetName: String, rowNumber: Int, config: TencentDocsConfig) async throws {
        guard config.isConfigured else { throw TencentDocsError.missingConfig }
        let fileId = try await resolveFileId(config: config)
        let sheets = try await fetchSheets(fileId: fileId, config: config)
        guard let srcSheet = findSheet(named: sheetName, in: sheets) else {
            throw TencentDocsError.sheetNotFound(sheetName)
        }
        let encodedFileId = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        guard let url = URL(string: "\(baseURL)/openapi/spreadsheet/v3/files/\(encodedFileId)/batchUpdate") else {
            throw TencentDocsError.invalidDocumentLink
        }
        let emptyVals: [[String: Any]] = (0..<13).map { _ in ["cellValue": ["text": ""]] }
        let bodyData = try JSONSerialization.data(withJSONObject: [
            "requests": [[
                "updateRangeRequest": [
                    "sheetId": srcSheet.sheetId,
                    "gridData": ["startRow": max(1, rowNumber - 1), "startColumn": 0, "rows": [["values": emptyVals]]]
                ]
            ]]
        ])
        let json = try await performRequest(url: url, method: "POST", body: bodyData, config: config)
        try checkRetError(json)
    }

    /// 使用 Refresh-Token 自动刷新 Access-Token
    public func refreshAccessToken(config: TencentDocsConfig) async -> (accessToken: String, refreshToken: String)? {
        let cid = config.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = config.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let rt = config.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cid.isEmpty, !sec.isEmpty, !rt.isEmpty else { return nil }
        var comps = URLComponents(string: "\(baseURL)/oauth/v2/token")
        comps?.queryItems = [
            URLQueryItem(name: "client_id", value: cid),
            URLQueryItem(name: "client_secret", value: sec),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: rt)
        ]
        guard let url = comps?.url else { return nil }
        do {
            let (data, resp) = try await session.data(from: url)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let newAccess = obj["access_token"] as? String, !newAccess.isEmpty else {
                return nil
            }
            let newRefresh = (obj["refresh_token"] as? String) ?? rt
            return (newAccess, newRefresh)
        } catch {
            return nil
        }
    }

    private func buildCellFormat(from inherited: [String: Any]?) -> [String: Any] {
        var textFormat: [String: Any] = ["font": "Microsoft YaHei", "fontSize": 11]
        if let inherited {
            if let f = inherited["font"] as? String, !f.isEmpty { textFormat["font"] = f }
            if let sz = inherited["fontSize"] as? Int, sz > 0 { textFormat["fontSize"] = sz }
        }
        return ["textFormat": textFormat]
    }

    private func makeBalanceStatusHeaderRequest(sheetId: String, baseFormat: [String: Any]) -> [String: Any] {
        var tf = (baseFormat["textFormat"] as? [String: Any]) ?? ["font": "Microsoft YaHei", "fontSize": 11]
        tf["bold"] = true
        return [
            "updateRangeRequest": [
                "sheetId": sheetId,
                "gridData": [
                    "startRow": 0,
                    "startColumn": 12,
                    "rows": [
                        ["values": [["cellValue": ["text": "尾款状态"], "cellFormat": ["textFormat": tf]]]]
                    ]
                ]
            ]
        ]
    }

    private func buildRowPayloads(cells: [String], cellFormat: [String: Any]) -> [[String: Any]] {
        cells.enumerated().map { colIdx, text in
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if (colIdx == 0 || colIdx == 6 || colIdx == 7 || colIdx == 8), let num = Double(s) {
                return ["cellValue": ["number": num], "cellFormat": cellFormat]
            }
            return ["cellValue": ["text": s], "cellFormat": cellFormat]
        }
    }

    // MARK: - Helpers

    private func findSheet(named name: String, in sheets: [TencentSheetInfo]) -> TencentSheetInfo? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = sheets.first(where: { $0.title == trimmed }) {
            return exact
        }
        if let contains = sheets.first(where: { $0.title.contains(trimmed) || trimmed.contains($0.title) }) {
            return contains
        }
        return sheets.first
    }

    public func extractCellText(_ cellObj: [String: Any]) -> String {
        guard let cv = cellObj["cellValue"] as? [String: Any] else { return "" }
        if let text = cv["text"] as? String {
            return text
        }
        if let timeObj = cv["time"] as? [String: Any] {
            let month = timeObj["month"] as? Int ?? 0
            let day = timeObj["day"] as? Int ?? 0
            let hour = timeObj["hour"] as? Int ?? 0
            let minute = timeObj["minute"] as? Int ?? 0
            if month > 0 && day > 0 {
                return "\(month)月\(day)日"
            }
            if hour > 0 || minute > 0 {
                return String(format: "%02d:%02d", hour, minute)
            }
            return ""
        }
        if let num = cv["number"] as? Double {
            if abs(num - num.rounded()) < 0.0001 {
                return String(format: "%.0f", num)
            }
            return String(num)
        }
        if let num = cv["number"] as? Int {
            return String(num)
        }
        if let selectObj = cv["select"] as? [String: Any],
           let selectedIds = selectObj["value"] as? [String],
           let options = selectObj["options"] as? [[String: Any]] {
            let map = Dictionary(uniqueKeysWithValues: options.compactMap { opt -> (String, String)? in
                guard let id = opt["id"] as? String, let text = opt["text"] as? String else { return nil }
                return (id, text)
            })
            return selectedIds.compactMap { map[$0] }.joined(separator: "/")
        }
        if let link = cv["link"] as? [String: Any], let text = link["text"] as? String {
            return text
        }
        if let loc = cv["location"] as? [String: Any], let name = loc["name"] as? String {
            return name
        }
        return ""
    }

    private func performRequest(
        url: URL,
        method: String,
        body: Data?,
        config: TencentDocsConfig
    ) async throws -> [String: Any] {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 25
        req.setValue(config.accessToken.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Access-Token")
        req.setValue(config.clientId.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Client-Id")
        req.setValue(config.openId.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Open-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw TencentDocsError.httpError(status, String(text.prefix(200)))
        }

        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TencentDocsError.invalidResponse("响应不是有效 JSON")
        }
        return obj
    }

    private func checkRetError(_ json: [String: Any]) throws {
        if let ret = json["ret"] as? Int, ret != 0 {
            let msg = (json["msg"] as? String) ?? "未知错误"
            throw TencentDocsError.apiError(ret, msg)
        }
        if let code = json["code"] as? Int, code != 0 {
            let msg = (json["message"] as? String) ?? "未知错误"
            throw TencentDocsError.apiError(code, msg)
        }
    }
}
