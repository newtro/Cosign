import Foundation

// MARK: - Block-Level Markdown AST & Parser (Headings, Tables, Checklists, Callouts, Code)

public enum MarkdownColumnAlignment: String, Sendable, Equatable {
    case leading
    case center
    case trailing
}

public enum MarkdownCalloutKind: String, Sendable, Equatable {
    case quote
    case note
    case tip
    case important
    case warning
    case caution
}

public struct MarkdownListItem: Sendable, Equatable {
    public let indentLevel: Int
    public let text: String
    public let checked: Bool?

    public init(indentLevel: Int, text: String, checked: Bool? = nil) {
        self.indentLevel = indentLevel
        self.text = text
        self.checked = checked
    }
}

public struct MarkdownNumberedItem: Sendable, Equatable {
    public let number: Int
    public let indentLevel: Int
    public let text: String

    public init(number: Int, indentLevel: Int = 0, text: String) {
        self.number = number
        self.indentLevel = indentLevel
        self.text = text
    }
}

public struct MarkdownOutlineEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let level: Int
    public let title: String

    public init(id: String, level: Int, title: String) {
        self.id = id
        self.level = level
        self.title = title
    }
}

public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String, anchorID: String)
    case paragraph(String)
    case bulletList([MarkdownListItem])
    case numberedList([MarkdownNumberedItem])
    case table(headers: [String], alignments: [MarkdownColumnAlignment], rows: [[String]])
    case callout(kind: MarkdownCalloutKind, title: String?, body: String)
    case codeBlock(language: String, code: String)
    case divider
}

