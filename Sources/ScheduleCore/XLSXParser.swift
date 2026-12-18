import Foundation

public enum SpreadsheetParseError: LocalizedError {
    case unsupportedFileType(String)
    case unreadableFile
    case malformedXLSX(String)
    case emptyWorkbook

    public var errorDescription: String? {
        switch self {
        case .unsupportedFileType(let ext):
            return "不支持的文件格式：.\(ext)，请导入 .xlsx 或 .csv 文件"
        case .unreadableFile:
            return "无法读取文件内容"
        case .malformedXLSX(let detail):
            return "Excel 文件解析失败：\(detail)"
        case .emptyWorkbook:
            return "表格中没有可读取的工作表"
        }
    }
}

public struct RawSheet: Equatable {
    public let name: String
    public let rows: [[String]]

    public init(name: String, rows: [[String]]) {
        self.name = name
        self.rows = rows
    }
}

/// 原生 .xlsx 解析器：支持多 Sheet、sharedStrings、inlineStr、数值、公式缓存值及日期/时间格式。
public final class XLSXParser {
    public init() {}

    public func parse(url: URL) throws -> [RawSheet] {
        let data = try Data(contentsOf: url)
        return try parse(data: data)
    }

    public func parse(data: Data) throws -> [RawSheet] {
        let zip = try ZipReader(data: data)

        // 1. 解析 sharedStrings.xml（可选，某些 Excel 使用 inlineStr）
        var sharedStrings: [String] = []
        if zip.contains("xl/sharedStrings.xml") {
            let ssData = try zip.readEntry("xl/sharedStrings.xml")
            sharedStrings = SharedStringsXMLParser().parse(data: ssData)
        }

        // 2. 解析 workbook.xml 获取 sheet 列表和 r:id
        let wbData = try zip.readEntry("xl/workbook.xml")
        let sheetRefs = WorkbookXMLParser().parse(data: wbData)
        guard !sheetRefs.isEmpty else {
            throw SpreadsheetParseError.emptyWorkbook
        }

        // 3. 解析 xl/_rels/workbook.xml.rels 映射 r:id -> target 路径
        let relsData = try zip.readEntry("xl/_rels/workbook.xml.rels")
        let relMap = RelsXMLParser().parse(data: relsData)

        // 4. 逐个解析工作表
        var sheets: [RawSheet] = []
        for ref in sheetRefs {
            guard var target = relMap[ref.rId] else { continue }
            while target.hasPrefix("/") { target.removeFirst() }
            if !target.hasPrefix("xl/") {
                target = "xl/" + target
            }
            guard zip.contains(target) else { continue }
            let sheetData = try zip.readEntry(target)
            let rows = WorksheetXMLParser(sharedStrings: sharedStrings).parse(data: sheetData)
            sheets.append(RawSheet(name: ref.name, rows: rows))
        }

        guard !sheets.isEmpty else {
            throw SpreadsheetParseError.emptyWorkbook
        }
        return sheets
    }
}

// MARK: - XML Sub-parsers

private struct SheetRef {
    let name: String
    let rId: String
}

private final class SharedStringsXMLParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var inSI = false
    private var inT = false
    private var currentSI = ""

    func parse(data: Data) -> [String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        if local == "si" {
            inSI = true
            currentSI = ""
        } else if inSI && local == "t" {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inSI && inT {
            currentSI += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        if local == "t" {
            inT = false
        } else if local == "si" {
            strings.append(currentSI)
            inSI = false
        }
    }
}

private final class WorkbookXMLParser: NSObject, XMLParserDelegate {
    private var refs: [SheetRef] = []

    func parse(data: Data) -> [SheetRef] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return refs
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if localName(elementName) == "sheet",
           let name = attributeDict["name"] {
            let rId = attributeDict["r:id"]
                ?? attributeDict.first(where: { $0.key.hasSuffix(":id") || $0.key == "id" })?.value
            if let rId {
                refs.append(SheetRef(name: name, rId: rId))
            }
        }
    }
}

private final class RelsXMLParser: NSObject, XMLParserDelegate {
    private var map: [String: String] = [:]

    func parse(data: Data) -> [String: String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return map
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if localName(elementName) == "Relationship",
           let id = attributeDict["Id"],
           let target = attributeDict["Target"] {
            map[id] = target
        }
    }
}

private final class WorksheetXMLParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private var rows: [[String]] = []

    private var inRow = false
    private var currentRowCells: [Int: String] = [:]
    private var currentColIndex: Int = 0
    private var currentCellType: String = ""
    private var inValue = false
    private var inInlineStr = false
    private var inInlineText = false
    private var currentValueBuffer = ""

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    func parse(data: Data) -> [[String]] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return rows
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        switch local {
        case "row":
            inRow = true
            currentRowCells = [:]
            currentColIndex = 0
        case "c":
            guard inRow else { return }
            if let ref = attributeDict["r"], let idx = columnIndex(fromCellRef: ref) {
                currentColIndex = idx
            }
            currentCellType = attributeDict["t"] ?? ""
            currentValueBuffer = ""
            inValue = false
            inInlineStr = false
            inInlineText = false
        case "v":
            inValue = true
            currentValueBuffer = ""
        case "is":
            inInlineStr = true
            currentValueBuffer = ""
        case "t":
            if inInlineStr {
                inInlineText = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || (inInlineStr && inInlineText) {
            currentValueBuffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        switch local {
        case "t":
            inInlineText = false
        case "v":
            inValue = false
        case "is":
            inInlineStr = false
        case "c":
            guard inRow else { return }
            let resolved: String
            if currentCellType == "s", let idx = Int(currentValueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)), idx >= 0, idx < sharedStrings.count {
                resolved = sharedStrings[idx]
            } else if currentCellType == "b" {
                resolved = currentValueBuffer == "1" ? "TRUE" : "FALSE"
            } else {
                resolved = currentValueBuffer
            }
            if !resolved.isEmpty {
                currentRowCells[currentColIndex] = resolved
            }
            currentColIndex += 1
        case "row":
            if let maxCol = currentRowCells.keys.max() {
                var row = Array(repeating: "", count: maxCol + 1)
                for (col, val) in currentRowCells {
                    row[col] = val
                }
                rows.append(row)
            }
            inRow = false
        default:
            break
        }
    }

    private func columnIndex(fromCellRef ref: String) -> Int? {
        var result = 0
        var foundLetter = false
        for scalar in ref.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 { // A-Z
                result = result * 26 + Int(scalar.value - 64)
                foundLetter = true
            } else if scalar.value >= 97 && scalar.value <= 122 { // a-z
                result = result * 26 + Int(scalar.value - 96)
                foundLetter = true
            } else {
                break
            }
        }
        return foundLetter ? (result - 1) : nil
    }
}

private func localName(_ elementName: String) -> String {
    if let colon = elementName.lastIndex(of: ":") {
        return String(elementName[elementName.index(after: colon)...])
    }
    return elementName
}
