import Foundation
import SwiftUI

// MARK: - 长期记忆（v30）
//
// 设计取舍：
// 1. 记忆是"用户级"的，跨对话共享 —— 换新对话也记得住这个人。
// 2. 写入有两条路：模型在后台自动抽取（每 6 条消息一次），以及用户在设置里手动加。
// 3. 抽取失败一律静默：记忆是增强项，不能因为它报错就打断聊天。
// 4. 上限 60 条，超了从头丢。prompt 里只带最近 40 条，防止上下文被记忆吃掉。

struct MemoryItem: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var createdAt = Date()
    /// 来自模型自动抽取，还是用户手写的
    var auto: Bool = true
}

@MainActor
final class MemoryModel: ObservableObject {
    @Published private(set) var items: [MemoryItem] = []
    @Published private(set) var extracting = false

    private let fileURL: URL
    private var lastScanCount = 0
    private var scanTask: Task<Void, Never>?

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("memory.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([MemoryItem].self, from: data) {
            items = Array(saved.suffix(60))
        }
    }

    /// 拼进 system 消息的那一段。没有记忆就返回空串（不污染提示词）。
    var promptBlock: String {
        guard !items.isEmpty else { return "" }
        let lines = items.suffix(40).map { "- " + $0.text }
        return """
        以下是关于用户的长期记忆。回答时自然地运用，但不要逐条复述，也不要说"根据我的记忆"这类话：
        \(lines.joined(separator: "\n"))
        """
    }

    var count: Int { items.count }

    func add(_ text: String, auto: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !items.contains(where: { $0.text == trimmed }) else { return }
        items.append(MemoryItem(text: String(trimmed.prefix(60)), auto: auto))
        if items.count > 60 { items = Array(items.suffix(60)) }
        persist()
    }

    func remove(_ item: MemoryItem) {
        items.removeAll { $0.id == item.id }
        persist()
    }

    func clear() {
        items.removeAll()
        persist()
    }

    /// 每积累 6 条消息，后台抽一次。接口没配就直接跳过。
    /// messageCount 传「当前这段对话的总消息数」—— 不能拿 history.count 判断，
    /// 因为 history 只有最后 20 条，封顶之后永远等不到下一次。
    func scheduleExtraction(history: [ChatTurn], messageCount: Int, config: APIConfig) {
        guard config.isConfigured else { return }
        guard messageCount >= lastScanCount + 6 else { return }
        lastScanCount = messageCount

        scanTask?.cancel()
        let snapshot = Array(history.suffix(18))
        let known = items.map { $0.text }

        scanTask = Task { [weak self] in
            guard let self else { return }
            self.extracting = true
            defer { self.extracting = false }
            if let found = try? await APIClient().extractMemories(existing: known,
                                                                 history: snapshot,
                                                                 config: config) {
                for line in found { self.add(line, auto: true) }
            }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
