import SwiftUI

// MARK: - 轻量 Markdown
//
// 只为聊天气泡服务，不追求完整 CommonMark。覆盖：
// 标题 / 段落 / 无序列表 / 有序列表 / 任务列表 / 表格 / 代码块 / 引用 / 分割线，
// 行内的粗体、斜体、删除线、行内代码、链接交给系统的 AttributedString(markdown:)。
//
// 样式原则（避免"气泡里塞了另一个 App"的割裂感）：
// 1. 字号、行距、前景色全部从气泡继承，只有标题和代码块按级别微调。
// 2. 代码块用气泡玻璃的加深色（黑 26%），边缘一圈白 10% 细线。
// 3. 列表用「•」和数字，不画彩色圆点、不换字体族。
// 4. 标题最多比正文大 4.5pt，保证气泡宽度不炸。
// 5. 列表识别放宽：全角空格缩进、•/·/▪ 圆点、1、1）1. 都认，
//    中文输入法敲出来的列表不会掉回段落。
// 6. 表格不横滚（横滚会把气泡撑满），改用均分列 + 小字号，宁可挤也不破宽度。

struct MDBlock: Identifiable {
    enum Kind {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(depth: Int, text: String)
        case ordered(depth: Int, marker: String, text: String)
        case task(depth: Int, checked: Bool, text: String)
        case table(headers: [String], rows: [[String]])
        case code(lang: String, body: String)
        case quote(String)
        case divider
    }

    let id: Int
    let kind: Kind
}

enum MDParser {
    static func parse(_ raw: String) -> [MDBlock] {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var blocks: [MDBlock] = []
        var buffer: [String] = []
        var counter = 0

        func emit(_ kind: MDBlock.Kind) {
            blocks.append(MDBlock(id: counter, kind: kind))
            counter += 1
        }

        func flush() {
            guard !buffer.isEmpty else { return }
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeAll()
            if !joined.isEmpty { emit(.paragraph(joined)) }
        }

        let lines = text.components(separatedBy: "\n")
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 围栏代码块
            if trimmed.hasPrefix("```") {
                flush()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { break }
                    body.append(lines[i])
                    i += 1
                }
                emit(.code(lang: lang, body: body.joined(separator: "\n")))
                i += 1
                continue
            }

            if trimmed.isEmpty {
                flush()
                i += 1
                continue
            }

