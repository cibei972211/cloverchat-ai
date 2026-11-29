import Foundation
import SwiftUI

struct ChatMessage: Identifiable, Codable, Equatable {
    var id = UUID()
    var role: Role
    var text: String
    var subject: String = ""
    var time = Date()
    /// 可选附件。旧版本存档里没有这个字段，Codable 合成用 decodeIfPresent，能正常读回。
    var attachment: Attachment? = nil
    /// 模型给的思考过程（reasoning_content）。必须 Optional：
    /// 非 Optional 带默认值时合成 Codable 仍然要求键存在，老存档会解码失败、整段对话丢光。
    var reasoning: String? = nil
    /// 这次回复花了几秒
    var thinkingSeconds: Double? = nil

    enum Role: String, Codable {
        case user, assistant
    }
}

// MARK: - 一段完整对话（对话列表页用）

struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var messages: [ChatMessage]
    var updatedAt = Date()

    /// 最后一条消息（列表里做预览）
    var preview: String {
        guard let last = messages.last else { return "空的对话" }
        let prefix = last.role == .user ? "你：" : ""
        var body = last.text.replacingOccurrences(of: "\n", with: " ")
        if body.trimmingCharacters(in: .whitespaces).isEmpty, let attachment = last.attachment {
            body = attachment.kind == .image ? "[图片]" : "[文件] " + attachment.name
        }
        return prefix + body
    }

    /// 用于搜索的全部文本
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        if title.lowercased().contains(q) { return true }
        return messages.contains { message in
            message.text.lowercased().contains(q)
                || message.subject.lowercased().contains(q)
                || (message.attachment?.name.lowercased().contains(q) ?? false)
        }
    }
}

