import Foundation

/// RFC 4180 CSV 解析器，自动兼容 UTF-8 / UTF-8 BOM / GB18030(GBK) 编码。
public final class CSVParser {
    public init() {}

    public func parse(url: URL) throws -> [RawSheet] {
        let data = try Data(contentsOf: url)
        let sheetName = url.deletingPathExtension().lastPathComponent
        return try parse(data: data, sheetName: sheetName)
    }

    public func parse(data: Data, sheetName: String = "导入表格") throws -> [RawSheet] {
        guard let text = decodeString(from: data) else {
            throw SpreadsheetParseError.unreadableFile
        }
        let rows = parseCSVText(text)
        return [RawSheet(name: sheetName, rows: rows)]
    }

    private func decodeString(from data: Data) -> String? {
        // 移除 UTF-8 BOM
        var payload = data
        if payload.starts(with: [0xEF, 0xBB, 0xBF]) {
            payload = payload.dropFirst(3)
        }
        if let utf8 = String(data: payload, encoding: .utf8) {
            return utf8
        }
        // 兼容国内 Excel 导出的 GB18030 / GBK CSV
        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let gb = String(data: payload, encoding: String.Encoding(rawValue: gbEncoding)) {
            return gb
        }
        return String(data: payload, encoding: .utf16)
    }

    private func parseCSVText(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                        rows.append(currentRow)
                    }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if currentRow.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(currentRow)
            }
        }

        return rows
    }
}