public enum MarkdownBlockParser {
    public static func parse(_ markdown: String) -> [MarkdownBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")
        let count = rawLines.count

        var blocks: [MarkdownBlock] = []
        var usedAnchors: [String: Int] = [:]
        var i = 0

        func uniqueAnchor(for headingText: String) -> String {
            let clean = stripInlineMarkdown(headingText).lowercased()
            let slugChars = clean.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
            let base = String(slugChars)
                .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let key = base.isEmpty ? "section" : base
            let seen = (usedAnchors[key] ?? 0) + 1
            usedAnchors[key] = seen
            return seen == 1 ? "sec-\(key)" : "sec-\(key)-\(seen)"
        }

        while i < count {
            let line = rawLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Blank line
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 2. Fenced Code Block (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fenceMarker = trimmed.hasPrefix("```") ? "```" : "~~~"
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < count {
                    let candidate = rawLines[i]
                    if candidate.trimmingCharacters(in: .whitespaces).hasPrefix(fenceMarker) {
                        i += 1
                        break
                    }
                    codeLines.append(candidate)
                    i += 1
                }
                blocks.append(.codeBlock(language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 3. Horizontal Rule (---, ***, ___)
            if isHorizontalRule(trimmed) {
                blocks.append(.divider)
                i += 1
                continue
            }

            // 4. ATX Heading (# .. ######)
            if let (level, title) = parseHeading(trimmed) {
                let clamped = min(max(level, 1), 4)
                blocks.append(.heading(level: clamped, text: title, anchorID: uniqueAnchor(for: title)))
                i += 1
                continue
            }

            // 5. Pipe Table (header row + alignment separator row)
            if i + 1 < count,
               looksLikePipeRow(trimmed),
               let alignments = parseTableSeparatorRow(rawLines[i + 1].trimmingCharacters(in: .whitespaces)) {
                let headers = splitPipeCells(trimmed)
                if !headers.isEmpty {
                    let colCount = headers.count
                    let normalizedAligns: [MarkdownColumnAlignment] = (0..<colCount).map { idx in
                        idx < alignments.count ? alignments[idx] : .leading
                    }
                    var rows: [[String]] = []
                    i += 2
                    while i < count {
                        let rowTrimmed = rawLines[i].trimmingCharacters(in: .whitespaces)
                        if rowTrimmed.isEmpty || !looksLikePipeRow(rowTrimmed) || isHorizontalRule(rowTrimmed) {
                            break
                        }
                        var cells = splitPipeCells(rowTrimmed)
                        if cells.count < colCount {
                            cells.append(contentsOf: Array(repeating: "", count: colCount - cells.count))
                        } else if cells.count > colCount {
                            let overflow = cells[(colCount - 1)...].joined(separator: " | ")
                            cells = Array(cells.prefix(colCount - 1)) + [overflow]
                        }
                        rows.append(cells)
                        i += 1
                    }
                    blocks.append(.table(headers: headers, alignments: normalizedAligns, rows: rows))
                    continue
                }
            }

            // 6. Blockquote / GitHub Alert Callout (> ...)
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < count {
                    let qTrimmed = rawLines[i].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var stripped = String(qTrimmed.dropFirst())
                    if stripped.hasPrefix(" ") { stripped.removeFirst() }
                    quoteLines.append(stripped)
                    i += 1
                }
                let parsedCallout = parseCalloutLines(quoteLines)
                blocks.append(.callout(kind: parsedCallout.kind, title: parsedCallout.title, body: parsedCallout.body))
                continue
            }

            // 7. Unordered / Task Checklist (- , * , + )
            if let firstItem = parseBulletLine(line) {
                var items: [MarkdownListItem] = [firstItem]
                i += 1
                while i < count {
                    let nextLine = rawLines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        // Look ahead one line to keep loose bullet lists grouped cleanly
                        if i + 1 < count, parseBulletLine(rawLines[i + 1]) != nil {
                            i += 1
                            continue
                        }
                        break
                    }
                    if let nextBullet = parseBulletLine(nextLine) {
                        items.append(nextBullet)
                        i += 1
                    } else if nextLine.hasPrefix("  ") && !isStructuralStart(nextTrimmed, nextLineAfter: i + 1 < count ? rawLines[i + 1] : nil) {
                        let last = items.removeLast()
                        items.append(MarkdownListItem(
                            indentLevel: last.indentLevel,
                            text: "\(last.text) \(nextTrimmed)",
                            checked: last.checked
                        ))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(items))
                continue
            }

            // 8. Ordered / Numbered List (1. , 2) )
            if let firstNum = parseNumberedLine(line) {
                var items: [MarkdownNumberedItem] = [firstNum]
                i += 1
                while i < count {
                    let nextLine = rawLines[i]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        if i + 1 < count, parseNumberedLine(rawLines[i + 1]) != nil {
                            i += 1
                            continue
                        }
                        break
                    }
                    if let nextNum = parseNumberedLine(nextLine) {
                        items.append(nextNum)
                        i += 1
                    } else if nextLine.hasPrefix("   ") && !isStructuralStart(nextTrimmed, nextLineAfter: i + 1 < count ? rawLines[i + 1] : nil) {
                        let last = items.removeLast()
                        items.append(MarkdownNumberedItem(
                            number: last.number,
                            indentLevel: last.indentLevel,
                            text: "\(last.text) \(nextTrimmed)"
                        ))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.numberedList(items))
                continue
            }

            // 9. Paragraph (collect contiguous plain text lines)
            var paraLines: [String] = [trimmed]
            i += 1
            while i < count {
                let nextRaw = rawLines[i]
                let nextTrimmed = nextRaw.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty { break }
                if isStructuralStart(nextTrimmed, nextLineAfter: i + 1 < count ? rawLines[i + 1] : nil) {
                    break
                }
                if parseBulletLine(nextRaw) != nil || parseNumberedLine(nextRaw) != nil {
                    break
                }
                paraLines.append(nextTrimmed)
                i += 1
            }
            blocks.append(.paragraph(paraLines.joined(separator: " ")))
        }

        return blocks
    }

    public static func extractOutline(_ blocks: [MarkdownBlock]) -> [MarkdownOutlineEntry] {
        blocks.compactMap { block in
            if case .heading(let level, let text, let anchorID) = block, level <= 3 {
                return MarkdownOutlineEntry(id: anchorID, level: level, title: stripInlineMarkdown(text))
            }
            return nil
        }
    }

    public static func stripInlineMarkdown(_ text: String) -> String {
        text
            .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"__([^_]+)__"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*([^*]+)\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isStructuralStart(_ trimmed: String, nextLineAfter: String?) -> Bool {
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { return true }
        if isHorizontalRule(trimmed) { return true }
        if parseHeading(trimmed) != nil { return true }
        if trimmed.hasPrefix(">") { return true }
        if let nextLineAfter,
           looksLikePipeRow(trimmed),
           parseTableSeparatorRow(nextLineAfter.trimmingCharacters(in: .whitespaces)) != nil {
            return true
        }
        return false
    }

    private static func isHorizontalRule(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3 else { return false }
        if compact.allSatisfy({ $0 == "-" }) { return true }
        if compact.allSatisfy({ $0 == "*" }) { return true }
        if compact.allSatisfy({ $0 == "_" }) { return true }
        return false
    }

    private static func parseHeading(_ trimmed: String) -> (Int, String)? {
        guard trimmed.hasPrefix("#") else { return nil }
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard hashes >= 1 && hashes <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let clean = rest
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : (hashes, clean)
    }

    private static func looksLikePipeRow(_ trimmed: String) -> Bool {
        trimmed.contains("|") && !trimmed.hasPrefix("```")
    }

    private static func parseTableSeparatorRow(_ trimmed: String) -> [MarkdownColumnAlignment]? {
        guard trimmed.contains("|") && trimmed.contains("-") else { return nil }
        let cells = splitPipeCells(trimmed)
        guard !cells.isEmpty else { return nil }
        var aligns: [MarkdownColumnAlignment] = []
        for rawCell in cells {
            let cell = rawCell.trimmingCharacters(in: .whitespaces)
            guard !cell.isEmpty else { return nil }
            let leftColon = cell.hasPrefix(":")
            let rightColon = cell.hasSuffix(":")
            let middle = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard middle.count >= 2 && middle.allSatisfy({ $0 == "-" }) else { return nil }
            if leftColon && rightColon {
                aligns.append(.center)
            } else if rightColon {
                aligns.append(.trailing)
            } else {
                aligns.append(.leading)
            }
        }
        return aligns
    }

    private static func splitPipeCells(_ rawRow: String) -> [String] {
        var row = rawRow.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }

        var cells: [String] = []
        var current = ""
        var inCode = false
        var escaped = false

        for ch in row {
            if escaped {
                if ch == "|" {
                    current.append("|")
                } else {
                    current.append("\\")
                    current.append(ch)
                }
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "`" {
                inCode.toggle()
                current.append(ch)
                continue
            }
            if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseCalloutLines(_ lines: [String]) -> (kind: MarkdownCalloutKind, title: String?, body: String) {
        guard let first = lines.first else {
            return (.quote, nil, "")
        }
        let trimmedFirst = first.trimmingCharacters(in: .whitespaces)
        let alertMap: [(prefix: String, kind: MarkdownCalloutKind, defaultTitle: String)] = [
            ("[!NOTE]", .note, "Note"),
            ("[!TIP]", .tip, "Tip"),
            ("[!IMPORTANT]", .important, "Important"),
            ("[!WARNING]", .warning, "Warning"),
            ("[!CAUTION]", .caution, "Caution"),
        ]
        for entry in alertMap {
            if trimmedFirst.uppercased().hasPrefix(entry.prefix) {
                let inlineRest = String(trimmedFirst.dropFirst(entry.prefix.count)).trimmingCharacters(in: .whitespaces)
                let bodyLines = Array(lines.dropFirst())
                if !inlineRest.isEmpty && bodyLines.isEmpty {
                    return (entry.kind, entry.defaultTitle, inlineRest)
                }
                let customTitle = inlineRest.isEmpty ? entry.defaultTitle : inlineRest
                let joinedBody = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return (entry.kind, customTitle, joinedBody)
            }
        }
        return (.quote, nil, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func parseBulletLine(_ line: String) -> MarkdownListItem? {
        var spaces = 0
        for ch in line {
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return nil }
        let first = trimmed.first!
        guard first == "-" || first == "*" || first == "+" else { return nil }
        let afterMarker = trimmed.dropFirst()
        guard afterMarker.first == " " || afterMarker.first == "\t" else { return nil }
        var content = afterMarker.trimmingCharacters(in: .whitespaces)
        let indent = min(spaces / 2, 4)

        if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") {
            content = String(content.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return MarkdownListItem(indentLevel: indent, text: content, checked: true)
        } else if content.hasPrefix("[ ] ") {
            content = String(content.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            return MarkdownListItem(indentLevel: indent, text: content, checked: false)
        }
        return MarkdownListItem(indentLevel: indent, text: content, checked: nil)
    }

    private static func parseNumberedLine(_ line: String) -> MarkdownNumberedItem? {
        var spaces = 0
        for ch in line {
            if ch == " " { spaces += 1 }
            else if ch == "\t" { spaces += 2 }
            else { break }
        }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var digits = ""
        var idx = trimmed.startIndex
        while idx < trimmed.endIndex, trimmed[idx].isNumber, digits.count <= 5 {
            digits.append(trimmed[idx])
            idx = trimmed.index(after: idx)
        }
        guard !digits.isEmpty, idx < trimmed.endIndex else { return nil }
        let delim = trimmed[idx]
        guard delim == "." || delim == ")" else { return nil }
        let nextIdx = trimmed.index(after: idx)
        guard nextIdx < trimmed.endIndex, trimmed[nextIdx] == " " || trimmed[nextIdx] == "\t" else { return nil }
        let text = String(trimmed[nextIdx...]).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let num = Int(digits) else { return nil }
        return MarkdownNumberedItem(number: num, indentLevel: min(spaces / 2, 4), text: text)
    }
}

// MARK: - RFC-4180 CSV & TSV Tabular Parser (For Native In-App Spreadsheet Rendering)

public struct ParsedTabularDocument: Sendable, Equatable {
    public let headers: [String]
    public let rows: [[String]]
    public let totalRowCount: Int
    public let wasTruncated: Bool

    public init(headers: [String], rows: [[String]], totalRowCount: Int, wasTruncated: Bool = false) {
        self.headers = headers
        self.rows = rows
        self.totalRowCount = totalRowCount
        self.wasTruncated = wasTruncated
    }
}

public enum CSVTableParser {
    public static func parse(_ rawText: String, delimiter: Character = ",", maxRows: Int = 10_000) -> ParsedTabularDocument {
        var text = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var allRows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var wasTruncated = false

        let chars = Array(text)
        let n = chars.count
        var i = 0

        while i < n {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < n && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                        i += 1
                        continue
                    }
                } else {
                    currentField.append(ch)
                    i += 1
                    continue
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                    i += 1
                    continue
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                    i += 1
                    continue
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    if !(currentRow.count == 1 && currentRow[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                        allRows.append(currentRow)
                        if allRows.count > maxRows + 1 {
                            wasTruncated = true
                            break
                        }
                    }
                    currentRow = []
                    i += 1
                    continue
                } else {
                    currentField.append(ch)
                    i += 1
                    continue
                }
            }
        }

        if !wasTruncated && (!currentField.isEmpty || !currentRow.isEmpty) {
            currentRow.append(currentField)
            if !(currentRow.count == 1 && currentRow[0].trimmingCharacters(in: .whitespaces).isEmpty) {
                allRows.append(currentRow)
            }
        }

        guard let rawHeaders = allRows.first else {
            return ParsedTabularDocument(headers: [], rows: [], totalRowCount: 0, wasTruncated: false)
        }

        let colCount = max(rawHeaders.count, allRows.prefix(25).map(\.count).max() ?? rawHeaders.count)
        let headers: [String] = (0..<colCount).map { idx in
            if idx < rawHeaders.count {
                let h = rawHeaders[idx].trimmingCharacters(in: .whitespacesAndNewlines)
                return h.isEmpty ? "Column \(idx + 1)" : h
            }
            return "Column \(idx + 1)"
        }

        let dataSlice = allRows.dropFirst().prefix(maxRows)
        let normalizedRows: [[String]] = dataSlice.map { r in
            if r.count == colCount { return r }
            if r.count < colCount {
                return r + Array(repeating: "", count: colCount - r.count)
            }
            return Array(r.prefix(colCount))
        }

        return ParsedTabularDocument(
            headers: headers,
            rows: normalizedRows,
            totalRowCount: normalizedRows.count,
            wasTruncated: wasTruncated
        )
    }
}

// MARK: - Smart Workspace Deliverable Discovery (Reports, Tables, Docs & Touched Files)

public enum DeliverableScanner {
    private static let skippedDirNames: Set<String> = [
        ".git", ".build", "build", "DerivedData", "node_modules", "Pods",
        "Library", "Temp", "Logs", "obj", "bin", ".venv", "venv",
        "__pycache__", ".pytest_cache", ".mypy_cache", ".next", "dist",
        "Packages", "Assets.xcassets", "Snapshots"
    ]

    public static func classifyFile(at path: String) -> (kind: DeliverableFileKind, category: DeliverableCategory)? {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()

        // Skip binary build artifacts, lockfiles, images, compiled objects, ds_store
        let ignoredExtensions: Set<String> = [
            "png", "jpg", "jpeg", "gif", "webp", "heic", "ico", "icns",
            "o", "a", "dylib", "so", "dll", "exe", "pdb", "meta", "asset",
            "prefab", "unity", "mat", "fbx", "obj", "wav", "mp3", "m4a",
            "zip", "tar", "gz", "dmg", "pkg", "lock", "DS_Store"
        ]
        if ignoredExtensions.contains(ext) || name == ".ds_store" || name == "package-lock.json" || name == "yarn.lock" {
            return nil
        }

        switch ext {
        case "md", "markdown":
            return (.markdown, .reportOrDoc)
        case "csv":
            return (.csv, .dataTable)
        case "tsv":
            return (.tsv, .dataTable)
        case "pdf":
            return (.pdf, .reportOrDoc)
        case "docx", "doc", "rtf", "rtfd", "html", "htm":
            return (.richDocument, .reportOrDoc)
        case "json":
            if name.contains("package.json") || name.contains("tsconfig") || name.contains("launchsettings") || name.contains("appsettings") {
                return (.json, .sourceOrConfig)
            }
            return (.json, .dataTable)
        case "txt", "rst":
            return (.codeOrText, .reportOrDoc)
        case "swift", "cs", "py", "ts", "tsx", "js", "jsx", "go", "rs", "kt", "java", "c", "cpp", "h", "hpp", "lean", "sql", "sh", "yml", "yaml", "toml", "xml":
            return (.codeOrText, .sourceOrConfig)
        default:
            return nil
        }
    }

    /// Discovers and ranks deliverable reports, tables, documents, and modified files referenced by or created during a `DebateSession`.
    public static func discoverDeliverables(
        in session: DebateSession,
        targetFolder: String? = nil,
        extraFilesSummary: [String] = []
    ) -> [WorkspaceDeliverableItem] {
        let fm = FileManager.default
        var rawSummaries: [String] = extraFilesSummary
        var freeformTexts: [String] = []
        var explicitBuildFolders: [String] = []

        if let tf = targetFolder, !tf.isEmpty {
            explicitBuildFolders.append(tf)
        }
        if let ws = session.workspacePath, !ws.isEmpty {
            explicitBuildFolders.append(ws)
        }

        for entry in session.entries {
            switch entry {
            case .verdict(let v):
                freeformTexts.append(v.recommendation)
                if let br = v.buildReport {
                    if !br.buildFolder.isEmpty {
                        explicitBuildFolders.append(br.buildFolder)
                    }
                    rawSummaries.append(contentsOf: br.filesSummary)
                    freeformTexts.append(br.verificationSummary)
                }
                if let assigns = v.executionAssignments {
                    for a in assigns {
                        if !a.targetScope.isEmpty {
                            rawSummaries.append(a.targetScope)
                        }
                        freeformTexts.append(a.taskInstruction)
                    }
                }
            case .turn(let t):
                if let tools = t.toolsActivitySummary, !tools.isEmpty {
                    freeformTexts.append(tools)
                }
                if !t.thoughtProcess.isEmpty {
                    freeformTexts.append(t.thoughtProcess)
                }
                for kp in t.keyPoints {
                    freeformTexts.append(kp)
                }
            default:
                break
            }
        }

        // 1. Extract explicit file path mentions + descriptions from `filesSummary` and turn texts
        var explicitDescriptionsByFilename: [String: String] = [:]
        var candidateRawPaths: [String] = []
        var referencedDirectories: [String] = []

        func registerPotentialPath(_ rawPath: String, description: String = "") {
            let cleaned = cleanCandidatePath(rawPath)
            guard !cleaned.isEmpty else { return }
            candidateRawPaths.append(cleaned)
            let base = URL(fileURLWithPath: cleaned).lastPathComponent
            if !base.isEmpty && !description.isEmpty && explicitDescriptionsByFilename[base] == nil {
                explicitDescriptionsByFilename[base] = description
            }
            if cleaned.hasPrefix("/") {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: cleaned, isDirectory: &isDir) {
                    let dirPath = isDir.boolValue ? cleaned : URL(fileURLWithPath: cleaned).deletingLastPathComponent().path
                    if !WorkspaceResolver.isParentReposContainer(dirPath) && !referencedDirectories.contains(dirPath) {
                        referencedDirectories.append(dirPath)
                    }
                }
            }
        }

        for line in rawSummaries {
            let parsed = parseFileSummaryEntry(line)
            for p in parsed.paths {
                registerPotentialPath(p, description: parsed.description)
            }
            for absPath in extractAbsolutePaths(from: line) {
                registerPotentialPath(absPath, description: parsed.description)
            }
        }

        for blob in freeformTexts {
            for absPath in extractAbsolutePaths(from: blob) {
                registerPotentialPath(absPath)
            }
            for relDoc in extractRelativeDocTokens(from: blob) {
                registerPotentialPath(relDoc)
            }
        }

        // Build ordered list of search roots (explicit folders + any sibling report directories discovered from absolute paths!)
        var searchRoots: [String] = []
        for dir in (referencedDirectories + explicitBuildFolders) {
            let std = URL(fileURLWithPath: dir).standardizedFileURL.path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: std, isDirectory: &isDir), isDir.boolValue, !searchRoots.contains(std) {
                searchRoots.append(std)
            }
        }

        var itemsByStdPath: [String: WorkspaceDeliverableItem] = [:]

        func addResolvedFile(_ fullPath: String, explicitNote: String? = nil, wasExplicitlyReferenced: Bool) {
            let std = URL(fileURLWithPath: fullPath).standardizedFileURL.path
            guard itemsByStdPath[std] == nil else { return }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std, isDirectory: &isDir), !isDir.boolValue else { return }
            guard let (kind, category) = classifyFile(at: std) else { return }

            // If found only via directory scan (not explicitly cited), only include reports/docs/tables!
            if !wasExplicitlyReferenced && category == .sourceOrConfig {
                return
            }

            let attrs = try? fm.attributesOfItem(atPath: std)
            let size = (attrs?[.size] as? NSNumber)?.int64Value
            let modDate = attrs?[.modificationDate] as? Date
            let fileName = URL(fileURLWithPath: std).lastPathComponent
            let desc = explicitNote
                ?? explicitDescriptionsByFilename[fileName]
                ?? defaultDescription(for: std, roots: searchRoots, kind: kind)

            itemsByStdPath[std] = WorkspaceDeliverableItem(
                title: humanReadableTitle(for: fileName),
                filePath: std,
                kind: kind,
                category: category,
                description: desc,
                fileSizeBytes: size,
                modifiedAt: modDate
            )
        }

        // 2. Resolve all explicitly referenced candidate paths against searchRoots
        for rawPath in candidateRawPaths {
            if rawPath.hasPrefix("/") {
                let base = URL(fileURLWithPath: rawPath).lastPathComponent
                addResolvedFile(rawPath, explicitNote: explicitDescriptionsByFilename[base], wasExplicitlyReferenced: true)
            } else {
                let base = URL(fileURLWithPath: rawPath).lastPathComponent
                for root in searchRoots {
                    let joined = URL(fileURLWithPath: root).appendingPathComponent(rawPath).path
                    if fm.fileExists(atPath: joined) {
                        addResolvedFile(joined, explicitNote: explicitDescriptionsByFilename[base], wasExplicitlyReferenced: true)
                        break
                    }
                    // Also check direct filename inside dedicated report directories
                    let flatJoined = URL(fileURLWithPath: root).appendingPathComponent(base).path
                    if fm.fileExists(atPath: flatJoined) {
                        addResolvedFile(flatJoined, explicitNote: explicitDescriptionsByFilename[base], wasExplicitlyReferenced: true)
                        break
                    }
                }
            }
        }

        // 3. Shallow scan dedicated project/report directories for reports & tables created/modified during the session
        let sessionFloorDate = session.createdAt.addingTimeInterval(-1200)
        for root in searchRoots where !WorkspaceResolver.isParentReposContainer(root) {
            let isDedicatedReferencedOutputDir = referencedDirectories.contains {
                URL(fileURLWithPath: $0).standardizedFileURL.path == root
            } && root != URL(fileURLWithPath: session.workspacePath ?? "").standardizedFileURL.path

            scanDirectoryForDeliverables(
                at: URL(fileURLWithPath: root),
                currentDepth: 0,
                maxDepth: 2,
                modifiedSince: isDedicatedReferencedOutputDir ? nil : sessionFloorDate
            ) { discoveredPath in
                addResolvedFile(discoveredPath, wasExplicitlyReferenced: false)
            }
        }

        // 4. Sort deliverables: Primary reports first -> Spreadsheets/Tables -> Rich Docs/PDF -> JSON -> Code
        let sorted = itemsByStdPath.values.sorted { a, b in
            let scoreA = priorityScore(for: a)
            let scoreB = priorityScore(for: b)
            if scoreA != scoreB { return scoreA > scoreB }
            return a.fileName.localizedStandardCompare(b.fileName) == .orderedAscending
        }

        return Array(sorted.prefix(40))
    }

    /// Reads concise ground-truth excerpts from the top primary deliverables on disk so the Chair's final presentation prompt
    /// can summarize real numbers, priorities, tables, and conclusions without running slow shell commands.
    public static func readDeliverableExcerptsForSynthesis(
        _ deliverables: [WorkspaceDeliverableItem],
        maxTotalChars: Int = 22_000
    ) -> String {
        let candidates = deliverables.filter { item in
            guard item.category != .sourceOrConfig else { return false }
            guard item.kind == .markdown || item.kind == .csv || item.kind == .tsv || item.kind == .json || item.kind == .codeOrText else {
                return false
            }
            if let sz = item.fileSizeBytes, sz > 5_000_000 {
                return false
            }
            return true
        }

        guard !candidates.isEmpty else { return "" }

        var out: [String] = []
        var usedChars = 0

        for item in candidates.prefix(6) {
            guard usedChars < maxTotalChars else { break }
            let budget = min(4_800, maxTotalChars - usedChars)
            guard budget >= 400 else { break }

            guard let snippet = readPrefixString(atPath: item.filePath, maxBytes: 48_000, maxChars: budget) else {
                continue
            }
            let header = "FILE ON DISK: \(item.fileName) (\(item.filePath))"
                + (item.description.isEmpty ? "" : "\nDescription: \(item.description)")
            let block = "\(header)\n---\n\(snippet)"
            out.append(block)
            usedChars += block.count
        }

        return out.joined(separator: "\n\n===\n\n")
    }

    public static func readPrefixString(atPath path: String, maxBytes: Int, maxChars: Int) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        let decoded = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !decoded.isEmpty else { return nil }
        if decoded.count <= maxChars {
            return decoded
        }
        return String(decoded.prefix(maxChars)) + "\n… [truncated preview]"
    }

    private static func priorityScore(for item: WorkspaceDeliverableItem) -> Int {
        var score = 0
        let lower = item.fileName.lowercased()

        switch item.category {
        case .reportOrDoc: score += 100
        case .dataTable: score += 70
        case .sourceOrConfig: score += 20
        }

        switch item.kind {
        case .markdown: score += 35
        case .csv, .tsv: score += 28
        case .pdf, .richDocument: score += 25
        case .json:
            // Put concise JSON summaries ahead of multi-megabyte raw dependency graphs
            if let sz = item.fileSizeBytes, sz > 2_000_000 {
                score -= 25
            } else {
                score += 15
            }
        case .codeOrText:
            score += 5
        }

        if lower.contains("report") || lower.contains("summary") || lower.contains("executive") {
            score += 45
        }
        if lower.contains("prioritized") || lower.contains("findings") || lower.contains("audit") || lower.contains("plan") {
            score += 30
        }
        if lower.contains("application") || lower.contains("judge_guide") || lower.contains("design") || lower.contains("exploit") {
            score += 25
        }
        if lower == "readme.md" {
            score += 20
        }
        if !item.description.isEmpty {
            score += 8
        }
        return score
    }

    private static func scanDirectoryForDeliverables(
        at dirURL: URL,
        currentDepth: Int,
        maxDepth: Int,
        modifiedSince: Date?,
        onMatch: (String) -> Void
    ) {
        guard currentDepth <= maxDepth else { return }
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in children {
            let name = url.lastPathComponent
            if skippedDirNames.contains(name) { continue }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if vals?.isDirectory == true {
                scanDirectoryForDeliverables(
                    at: url,
                    currentDepth: currentDepth + 1,
                    maxDepth: maxDepth,
                    modifiedSince: modifiedSince,
                    onMatch: onMatch
                )
            } else {
                if let floor = modifiedSince,
                   let mod = vals?.contentModificationDate,
                   mod < floor {
                    continue
                }
                onMatch(url.path)
            }
        }
    }

    private static func parseFileSummaryEntry(_ raw: String) -> (paths: [String], description: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], "") }