@MainActor
final class ChatModel: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var streaming = false
    @Published var waitingReply = false

    /// 已经归档的历史对话（按更新时间倒序）
    @Published var conversations: [Conversation] = []

    private let profile: ProfileModel
    private let memory: MemoryModel
    private var streamTask: Task<Void, Never>?
    private let fileURL: URL
    private let storeURL: URL

    init(profile: ProfileModel, memory: MemoryModel) {
        self.profile = profile
        self.memory = memory
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = docs.appendingPathComponent("chat.json")
        storeURL = docs.appendingPathComponent("conversations.json")

        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([ChatMessage].self, from: data) {
            messages = Array(saved.suffix(120))
        }
        if let data = try? Data(contentsOf: storeURL),
           let saved = try? JSONDecoder().decode([Conversation].self, from: data) {
            conversations = saved.sorted { $0.updatedAt > $1.updatedAt }
        }
    }

    func send(text: String, subject: String, attachment: Attachment? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 只发一张图、一个字都不打，也算一条有效消息
        guard !trimmed.isEmpty || attachment != nil else { return }
        let cleanSubject = subject.trimmingCharacters(in: .whitespaces)
        messages.append(ChatMessage(role: .user,
                                    text: trimmed,
                                    subject: cleanSubject,
                                    time: Date(),
                                    attachment: attachment))
        persist()
        // v24：不再因为"正在回复"就把新消息吞掉。任何一次发送都会重置冷却计时，
        // 让用户能连着发几条，最后一起交给 AI。
        scheduleReply()
    }

    /// 开新对话：把当前这一段先归档，再清空
    func newChat() {
        archiveCurrent()
        reset()
    }

    /// 清空当前对话（不进历史）
    func clearChat() {
        reset()
    }

    /// 当前正在进行的这一段（有消息时才有），给对话列表页当作"当前"那一行
    var currentSummary: Conversation? {
        guard !messages.isEmpty else { return nil }
        return Conversation(
            id: messages[0].id,
            title: Self.title(for: messages),
            messages: messages,
            updatedAt: messages.last?.time ?? Date()
        )
    }

    /// 打开一段历史对话：先把当前归档，再把目标装进 messages
    func open(_ conversation: Conversation) {
        archiveCurrent()
        conversations.removeAll { $0.id == conversation.id }
        persistConversations()
        resetKeepingContext()
        messages = Array(conversation.messages.suffix(120))
        persist()
    }

    func delete(_ conversation: Conversation) {
        conversations.removeAll { $0.id == conversation.id }
        persistConversations()
    }

    /// 标题：优先用主题，其次用第一句用户消息
    static func title(for messages: [ChatMessage]) -> String {
        if let subject = messages.first(where: {
            !$0.subject.trimmingCharacters(in: .whitespaces).isEmpty
        })?.subject {
            return subject
        }
        if let first = messages.first(where: { $0.role == .user }) {
            let line = first.text
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { return String(line.prefix(18)) }
            if let attachment = first.attachment {
                return attachment.kind == .image ? "图片对话" : attachment.name
            }
        }
        return "新的对话"
    }

    // MARK: - 内部

    private func archiveCurrent() {
        guard !messages.isEmpty else { return }
        let conversation = Conversation(
            title: Self.title(for: messages),
            messages: messages,
            updatedAt: messages.last?.time ?? Date()
        )
        conversations.insert(conversation, at: 0)
        if conversations.count > 60 {
            conversations = Array(conversations.prefix(60))
        }
        persistConversations()
    }

    /// 停掉正在跑的回复，但不动归档数据
    private func resetKeepingContext() {
        streamTask?.cancel()
        streamTask = nil
        streaming = false
        waitingReply = false
    }

    private func reset() {
        resetKeepingContext()
        messages = []
        persist()
    }

    /// 冷却 + 请求：每发一条消息调用一次，会取消上一次的计时/请求并重新计时。
    /// 所以"连发三条"的效果是：计时一直重置，等用户停手满了 N 秒，AI 才看到这三条。
    private func scheduleReply() {
        streamTask?.cancel()
        streamTask = nil

        // 打断旧回复：没说完的半句不留（说明用户抢话了），清掉流式态
        waitingReply = false
        streaming = false

        let name = profile.name
        let config = profile.apiConfig

        // 提示词 = 用户自己写的 + 记忆块。两者都空就真的不发送 system 消息。
        var promptParts: [String] = []
        let userPrompt = profile.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userPrompt.isEmpty { promptParts.append(userPrompt) }
        let memoryBlock = memory.promptBlock
        if !memoryBlock.isEmpty { promptParts.append(memoryBlock) }
        let systemPrompt = promptParts.joined(separator: "\n\n")

        let delay = max(0, profile.replyDelaySeconds)
        // 历史在调度时取快照；期间再来新消息会重新调度，所以快照始终跟得上
        let history = Self.buildTurns(from: Array(messages.suffix(20)))
        let userText = messages.last(where: { $0.role == .user })?.text ?? ""
        let messageCount = messages.count

        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            self.streaming = true

            // 1) 冷却期：这段时间屏幕上不显示三点（消息已经落好了），用户还能继续发
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                if Task.isCancelled {
                    self.streaming = false
                    return
                }
            }

            // 2) 冷却结束，这时才让 AI 真正看到这一批消息
            self.waitingReply = true
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled {
                self.waitingReply = false
                self.streaming = false
                return
            }

            if config.isConfigured {
                do {
                    let reply = try await APIClient().complete(config: config,
                                                               systemPrompt: systemPrompt,
                                                               history: history)
                    if Task.isCancelled { return }
                    self.deliver(reply)
                } catch {
                    if Task.isCancelled { return }
                    let fallback = PersonaEngine.reply(for: userText, subject: "", name: name)
                    self.deliver(ChatReply(text: fallback))
                }
            } else {
                let fallback = PersonaEngine.reply(for: userText, subject: "", name: name)
                try? await Task.sleep(nanoseconds: 420_000_000)
                if Task.isCancelled { return }
                self.deliver(ChatReply(text: fallback))
            }

            if !Task.isCancelled {
                self.streaming = false
            }
        }
    }

    /// 把消息压成 ChatTurn：
    /// - 文件附件把能读到的文本塞进正文（读不了就报个名字，别让模型假装看过）
    /// - 图片只在「最后一条带图的用户消息」上转 base64，其余降级成文字
    private static func buildTurns(from slice: [ChatMessage]) -> [ChatTurn] {
        let lastImageIndex = slice.lastIndex { $0.role == .user && $0.attachment?.kind == .image }

        return slice.enumerated().map { index, message in
            var content = message.text

            if let attachment = message.attachment {
                if attachment.kind == .file {
                    if let fileText = attachment.textContent() {
                        content = "[附件：\(attachment.name)]\n\(fileText)\n\n" + content
                    } else {
                        content = "[附件：\(attachment.name)（\(attachment.mime)，内容未读取）]\n" + content
                    }
                } else if index != lastImageIndex {
                    content = "[此前发送过一张图片]\n" + content
                }
            }

            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content = "（请看我发的这张图）"
            }

            var imageData: Data? = nil
            if index == lastImageIndex, let attachment = message.attachment {
                imageData = try? Data(contentsOf: attachment.url)
            }

            return ChatTurn(role: message.role.rawValue, content: content, imageData: imageData)
        }
    }

    /// 一次性落成气泡（v26 取消逐字输出）：
    /// 消息进列表 + 三点消失，必须在同一个主线程 tick 内完成，
    /// 这样 SwiftUI 只合成一帧，不会出现"气泡没了、消息还没到"的空档。
    private func deliver(_ reply: ChatReply) {
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            waitingReply = false
            return
        }
        let thinking = reply.reasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        messages.append(ChatMessage(role: .assistant,
                                    text: text,
                                    time: Date(),
                                    reasoning: thinking.isEmpty ? nil : thinking,
                                    thinkingSeconds: reply.seconds > 0.05 ? reply.seconds : nil))
        persist()
        waitingReply = false

        // 记忆抽取：后台跑，失败静默。每 6 条消息才真的发一次请求。
        memory.scheduleExtraction(history: Self.buildTurns(from: Array(messages.suffix(18))),
                                  messageCount: messages.count,
                                  config: profile.apiConfig)
    }

    // MARK: - 主动发消息（v31）

    /// 由 RootView 的计时器每 20 秒问一次：到点了没？
    /// 只在 App 前台跑 —— iOS 不给普通 App 定时后台执行的能力，退出后就只能等下次打开补算。
    func checkProactive() {
        guard profile.proactiveEnabled else { return }
        guard profile.apiConfig.isConfigured else { return }
        // 正在回就别插队，下一个 tick 再说
        guard !streaming, !waitingReply else { return }
        let interval = max(1, profile.proactiveIntervalMinutes) * 60
        let last = profile.proactiveLastAt ?? Date()
        guard Date().timeIntervalSince(last) >= interval else { return }
        proactiveSend()
    }

    /// 让 AI 自己开口。走和正常回复同一条链路，只是历史末尾塞一条"没人说话"的指令。
    private func proactiveSend() {
        profile.proactiveLastAt = Date()

        let config = profile.apiConfig
        var parts: [String] = []
        let userPrompt = profile.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !userPrompt.isEmpty { parts.append(userPrompt) }
        let instruction = profile.proactivePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instruction.isEmpty { parts.append("【主动发言】\n" + instruction) }
        let memoryBlock = memory.promptBlock
        if !memoryBlock.isEmpty { parts.append(memoryBlock) }
        let systemPrompt = parts.joined(separator: "\n\n")

        var history = Self.buildTurns(from: Array(messages.suffix(18)))
        history.append(ChatTurn(role: "user",
                                content: "[自动触发] 用户这会儿没说话。按上面的主动发言设定，直接说一句你要说的话。"
                                    + "不要提到「系统」「触发」「指令」，也不要解释你在干什么。"))

        waitingReply = true
        streamTask?.cancel()
        streamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let reply = try await APIClient().complete(config: config,
                                                           systemPrompt: systemPrompt,
                                                           history: history)
                if Task.isCancelled {
                    self.waitingReply = false
                    return
                }
                self.deliver(reply)
            } catch {
                if Task.isCancelled { return }
                self.waitingReply = false
            }
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(Array(messages.suffix(120))) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func persistConversations() {
        conversations.sort { $0.updatedAt > $1.updatedAt }
        guard let data = try? JSONEncoder().encode(conversations) else { return }
        try? data.write(to: storeURL, options: .atomic)
    }
}