            // 表格：| a | b |  紧跟一行 |---|---|
            if trimmed.hasPrefix("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flush()
                let headers = splitRow(trimmed)
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let row = lines[i].trimmingCharacters(in: .whitespaces)
                    guard row.hasPrefix("|") else { break }
                    rows.append(splitRow(row))
                    i += 1
                }
                emit(.table(headers: headers, rows: rows))
                continue
            }

            // 分割线
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flush()
                emit(.divider)
                i += 1
                continue
            }

            // 标题 # ~ ######
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                let rest = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                if hashes <= 6, !rest.isEmpty {
                    flush()
                    emit(.heading(level: hashes, text: rest))
                    i += 1
                    continue
                }
            }

            // 引用
            if trimmed.hasPrefix(">") {
                flush()
                var body: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    body.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                emit(.quote(body.joined(separator: "\n")))
                continue
            }

            // 列表（无序 / 有序 / 任务）
            if let kind = listItem(line) {
                flush()
                emit(kind)
                i += 1
                continue
            }

            buffer.append(line)
            i += 1
        }

        flush()
        return blocks
    }

    // MARK: - 列表识别

    private static let bulletMarks = ["- ", "* ", "+ ", "• ", "· ", "▪ ", "◦ ", "‣ "]
    private static let bareBullets = ["•", "·", "▪", "◦", "‣"]

    private static func listItem(_ line: String) -> MDBlock.Kind? {
        // 全角空格当普通缩进处理（中文输入法下很常见）
        let normalized = line.replacingOccurrences(of: "\u{3000}", with: "  ")
        let indent = normalized.prefix { $0 == " " || $0 == "\t" }.count
        let depth = min(indent / 2, 3)
        let body = normalized.trimmingCharacters(in: .whitespaces)

        // 任务列表 - [ ] / - [x]
        for mark in ["- ", "* ", "+ "] where body.hasPrefix(mark) {
            let rest = String(body.dropFirst(mark.count))
            if rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") {
                let checked = rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ")
                return .task(depth: depth, checked: checked, text: String(rest.dropFirst(4)))
            }
        }

        for mark in bulletMarks where body.hasPrefix(mark) {
            return .bullet(depth: depth, text: String(body.dropFirst(mark.count)))
        }

        // 只有圆点、后面不带空格的写法
        for mark in bareBullets where body.hasPrefix(mark) {
            let rest = String(body.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return .bullet(depth: depth, text: rest) }
        }

        // 有序列表：1. / 1) / 1、/ （1）
        var scan = Substring(body)
        if scan.hasPrefix("（") || scan.hasPrefix("(") { scan = scan.dropFirst() }

        var digits = ""
        var cursor = scan.startIndex
        while cursor < scan.endIndex, scan[cursor].isNumber, digits.count < 3 {
            digits.append(scan[cursor])
            cursor = scan.index(after: cursor)
        }
        if !digits.isEmpty, cursor < scan.endIndex {
            let mark = scan[cursor]
            if mark == "." || mark == ")" || mark == "、" || mark == "）" {
                var after = scan.index(after: cursor)
                if after < scan.endIndex, scan[after] == " " || scan[after] == "\u{3000}" {
                    after = scan.index(after: after)
                }
                let content = String(scan[after...]).trimmingCharacters(in: .whitespaces)
                if !content.isEmpty {
                    return .ordered(depth: depth, marker: digits, text: content)
                }
            }
        }

        return nil
    }

    // MARK: - 表格

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else {
            return false
        }
        guard trimmed.contains("-") else { return false }
        let allowed = Set("|-: \t")
        return trimmed.allSatisfy { allowed.contains($0) }
    }

    private static func splitRow(_ line: String) -> [String] {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|") { body.removeLast() }
        return body
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - 行内解析

enum MDInline {
    static func render(_ text: String,
                       size: CGFloat,
                       color: Color,
                       weight: Font.Weight = .regular) -> AttributedString {
        var result: AttributedString
        if let parsed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            result = parsed
        } else {
            result = AttributedString(text)
        }

        result.font = .system(size: size, weight: weight)
        result.foregroundColor = color

        // 先快照 run，再逐个改属性（边遍历边改会失效）
        let runs = result.runs.map { ($0.range, $0.inlinePresentationIntent, $0.link) }
        for (range, intent, link) in runs {
            if let intent {
                if intent.contains(.code) {
                    result[range].font = .system(size: max(size - 1.5, 10.5), design: .monospaced)
                    result[range].backgroundColor = Color.white.opacity(0.16)
                    result[range].foregroundColor = Color.white.opacity(0.96)
                } else {
                    var font = Font.system(size: size, weight: weight)
                    if intent.contains(.stronglyEmphasized) { font = font.bold() }
                    if intent.contains(.emphasized) { font = font.italic() }
                    result[range].font = font
                    if intent.contains(.strikethrough) {
                        result[range].strikethroughStyle = .single
                    }
                }
            }
            if link != nil {
                result[range].foregroundColor = Color(red: 0.52, green: 0.86, blue: 1.0)
                result[range].underlineStyle = .single
            }
        }
        return result
    }
}

// MARK: - 视图

struct MarkdownView: View {
    let text: String
    var size: CGFloat = 16.5
    var color: Color = .white

    var body: some View {
        let blocks = MDParser.parse(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.element.id) { index, block in
                MDBlockView(block: block, size: size, color: color)
                    .padding(.top, index == 0 ? 0 : gap(previous: blocks[index - 1], next: block))
            }
        }
    }

    /// 列表项之间贴紧（像一段连续清单），其余块之间留呼吸
    private func gap(previous: MDBlock, next: MDBlock) -> CGFloat {
        if isList(previous), isList(next) { return 3.5 }
        if case .heading = next.kind { return 10 }
        if case .table = next.kind { return 7 }
        if case .table = previous.kind { return 7 }
        return 8
    }

    private func isList(_ block: MDBlock) -> Bool {
        switch block.kind {
        case .bullet, .ordered, .task: return true
        default: return false
        }
    }
}