        let separators = [" — ", " – ", " - ", ": "]
        var head = trimmed
        var desc = ""
        for sep in separators {
            if let range = trimmed.range(of: sep) {
                let candidateHead = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if candidateHead.count <= 180 && candidateHead.contains(".") {
                    head = candidateHead
                    desc = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    break
                }
            }
        }

        // Handle compound heads like `docs/fellowship/APPLICATION.md and JUDGE_GUIDE.md` or `foo.md/.json + bar.csv`
        var extracted: [String] = []
        let parts = head
            .replacingOccurrences(of: " and ", with: ",")
            .replacingOccurrences(of: " + ", with: ",")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var lastDirPrefix = ""
        for part in parts where !part.isEmpty {
            if part.contains(".md/.json") {
                let stem = part.replacingOccurrences(of: ".md/.json", with: "")
                extracted.append("\(stem).md")
                extracted.append("\(stem).json")
                continue
            }
            let cleaned = cleanCandidatePath(part)
            guard cleaned.contains(".") else { continue }
            if cleaned.contains("/") {
                lastDirPrefix = URL(fileURLWithPath: cleaned).deletingLastPathComponent().path
                extracted.append(cleaned)
            } else if !lastDirPrefix.isEmpty && !lastDirPrefix.hasPrefix("/") && lastDirPrefix != "." {
                extracted.append("\(lastDirPrefix)/\(cleaned)")
                extracted.append(cleaned)
            } else {
                extracted.append(cleaned)
            }
        }
        return (extracted, desc)
    }

    private static func extractAbsolutePaths(from text: String) -> [String] {
        let pattern = #"/(?:Volumes|Users|private|var|tmp)/[^\s`"'\)\]\}<>,;]+?\.[A-Za-z0-9]{1,8}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            cleanCandidatePath(ns.substring(with: $0.range))
        }
    }

    private static func extractRelativeDocTokens(from text: String) -> [String] {
        let pattern = #"(?:[A-Za-z0-9_\-]+/)*[A-Za-z0-9_\-]+\.(?:md|csv|tsv|pdf|docx|rtf|html|json)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            cleanCandidatePath(ns.substring(with: $0.range))
        }
    }

    private static func cleanCandidatePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Created ", "Updated ", "Edited ", "Wrote ", "Saved "] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "`\"'()[]{}.,;:"))
        return s
    }

    private static func humanReadableTitle(for fileName: String) -> String {
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        if stem.uppercased() == "README" { return "Project README" }
        let spaced = stem
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return spaced.isEmpty ? fileName : spaced
    }

    private static func defaultDescription(for fullPath: String, roots: [String], kind: DeliverableFileKind) -> String {
        for root in roots {
            if fullPath.hasPrefix(root + "/") {
                let rel = String(fullPath.dropFirst(root.count + 1))
                return "\(kind.label) · \(rel)"
            }
        }
        return "\(kind.label) · \(URL(fileURLWithPath: fullPath).lastPathComponent)"
    }
}

// MARK: - Session Report & Full Chronicle Assembler (AI Enrichment + Retroactive Past Session Support)

public enum SessionReportAssembler {
    /// Builds a clean, complete Markdown document of every user prompt, interview answer, team selection,
    /// round/wave turn (spoken take + full supporting notes + key points + tools), verdict, and QA pass in the session.
    public static func buildFullChronicleMarkdown(for session: DebateSession) -> String {
        var lines: [String] = [
            "# Complete Session Chronicle: \(session.title)",
            ""
        ]

        if let ws = session.workspacePath, !ws.isEmpty {
            lines.append("- **Mode:** \(session.activeMode.displayName)")
            lines.append("- **Workspace:** `\(ws)`")
            lines.append("")
        }

        for entry in session.entries {
            switch entry {
            case .userPrompt(let msg):
                let heading = (msg.isSteering == true) ? "## Live User Steering" : "## User Request"
                lines.append(heading)
                lines.append("")
                if !msg.text.isEmpty {
                    lines.append(msg.text)
                    lines.append("")
                }
                if !msg.imageAttachments.isEmpty {
                    lines.append("**Attached Images:** " + msg.imageAttachments.map { "`\($0.displayName)`" }.joined(separator: ", "))
                    lines.append("")
                }

            case .interview(let ex) where ex.isSubmitted:
                lines.append("## Clarifying Interview (\(ex.moderatorName))")
                lines.append("")
                if ex.wasSkipped {
                    lines.append("_Skipped — delegated open questions to the council._")
                    lines.append("")
                } else {
                    for q in ex.questions {
                        let ans = q.delegateToPanel
                            ? "_Delegated to panel_"
                            : (q.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "_Left open_" : q.answer)
                        lines.append("- **\(q.askedByName):** \(q.question)")
                        lines.append("  - **Answer:** \(ans)")
                    }
                    lines.append("")
                }

            case .teamProposal(let proposal) where proposal.isApproved:
                let activeMembers = proposal.members.filter(\.isIncluded)
                lines.append("## Specialist Team Assembled by \(proposal.coordinatorName)")
                lines.append("")
                if !proposal.teamRationale.isEmpty {
                    lines.append(proposal.teamRationale)
                    lines.append("")
                }
                if !activeMembers.isEmpty {
                    lines.append("| Specialist | Role | Provider & Model | Assignment Rationale |")
                    lines.append("| :--- | :--- | :--- | :--- |")
                    for m in activeMembers {
                        let p = m.persona
                        lines.append("| **\(escapePipe(p.name))** | \(escapePipe(p.title)) | \(p.provider.shortName) (`\(p.modelID)`) | \(escapePipe(m.rationale)) |")
                    }
                    lines.append("")
                }

            case .roundBanner(let banner):
                lines.append("---")
                lines.append("")
                lines.append("## \(banner.title)")
                if !banner.subtitle.isEmpty {
                    lines.append("_\(banner.subtitle)_")
                }
                lines.append("")

            case .turn(let t):
                let cleanSpoken = stripVocalCues(t.spokenTake)
                lines.append("### \(t.personaName) — \(t.personaTitle) (`\(t.stance.label)`)")
                lines.append("")
                if !cleanSpoken.isEmpty {
                    lines.append("> \(cleanSpoken)")
                    lines.append("")
                }
                if !t.keyPoints.isEmpty {
                    for pt in t.keyPoints {
                        lines.append("- **Key Point:** \(pt)")
                    }
                    lines.append("")
                }
                let cleanNotes = t.thoughtProcess.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanNotes.isEmpty && cleanNotes != cleanSpoken && !cleanNotes.hasPrefix("{") {
                    lines.append(cleanNotes)
                    lines.append("")
                }
                if let tools = t.toolsActivitySummary, !tools.isEmpty {
                    lines.append("- **Tools & Files:** `\(tools)`")
                    lines.append("")
                }

            case .verdict(let v):
                lines.append("---")
                lines.append("")
                lines.append("## \(v.shouldAutoExecute == true ? "Build Blueprint" : "Co-Signed Verdict"): \(v.headline)")
                lines.append("")
                let bottomLine = stripVocalCues(v.spokenVerdict)
                if !bottomLine.isEmpty {
                    lines.append("> **Bottom Line (\(v.moderatorName)):** \(bottomLine)")
                    lines.append("")
                }
                if !v.recommendation.isEmpty {
                    lines.append(v.recommendation)
                    lines.append("")
                }
                if !v.actionSteps.isEmpty {
                    lines.append("### Action Steps")
                    for (idx, step) in v.actionSteps.enumerated() {
                        lines.append("\(idx + 1). \(step)")
                    }
                    lines.append("")
                }
                if !v.keyTradeoffs.isEmpty {
                    lines.append("### Key Trade-offs")
                    for tr in v.keyTradeoffs {
                        lines.append("- \(tr)")
                    }
                    lines.append("")
                }
                if !v.dissents.isEmpty {
                    lines.append("### Minority Caveats")
                    for d in v.dissents {
                        lines.append("- **\(d.personaName):** \(d.coreObjection)")
                    }
                    lines.append("")
                }

            default:
                break
            }
        }

        return lines.joined(separator: "\n")
    }

    /// Finalizes an AI-synthesized presentation document (from Debate Verdict or Task Completion),
    /// ensuring both `summaryMarkdown` and `fullDocumentMarkdown` are richly structured and complete.
    public static func finalizePresentation(
        author: Persona,
        session: DebateSession,
        title: String,
        spokenAnnouncement: String,
        rawSummaryMarkdown: String,
        rawFullDocumentMarkdown: String,
        highlightMetrics: [String],
        deliverables: [WorkspaceDeliverableItem],
        isAISynthesized: Bool
    ) -> SessionPresentationDocument {
        let fallback = buildStructuredReportFromSession(session: session, author: author, deliverables: deliverables)

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? fallback.title
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let cleanSpoken = SpokenTextSanitizer.clean(spokenAnnouncement).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalSpoken = cleanSpoken.isEmpty ? fallback.spokenAnnouncement : cleanSpoken

        var finalSummary = rawSummaryMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalSummary.isEmpty {
            finalSummary = fallback.summaryMarkdown
        }

        var finalFull = rawFullDocumentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalFull.isEmpty {
            finalFull = fallback.fullDocumentMarkdown
        } else {
            // Append Deliverable Index table if deliverables exist and aren't already tabulated in the full doc
            let reportDeliverables = deliverables.filter { $0.category != .sourceOrConfig }
            if !reportDeliverables.isEmpty && !finalFull.contains("| Deliverable") {
                finalFull += "\n\n" + buildDeliverablesTableMarkdown(deliverables)
            }
        }

        let finalMetrics = highlightMetrics.isEmpty ? fallback.highlightMetrics : highlightMetrics

        return SessionPresentationDocument(
            authorPersonaID: author.id,
            authorName: author.name,
            authorTitle: author.title,
            authorAccentHex: author.accentHex,
            sessionMode: session.activeMode,
            title: cleanTitle,
            spokenAnnouncement: finalSpoken,
            summaryMarkdown: finalSummary,
            fullDocumentMarkdown: finalFull,
            deliverables: deliverables,
            highlightMetrics: finalMetrics,
            isAISynthesized: isAISynthesized
        )
    }

    /// Returns the active `SessionPresentationDocument` for any session—using a saved `.presentation` entry when present,
    /// or dynamically assembling a full summary + complete report + discovered workspace deliverables for older/stopped sessions!
    public static func effectivePresentation(
        for session: DebateSession,
        moderator: Persona
    ) -> SessionPresentationDocument? {
        if let saved = session.entries.reversed().compactMap({ entry -> SessionPresentationDocument? in
            if case .presentation(let doc) = entry { return doc }
            return nil
        }).first {
            if saved.deliverables.isEmpty {
                let discovered = DeliverableScanner.discoverDeliverables(in: session)
                if !discovered.isEmpty {
                    var copy = saved
                    copy.deliverables = discovered
                    return copy
                }
            }
            return saved
        }

        // Only assemble for sessions that have completed work (verdict or turns) and aren't mid-run
        guard !session.stage.isBusy else { return nil }
        let hasSubstantiveWork = session.entries.contains { entry in
            switch entry {
            case .verdict, .turn: return true
            default: return false
            }
        }
        guard hasSubstantiveWork else { return nil }

        let deliverables = DeliverableScanner.discoverDeliverables(in: session)
        return buildStructuredReportFromSession(session: session, author: moderator, deliverables: deliverables)
    }

    public static func exportCombinedMarkdown(for doc: SessionPresentationDocument) -> String {
        var out: [String] = [
            "# \(doc.title)",
            "",
            "_Prepared by \(doc.authorName) (\(doc.authorTitle))_",
            ""
        ]
        if !doc.highlightMetrics.isEmpty {
            out.append("**Highlights:** " + doc.highlightMetrics.joined(separator: " · "))
            out.append("")
        }
        out.append("---")
        out.append("")
        out.append(doc.summaryMarkdown)
        out.append("")
        out.append("---")
        out.append("")
        out.append(doc.fullDocumentMarkdown)
        return out.joined(separator: "\n")
    }

    // MARK: - Deterministic Rich Report Builder (Fallback & Past-Session Retroactive Presenter)

    public static func buildStructuredReportFromSession(
        session: DebateSession,
        author: Persona,
        deliverables: [WorkspaceDeliverableItem]
    ) -> SessionPresentationDocument {
        let verdicts = session.entries.compactMap { entry -> CosignVerdict? in
            if case .verdict(let v) = entry { return v }
            return nil
        }
        let turns = session.entries.compactMap { entry -> DebateTurn? in
            if case .turn(let t) = entry { return t }
            return nil
        }
        let latestVerdict = verdicts.last
        let buildReport = latestVerdict?.buildReport

        let docTitle = latestVerdict?.headline ?? session.title
        let spoken: String = {
            if let br = buildReport, !br.verificationSummary.isEmpty {
                return br.verificationSummary
            }
            if let v = latestVerdict, !v.spokenVerdict.isEmpty {
                return stripVocalCues(v.spokenVerdict)
            }
            if let lastTurn = turns.last {
                return stripVocalCues(lastTurn.spokenTake)
            }
            return "Here is the complete summary and full report for \(session.title)."
        }()

        // Compute highlight metrics
        var metrics: [String] = []
        let uniqueSpeakers = Set(turns.map(\.personaName)).count
        if uniqueSpeakers > 0 {
            metrics.append("\(uniqueSpeakers) Specialist\(uniqueSpeakers == 1 ? "" : "s")")
        }
        metrics.append("\(turns.count) Council Turn\(turns.count == 1 ? "" : "s")")
        if let br = buildReport {
            if let pct = br.completenessPercent {
                metrics.append("\(pct)% Completeness")
            }
            if br.verificationPassed {
                metrics.append("QA Verified (\(br.verifierName))")
            }
        } else if let v = latestVerdict, !v.cosignedNames.isEmpty {
            metrics.append("Co-Signed by \(v.cosignedNames.count)")
        }
        let reportDocCount = deliverables.filter { $0.category != .sourceOrConfig }.count
        if reportDocCount > 0 {
            metrics.append("\(reportDocCount) Report & Data File\(reportDocCount == 1 ? "" : "s")")
        } else if !deliverables.isEmpty {
            metrics.append("\(deliverables.count) File\(deliverables.count == 1 ? "" : "s") Modified")
        }

        // --- BUILD EXECUTIVE SUMMARY MARKDOWN ---
        var sumLines: [String] = []
        sumLines.append("## Executive Summary")
        sumLines.append("")

        if let v = latestVerdict {
            if let richSum = v.summaryMarkdown, !richSum.isEmpty {
                sumLines = [richSum]
            } else {
                let cleanBottom = stripVocalCues(v.spokenVerdict)
                if !cleanBottom.isEmpty {
                    sumLines.append("> **Bottom Line:** \(cleanBottom)")
                    sumLines.append("")
                }
                if !v.recommendation.isEmpty {
                    sumLines.append(v.recommendation)
                    sumLines.append("")
                }
            }
        } else if let lastTurn = turns.last {
            sumLines.append("> **Latest Outcome (\(lastTurn.personaName)):** \(stripVocalCues(lastTurn.spokenTake))")
            sumLines.append("")
        }

        // If a primary Markdown report file was generated on disk (e.g. SCV2-Security-Audit-Report.md), surface its Executive Summary right here!
        if latestVerdict?.summaryMarkdown == nil,
           let primaryMD = deliverables.first(where: {
               $0.kind == .markdown
               && $0.fileName.lowercased() != "readme.md"
               && ($0.fileSizeBytes ?? 0) > 40
           }),
           let preview = extractExecutiveExcerptFromMarkdownFile(at: primaryMD.filePath, maxChars: 3_200) {
            sumLines.append("## Primary Findings from `\(primaryMD.fileName)`")
            sumLines.append("")
            sumLines.append(preview)
            sumLines.append("")
        }

        if let br = buildReport {
            sumLines.append("## Outcome & Verification Status")
            sumLines.append("")
            if !br.verificationSummary.isEmpty {
                sumLines.append(br.verificationSummary)
                sumLines.append("")
            }
            if let blockers = br.acceptedBlockers, !blockers.isEmpty {
                sumLines.append("### Verified Blockers & Scope Notes")
                for b in blockers {
                    sumLines.append("- \(b)")
                }
                sumLines.append("")
            }
            if !br.howToRun.isEmpty {
                sumLines.append("### How to Run / Verify")
                sumLines.append("```sh")
                sumLines.append(br.howToRun)
                sumLines.append("```")
                sumLines.append("")
            }
        }

        if let v = latestVerdict, v.summaryMarkdown == nil {
            if !v.actionSteps.isEmpty {
                sumLines.append("## Key Steps & Actions")
                for (idx, step) in v.actionSteps.enumerated() {
                    sumLines.append("\(idx + 1). \(step)")
                }
                sumLines.append("")
            }
            if !v.keyTradeoffs.isEmpty {
                sumLines.append("## Key Trade-offs & Guardrails")
                for t in v.keyTradeoffs {
                    sumLines.append("- \(t)")
                }
                sumLines.append("")
            }
            if !v.dissents.isEmpty {
                sumLines.append("## Minority Caveats")
                for d in v.dissents {
                    sumLines.append("- **\(d.personaName):** \(d.coreObjection)")
                }
                sumLines.append("")
            }
        }

        if !deliverables.isEmpty {
            sumLines.append(buildDeliverablesTableMarkdown(deliverables, limit: 15))
        }

        // --- BUILD FULL VERSION MARKDOWN (Everything Done) ---
        var fullLines: [String] = []
        if let v = latestVerdict, let richFull = v.fullDocumentMarkdown, !richFull.isEmpty {
            fullLines.append(richFull)
            fullLines.append("")
        } else {
            // If a comprehensive primary Markdown report exists on disk (e.g. SCV2-Security-Audit-Report.md), include its full content up to a generous 65 KB right inside Full Report!
            if let primaryReport = deliverables.first(where: {
                $0.kind == .markdown
                && ($0.fileName.lowercased().contains("report")
                    || $0.fileName.lowercased().contains("audit")
                    || $0.fileName.lowercased().contains("plan")
                    || $0.fileName.lowercased().contains("findings"))
            }), let fullReportBody = DeliverableScanner.readPrefixString(atPath: primaryReport.filePath, maxBytes: 90_000, maxChars: 65_000) {
                fullLines.append(fullReportBody)
                fullLines.append("")
                fullLines.append("---")
                fullLines.append("")
            }

            if !deliverables.isEmpty {
                fullLines.append(buildDeliverablesTableMarkdown(deliverables))
                fullLines.append("")
            }

            if let br = buildReport, !br.filesSummary.isEmpty {
                fullLines.append("## Detailed File & Artifact Changelog")
                fullLines.append("")
                for line in br.filesSummary {
                    fullLines.append("- \(line)")
                }
                fullLines.append("")
            }

            fullLines.append(buildFullChronicleMarkdown(for: session))
        }

        return SessionPresentationDocument(
            id: session.id, // Stable ID for dynamically assembled session reports so SwiftUI state stays steady
            authorPersonaID: author.id,
            authorName: author.name,
            authorTitle: author.title,
            authorAccentHex: author.accentHex,
            sessionMode: session.activeMode,
            title: docTitle,
            spokenAnnouncement: spoken,
            summaryMarkdown: sumLines.joined(separator: "\n"),
            fullDocumentMarkdown: fullLines.joined(separator: "\n"),
            deliverables: deliverables,
            highlightMetrics: metrics,
            isAISynthesized: (latestVerdict?.summaryMarkdown != nil || latestVerdict?.fullDocumentMarkdown != nil),
            createdAt: session.updatedAt
        )
    }

    public static func buildDeliverablesTableMarkdown(_ deliverables: [WorkspaceDeliverableItem], limit: Int? = nil) -> String {
        guard !deliverables.isEmpty else { return "" }
        let slice = limit.map { Array(deliverables.prefix($0)) } ?? deliverables
        var lines: [String] = [
            "## Deliverable Documents, Tables & Modified Files",
            "",
            "| Deliverable | Type | Summary / Purpose |",
            "| :--- | :--- | :--- |"
        ]
        for item in slice {
            lines.append("| `\(escapePipe(item.fileName))` | \(escapePipe(item.kind.label)) | \(escapePipe(item.description)) |")
        }
        if let limit, deliverables.count > limit {
            lines.append("")
            lines.append("_Showing top \(limit) of \(deliverables.count) files — open the **Deliverables & Tables** tab to view all files right inside Cosign._")
        }
        return lines.joined(separator: "\n")
    }

    private static func extractExecutiveExcerptFromMarkdownFile(at path: String, maxChars: Int) -> String? {
        guard let raw = DeliverableScanner.readPrefixString(atPath: path, maxBytes: 24_000, maxChars: maxChars + 600) else {
            return nil
        }
        let lines = raw.components(separatedBy: "\n")
        // Drop top `# Title` line so it nests cleanly under our `##` section
        var filtered = lines
        if let firstNonEmpty = filtered.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           filtered[firstNonEmpty].trimmingCharacters(in: .whitespaces).hasPrefix("# ") {
            filtered.remove(at: firstNonEmpty)
        }
        let joined = filtered.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count >= 30 else { return nil }
        if joined.count <= maxChars { return joined }
        return String(joined.prefix(maxChars)) + "\n\n_…Open the Full Report or Deliverables tab to read the complete document._"
    }

    private static func stripVocalCues(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"[\[\(](chuckle|laugh|sigh|clears? throat|cough|gasp|groan)[\]\)]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func escapePipe(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
    }
}