private struct MDBlockView: View {
    let block: MDBlock
    let size: CGFloat
    let color: Color

    private var headingSize: CGFloat {
        switch block.kind {
        case let .heading(level, _):
            switch level {
            case 1: return size + 4.5
            case 2: return size + 2.5
            case 3: return size + 1
            default: return size
            }
        default:
            return size
        }
    }

    var body: some View {
        switch block.kind {
        case let .heading(level, text):
            Text(MDInline.render(text, size: headingSize, color: color, weight: .bold))
                .lineSpacing(2.5)
                .padding(.top, level == 1 ? 2 : 0)

        case let .paragraph(text):
            Text(MDInline.render(text, size: size, color: color))
                .lineSpacing(3.5)

        case let .bullet(depth, text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                    .font(.system(size: size * 0.85, weight: .bold))
                    .foregroundColor(color.opacity(0.6))
                Text(MDInline.render(text, size: size, color: color))
                    .lineSpacing(3)
            }
            .padding(.leading, CGFloat(depth) * 13)

        case let .ordered(depth, marker, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker + ".")
                    .font(.system(size: size * 0.92, weight: .semibold).monospacedDigit())
                    .foregroundColor(color.opacity(0.55))
                Text(MDInline.render(text, size: size, color: color))
                    .lineSpacing(3)
            }
            .padding(.leading, CGFloat(depth) * 13)

        case let .task(depth, checked, text):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: size * 0.78, weight: .semibold))
                    .foregroundColor(color.opacity(checked ? 0.85 : 0.5))
                Text(MDInline.render(text, size: size, color: color.opacity(checked ? 0.72 : 1)))
                    .lineSpacing(3)
                    .strikethrough(checked, color: color.opacity(0.4))
            }
            .padding(.leading, CGFloat(depth) * 13)

        case let .table(headers, rows):
            MDTableView(headers: headers, rows: rows, size: size, color: color)

        case let .code(lang, body):
            VStack(alignment: .leading, spacing: 5) {
                if !lang.isEmpty {
                    Text(lang.uppercased())
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(color.opacity(0.4))
                        .tracking(0.6)
                }
                Text(body)
                    .font(.system(size: max(size - 2.5, 11.5), design: .monospaced))
                    .foregroundColor(color.opacity(0.95))
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.black.opacity(0.26))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.8)
            )

        case let .quote(text):
            HStack(alignment: .top, spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color.opacity(0.34))
                    .frame(width: 2.5)
                Text(MDInline.render(text, size: size * 0.97, color: color.opacity(0.84)))
                    .lineSpacing(3)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .divider:
            Rectangle()
                .fill(color.opacity(0.16))
                .frame(height: 0.8)
                .padding(.vertical, 3)
        }
    }
}

// MARK: - 表格

private struct MDTableView: View {
    let headers: [String]
    let rows: [[String]]
    let size: CGFloat
    let color: Color

    private var columns: Int {
        max(headers.count, rows.map { $0.count }.max() ?? 0, 1)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !headers.isEmpty {
                row(headers, isHeader: true)
                Rectangle()
                    .fill(color.opacity(0.18))
                    .frame(height: 0.8)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, cells in
                if index > 0 {
                    Rectangle()
                        .fill(color.opacity(0.10))
                        .frame(height: 0.6)
                }
                row(cells, isHeader: false)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.16))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.12), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func row(_ cells: [String], isHeader: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(0..<columns, id: \.self) { index in
                let cell = index < cells.count ? cells[index] : ""
                Text(MDInline.render(cell,
                                     size: size * 0.76,
                                     color: color.opacity(isHeader ? 0.95 : 0.88),
                                     weight: isHeader ? .semibold : .regular))
                    .lineSpacing(1.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                if index < columns - 1 {
                    Rectangle()
                        .fill(color.opacity(0.10))
                        .frame(width: 0.6)
                }
            }
        }
    }
}
